import { randomUUID } from 'node:crypto';
import type { FastifyInstance } from 'fastify';
import { type Ctx, type Req, reg } from '../app.js';
import { iso, withTx } from '../db.js';
import { ApiError, notFound } from '../errors.js';
import { emitEvent } from '../events.js';
import { confirmCodeFor, keyedDigest, normalizeManualCode, randomManualCode, randomToken } from '../security.js';
import { deviceView } from './devices.js';

function requestView(r: any) {
  return {
    id: r.id,
    status: r.status,
    label: r.label,
    platform: r.platform,
    formFactor: r.form_factor,
    confirmCode: r.confirm_code,
    createdAt: iso(r.created_at),
    expiresAt: iso(r.invite_expires_at),
    deviceId: r.status === 'APPROVED' ? r.device_id : null,
    groupId: r.status === 'APPROVED' ? r.group_id : null,
  };
}

const REQUEST_SELECT = `SELECT r.*, i.expires_at AS invite_expires_at, i.group_id, i.consumed_at
                          FROM pairing_requests r JOIN pairing_invites i ON i.id = r.invite_id`;

function limit(ctx: Ctx, key: string, max: number, windowMs: number): void {
  const wait = ctx.limiter.take(key, max, windowMs);
  if (wait > 0) throw new ApiError(429, 'RATE_LIMITED', '잠시 후 다시 시도해 주세요.', true, { retryAfterSec: wait });
}

export function pairingRoutes(app: FastifyInstance, ctx: Ctx): void {
  const { db, cfg } = ctx;

  reg(app, ctx, 'createGroup', async (req: Req, reply) => {
    limit(ctx, `group:ip:${req.ip}`, 10, 60_000);
    const b = req.body;
    const groupId = randomUUID();
    const deviceId = randomUUID();
    try {
      const device = await withTx(db, async (tx) => {
        await tx.query('INSERT INTO groups(id) VALUES ($1)', [groupId]);
        const { rows } = await tx.query(
          `INSERT INTO devices(id, group_id, public_key, platform, form_factor, label, install_id)
           VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING *`,
          [deviceId, groupId, b.publicKey, b.platform, b.formFactor, b.label.trim(), b.installId],
        );
        return rows[0];
      });
      reply.status(201);
      return { groupId, device: deviceView(device) };
    } catch (err: any) {
      if (err.code === '23505') throw new ApiError(409, 'CONFLICT', '이미 등록된 기기 키입니다.');
      throw err;
    }
  });

  reg(app, ctx, 'createInvite', async (req, reply, auth) => {
    limit(ctx, `invite:device:${auth.deviceId}`, 10, 60_000);
    const secret = randomToken(32);
    const manualCode = randomManualCode(8);
    const id = randomUUID();
    const { rows } = await db.query(
      `INSERT INTO pairing_invites(id, group_id, issuer_id, secret_digest, code_digest, expires_at)
       VALUES ($1,$2,$3,$4,$5, now() + make_interval(secs => $6)) RETURNING expires_at`,
      [
        id,
        auth.groupId,
        auth.deviceId,
        keyedDigest(cfg.serverSecret, 'invite-secret', secret),
        keyedDigest(cfg.serverSecret, 'invite-code', manualCode),
        cfg.inviteTtlSec,
      ],
    );
    reply.status(201);
    return { inviteId: id, qrPayload: `baroieum://pair?s=${secret}`, manualCode, expiresAt: iso(rows[0].expires_at) };
  });

  reg(app, ctx, 'createPairingRequest', async (req: Req, reply) => {
    const b = req.body;
    const hasSecret = typeof b.secret === 'string';
    const hasCode = typeof b.code === 'string';
    if (hasSecret === hasCode) {
      throw new ApiError(400, 'VALIDATION_FAILED', 'secret 또는 code 중 하나만 보내 주세요.', false, {
        fields: [{ path: '/secret', message: 'secret 또는 code 중 정확히 하나가 필요합니다' }],
      });
    }
    const ipKey = `pair:ip:${req.ip}`;
    const installKey = `pair:install:${b.installId}`;
    for (const key of [ipKey, installKey]) {
      const locked = ctx.limiter.lockedFor(key);
      if (locked > 0) throw new ApiError(429, 'RATE_LIMITED', '연속으로 실패해 잠시 막았습니다. 잠시 후 다시 시도해 주세요.', true, { retryAfterSec: locked });
    }
    if (hasCode) {
      // 수동 코드 시도: IP와 설치 단위별 분당 제한
      limit(ctx, ipKey, cfg.codeAttemptsPerMinute, 60_000);
      limit(ctx, installKey, cfg.codeAttemptsPerMinute, 60_000);
    } else {
      limit(ctx, `pairqr:ip:${req.ip}`, 30, 60_000);
    }

    const digest = hasSecret
      ? keyedDigest(cfg.serverSecret, 'invite-secret', b.secret)
      : keyedDigest(cfg.serverSecret, 'invite-code', normalizeManualCode(b.code));
    const column = hasSecret ? 'secret_digest' : 'code_digest';
    const { rows: invites } = await db.query(
      `SELECT id, group_id, issuer_id, consumed_at, expires_at <= now() AS expired FROM pairing_invites WHERE ${column} = $1`,
      [digest],
    );
    const invite = invites[0];
    const fail = (err: ApiError): never => {
      ctx.limiter.recordFailure(ipKey, cfg.codeLockAfterFailures, cfg.codeLockSec * 1000);
      ctx.limiter.recordFailure(installKey, cfg.codeLockAfterFailures, cfg.codeLockSec * 1000);
      throw err;
    };
    if (!invite) return fail(new ApiError(404, 'PAIRING_INVALID', '연결 코드가 올바르지 않습니다. 다시 확인해 주세요.'));
    if (invite.consumed_at) return fail(new ApiError(409, 'PAIRING_ALREADY_USED', '이미 사용한 연결 코드입니다. 기존 기기에서 새 코드를 만들어 주세요.'));
    if (invite.expired) return fail(new ApiError(410, 'PAIRING_EXPIRED', '연결 코드가 만료되었습니다. 기존 기기에서 새 코드를 만들어 주세요.'));

    const { rows: dup } = await db.query('SELECT 1 FROM devices WHERE public_key = $1', [b.publicKey]);
    if (dup.length) throw new ApiError(409, 'CONFLICT', '이미 등록된 기기 키입니다.');

    const requestId = randomUUID();
    const requestSecret = randomToken(32);
    const confirmCode = confirmCodeFor(requestId, b.publicKey, invite.id);
    const expiresAt = await withTx(db, async (tx) => {
      // 같은 초대에 쌓이는 요청 수를 제한한다.
      const { rows: inv } = await tx.query('SELECT expires_at FROM pairing_invites WHERE id = $1 FOR UPDATE', [invite.id]);
      const { rows: count } = await tx.query(`SELECT count(*)::int AS n FROM pairing_requests WHERE invite_id = $1 AND status = 'PENDING'`, [invite.id]);
      if (count[0].n >= 3) throw new ApiError(429, 'RATE_LIMITED', '이 코드로 대기 중인 요청이 많습니다. 기존 기기에서 확인해 주세요.', true, { retryAfterSec: 30 });
      await tx.query(
        `INSERT INTO pairing_requests(id, invite_id, public_key, platform, form_factor, label, install_id, request_secret_digest, confirm_code)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)`,
        [requestId, invite.id, b.publicKey, b.platform, b.formFactor, b.label.trim(), b.installId, keyedDigest(cfg.serverSecret, 'request-secret', requestSecret), confirmCode],
      );
      await emitEvent(tx, invite.issuer_id, 'PAIRING_REQUESTED', null);
      return inv[0].expires_at as Date;
    });
    ctx.limiter.recordSuccess(ipKey);
    ctx.limiter.recordSuccess(installKey);
    reply.status(201);
    return { requestId, requestSecret, confirmCode, expiresAt: iso(expiresAt) };
  });

  reg(app, ctx, 'listPairingRequests', async (_req, _reply, auth) => {
    const { rows } = await db.query(
      `${REQUEST_SELECT} WHERE i.group_id = $1 AND r.status = 'PENDING' AND i.expires_at > now() AND i.consumed_at IS NULL
        ORDER BY r.created_at`,
      [auth.groupId],
    );
    return { requests: rows.map(requestView) };
  });

  reg(app, ctx, 'getPairingRequest', async (req: Req, _reply, auth) => {
    const { rows } = await db.query(`${REQUEST_SELECT} WHERE r.id = $1`, [req.params.id]);
    const r = rows[0];
    if (!r) throw notFound();
    if (auth) {
      if (r.group_id !== auth.groupId) throw notFound();
    } else {
      limit(ctx, `pairpoll:ip:${req.ip}`, 120, 60_000);
      const given = req.headers['x-request-secret'];
      if (typeof given !== 'string' || keyedDigest(cfg.serverSecret, 'request-secret', given) !== r.request_secret_digest) throw notFound();
    }
    if (r.status === 'PENDING' && (r.invite_expires_at <= new Date() || r.consumed_at)) r.status = 'EXPIRED';
    return requestView(r);
  });

  reg(app, ctx, 'approvePairingRequest', async (req: Req, _reply, auth) => {
    const result = await withTx(db, async (tx) => {
      // 잠금 순서: 초대 → 요청. 같은 초대의 요청들을 동시에 승인해도 교착 없이 하나씩 처리된다
      // (먼저 잡은 쪽이 같은 초대의 다른 요청을 거절 처리하므로 요청 행을 먼저 잡으면 교착이 생긴다).
      await tx.query(
        'SELECT 1 FROM pairing_invites WHERE id = (SELECT invite_id FROM pairing_requests WHERE id = $1) FOR UPDATE',
        [req.params.id],
      );
      const { rows } = await tx.query(`${REQUEST_SELECT} WHERE r.id = $1 FOR UPDATE OF r`, [req.params.id]);
      const r = rows[0];
      // 다른 그룹의 요청은 존재 여부를 드러내지 않는다.
      if (!r || r.group_id !== auth.groupId) throw notFound();
      if (r.status === 'APPROVED') return r; // 같은 승인의 재시도
      if (r.status !== 'PENDING') throw new ApiError(409, 'CONFLICT', '이미 처리된 요청입니다.');
      if (r.consumed_at) throw new ApiError(409, 'PAIRING_ALREADY_USED', '이 연결 코드는 이미 다른 기기 연결에 사용했습니다.');
      if (r.invite_expires_at <= new Date()) throw new ApiError(410, 'PAIRING_EXPIRED', '연결 코드가 만료되었습니다. 새 코드를 만들어 주세요.');
      const consumed = await tx.query('UPDATE pairing_invites SET consumed_at = now() WHERE id = $1 AND consumed_at IS NULL', [r.invite_id]);
      if (consumed.rowCount !== 1) throw new ApiError(409, 'PAIRING_ALREADY_USED', '이 연결 코드는 이미 사용했습니다.');
      const deviceId = randomUUID();
      await tx.query(
        `INSERT INTO devices(id, group_id, public_key, platform, form_factor, label, install_id) VALUES ($1,$2,$3,$4,$5,$6,$7)`,
        [deviceId, r.group_id, r.public_key, r.platform, r.form_factor, r.label, r.install_id],
      );
      await tx.query(`UPDATE pairing_requests SET status = 'APPROVED', device_id = $2, decided_at = now() WHERE id = $1`, [r.id, deviceId]);
      await tx.query(`UPDATE pairing_requests SET status = 'REJECTED', decided_at = now() WHERE invite_id = $1 AND id <> $2 AND status = 'PENDING'`, [r.invite_id, r.id]);
      const { rows: others } = await tx.query('SELECT id FROM devices WHERE group_id = $1 AND revoked_at IS NULL AND id <> $2', [r.group_id, deviceId]);
      for (const d of others) await emitEvent(tx, d.id, 'DEVICES_CHANGED', null);
      return { ...r, status: 'APPROVED', device_id: deviceId };
    }).catch((err: any) => {
      if (err.code === '23505') throw new ApiError(409, 'PAIRING_ALREADY_USED', '이미 사용한 연결 코드이거나 이미 등록된 기기입니다.');
      throw err;
    });
    return requestView(result);
  });

  reg(app, ctx, 'rejectPairingRequest', async (req: Req, _reply, auth) => {
    const { rows } = await db.query(
      `UPDATE pairing_requests r SET status = 'REJECTED', decided_at = now()
         FROM pairing_invites i
        WHERE r.id = $1 AND i.id = r.invite_id AND i.group_id = $2 AND r.status = 'PENDING'
        RETURNING r.id`,
      [req.params.id, auth.groupId],
    );
    if (!rows[0]) {
      const cur = await db.query(`${REQUEST_SELECT} WHERE r.id = $1 AND i.group_id = $2`, [req.params.id, auth.groupId]);
      if (!cur.rows[0]) throw notFound();
      return requestView(cur.rows[0]);
    }
    const cur = await db.query(`${REQUEST_SELECT} WHERE r.id = $1`, [req.params.id]);
    return requestView(cur.rows[0]);
  });
}
