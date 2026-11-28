// 더미 기기 둘(PC, 휴대폰)을 페어링하고 실제 API로 텍스트·링크·파일을 주고받는다.
// 실행: (server/) APP_BASE_URL=http://localhost:8080 npm run dummy
import { createHash, generateKeyPairSync, randomBytes, randomUUID, sign, type KeyObject } from 'node:crypto';

const BASE = (process.env.APP_BASE_URL ?? 'http://localhost:8080').replace(/\/$/, '') + '/v1';

async function api(method: string, path: string, opts: { token?: string; body?: unknown; headers?: Record<string, string> } = {}): Promise<any> {
  const res = await fetch(BASE + path, {
    method,
    headers: {
      ...(opts.body !== undefined ? { 'content-type': 'application/json' } : {}),
      ...(opts.token ? { authorization: `Bearer ${opts.token}` } : {}),
      ...opts.headers,
    },
    body: opts.body !== undefined ? JSON.stringify(opts.body) : undefined,
  });
  const json = await res.json();
  if (!res.ok) throw new Error(`${method} ${path} → ${res.status} ${json.code}: ${json.message}`);
  return json;
}

class Dummy {
  key: KeyObject;
  identity: Record<string, string>;
  id = '';
  token = '';
  constructor(label: string, platform: string, formFactor: string) {
    const pair = generateKeyPairSync('ed25519');
    this.key = pair.privateKey;
    this.identity = {
      publicKey: (pair.publicKey.export({ format: 'der', type: 'spki' }) as Buffer).subarray(12).toString('base64url'),
      platform,
      formFactor,
      label,
      installId: randomBytes(16).toString('base64url'),
    };
  }
  async login(): Promise<void> {
    const ch = await api('POST', '/auth/challenge', { body: { deviceId: this.id } });
    const signature = sign(null, Buffer.from(`baroieum-auth-v1:${ch.challengeId}:${ch.nonce}`), this.key).toString('base64url');
    this.token = (await api('POST', '/auth/token', { body: { challengeId: ch.challengeId, deviceId: this.id, signature } })).accessToken;
  }
}

const step = (msg: string) => console.log(`\n▶ ${msg}`);

const pc = new Dummy('더미 PC', 'windows', 'pc');
const phone = new Dummy('더미 휴대폰', 'android', 'phone');

step('PC가 내 기기 그룹을 만든다');
pc.id = (await api('POST', '/groups', { body: pc.identity })).device.id;
await pc.login();
console.log(`  PC 기기 ID: ${pc.id}`);

step('PC가 초대를 만들고, 휴대폰이 8자 코드로 연결을 요청한다');
const invite = await api('POST', '/pairing/invites', { token: pc.token });
console.log(`  입력 코드: ${invite.manualCode} (만료 ${invite.expiresAt})`);
const request = await api('POST', '/pairing/requests', { body: { ...phone.identity, code: invite.manualCode } });
console.log(`  휴대폰 화면의 확인 숫자: ${request.confirmCode}`);

step('PC가 이름과 확인 숫자를 보고 승인한다');
const pending = (await api('GET', '/pairing/requests', { token: pc.token })).requests[0];
console.log(`  PC 화면: "${pending.label}" / 확인 숫자 ${pending.confirmCode}`);
if (pending.confirmCode !== request.confirmCode) throw new Error('확인 숫자가 다릅니다');
await api('POST', `/pairing/requests/${pending.id}/approve`, { token: pc.token });
phone.id = (await api('GET', `/pairing/requests/${request.requestId}`, { headers: { 'x-request-secret': request.requestSecret } })).deviceId;
await phone.login();
console.log(`  휴대폰 기기 ID: ${phone.id}`);

step('휴대폰 → PC: 텍스트와 링크');
await api('POST', '/transfers', {
  token: phone.token,
  body: {
    recipientDeviceId: pc.id,
    clientRequestId: randomUUID(),
    items: [
      { clientItemId: 'text-1', kind: 'TEXT', text: '서울 강남구 테헤란로 201' },
      { clientItemId: 'link-1', kind: 'URL', url: 'https://example.com/', title: '예시' },
    ],
  },
});

step('휴대폰 → PC: 한글 이름 파일(멀티파트 업로드)');
const data = randomBytes(256 * 1024);
const sha256 = createHash('sha256').update(data).digest('hex');
const transfer = await api('POST', '/transfers', {
  token: phone.token,
  body: {
    recipientDeviceId: pc.id,
    clientRequestId: randomUUID(),
    items: [{ clientItemId: 'file-1', kind: 'PHOTO', name: '영수증 사진.jpg', mediaType: 'image/jpeg', sizeBytes: data.length, sha256 }],
  },
});
const itemId = transfer.items[0].id;
const upload = await api('POST', `/items/${itemId}/upload`, { token: phone.token });
const numbers = Array.from({ length: upload.partCount }, (_, i) => i + 1);
const signed = await api('POST', `/items/${itemId}/upload/parts`, { token: phone.token, body: { partNumbers: numbers } });
for (const p of signed.parts) {
  const chunk = data.subarray((p.partNumber - 1) * upload.partSizeBytes, p.partNumber * upload.partSizeBytes);
  const put = await fetch(p.url, { method: 'PUT', body: chunk });
  if (!put.ok) throw new Error(`파트 업로드 실패: ${put.status}`);
}
const completed = await api('POST', `/items/${itemId}/upload/complete`, { token: phone.token });
console.log(`  서버 검증 결과: ${completed.state}`);

step('PC: 수신 목록을 당겨 와 파일을 받고 SHA-256을 확인한다');
const inbox = await api('GET', '/inbox', { token: pc.token });
for (const t of inbox.transfers) {
  for (const item of t.items) {
    if (item.kind === 'TEXT') console.log(`  텍스트: ${item.text}`);
    else if (item.kind === 'URL') console.log(`  링크: ${item.url}`);
    else {
      const grant = await api('POST', `/items/${item.id}/download`, { token: pc.token });
      const body = Buffer.from(await (await fetch(grant.url)).arrayBuffer());
      const got = createHash('sha256').update(body).digest('hex');
      if (got !== item.sha256) throw new Error('받은 파일의 해시가 다릅니다');
      await api('PUT', `/items/${item.id}/receipt`, { token: pc.token, body: { status: 'SAVED' } });
      console.log(`  파일: ${item.name} (${body.length}바이트, SHA-256 일치) → 저장 확인 전송`);
    }
  }
}

step('휴대폰: 보낸 전송의 상태');
const final = await api('GET', `/transfers/${transfer.transferId}`, { token: phone.token });
console.log(`  ${final.items[0].name}: 서버 ${final.items[0].state}, 받는 기기 ${final.items[0].receipt?.status}`);
console.log('\n완료: 더미 기기 둘의 페어링과 전송이 실제 API로 동작했습니다.');
