import {z} from 'zod';
const positive=(d:number)=>z.coerce.number().int().positive().default(d);
export function config(env:NodeJS.ProcessEnv=process.env) {
  const result=z.object({
    PORT:positive(8787), HOST:z.string().default('127.0.0.1'),
    DATABASE_URL:z.string().url(),
    APP_SECRET:z.string().min(32),
    PILOT_ENROLLMENT_CODE:z.string().min(16).max(128).optional(),
    S3_ENDPOINT:z.string().url(),
    S3_PUBLIC_ENDPOINT:z.string().url().optional(),
    S3_REGION:z.string().default('us-east-1'),
    S3_FORCE_PATH_STYLE:z.enum(['true','false']).default('true').transform(v=>v==='true'),
    S3_BUCKET:z.string().min(3),
    S3_ACCESS_KEY:z.string().min(3), S3_SECRET_KEY:z.string().min(8),
    MAX_FILE_BYTES:positive(1073741824), MAX_TRANSFER_BYTES:positive(2147483648),
    GROUP_QUOTA_BYTES:positive(5368709120), READY_TTL_SECONDS:positive(604800),
    UPLOAD_TTL_SECONDS:positive(86400), CLEANUP_INTERVAL_SECONDS:positive(60),
  }).parse(env);
  if(env.NODE_ENV==='production'){
    if(new URL(result.S3_PUBLIC_ENDPOINT??result.S3_ENDPOINT).protocol!=='https:')throw new Error('Production clients require an HTTPS object endpoint');
    if(result.APP_SECRET.startsWith('local-development-'))throw new Error('Production refuses the example secret');
  }
  return result;
}
export type Config=ReturnType<typeof config>;
export const PART_SIZE=8*1024*1024;
