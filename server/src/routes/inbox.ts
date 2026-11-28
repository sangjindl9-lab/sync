import type { FastifyInstance } from 'fastify';
import { type Ctx, type Req, reg } from '../app.js';
import { FILE_KINDS, loadItem, loadTransferViews } from '../core.js';
import { iso, withTx } from '../db.js';
import { ApiError, notFound } from '../errors.js';
import { emitEvent } from '../events.js';

const RANK: Record<string, number> = { PENDING: 0, DOWNLOADING: 1, FAILED: 1, VERIFIED: 2, SAVED: 3, OPENED: 3, COPIED: 3 };

export function inboxRoutes(app: FastifyInstance, ctx: Ctx): void {
  const { db, cfg, store } = ctx;

  reg(app, ctx, 'getInbox', async (req: Req, _reply, auth) => {
    const cursor = req.query.cursor ?? '0';
    const limit = req.query.limit ?? 100;
    const { rows } = await db.query(
      // 정렬은 숫자 id 기준이어야 한다(문자열 별칭으로 정렬하면 '10' < '9' 가 된다).
      `SELECT e.id::text AS event_id, e.kind, e.transfer_id, e.created_at FROM outbox_events e
        WHERE e.recipient_id = $1 AND e.id > $2::bigint ORDER BY e.id LIMIT $3`,
      [auth.deviceId, cursor, limit + 1],
    );
    const page = rows.slice(0, limit);
    const ids = [...new Set(page.map((e) => e.transfer_id).filter((x): x is string => !!x))];
    const views = await loadTransferViews(db, ids);
    return {
      events: page.map((e) => ({ id: e.event_id, kind: e.kind, transferId: e.transfer_id, createdAt: iso(e.created_at) })),
      // 이 기기가 보냈거나 받는 전송만 싣는다.
      transfers: [...views.values()].filter((v) => v.senderDeviceId === auth.deviceId || v.recipientDeviceId === auth.deviceId),
      nextCursor: page.length ? page[page.length - 1]!.event_id : cursor,
      hasMore: rows.length > limit,
    };
  });

  reg(app, ctx, 'createDownload', async (req: Req, _reply, auth) => {
    const wait = ctx.limiter.take(`download:device:${auth.deviceId}`, 600, 60_000);
    if (wait > 0) throw new ApiError(429, 'RATE_LIMITED', '잠시 후 다시 시도해 주세요.', true, { retryAfterSec: wait });
    const item = await loadItem(db, req.params.id);
    // 대상 기기만 내려받을 수 있다. 다른 그룹·다른 기기에는 존재 여부를 알리지 않는다.
    if (!item || item.recipient_id !== auth.deviceId || item.group_id !== auth.groupId || !FILE_KINDS.has(item.kind)) throw notFound();
    const expired = () => new ApiError(410, 'ITEM_EXPIRED', '보관 기간이 지나 서버 중계본이 삭제되었습니다. 보낸 기기에서 다시 보내 주세요.');
    if (item.state === 'EXPIRED' || item.transfer_expires_at <= new Date()) throw expired();
    if (item.state !== 'READY') throw new ApiError(409, 'UPLOAD_INCOMPLETE', '아직 올리는 중입니다.', true);
    const head = await store.head(item.object_key);
    if (!head) throw expired();
    const ttl = cfg.downloadUrlTtlSec;
    return {
      url: await store.signDownload(item.object_key, ttl),
      expiresAt: new Date(Date.now() + ttl * 1000).toISOString(),
      sizeBytes: item.size_bytes,
      sha256: item.sha256,
      etag: head.etag,
    };
  });

  reg(app, ctx, 'putReceipt', async (req: Req, _reply, auth) => {
    const { status, errorCode } = req.body;
    const row = await withTx(db, async (tx) => {
      const item = await loadItem(tx, req.params.id, true);
      if (!item || item.recipient_id !== auth.deviceId) throw notFound();
      if (item.state !== 'READY' && item.state !== 'EXPIRED') throw new ApiError(409, 'UPLOAD_INCOMPLETE', '아직 받을 수 없는 항목입니다.', true);
      const allowed = FILE_KINDS.has(item.kind)
        ? ['PENDING', 'DOWNLOADING', 'VERIFIED', 'SAVED', 'FAILED']
        : item.kind === 'URL'
          ? ['PENDING', 'OPENED', 'FAILED']
          : ['PENDING', 'COPIED', 'FAILED'];
      if (!allowed.includes(status)) {
        throw new ApiError(400, 'VALIDATION_FAILED', '입력값을 확인해 주세요.', false, { fields: [{ path: '/status', message: '이 항목 종류에 쓸 수 없는 상태입니다' }] });
      }
      const cur = await tx.query('SELECT * FROM receipts WHERE item_id = $1 AND recipient_id = $2', [item.id, auth.deviceId]);
      const prev = cur.rows[0];
      // 같은 이벤트를 다시 받아도 결과가 같고, 저장 완료가 이전 상태로 되돌아가지 않는다.
      if (prev && (prev.status === status || RANK[prev.status]! === 3 || RANK[status]! < RANK[prev.status]!)) return prev;
      const { rows } = await tx.query(
        `INSERT INTO receipts(item_id, recipient_id, status, error_code, saved_at)
         VALUES ($1,$2,$3,$4, CASE WHEN $3 = 'SAVED' THEN now() END)
         ON CONFLICT (item_id, recipient_id) DO UPDATE
           SET status = EXCLUDED.status, error_code = EXCLUDED.error_code, saved_at = EXCLUDED.saved_at, updated_at = now()
         RETURNING *`,
        [item.id, auth.deviceId, status, status === 'FAILED' ? (errorCode ?? null) : null],
      );
      if (status !== 'PENDING' && status !== 'DOWNLOADING' && status !== 'VERIFIED') {
        await emitEvent(tx, item.sender_id, 'RECEIPT_UPDATED', item.transfer_id);
      }
      return rows[0];
    });
    return { itemId: req.params.id, status: row.status, errorCode: row.error_code, savedAt: iso(row.saved_at), updatedAt: iso(row.updated_at) };
  });
}
