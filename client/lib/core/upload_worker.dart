import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../contract/contract.g.dart';
import 'api_client.dart';
import 'backoff.dart';
import 'file_saver.dart';
import 'local_db.dart';
import 'models.dart';

/// 보내기 대기열 처리기.
/// 해시 계산 → 전송 생성(멱등) → 멀티파트 업로드(저장소의 파트 목록 기준 재개) → 완료.
/// 앱이 다시 실행되면 SQLite 에 남은 상태에서 이어 간다.
class UploadWorker {
  UploadWorker(this._api, this._db, this._onChange, {Backoff? backoff}) : _backoff = backoff ?? Backoff();

  final ApiClient _api;
  final LocalDb _db;
  final void Function() _onChange;
  final Backoff _backoff;

  bool _running = false;
  bool _again = false;
  Timer? _retryTimer;

  static const _active = [LocalState.queued, LocalState.hashing, LocalState.creating, LocalState.uploading, LocalState.completing];

  Future<void> kick() async {
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      do {
        _again = false;
        await _runOnce();
      } while (_again);
    } finally {
      _running = false;
    }
  }

  void dispose() => _retryTimer?.cancel();

  Future<void> _runOnce() async {
    final pending = _db.itemsInStates(_active, outgoing: true);
    final transferIds = <String>[];
    for (final i in pending) {
      if (!transferIds.contains(i.transferId)) transferIds.add(i.transferId);
    }
    DateTime? earliestRetry;
    for (final id in transferIds) {
      final next = await _processTransfer(id);
      if (next != null && (earliestRetry == null || next.isBefore(earliestRetry))) earliestRetry = next;
    }
    _retryTimer?.cancel();
    if (earliestRetry != null) {
      final wait = earliestRetry.difference(DateTime.now());
      _retryTimer = Timer(wait.isNegative ? Duration.zero : wait, kick);
    }
  }

  /// 전송 하나를 가능한 데까지 진행한다. 나중에 다시 시도할 시각이 있으면 돌려준다.
  Future<DateTime?> _processTransfer(String localId) async {
    var transfer = _db.transfer(localId);
    if (transfer == null) return null;

    // 유효 기간이 지난 전송은 끝낸다.
    if (transfer.expiresAt != null && transfer.expiresAt!.isBefore(DateTime.now())) {
      for (final i in transfer.items.where((i) => _active.contains(i.localState))) {
        _db.setItemState(i.localId, LocalState.expired, errorCode: 'ITEM_EXPIRED', errorMessage: '기한 안에 올리지 못해 만료되었습니다. 다시 보내 주세요.');
      }
      _onChange();
      return null;
    }

    // 1) 파일 크기와 SHA-256 (스트리밍)
    for (final item in transfer.items) {
      if (!item.isFile || item.sha256 != null || !_active.contains(item.localState)) continue;
      _db.setItemState(item.localId, LocalState.hashing);
      _onChange();
      try {
        final file = File(item.sourcePath!);
        final size = await file.length();
        final hash = await sha256OfFile(item.sourcePath!);
        _db.updateItem(item.localId, {'size_bytes': size, 'sha256': hash, 'local_state': LocalState.creating.name});
      } on FileSystemException {
        _db.setItemState(item.localId, LocalState.copyFailed, errorCode: 'COPY_FAILED', errorMessage: '파일을 읽을 수 없습니다. 원본이 옮겨졌거나 권한이 없습니다.');
      }
      _onChange();
    }

    // 2) 전송 생성. 같은 clientRequestId·같은 내용으로만 다시 보낸다(본문을 저장해 둔다).
    transfer = _db.transfer(localId)!;
    if (transfer.serverId == null) {
      final bodyKey = 'create_body_$localId';
      var bodyJson = _db.getValue(bodyKey);
      if (bodyJson == null) {
        final sendable = transfer.items.where((i) => _active.contains(i.localState)).toList();
        if (sendable.isEmpty) return null;
        bodyJson = jsonEncode({
          'recipientDeviceId': transfer.peerDeviceId,
          'clientRequestId': transfer.localId,
          if (transfer.replyTo != null) 'replyToTransferId': transfer.replyTo,
          if (transfer.shortcutId != null) 'shortcutId': transfer.shortcutId,
          'items': [
            for (final i in sendable)
              {
                'clientItemId': i.localId,
                'kind': i.kind.wire,
                if (i.isFile) ...{'name': i.name, 'mediaType': i.mediaType ?? 'application/octet-stream', 'sizeBytes': i.sizeBytes, 'sha256': i.sha256},
                if (i.kind == ItemKind.text) 'text': i.text,
                if (i.kind == ItemKind.url) 'url': i.url,
                if (i.kind == ItemKind.url && i.title != null) 'title': i.title,
              },
          ],
        });
        _db.setValue(bodyKey, bodyJson);
      }
      try {
        final res = await _api.post('/transfers', body: jsonDecode(bodyJson)) as Map<String, dynamic>;
        _db.transaction(() {
          _db.setTransferServer(localId, res['transferId'] as String, DateTime.parse(res['expiresAt'] as String));
          for (final raw in (res['items'] as List).cast<Map<String, dynamic>>()) {
            final local = _db.item(raw['clientItemId'] as String);
            if (local == null) continue;
            final ready = raw['state'] == 'READY';
            _db.updateItem(local.localId, {
              'server_id': raw['id'],
              'server_state': raw['state'],
              if (_active.contains(local.localState)) 'local_state': (ready ? LocalState.sent : LocalState.uploading).name,
              'attempts': 0,
              'next_attempt_at': null,
              'last_error_code': null,
              'last_error_message': null,
            });
          }
          _db.setValue(bodyKey, null);
        });
        _onChange();
      } on ApiException catch (e) {
        if (e.isRevoked) rethrow;
        final sendable = transfer.items.where((i) => _active.contains(i.localState)).toList();
        if (e.retryable) {
          final attempt = (sendable.isEmpty ? 0 : sendable.first.attempts) + 1;
          final at = DateTime.now().add(e.retryAfter ?? _backoff.delayFor(attempt));
          for (final i in sendable) {
            _db.updateItem(i.localId, {'attempts': attempt, 'next_attempt_at': at.toIso8601String(), 'last_error_code': e.code, 'last_error_message': e.message});
          }
          _onChange();
          return at;
        }
        for (final i in sendable) {
          _db.setItemState(i.localId, LocalState.failed, errorCode: e.code, errorMessage: e.message);
        }
        _db.setValue(bodyKey, null);
        _onChange();
        return null;
      }
    }

    // 3) 파일 업로드
    DateTime? retryAt;
    for (final item in _db.itemsOf(localId)) {
      if (item.localState != LocalState.uploading && item.localState != LocalState.completing) continue;
      if (item.nextAttemptAt != null && item.nextAttemptAt!.isAfter(DateTime.now())) {
        if (retryAt == null || item.nextAttemptAt!.isBefore(retryAt)) retryAt = item.nextAttemptAt;
        continue;
      }
      try {
        await _uploadItem(item);
        _db.updateItem(item.localId, {'attempts': 0, 'next_attempt_at': null});
      } on ApiException catch (e) {
        if (e.isRevoked) rethrow;
        if (_isCanceled(item.localId)) continue;
        if (e.code == 'ITEM_EXPIRED') {
          _db.setItemState(item.localId, LocalState.expired, errorCode: e.code, errorMessage: e.message);
        } else if (e.retryable) {
          final attempt = item.attempts + 1;
          final at = DateTime.now().add(e.retryAfter ?? _backoff.delayFor(attempt));
          _db.updateItem(item.localId, {'attempts': attempt, 'next_attempt_at': at.toIso8601String(), 'last_error_code': e.code, 'last_error_message': e.message});
          if (retryAt == null || at.isBefore(retryAt)) retryAt = at;
        } else {
          _db.setItemState(item.localId, LocalState.failed, errorCode: e.code, errorMessage: e.message);
          if (e.code == 'HASH_MISMATCH') _db.updateItem(item.localId, {'server_state': 'FAILED'});
        }
      } on FileSystemException {
        _db.setItemState(item.localId, LocalState.failed, errorCode: 'COPY_FAILED', errorMessage: '파일을 읽을 수 없습니다. 원본이 옮겨졌거나 권한이 없습니다.');
      }
      _onChange();
    }
    return retryAt;
  }

  bool _isCanceled(String localId) => _db.item(localId)?.localState == LocalState.canceled;

  Future<void> _uploadItem(LocalItem item) async {
    final sid = item.serverId!;
    final file = File(item.sourcePath!);
    final size = item.sizeBytes!;

    // 서버(저장소) 기준으로 어디까지 올라갔는지 확인한다.
    final status = await _api.post('/items/$sid/upload') as Map<String, dynamic>;
    if (status['state'] == 'READY') {
      _db.updateItem(item.localId, {'local_state': LocalState.sent.name, 'server_state': 'READY', 'bytes_done': size});
      return;
    }
    final partSize = status['partSizeBytes'] as int;
    final partCount = status['partCount'] as int;
    final concurrency = math.max(1, math.min(6, status['partConcurrency'] as int));
    int expected(int n) => n < partCount ? partSize : size - partSize * (partCount - 1);

    final done = <int>{};
    for (final p in (status['uploadedParts'] as List).cast<Map<String, dynamic>>()) {
      final n = p['partNumber'] as int;
      if (n >= 1 && n <= partCount && p['sizeBytes'] == expected(n)) done.add(n);
    }
    var bytesDone = done.fold<int>(0, (sum, n) => sum + expected(n));
    _db.updateItem(item.localId, {'bytes_done': bytesDone, 'local_state': LocalState.uploading.name});
    _onChange();

    final missing = [for (var n = 1; n <= partCount; n++) if (!done.contains(n)) n];
    // 서명 URL은 수명이 짧으므로 몇 개씩 받아 바로 쓴다.
    for (var offset = 0; offset < missing.length; offset += concurrency * 2) {
      if (_isCanceled(item.localId)) return;
      final batch = missing.sublist(offset, math.min(offset + concurrency * 2, missing.length));
      final signed = await _api.post('/items/$sid/upload/parts', body: {'partNumbers': batch}) as Map<String, dynamic>;
      final queue = (signed['parts'] as List).cast<Map<String, dynamic>>().toList();
      Future<void> lane() async {
        while (queue.isNotEmpty) {
          if (_isCanceled(item.localId)) return;
          final part = queue.removeAt(0);
          final n = part['partNumber'] as int;
          final start = (n - 1) * partSize;
          await _api.putPart(Uri.parse(part['url'] as String), file, start, start + expected(n));
          bytesDone += expected(n);
          _db.updateItem(item.localId, {'bytes_done': bytesDone});
          _onChange();
        }
      }

      await Future.wait([for (var i = 0; i < concurrency; i++) lane()]);
    }
    if (_isCanceled(item.localId)) return;

    _db.updateItem(item.localId, {'local_state': LocalState.completing.name});
    _onChange();
    final completed = await _api.post('/items/$sid/upload/complete') as Map<String, dynamic>;
    if (completed['state'] == 'READY') {
      // 여기까지는 "서버에 올라감"이다. 상대 기기의 저장 여부는 수신 확인으로 따로 표시한다.
      _db.updateItem(item.localId, {'local_state': LocalState.sent.name, 'server_state': 'READY', 'bytes_done': size});
    } else {
      // 다른 요청이 검증 중: 잠시 뒤 다시 확인한다.
      throw ApiException(status: 202, code: 'UPLOAD_INCOMPLETE', message: '서버가 파일을 확인하는 중입니다.', retryable: true, retryAfter: const Duration(seconds: 3));
    }
  }

  /// 항목 취소(READY 전). 서버 쪽 업로드도 정리한다.
  Future<void> cancel(String localItemId) async {
    final item = _db.item(localItemId);
    if (item == null || !_active.contains(item.localState)) return;
    _db.setItemState(localItemId, LocalState.canceled);
    _onChange();
    if (item.serverId != null) {
      try {
        await _api.delete('/items/${item.serverId}/upload');
      } on ApiException {
        // 서버 쪽은 미완료 업로드 정리 작업이 치운다.
      }
    }
  }

  /// 실패한 항목을 같은 항목 ID 그대로 다시 시도한다.
  /// 서버에서 이미 끝난 항목(검증 실패·만료·취소)처럼 그대로는 이어 갈 수 없으면 false 를 돌려준다
  /// (그때는 사용자가 "다시 보내기"를 골라 새 전송을 만든다).
  bool retry(String localItemId) {
    final item = _db.item(localItemId);
    if (item == null || (item.localState != LocalState.failed && item.localState != LocalState.copyFailed)) return false;
    final transfer = _db.transfer(item.transferId);
    if (transfer == null) return false;
    final LocalState next;
    if (transfer.serverId == null) {
      next = item.isFile && item.sha256 == null ? LocalState.queued : LocalState.creating;
    } else if (item.serverId != null && (item.serverState == ItemState.reserved || item.serverState == ItemState.uploading || item.serverState == ItemState.verifying)) {
      next = LocalState.uploading;
    } else {
      return false;
    }
    _db.updateItem(localItemId, {
      'local_state': next.name,
      'attempts': 0,
      'next_attempt_at': null,
      'last_error_code': null,
      'last_error_message': null,
    });
    _onChange();
    unawaited(kick());
    return true;
  }
}
