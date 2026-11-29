import { PRIVACY_HTML } from './privacy.js';
import Fastify, { type FastifyInstance, type FastifyReply, type FastifyRequest } from 'fastify';
import websocket from '@fastify/websocket';
import type { Config } from './config.js';
import { Contract } from './contract.js';
import { createPool, type Db } from './db.js';
import { ApiError, deviceRevoked, unauthorized } from './errors.js';
import { EventHub } from './events.js';
import { createPush } from './push.js';
import { RateLimiter } from './ratelimit.js';
import { verifyAccessToken } from './security.js';
import { ObjectStore } from './store.js';
import { pairingRoutes } from './routes/pairing.js';
import { authRoutes } from './routes/auth.js';
import { deviceRoutes } from './routes/devices.js';
import { transferRoutes } from './routes/transfers.js';
import { uploadRoutes } from './routes/uploads.js';
import { inboxRoutes } from './routes/inbox.js';

export interface Auth {
  deviceId: string;
  groupId: string;
  sessionId: string;
}

export interface Ctx {
  cfg: Config;
  db: Db;
  store: ObjectStore;
  contract: Contract;
  limiter: RateLimiter;
  hub: EventHub;
}

declare module 'fastify' {
  interface FastifyRequest {
    auth?: Auth;
  }
}

export interface Req {
  body: any;
  params: any;
  query: any;
  headers: FastifyRequest["headers"];
  ip: string;
  id: string;
  log: FastifyRequest["log"];
}
export type Handler = (req: Req, reply: FastifyReply, auth: Auth) => Promise<unknown>;

const UUID_PARAM = {
  type: 'object',
  required: ['id'],
  properties: { id: { type: 'string', format: 'uuid' } },
};

/** 토큰을 검증하고, 매 요청마다 기기 해제·세션 폐기 여부를 DB에서 확인한다. */
export async function authenticate(ctx: Ctx, token: string): Promise<Auth> {
  const claims = verifyAccessToken(ctx.cfg.serverSecret, token);
  if (!claims) throw unauthorized();
  const { rows } = await ctx.db.query(
    `SELECT d.revoked_at AS device_revoked, s.revoked_at AS session_revoked, d.group_id,
            (d.last_seen_at IS NULL OR d.last_seen_at < now() - interval '60 seconds') AS stale
       FROM sessions s JOIN devices d ON d.id = s.device_id
      WHERE s.id = $1 AND d.id = $2`,
    [claims.sid, claims.did],
  );
  const row = rows[0];
  if (!row || row.group_id !== claims.gid) throw unauthorized();
  if (row.device_revoked) throw deviceRevoked();
  if (row.session_revoked) throw unauthorized();
  if (row.stale) await ctx.db.query('UPDATE devices SET last_seen_at = now() WHERE id = $1', [claims.did]);
  return { deviceId: claims.did, groupId: claims.gid, sessionId: claims.sid };
}

function bearer(req: FastifyRequest): string | null {
  const h = req.headers.authorization;
  if (!h || !h.startsWith('Bearer ')) return null;
  return h.slice(7).trim() || null;
}

/** 계약의 operationId 로 라우트를 등록한다. 경로·메서드·요청 스키마는 계약에서 가져온다. */
export function reg(app: FastifyInstance, ctx: Ctx, operationId: string, handler: Handler): void {
  const op = ctx.contract.op(operationId);
  const url = '/v1' + op.path.replace(/\{(\w+)\}/g, ':$1');
  const schema: Record<string, unknown> = {};
  if (op.body) schema.body = op.body;
  if (op.querystring) schema.querystring = op.querystring;
  if (op.path.includes('{id}')) schema.params = UUID_PARAM;
  app.route({
    method: op.method as 'GET',
    url,
    schema,
    config: { operationId },
    preHandler: async (req) => {
      const token = bearer(req);
      if (op.secured && !(op.optionalAuth && !token)) {
        if (!token) throw unauthorized();
        req.auth = await authenticate(ctx, token);
      }
    },
    handler: (req, reply) => handler(req as unknown as Req, reply, req.auth as Auth),
  });
}

export interface BuiltApp {
  app: FastifyInstance;
  ctx: Ctx;
  close: () => Promise<void>;
}

export async function buildApp(cfg: Config, overrides: Partial<Pick<Ctx, 'limiter'>> = {}): Promise<BuiltApp> {
  const app = Fastify({
    logger: {
      level: cfg.logLevel,
      // 토큰과 비밀값이 로그에 남지 않게 한다. 요청·응답 본문은 기록하지 않는다.
      redact: ['req.headers.authorization', 'req.headers["x-request-secret"]', 'req.headers.cookie'],
    },
    trustProxy: cfg.trustProxy,
    bodyLimit: 512 * 1024,
    genReqId: (() => {
      let n = 0;
      return () => `req-${Date.now().toString(36)}-${(n++).toString(36)}`;
    })(),
    ajv: { customOptions: { strict: false, removeAdditional: false, coerceTypes: true, allErrors: true } },
  });

  const db = createPool(cfg.databaseUrl);
  const store = new ObjectStore(cfg.s3);
  const push = createPush(cfg);
  const hub = new EventHub(cfg.databaseUrl, db, push, app.log);
  const ctx: Ctx = { cfg, db, store, contract: new Contract(), limiter: overrides.limiter ?? new RateLimiter(), hub };

  app.setErrorHandler((err: any, req, reply) => {
    if (err instanceof ApiError) {
      if (err.extra.retryAfterSec) reply.header('Retry-After', String(err.extra.retryAfterSec));
      return reply.status(err.status).send({
        code: err.code,
        message: err.message,
        requestId: req.id,
        retryable: err.retryable,
        ...(err.extra.fields ? { fields: err.extra.fields } : {}),
      });
    }
    if (err.validation) {
      return reply.status(400).send({
        code: 'VALIDATION_FAILED',
        message: '입력값을 확인해 주세요.',
        requestId: req.id,
        retryable: false,
        fields: (err.validation as { instancePath: string; message?: string; params?: Record<string, unknown> }[]).map((v) => ({
          path: v.instancePath || `/${String(v.params?.missingProperty ?? v.params?.additionalProperty ?? '')}`,
          message: v.message ?? 'invalid',
        })),
      });
    }
    if (err.statusCode === 413) {
      return reply.status(413).send({ code: 'TOO_LARGE', message: '요청이 너무 큽니다.', requestId: req.id, retryable: false });
    }
    if (typeof err.statusCode === 'number' && err.statusCode >= 400 && err.statusCode < 500) {
      return reply.status(err.statusCode).send({ code: 'VALIDATION_FAILED', message: '요청 형식이 올바르지 않습니다.', requestId: req.id, retryable: false });
    }
    req.log.error({ err: { message: err.message, stack: err.stack } }, '처리 중 오류');
    return reply.status(500).send({ code: 'INTERNAL', message: '서버 오류입니다. 잠시 후 다시 시도해 주세요.', requestId: req.id, retryable: true });
  });
  app.setNotFoundHandler((req, reply) =>
    reply.status(404).send({ code: 'NOT_FOUND', message: '항목을 찾을 수 없습니다.', requestId: req.id, retryable: false }),
  );

  await app.register(websocket, { options: { maxPayload: 4096 } });

  // 스토어 제출용 공개 개인정보처리방침
  app.get('/privacy', async (_req, reply) => reply.type('text/html; charset=utf-8').send(PRIVACY_HTML));

  app.get('/healthz', async () => {
    await db.query('SELECT 1');
    return { ok: true };
  });

  // 실시간 신호. 토큰을 URL에 넣지 않도록 첫 메시지로 인증한다.
  app.get('/v1/events', { websocket: true }, (socket) => {
    let authed = false;
    const timer = setTimeout(() => {
      if (!authed) socket.close(4401, 'auth timeout');
    }, 10_000);
    socket.on('message', (raw: Buffer) => {
      if (authed) return;
      void (async () => {
        try {
          const msg = JSON.parse(raw.toString('utf8')) as { token?: string };
          const auth = await authenticate(ctx, String(msg.token ?? ''));
          authed = true;
          clearTimeout(timer);
          hub.attach(auth.deviceId, socket);
          socket.send(JSON.stringify({ kind: 'HELLO' }));
        } catch {
          socket.close(4401, 'unauthorized');
        }
      })();
    });
    socket.on('close', () => clearTimeout(timer));
  });

  pairingRoutes(app, ctx);
  authRoutes(app, ctx);
  deviceRoutes(app, ctx);
  transferRoutes(app, ctx);
  uploadRoutes(app, ctx);
  inboxRoutes(app, ctx);

  await hub.start();

  return {
    app,
    ctx,
    close: async () => {
      await hub.stop();
      await app.close();
      store.destroy();
      await db.end();
    },
  };
}
