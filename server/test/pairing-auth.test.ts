import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { generateKeyPairSync } from 'node:crypto';
import { after, before, describe, test } from 'node:test';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { migrate } from '../src/migrate.js';
import { RateLimiter } from '../src/ratelimit.js';
import { createHarness, TestDevice, type Harness } from './helper.js';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');

describe('마이그레이션·계약', () => {
  let h: Harness;
  before(async () => (h = await createHarness()));
  after(async () => h.dispose());

  test('마이그레이션은 순서대로 한 번만 적용된다', async () => {
    assert.deepEqual(await migrate(h.ctx.db), []);
    const { rows } = await h.ctx.db.query('SELECT name FROM schema_migrations ORDER BY name');
    assert.deepEqual(rows.map((r) => r.name), ['0001_init.sql', '0002_transfers.sql']);
  });

  test('계약의 모든 operation 이 라우트로 등록되어 있고, 계약에 없는 /v1 라우트는 실시간 채널뿐이다', () => {
    const routes = h.app.printRoutes({ commonPrefix: false });
    for (const op of h.ctx.contract.operations.values()) {
      const leaf = op.path.split('/').pop()!.replace(/\{(\w+)\}/, ':$1');
      assert.ok(routes.includes(leaf), `라우트 없음: ${op.method} ${op.path}`);
    }
    const res = h.app.inject({ method: 'GET', url: '/v1/nope' });
    return res.then((r) => {
      assert.equal(r.statusCode, 404);
      assert.equal(JSON.parse(r.body).code, 'NOT_FOUND');
    });
  });

  test('생성된 ENUM 코드(TypeScript·Dart)가 계약과 같다', () => {
    execFileSync('node', [path.join(root, 'tools/gen-contract.mjs'), '--check']);
  });

  test('필드 검증 실패는 공통 오류 형식과 fields 를 돌려준다', async () => {
    const res = await h.api.call('createGroup', { body: { publicKey: 'x', platform: 'macos', label: '', installId: 'a' } });
    assert.equal(res.status, 400);
    assert.equal(res.body.code, 'VALIDATION_FAILED');
    assert.equal(res.body.retryable, false);
    assert.ok(res.body.requestId);
    assert.ok(res.body.fields.length >= 3);
  });
});

describe('QA-01 페어링', () => {
  let h: Harness;
  let pc: TestDevice;
  before(async () => {
    h = await createHarness();
    pc = await new TestDevice(h, '사무실 PC', 'windows', 'pc').createGroup();
  });
  after(async () => h.dispose());

  test('PC·폰·태블릿을 한 그룹에 연결한다(QR과 입력 코드)', async () => {
    const phone = await new TestDevice(h, '내 갤럭시', 'android', 'phone', '10.0.1.1').joinVia(pc, 'qr');
    const tablet = await new TestDevice(h, '내 아이패드', 'ipados', 'tablet', '10.0.1.2').joinVia(phone, 'code');
    assert.equal(phone.groupId, pc.groupId);
    assert.equal(tablet.groupId, pc.groupId);
    const list = await tablet.call('listDevices');
    assert.deepEqual(list.body.devices.map((d: any) => d.label), ['사무실 PC', '내 갤럭시', '내 아이패드']);
    assert.equal(list.body.self, tablet.id);
  });

  test('입력 코드는 소문자·하이픈·공백을 섞어 넣어도 된다', async () => {
    const invite = await pc.call('createInvite');
    assert.match(invite.body.manualCode, /^[A-HJ-NP-Z2-9]{8}$/);
    const typed = `${invite.body.manualCode.slice(0, 4).toLowerCase()}-${invite.body.manualCode.slice(4)} `;
    const d = new TestDevice(h, '코드 기기', 'android', 'phone', '10.0.2.1');
    const req = await h.api.call('createPairingRequest', { body: { ...d.identity, code: typed }, ip: d.ip });
    assert.equal(req.status, 201);
  });

  test('승인 전에는 토큰을 받을 수 없고, 양쪽이 같은 확인 숫자를 본다', async () => {
    const invite = await pc.call('createInvite');
    const d = new TestDevice(h, '대기 기기', 'ios', 'phone', '10.0.3.1');
    const secret = new URL(invite.body.qrPayload).searchParams.get('s')!;
    const req = await h.api.call('createPairingRequest', { body: { ...d.identity, secret }, ip: d.ip });
    const pending = await pc.call('listPairingRequests');
    const mine = pending.body.requests.find((r: any) => r.id === req.body.requestId);
    assert.equal(mine.label, '대기 기기');
    assert.equal(mine.confirmCode, req.body.confirmCode);
    assert.equal(mine.deviceId, null);
    // 요청 전용 비밀값 없이는 상태를 볼 수 없다
    const noSecret = await h.api.call('getPairingRequest', { id: req.body.requestId });
    assert.equal(noSecret.status, 404);
    const wrong = await h.api.call('getPairingRequest', { id: req.body.requestId, headers: { 'x-request-secret': 'nope' } });
    assert.equal(wrong.status, 404);
    const rejected = await pc.call('rejectPairingRequest', { id: req.body.requestId });
    assert.equal(rejected.body.status, 'REJECTED');
    const after = await pc.call('approvePairingRequest', { id: req.body.requestId });
    assert.equal(after.status, 409);
  });

  test('재사용한 QR은 PAIRING_ALREADY_USED 로 거부한다', async () => {
    const invite = await pc.call('createInvite');
    const secret = new URL(invite.body.qrPayload).searchParams.get('s')!;
    const a = new TestDevice(h, 'A', 'android', 'phone', '10.0.4.1');
    const b = new TestDevice(h, 'B', 'android', 'phone', '10.0.4.2');
    const ra = await h.api.call('createPairingRequest', { body: { ...a.identity, secret }, ip: a.ip });
    assert.equal((await pc.call('approvePairingRequest', { id: ra.body.requestId })).status, 200);
    const rb = await h.api.call('createPairingRequest', { body: { ...b.identity, secret }, ip: b.ip });
    assert.equal(rb.status, 409);
    assert.equal(rb.body.code, 'PAIRING_ALREADY_USED');
    // 같은 승인의 재시도는 같은 결과를 돌려준다
    const again = await pc.call('approvePairingRequest', { id: ra.body.requestId });
    assert.equal(again.status, 200);
    assert.equal(again.body.status, 'APPROVED');
  });

  test('하나의 초대에 요청이 둘이어도 승인은 하나만 성공한다(동시 승인 포함)', async () => {
    const invite = await pc.call('createInvite');
    const secret = new URL(invite.body.qrPayload).searchParams.get('s')!;
    const a = new TestDevice(h, 'A2', 'android', 'phone', '10.0.5.1');
    const b = new TestDevice(h, 'B2', 'android', 'phone', '10.0.5.2');
    const ra = await h.api.call('createPairingRequest', { body: { ...a.identity, secret }, ip: a.ip });
    const rb = await h.api.call('createPairingRequest', { body: { ...b.identity, secret }, ip: b.ip });
    const [x, y] = await Promise.all([
      pc.call('approvePairingRequest', { id: ra.body.requestId }),
      pc.call('approvePairingRequest', { id: rb.body.requestId }),
    ]);
    assert.deepEqual([x.status, y.status].sort(), [200, 409]);
    const { rows } = await h.ctx.db.query(`SELECT count(*)::int AS n FROM pairing_requests WHERE invite_id = $1 AND status = 'APPROVED'`, [invite.body.inviteId]);
    assert.equal(rows[0].n, 1);
  });

  test('만료된 초대는 PAIRING_EXPIRED 로 거부하고, 요청 후 만료되면 승인도 거부한다', async () => {
    const invite = await pc.call('createInvite');
    const secret = new URL(invite.body.qrPayload).searchParams.get('s')!;
    const early = new TestDevice(h, '먼저 요청', 'android', 'phone', '10.0.6.1');
    const req = await h.api.call('createPairingRequest', { body: { ...early.identity, secret }, ip: early.ip });
    await h.ctx.db.query(`UPDATE pairing_invites SET expires_at = now() - interval '1 second' WHERE id = $1`, [invite.body.inviteId]);
    const late = new TestDevice(h, '늦은 요청', 'android', 'phone', '10.0.6.2');
    const res = await h.api.call('createPairingRequest', { body: { ...late.identity, secret }, ip: late.ip });
    assert.equal(res.status, 410);
    assert.equal(res.body.code, 'PAIRING_EXPIRED');
    assert.match(res.body.message, /만료/);
    const approve = await pc.call('approvePairingRequest', { id: req.body.requestId });
    assert.equal(approve.status, 410);
    assert.equal(approve.body.code, 'PAIRING_EXPIRED');
    const polled = await h.api.call('getPairingRequest', { id: req.body.requestId, headers: { 'x-request-secret': req.body.requestSecret } });
    assert.equal(polled.body.status, 'EXPIRED');
  });

  test('다른 그룹의 기기는 요청을 볼 수도 승인할 수도 없다', async () => {
    const stranger = await new TestDevice(h, '남의 PC', 'windows', 'pc', '10.0.7.1').createGroup();
    const invite = await pc.call('createInvite');
    const secret = new URL(invite.body.qrPayload).searchParams.get('s')!;
    const d = new TestDevice(h, '새 기기', 'android', 'phone', '10.0.7.2');
    const req = await h.api.call('createPairingRequest', { body: { ...d.identity, secret }, ip: d.ip });
    assert.equal((await stranger.call('approvePairingRequest', { id: req.body.requestId })).status, 404);
    assert.equal((await stranger.call('getPairingRequest', { id: req.body.requestId })).status, 404);
    assert.equal((await stranger.call('listPairingRequests')).body.requests.length, 0);
  });

  test('초대 값 원문은 DB에 저장하지 않는다', async () => {
    const invite = await pc.call('createInvite');
    const secret = new URL(invite.body.qrPayload).searchParams.get('s')!;
    const { rows } = await h.ctx.db.query('SELECT secret_digest, code_digest FROM pairing_invites WHERE id = $1', [invite.body.inviteId]);
    assert.notEqual(rows[0].secret_digest, secret);
    assert.notEqual(rows[0].code_digest, invite.body.manualCode);
    assert.match(rows[0].secret_digest, /^[0-9a-f]{64}$/);
  });
});

describe('입력 코드 요청 제한', () => {
  let h: Harness;
  let pc: TestDevice;
  before(async () => {
    h = await createHarness({ CODE_LOCK_AFTER_FAILURES: '8' });
    pc = await new TestDevice(h, 'PC', 'windows', 'pc').createGroup();
  });
  after(async () => h.dispose());

  test('같은 IP는 분당 5회까지만 시도할 수 있고 429에 Retry-After 가 있다', async () => {
    const statuses: number[] = [];
    let last: any;
    for (let i = 0; i < 6; i++) {
      const d = new TestDevice(h, `시도${i}`, 'android', 'phone', '10.9.0.1');
      last = await h.api.call('createPairingRequest', { body: { ...d.identity, code: 'ZZZZ2222' }, ip: '10.9.0.1' });
      statuses.push(last.status);
    }
    assert.deepEqual(statuses, [404, 404, 404, 404, 404, 429]);
    assert.equal(last.body.code, 'RATE_LIMITED');
    assert.equal(last.body.retryable, true);
    assert.ok(Number(last.headers['retry-after']) >= 1);
  });

  test('같은 설치 단위는 IP를 바꿔도 분당 5회로 제한된다', async () => {
    const d = new TestDevice(h, '설치 단위', 'android', 'phone');
    const statuses: number[] = [];
    for (let i = 0; i < 6; i++) {
      const res = await h.api.call('createPairingRequest', { body: { ...d.identity, code: 'YYYY3333' }, ip: `10.9.1.${i + 1}` });
      statuses.push(res.status);
    }
    assert.deepEqual(statuses, [404, 404, 404, 404, 404, 429]);
  });

  test('연속 실패가 쌓이면 올바른 코드도 한동안 받지 않는다', () => {
    let now = 0;
    const limiter = new RateLimiter(() => now);
    for (let i = 0; i < 8; i++) limiter.recordFailure('k', 8, 900_000);
    assert.ok(limiter.lockedFor('k') > 0);
    now += 900_001;
    assert.equal(limiter.lockedFor('k'), 0);
    for (let i = 0; i < 5; i++) assert.equal(limiter.take('w', 5, 60_000), 0);
    assert.ok(limiter.take('w', 5, 60_000) > 0);
    now += 60_001;
    assert.equal(limiter.take('w', 5, 60_000), 0);
  });
});

describe('기기 키 인증·토큰·연결 해제', () => {
  let h: Harness;
  let pc: TestDevice;
  let phone: TestDevice;
  before(async () => {
    h = await createHarness();
    pc = await new TestDevice(h, 'PC', 'windows', 'pc').createGroup();
    phone = await new TestDevice(h, '폰', 'android', 'phone', '10.0.1.1').joinVia(pc);
  });
  after(async () => h.dispose());

  test('난수는 60초짜리이고 한 번만 쓸 수 있다', async () => {
    const ch = await h.api.call('createChallenge', { body: { deviceId: phone.id } });
    const ttl = new Date(ch.body.expiresAt).getTime() - Date.now();
    assert.ok(ttl > 55_000 && ttl <= 60_000);
    const body = { challengeId: ch.body.challengeId, deviceId: phone.id, signature: phone.signChallenge(ch.body.challengeId, ch.body.nonce) };
    assert.equal((await h.api.call('createToken', { body })).status, 200);
    const replay = await h.api.call('createToken', { body });
    assert.equal(replay.status, 401);
  });

  test('다른 키로 서명하면 토큰을 주지 않는다', async () => {
    const ch = await h.api.call('createChallenge', { body: { deviceId: phone.id } });
    const other = generateKeyPairSync('ed25519').privateKey;
    const res = await h.api.call('createToken', {
      body: { challengeId: ch.body.challengeId, deviceId: phone.id, signature: phone.signChallenge(ch.body.challengeId, ch.body.nonce, other) },
    });
    assert.equal(res.status, 401);
    assert.equal(res.body.code, 'UNAUTHORIZED');
  });

  test('만료된 난수는 거부한다', async () => {
    const ch = await h.api.call('createChallenge', { body: { deviceId: phone.id } });
    await h.ctx.db.query(`UPDATE auth_challenges SET expires_at = now() - interval '1 second' WHERE id = $1`, [ch.body.challengeId]);
    const res = await h.api.call('createToken', {
      body: { challengeId: ch.body.challengeId, deviceId: phone.id, signature: phone.signChallenge(ch.body.challengeId, ch.body.nonce) },
    });
    assert.equal(res.status, 401);
  });

  test('access 15분·refresh 30일이 기본이고 refresh 는 해시로만 저장하며 회전한다', async () => {
    const login = await phone.login();
    const accessTtl = new Date(login.body.accessExpiresAt).getTime() - Date.now();
    const refreshTtl = new Date(login.body.refreshExpiresAt).getTime() - Date.now();
    assert.ok(Math.abs(accessTtl - 15 * 60_000) < 5_000);
    assert.ok(Math.abs(refreshTtl - 30 * 86400_000) < 60_000);
    const stored = await h.ctx.db.query('SELECT 1 FROM sessions WHERE refresh_digest = $1', [login.body.refreshToken]);
    assert.equal(stored.rowCount, 0);

    const first = await h.api.call('refreshToken', { body: { refreshToken: login.body.refreshToken } });
    assert.equal(first.status, 200);
    assert.notEqual(first.body.refreshToken, login.body.refreshToken);
    assert.equal((await h.api.call('listDevices', { token: first.body.accessToken })).status, 200);

    // 회전 전 토큰을 다시 쓰면 거부하고 그 세션을 폐기한다
    const reuse = await h.api.call('refreshToken', { body: { refreshToken: login.body.refreshToken } });
    assert.equal(reuse.status, 401);
    assert.equal((await h.api.call('refreshToken', { body: { refreshToken: first.body.refreshToken } })).status, 401);
    assert.equal((await h.api.call('listDevices', { token: first.body.accessToken })).status, 401);
    await phone.login();
  });

  test('변조하거나 만료된 access token 은 거부한다', async () => {
    const tampered = phone.token.slice(0, -2) + (phone.token.endsWith('AA') ? 'BB' : 'AA');
    assert.equal((await h.api.call('listDevices', { token: tampered })).status, 401);
    assert.equal((await h.api.call('listDevices', {})).status, 401);
  });

  test('기기 이름을 바꾸면 목록에 반영된다', async () => {
    const res = await pc.call('updateDevice', { id: phone.id, body: { label: '출장용 폰' } });
    assert.equal(res.body.label, '출장용 폰');
    const bad = await pc.call('updateDevice', { id: phone.id, body: { label: '' } });
    assert.equal(bad.status, 400);
  });

  test('QA-09 해제된 기기는 기존 토큰·갱신·재발급이 모두 막힌다', async () => {
    const tablet = await new TestDevice(h, '태블릿', 'ipados', 'tablet', '10.0.1.3').joinVia(pc);
    const oldAccess = tablet.token;
    const oldRefresh = tablet.refreshToken;
    const revoked = await pc.call('revokeDevice', { id: tablet.id });
    assert.ok(revoked.body.revokedAt);

    const access = await h.api.call('listDevices', { token: oldAccess });
    assert.equal(access.status, 401);
    assert.equal(access.body.code, 'DEVICE_REVOKED');
    for (const op of ['getInbox', 'getLimits', 'listShortcuts']) {
      assert.equal((await h.api.call(op, { token: oldAccess })).status, 401);
    }
    const refresh = await h.api.call('refreshToken', { body: { refreshToken: oldRefresh } });
    assert.equal(refresh.status, 401);
    const relogin = await tablet.login();
    assert.equal(relogin.status, 401);
    assert.equal(relogin.body.code, 'DEVICE_REVOKED');

    const list = await pc.call('listDevices');
    assert.ok(list.body.devices.find((d: any) => d.id === tablet.id).revokedAt);
    // 해제된 기기로는 보낼 수 없다
    const send = await pc.call('createTransfer', {
      body: { recipientDeviceId: tablet.id, clientRequestId: 'to-revoked-1', items: [{ clientItemId: 'a', kind: 'TEXT', text: 'hi' }] },
    });
    assert.equal(send.status, 409);
  });

  test('다른 그룹의 기기는 이름 변경·해제를 할 수 없다', async () => {
    const stranger = await new TestDevice(h, '남', 'windows', 'pc', '10.0.8.1').createGroup();
    assert.equal((await stranger.call('updateDevice', { id: phone.id, body: { label: 'x' } })).status, 404);
    assert.equal((await stranger.call('revokeDevice', { id: phone.id })).status, 404);
  });
});
