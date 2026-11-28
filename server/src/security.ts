// 토큰, 해시, 서명 검증. 비밀값 원문은 DB에 저장하지 않는다.
import { createHmac, createPublicKey, randomBytes, randomInt, timingSafeEqual, verify, createHash } from 'node:crypto';

export const b64u = (buf: Buffer): string => buf.toString('base64url');
export const randomToken = (bytes = 32): string => b64u(randomBytes(bytes));

/** 서버 비밀값으로 키를 건 해시. 용도(purpose)마다 다른 값이 나온다. */
export function keyedDigest(secret: string, purpose: string, value: string): string {
  return createHmac('sha256', secret).update(`${purpose}\n${value}`).digest('hex');
}

export const sha256Hex = (value: string | Buffer): string => createHash('sha256').update(value).digest('hex');

// 헷갈리는 글자(0/O, 1/I/L)를 뺀 대문자·숫자
const CODE_ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
export function randomManualCode(length = 8): string {
  let out = '';
  for (let i = 0; i < length; i++) out += CODE_ALPHABET[randomInt(CODE_ALPHABET.length)];
  return out;
}
/** 사용자가 입력한 코드를 비교 가능한 형태로 맞춘다(공백·하이픈 제거, 대문자). */
export const normalizeManualCode = (code: string): string => code.replace(/[\s-]/g, '').toUpperCase();

export function confirmCodeFor(requestId: string, publicKey: string, inviteId: string): string {
  const h = createHash('sha256').update(`baroieum-confirm-v1\n${inviteId}\n${requestId}\n${publicKey}`).digest();
  return String(h.readUInt32BE(0) % 1_000_000).padStart(6, '0');
}

const ED25519_SPKI_PREFIX = Buffer.from('302a300506032b6570032100', 'hex');
export function verifyEd25519(publicKeyB64u: string, message: string, signatureB64u: string): boolean {
  try {
    const raw = Buffer.from(publicKeyB64u, 'base64url');
    const sig = Buffer.from(signatureB64u, 'base64url');
    if (raw.length !== 32 || sig.length !== 64) return false;
    const key = createPublicKey({ key: Buffer.concat([ED25519_SPKI_PREFIX, raw]), format: 'der', type: 'spki' });
    return verify(null, Buffer.from(message, 'utf8'), key, sig);
  } catch {
    return false;
  }
}
export const authMessage = (challengeId: string, nonce: string): string => `baroieum-auth-v1:${challengeId}:${nonce}`;

export interface AccessClaims {
  sid: string;
  did: string;
  gid: string;
  exp: number;
}
export function signAccessToken(secret: string, claims: AccessClaims): string {
  const body = Buffer.from(JSON.stringify(claims)).toString('base64url');
  const mac = createHmac('sha256', secret).update(`access-v1.${body}`).digest('base64url');
  return `v1.${body}.${mac}`;
}
export function verifyAccessToken(secret: string, token: string, nowSec = Date.now() / 1000): AccessClaims | null {
  const parts = token.split('.');
  if (parts.length !== 3 || parts[0] !== 'v1') return null;
  const body = parts[1]!;
  const expected = createHmac('sha256', secret).update(`access-v1.${body}`).digest();
  const given = Buffer.from(parts[2]!, 'base64url');
  if (given.length !== expected.length || !timingSafeEqual(given, expected)) return null;
  try {
    const claims = JSON.parse(Buffer.from(body, 'base64url').toString('utf8')) as AccessClaims;
    if (typeof claims.exp !== 'number' || claims.exp <= nowSec) return null;
    if (typeof claims.sid !== 'string' || typeof claims.did !== 'string' || typeof claims.gid !== 'string') return null;
    return claims;
  } catch {
    return null;
  }
}
