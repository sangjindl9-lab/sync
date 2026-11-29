# 바로이음 (BaroIeum)

> 사진, 파일, 링크를 내 다른 기기로 바로.

휴대폰·태블릿(Android, iOS/iPadOS)과 Windows PC 사이에서 사진·동영상·파일·PDF·링크·텍스트를 주고받는 자체 호스팅 앱입니다.
가입(아이디·비밀번호) 없이 기기 키와 일회용 QR/입력 코드로 내 기기 그룹을 만들고, 서버는 인증된 중계만 합니다.

| 폴더 | 내용 |
|---|---|
| `server/` | TypeScript · Fastify API 서버, 순서 있는 SQL 마이그레이션(`server/migrations/`), 통합 테스트 |
| `contract/openapi.yaml` | API 계약. 서버·앱의 ENUM은 여기서 생성(`tools/gen-contract.mjs`)하고 테스트로 일치를 검사 |
| `client/` | Flutter 앱(Android·iOS/iPadOS·Windows), 공유 메뉴 네이티브 연동(`platform_overlay/`), Windows 설치 파일 |
| `infra/compose.yaml` | 로컬 통합 개발 환경: PostgreSQL 16 + S3 호환 저장소(MinIO) + 서버 |
| `docs/` | 검수표(`qa-matrix.md`), 플랫폼 지원 수준, 보안·한도, 릴리스(패키지 ID·서명), 라이선스 |

---

## 1. 백엔드 로컬 기동

```bash
# DB + 객체 저장소
docker compose -f infra/compose.yaml up -d

# 서버 (Node 22)
cd server
cp .env.example .env          # SERVER_SECRET 은 `openssl rand -base64 48` 값으로 바꾸기
npm ci
npm run dev                   # 시작할 때 마이그레이션 자동 적용. 확인: curl http://localhost:8080/healthz
```

서버까지 컨테이너로 띄우려면:

```bash
SERVER_SECRET=$(openssl rand -base64 48) docker compose -f infra/compose.yaml --profile server up -d --build
```

## 2. 더미 기기 둘의 페어링과 실제 API 전송

```bash
cd server
APP_BASE_URL=http://localhost:8080 npm run dummy
```

PC 역할 기기가 그룹을 만들고 → 8자 입력 코드 초대 → 휴대폰 역할 기기가 연결 요청 → 양쪽 확인 숫자 비교 후 승인 → 텍스트·링크·한글 파일명 파일(멀티파트) 전송 → 수신 측이 받아 SHA-256 확인 후 저장 확인(receipt)까지 실제 HTTP로 진행합니다. 실행 기록 예: `docs/evidence/dummy-devices.log`.

## 3. 테스트

```bash
# 테스트용 DB·S3 (compose 대신 아무 PostgreSQL 16, moto 서버도 가능)
#   pip install "moto[server]" && moto_server -p 59000 &
cd server
TEST_DATABASE_URL=postgres://baroieum:baroieum@localhost:5432/postgres \
TEST_S3_ENDPOINT=http://localhost:59000 \
npm test                      # 마이그레이션·API 계약·권한·전송 재개·멱등·만료 정리 (54건)
npm run typecheck && npm run check:contract

cd ../client
flutter pub get && flutter analyze && flutter test
```

## 4. Flutter 앱 실행

플랫폼 폴더(`android/ ios/ windows/`)는 Flutter SDK가 만드는 뼈대라 저장소에 두지 않고, 한 번 생성한 뒤 바로이음 설정을 입힙니다(여러 번 실행해도 결과가 같습니다).

```bash
cd client
flutter create --platforms=android,ios,windows --org kr.eumsoft --project-name baroieum .
python3 tool/apply_platform_overlay.py
flutter pub get

# APP_BASE_URL 은 빌드 설정으로 넘깁니다. 실제 휴대폰에서는 localhost 가 아니라 PC의 LAN 주소나 도메인을 씁니다.
flutter run -d windows --dart-define=APP_BASE_URL=http://192.168.0.10:8080
flutter run -d <안드로이드 기기 ID> --dart-define=APP_BASE_URL=http://192.168.0.10:8080
```

실제 휴대폰으로 시험할 때는 서버의 `S3_PUBLIC_ENDPOINT` 도 PC의 LAN 주소(예: `http://192.168.0.10:9000`)로 바꿔야 다운로드 서명 URL이 열립니다.

## Windows에서 받은 파일 자동 저장

1. PC의 바로이음 홈에서 **자동 저장 설정**을 누르고 **폴더 지정 후 자동 저장 켜기**를 선택합니다.
2. 휴대폰에서 연결된 PC를 골라 파일을 보내면 PC에서 별도 버튼을 누르지 않아도 자동 저장됩니다. 휴대폰에서 고른 폴더 바로가기, 켜진 종류별 규칙, 기본 폴더 순으로 적용합니다. 같은 이름은 번호를 붙이고 기존 파일을 덮어쓰지 않습니다.
3. 창을 닫아도 계속 받으려면 **창을 닫아도 트레이에서 계속 실행**을, 재부팅 후 받으려면 **Windows 로그인 시 시작**을 필요에 따라 켭니다. PC가 꺼져 있는 경우, 아직 만료되지 않은 전송은 앱을 다시 켜면 이어서 받습니다.

## 5. 플랫폼별 빌드

```bash
cd client
# Android — 설치 확인용 APK, 스토어 출시용 AAB
flutter build apk --release --dart-define=APP_BASE_URL=https://baroieum.example.com
flutter build appbundle --release --dart-define=APP_BASE_URL=https://baroieum.example.com

# Windows — 앱 + 설치 파일(Inno Setup 6.3+)
flutter build windows --release --dart-define=APP_BASE_URL=https://baroieum.example.com
iscc installer\baroieum.iss                 # → build\installer\BaroIeum-Setup.exe

# iOS/iPadOS — macOS + Xcode. Share Extension 타깃 추가 후 아카이브
ruby platform_overlay/ios/add_share_extension.rb
flutter build ipa --release --dart-define=APP_BASE_URL=https://baroieum.example.com --export-options-plist=ios/ExportOptions.plist
```

서명·공증·패키지 ID는 [docs/release.md](docs/release.md), GitHub Actions 구성은 `.github/workflows/ci.yml` 을 보세요.

## 문서

- [docs/qa-matrix.md](docs/qa-matrix.md) — QA-01~10 검수 기록(자동 테스트와 실기기 검증 구분)
- [docs/platform-support.md](docs/platform-support.md) — 플랫폼별 실제 지원 수준
- [docs/security-and-limits.md](docs/security-and-limits.md) — 보호 범위, 기본 한도, 보관·만료 동작
- [docs/release.md](docs/release.md) — 패키지 ID, 서명 방식, iOS 아카이브 절차
- [docs/licenses.md](docs/licenses.md) — 사용한 라이브러리와 배포 조건(특히 PDF)
