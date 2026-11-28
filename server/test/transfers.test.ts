import assert from 'node:assert/strict';
import { randomBytes, randomUUID } from 'node:crypto';
import { after, before, describe, test } from 'node:test';
import WebSocket from 'ws';
import { signAccessToken, verifyAccessToken } from '../src/security.js';
import { sweep } from '../src/sweeper.js';
import { createHarness, download, fileItem, MiB, sendFiles, sha256, TestDevice, uploadAll, type Harness } from './helper.js';

let h: Harness;
let pc: TestDevice;
let phone: TestDevice;
let tablet: TestDevice;
let stranger: TestDevice;

before(async () => {
  h = await createHarness();
  pc = await new TestDevice(h, '사무실 PC', 'windows', 'pc').createGroup();
  phone = await new TestDevice(h, '내 폰', 'android', 'phone', '10.0.1.1').joinVia(pc);
  tablet = await new TestDevice(h, '내 태블릿', 'ipados', 'tablet', '10.0.1.2').joinVia(pc);
  stranger = await new TestDevice(h, '남의 폰', 'android', 'phone', '10.0.9.9').createGroup();
});
after(async () => h.dispose());

async function drainInbox(d: TestDevice, cursor = '0') {
  const events: any[] = [];
  const transfers = new Map<string, any>();
  for (;;) {
    const res = await d.call('getInbox', { query: { cursor, limit: '50' } });
    assert.equal(res.status, 200);
    events.push(...res.body.events);
    for (const t of res.body.transfers) transfers.set(t.transferId, t);
    cursor = res.body.nextCursor;
    if (!res.body.hasMore) break;
  }
  return { events, transfers, cursor };
}

describe('링크·텍스트', () => {
  test('QA-03 링크는 같은 URL 그대로 전달되고 수신 목록에서 열림 표시를 남긴다', async () => {
    const url = 'https://example.com/path?q=한글&x=1#frag';
    const res = await phone.call('createTransfer', {
      body: { recipientDeviceId: tablet.id, clientRequestId: randomUUID(), items: [{ clientItemId: 'l1', kind: 'URL', url, title: '예시 페이지' }] },
    });
    assert.equal(res.status, 201);
    assert.equal(res.body.status, 'READY');
    assert.equal(res.body.items[0].state, 'READY');
    const inbox = await drainInbox(tablet);
    const got = inbox.transfers.get(res.body.transferId);
    assert.equal(got.items[0].url, url);
    assert.equal(got.items[0].title, '예시 페이지');
    const receipt = await tablet.call('putReceipt', { id: got.items[0].id, body: { status: 'OPENED' } });
    assert.equal(receipt.body.status, 'OPENED');
    // 링크 항목에 파일용 상태는 쓸 수 없다
    assert.equal((await tablet.call('putReceipt', { id: got.items[0].id, body: { status: 'SAVED' } })).status, 400);
  });

  test('QA-03 file:, javascript: 등 HTTP/HTTPS 가 아닌 입력은 INVALID_LINK 로 거부한다', async () => {
    for (const url of ['file:///etc/passwd', 'javascript:alert(1)', 'ftp://example.com/a', 'https://', 'http:///nohost', 'not a url', 'data:text/html,hi', 'https://exa mple.com']) {
      const res = await phone.call('createTransfer', {
        body: { recipientDeviceId: tablet.id, clientRequestId: randomUUID(), items: [{ clientItemId: 'l1', kind: 'URL', url }] },
      });
      assert.equal(res.status, 422, url);
      assert.equal(res.body.code, 'INVALID_LINK', url);
    }
    const long = 'https://example.com/' + 'a'.repeat(4096);
    const res = await phone.call('createTransfer', { body: { recipientDeviceId: tablet.id, clientRequestId: randomUUID(), items: [{ clientItemId: 'l1', kind: 'URL', url: long }] } });
    assert.equal(res.status, 400); // 계약의 maxLength 4096
  });

  test('QA-05 텍스트는 그대로 전달되고 복사 표시는 한 번만 반영된다', async () => {
    const text = '서울 강남구 테헤란로 201\n메모: 2층 204호 😀';
    const res = await phone.call('createTransfer', {
      body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), items: [{ clientItemId: 't1', kind: 'TEXT', text }] },
    });
    assert.equal(res.status, 201);
    const got = await pc.call('getTransfer', { id: res.body.transferId });
    assert.equal(got.body.items[0].text, text);
    const a = await pc.call('putReceipt', { id: got.body.items[0].id, body: { status: 'COPIED' } });
    const b = await pc.call('putReceipt', { id: got.body.items[0].id, body: { status: 'COPIED' } });
    assert.equal(a.body.updatedAt, b.body.updatedAt);
    const senderEvents = (await drainInbox(phone)).events.filter((e) => e.kind === 'RECEIPT_UPDATED' && e.transferId === res.body.transferId);
    assert.equal(senderEvents.length, 1);
  });

  test('텍스트는 UTF-8 64KiB까지', async () => {
    const ok = await phone.call('createTransfer', { body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), items: [{ clientItemId: 't', kind: 'TEXT', text: '가'.repeat(21845) }] } });
    assert.equal(ok.status, 201);
    const big = await phone.call('createTransfer', { body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), items: [{ clientItemId: 't', kind: 'TEXT', text: '가'.repeat(21846) }] } });
    assert.equal(big.status, 413);
    assert.equal(big.body.code, 'TOO_LARGE');
  });
});

describe('전송 생성 규칙', () => {
  test('같은 clientRequestId 의 같은 요청은 같은 응답, 내용이 바뀌면 409', async () => {
    const body = { recipientDeviceId: pc.id, clientRequestId: randomUUID(), items: [{ clientItemId: 't1', kind: 'TEXT', text: '첫 내용' }] };
    const [a, b] = await Promise.all([phone.call('createTransfer', { body }), phone.call('createTransfer', { body })]);
    assert.deepEqual([a.status, b.status].sort(), [200, 201]);
    assert.deepEqual(a.body, b.body);
    const c = await phone.call('createTransfer', { body });
    assert.equal(c.status, 200);
    assert.deepEqual(c.body, a.body);
    const changed = await phone.call('createTransfer', { body: { ...body, items: [{ clientItemId: 't1', kind: 'TEXT', text: '다른 내용' }] } });
    assert.equal(changed.status, 409);
    assert.equal(changed.body.code, 'IDEMPOTENCY_CONFLICT');
    const { rows } = await h.ctx.db.query('SELECT count(*)::int AS n FROM transfers WHERE client_request_id = $1', [body.clientRequestId]);
    assert.equal(rows[0].n, 1);
  });

  test('전송당 최대 100개, 파일당 1GiB, 합계 2GiB', async () => {
    const many = Array.from({ length: 101 }, (_, i) => ({ clientItemId: `i${i}`, kind: 'TEXT', text: 'x' }));
    assert.equal((await phone.call('createTransfer', { body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), items: many } })).status, 400);
    const hash = 'a'.repeat(64);
    const tooBig = await phone.call('createTransfer', { body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), items: [{ clientItemId: 'f', kind: 'FILE', name: 'big.bin', sizeBytes: 1024 ** 3 + 1, sha256: hash }] } });
    assert.equal(tooBig.status, 400);
    const three = [1, 2, 3].map((i) => ({ clientItemId: `f${i}`, kind: 'FILE', name: `big${i}.bin`, sizeBytes: 1024 ** 3, sha256: hash }));
    const total = await phone.call('createTransfer', { body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), items: three } });
    assert.equal(total.status, 413);
    assert.equal(total.body.code, 'TOO_LARGE');
  });

  test('파일 이름에 경로 구분자·제어문자를 넣을 수 없고, 자기 자신·다른 그룹 기기로는 보낼 수 없다', async () => {
    for (const name of ['../evil.txt', 'a\\b.txt', 'x\u0000.txt']) {
      const res = await phone.call('createTransfer', { body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), items: [{ clientItemId: 'f', kind: 'FILE', name, sizeBytes: 1, sha256: 'a'.repeat(64) }] } });
      assert.equal(res.status, 400, name);
    }
    const self = await phone.call('createTransfer', { body: { recipientDeviceId: phone.id, clientRequestId: randomUUID(), items: [{ clientItemId: 't', kind: 'TEXT', text: 'x' }] } });
    assert.equal(self.status, 400);
    const other = await phone.call('createTransfer', { body: { recipientDeviceId: stranger.id, clientRequestId: randomUUID(), items: [{ clientItemId: 't', kind: 'TEXT', text: 'x' }] } });
    assert.equal(other.status, 404);
  });
});

describe('파일 전송', () => {
  test('QA-02 한글 파일명 사진과 동영상: 여러 조각 업로드 → 대상 기기가 받은 바이트의 SHA-256 이 원본과 같다', async () => {
    const photo = randomBytes(300_000);
    const video = randomBytes(11 * MiB + 12345); // 5MiB 조각 3개
    const sent = await sendFiles(h, phone, pc, [
      { name: '영수증 사진 (최종).jpg', data: photo, kind: 'PHOTO' },
      { name: '현장 동영상.mp4', data: video, kind: 'VIDEO' },
    ]);
    assert.equal(sent.body.status, 'READY');
    const inbox = await drainInbox(pc);
    const got = inbox.transfers.get(sent.body.transferId);
    assert.deepEqual(got.items.map((i: any) => i.name), ['영수증 사진 (최종).jpg', '현장 동영상.mp4']);
    for (const [i, original] of [photo, video].entries()) {
      const { data, grant } = await download(pc, got.items[i].id);
      assert.equal(data.length, original.length);
      assert.equal(sha256(data), sha256(original));
      assert.equal(grant.sha256, sha256(original));
    }
    // 보관 기간은 받을 수 있게 된 시점부터 7일
    const ttlDays = (new Date(got.expiresAt).getTime() - Date.now()) / 86400_000;
    assert.ok(ttlDays > 6.99 && ttlDays <= 7);
  });

  test('서버 업로드 완료와 기기 저장 완료는 따로 기록된다(수신 확인 전에는 저장됨이 아니다)', async () => {
    const data = randomBytes(1000);
    const sent = await sendFiles(h, phone, pc, [{ name: 'a.bin', data }]);
    const item = sent.body.items[0];
    assert.equal(item.state, 'READY');
    assert.equal(item.receipt, null);
    for (const status of ['DOWNLOADING', 'VERIFIED', 'SAVED']) {
      assert.equal((await pc.call('putReceipt', { id: item.id, body: { status } })).body.status, status);
    }
    const view = await phone.call('getTransfer', { id: sent.body.transferId });
    assert.equal(view.body.items[0].receipt.status, 'SAVED');
    assert.ok(view.body.items[0].receipt.savedAt);
    // 저장 완료는 되돌아가지 않는다
    const back = await pc.call('putReceipt', { id: item.id, body: { status: 'FAILED', errorCode: 'DISK_FULL' } });
    assert.equal(back.body.status, 'SAVED');
    // 보낸 기기는 수신 확인을 쓸 수 없다
    assert.equal((await phone.call('putReceipt', { id: item.id, body: { status: 'SAVED' } })).status, 404);
  });

  test('저장 실패는 오류 코드와 함께 남고 같은 항목을 다시 시도해 저장할 수 있다(QA-06 서버 부분)', async () => {
    const sent = await sendFiles(h, phone, pc, [{ name: 'r.jpg', data: randomBytes(500), kind: 'PHOTO' }]);
    const id = sent.body.items[0].id;
    const failed = await pc.call('putReceipt', { id, body: { status: 'FAILED', errorCode: 'FOLDER_ACCESS_DENIED' } });
    assert.equal(failed.body.errorCode, 'FOLDER_ACCESS_DENIED');
    assert.equal((await phone.call('getTransfer', { id: sent.body.transferId })).body.items[0].receipt.errorCode, 'FOLDER_ACCESS_DENIED');
    const { data } = await download(pc, id);
    assert.equal(data.length, 500);
    const saved = await pc.call('putReceipt', { id, body: { status: 'SAVED' } });
    assert.equal(saved.body.status, 'SAVED');
    assert.equal(saved.body.errorCode, null);
  });

  test('QA-07 업로드를 중단했다가 저장소의 파트 목록 기준으로 이어 올린다', async () => {
    const data = randomBytes(12 * MiB);
    const created = await phone.call('createTransfer', { body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), items: [fileItem('큰 파일.zip', data)] } });
    const itemId = created.body.items[0].id;
    await uploadAll(h, phone, itemId, data, { skipParts: [2, 3], complete: false });

    // 조각이 모자란 채 완료를 부르면 UPLOAD_INCOMPLETE 이고 다시 올릴 수 있는 상태로 남는다
    const early = await phone.call('completeUpload', { id: itemId });
    assert.equal(early.status, 409);
    assert.equal(early.body.code, 'UPLOAD_INCOMPLETE');
    assert.equal(early.body.retryable, true);
    // 받는 기기는 아직 내려받을 수 없다
    assert.equal((await pc.call('createDownload', { id: itemId })).status, 409);

    // "앱 재실행": 서버에 상태를 물어 올라간 조각을 확인하고 나머지만 올린다
    const status = await phone.call('getUpload', { id: itemId });
    assert.equal(status.body.state, 'UPLOADING');
    assert.deepEqual(status.body.uploadedParts, [{ partNumber: 1, sizeBytes: 5 * MiB }]);
    assert.equal(status.body.partCount, 3);
    const done = await uploadAll(h, phone, itemId, data);
    assert.equal(done.body.state, 'READY');
    const got = await download(pc, itemId);
    assert.equal(sha256(got.data), sha256(data));
  });

  test('QA-07 다운로드를 중단했다가 Range 로 이어 받고 객체 식별 정보(etag)가 같다', async () => {
    const data = randomBytes(700_000);
    const sent = await sendFiles(h, phone, pc, [{ name: 'range.bin', data }]);
    const id = sent.body.items[0].id;
    const first = await download(pc, id, 'bytes=0-299999');
    assert.equal(first.status, 206);
    const second = await download(pc, id, 'bytes=300000-');
    assert.equal(second.status, 206);
    assert.equal(second.grant.etag, first.grant.etag);
    assert.equal(sha256(Buffer.concat([first.data, second.data])), sha256(data));
  });

  test('QA-08 같은 완료 요청을 여러 번(동시에도) 보내도 결과는 하나다', async () => {
    const data = randomBytes(6 * MiB);
    const created = await phone.call('createTransfer', { body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), items: [fileItem('dup.bin', data)] } });
    const itemId = created.body.items[0].id;
    await uploadAll(h, phone, itemId, data, { complete: false });
    const results = await Promise.all([1, 2, 3].map(() => phone.call('completeUpload', { id: itemId })));
    for (const r of results) assert.ok(r.status === 200 || r.status === 202, JSON.stringify(r.body));
    const again = await phone.call('completeUpload', { id: itemId });
    assert.equal(again.status, 200);
    assert.equal(again.body.state, 'READY');
    // 시작 요청의 재시도도 같은 업로드를 가리킨다
    assert.equal((await phone.call('startUpload', { id: itemId })).body.state, 'READY');
    const events = (await drainInbox(pc)).events.filter((e) => e.transferId === created.body.transferId);
    assert.equal(events.length, 1, '수신 기기에는 READY 이벤트가 한 번만 간다');
  });

  test('검증 도중 서버가 죽어 VERIFYING 에 멈춘 항목은 정리 작업이 다시 검증한다', async () => {
    const data = randomBytes(5000);
    const created = await phone.call('createTransfer', { body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), items: [fileItem('stuck.bin', data)] } });
    const itemId = created.body.items[0].id;
    await uploadAll(h, phone, itemId, data, { complete: false });
    await h.ctx.db.query(`UPDATE items SET state = 'VERIFYING', state_changed_at = now() - interval '5 minutes' WHERE id = $1`, [itemId]);
    const r = await sweep(h.ctx);
    assert.equal(r.reverified, 1);
    assert.equal((await phone.call('getTransfer', { id: created.body.transferId })).body.items[0].state, 'READY');
  });

  test('올라온 내용이 선언한 SHA-256 과 다르면 HASH_MISMATCH 이고 객체와 예약을 정리한다', async () => {
    const declared = randomBytes(4000);
    const actual = randomBytes(4000);
    const before = (await phone.call('getLimits')).body.groupUsedBytes;
    const created = await phone.call('createTransfer', { body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), items: [fileItem('bad.bin', declared)] } });
    const itemId = created.body.items[0].id;
    assert.equal((await phone.call('getLimits')).body.groupUsedBytes, before + 4000);
    const res = await uploadAll(h, phone, itemId, actual);
    assert.equal(res.status, 422);
    assert.equal(res.body.code, 'HASH_MISMATCH');
    assert.equal((await phone.call('completeUpload', { id: itemId })).body.code, 'HASH_MISMATCH');
    const view = await phone.call('getTransfer', { id: created.body.transferId });
    assert.equal(view.body.items[0].state, 'FAILED');
    assert.equal(view.body.items[0].failureCode, 'HASH_MISMATCH');
    assert.equal(view.body.status, 'FAILED');
    assert.equal((await pc.call('createDownload', { id: itemId })).status, 409);
    const row = await h.ctx.db.query('SELECT object_key, cleanup_pending FROM items WHERE id = $1', [itemId]);
    assert.equal(row.rows[0].cleanup_pending, false);
    assert.equal(await h.ctx.store.head(row.rows[0].object_key), null);
    assert.equal((await phone.call('getLimits')).body.groupUsedBytes, before);
  });

  test('배치에서 일부만 실패하면 전송은 PARTIAL 이고 성공한 항목은 다시 보내지 않는다', async () => {
    const good = randomBytes(2000);
    const created = await phone.call('createTransfer', {
      body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), items: [fileItem('ok.bin', good), fileItem('bad.bin', randomBytes(2000))] },
    });
    assert.equal((await uploadAll(h, phone, created.body.items[0].id, good)).body.state, 'READY');
    assert.equal((await uploadAll(h, phone, created.body.items[1].id, randomBytes(2000))).status, 422);
    const view = await phone.call('getTransfer', { id: created.body.transferId });
    assert.equal(view.body.status, 'PARTIAL');
    assert.deepEqual(view.body.items.map((i: any) => i.state), ['READY', 'FAILED']);
    assert.equal(sha256((await download(pc, created.body.items[0].id)).data), sha256(good));
  });

  test('빈 파일(0바이트)도 전송된다', async () => {
    const sent = await sendFiles(h, phone, pc, [{ name: '빈 파일.txt', data: Buffer.alloc(0) }]);
    assert.equal((await download(pc, sent.body.items[0].id)).data.length, 0);
  });

  test('READY 전에는 취소할 수 있고 취소하면 예약이 풀린다', async () => {
    const data = randomBytes(6 * MiB);
    const before = (await phone.call('getLimits')).body.groupUsedBytes;
    const created = await phone.call('createTransfer', { body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), items: [fileItem('cancel.bin', data)] } });
    const itemId = created.body.items[0].id;
    await uploadAll(h, phone, itemId, data, { skipParts: [2], complete: false });
    const canceled = await phone.call('cancelUpload', { id: itemId });
    assert.equal(canceled.body.state, 'CANCELED');
    assert.equal((await phone.call('cancelUpload', { id: itemId })).body.state, 'CANCELED');
    assert.equal((await phone.call('completeUpload', { id: itemId })).status, 409);
    assert.equal((await phone.call('getLimits')).body.groupUsedBytes, before);
    const row = await h.ctx.db.query('SELECT cleanup_pending FROM items WHERE id = $1', [itemId]);
    assert.equal(row.rows[0].cleanup_pending, false);
  });
});

describe('QA-09 접근 제어', () => {
  test('다운로드 URL은 대상 기기에만, 60초 이내로 발급한다', async () => {
    const sent = await sendFiles(h, phone, pc, [{ name: 'secret.pdf', data: randomBytes(1234), kind: 'PDF' }]);
    const id = sent.body.items[0].id;
    const grant = await pc.call('createDownload', { id });
    assert.ok(new Date(grant.body.expiresAt).getTime() - Date.now() <= 60_000);
    const expires = Number(new URL(grant.body.url).searchParams.get('X-Amz-Expires'));
    assert.ok(expires > 0 && expires <= 60);
    // 보낸 기기, 같은 그룹의 다른 기기, 다른 그룹 기기 → 모두 같은 404
    const bodies = [];
    for (const d of [phone, tablet, stranger]) {
      const res = await d.call('createDownload', { id });
      assert.equal(res.status, 404, d.label);
      bodies.push({ code: res.body.code, message: res.body.message });
    }
    const unknown = await stranger.call('createDownload', { id: randomUUID() });
    assert.deepEqual({ code: unknown.body.code, message: unknown.body.message }, bodies[2], '없는 ID와 남의 ID의 응답이 같아야 한다');
  });

  test('다른 그룹·제3 기기는 전송 상세·수신 목록·업로드·중계본 삭제에 접근할 수 없다', async () => {
    const sent = await sendFiles(h, phone, pc, [{ name: 'x.bin', data: randomBytes(100) }]);
    const tid = sent.body.transferId;
    const iid = sent.body.items[0].id;
    for (const d of [tablet, stranger]) {
      assert.equal((await d.call('getTransfer', { id: tid })).status, 404);
      assert.equal((await d.call('deleteRelayCopy', { id: tid })).status, 404);
      assert.equal((await d.call('getUpload', { id: iid })).status, 404);
      assert.equal((await d.call('startUpload', { id: iid })).status, 404);
      assert.equal((await d.call('completeUpload', { id: iid })).status, 404);
      assert.equal((await d.call('putReceipt', { id: iid, body: { status: 'SAVED' } })).status, 404);
      const inbox = await drainInbox(d);
      assert.ok(!inbox.transfers.has(tid));
    }
    // 받는 기기는 업로드를 건드릴 수 없다
    assert.equal((await pc.call('cancelUpload', { id: iid })).status, 404);
  });

  test('해제된 기기 토큰으로는 수신 목록·상세·다운로드가 모두 막힌다', async () => {
    const temp = await new TestDevice(h, '임시 PC', 'windows', 'pc', '10.0.1.7').joinVia(pc);
    const sent = await sendFiles(h, phone, temp, [{ name: 'y.bin', data: randomBytes(100) }]);
    const token = temp.token;
    await pc.call('revokeDevice', { id: temp.id });
    for (const [op, id] of [['getInbox', undefined], ['getTransfer', sent.body.transferId], ['createDownload', sent.body.items[0].id]] as const) {
      const res = await h.api.call(op, { token, id });
      assert.equal(res.status, 401, op);
      assert.equal(res.body.code, 'DEVICE_REVOKED');
    }
  });

  test('access token 은 만료 시각이 지나면 검증되지 않는다', () => {
    const now = Math.floor(Date.now() / 1000);
    const t = signAccessToken('s'.repeat(32), { sid: 'a', did: 'b', gid: 'c', exp: now + 10 });
    assert.ok(verifyAccessToken('s'.repeat(32), t, now));
    assert.equal(verifyAccessToken('s'.repeat(32), t, now + 11), null);
    assert.equal(verifyAccessToken('x'.repeat(32), t, now), null);
  });
});

describe('오프라인 큐·이벤트', () => {
  test('QA-07 받는 기기가 꺼져 있어도 큐에 남고, 켜진 뒤 cursor 로 빠짐없이 당겨 온다', async () => {
    const start = await drainInbox(pc);
    const ids: string[] = [];
    for (let i = 0; i < 7; i++) {
      const res = await phone.call('createTransfer', { body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), items: [{ clientItemId: 't', kind: 'TEXT', text: `메모 ${i}` }] } });
      ids.push(res.body.transferId);
    }
    // 3개씩 끊어 읽어도 순서대로 모두 온다
    const seen: string[] = [];
    let cursor = start.cursor;
    for (;;) {
      const page = await pc.call('getInbox', { query: { cursor, limit: '3' } });
      seen.push(...page.body.events.map((e: any) => e.transferId));
      cursor = page.body.nextCursor;
      if (!page.body.hasMore) break;
    }
    assert.deepEqual(seen, ids);
    // 같은 cursor 로 다시 물으면 새 이벤트가 없다(중복 수신 방지의 기준)
    const empty = await pc.call('getInbox', { query: { cursor } });
    assert.deepEqual(empty.body.events, []);
    assert.equal(empty.body.nextCursor, cursor);
    // 예전 cursor 로 다시 받아도 같은 이벤트 ID 가 온다 → 클라이언트가 ID 로 중복을 거른다
    const replay = await pc.call('getInbox', { query: { cursor: start.cursor, limit: '3' } });
    assert.equal(replay.body.events.length, 3);
  });

  test('실시간 신호에는 식별자만 들어 있다', async () => {
    const address = await h.app.listen({ port: 0, host: '127.0.0.1' });
    const ws = new WebSocket(address.replace('http', 'ws') + '/v1/events');
    const messages: any[] = [];
    await new Promise<void>((resolve, reject) => {
      ws.on('open', () => ws.send(JSON.stringify({ token: pc.token })));
      ws.on('message', (raw) => {
        const msg = JSON.parse(raw.toString());
        messages.push(msg);
        if (msg.kind === 'HELLO') resolve();
      });
      ws.on('error', reject);
    });
    const sent = await phone.call('createTransfer', { body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), items: [{ clientItemId: 't', kind: 'TEXT', text: '비밀 메모 내용' }] } });
    await new Promise((r) => setTimeout(r, 300));
    const signal = messages.find((m) => m.kind === 'TRANSFER_UPDATED');
    assert.deepEqual(signal, { kind: 'TRANSFER_UPDATED', transferId: sent.body.transferId });
    assert.ok(!JSON.stringify(messages).includes('비밀 메모'));
    ws.close();

    // 토큰 없이 붙으면 끊는다
    const anon = new WebSocket(address.replace('http', 'ws') + '/v1/events');
    const code = await new Promise<number>((resolve) => {
      anon.on('open', () => anon.send(JSON.stringify({ token: 'nope' })));
      anon.on('close', (c) => resolve(c));
    });
    assert.equal(code, 4401);
  });
});

describe('바로가기·회신', () => {
  test('QA-06 바로가기는 PC에서만 만들고 ID와 표시명만 공유된다', async () => {
    const made = await pc.call('createShortcut', { body: { label: '영수증 보내기' } });
    assert.equal(made.status, 201);
    assert.deepEqual(Object.keys(made.body).sort(), ['createdAt', 'deviceId', 'id', 'label']);
    assert.equal((await phone.call('createShortcut', { body: { label: '폰에서' } })).status, 409);
    const list = await phone.call('listShortcuts');
    assert.deepEqual(list.body.shortcuts.map((s: any) => [s.label, s.deviceId]), [['영수증 보내기', pc.id]]);

    const sent = await sendFiles(h, phone, pc, [{ name: '영수증.jpg', data: randomBytes(100), kind: 'PHOTO' }], { shortcutId: made.body.id });
    assert.equal(sent.body.shortcutId, made.body.id);
    // 다른 기기의 바로가기를 붙일 수 없다
    const wrong = await phone.call('createTransfer', { body: { recipientDeviceId: tablet.id, clientRequestId: randomUUID(), shortcutId: made.body.id, items: [{ clientItemId: 't', kind: 'TEXT', text: 'x' }] } });
    assert.equal(wrong.status, 409);
    // 다른 기기는 바로가기를 고치거나 지울 수 없다
    assert.equal((await phone.call('deleteShortcut', { id: made.body.id })).status, 404);
    assert.equal((await pc.call('updateShortcut', { id: made.body.id, body: { label: '영수증' } })).body.label, '영수증');
    assert.equal((await pc.call('deleteShortcut', { id: made.body.id })).status, 200);
    const gone = await phone.call('createTransfer', { body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), shortcutId: made.body.id, items: [{ clientItemId: 't', kind: 'TEXT', text: 'x' }] } });
    assert.equal(gone.status, 409);
  });

  test('QA-04 PDF를 받아 서명본을 replyToTransferId 로 원래 기기에 돌려보낸다(원본은 그대로)', async () => {
    const original = randomBytes(50_000);
    const sent = await sendFiles(h, pc, tablet, [{ name: '계약서.pdf', data: original, kind: 'PDF' }]);
    const received = await download(tablet, sent.body.items[0].id);
    const signed = Buffer.concat([received.data, Buffer.from('%signed')]);
    const reply = await sendFiles(h, tablet, pc, [{ name: '계약서_서명.pdf', data: signed, kind: 'PDF' }], { replyToTransferId: sent.body.transferId });
    assert.equal(reply.body.replyToTransferId, sent.body.transferId);
    assert.equal(sha256((await download(pc, reply.body.items[0].id)).data), sha256(signed));
    // 원본 전송과 해시는 바뀌지 않는다
    const orig = await pc.call('getTransfer', { id: sent.body.transferId });
    assert.equal(orig.body.items[0].sha256, sha256(original));
    // 관계없는 전송에는 회신을 붙일 수 없다
    const other = await sendFiles(h, phone, pc, [{ name: 'z.bin', data: randomBytes(10) }]);
    const bad = await tablet.call('createTransfer', { body: { recipientDeviceId: pc.id, clientRequestId: randomUUID(), replyToTransferId: other.body.transferId, items: [{ clientItemId: 't', kind: 'TEXT', text: 'x' }] } });
    assert.equal(bad.status, 404);
  });
});

describe('용량·만료 정리', () => {
  let q: Harness;
  let a: TestDevice;
  let b: TestDevice;
  before(async () => {
    q = await createHarness({ GROUP_QUOTA_BYTES: String(10_000) });
    a = await new TestDevice(q, 'A', 'android', 'phone').createGroup();
    b = await new TestDevice(q, 'B', 'windows', 'pc', '10.0.2.2').joinVia(a);
  });
  after(async () => q.dispose());

  const reserve = (size: number) =>
    a.call('createTransfer', { body: { recipientDeviceId: b.id, clientRequestId: randomUUID(), items: [{ clientItemId: 'f', kind: 'FILE', name: 'f.bin', sizeBytes: size, sha256: 'a'.repeat(64) }] } });

  test('동시에 들어온 예약을 합산해 그룹 용량을 넘기지 않는다', async () => {
    const results = await Promise.all(Array.from({ length: 6 }, () => reserve(3000)));
    assert.equal(results.filter((r) => r.status === 201).length, 3);
    const rejected = results.filter((r) => r.status !== 201);
    assert.ok(rejected.every((r) => r.status === 413 && r.body.code === 'QUOTA_EXCEEDED'));
    const limits = await a.call('getLimits');
    assert.equal(limits.body.groupUsedBytes, 9000);
    assert.equal(limits.body.groupQuotaBytes, 10_000);
    assert.equal(limits.body.retentionDays, 7);
    assert.equal(limits.body.incompleteUploadHours, 24);
  });

  test('24시간 안에 끝내지 못한 업로드는 만료되어 예약이 풀린다', async () => {
    await q.ctx.db.query(`UPDATE transfers SET created_at = now() - interval '25 hours'`);
    const r = await sweep(q.ctx);
    assert.equal(r.expiredIncomplete, 3);
    assert.equal((await a.call('getLimits')).body.groupUsedBytes, 0);
    assert.equal((await reserve(9000)).status, 201);
    await q.ctx.db.query(`UPDATE transfers SET created_at = now() - interval '25 hours'`);
    await sweep(q.ctx);
  });

  test('QA-09 보관 기간이 지나면 객체와 예약 공간이 해제되고, 이미 받은 사본에는 영향이 없다', async () => {
    const data = randomBytes(8000);
    const sent = await sendFiles(q, a, b, [{ name: '보관.bin', data }]);
    const id = sent.body.items[0].id;
    const local = (await download(b, id)).data; // 기기에 저장한 사본
    await b.call('putReceipt', { id, body: { status: 'SAVED' } });
    const key = (await q.ctx.db.query('SELECT object_key FROM items WHERE id = $1', [id])).rows[0].object_key;
    assert.ok(await q.ctx.store.head(key));
    assert.equal((await a.call('getLimits')).body.groupUsedBytes, 8000);

    await q.ctx.db.query(`UPDATE transfers SET expires_at = now() - interval '1 second' WHERE id = $1`, [sent.body.transferId]);
    // 정리 작업이 돌기 전이라도 만료된 전송은 내려받을 수 없다
    assert.equal((await b.call('createDownload', { id })).body.code, 'ITEM_EXPIRED');
    const r = await sweep(q.ctx);
    assert.equal(r.expiredReady, 1);
    assert.equal(r.cleaned, 1);
    assert.equal(await q.ctx.store.head(key), null);
    assert.equal((await a.call('getLimits')).body.groupUsedBytes, 0);

    const view = await a.call('getTransfer', { id: sent.body.transferId });
    assert.equal(view.body.status, 'EXPIRED');
    assert.equal(view.body.items[0].state, 'EXPIRED');
    assert.equal(view.body.items[0].receipt.status, 'SAVED', '저장 기록은 남는다');
    const expired = await b.call('createDownload', { id });
    assert.equal(expired.status, 410);
    assert.equal(expired.body.code, 'ITEM_EXPIRED');
    assert.equal(sha256(local), sha256(data));
    assert.deepEqual(await sweep(q.ctx).then((x) => [x.expiredReady, x.cleaned]), [0, 0]);
  });

  test('저장소 삭제가 실패하면 표시가 남아 다음 정리 때 다시 시도한다', async () => {
    const sent = await sendFiles(q, a, b, [{ name: 'retry.bin', data: randomBytes(100) }]);
    await q.ctx.db.query(`UPDATE transfers SET expires_at = now() - interval '1 second' WHERE id = $1`, [sent.body.transferId]);
    const realDelete = q.ctx.store.delete.bind(q.ctx.store);
    q.ctx.store.delete = async () => {
      throw new Error('storage down');
    };
    const first = await sweep(q.ctx);
    assert.equal(first.cleanupFailed, 1);
    q.ctx.store.delete = realDelete;
    const second = await sweep(q.ctx);
    assert.equal(second.cleaned, 1);
  });

  test('중계본 삭제는 서버 사본만 지우고 텍스트·링크 내용도 지운다', async () => {
    const sent = await sendFiles(q, a, b, [{ name: 'relay.bin', data: randomBytes(100) }]);
    const text = await a.call('createTransfer', { body: { recipientDeviceId: b.id, clientRequestId: randomUUID(), items: [{ clientItemId: 't', kind: 'TEXT', text: '지울 메모' }] } });
    const del = await b.call('deleteRelayCopy', { id: sent.body.transferId });
    assert.equal(del.body.status, 'EXPIRED');
    assert.equal((await b.call('createDownload', { id: sent.body.items[0].id })).status, 410);
    const delText = await a.call('deleteRelayCopy', { id: text.body.transferId });
    assert.equal(delText.body.items[0].text, null);
    assert.equal((await a.call('getLimits')).body.groupUsedBytes, 0);
  });
});
