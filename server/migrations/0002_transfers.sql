-- 0002: 바로가기, 전송, 항목, 수신 확인, outbox

CREATE TABLE shortcuts (
  id         uuid PRIMARY KEY,
  group_id   uuid NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
  device_id  uuid NOT NULL REFERENCES devices(id) ON DELETE CASCADE, -- 등록한 PC
  label      text NOT NULL,                -- 표시명만. 실제 폴더 경로는 Windows 앱에만 있다
  created_at timestamptz NOT NULL DEFAULT now(),
  deleted_at timestamptz
);
CREATE INDEX shortcuts_group_idx ON shortcuts(group_id);

CREATE TABLE transfers (
  id                   uuid PRIMARY KEY,
  group_id             uuid NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
  sender_id            uuid NOT NULL REFERENCES devices(id),
  recipient_id         uuid NOT NULL REFERENCES devices(id),
  client_request_id    text NOT NULL,
  request_hash         text NOT NULL,       -- 멱등 비교용(정규화한 요청의 SHA-256)
  reply_to_transfer_id uuid REFERENCES transfers(id) ON DELETE SET NULL,
  shortcut_id          uuid REFERENCES shortcuts(id) ON DELETE SET NULL,
  created_at           timestamptz NOT NULL DEFAULT now(),
  expires_at           timestamptz NOT NULL,
  UNIQUE (sender_id, client_request_id)
);
CREATE INDEX transfers_group_idx ON transfers(group_id);
CREATE INDEX transfers_recipient_idx ON transfers(recipient_id, created_at DESC);
CREATE INDEX transfers_expires_idx ON transfers(expires_at);

CREATE TABLE items (
  id                uuid PRIMARY KEY,
  transfer_id       uuid NOT NULL REFERENCES transfers(id) ON DELETE CASCADE,
  client_item_id    text NOT NULL,
  position          int  NOT NULL,
  kind              text NOT NULL CHECK (kind IN ('PHOTO','VIDEO','FILE','PDF','URL','TEXT')),
  name              text,
  media_type        text,
  size_bytes        bigint,
  sha256            text,
  object_key        text,
  upload_id         text,
  state             text NOT NULL
                    CHECK (state IN ('RESERVED','UPLOADING','VERIFYING','READY','EXPIRED','CANCELED','FAILED')),
  -- 파일이 아닌 항목의 내용과 외부로 보여 줄 제목은 별도 필드에 둔다.
  text_content      text,
  url               text,
  title             text,
  failure_code      text,
  cleanup_pending   boolean NOT NULL DEFAULT false, -- 저장소 객체·업로드 정리가 남았음(재시도 가능)
  state_changed_at  timestamptz NOT NULL DEFAULT now(),
  UNIQUE (transfer_id, client_item_id),
  UNIQUE (transfer_id, position)
);
CREATE INDEX items_state_idx ON items(state, state_changed_at);
CREATE INDEX items_cleanup_idx ON items(cleanup_pending) WHERE cleanup_pending;

CREATE TABLE receipts (
  item_id      uuid NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  recipient_id uuid NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  status       text NOT NULL
               CHECK (status IN ('PENDING','DOWNLOADING','VERIFIED','SAVED','FAILED','OPENED','COPIED')),
  error_code   text,
  saved_at     timestamptz,
  updated_at   timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (item_id, recipient_id)
);

-- 상태 변경과 같은 트랜잭션에서 쌓는 이벤트. 클라이언트는 id(cursor) 이후를 당겨 간다.
CREATE TABLE outbox_events (
  id           bigserial PRIMARY KEY,
  recipient_id uuid NOT NULL REFERENCES devices(id) ON DELETE CASCADE, -- 이벤트를 받을 기기
  transfer_id  uuid REFERENCES transfers(id) ON DELETE CASCADE,
  kind         text NOT NULL
               CHECK (kind IN ('TRANSFER_UPDATED','RECEIPT_UPDATED','DEVICES_CHANGED','PAIRING_REQUESTED')),
  created_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX outbox_recipient_idx ON outbox_events(recipient_id, id);
