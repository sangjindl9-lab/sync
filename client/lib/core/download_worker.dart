import 'dart:async';
import 'dart:io';

import 'api_client.dart';
import 'backoff.dart';
import 'file_naming.dart';
import 'file_saver.dart';
import 'local_db.dart';
import 'models.dart';
import 'save_rules.dart';

/// 받은 파일을 어디에 둘지 정하는 정책(플랫폼마다 다르다).
abstract class SavePolicy {
  /// 자동으로 저장할 폴더를 정한다. 직접 저장이 필요하면 manual, 저장할 수 없으면 error.
  SaveDecision decide(LocalItem item, LocalTransfer transfer);
}

/// 받기 처리기.
/// 임시 파일에 받고(이어받기 지원) → 크기·SHA-256 검증 → 덮어쓰지 않는 이동 → 수신 확인.
/// 모든 단계가 SQLite 수신 저널에 남아, 앱이 다시 실행되거나 같은 이벤트를 또 받아도 파일을 두 번 저장하지 않는다.
class DownloadWorker {
  DownloadWorker(this._api, this._db, this._policy, this._onChange, {Backoff? backoff}) : _backoff = backoff ?? Backoff();

  final ApiClient _api;
  final LocalDb _db;
  final SavePolicy _policy;
  final void Function() _onChange;
  final Backoff _backoff;

  bool _running = false;
  bool _again = false;
  Timer? _retryTimer;

  static const _active = [LocalState.pending, LocalState.downloading, LocalState.verified];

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
    await flushReceipts();
    DateTime? earliest;
    for (final item in _db.itemsInStates(_active, outgoing: false)) {
      if (!item.isFile) continue;
      if (item.nextAttemptAt != null && item.nextAttemptAt!.isAfter(DateTime.now())) {
        if (earliest == null || item.nextAttemptAt!.isBefore(earliest)) earliest = item.nextAttemptAt;
        continue;
      }
      final next = await _processItem(item);
      if (next != null && (earliest == null || next.isBefore(earliest))) earliest = next;
      _onChange();
    }
    await flushReceipts();
    _retryTimer?.cancel();
    if (earliest != null) {
      final wait = earliest.difference(DateTime.now());
      _retryTimer = Timer(wait.isNegative ? Duration.zero : wait, kick);
    }
  }

  Future<DateTime?> _processItem(LocalItem item) async {
    final transfer = _db.transfer(item.transferId);
    if (transfer == null || item.serverId == null) return null;
    final size = item.sizeBytes ?? 0;
    final sha = item.sha256 ?? '';

    try {
      // 0) 이전 실행에서 저장 도중 끊겼는지 저널로 확인한다.
      if (item.candidatePath != null) {
        final recovery = await FileSaver.recover(candidatePath: item.candidatePath, tempPath: item.tempPath, expectedSha256: sha, expectedSize: size);
        if (recovery.kind == RecoveryKind.saved) {
          _markSaved(item.localId, recovery.path!);
          return null;
        }
        _db.updateItem(item.localId, {'candidate_path': null});
      }

      // 1) 저장 폴더 결정
      final ApprovedFolder target;
      if (item.targetFolder != null) {
        // 사용자가 이 항목에 직접 고른 폴더
        target = ApprovedFolder(item.targetFolder!, verifyFolder(item.targetFolder!));
      } else {
        final decision = _policy.decide(item, transfer);
        if (decision.kind == SaveDecisionKind.manual) {
          _db.setItemState(item.localId, LocalState.manual);
          return null;
        }
        if (decision.kind == SaveDecisionKind.error) {
          throw SaveException(decision.errorCode!, decision.message!);
        }
        target = decision.target!;
      }
      final realFolder = verifyFolder(target.folder, approvedRealPath: target.realPath);

      // 2) 임시 파일(최종 폴더와 같은 볼륨)에 받는다.
      final temp = await FileSaver.ensureTempFile(realFolder, item.localId);
      if (item.tempPath != null && item.tempPath != temp.path) {
        // 저장 폴더가 바뀌었다: 예전 폴더의 부분 파일은 우리가 만든 것이므로 치운다.
        try {
          await File(item.tempPath!).delete();
        } on FileSystemException {
          // 이미 없으면 그대로 둔다.
        }
      }
      final grant = await _api.post('/items/${item.serverId}/download') as Map<String, dynamic>;
      final etag = grant['etag'] as String;
      var offset = 0;
      if (await temp.exists()) {
        final have = await temp.length();
        // 객체 식별 정보가 같을 때만 이어받는다. 다르거나 더 크면 버리고 처음부터.
        if (item.etag == etag && item.tempPath == temp.path && have <= size) {
          offset = have;
        } else {
          await temp.delete();
        }
      }
      _db.updateItem(item.localId, {'local_state': LocalState.downloading.name, 'temp_path': temp.path, 'etag': etag, 'bytes_done': offset});
      _queueReceipt(item.localId, 'DOWNLOADING');
      _onChange();

      if (offset < size) {
        var response = await _api.openDownload(Uri.parse(grant['url'] as String), rangeStart: offset);
        if (offset > 0 && !_isValidRange(response.statusCode, response.headers['content-range'], offset, size)) {
          // Range 응답이 기대와 다르면 부분 파일을 버리고 다시 받는다.
          await response.stream.drain<void>().catchError((Object _) {});
          await temp.delete();
          offset = 0;
          final again = await _api.post('/items/${item.serverId}/download') as Map<String, dynamic>;
          response = await _api.openDownload(Uri.parse(again['url'] as String));
        }
        if (offset == 0 && response.statusCode != 200) {
          await response.stream.drain<void>().catchError((Object _) {});
          throw ApiException(status: response.statusCode, code: 'INTERNAL', message: '파일을 내려받지 못했습니다(${response.statusCode}).', retryable: true);
        }
        final sink = temp.openWrite(mode: offset > 0 ? FileMode.append : FileMode.write);
        var received = offset;
        var lastReport = DateTime.now();
        try {
          await for (final chunk in response.stream) {
            sink.add(chunk);
            received += chunk.length;
            if (received > size) throw SaveException('HASH_MISMATCH', '받은 파일이 원본보다 큽니다. 다시 받습니다.');
            final now = DateTime.now();
            if (now.difference(lastReport).inMilliseconds > 400) {
              lastReport = now;
              await sink.flush();
              _db.updateItem(item.localId, {'bytes_done': received});
              _onChange();
            }
          }
        } finally {
          await sink.flush().catchError((Object _) {});
          await sink.close().catchError((Object _) {});
        }
        _db.updateItem(item.localId, {'bytes_done': received});
      }

      // 3) 검증 후 최종 경로로 이동(후보 경로를 먼저 저널에 남긴다)
      _db.updateItem(item.localId, {'local_state': LocalState.verified.name});
      final finalPath = await FileSaver.commit(
        tempPath: temp.path,
        realFolder: realFolder,
        fileName: item.name ?? '받은 파일',
        expectedSha256: sha,
        expectedSize: size,
        recordCandidate: (candidate) async => _db.updateItem(item.localId, {'candidate_path': candidate}),
      );
      _markSaved(item.localId, finalPath);
      return null;
    } on ApiException catch (e) {
      if (e.isRevoked) rethrow;
      if (e.code == 'ITEM_EXPIRED') {
        _db.setItemState(item.localId, LocalState.expired, errorCode: e.code, errorMessage: e.message);
        return null;
      }
      if (e.retryable) return _scheduleRetry(item, e.code, e.message, e.retryAfter);
      _fail(item.localId, e.code, e.message);
      return null;
    } on SocketException {
      return _scheduleRetry(item, 'NETWORK', '받는 도중 연결이 끊겼습니다. 다시 연결되면 이어 받습니다.', null);
    } on HttpException {
      return _scheduleRetry(item, 'NETWORK', '받는 도중 연결이 끊겼습니다. 다시 연결되면 이어 받습니다.', null);
    } catch (e) {
      final save = SaveException.from(e);
      if (save.code == 'HASH_MISMATCH') {
        // 손상된 부분 파일은 버린다. 몇 번은 자동으로 다시 받는다.
        final tempPath = _db.item(item.localId)?.tempPath;
        if (tempPath != null) {
          try {
            await File(tempPath).delete();
          } on FileSystemException {
            // 이미 없으면 그대로 둔다.
          }
        }
        _db.updateItem(item.localId, {'bytes_done': 0, 'etag': null, 'candidate_path': null});
        if (item.attempts < 3) return _scheduleRetry(item, save.code, save.message, null);
      }
      // 디스크 부족·폴더 권한: 사용자가 조치한 뒤 같은 항목을 다시 시도한다.
      _fail(item.localId, save.code, save.message);
      return null;
    }
  }

  static bool _isValidRange(int status, String? contentRange, int offset, int size) {
    if (status != 206 || contentRange == null) return false;
    final m = RegExp(r'^bytes (\d+)-(\d+)/(\d+|\*)$').firstMatch(contentRange.trim());
    if (m == null) return false;
    return int.parse(m.group(1)!) == offset && (m.group(3) == '*' || int.parse(m.group(3)!) == size);
  }

  DateTime _scheduleRetry(LocalItem item, String code, String message, Duration? retryAfter) {
    final attempt = item.attempts + 1;
    final at = DateTime.now().add(retryAfter ?? _backoff.delayFor(attempt));
    _db.updateItem(item.localId, {
      'local_state': LocalState.pending.name,
      'attempts': attempt,
      'next_attempt_at': at.toIso8601String(),
      'last_error_code': code,
      'last_error_message': message,
    });
    return at;
  }

  void _fail(String localId, String code, String message) {
    _db.updateItem(localId, {
      'local_state': LocalState.failed.name,
      'last_error_code': code,
      'last_error_message': message,
      'receipt_pending': 'FAILED:$code',
    });
  }

  /// 파일이 최종 경로에 기록된 뒤에만 "기기에 저장됨"으로 표시하고 수신 확인을 예약한다.
  void _markSaved(String localId, String finalPath) {
    _db.updateItem(localId, {
      'local_state': LocalState.saved.name,
      'final_path': finalPath,
      'candidate_path': null,
      'temp_path': null,
      'attempts': 0,
      'next_attempt_at': null,
      'last_error_code': null,
      'last_error_message': null,
      'receipt_pending': 'SAVED',
    });
  }

  void _queueReceipt(String localId, String status) => _db.updateItem(localId, {'receipt_pending': status});

  /// 링크 열기·텍스트 복사 같은 행동의 성공 표시
  void recordAction(String localId, String status) {
    _db.updateItem(localId, {'action_done': 1, 'receipt_pending': status});
    _onChange();
    unawaited(flushReceipts());
  }

  /// 아직 서버에 전하지 못한 수신 확인을 보낸다(멱등이라 여러 번 보내도 된다).
  Future<void> flushReceipts() async {
    for (final item in _db.itemsWithPendingReceipt()) {
      final parts = item.receiptPending!.split(':');
      try {
        final res = await _api.put('/items/${item.serverId}/receipt', body: {'status': parts[0], if (parts.length > 1) 'errorCode': parts[1]}) as Map<String, dynamic>;
        // 그 사이 더 새로운 확인이 예약됐으면 지우지 않는다.
        if (_db.item(item.localId)?.receiptPending == item.receiptPending) {
          _db.updateItem(item.localId, {'receipt_pending': null, 'receipt_status': res['status']});
        }
      } on ApiException catch (e) {
        if (e.isRevoked) rethrow;
        if (!e.retryable) _db.updateItem(item.localId, {'receipt_pending': null});
      }
    }
  }

  /// 실패했거나 직접 저장을 기다리는 항목을 다시 시도한다. [folder] 를 주면 그 폴더로 저장한다.
  void retry(String localId, {String? folder}) {
    final item = _db.item(localId);
    if (item == null) return;
    if (![LocalState.failed, LocalState.manual, LocalState.pending].contains(item.localState)) return;
    _db.updateItem(localId, {
      'local_state': LocalState.pending.name,
      if (folder != null) 'target_folder': folder,
      'attempts': 0,
      'next_attempt_at': null,
      'last_error_code': null,
      'last_error_message': null,
    });
    _onChange();
    unawaited(kick());
  }
}
