// 만료된 중계 파일과 미완료 업로드 정리. 주기적으로 실행하며 여러 번 실행해도 안전하다.
import type { Ctx } from './app.js';
import { cleanupItem, finalizeUpload, notifyBoth } from './core.js';
import { withTx } from './db.js';

export interface SweepResult {
  expiredIncomplete: number;
  expiredReady: number;
  reverified: number;
  cleaned: number;
  cleanupFailed: number;
}

export async function sweep(ctx: Ctx): Promise<SweepResult> {
  const { db, cfg } = ctx;
  const result: SweepResult = { expiredIncomplete: 0, expiredReady: 0, reverified: 0, cleaned: 0, cleanupFailed: 0 };

  await withTx(db, async (tx) => {
    // 1) 시작 후 기한 안에 끝내지 못한 업로드 → 예약 해제
    const incomplete = await tx.query(
      `UPDATE items i SET state = 'EXPIRED', cleanup_pending = (i.object_key IS NOT NULL), state_changed_at = now()
         FROM transfers t
        WHERE t.id = i.transfer_id AND i.state IN ('RESERVED','UPLOADING')
          AND t.created_at < now() - make_interval(secs => $1)
        RETURNING t.id AS id, t.sender_id, t.recipient_id`,
      [cfg.incompleteUploadSec],
    );
    // 2) 보관 기간이 지난 중계본 → 만료(텍스트·링크 내용도 지운다)
    const ready = await tx.query(
      `UPDATE items i SET state = 'EXPIRED', cleanup_pending = (i.object_key IS NOT NULL),
              text_content = NULL, url = NULL, title = NULL, state_changed_at = now()
         FROM transfers t
        WHERE t.id = i.transfer_id AND i.state = 'READY' AND t.expires_at <= now()
        RETURNING t.id AS id, t.sender_id, t.recipient_id`,
    );
    result.expiredIncomplete = incomplete.rowCount ?? 0;
    result.expiredReady = ready.rowCount ?? 0;
    const seen = new Set<string>();
    for (const t of [...incomplete.rows, ...ready.rows]) {
      if (seen.has(t.id)) continue;
      seen.add(t.id);
      await notifyBoth(tx, t);
    }
  });

  // 3) 검증 도중 멈춘 항목을 다시 검증한다.
  const stuck = await db.query(`SELECT id FROM items WHERE state = 'VERIFYING' AND state_changed_at < now() - interval '90 seconds'`);
  for (const row of stuck.rows) {
    try {
      const r = await finalizeUpload(ctx, row.id);
      if (r.claimed) result.reverified += 1;
    } catch {
      /* 다음 주기에 다시 시도 */
    }
  }

  // 4) 저장소 객체·미완료 업로드 삭제(실패하면 표시가 남아 다음에 재시도)
  const pending = await db.query(`SELECT id, object_key, upload_id FROM items WHERE cleanup_pending LIMIT 500`);
  for (const item of pending.rows) {
    if (await cleanupItem(ctx, item)) result.cleaned += 1;
    else result.cleanupFailed += 1;
  }

  // 5) 오래된 부수 기록
  await db.query(`DELETE FROM auth_challenges WHERE expires_at < now() - interval '1 hour'`);
  await db.query(`DELETE FROM pairing_invites WHERE expires_at < now() - interval '1 day'`);
  await db.query(`DELETE FROM sessions WHERE expires_at < now() - interval '7 days'`);
  await db.query(`DELETE FROM outbox_events WHERE created_at < now() - interval '30 days'`);
  ctx.limiter.prune();
  return result;
}

export function startSweeper(ctx: Ctx, log: { info: (o: object, m: string) => void; error: (o: object, m: string) => void }): () => void {
  let running = false;
  const tick = async () => {
    if (running) return;
    running = true;
    try {
      const r = await sweep(ctx);
      if (r.expiredIncomplete || r.expiredReady || r.cleaned || r.cleanupFailed || r.reverified) log.info({ ...r }, '정리 완료');
    } catch (err) {
      log.error({ err: (err as Error).message }, '정리 실패');
    } finally {
      running = false;
    }
  };
  const timer = setInterval(() => void tick(), ctx.cfg.sweepIntervalSec * 1000);
  timer.unref();
  void tick();
  return () => clearInterval(timer);
}
