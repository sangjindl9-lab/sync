// 환경변수 → 설정. 기본값은 docs/operations.md 에 문서화되어 있다.
export interface Config {
  port: number;
  host: string;
  databaseUrl: string;
  /** 토큰 서명과 초대 값 해시에 쓰는 서버 비밀값 */
  serverSecret: string;
  trustProxy: boolean;
  logLevel: string;
  s3: {
    endpoint?: string;
    /** 기기가 접근하는 주소(서명 URL에 들어간다). 없으면 endpoint */
    publicEndpoint?: string;
    region: string;
    bucket: string;
    accessKeyId: string;
    secretAccessKey: string;
    forcePathStyle: boolean;
  };
  accessTtlSec: number;
  refreshTtlSec: number;
  challengeTtlSec: number;
  inviteTtlSec: number;
  codeAttemptsPerMinute: number;
  codeLockAfterFailures: number;
  codeLockSec: number;
  maxItems: number;
  maxFileBytes: number;
  maxTransferBytes: number;
  groupQuotaBytes: number;
  maxUrlLength: number;
  maxTextBytes: number;
  retentionSec: number;
  incompleteUploadSec: number;
  partSizeBytes: number;
  partConcurrency: number;
  partUrlTtlSec: number;
  downloadUrlTtlSec: number;
  sweepIntervalSec: number;
  fcm?: { projectId: string; clientEmail: string; privateKey: string };
}

const GiB = 1024 ** 3;
const MiB = 1024 ** 2;

function num(env: NodeJS.ProcessEnv, key: string, def: number): number {
  const raw = env[key];
  if (raw === undefined || raw === '') return def;
  const n = Number(raw);
  if (!Number.isFinite(n) || n < 0) throw new Error(`${key} 값이 숫자가 아닙니다`);
  return n;
}

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  const serverSecret = env.SERVER_SECRET ?? '';
  if (serverSecret.length < 32) {
    throw new Error('SERVER_SECRET 은 32자 이상이어야 합니다 (.env.example 참고)');
  }
  const databaseUrl = env.DATABASE_URL;
  if (!databaseUrl) throw new Error('DATABASE_URL 이 필요합니다');
  const downloadUrlTtlSec = Math.min(60, num(env, 'DOWNLOAD_URL_TTL_SECONDS', 60));
  const fcm =
    env.FCM_PROJECT_ID && env.FCM_CLIENT_EMAIL && env.FCM_PRIVATE_KEY
      ? {
          projectId: env.FCM_PROJECT_ID,
          clientEmail: env.FCM_CLIENT_EMAIL,
          privateKey: env.FCM_PRIVATE_KEY.replace(/\\n/g, '\n'),
        }
      : undefined;
  return {
    port: num(env, 'PORT', 8080),
    host: env.HOST ?? '0.0.0.0',
    databaseUrl,
    serverSecret,
    trustProxy: env.TRUST_PROXY === 'true',
    logLevel: env.LOG_LEVEL ?? 'info',
    s3: {
      endpoint: env.S3_ENDPOINT || undefined,
      publicEndpoint: env.S3_PUBLIC_ENDPOINT || undefined,
      region: env.S3_REGION ?? 'us-east-1',
      bucket: env.S3_BUCKET ?? 'baroieum-relay',
      accessKeyId: env.S3_ACCESS_KEY_ID ?? '',
      secretAccessKey: env.S3_SECRET_ACCESS_KEY ?? '',
      forcePathStyle: env.S3_FORCE_PATH_STYLE !== 'false',
    },
    accessTtlSec: num(env, 'ACCESS_TOKEN_TTL_SECONDS', 15 * 60),
    refreshTtlSec: num(env, 'REFRESH_TOKEN_TTL_SECONDS', 30 * 24 * 3600),
    challengeTtlSec: 60,
    inviteTtlSec: num(env, 'INVITE_TTL_SECONDS', 5 * 60),
    codeAttemptsPerMinute: num(env, 'CODE_ATTEMPTS_PER_MINUTE', 5),
    codeLockAfterFailures: num(env, 'CODE_LOCK_AFTER_FAILURES', 10),
    codeLockSec: num(env, 'CODE_LOCK_SECONDS', 15 * 60),
    maxItems: 100,
    maxFileBytes: num(env, 'MAX_FILE_BYTES', 1 * GiB),
    maxTransferBytes: num(env, 'MAX_TRANSFER_BYTES', 2 * GiB),
    groupQuotaBytes: num(env, 'GROUP_QUOTA_BYTES', 5 * GiB),
    maxUrlLength: 4096,
    maxTextBytes: 64 * 1024,
    retentionSec: num(env, 'RETENTION_DAYS', 7) * 24 * 3600,
    incompleteUploadSec: num(env, 'INCOMPLETE_UPLOAD_HOURS', 24) * 3600,
    partSizeBytes: num(env, 'PART_SIZE_BYTES', 8 * MiB),
    partConcurrency: num(env, 'PART_CONCURRENCY', 3),
    partUrlTtlSec: 15 * 60,
    downloadUrlTtlSec,
    sweepIntervalSec: num(env, 'SWEEP_INTERVAL_SECONDS', 300),
    fcm,
  };
}
