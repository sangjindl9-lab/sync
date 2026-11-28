import type { FastifyInstance } from 'fastify';
import { type Auth, type Ctx, type Req, reg } from '../app.js';
import { cleanupItem, finalizeUpload, itemView, loadItem } from '../core.js';
import { withTx } from '../db.js';
import { ApiError, notFound } from '../errors.js';
import { emitEvent } from '../events.js';


export function uploadRoutes(app: FastifyInstance, ctx: Ctx): void {
  const { db, cfg, store } = ctx;

  const partCount = (size: number) => Math.ceil(size / cfg.partSizeBytes);

  /** 업로드는 보낸 기기만 다룰 수 있다. */
  function assertSender(item: any, auth: Auth): void {
    if (!item || item.sender_id !== auth.deviceId || !item.object_key) throw notFound();
  }

  function assertOpen(item: any): void {
    if (item.state === 'EXPIRED') throw new ApiError(410, 'ITEM_EXPIRED', '보관 기간이 지나 만료된 항목입니다. 다시 보내 주세요.');
    if (item.state === 'FAILED' && item.failure_code === 'HASH_MISMATCH') {
      throw new ApiError(422, 'HASH_MISMATCH', '올라온 파일이 원본과 다릅니다. 다시 보내 주세요.');
    }
    if (item.state === 'CANCELED' || item.state === 'FAILED') throw new ApiError(409, 'CONFLICT', '취소되었거나 실패한 항목입니다. 다시 보내 주세요.');
  }

  async function status(item: any) {
    let uploaded: { partNumber: number; sizeBytes: number }[] = [];
    if (item.state === 'UPLOADING' && item.upload_id) {
      const parts = await store.listParts(item.object_key, item.upload_id);
      uploaded = (parts ?? []).map((p) => ({ partNumber: p.partNumber, sizeBytes: p.sizeBytes }));
    }
    return {
      itemId: item.id,
      state: item.state,
      partSizeBytes: cfg.partSizeBytes,
      partCount: partCount(item.size_bytes),
      partConcurrency: cfg.partConcurrency,
      uploadedParts: uploaded,
    };
  }

  reg(app, ctx, 'startUpload', async (req: Req, _reply, auth) => {
    const item = await withTx(db, async (tx) => {
      const it = await loadItem(tx, req.params.id, true);
      assertSender(it, auth);
      assertOpen(it);
      if (it.state !== 'RESERVED') return it; // 이미 시작한 업로드를 그대로 돌려준다
      const uploadId = it.size_bytes === 0 ? null : await store.createMultipart(it.object_key, it.media_type);
      await tx.query(`UPDATE items SET state = 'UPLOADING', upload_id = $2, state_changed_at = now() WHERE id = $1`, [it.id, uploadId]);
      return { ...it, state: 'UPLOADING', upload_id: uploadId };
    });
    return status(item);
  });

  reg(app, ctx, 'getUpload', async (req: Req, _reply, auth) => {
    const item = await loadItem(db, req.params.id);
    assertSender(item, auth);
    return status(item);
  });

  reg(app, ctx, 'signUploadParts', async (req: Req, _reply, auth) => {
    const item = await loadItem(db, req.params.id);
    assertSender(item, auth);
    assertOpen(item);
    if (item.state !== 'UPLOADING' || !item.upload_id) throw new ApiError(409, 'CONFLICT', '업로드를 먼저 시작해 주세요.');
    const max = partCount(item.size_bytes);
    const numbers = [...new Set<number>(req.body.partNumbers as number[])];
    if (numbers.some((n) => n > max)) {
      throw new ApiError(400, 'VALIDATION_FAILED', '입력값을 확인해 주세요.', false, { fields: [{ path: '/partNumbers', message: `파트 번호는 ${max} 이하여야 합니다` }] });
    }
    const expiresAt = new Date(Date.now() + cfg.partUrlTtlSec * 1000).toISOString();
    return {
      parts: await Promise.all(
        numbers.map(async (n) => ({ partNumber: n, url: await store.signPart(item.object_key, item.upload_id, n, cfg.partUrlTtlSec), expiresAt })),
      ),
    };
  });

  reg(app, ctx, 'completeUpload', async (req: Req, reply, auth) => {
    const before = await loadItem(db, req.params.id);
    assertSender(before, auth);
    assertOpen(before);
    if (before.state === 'RESERVED') throw new ApiError(409, 'UPLOAD_INCOMPLETE', '업로드를 먼저 시작해 주세요.', true);
    if (before.state === 'UPLOADING' || before.state === 'VERIFYING') {
      const result = await finalizeUpload(ctx, before.id);
      if (!result.claimed && result.state === 'VERIFYING') reply.status(202);
    }
    const after = await loadItem(db, req.params.id);
    assertOpen(after);
    return itemView(after, undefined);
  });

  reg(app, ctx, 'cancelUpload', async (req: Req, _reply, auth) => {
    const item = await withTx(db, async (tx) => {
      const it = await loadItem(tx, req.params.id, true);
      assertSender(it, auth);
      if (it.state === 'CANCELED') return it;
      if (it.state === 'READY') throw new ApiError(409, 'CONFLICT', '이미 받을 수 있는 상태입니다. 중계본 삭제를 사용해 주세요.');
      if (it.state !== 'RESERVED' && it.state !== 'UPLOADING') throw new ApiError(409, 'CONFLICT', '지금은 취소할 수 없는 상태입니다.');
      await tx.query(`UPDATE items SET state = 'CANCELED', cleanup_pending = true, state_changed_at = now() WHERE id = $1`, [it.id]);
      await emitEvent(tx, it.recipient_id, 'TRANSFER_UPDATED', it.transfer_id);
      return { ...it, state: 'CANCELED', needsCleanup: true };
    });
    if (item.needsCleanup) await cleanupItem(ctx, item);
    return itemView(item, undefined);
  });
}
