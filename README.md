# 바로동기화 | Baro Sync

사진, 파일, 링크를 내 다른 기기로 바로. Android·iOS/iPadOS·Windows용 기기 간 전송 도구입니다.

## 로컬에서 실제로 실행하기

필요: Node.js 22+, Docker Compose v2 (로컬 객체 저장소 이미지는 Linux x86_64용), Flutter 3.35 계열과 대상 플랫폼 빌드 도구.

```sh
docker compose -f infra/compose.yaml up -d --build --wait db storage
docker compose -f infra/compose.yaml run --rm storage-init
cd server
npm ci
cp .env.example .env
npm run build
node --env-file=.env dist/index.js
```

다른 터미널에서 API 통합 검수(개발 입력·개발 저장소만 사용):

```sh
cd server
export TEST_DATABASE_URL=postgresql://baro:local-only@127.0.0.1:5432/baro
node --env-file=.env --import tsx --test test/api.test.ts
```

검수는 두 더미 기기 생성과 실제 난수 서명, 승인, 한글 파일명 2개 파트 중단/재개, 다운로드 해시 비교, 수신 확인까지 API를 통해 실행합니다. 운영 DB/객체 저장소로 실행하지 마세요.

```sh
cd client
flutter pub get
flutter analyze
flutter test
flutter run --dart-define=APP_BASE_URL=https://YOUR-DEV-RELAY
flutter build apk --debug --dart-define=APP_BASE_URL=https://YOUR-DEV-RELAY
flutter build appbundle --release --dart-define=APP_BASE_URL=https://YOUR-REAL-RELAY
flutter build ipa --release --dart-define=APP_BASE_URL=https://YOUR-REAL-RELAY
flutter build windows --release --dart-define=APP_BASE_URL=https://YOUR-REAL-RELAY
```

실기기에서 127.0.0.1은 그 기기 자체입니다. 기본적으로 유효한 TLS 인증서가 붙은 개발 릴레이와 객체 호스트를 사용합니다. 격리된 로컬 테스트에서 포트를 공개할 필요가 있다면 전용 사설 네트워크에만 열고, 호스트 방화벽과 앱 플랫폼별 전송 정책을 확인하세요. 운영 중인 사용자 데이터가 있는 호스트에서 예제 비밀번호를 쓰지 마세요.

## 저장과 보안

- ID·비밀번호 가입 대신 기기 키, 일회성 코드와 승인. 마지막 기기의 키를 잃으면 그룹을 복구할 수 없습니다. 이미 기기에 저장된 파일은 중계본 만료/기기 해제로 삭제되지 않습니다.
- 기본 파일 1GiB, 전송 100개·합계 2GiB, 그룹 중계 5GiB, 대기 업로드 24시간, 수신 가능 후 7일. 텍스트 64KiB, 링크 4,096자. 기본 8MiB 청크.
- HTTPS와 단기 서명 객체 링크, 비공개 버킷이 필요합니다. 서버가 검증을 위해 파일 내용을 읽는 **서버 중계**이며 종단간 암호화가 아닙니다. 운영자의 관리 범위, 유출 대응과 개인정보 안내를 출시 전에 확정하세요.
- 초대/인증 보호와 서비스 전체 방어는 별개입니다. 인터넷 공개 전 역방향 프록시의 요청 제한, IP 처리, 쿼터, 장애/경보, DB·버킷 백업과 복구를 검수하세요. 서버는 기본적으로 임의 Forwarded 헤더를 신뢰하지 않습니다. S3 경로/서명 쿼리는 프록시 로그에 남기지 마세요.
- 앱 종료·시스템 제한 시 즉시 처리를 약속하지 않습니다. 재실행/재연결 동기화와 검수된 플랫폼 동작을 [검수표](docs/qa-matrix.md)에서 확인하세요.

## 빌드·릴리스

- 앱 표시명은 모든 플랫폼에서 **바로동기화**입니다. 초기 식별자 `kr.eumsoft.baroieum` 및 iOS App Group `group.kr.eumsoft.baroieum`은 표시명과 독립적입니다. 배포 전에 개발자 계정 및 배포 인증서에서 일치 여부를 확인합니다.
- Android: 디버그 APK는 설치 테스트용입니다. AAB는 스토어 제출용이며 실제 업로드 인증서와 버전 코드가 필요합니다. [Android 서명 안내](https://developer.android.com/studio/publish/app-signing).
- iOS/iPadOS: macOS/Xcode에서 Runner와 Share Extension을 모두 프로비저닝하고 동일 App Group을 설정한 뒤 실기기/Archive 검증. 시뮬레이터 빌드는 설치용 IPA가 아닙니다. [App Group 안내](https://developer.apple.com/documentation/technologyoverviews/app-extensions).
- Windows: Windows x64 Release 실행 파일과 동봉된 Inno Setup 정의로 설치 프로그램을 만듭니다. 서명하지 않은 설치 파일은 평가용입니다. [Known folders](https://learn.microsoft.com/en-us/windows/win32/api/shlobj_core/nf-shlobj_core-shgetknownfolderpath).
- [API 계약](contract/openapi.yaml) · [운영 배포 절차](docs/deploy.md) · [검수표](docs/qa-matrix.md).
- CI의 빌드, 실제 설치 테스트, 공개 스토어 출시를 구분합니다. 이 저장소는 실사용 기기·스토어 심사 통과를 자동으로 증명하지 않습니다.
