import '../contract/contract.g.dart';

class DeviceInfo {
  DeviceInfo({required this.id, required this.label, required this.platform, required this.formFactor, this.lastSeenAt, this.revokedAt});

  final String id;
  final String label;
  final DevicePlatform platform;
  final FormFactor formFactor;
  final DateTime? lastSeenAt;
  final DateTime? revokedAt;

  bool get isActive => revokedAt == null;

  factory DeviceInfo.fromJson(Map<String, dynamic> j) => DeviceInfo(
        id: j['id'] as String,
        label: j['label'] as String,
        platform: DevicePlatform.tryParse(j['platform'] as String?) ?? DevicePlatform.android,
        formFactor: FormFactor.tryParse(j['formFactor'] as String?) ?? FormFactor.phone,
        lastSeenAt: _date(j['lastSeenAt']),
        revokedAt: _date(j['revokedAt']),
      );
}

class ShortcutInfo {
  ShortcutInfo({required this.id, required this.deviceId, required this.label});
  final String id;
  final String deviceId;
  final String label;
  factory ShortcutInfo.fromJson(Map<String, dynamic> j) =>
      ShortcutInfo(id: j['id'] as String, deviceId: j['deviceId'] as String, label: j['label'] as String);
}

class PairingRequestInfo {
  PairingRequestInfo({required this.id, required this.status, required this.label, required this.formFactor, required this.confirmCode, required this.expiresAt, this.deviceId, this.groupId});
  final String id;
  final PairingStatus status;
  final String label;
  final FormFactor formFactor;
  final String confirmCode;
  final DateTime expiresAt;
  final String? deviceId;
  final String? groupId;
  factory PairingRequestInfo.fromJson(Map<String, dynamic> j) => PairingRequestInfo(
        id: j['id'] as String,
        status: PairingStatus.tryParse(j['status'] as String?) ?? PairingStatus.pending,
        label: j['label'] as String,
        formFactor: FormFactor.tryParse(j['formFactor'] as String?) ?? FormFactor.phone,
        confirmCode: j['confirmCode'] as String,
        expiresAt: DateTime.parse(j['expiresAt'] as String),
        deviceId: j['deviceId'] as String?,
        groupId: j['groupId'] as String?,
      );
}

DateTime? _date(Object? v) => v is String ? DateTime.parse(v) : null;

/// 이 기기 쪽 항목 상태.
/// 보내는 쪽: queued → hashing → creating → uploading → completing → sent
/// 받는 쪽:   pending → downloading → verified → saved / manual(직접 저장 대기)
/// 공통:      failed(다시 시도 가능), canceled, expired
enum LocalState {
  queued,
  hashing,
  creating,
  uploading,
  completing,
  sent,
  copyFailed,
  pending,
  manual,
  downloading,
  verified,
  saved,
  failed,
  canceled,
  expired;

  static LocalState parse(String v) => values.firstWhere((s) => s.name == v, orElse: () => LocalState.failed);
}

class LocalTransfer {
  LocalTransfer({
    required this.localId,
    required this.outgoing,
    required this.peerDeviceId,
    required this.createdAt,
    this.serverId,
    this.shortcutId,
    this.replyTo,
    this.expiresAt,
    this.items = const [],
  });

  final String localId;
  final String? serverId;
  final bool outgoing;
  final String peerDeviceId;
  final String? shortcutId;
  final String? replyTo;
  final DateTime createdAt;
  final DateTime? expiresAt;
  final List<LocalItem> items;
}

class LocalItem {
  LocalItem({
    required this.localId,
    required this.transferId,
    required this.kind,
    required this.localState,
    this.serverId,
    this.name,
    this.mediaType,
    this.sizeBytes,
    this.sha256,
    this.text,
    this.url,
    this.title,
    this.serverState,
    this.sourcePath,
    this.tempPath,
    this.finalPath,
    this.candidatePath,
    this.targetFolder,
    this.bytesDone = 0,
    this.etag,
    this.lastErrorCode,
    this.lastErrorMessage,
    this.attempts = 0,
    this.nextAttemptAt,
    this.receiptStatus,
    this.receiptPending,
    this.actionDone = false,
  });

  final String localId;
  final String transferId;
  final String? serverId;
  final ItemKind kind;
  final String? name;
  final String? mediaType;
  final int? sizeBytes;
  final String? sha256;
  final String? text;
  final String? url;
  final String? title;
  final ItemState? serverState;
  final LocalState localState;
  final String? sourcePath;
  final String? tempPath;
  final String? finalPath;
  final String? candidatePath;
  final String? targetFolder;
  final int bytesDone;
  final String? etag;
  final String? lastErrorCode;
  final String? lastErrorMessage;
  final int attempts;
  final DateTime? nextAttemptAt;

  /// 상대 기기가 보낸 수신 확인(보낸 전송에서) 또는 내가 보낸 확인(받은 전송에서)
  final ReceiptStatus? receiptStatus;

  /// 아직 서버에 전하지 못한 수신 확인
  final String? receiptPending;

  /// 링크를 열었거나 텍스트를 복사했음
  final bool actionDone;

  bool get isFile => kind == ItemKind.photo || kind == ItemKind.video || kind == ItemKind.file || kind == ItemKind.pdf;
  double? get progress => (sizeBytes == null || sizeBytes == 0) ? null : (bytesDone / sizeBytes!).clamp(0.0, 1.0).toDouble();
}

/// 화면에 보여 줄 한 줄 상태. 서버에 올라간 것과 상대 기기에 저장된 것을 구분한다.
class ItemStatusText {
  const ItemStatusText(this.label, {this.isError = false, this.isDone = false});
  final String label;
  final bool isError;
  final bool isDone;
}

ItemStatusText describeItem(LocalItem item, {required bool outgoing}) {
  if (item.serverState == ItemState.expired || item.localState == LocalState.expired) {
    if (!outgoing && item.localState == LocalState.saved) return const ItemStatusText('기기에 저장됨 · 서버 중계본은 만료', isDone: true);
    return const ItemStatusText('만료');
  }
  switch (item.localState) {
    case LocalState.queued:
    case LocalState.hashing:
    case LocalState.creating:
      return const ItemStatusText('대기');
    case LocalState.uploading:
    case LocalState.completing:
      return const ItemStatusText('전송 중');
    case LocalState.copyFailed:
      return const ItemStatusText('공유 항목을 복사하지 못함', isError: true);
    case LocalState.sent:
      switch (item.receiptStatus) {
        case ReceiptStatus.saved:
          return const ItemStatusText('기기에 저장됨', isDone: true);
        case ReceiptStatus.opened:
          return const ItemStatusText('받은 기기에서 열어 봄', isDone: true);
        case ReceiptStatus.copied:
          return const ItemStatusText('받은 기기에서 복사함', isDone: true);
        case ReceiptStatus.failed:
          return const ItemStatusText('받은 기기에서 저장 실패', isError: true);
        default:
          return const ItemStatusText('받을 수 있음');
      }
    case LocalState.pending:
      if (!item.isFile && item.actionDone) {
        return ItemStatusText(item.kind == ItemKind.url ? '열어 봄' : '복사함', isDone: true);
      }
      return const ItemStatusText('받을 수 있음');
    case LocalState.manual:
      return const ItemStatusText('받을 수 있음 · 직접 저장 필요');
    case LocalState.downloading:
      return const ItemStatusText('받는 중');
    case LocalState.verified:
      return const ItemStatusText('저장하는 중');
    case LocalState.saved:
      return const ItemStatusText('기기에 저장됨', isDone: true);
    case LocalState.failed:
      return ItemStatusText(item.lastErrorMessage ?? '실패', isError: true);
    case LocalState.canceled:
      return const ItemStatusText('취소됨');
    case LocalState.expired:
      return const ItemStatusText('만료');
  }
}
