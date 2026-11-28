// 전송·항목의 상태 전이와 조회에 쓰는 공통 로직.
import type { Ctx } from './app.js';
import type { ItemState, TransferStatus } from './contract.gen.js';
import { iso, withTx, type Db, type Tx } from './db.js';
import { ApiError } from './errors.js';
import { emitEvent } from './events.js';

type Q = Db | Tx;

export const FILE_KINDS = new Set(['PHOTO', 'VIDEO', 'FILE', 'PDF']);
/** 그룹 중계 용량을 차지하는 상태(실패·취소·만료는 예약이 풀린다) */
export const HOLDING_STATES = ['RESERVED', 'UPLOADING', 'VERIFYING', 'READY'];

export function aggregateStatus(states: ItemState[]): TransferStatus {
  const has = (s: ItemState) => states.includes(s);
  if (has('RESERVED') || has('UPLOADING') || has('VERIFYING')) return 'UPLOADING';
  if (states.every((s) => s === 'READY')) return 'READY';
  if (has('READY')) return 'PARTIAL';
  if (has('FAILED')) return 'FAILED';
  if (has('EXPIRED')) return 'EXPIRED';
  return 'CANCELED';
}

export function itemView(i: any, receipt: any | undefined) {
  return {
    id: i.id,
    clientItemId: i.client_item_id,
    kind: i.kind,
    state: i.state,
    name: i.name,
    mediaType: i.media_type,
    sizeBytes: i.size_bytes,
    sha256: i.sha256,
    text: i.text_content,
    url: i.url,
    title: i.title,
    failureCode: i.failure_code,
    receipt: receipt
      ? { itemId: i.id, status: receipt.status, errorCode: receipt.error_code, savedAt: iso(receipt.saved_at), updatedAt: iso(receipt.updated_at) }
      : null,
  };
}

export async function loadTransferViews(q: Q, ids: string[]): Promise<Map<string, any>> {
  const out = new Map<string, any>();
  if (ids.length === 0) return out;
  const { rows: transfers } = await q.query('SELECT * FROM transfers WHERE id = ANY($1::uuid[])', [ids]);
  const { rows: items } = await q.query(
    `SELECT i.*, r.status AS r_status, r.error_code AS r_error_code, r.saved_at AS r_saved_at, r.updated_at AS r_updated_at
       FROM items i LEFT JOIN receipts r ON r.item_id = i.id
      WHERE i.transfer_id = ANY($1::uuid[]) ORDER BY i.transfer_id, i.position`,
    [ids],
  );
  for (const t of transfers) {
    const mine = items.filter((i) => i.transfer_id === t.id);
    out.set(t.id, {
      transferId: t.id,
      senderDeviceId: t.sender_id,
      recipientDeviceId: t.recipient_id,
      clientRequestId: t.client_request_id,
      replyToTransferId: t.reply_to_transfer_id,
      shortcutId: t.shortcut_id,
      status: aggregateStatus(mine.map((i) => i.state)),
      createdAt: iso(t.created_at),
      expiresAt: iso(t.expires_at),
      items: mine.map((i) =>
        itemView(i, i.r_status ? { status: i.r_status, error_code: i.r_error_code, saved_at: i.r_saved_at, updated_at: i.r_updated_at } : undefined),
      ),
    });
  }
  return out;
}

export async function loadTransferView(q: Q, id: string): Promise<any> {
  return (await loadTransferViews(q, [id])).get(id);
}

/** 항목과 소속 전송을 함께 읽는다. 호출자가 접근 권한을 확인한다. */
export async function loadItem(q: Q, itemId: string, forUpdate = false): Promise<any | undefined> {
  const { rows } = await q.query(
    `SELECT i.*, t.sender_id, t.recipient_id, t.group_id, t.expires_at AS transfer_expires_at, t.created_at AS transfer_created_at
       FROM items i JOIN transfers t ON t.id = i.transfer_id WHERE i.id = $1 ${forUpdate ? 'FOR UPDATE OF i' : ''}`,
    [itemId],
  );
  return rows[0];
}

export async function notifyBoth(tx: Tx, transfer: { id: string; sender_id: string; recipient_id: string }): Promise<void> {
  await emitEvent(tx, transfer.recipient_id, 'TRANSFER_UPDATED', transfer.id);
  await emitEvent(tx, transfer.sender_id, 'TRANSFER_UPDATED', transfer.id);
}

export async function groupUsedBytes(q: Q, groupId: string): Promise<number> {
  const { rows } = await q.query(
    `SELECT COALESCE(sum(i.size_bytes), 0)::bigint AS used
       FROM items i JOIN transfers t ON t.id = i.transfer_id
      WHERE t.group_id = $1 AND i.state = ANY($2) AND i.object_key IS NOT NULL`,
    [groupId, HOLDING_STATES],
  );
  return rows[0].used;
}

/** 저장소에 남은 객체·미완료 업로드를 지운다. 실패하면 cleanup_pending 이 남아 다음에 다시 시도한다. */
export async function cleanupItem(ctx: Ctx, item: { id: string; object_key: string | null; upload_id: string | null }): Promise<boolean> {
  try {
    if (item.object_key) {
      if (item.upload_id) await ctx.store.abortMultipart(item.object_key, item.upload_id);
      await ctx.store.delete(item.object_key);
    }
    await ctx.db.query('UPDATE items SET cleanup_pending = false WHERE id = $1', [item.id]);
    return true;
  } catch {
    return false;
  }
}

/**
 * 업로드를 마무리하고 서버가 크기와 SHA-256을 스트리밍으로 검증한다.
 * 한 번에 한 요청만 VERIFYING 을 잡으며, 중복 호출은 현재 상태를 돌려받는다.
 * 도중에 죽어 VERIFYING 에 멈춘 항목은 staleSec 이 지나면 다시 잡을 수 있다.
 */
export async function finalizeUpload(ctx: Ctx, itemId: string, staleSec = 90): Promise<{ state: ItemState; claimed: boolean }> {
  const { db, store } = ctx;
  const claim = await db.query(
    `UPDATE items SET state = 'VERIFYING', state_changed_at = now()
      WHERE id = $1 AND (state = 'UPLOADING' OR (state = 'VERIFYING' AND state_changed_at < now() - make_interval(secs => $2)))
      RETURNING *`,
    [itemId, staleSec],
  );
  const item = claim.rows[0];
  if (!item) {
    const cur = await db.query('SELECT state FROM items WHERE id = $1', [itemId]);
    return { state: cur.rows[0]?.state, claimed: false };
  }
  const key: string = item.object_key;
  const backToUploading = async (message: string): Promise<never> => {
    await db.query(`UPDATE items SET state = 'UPLOADING', state_changed_at = now() WHERE id = $1 AND state = 'VERIFYING'`, [itemId]);
    throw new ApiError(409, 'UPLOAD_INCOMPLETE', message, true);
  };

  if (item.size_bytes === 0) {
    await store.putEmpty(key, item.media_type);
  } else {
    const parts = item.upload_id ? await store.listParts(key, item.upload_id) : null;
    if (parts === null) {
      // 업로드가 저장소에 없다: 이전 시도에서 이미 합쳐졌는지 객체로 확인한다.
      if (!(await store.head(key))) return backToUploading('업로드한 조각을 찾을 수 없습니다. 다시 올려 주세요.');
    } else {
      const expectedCount = Math.ceil(item.size_bytes / ctx.cfg.partSizeBytes);
      const contiguous = parts.length === expectedCount && parts.every((p, idx) => p.partNumber === idx + 1);
      const total = parts.reduce((sum, p) => sum + p.sizeBytes, 0);
      if (!contiguous || total !== item.size_bytes) return backToUploading('아직 올라오지 않은 조각이 있습니다.');
      await store.completeMultipart(key, item.upload_id, parts);
    }
  }

  // ETag 는 전체 파일 해시가 아니므로 객체를 직접 읽어 검증한다.
  const actual = await store.hashObject(key);
  if (actual.sizeBytes !== item.size_bytes || actual.sha256 !== item.sha256) {
    await withTx(db, async (tx) => {
      await tx.query(
        `UPDATE items SET state = 'FAILED', failure_code = 'HASH_MISMATCH', cleanup_pending = true, upload_id = NULL, state_changed_at = now()
          WHERE id = $1 AND state = 'VERIFYING'`,
        [itemId],
      );
      const t = await tx.query('SELECT id, sender_id, recipient_id FROM transfers WHERE id = $1', [item.transfer_id]);
      await emitEvent(tx, t.rows[0].sender_id, 'TRANSFER_UPDATED', t.rows[0].id);
    });
    await cleanupItem(ctx, { id: itemId, object_key: key, upload_id: null });
    return { state: 'FAILED', claimed: true };
  }

  await withTx(db, async (tx) => {
    const upd = await tx.query(
      `UPDATE items SET state = 'READY', upload_id = NULL, state_changed_at = now() WHERE id = $1 AND state = 'VERIFYING' RETURNING transfer_id`,
      [itemId],
    );
    if (!upd.rows[0]) return;
    // 받을 수 있게 된 시점부터 보관 기간을 센다.
    const t = await tx.query(
      `UPDATE transfers SET expires_at = now() + make_interval(secs => $2) WHERE id = $1 RETURNING id, sender_id, recipient_id`,
      [item.transfer_id, ctx.cfg.retentionSec],
    );
    await notifyBoth(tx, t.rows[0]);
  });
  return { state: 'READY', claimed: true };
}
