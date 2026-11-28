// 수신 저널·대기열 저장소 테스트. 시스템의 libsqlite3 가 필요하다(Ubuntu: libsqlite3-dev).
import 'package:baroieum/contract/contract.g.dart';
import 'package:baroieum/core/local_db.dart';
import 'package:baroieum/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> serverTransfer({
  String id = 't-1',
  String sender = 'phone',
  String recipient = 'pc',
  String state = 'READY',
  String? receipt,
  String clientRequestId = 'req-1',
  List<Map<String, dynamic>>? items,
}) =>
    {
      'transferId': id,
      'senderDeviceId': sender,
      'recipientDeviceId': recipient,
      'clientRequestId': clientRequestId,
      'replyToTransferId': null,
      'shortcutId': null,
      'status': 'READY',
      'createdAt': '2026-11-28T03:00:00.000Z',
      'expiresAt': '2026-12-05T03:00:00.000Z',
      'items': items ??
          [
            {
              'id': 'i-1', 'clientItemId': 'c-1', 'kind': 'PHOTO', 'state': state, 'name': '영수증.jpg', 'mediaType': 'image/jpeg',
              'sizeBytes': 10, 'sha256': 'a' * 64, 'text': null, 'url': null, 'title': null, 'failureCode': null,
              'receipt': receipt == null ? null : {'itemId': 'i-1', 'status': receipt, 'errorCode': null, 'savedAt': null, 'updatedAt': '2026-11-28T03:01:00.000Z'},
            },
          ],
    };

void main() {
  late LocalDb db;
  setUp(() => db = LocalDb.memory());
  tearDown(() => db.close());

  test('QA-08 같은 수신 이벤트를 다시 받아도 항목이 하나이고 저장 상태가 되돌아가지 않는다', () {
    final first = db.applyServerTransfer(serverTransfer(), selfDeviceId: 'pc');
    expect(first, ['i-1']);
    expect(db.item('i-1')!.localState, LocalState.pending);

    // 저장을 마친 뒤 같은 이벤트가 또 온다
    db.updateItem('i-1', {'local_state': LocalState.saved.name, 'final_path': r'C:\받은 파일\영수증.jpg'});
    final again = db.applyServerTransfer(serverTransfer(), selfDeviceId: 'pc');
    expect(again, isEmpty, reason: '새로 받을 항목으로 다시 잡히면 안 된다');
    expect(db.transfers(outgoing: false).length, 1);
    expect(db.itemsOf('t-1').length, 1);
    expect(db.item('i-1')!.localState, LocalState.saved);
    expect(db.item('i-1')!.finalPath, r'C:\받은 파일\영수증.jpg');
    expect(db.itemsInStates([LocalState.pending], outgoing: false), isEmpty);
  });

  test('QA-09 서버 중계본이 만료돼도 이미 저장한 사본의 기록은 남는다', () {
    db.applyServerTransfer(serverTransfer(), selfDeviceId: 'pc');
    db.updateItem('i-1', {'local_state': LocalState.saved.name, 'final_path': '/x/영수증.jpg'});
    db.applyServerTransfer(serverTransfer(state: 'EXPIRED'), selfDeviceId: 'pc');
    final item = db.item('i-1')!;
    expect(item.serverState, ItemState.expired);
    expect(item.localState, LocalState.saved);
    expect(describeItem(item, outgoing: false).label, contains('기기에 저장됨'));
  });

  test('받기 전에 만료된 항목은 만료로 바뀐다', () {
    db.applyServerTransfer(serverTransfer(), selfDeviceId: 'pc');
    db.applyServerTransfer(serverTransfer(state: 'EXPIRED'), selfDeviceId: 'pc');
    expect(db.item('i-1')!.localState, LocalState.expired);
  });

  test('올라오는 중이던 항목이 READY 가 되면 받을 차례가 된다', () {
    expect(db.applyServerTransfer(serverTransfer(state: 'UPLOADING'), selfDeviceId: 'pc'), isEmpty);
    expect(db.item('i-1')!.localState, LocalState.queued);
    expect(db.applyServerTransfer(serverTransfer(), selfDeviceId: 'pc'), ['i-1']);
    expect(db.item('i-1')!.localState, LocalState.pending);
  });

  test('보낸 전송: 서버 업로드 완료와 상대 기기 저장을 구분해 표시한다', () {
    final transfer = LocalTransfer(localId: 'req-1', outgoing: true, peerDeviceId: 'pc', createdAt: DateTime.utc(2026, 11, 28));
    db.insertTransfer(transfer, [
      LocalItem(localId: 'c-1', transferId: 'req-1', kind: ItemKind.photo, name: '영수증.jpg', sourcePath: '/s/영수증.jpg', localState: LocalState.uploading),
    ]);
    // 서버 응답을 받기 전에 끊겼다가, 수신 목록 동기화로 서버 ID를 알게 된다
    db.applyServerTransfer(serverTransfer(), selfDeviceId: 'phone');
    var item = db.item('c-1')!;
    expect(db.transfer('req-1')!.serverId, 't-1');
    expect(item.serverId, 'i-1');
    expect(item.localState, LocalState.sent);
    expect(describeItem(item, outgoing: true).label, '받을 수 있음', reason: '서버에 올라간 것만으로는 저장됨이 아니다');

    db.applyServerTransfer(serverTransfer(receipt: 'SAVED'), selfDeviceId: 'phone');
    item = db.item('c-1')!;
    expect(describeItem(item, outgoing: true).label, '기기에 저장됨');
    expect(db.transfers(outgoing: true).length, 1);
  });

  test('QA-05 자동 복사 대상은 새 텍스트 한 번뿐이고 다시 실행해도 예전 텍스트는 나오지 않는다', () {
    Map<String, dynamic> text(String id, String body) => serverTransfer(id: id, clientRequestId: 'r-$id', items: [
          {
            'id': 'i-$id', 'clientItemId': 'c', 'kind': 'TEXT', 'state': 'READY', 'name': null, 'mediaType': null, 'sizeBytes': null,
            'sha256': null, 'text': body, 'url': null, 'title': null, 'failureCode': null, 'receipt': null,
          },
        ]);
    db.applyServerTransfer(text('a', '첫 메모'), selfDeviceId: 'pc');
    expect(db.takeUncheckedTexts().map((i) => i.text), ['첫 메모']);
    expect(db.takeUncheckedTexts(), isEmpty, reason: '한 번 검토한 텍스트는 다시 나오지 않는다');
    // 같은 이벤트 재수신·앱 재실행에도 다시 나오지 않는다
    db.applyServerTransfer(text('a', '첫 메모'), selfDeviceId: 'pc');
    expect(db.takeUncheckedTexts(), isEmpty);
    db.applyServerTransfer(text('b', '둘째 메모'), selfDeviceId: 'pc');
    expect(db.takeUncheckedTexts().map((i) => i.text), ['둘째 메모']);
  });

  test('설정과 저장 규칙은 이 기기에만 보관된다', () {
    expect(db.getFlag('auto_save'), isFalse, reason: '자동 저장은 처음에 꺼져 있다');
    expect(db.getFlag('auto_copy'), isFalse, reason: '자동 복사는 처음에 꺼져 있다');
    expect(db.getFlag('keep_in_tray'), isFalse);
    expect(db.getFlag('launch_at_login'), isFalse);
    db.setValue('inbox_cursor', '42');
    expect(db.getValue('inbox_cursor'), '42');
    db.wipe();
    expect(db.getValue('inbox_cursor'), isNull);
  });
}
