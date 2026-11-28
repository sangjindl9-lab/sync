-- 0001: 기기 그룹, 기기, 페어링, 세션
-- 모든 시각은 timestamptz(UTC 저장)이다.

CREATE TABLE groups (
  id          uuid PRIMARY KEY,
  quota_bytes bigint,                       -- NULL이면 서버 기본값
  created_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE devices (
  id            uuid PRIMARY KEY,
  group_id      uuid NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
  public_key    text NOT NULL UNIQUE,
  platform      text NOT NULL CHECK (platform IN ('android','ios','ipados','windows')),
  form_factor   text NOT NULL CHECK (form_factor IN ('phone','tablet','pc')),
  label         text NOT NULL,
  install_id    text NOT NULL,
  push_provider text,
  push_token    text,
  last_seen_at  timestamptz,
  created_at    timestamptz NOT NULL DEFAULT now(),
  revoked_at    timestamptz
);
CREATE INDEX devices_group_idx ON devices(group_id);

CREATE TABLE pairing_invites (
  id            uuid PRIMARY KEY,
  group_id      uuid NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
  issuer_id     uuid NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  secret_digest text NOT NULL UNIQUE,       -- QR 비밀값의 HMAC
  code_digest   text NOT NULL UNIQUE,       -- 8자 입력 코드의 HMAC
  expires_at    timestamptz NOT NULL,
  consumed_at   timestamptz,
  created_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE pairing_requests (
  id                    uuid PRIMARY KEY,
  invite_id             uuid NOT NULL REFERENCES pairing_invites(id) ON DELETE CASCADE,
  public_key            text NOT NULL,
  platform              text NOT NULL CHECK (platform IN ('android','ios','ipados','windows')),
  form_factor           text NOT NULL CHECK (form_factor IN ('phone','tablet','pc')),
  label                 text NOT NULL,
  install_id            text NOT NULL,
  request_secret_digest text NOT NULL,
  confirm_code          text NOT NULL,
  status                text NOT NULL DEFAULT 'PENDING'
                        CHECK (status IN ('PENDING','APPROVED','REJECTED','EXPIRED')),
  device_id             uuid REFERENCES devices(id) ON DELETE SET NULL,
  created_at            timestamptz NOT NULL DEFAULT now(),
  decided_at            timestamptz
);
-- 하나의 초대는 하나의 승인에만 성공한다.
CREATE UNIQUE INDEX pairing_requests_one_approval
  ON pairing_requests(invite_id) WHERE status = 'APPROVED';
CREATE INDEX pairing_requests_invite_idx ON pairing_requests(invite_id);

CREATE TABLE auth_challenges (
  id          uuid PRIMARY KEY,
  device_id   uuid NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  nonce       text NOT NULL,
  expires_at  timestamptz NOT NULL,
  consumed_at timestamptz
);

CREATE TABLE sessions (
  id                  uuid PRIMARY KEY,
  device_id           uuid NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  refresh_digest      text NOT NULL UNIQUE,
  prev_refresh_digest text,                 -- 회전 직전 값. 재사용 감지용
  expires_at          timestamptz NOT NULL,
  revoked_at          timestamptz,
  created_at          timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX sessions_device_idx ON sessions(device_id);
CREATE INDEX sessions_prev_idx ON sessions(prev_refresh_digest);
