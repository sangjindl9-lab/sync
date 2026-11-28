// 테스트 공통 도구. 실제 PostgreSQL과 S3 호환 저장소(로컬 에뮬레이터)를 사용한다.
//   TEST_DATABASE_URL  예) postgres://baroieum@127.0.0.1:55432/postgres  (DB 생성 권한 필요)
//   TEST_S3_ENDPOINT   예) http://127.0.0.1:59000
import { Ajv, type ValidateFunction } from 'ajv';
import addFormatsModule from 'ajv-formats';
import assert from 'node:assert/strict';
import { createHash, generateKeyPairSync, randomBytes, randomUUID, sign, type KeyObject } from 'node:crypto';
import pg from 'pg';
import { buildApp, type BuiltApp } from '../src/app.js';
import { loadConfig, type Config } from '../src/config.js';
import { migrate } from '../src/migrate.js';
import { authMessage } from '../src/security.js';

const addFormats = (addFormatsModule as any).default ?? addFormatsModule;

const ADMIN_URL = process.env.TEST_DATABASE_URL ?? 'postgres://baroieum@127.0.0.1:55432/postgres';
const S3_ENDPOINT = process.env.TEST_S3_ENDPOINT ?? 'http://127.0.0.1:59000';

export const MiB = 1024 * 1024;

export interface Harness extends BuiltApp {
  cfg: Config;
  api: Api;
  dispose: () => Promise<void>;
}

export interface Res<T = any> {
  status: number;
  body: T;
  headers: Record<string, string | string[] | number | undefined>;
}

export class Api {
  private validators = new Map<string, ValidateFunction>();
  private ajv = addFormats(new Ajv({ strict: false, allErrors: true }));

  constructor(private readonly h: BuiltApp) {}

  /** operationId 로 호출하고, 응답을 OpenAPI 스키마로 검증한다(계약 테스트). */
  async call(operationId: string, opts: { token?: string; id?: string; body?: unknown; query?: Record<string, string>; headers?: Record<string, string>; ip?: string } = {}): Promise<Res> {
    const op = this.h.ctx.contract.op(operationId);
    let url = '/v1' + op.path.replace('{id}', opts.id ?? '');
    if (opts.query) url += '?' + new URLSearchParams(opts.query).toString();
    const res = await this.h.app.inject({
      method: op.method as 'GET',
      url,
      remoteAddress: opts.ip ?? '10.0.0.1',
      headers: { ...(opts.token ? { authorization: `Bearer ${opts.token}` } : {}), ...(opts.headers ?? {}) },
      payload: opts.body as object | undefined,
    });
    const body = res.body ? JSON.parse(res.body) : undefined;
    this.validate(operationId, res.statusCode, body);
    return { status: res.statusCode, body, headers: res.headers };
  }

  private validate(operationId: string, status: number, body: unknown): void {
    const key = `${operationId}:${status}`;
    let fn = this.validators.get(key);
    if (!fn) {
      const contract = this.h.ctx.contract;
      const op = contract.op(operationId);
      const responses = (contract.doc.paths as any)[op.path][op.method.toLowerCase()].responses;
      const declared = responses[String(status)] ?? responses.default;
      assert.ok(declared, `${operationId}: 계약에 없는 상태 코드 ${status}`);
      if (status >= 400) assert.ok(!responses[String(status)], '오류는 default 응답 형식을 따라야 한다');
      const schema = (contract.deref(declared) as any).content['application/json'].schema;
      fn = this.ajv.compile(schema) as ValidateFunction;
      this.validators.set(key, fn);
    }
    assert.ok(fn(body), `${key} 응답이 계약과 다름: ${JSON.stringify(fn.errors)}\n${JSON.stringify(body)}`);
  }
}

export async function createHarness(overrides: Record<string, string> = {}): Promise<Harness> {
  const dbName = `baroieum_t_${randomBytes(6).toString('hex')}`;
  const admin = new pg.Client({ connectionString: ADMIN_URL });
  await admin.connect();
  await admin.query(`CREATE DATABASE ${dbName}`);
  await admin.end();
  const url = new URL(ADMIN_URL);
  url.pathname = `/${dbName}`;
  const cfg = loadConfig({
    DATABASE_URL: url.toString(),
    SERVER_SECRET: 'test-secret-test-secret-test-secret-0123',
    S3_ENDPOINT,
    S3_BUCKET: `t-${dbName.replace(/_/g, '-')}`,
    S3_ACCESS_KEY_ID: 'test',
    S3_SECRET_ACCESS_KEY: 'testtest',
    PART_SIZE_BYTES: String(5 * MiB),
    LOG_LEVEL: 'silent',
    ...overrides,
  });
  const built = await buildApp(cfg);
  await migrate(built.ctx.db);
  await built.ctx.store.ensureBucket();
  await built.app.ready();
  return {
    ...built,
    cfg,
    api: new Api(built),
    dispose: async () => {
      await built.close();
      const a = new pg.Client({ connectionString: ADMIN_URL });
      await a.connect();
      await a.query(`DROP DATABASE IF EXISTS ${dbName} WITH (FORCE)`);
      await a.end();
    },
  };
}

/** 테스트용 가상 기기: 실제 앱처럼 Ed25519 키를 만들고 API만으로 동작한다. */
export class TestDevice {
  readonly privateKey: KeyObject;
  readonly publicKey: string;
  readonly installId = randomBytes(16).toString('base64url');
  id = '';
  groupId = '';
  token = '';
  refreshToken = '';

  constructor(
    private readonly h: Harness,
    readonly label: string,
    readonly platform: string,
    readonly formFactor: string,
    readonly ip = '10.0.0.1',
  ) {
    const pair = generateKeyPairSync('ed25519');
    this.privateKey = pair.privateKey;
    this.publicKey = (pair.publicKey.export({ format: 'der', type: 'spki' }) as Buffer).subarray(12).toString('base64url');
  }

  get identity() {
    return { publicKey: this.publicKey, platform: this.platform, formFactor: this.formFactor, label: this.label, installId: this.installId };
  }

  async createGroup(): Promise<this> {
    const res = await this.h.api.call('createGroup', { body: this.identity, ip: this.ip });
    assert.equal(res.status, 201);
    this.id = res.body.device.id;
    this.groupId = res.body.groupId;
    await this.login();
    return this;
  }

  signChallenge(challengeId: string, nonce: string, key: KeyObject = this.privateKey): string {
    return sign(null, Buffer.from(authMessage(challengeId, nonce)), key).toString('base64url');
  }

  async login(): Promise<Res> {
    const ch = await this.h.api.call('createChallenge', { body: { deviceId: this.id }, ip: this.ip });
    if (ch.status !== 201) return ch;
    const res = await this.h.api.call('createToken', {
      body: { challengeId: ch.body.challengeId, deviceId: this.id, signature: this.signChallenge(ch.body.challengeId, ch.body.nonce) },
      ip: this.ip,
    });
    if (res.status === 200) {
      this.token = res.body.accessToken;
      this.refreshToken = res.body.refreshToken;
    }
    return res;
  }

  /** 기존 기기(approver)의 초대로 그룹에 들어간다. */
  async joinVia(approver: TestDevice, mode: 'qr' | 'code' = 'qr'): Promise<this> {
    const invite = await this.h.api.call('createInvite', { token: approver.token });
    assert.equal(invite.status, 201);
    const secret = new URL(invite.body.qrPayload).searchParams.get('s')!;
    const req = await this.h.api.call('createPairingRequest', {
      body: { ...this.identity, ...(mode === 'qr' ? { secret } : { code: invite.body.manualCode }) },
      ip: this.ip,
    });
    assert.equal(req.status, 201, JSON.stringify(req.body));
    const approved = await this.h.api.call('approvePairingRequest', { token: approver.token, id: req.body.requestId });
    assert.equal(approved.status, 200, JSON.stringify(approved.body));
    const polled = await this.h.api.call('getPairingRequest', { id: req.body.requestId, headers: { 'x-request-secret': req.body.requestSecret }, ip: this.ip });
    assert.equal(polled.body.status, 'APPROVED');
    this.id = polled.body.deviceId;
    this.groupId = polled.body.groupId;
    const login = await this.login();
    assert.equal(login.status, 200);
    return this;
  }

  call(operationId: string, opts: { id?: string; body?: unknown; query?: Record<string, string> } = {}): Promise<Res> {
    return this.h.api.call(operationId, { ...opts, token: this.token, ip: this.ip });
  }
}

export const sha256 = (buf: Buffer): string => createHash('sha256').update(buf).digest('hex');

export function fileItem(name: string, data: Buffer, kind = 'FILE', mediaType = 'application/octet-stream') {
  return { clientItemId: randomUUID(), kind, name, mediaType, sizeBytes: data.length, sha256: sha256(data) };
}

/** 실제 앱의 업로드 순서를 그대로 따른다: 시작 → 파트 URL → PUT → 완료 */
export async function uploadAll(h: Harness, sender: TestDevice, itemId: string, data: Buffer, opts: { skipParts?: number[]; complete?: boolean } = {}): Promise<Res> {
  const start = await sender.call('startUpload', { id: itemId });
  assert.equal(start.status, 200, JSON.stringify(start.body));
  const { partSizeBytes, partCount } = start.body;
  const done = new Set<number>(start.body.uploadedParts.map((p: any) => p.partNumber));
  const todo = Array.from({ length: partCount }, (_, i) => i + 1).filter((n) => !done.has(n) && !(opts.skipParts ?? []).includes(n));
  if (todo.length) {
    const signed = await sender.call('signUploadParts', { id: itemId, body: { partNumbers: todo } });
    assert.equal(signed.status, 200, JSON.stringify(signed.body));
    for (const p of signed.body.parts) {
      const chunk = data.subarray((p.partNumber - 1) * partSizeBytes, p.partNumber * partSizeBytes);
      const put = await fetch(p.url, { method: 'PUT', body: chunk });
      assert.equal(put.status, 200, await put.text());
    }
  }
  if (opts.complete === false) return start;
  return sender.call('completeUpload', { id: itemId });
}

export async function sendFiles(h: Harness, sender: TestDevice, recipient: TestDevice, files: { name: string; data: Buffer; kind?: string }[], extra: Record<string, unknown> = {}): Promise<Res> {
  const res = await sender.call('createTransfer', {
    body: { recipientDeviceId: recipient.id, clientRequestId: randomUUID(), items: files.map((f) => fileItem(f.name, f.data, f.kind)), ...extra },
  });
  assert.equal(res.status, 201, JSON.stringify(res.body));
  for (const [i, f] of files.entries()) {
    const done = await uploadAll(h, sender, res.body.items[i].id, f.data);
    assert.equal(done.status, 200, JSON.stringify(done.body));
    assert.equal(done.body.state, 'READY');
  }
  return sender.call('getTransfer', { id: res.body.transferId });
}

export async function download(recipient: TestDevice, itemId: string, range?: string): Promise<{ grant: any; data: Buffer; status: number }> {
  const grant = await recipient.call('createDownload', { id: itemId });
  assert.equal(grant.status, 200, JSON.stringify(grant.body));
  const res = await fetch(grant.body.url, { headers: range ? { range } : {} });
  return { grant: grant.body, data: Buffer.from(await res.arrayBuffer()), status: res.status };
}
