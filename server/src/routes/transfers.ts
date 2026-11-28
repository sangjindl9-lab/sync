import { randomUUID } from 'node:crypto';
import type { FastifyInstance } from 'fastify';
import { type Ctx, type Req, reg } from '../app.js';
import { FILE_KINDS, cleanupItem, groupUsedBytes, loadTransferView, notifyBoth } from '../core.js';
import { withTx } from '../db.js';
import { ApiError, notFound } from '../errors.js';
import { emitEvent } from '../events.js';
import { sha256Hex } from '../security.js';

const field = (path: string, message: string) => new ApiError(400, 'VALIDATION_FAILED', '입력값을 확인해 주세요.', false, { fields: [{ path, message }] });

/** HTTP/HTTPS 이고 호스트가 있는 주소만 허용한다. 서버는 이 주소를 방문하지 않는다. */
export function validateLink(raw: string, maxLength: number): string {
  const invalid = () => new ApiError(422, 'INVALID_LINK', 'http 또는 https 주소만 보낼 수 있습니다.');
  if (raw.length > maxLength || /[\u0000-\u0020\u007f]/.test(raw)) throw invalid();
  let u: URL;
  try {
    u = new URL(raw);
  } catch {
    throw invalid();
  }
  // 파서가 고쳐 주기 전의 원문에도 스킴 바로 뒤에 호스트가 있어야 한다.
  if (!/^https?:\/\/[^\/?#\\]/i.test(raw)) throw invalid();
  if ((u.protocol !== 'http:' && u.protocol !== 'https:') || !u.hostname) throw invalid();
  return raw;
}

interface NewItem {
  clientItemId: string;
  kind: string;
  name?: string;
  mediaType?: string;
  sizeBytes?: number;
  sha256?: string;
  text?: string;
  url?: string;
  title?: string;
}

function normalizeItems(ctx: Ctx, items: NewItem[]) {
  const { cfg } = ctx;
  const seen = new Set<string>();
  let total = 0;
  const out = items.map((it, idx) => {
    const at = `/items/${idx}`;
    if (seen.has(it.clientItemId)) throw field(`${at}/clientItemId`, '전송 안에서 중복된 항목 ID입니다');
    seen.add(it.clientItemId);
    if (FILE_KINDS.has(it.kind)) {
      if (it.text !== undefined || it.url !== undefined) throw field(at, '파일 항목에는 text·url 을 넣을 수 없습니다');
      if (!it.name) throw field(`${at}/name`, '파일 이름이 필요합니다');
      if (/[\u0000-\u001f\u007f/\\]/.test(it.name)) throw field(`${at}/name`, '파일 이름에 경로 구분자나 제어문자를 쓸 수 없습니다');
      if (it.sizeBytes === undefined) throw field(`${at}/sizeBytes`, '파일 크기가 필요합니다');
      if (!it.sha256) throw field(`${at}/sha256`, 'SHA-256 이 필요합니다');
      if (it.sizeBytes > cfg.maxFileBytes) throw new ApiError(413, 'TOO_LARGE', `파일 하나는 ${Math.floor(cfg.maxFileBytes / 1024 ** 2)}MB까지 보낼 수 있습니다.`);
      total += it.sizeBytes;
      return { ...it, mediaType: it.mediaType ?? 'application/octet-stream', text: undefined, url: undefined, title: undefined };
    }
    if (it.sizeBytes !== undefined || it.sha256 !== undefined) throw field(at, '링크·텍스트 항목에는 크기·해시를 넣지 않습니다');
    if (it.kind === 'URL') {
      if (it.url === undefined || it.text !== undefined) throw field(`${at}/url`, '링크 항목에는 url 이 필요합니다');
      return { ...it, url: validateLink(it.url, cfg.maxUrlLength), name: undefined, mediaType: undefined };
    }
    if (it.text === undefined || it.url !== undefined) throw field(`${at}/text`, '텍스트 항목에는 text 가 필요합니다');
    if (it.text.length === 0) throw field(`${at}/text`, '빈 텍스트는 보낼 수 없습니다');
    if (Buffer.byteLength(it.text, 'utf8') > cfg.maxTextBytes) throw new ApiError(413, 'TOO_LARGE', '텍스트는 64KB까지 보낼 수 있습니다.');
    return { ...it, name: undefined, mediaType: undefined, title: undefined };
  });
  if (total > cfg.maxTransferBytes) throw new ApiError(413, 'TOO_LARGE', `한 번에 ${Math.floor(cfg.maxTransferBytes / 1024 ** 3)}GB까지 보낼 수 있습니다.`);
  return { items: out, totalBytes: total };
}

export function transferRoutes(app: FastifyInstance, ctx: Ctx): void {
  const { db, cfg } = ctx;

  reg(app, ctx, 'getLimits', async (_req, _reply, auth) => {
    const g = await db.query('SELECT quota_bytes FROM groups WHERE id = $1', [auth.groupId]);
    return {
      maxItemsPerTransfer: cfg.maxItems,
      maxFileBytes: cfg.maxFileBytes,
      maxTransferBytes: cfg.maxTransferBytes,
      groupQuotaBytes: g.rows[0]?.quota_bytes ?? cfg.groupQuotaBytes,
      groupUsedBytes: await groupUsedBytes(db, auth.groupId),
      maxUrlLength: cfg.maxUrlLength,
      maxTextBytes: cfg.maxTextBytes,
      retentionDays: cfg.retentionSec / 86400,
      incompleteUploadHours: cfg.incompleteUploadSec / 3600,
      partSizeBytes: cfg.partSizeBytes,
      partConcurrency: cfg.partConcurrency,
      downloadUrlTtlSeconds: cfg.downloadUrlTtlSec,
    };
  });

  reg(app, ctx, 'createTransfer', async (req: Req, reply, auth) => {
    const b = req.body;
    const { items, totalBytes } = normalizeItems(ctx, b.items as NewItem[]);
    const requestHash = sha256Hex(
      JSON.stringify([
        b.recipientDeviceId,
        b.replyToTransferId ?? null,
        b.shortcutId ?? null,
        items.map((i) => [i.clientItemId, i.kind, i.name ?? null, i.mediaType ?? null, i.sizeBytes ?? null, i.sha256 ?? null, i.text ?? null, i.url ?? null, i.title ?? null]),
      ]),
    );

    const run = () =>
      withTx(db, async (tx) => {
        // 그룹 행 잠금: 동시에 들어온 예약을 한 줄로 세워 용량을 합산한다.
        const g = await tx.query('SELECT quota_bytes FROM groups WHERE id = $1 FOR UPDATE', [auth.groupId]);
        const existing = await tx.query('SELECT id, request_hash FROM transfers WHERE sender_id = $1 AND client_request_id = $2', [auth.deviceId, b.clientRequestId]);
        if (existing.rows[0]) {
          if (existing.rows[0].request_hash !== requestHash) {
            throw new ApiError(409, 'IDEMPOTENCY_CONFLICT', '같은 요청 ID로 다른 내용을 보낼 수 없습니다.');
          }
          return { created: false, view: await loadTransferView(tx, existing.rows[0].id) };
        }

        if (b.recipientDeviceId === auth.deviceId) throw field('/recipientDeviceId', '자기 자신에게는 보낼 수 없습니다');
        const rec = await tx.query('SELECT id, revoked_at FROM devices WHERE id = $1 AND group_id = $2', [b.recipientDeviceId, auth.groupId]);
        if (!rec.rows[0]) throw notFound();
        if (rec.rows[0].revoked_at) throw new ApiError(409, 'CONFLICT', '받는 기기의 연결이 해제되었습니다. 다른 기기를 선택해 주세요.');
        if (b.shortcutId) {
          const sc = await tx.query('SELECT 1 FROM shortcuts WHERE id = $1 AND device_id = $2 AND deleted_at IS NULL', [b.shortcutId, b.recipientDeviceId]);
          if (!sc.rows[0]) throw new ApiError(409, 'CONFLICT', '바로가기를 찾을 수 없습니다. 바로가기 목록을 새로 고쳐 주세요.');
        }
        if (b.replyToTransferId) {
          const rt = await tx.query('SELECT 1 FROM transfers WHERE id = $1 AND group_id = $2 AND (sender_id = $3 OR recipient_id = $3)', [b.replyToTransferId, auth.groupId, auth.deviceId]);
          if (!rt.rows[0]) throw notFound();
        }

        const quota: number = g.rows[0].quota_bytes ?? cfg.groupQuotaBytes;
        if (totalBytes > 0) {
          const used = await groupUsedBytes(tx, auth.groupId);
          if (used + totalBytes > quota) {
            throw new ApiError(413, 'QUOTA_EXCEEDED', '중계 저장 공간이 부족합니다. 받은 기기에서 저장을 마치거나 오래된 전송의 중계본을 지운 뒤 다시 시도해 주세요.', true);
          }
        }

        const transferId = randomUUID();
        const hasFiles = items.some((i) => FILE_KINDS.has(i.kind));
        await tx.query(
          `INSERT INTO transfers(id, group_id, sender_id, recipient_id, client_request_id, request_hash, reply_to_transfer_id, shortcut_id, expires_at)
           VALUES ($1,$2,$3,$4,$5,$6,$7,$8, now() + make_interval(secs => $9))`,
          [transferId, auth.groupId, auth.deviceId, b.recipientDeviceId, b.clientRequestId, requestHash, b.replyToTransferId ?? null, b.shortcutId ?? null, hasFiles ? cfg.incompleteUploadSec : cfg.retentionSec],
        );
        let anyReady = false;
        for (const [idx, it] of items.entries()) {
          const id = randomUUID();
          const isFile = FILE_KINDS.has(it.kind);
          if (!isFile) anyReady = true;
          await tx.query(
            `INSERT INTO items(id, transfer_id, client_item_id, position, kind, name, media_type, size_bytes, sha256, object_key, state, text_content, url, title)
             VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14)`,
            [id, transferId, it.clientItemId, idx, it.kind, it.name ?? null, it.mediaType ?? null, it.sizeBytes ?? null, it.sha256 ?? null,
             isFile ? `g/${auth.groupId}/t/${transferId}/${id}` : null, isFile ? 'RESERVED' : 'READY', it.text ?? null, it.url ?? null, it.title ?? null],
          );
        }
        if (anyReady) {
          if (hasFiles) await tx.query('UPDATE transfers SET expires_at = now() + make_interval(secs => $2) WHERE id = $1', [transferId, cfg.retentionSec]);
          await emitEvent(tx, b.recipientDeviceId, 'TRANSFER_UPDATED', transferId);
        }
        return { created: true, view: await loadTransferView(tx, transferId) };
      });

    let result;
    try {
      result = await run();
    } catch (err: any) {
      // 같은 요청이 동시에 들어와 고유 제약에 걸리면 먼저 만들어진 것을 돌려준다.
      if (err.code !== '23505') throw err;
      result = await run();
    }
    reply.status(result.created ? 201 : 200);
    return result.view;
  });

  reg(app, ctx, 'getTransfer', async (req: Req, _reply, auth) => {
    const view = await loadTransferView(db, req.params.id);
    // 보낸 기기와 받는 기기만 볼 수 있다. 그 밖에는 존재 여부도 알리지 않는다.
    if (!view || (view.senderDeviceId !== auth.deviceId && view.recipientDeviceId !== auth.deviceId)) throw notFound();
    return view;
  });

  reg(app, ctx, 'deleteRelayCopy', async (req: Req, _reply, auth) => {
    const pending = await withTx(db, async (tx) => {
      const t = await tx.query('SELECT id, sender_id, recipient_id FROM transfers WHERE id = $1 AND (sender_id = $2 OR recipient_id = $2) FOR UPDATE', [req.params.id, auth.deviceId]);
      if (!t.rows[0]) throw notFound();
      const upd = await tx.query(
        `UPDATE items SET state = CASE WHEN state = 'READY' THEN 'EXPIRED' ELSE 'CANCELED' END,
                cleanup_pending = (object_key IS NOT NULL), text_content = NULL, url = NULL, title = NULL, state_changed_at = now()
          WHERE transfer_id = $1 AND state IN ('RESERVED','UPLOADING','READY')
          RETURNING id, object_key, upload_id`,
        [req.params.id],
      );
      await tx.query('UPDATE transfers SET expires_at = LEAST(expires_at, now()) WHERE id = $1', [req.params.id]);
      if (upd.rowCount) await notifyBoth(tx, t.rows[0]);
      return upd.rows;
    });
    for (const item of pending) if (item.object_key) await cleanupItem(ctx, item);
    return loadTransferView(db, req.params.id);
  });
}
