// 생성된 파일. 직접 고치지 말고 contract/openapi.yaml 을 고친 뒤
// `npm run gen:contract` (server/) 를 실행한다.

export const PlatformValues = ['android', 'ios', 'ipados', 'windows'] as const;
export type Platform = (typeof PlatformValues)[number];

export const FormFactorValues = ['phone', 'tablet', 'pc'] as const;
export type FormFactor = (typeof FormFactorValues)[number];

export const ItemKindValues = ['PHOTO', 'VIDEO', 'FILE', 'PDF', 'URL', 'TEXT'] as const;
export type ItemKind = (typeof ItemKindValues)[number];

export const ItemStateValues = ['RESERVED', 'UPLOADING', 'VERIFYING', 'READY', 'EXPIRED', 'CANCELED', 'FAILED'] as const;
export type ItemState = (typeof ItemStateValues)[number];

export const TransferStatusValues = ['UPLOADING', 'READY', 'PARTIAL', 'FAILED', 'CANCELED', 'EXPIRED'] as const;
export type TransferStatus = (typeof TransferStatusValues)[number];

export const ReceiptStatusValues = ['PENDING', 'DOWNLOADING', 'VERIFIED', 'SAVED', 'FAILED', 'OPENED', 'COPIED'] as const;
export type ReceiptStatus = (typeof ReceiptStatusValues)[number];

export const PairingStatusValues = ['PENDING', 'APPROVED', 'REJECTED', 'EXPIRED'] as const;
export type PairingStatus = (typeof PairingStatusValues)[number];

export const EventKindValues = ['TRANSFER_UPDATED', 'RECEIPT_UPDATED', 'DEVICES_CHANGED', 'PAIRING_REQUESTED'] as const;
export type EventKind = (typeof EventKindValues)[number];

export const ErrorCodeValues = ['PAIRING_EXPIRED', 'PAIRING_ALREADY_USED', 'PAIRING_INVALID', 'DEVICE_REVOKED', 'QUOTA_EXCEEDED', 'INVALID_LINK', 'UPLOAD_INCOMPLETE', 'HASH_MISMATCH', 'ITEM_EXPIRED', 'DISK_FULL', 'FOLDER_ACCESS_DENIED', 'VALIDATION_FAILED', 'UNAUTHORIZED', 'NOT_FOUND', 'CONFLICT', 'IDEMPOTENCY_CONFLICT', 'TOO_LARGE', 'RATE_LIMITED', 'INTERNAL'] as const;
export type ErrorCode = (typeof ErrorCodeValues)[number];

export const API_VERSION = '0.1.0';
