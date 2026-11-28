// 생성된 파일. 직접 고치지 말고 contract/openapi.yaml 을 고친 뒤
// `npm run gen:contract` (server/) 를 실행한다.
// ignore_for_file: constant_identifier_names

enum DevicePlatform {
  android('android'),
  ios('ios'),
  ipados('ipados'),
  windows('windows');

  const DevicePlatform(this.wire);
  final String wire;

  static DevicePlatform? tryParse(String? value) {
    for (final v in values) {
      if (v.wire == value) return v;
    }
    return null;
  }
}

enum FormFactor {
  phone('phone'),
  tablet('tablet'),
  pc('pc');

  const FormFactor(this.wire);
  final String wire;

  static FormFactor? tryParse(String? value) {
    for (final v in values) {
      if (v.wire == value) return v;
    }
    return null;
  }
}

enum ItemKind {
  photo('PHOTO'),
  video('VIDEO'),
  file('FILE'),
  pdf('PDF'),
  url('URL'),
  text('TEXT');

  const ItemKind(this.wire);
  final String wire;

  static ItemKind? tryParse(String? value) {
    for (final v in values) {
      if (v.wire == value) return v;
    }
    return null;
  }
}

enum ItemState {
  reserved('RESERVED'),
  uploading('UPLOADING'),
  verifying('VERIFYING'),
  ready('READY'),
  expired('EXPIRED'),
  canceled('CANCELED'),
  failed('FAILED');

  const ItemState(this.wire);
  final String wire;

  static ItemState? tryParse(String? value) {
    for (final v in values) {
      if (v.wire == value) return v;
    }
    return null;
  }
}

enum TransferStatus {
  uploading('UPLOADING'),
  ready('READY'),
  partial('PARTIAL'),
  failed('FAILED'),
  canceled('CANCELED'),
  expired('EXPIRED');

  const TransferStatus(this.wire);
  final String wire;

  static TransferStatus? tryParse(String? value) {
    for (final v in values) {
      if (v.wire == value) return v;
    }
    return null;
  }
}

enum ReceiptStatus {
  pending('PENDING'),
  downloading('DOWNLOADING'),
  verified('VERIFIED'),
  saved('SAVED'),
  failed('FAILED'),
  opened('OPENED'),
  copied('COPIED');

  const ReceiptStatus(this.wire);
  final String wire;

  static ReceiptStatus? tryParse(String? value) {
    for (final v in values) {
      if (v.wire == value) return v;
    }
    return null;
  }
}

enum PairingStatus {
  pending('PENDING'),
  approved('APPROVED'),
  rejected('REJECTED'),
  expired('EXPIRED');

  const PairingStatus(this.wire);
  final String wire;

  static PairingStatus? tryParse(String? value) {
    for (final v in values) {
      if (v.wire == value) return v;
    }
    return null;
  }
}

enum EventKind {
  transferUpdated('TRANSFER_UPDATED'),
  receiptUpdated('RECEIPT_UPDATED'),
  devicesChanged('DEVICES_CHANGED'),
  pairingRequested('PAIRING_REQUESTED');

  const EventKind(this.wire);
  final String wire;

  static EventKind? tryParse(String? value) {
    for (final v in values) {
      if (v.wire == value) return v;
    }
    return null;
  }
}

enum ErrorCode {
  pairingExpired('PAIRING_EXPIRED'),
  pairingAlreadyUsed('PAIRING_ALREADY_USED'),
  pairingInvalid('PAIRING_INVALID'),
  deviceRevoked('DEVICE_REVOKED'),
  quotaExceeded('QUOTA_EXCEEDED'),
  invalidLink('INVALID_LINK'),
  uploadIncomplete('UPLOAD_INCOMPLETE'),
  hashMismatch('HASH_MISMATCH'),
  itemExpired('ITEM_EXPIRED'),
  diskFull('DISK_FULL'),
  folderAccessDenied('FOLDER_ACCESS_DENIED'),
  validationFailed('VALIDATION_FAILED'),
  unauthorized('UNAUTHORIZED'),
  notFound('NOT_FOUND'),
  conflict('CONFLICT'),
  idempotencyConflict('IDEMPOTENCY_CONFLICT'),
  tooLarge('TOO_LARGE'),
  rateLimited('RATE_LIMITED'),
  internal('INTERNAL');

  const ErrorCode(this.wire);
  final String wire;

  static ErrorCode? tryParse(String? value) {
    for (final v in values) {
      if (v.wire == value) return v;
    }
    return null;
  }
}

const apiVersion = '0.1.0';
