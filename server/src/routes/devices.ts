import { randomUUID } from 'node:crypto';
import type { FastifyInstance } from 'fastify';
import { type Ctx, type Req, reg } from '../app.js';
import { iso, withTx } from '../db.js';
import { ApiError, notFound } from '../errors.js';
import { emitEvent } from '../events.js';

export function deviceView(d: any) {
  return {
    id: d.id,
    platform: d.platform,
    formFactor: d.form_factor,
    label: d.label,
    createdAt: iso(d.created_at),
    lastSeenAt: iso(d.last_seen_at),
    revokedAt: iso(d.revoked_at),
  };
}

const shortcutView = (s: any) => ({ id: s.id, deviceId: s.device_id, label: s.label, createdAt: iso(s.created_at) });

export function deviceRoutes(app: FastifyInstance, ctx: Ctx): void {
  const { db } = ctx;

  reg(app, ctx, 'listDevices', async (_req, _reply, auth) => {
    const { rows } = await db.query('SELECT * FROM devices WHERE group_id = $1 ORDER BY created_at', [auth.groupId]);
    return { self: auth.deviceId, devices: rows.map(deviceView) };
  });

  reg(app, ctx, 'updateDevice', async (req: Req, _reply, auth) => {
    const device = await withTx(db, async (tx) => {
      const { rows } = await tx.query(
        'UPDATE devices SET label = $3 WHERE id = $1 AND group_id = $2 AND revoked_at IS NULL RETURNING *',
        [req.params.id, auth.groupId, req.body.label.trim()],
      );
      if (!rows[0]) throw notFound();
      const { rows: others } = await tx.query('SELECT id FROM devices WHERE group_id = $1 AND revoked_at IS NULL AND id <> $2', [auth.groupId, auth.deviceId]);
      for (const d of others) await emitEvent(tx, d.id, 'DEVICES_CHANGED', null);
      return rows[0];
    });
    return deviceView(device);
  });

  reg(app, ctx, 'revokeDevice', async (req: Req, _reply, auth) => {
    const device = await withTx(db, async (tx) => {
      const { rows } = await tx.query('SELECT * FROM devices WHERE id = $1 AND group_id = $2 FOR UPDATE', [req.params.id, auth.groupId]);
      if (!rows[0]) throw notFound();
      if (rows[0].revoked_at) return rows[0];
      const upd = await tx.query('UPDATE devices SET revoked_at = now(), push_token = NULL WHERE id = $1 RETURNING *', [req.params.id]);
      await tx.query('UPDATE sessions SET revoked_at = now() WHERE device_id = $1 AND revoked_at IS NULL', [req.params.id]);
      await tx.query('UPDATE shortcuts SET deleted_at = now() WHERE device_id = $1 AND deleted_at IS NULL', [req.params.id]);
      const { rows: others } = await tx.query('SELECT id FROM devices WHERE group_id = $1 AND revoked_at IS NULL', [auth.groupId]);
      for (const d of others) await emitEvent(tx, d.id, 'DEVICES_CHANGED', null);
      return upd.rows[0];
    });
    ctx.hub.disconnect(req.params.id);
    return deviceView(device);
  });

  reg(app, ctx, 'setPushToken', async (req: Req, _reply, auth) => {
    if (req.params.id !== auth.deviceId) throw notFound();
    const none = req.body.provider === 'none' || !req.body.token;
    await db.query('UPDATE devices SET push_provider = $2, push_token = $3 WHERE id = $1', [
      auth.deviceId,
      none ? null : req.body.provider,
      none ? null : req.body.token,
    ]);
    return { ok: true };
  });

  reg(app, ctx, 'listShortcuts', async (_req, _reply, auth) => {
    const { rows } = await db.query('SELECT * FROM shortcuts WHERE group_id = $1 AND deleted_at IS NULL ORDER BY created_at', [auth.groupId]);
    return { shortcuts: rows.map(shortcutView) };
  });

  async function notifyGroup(tx: any, groupId: string, except: string) {
    const { rows } = await tx.query('SELECT id FROM devices WHERE group_id = $1 AND revoked_at IS NULL AND id <> $2', [groupId, except]);
    for (const d of rows) await emitEvent(tx, d.id, 'DEVICES_CHANGED', null);
  }

  reg(app, ctx, 'createShortcut', async (req: Req, reply, auth) => {
    const row = await withTx(db, async (tx) => {
      const dev = await tx.query('SELECT form_factor FROM devices WHERE id = $1', [auth.deviceId]);
      if (dev.rows[0]?.form_factor !== 'pc') throw new ApiError(409, 'CONFLICT', '바로가기는 파일을 받는 PC에서 만들 수 있습니다.');
      const count = await tx.query('SELECT count(*)::int AS n FROM shortcuts WHERE device_id = $1 AND deleted_at IS NULL', [auth.deviceId]);
      if (count.rows[0].n >= 50) throw new ApiError(409, 'CONFLICT', '바로가기는 PC마다 50개까지 만들 수 있습니다.');
      const { rows } = await tx.query('INSERT INTO shortcuts(id, group_id, device_id, label) VALUES ($1,$2,$3,$4) RETURNING *', [
        randomUUID(),
        auth.groupId,
        auth.deviceId,
        req.body.label.trim(),
      ]);
      await notifyGroup(tx, auth.groupId, auth.deviceId);
      return rows[0];
    });
    reply.status(201);
    return shortcutView(row);
  });

  reg(app, ctx, 'updateShortcut', async (req: Req, _reply, auth) => {
    const row = await withTx(db, async (tx) => {
      const { rows } = await tx.query('UPDATE shortcuts SET label = $3 WHERE id = $1 AND device_id = $2 AND deleted_at IS NULL RETURNING *', [
        req.params.id,
        auth.deviceId,
        req.body.label.trim(),
      ]);
      if (!rows[0]) throw notFound();
      await notifyGroup(tx, auth.groupId, auth.deviceId);
      return rows[0];
    });
    return shortcutView(row);
  });

  reg(app, ctx, 'deleteShortcut', async (req: Req, _reply, auth) => {
    await withTx(db, async (tx) => {
      const { rowCount } = await tx.query('UPDATE shortcuts SET deleted_at = now() WHERE id = $1 AND device_id = $2 AND deleted_at IS NULL', [
        req.params.id,
        auth.deviceId,
      ]);
      if (!rowCount) throw notFound();
      await notifyGroup(tx, auth.groupId, auth.deviceId);
    });
    return { ok: true };
  });
}
