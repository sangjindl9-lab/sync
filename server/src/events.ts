// outbox 이벤트 기록과 실시간 전달.
// - 이벤트는 상태 변경과 같은 트랜잭션에서 outbox_events 에 쌓는다.
// - 커밋되면 PostgreSQL NOTIFY 로 서버 프로세스들에 알리고, 접속 중인 기기에는
//   식별자만 담은 신호를 보낸다. 내용은 기기가 GET /inbox 로 당겨 간다.
import pg from 'pg';
import type { WebSocket } from 'ws';
import type { EventKind } from './contract.gen.js';
import type { Db, Tx } from './db.js';
import type { PushSender } from './push.js';

const CHANNEL = 'baroieum_events';

/** 같은 기기로 가는 이벤트가 id 순서대로 커밋되도록 기기별 잠금을 잡고 기록한다. */
export async function emitEvent(tx: Tx, recipientId: string, kind: EventKind, transferId: string | null): Promise<void> {
  await tx.query('SELECT pg_advisory_xact_lock(727002, hashtext($1))', [recipientId]);
  await tx.query('INSERT INTO outbox_events(recipient_id, transfer_id, kind) VALUES ($1, $2, $3)', [recipientId, transferId, kind]);
  await tx.query('SELECT pg_notify($1, $2)', [CHANNEL, JSON.stringify({ d: recipientId, t: transferId, k: kind })]);
}

export class EventHub {
  private sockets = new Map<string, Set<WebSocket>>();
  private listener?: pg.Client;
  private closed = false;

  constructor(
    private readonly databaseUrl: string,
    private readonly db: Db,
    private readonly push: PushSender,
    private readonly log: { warn: (obj: object, msg: string) => void },
  ) {}

  async start(): Promise<void> {
    const client = new pg.Client({ connectionString: this.databaseUrl });
    client.on('notification', (msg) => {
      if (!msg.payload) return;
      try {
        const { d, t, k } = JSON.parse(msg.payload) as { d: string; t: string | null; k: EventKind };
        this.deliver(d, t, k);
      } catch {
        /* 형식이 다른 알림은 무시 */
      }
    });
    client.on('error', (err) => {
      if (this.closed) return;
      this.log.warn({ err: err.message }, 'LISTEN 연결이 끊겨 다시 연결합니다');
      setTimeout(() => void this.start().catch(() => undefined), 2000).unref();
    });
    await client.connect();
    await client.query(`LISTEN ${CHANNEL}`);
    this.listener = client;
  }

  attach(deviceId: string, socket: WebSocket): void {
    let set = this.sockets.get(deviceId);
    if (!set) this.sockets.set(deviceId, (set = new Set()));
    set.add(socket);
    socket.on('close', () => {
      set.delete(socket);
      if (set.size === 0) this.sockets.delete(deviceId);
    });
  }

  /** 해제된 기기의 실시간 연결을 끊는다. */
  disconnect(deviceId: string): void {
    for (const s of this.sockets.get(deviceId) ?? []) s.close(4401, 'revoked');
  }

  private deliver(deviceId: string, transferId: string | null, kind: EventKind): void {
    const set = this.sockets.get(deviceId);
    const payload = JSON.stringify({ kind, transferId });
    if (set && set.size > 0) {
      for (const s of set) if (s.readyState === s.OPEN) s.send(payload);
      return;
    }
    // 접속해 있지 않으면 푸시(설정된 경우)로 식별자만 보낸다.
    if (kind === 'TRANSFER_UPDATED' || kind === 'PAIRING_REQUESTED') {
      void this.db
        .query('SELECT push_provider, push_token FROM devices WHERE id = $1 AND revoked_at IS NULL', [deviceId])
        .then((r) => {
          const row = r.rows[0];
          if (row?.push_provider === 'fcm' && row.push_token) return this.push.send(row.push_token, { kind, transferId });
          return undefined;
        })
        .catch((err: Error) => this.log.warn({ err: err.message }, '푸시 전송 실패'));
    }
  }

  async stop(): Promise<void> {
    this.closed = true;
    for (const set of this.sockets.values()) for (const s of set) s.close(1001, 'shutdown');
    await this.listener?.end().catch(() => undefined);
  }
}
