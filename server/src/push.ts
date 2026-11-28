// 푸시 알림. 식별자(kind, transferId)만 보낸다 — 파일명·텍스트·주소는 넣지 않는다.
// FCM 설정이 없으면 아무것도 보내지 않으며, 그 경우에도 앱은 실시간 연결과
// 재접속 때의 /inbox 동기화로 동작한다.
import { createSign } from 'node:crypto';
import type { Config } from './config.js';

export interface PushSender {
  readonly enabled: boolean;
  send(token: string, data: { kind: string; transferId: string | null }): Promise<void>;
}

export class NoopPush implements PushSender {
  readonly enabled = false;
  async send(): Promise<void> {
    /* 푸시 미설정 */
  }
}

/** FCM HTTP v1. 서비스 계정 키로 OAuth 토큰을 받아 data 메시지를 보낸다. */
export class FcmPush implements PushSender {
  readonly enabled = true;
  private token?: { value: string; exp: number };

  constructor(private readonly cfg: NonNullable<Config['fcm']>) {}

  private async accessToken(): Promise<string> {
    const now = Math.floor(Date.now() / 1000);
    if (this.token && this.token.exp - 60 > now) return this.token.value;
    const enc = (o: object) => Buffer.from(JSON.stringify(o)).toString('base64url');
    const unsigned = `${enc({ alg: 'RS256', typ: 'JWT' })}.${enc({
      iss: this.cfg.clientEmail,
      scope: 'https://www.googleapis.com/auth/firebase.messaging',
      aud: 'https://oauth2.googleapis.com/token',
      iat: now,
      exp: now + 3600,
    })}`;
    const signature = createSign('RSA-SHA256').update(unsigned).sign(this.cfg.privateKey).toString('base64url');
    const res = await fetch('https://oauth2.googleapis.com/token', {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: `${unsigned}.${signature}` }),
    });
    if (!res.ok) throw new Error(`FCM 인증 실패: ${res.status}`);
    const json = (await res.json()) as { access_token: string; expires_in: number };
    this.token = { value: json.access_token, exp: now + json.expires_in };
    return json.access_token;
  }

  async send(token: string, data: { kind: string; transferId: string | null }): Promise<void> {
    const res = await fetch(`https://fcm.googleapis.com/v1/projects/${this.cfg.projectId}/messages:send`, {
      method: 'POST',
      headers: { authorization: `Bearer ${await this.accessToken()}`, 'content-type': 'application/json' },
      body: JSON.stringify({
        message: {
          token,
          data: { kind: data.kind, transferId: data.transferId ?? '' },
          android: { priority: 'high' },
          apns: { headers: { 'apns-priority': '5' }, payload: { aps: { 'content-available': 1 } } },
        },
      }),
    });
    if (!res.ok) throw new Error(`FCM 전송 실패: ${res.status}`);
  }
}

export function createPush(cfg: Config): PushSender {
  return cfg.fcm ? new FcmPush(cfg.fcm) : new NoopPush();
}
