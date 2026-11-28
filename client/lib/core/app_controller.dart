import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../config.dart';
import '../contract/contract.g.dart';
import 'api_client.dart';
import 'backoff.dart';
import 'download_worker.dart';
import 'file_naming.dart';
import 'identity.dart';
import 'link_validation.dart';
import 'local_db.dart';
import 'models.dart';
import 'save_rules.dart';
import 'upload_worker.dart';

class AppPaths {
  AppPaths({required this.support, required this.documents});

  /// 앱 전용 데이터 폴더
  final String support;

  /// 사용자 문서 폴더(모바일에서는 앱 문서 폴더)
  final String documents;

  String get dbPath => p.join(support, 'baroieum.sqlite');

  /// 공유로 들어온 항목을 보내기 전까지 보관하는 앱 관리 임시 공간
  String get stagingDir => p.join(support, 'staging');

  /// 모바일에서 받은 파일을 두는 앱 내부 폴더
  String get receivedDir => p.join(documents, 'received');

  /// PDF 편집 작업 사본
  String get pdfWorkDir => p.join(support, 'pdf-work');
}

enum AppPhase { loading, onboarding, ready, revoked }

/// 보낼 파일 하나(이미 앱이 읽을 수 있는 경로에 있다)
class OutgoingFile {
  OutgoingFile({required this.path, required this.name, this.mediaType, this.copyError});
  final String path;
  final String name;
  final String? mediaType;

  /// 공유 항목을 복사하지 못했으면 그 이유(이 항목은 보내지 않고 따로 표시한다)
  final String? copyError;
}

class PairingAttempt {
  PairingAttempt({required this.requestId, required this.requestSecret, required this.confirmCode, required this.expiresAt});
  final String requestId;
  final String requestSecret;
  final String confirmCode;
  final DateTime expiresAt;

  Map<String, dynamic> toJson() =>
      {'requestId': requestId, 'requestSecret': requestSecret, 'confirmCode': confirmCode, 'expiresAt': expiresAt.toIso8601String()};
  factory PairingAttempt.fromJson(Map<String, dynamic> j) => PairingAttempt(
      requestId: j['requestId'] as String,
      requestSecret: j['requestSecret'] as String,
      confirmCode: j['confirmCode'] as String,
      expiresAt: DateTime.parse(j['expiresAt'] as String));
}

class InviteInfo {
  InviteInfo({required this.qrPayload, required this.manualCode, required this.expiresAt});
  final String qrPayload;
  final String manualCode;
  final DateTime expiresAt;
}

ItemKind kindForFile(String name, String? mediaType) {
  final ext = p.extension(name).toLowerCase();
  final mime = (mediaType ?? '').toLowerCase();
  if (ext == '.pdf' || mime == 'application/pdf') return ItemKind.pdf;
  if (mime.startsWith('image/') || const ['.jpg', '.jpeg', '.png', '.heic', '.heif', '.gif', '.webp', '.bmp'].contains(ext)) return ItemKind.photo;
  if (mime.startsWith('video/') || const ['.mp4', '.mov', '.m4v', '.mkv', '.avi', '.webm', '.3gp'].contains(ext)) return ItemKind.video;
  return ItemKind.file;
}

String mediaTypeForFile(String name, String? given) {
  if (given != null && RegExp(r'^[A-Za-z0-9!#$&^_.+-]+/[A-Za-z0-9!#$&^_.+-]+$').hasMatch(given)) return given;
  const byExt = {
    '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.png': 'image/png', '.heic': 'image/heic', '.gif': 'image/gif', '.webp': 'image/webp',
    '.mp4': 'video/mp4', '.mov': 'video/quicktime', '.pdf': 'application/pdf', '.txt': 'text/plain', '.zip': 'application/zip',
  };
  return byExt[p.extension(name).toLowerCase()] ?? 'application/octet-stream';
}

/// 앱의 상태와 동작을 한데 묶는다. 화면은 이 객체를 구독한다.
class AppController extends ChangeNotifier implements SavePolicy {
  AppController({required this.paths, SecretStore? secrets, ApiClient? api})
      : identity = DeviceIdentity(secrets ?? const PlatformSecretStore()),
        _secrets = secrets ?? const PlatformSecretStore(),
        api = api ?? ApiClient();

  final AppPaths paths;
  final DeviceIdentity identity;
  final SecretStore _secrets;
  final ApiClient api;
  late final LocalDb db;
  late final UploadWorker uploads;
  late final DownloadWorker downloads;

  AppPhase phase = AppPhase.loading;
  bool online = false;
  String? syncError;
  List<DeviceInfo> devices = [];
  List<ShortcutInfo> shortcuts = [];
  List<PairingRequestInfo> pendingRequests = [];
  Map<String, dynamic>? limits;

  Future<String?>? _refreshing;
  bool _syncing = false;
  bool _syncAgain = false;
  WebSocket? _socket;
  Timer? _socketRetry;
  Timer? _poll;
  int _socketAttempts = 0;
  final _backoff = Backoff(base: const Duration(seconds: 2), max: const Duration(minutes: 2));
  bool _disposed = false;

  bool get isWindows => Platform.isWindows;
  String? get selfId => identity.deviceId;
  DeviceInfo? get self {
    for (final d in devices) {
      if (d.id == selfId) return d;
    }
    return null;
  }

  List<DeviceInfo> get otherDevices => devices.where((d) => d.id != selfId && d.isActive).toList();
  List<DeviceInfo> targets(FormFactor form) => otherDevices.where((d) => d.formFactor == form).toList();
  DeviceInfo? device(String id) {
    for (final d in devices) {
      if (d.id == id) return d;
    }
    return null;
  }

  String deviceLabel(String id) => device(id)?.label ?? '알 수 없는 기기';

  // ------------------------------------------------------------------ 시작

  Future<void> init() async {
    await Directory(paths.support).create(recursive: true);
    await Directory(paths.stagingDir).create(recursive: true);
    db = LocalDb.open(paths.dbPath);
    uploads = UploadWorker(api, db, _changed);
    downloads = DownloadWorker(api, db, this, _changed);
    api.onUnauthorized = _refreshSingleFlight;
    await identity.load();
    devices = db.devices();
    shortcuts = db.shortcuts();
    if (identity.isPaired) {
      phase = AppPhase.ready;
      notifyListeners();
      unawaited(_start());
    } else {
      phase = AppPhase.onboarding;
      notifyListeners();
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _start() async {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 90), (_) => unawaited(syncNow()));
    await syncNow(full: true);
    _connectSocket();
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    _socketRetry?.cancel();
    _socket?.close();
    uploads.dispose();
    downloads.dispose();
    super.dispose();
  }

  /// 앱이 다시 앞으로 왔을 때: 서버 상태부터 맞추고 대기열을 이어 간다.
  void onResume() {
    if (phase == AppPhase.ready) {
      unawaited(syncNow());
      if (_socket == null) _connectSocket();
    }
  }

  // ------------------------------------------------------------------ 인증

  Future<String?> _refreshSingleFlight() {
    // 토큰 갱신은 한 번에 한 건만 요청한다.
    return _refreshing ??= _obtainToken().whenComplete(() => _refreshing = null);
  }

  Future<String?> _obtainToken() async {
    final refresh = await identity.readRefreshToken();
    if (refresh != null) {
      try {
        final res = await api.post('/auth/refresh', body: {'refreshToken': refresh}, auth: false) as Map<String, dynamic>;
        await identity.writeRefreshToken(res['refreshToken'] as String);
        return res['accessToken'] as String;
      } on ApiException catch (e) {
        if (e.isNetwork || e.status >= 500 || e.status == 429) rethrow;
        if (e.isRevoked) {
          _setRevoked();
          return null;
        }
        // 갱신 토큰이 만료·폐기됨: 기기 키로 다시 증명한다.
      }
    }
    return _loginWithKey();
  }

  Future<String?> _loginWithKey() async {
    if (!identity.isPaired) return null;
    try {
      final ch = await api.post('/auth/challenge', body: {'deviceId': identity.deviceId}, auth: false) as Map<String, dynamic>;
      final signature = await identity.signChallenge(ch['challengeId'] as String, ch['nonce'] as String);
      final res = await api.post('/auth/token', body: {'challengeId': ch['challengeId'], 'deviceId': identity.deviceId, 'signature': signature}, auth: false)
          as Map<String, dynamic>;
      await identity.writeRefreshToken(res['refreshToken'] as String);
      return res['accessToken'] as String;
    } on ApiException catch (e) {
      if (e.isRevoked) {
        _setRevoked();
        return null;
      }
      rethrow;
    }
  }

  void _setRevoked() {
    phase = AppPhase.revoked;
    _socket?.close();
    _socket = null;
    _poll?.cancel();
    _changed();
  }

  Future<void> _ensureToken() async {
    if (api.accessToken != null) return;
    final token = await _refreshSingleFlight();
    if (token != null) api.accessToken = token;
  }

  /// 연결 해제 뒤나 처음부터 다시 시작할 때. 이미 기기에 저장한 파일은 그대로 둔다.
  Future<void> resetLocal() async {
    _socket?.close();
    _socket = null;
    _poll?.cancel();
    api.accessToken = null;
    await identity.reset();
    await _secrets.delete('pairing_attempt');
    db.wipe();
    devices = [];
    shortcuts = [];
    pendingRequests = [];
    phase = AppPhase.onboarding;
    _changed();
  }

  // ------------------------------------------------------------------ 그룹·페어링

  Map<String, dynamic> _identityBody(String label, DevicePlatform platform, FormFactor form) => {
        'publicKey': identity.publicKey,
        'platform': platform.wire,
        'formFactor': form.wire,
        'label': label.trim(),
        'installId': identity.installId,
      };

  /// "이 기기로 시작": 기기 키를 만들고 내 기기 그룹을 만든다.
  Future<void> startWithThisDevice({required String label, required DevicePlatform platform, required FormFactor form}) async {
    await identity.ensureKey();
    final res = await api.post('/groups', body: _identityBody(label, platform, form), auth: false) as Map<String, dynamic>;
    await identity.setMembership((res['device'] as Map<String, dynamic>)['id'] as String, res['groupId'] as String);
    api.accessToken = await _loginWithKey();
    phase = AppPhase.ready;
    _changed();
    unawaited(_start());
  }

  /// "기기 연결하기": QR 비밀값 또는 입력 코드로 연결을 요청한다.
  Future<PairingAttempt> requestPairing({String? secret, String? code, required String label, required DevicePlatform platform, required FormFactor form}) async {
    await identity.ensureKey();
    final res = await api.post('/pairing/requests',
        body: {..._identityBody(label, platform, form), if (secret != null) 'secret': secret, if (code != null) 'code': code}, auth: false) as Map<String, dynamic>;
    final attempt = PairingAttempt(
      requestId: res['requestId'] as String,
      requestSecret: res['requestSecret'] as String,
      confirmCode: res['confirmCode'] as String,
      expiresAt: DateTime.parse(res['expiresAt'] as String),
    );
    await _secrets.write('pairing_attempt', jsonEncode(attempt.toJson()));
    return attempt;
  }

  /// 앱이 꺼졌다 켜져도 승인 대기를 이어 가기 위한 기록
  Future<PairingAttempt?> savedPairingAttempt() async {
    final raw = await _secrets.read('pairing_attempt');
    if (raw == null) return null;
    final attempt = PairingAttempt.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    if (attempt.expiresAt.isBefore(DateTime.now())) {
      await _secrets.delete('pairing_attempt');
      return null;
    }
    return attempt;
  }

  Future<void> cancelPairingAttempt() => _secrets.delete('pairing_attempt');

  /// 승인 여부를 확인한다. 승인됐으면 가입을 마치고 true.
  Future<PairingStatus> checkPairing(PairingAttempt attempt) async {
    final res = await api.get('/pairing/requests/${attempt.requestId}', auth: false, headers: {'x-request-secret': attempt.requestSecret}) as Map<String, dynamic>;
    final info = PairingRequestInfo.fromJson(res);
    if (info.status == PairingStatus.approved && info.deviceId != null && info.groupId != null) {
      await identity.setMembership(info.deviceId!, info.groupId!);
      await _secrets.delete('pairing_attempt');
      api.accessToken = await _loginWithKey();
      phase = AppPhase.ready;
      _changed();
      unawaited(_start());
    } else if (info.status != PairingStatus.pending) {
      await _secrets.delete('pairing_attempt');
    }
    return info.status;
  }

  Future<InviteInfo> createInvite() async {
    await _ensureToken();
    final res = await api.post('/pairing/invites') as Map<String, dynamic>;
    return InviteInfo(qrPayload: res['qrPayload'] as String, manualCode: res['manualCode'] as String, expiresAt: DateTime.parse(res['expiresAt'] as String));
  }

  Future<void> refreshPendingRequests() async {
    await _ensureToken();
    final res = await api.get('/pairing/requests') as Map<String, dynamic>;
    pendingRequests = (res['requests'] as List).cast<Map<String, dynamic>>().map(PairingRequestInfo.fromJson).toList();
    _changed();
  }

  Future<void> approveRequest(String id) async {
    await api.post('/pairing/requests/$id/approve');
    await refreshPendingRequests();
    await refreshDevices();
  }

  Future<void> rejectRequest(String id) async {
    await api.post('/pairing/requests/$id/reject');
    await refreshPendingRequests();
  }

  // ------------------------------------------------------------------ 기기

  Future<void> refreshDevices() async {
    await _ensureToken();
    final res = await api.get('/devices') as Map<String, dynamic>;
    devices = (res['devices'] as List).cast<Map<String, dynamic>>().map(DeviceInfo.fromJson).toList();
    db.replaceDevices(devices);
    final sc = await api.get('/shortcuts') as Map<String, dynamic>;
    shortcuts = (sc['shortcuts'] as List).cast<Map<String, dynamic>>().map(ShortcutInfo.fromJson).toList();
    db.replaceShortcuts(shortcuts);
    _changed();
  }

  Future<void> renameDevice(String id, String label) async {
    await api.patch('/devices/$id', body: {'label': label.trim()});
    await refreshDevices();
  }

  /// 연결 해제. 자기 자신을 해제하면 이 기기의 연결 정보도 지운다.
  Future<void> revokeDevice(String id) async {
    await api.delete('/devices/$id');
    if (id == selfId) {
      await resetLocal();
    } else {
      await refreshDevices();
    }
  }

  Future<void> refreshLimits() async {
    await _ensureToken();
    limits = await api.get('/limits') as Map<String, dynamic>;
    _changed();
  }

  // ------------------------------------------------------------------ 동기화

  /// 서버와 상태를 맞춘다: cursor 이후의 이벤트를 당겨 와 로컬 기록에 반영하고 대기열을 돌린다.
  Future<void> syncNow({bool full = false}) async {
    if (phase != AppPhase.ready) return;
    if (_syncing) {
      _syncAgain = true;
      return;
    }
    _syncing = true;
    try {
      do {
        _syncAgain = false;
        await _ensureToken();
        if (phase != AppPhase.ready) return;
        if (full || devices.isEmpty) await refreshDevices();
        var devicesChanged = false;
        var pairingChanged = false;
        final created = <String>[];
        for (;;) {
          final cursor = db.getValue('inbox_cursor') ?? '0';
          final res = await api.get('/inbox', query: {'cursor': cursor, 'limit': '100'}) as Map<String, dynamic>;
          for (final t in (res['transfers'] as List).cast<Map<String, dynamic>>()) {
            created.addAll(db.applyServerTransfer(t, selfDeviceId: selfId!));
          }
          for (final e in (res['events'] as List).cast<Map<String, dynamic>>()) {
            if (e['kind'] == 'DEVICES_CHANGED') devicesChanged = true;
            if (e['kind'] == 'PAIRING_REQUESTED') pairingChanged = true;
          }
          // 반영을 마친 뒤에 cursor 를 옮긴다(도중에 죽으면 같은 이벤트를 다시 받지만 결과는 같다).
          db.setValue('inbox_cursor', res['nextCursor'] as String);
          if (res['hasMore'] != true) break;
        }
        if (devicesChanged) await refreshDevices();
        if (pairingChanged || full) await refreshPendingRequests();
        online = true;
        syncError = null;
        await _autoCopyNewTexts();
        _changed();
        unawaited(_runWorkers());
      } while (_syncAgain);
    } on ApiException catch (e) {
      if (e.isRevoked) {
        _setRevoked();
      } else {
        online = !e.isNetwork;
        syncError = e.message;
        _changed();
      }
    } finally {
      _syncing = false;
    }
  }

  Future<void> _runWorkers() async {
    try {
      await Future.wait([uploads.kick(), downloads.kick()]);
      _cleanStaging();
    } on ApiException catch (e) {
      if (e.isRevoked) _setRevoked();
    }
  }

  /// 보내기를 마친 공유 임시 사본을 치운다(원본 파일은 건드리지 않는다).
  void _cleanStaging() {
    for (final t in db.transfers(outgoing: true, limit: 100)) {
      for (final i in t.items) {
        final src = i.sourcePath;
        if (src == null || !p.isWithin(paths.stagingDir, src)) continue;
        if (i.localState == LocalState.sent || i.localState == LocalState.canceled || i.localState == LocalState.expired) {
          final f = File(src);
          if (f.existsSync()) {
            try {
              f.deleteSync();
            } on FileSystemException {
              // 다음에 다시 시도한다.
            }
          }
        }
      }
    }
  }

  void _connectSocket() {
    if (_disposed || phase != AppPhase.ready || api.accessToken == null) return;
    _socketRetry?.cancel();
    WebSocket.connect(AppConfig.eventsUri.toString()).then((socket) {
      _socket = socket;
      _socketAttempts = 0;
      // 토큰은 주소에 넣지 않고 첫 메시지로 보낸다. 신호에는 식별자만 온다.
      socket.add(jsonEncode({'token': api.accessToken}));
      socket.listen(
        (_) => unawaited(syncNow()),
        onDone: _socketClosed,
        onError: (Object _) => _socketClosed(),
        cancelOnError: true,
      );
    }).catchError((Object _) {
      _socketClosed();
    });
  }

  void _socketClosed() {
    _socket = null;
    if (_disposed || phase != AppPhase.ready) return;
    _socketAttempts += 1;
    _socketRetry?.cancel();
    _socketRetry = Timer(_backoff.delayFor(_socketAttempts), () {
      unawaited(syncNow().then((_) => _connectSocket()));
    });
  }

  // ------------------------------------------------------------------ 보내기

  /// 보낼 항목을 대기열에 넣는다. 네트워크가 없어도 넣을 수 있고, 연결되면 보낸다.
  /// 돌려주는 값은 상태 화면에서 쓸 로컬 전송 ID.
  String enqueueTransfer({
    required String targetDeviceId,
    List<OutgoingFile> files = const [],
    List<String> texts = const [],
    List<({String url, String? title})> links = const [],
    String? shortcutId,
    String? replyToServerTransferId,
  }) {
    final transferId = randomId(16);
    final items = <LocalItem>[];
    for (final f in files) {
      final name = sanitizeFileName(p.basename(f.name));
      items.add(LocalItem(
        localId: randomId(16),
        transferId: transferId,
        kind: kindForFile(name, f.mediaType),
        name: name,
        mediaType: mediaTypeForFile(name, f.mediaType),
        sourcePath: f.path,
        localState: f.copyError == null ? LocalState.queued : LocalState.copyFailed,
        lastErrorMessage: f.copyError,
      ));
    }
    for (final text in texts) {
      items.add(LocalItem(localId: randomId(16), transferId: transferId, kind: ItemKind.text, text: text, localState: LocalState.creating));
    }
    for (final link in links) {
      items.add(LocalItem(localId: randomId(16), transferId: transferId, kind: ItemKind.url, url: link.url, title: link.title, localState: LocalState.creating));
    }
    db.insertTransfer(
      LocalTransfer(localId: transferId, outgoing: true, peerDeviceId: targetDeviceId, shortcutId: shortcutId, replyTo: replyToServerTransferId, createdAt: DateTime.now()),
      items,
    );
    for (final i in items.where((i) => i.localState == LocalState.copyFailed)) {
      db.setItemState(i.localId, LocalState.copyFailed, errorCode: 'COPY_FAILED', errorMessage: i.lastErrorMessage);
    }
    db.setValue('last_target', targetDeviceId);
    final form = device(targetDeviceId)?.formFactor;
    if (form != null) db.setValue('last_target_${form.wire}', targetDeviceId);
    if (shortcutId != null) db.setValue('last_shortcut_$targetDeviceId', shortcutId);
    _changed();
    unawaited(_runWorkers());
    return transferId;
  }

  String? lastTarget([FormFactor? form]) => db.getValue(form == null ? 'last_target' : 'last_target_${form.wire}');

  Future<void> cancelItem(String localItemId) => uploads.cancel(localItemId);

  /// 실패한 보내기 항목 다시 시도. 같은 항목으로 이어 갈 수 없으면 false(→ 다시 보내기 제안).
  bool retrySend(String localItemId) => uploads.retry(localItemId);

  /// "다시 보내기": 사용자가 고른 경우에만 새 전송을 만든다.
  String? resend(LocalTransfer transfer, List<LocalItem> items) {
    final files = <OutgoingFile>[];
    final texts = <String>[];
    final links = <({String url, String? title})>[];
    for (final i in items) {
      if (i.isFile) {
        if (i.sourcePath != null && File(i.sourcePath!).existsSync()) files.add(OutgoingFile(path: i.sourcePath!, name: i.name ?? '파일', mediaType: i.mediaType));
      } else if (i.kind == ItemKind.text && i.text != null) {
        texts.add(i.text!);
      } else if (i.url != null) {
        links.add((url: i.url!, title: i.title));
      }
    }
    if (files.isEmpty && texts.isEmpty && links.isEmpty) return null;
    return enqueueTransfer(targetDeviceId: transfer.peerDeviceId, files: files, texts: texts, links: links, shortcutId: transfer.shortcutId, replyToServerTransferId: transfer.replyTo);
  }

  /// 공유·선택한 파일을 앱이 관리하는 임시 공간으로 복사한다(원본 접근 권한이 끝나기 전에).
  /// 복사하지 못한 항목은 copyError 를 담아 돌려준다.
  Future<List<OutgoingFile>> stageFiles(List<OutgoingFile> inputs) async {
    final out = <OutgoingFile>[];
    for (final f in inputs) {
      if (f.copyError != null) {
        out.add(f);
        continue;
      }
      try {
        final dir = Directory(p.join(paths.stagingDir, randomId(8)));
        await dir.create(recursive: true);
        final dest = p.join(dir.path, sanitizeFileName(p.basename(f.name)));
        await File(f.path).copy(dest);
        out.add(OutgoingFile(path: dest, name: f.name, mediaType: f.mediaType));
      } on FileSystemException catch (e) {
        final code = e.osError?.errorCode;
        final full = code == 28 || code == 112;
        out.add(OutgoingFile(path: f.path, name: f.name, mediaType: f.mediaType, copyError: full ? '기기 저장 공간이 부족해 복사하지 못했습니다.' : '공유된 항목을 읽을 수 없습니다.'));
      }
    }
    return out;
  }

  // ------------------------------------------------------------------ 받기

  /// 받은 파일의 저장 위치 결정(SavePolicy).
  @override
  SaveDecision decide(LocalItem item, LocalTransfer transfer) {
    if (!isWindows) {
      // 모바일: 앱 내부 폴더에 받고, 사용자가 열거나 원하는 위치로 내보낸다.
      final dir = Directory(paths.receivedDir)..createSync(recursive: true);
      return SaveDecision.folder(ApprovedFolder(dir.path, dir.resolveSymbolicLinksSync()), 'default');
    }
    return decideSaveFolder(
      autoSave: db.getFlag('auto_save'),
      kind: item.kind,
      shortcutId: transfer.shortcutId,
      shortcutFolders: db.shortcutFolders(),
      typeRules: db.typeRules(),
      defaultFolder: db.defaultFolder(),
    );
  }

  /// 다시 시도. [folder] 를 주면 그 폴더로 저장한다(직접 저장·폴더 변경).
  void retryReceive(String localItemId, {String? folder}) => downloads.retry(localItemId, folder: folder);

  /// 받은 링크를 시스템 브라우저로 연다. 서버는 이 주소를 방문하지 않는다.
  Future<bool> openLink(LocalItem item) async {
    final check = checkLink(item.url ?? '');
    if (!check.isValid) return false;
    final ok = await launchUrl(check.uri!, mode: LaunchMode.externalApplication);
    if (ok) downloads.recordAction(item.localId, 'OPENED');
    return ok;
  }

  /// 받은 텍스트를 사용자가 눌러 복사한다.
  Future<bool> copyText(LocalItem item) async {
    try {
      await Clipboard.setData(ClipboardData(text: item.text ?? ''));
      downloads.recordAction(item.localId, 'COPIED');
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Windows "받으면 자동 복사"(기본 꺼짐): 실행 중에 새로 도착한 텍스트만 한 번 복사를 시도한다.
  /// 앱은 클립보드를 읽거나 감시하지 않는다.
  Future<void> _autoCopyNewTexts() async {
    final fresh = db.takeUncheckedTexts();
    if (fresh.isEmpty || !isWindows || !db.getFlag('auto_copy')) return;
    final latest = fresh.last;
    if (latest.text == null) return;
    try {
      await Clipboard.setData(ClipboardData(text: latest.text!));
      downloads.recordAction(latest.localId, 'COPIED');
    } catch (_) {
      // 실패하면 받은 목록의 "복사" 버튼으로 직접 복사한다.
    }
  }

  /// 서버 중계본만 지운다. 이 기기나 상대 기기에 이미 저장한 사본은 그대로다.
  Future<void> deleteRelayCopy(LocalTransfer transfer) async {
    if (transfer.serverId == null) return;
    final res = await api.delete('/transfers/${transfer.serverId}/relay') as Map<String, dynamic>;
    db.applyServerTransfer(res, selfDeviceId: selfId!);
    _changed();
  }

  /// 이 기기의 기록에서만 지운다(저장한 파일과 서버 중계본은 건드리지 않는다).
  void removeFromHistory(LocalTransfer transfer) {
    db.deleteTransfer(transfer.localId);
    _changed();
  }

  // ------------------------------------------------------------------ Windows 설정

  bool get autoSave => db.getFlag('auto_save');
  bool get autoCopy => db.getFlag('auto_copy');
  ApprovedFolder? get defaultFolder => db.defaultFolder();

  /// 사용자가 확인한 폴더를 승인한다(없으면 만든다). 실제 경로를 함께 기록한다.
  ApprovedFolder approveFolder(String folder) {
    final dir = Directory(folder)..createSync(recursive: true);
    return ApprovedFolder(dir.path, dir.resolveSymbolicLinksSync());
  }

  void setAutoSave(bool value, {ApprovedFolder? folder}) {
    if (folder != null) db.setDefaultFolder(folder);
    db.setFlag('auto_save', value);
    _changed();
    if (value) {
      // 직접 저장을 기다리던 항목을 자동 저장으로 돌린다.
      for (final i in db.itemsInStates([LocalState.manual], outgoing: false)) {
        downloads.retry(i.localId);
      }
    }
  }

  void setDefaultFolder(ApprovedFolder folder) {
    db.setDefaultFolder(folder);
    _changed();
  }

  void setAutoCopy(bool value) {
    // 켜기 전에 와 있던 텍스트는 대상에서 뺀다.
    db.takeUncheckedTexts();
    db.setFlag('auto_copy', value);
    _changed();
  }

  List<TypeRule> get typeRules => db.typeRules();
  void saveTypeRules(List<TypeRule> rules) {
    db.saveTypeRules(rules);
    _changed();
  }

  Map<String, ApprovedFolder> get shortcutFolders => db.shortcutFolders();

  /// 바로가기 만들기(PC): 서버에는 표시명만, 폴더 경로는 이 PC에만 저장한다.
  Future<void> createShortcut(String label, ApprovedFolder folder) async {
    final res = await api.post('/shortcuts', body: {'label': label.trim()}) as Map<String, dynamic>;
    db.setShortcutFolder(res['id'] as String, folder);
    await refreshDevices();
  }

  Future<void> deleteShortcut(String id) async {
    await api.delete('/shortcuts/$id');
    db.setShortcutFolder(id, null);
    await refreshDevices();
  }

  void setShortcutFolder(String id, ApprovedFolder folder) {
    db.setShortcutFolder(id, folder);
    _changed();
  }
}
