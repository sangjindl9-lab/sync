import type { ErrorCode } from './contract.gen.js';

export class ApiError extends Error {
  constructor(
    public readonly status: number,
    public readonly code: ErrorCode,
    message: string,
    public readonly retryable = false,
    public readonly extra: { retryAfterSec?: number; fields?: { path: string; message: string }[] } = {},
  ) {
    super(message);
  }
}

export const notFound = () => new ApiError(404, 'NOT_FOUND', '항목을 찾을 수 없습니다.');
export const unauthorized = (message = '다시 인증해 주세요.') => new ApiError(401, 'UNAUTHORIZED', message);
export const deviceRevoked = () => new ApiError(401, 'DEVICE_REVOKED', '연결이 해제된 기기입니다.');
export const conflict = (message: string) => new ApiError(409, 'CONFLICT', message);
