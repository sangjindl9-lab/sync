import { randomUUID } from 'node:crypto';
import type { FastifyInstance } from 'fastify';
import { type Ctx, type Req, reg } from '../app.js';
import { iso, withTx, type Tx } from '../db.js';
import { ApiError, deviceRevoked, unauthorized } from '../errors.js';
import { authMessage, keyedDigest, randomToken, signAccessToken, verifyEd25519 } from '../security.js';

export function authRoutes(app: FastifyInstance, ctx: Ctx): void {
  const { db, cfg } = ctx;

  const limit = (key: string, max: number) => {
    const wait = ctx.limiter.take(key, max, 60_000);
    if (wait > 0) throw new ApiError(429, 'RATE_LIMITED', '잠시 후 다시 시도해 주세요.', true, { retryAfterSec: wait });
  };

  async function issue(tx: Tx, device: { id: string; group_id: string }, sessionId: string, refreshToken: string) {
    const accessExp = Math.floor(Date.now() / 1000) + cfg.accessTtlSec;
    const { rows } = await tx.query('SELECT expires_at FROM sessions WHERE id = $1', [sessionId]);
    return {
      accessToken: signAccessToken(cfg.serverSecret, { sid: sessionId, did: device.id, gid: device.group_id, exp: accessExp }),
      accessExpiresAt: new Date(accessExp * 1000).toISOString(),
      refreshToken,
      refreshExpiresAt: iso(rows[0].expires_at),
      deviceId: device.id,
      groupId: device.group_id,
    };
  }

  reg(app, ctx, 'createChallenge', async (req: Req, reply) => {
    limit(`challenge:ip:${req.ip}`, 60);
    const { rows } = await db.query('SELECT id, revoked_at FROM devices WHERE id = $1', [req.body.deviceId]);
    const device = rows[0];
    if (device?.revoked_at) throw deviceRevoked();
    const id = randomUUID();
    const nonce = randomToken(32);
    const expiresAt = new Date(Date.now() + cfg.challengeTtlSec * 1000);
    // 모르는 기기 ID에도 같은 모양으로 답해 기기 존재 여부를 드러내지 않는다(서명 단계에서 실패한다).
    if (device) {
      await db.query('INSERT INTO auth_challenges(id, device_id, nonce, expires_at) VALUES ($1,$2,$3,$4)', [id, device.id, nonce, expiresAt]);
    }
    reply.status(201);
    return { challengeId: id, nonce, expiresAt: expiresAt.toISOString() };
  });

  reg(app, ctx, 'createToken', async (req: Req) => {
    limit(`token:ip:${req.ip}`, 60);
    const b = req.body;
    return withTx(db, async (tx) => {
      // 난수는 한 번만 쓸 수 있다: 소비 표시가 성공한 요청만 진행한다.
      const { rows } = await tx.query(
        `UPDATE auth_challenges SET consumed_at = now()
          WHERE id = $1 AND device_id = $2 AND consumed_at IS NULL AND expires_at > now()
          RETURNING nonce`,
        [b.challengeId, b.deviceId],
      );
      if (!rows[0]) throw unauthorized('인증 요청이 만료되었거나 이미 사용되었습니다.');
      const dev = await tx.query('SELECT id, group_id, public_key, revoked_at FROM devices WHERE id = $1', [b.deviceId]);
      const device = dev.rows[0];
      if (!device) throw unauthorized();
      if (device.revoked_at) throw deviceRevoked();
      if (!verifyEd25519(device.public_key, authMessage(b.challengeId, rows[0].nonce), b.signature)) throw unauthorized('기기 키 확인에 실패했습니다.');
      const sessionId = randomUUID();
      const refreshToken = randomToken(48);
      await tx.query(
        `INSERT INTO sessions(id, device_id, refresh_digest, expires_at) VALUES ($1,$2,$3, now() + make_interval(secs => $4))`,
        [sessionId, device.id, keyedDigest(cfg.serverSecret, 'refresh', refreshToken), cfg.refreshTtlSec],
      );
      await tx.query('UPDATE devices SET last_seen_at = now() WHERE id = $1', [device.id]);
      return issue(tx, device, sessionId, refreshToken);
    });
  });

  reg(app, ctx, 'refreshToken', async (req: Req) => {
    limit(`refresh:ip:${req.ip}`, 120);
    const digest = keyedDigest(cfg.serverSecret, 'refresh', req.body.refreshToken);
    const outcome = await withTx(db, async (tx) => {
      const { rows } = await tx.query(
        `SELECT s.id, s.revoked_at, s.expires_at <= now() AS expired, d.id AS device_id, d.group_id, d.revoked_at AS device_revoked
           FROM sessions s JOIN devices d ON d.id = s.device_id
          WHERE s.refresh_digest = $1 FOR UPDATE OF s`,
        [digest],
      );
      const s = rows[0];
      if (!s) {
        // 이미 회전된 토큰이 다시 쓰였다면 탈취 가능성이 있으므로 그 세션을 폐기한다.
        const reused = await tx.query('UPDATE sessions SET revoked_at = now() WHERE prev_refresh_digest = $1 AND revoked_at IS NULL', [digest]);
        return { error: unauthorized(reused.rowCount ? '이미 사용한 갱신 토큰입니다. 다시 인증해 주세요.' : undefined) };
      }
      if (s.device_revoked) return { error: deviceRevoked() };
      if (s.revoked_at || s.expired) return { error: unauthorized() };
      const next = randomToken(48);
      await tx.query(
        `UPDATE sessions SET prev_refresh_digest = refresh_digest, refresh_digest = $2,
                expires_at = now() + make_interval(secs => $3) WHERE id = $1`,
        [s.id, keyedDigest(cfg.serverSecret, 'refresh', next), cfg.refreshTtlSec],
      );
      return { tokens: await issue(tx, { id: s.device_id, group_id: s.group_id }, s.id, next) };
    });
    if (outcome.error) throw outcome.error;
    return outcome.tokens;
  });
}
