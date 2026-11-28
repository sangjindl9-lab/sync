# 바로동기화 출시 검수표

이 표는 **실제로 확인한 결과만** 기록한다. CI 결과물은 기기 간 연동, 앱 스토어 승인, 운영 서버 준비를 의미하지 않는다. 실기기 출시 판정은 아래 각 항목의 플랫폼·앱 빌드 번호·백엔드 커밋·망 구성·재현 명령과 증거를 같은 실행에 묶어 기록한 뒤 내린다.

## 준비

- Windows 10/11 x64, Android 휴대폰, iPhone, iPad(및 Android 태블릿) 각 1대 이상. 각각 OS/앱 버전, 서버 버전, 네트워크, 배터리·백그라운드 설정을 증거에 기록한다.
- 별도의 테스트 계정 대신 테스트 전용 기기 그룹 2개를 만든다. 개인 문서나 운영 토큰·서명키·실제 고객 파일은 사용하지 않는다. 2개 이상의 외부 네트워크와 테스트 전용 HTTPS 서버를 확보한다.
- 파일은 합성 한국어 이름 JPEG와 MP4, 중단점을 관찰할 수 있는 40 MiB 이상 파일, 최소 3쪽(90°/270° 회전과 잘라낸 페이지 포함)인 PDF, 같은 파일명의 다른 내용으로 준비한다.
- 해시 비교: Windows `Get-FileHash -Algorithm SHA256 -LiteralPath <파일>`, macOS `shasum -a 256 <파일>`, Linux `sha256sum <파일>`. 파일 경로를 로그에 남길 때 실제 사용자 디렉터리는 가린다.
- 증거는 가능한 한 실행별 CI 요약 또는 테스트 전용 계정에만 보이는 위치에 보관한다. 인증 토큰, QR 초대 비밀, 서명된 객체 URL 전체, 개인 텍스트, 테스트 단말의 OS 개인 정보를 지운 뒤 링크한다.
- 기본 판정값: **계획만**, **정적 확인**, **자동 테스트 통과/실패**, **실기기 통과/실패**, **건너뜀(이유)**. 구성 파일을 작성한 것만으로 통과로 올리지 않는다.

## 시나리오

| ID | 사전 조건 및 재현 순서 | 기대 결과 | 실제 결과 / 증거 |
|---|---|---|---|
| QA-01 | PC에서 ‘이 기기로 시작’. 폰을 5분 이내 QR로, 태블릿을 코드로 요청. 양쪽 숫자를 확인한 뒤 승인. 이미 승인한 초대를 다른 기기로 재시도. 생성 후 5분 지난 초대를 시도. 별도 그룹에서 기존 요청 승인을 시도. | PC·폰·태블릿이 한 그룹이고 기기 이름과 연결 상태를 읽을 수 있다. 같은 초대의 추가 승인, 만료 초대, 타 그룹 승인은 거부되고 이유가 표시된다. | 실기기 **미검증**. 서버 인증·페어링 회귀 테스트와 별개. |
| QA-02 | Android 시스템 공유 메뉴에서 ‘현장사진.jpg’와 MP4를 다중 선택해 PC로 보낸다. 수신 폴더에 이미 이름이 같은 다른 JPEG를 준비한다. 사진 앱과 파일 관리자에서 각각 테스트한다. | 선택한 원본만 복사·전송된다. 파일별 진행과 결과가 표시된다. 새 JPEG와 MP4의 SHA-256이 발신 값과 각각 일치하며 기존 JPEG는 내용까지 그대로 남는다. 업로드 성공 시점과 최종 저장 완료가 구분된다. | 실기기 **미검증**. Linux/CocoaPods/Gradle 빌드 성공으로 대체하지 않는다. |
| QA-03 | iPhone Safari의 공유 → 바로동기화으로 HTTPS 링크를 넘긴다. 태블릿에서 수신 호스트를 확인하고 눌러 시스템 브라우저로 연다. 앱 내부 입력으로 `file:`과 `javascript:`를 각각 시도한다. | 동일 URL과 실제 호스트가 보인다. 사용자가 누르기 전 서버가 방문하지 않으며, HTTP/HTTPS 외 주소는 거부한다. | 실기기 **미검증**. |
| QA-04 | Windows에서 회전·잘라낸 페이지가 있는 3쪽 PDF 전송. iPad에서 확대/축소, 페이지 이동, 손서명 그리기·이동·크기 변경·제거 후 최종 서명을 새 PDF에 저장한다. PC로 회신하고 두 PDF의 페이지 수, 순서, 회전, 서명 위치, 원본 해시를 비교한다. 제한 PDF로 같은 조작도 시도한다. | 원본은 무변경, 새 복사본의 페이지와 위치가 정확하며 회신이 원래 전송에 연결된다. 편집 제한 파일은 지원 범위만 안내한다. 보낸 기기가 해제된 경우 로컬 저장 또는 다른 기기 선택이 가능하다. | 실기기 **미검증**. 회전·페이지 박스 수동 비교 필수. |
| QA-05 | 휴대폰에서 합성 주소·메모를 PC에 보낸다. 초기 설정에서 자동 복사되지 않는지 확인하고 수동 복사. 자동 복사를 켜고 새 항목을 한 건 더 보낸 뒤 앱 재시작 및 동일 항목 재동기화. 클립보드 사용을 막은 경우도 확인한다. | 기본값은 끔. 새 항목만 한 번 복사되고 기존 텍스트가 복구 때 덮이지 않는다. 실패 시 수동 복사가 가능하다. 알림은 텍스트 본문을 노출하지 않는다. | 실기기 **미검증**. |
| QA-06 | 승인된 Windows 폴더로 ‘영수증 보내기’를 만들어 사진을 보낸다. 유형별 규칙과 기본 폴더도 만든 뒤 일반 사진을 보낸다. 바로가기 폴더의 권한을 제거하고 전송 후 복구해 같은 항목을 재시도한다. 자동 저장을 끄고 수동 저장을 검증한다. | 우선순위는 직접 바로가기 → 첫 활성 유형 규칙 → 기본 폴더. 접근 실패·삭제된 바로가기는 다른 경로에 조용히 저장되지 않는다. 권한 해결 후 같은 항목을 한 번 저장한다. | 실기기 **미검증**. |
| QA-07 | Android를 셀룰러, PC를 다른 망에 둔다. PC 완전 종료 후 파일을 보내고 재실행. 40 MiB 이상의 합성 파일을 전송 중 앱과 네트워크를 각각 중단, 복구 후 확정된 멀티파트와 다운로드 구간의 재개 여부를 확인한다. | 오프라인 대상이 재접속하면 보류 항목을 받는다. 중단 전까지 확인된 파트를 다시 보내지 않으며 최종 크기·해시·파일 개수가 일치한다. | 실기기 **미검증**. 서버 멀티파트 테스트와 별개. |
| QA-08 | 같은 완료 요청과 수신 이벤트를 두 번 재생하고, 수신 앱의 최종 이동 직후 프로세스를 강제 종료한다. 실패한 한 항목만 재시도한다. | 영구 저장 파일은 항목당 1개. 재시작 시 후보 경로와 해시로 복구한다. 완료 성공 항목은 재전송하지 않는다. | 실기기 **미검증**. 복구 단서와 디스크 검사는 별도 확보. |
| QA-09 | 요청된 기기를 해제한다. 기존 세션과 갱신 토큰, 별개 그룹 기기를 사용해 수신 목록·상세·다운로드 권한 발급을 확인한다. 짧은 만료로 만든 테스트 항목을 정리하고 저장 공간과 이미 저장한 로컬 파일을 확인한다. | 해제된 세션과 다른 그룹의 접근 차단. 대상에만 최대 60초 단기 URL, 기존 발급 URL은 이 제한 안에서만 계속 유효할 수 있다. 만료된 객체와 예약 용량만 해제되고 로컬 파일은 유지된다. | 실기기 **미검증**. 서버 권한·정리 회귀 테스트와 별개. |
| QA-10 | Android·iOS/iPadOS·Windows 각각에서 공유/파일 선택, 재실행, 네트워크 단절, 대상 폴더(또는 파일 제공자) 거절, 큰 글자·화면 읽기·키보드 포커스를 확인한다. iOS 확장 사용 후 앱을 다시 열고, Windows 트레이/로그온 시작 각각 기본 꺼짐 및 활성화를 확인한다. | 플랫폼 제약을 정직하게 안내하고 파일을 잃지 않는다. UI 상태·오류와 안내가 접근 가능하다. 시스템의 명령 없이 자동 실행·클립보드 감시하지 않는다. | 실기기 **미검증**. 시뮬레이터나 분석 결과로 합격 처리하지 않는다. |

## 자동화와 설치물

| 경로 | 실행·생성 확인 | 이 단계가 보장하지 않는 것 |
|---|---|---|
| API와 OpenAPI 교차 검증·마이그레이션·멀티파트 | `.github/workflows/ci.yml`의 **Backend, migrations, and integration**: Compose의 테스트 전용 PostgreSQL/S3 서비스 준비, `npm ci`, `npm run migrate`, `npm run build`, `npm test`. CI 실행 링크는 실행을 확인한 뒤 기록한다. | 운영 환경 구성이나 데이터를 전혀 가리키지 않는다. |
| Dart 정적 검사 및 테스트 | 플래그 없이 `flutter analyze`, `flutter test --reporter expanded`. CI의 이 단계 실패 시 아래 플랫폼 CI 산출물을 제공하지 않는다. | 화면 읽기 도구와 실기기 권한/재시작. |
| Android APK | `cd client` 후 `flutter build apk --debug --dart-define=APP_BASE_URL=https://<승인된-테스트-호스트>`. `client/build/app/outputs/flutter-apk/app-debug.apk`. | 디버그 서명본. Play 업로드·운영 릴리스에 사용 금지. 기본 CI 서버 주소는 예약된 `baroieum.invalid`로 전송 불가. |
| Android AAB | 승인된 프로젝트에서만 GitHub **android-release** environment에 검토자·main 브랜치 제한을 설정하고, `APP_BASE_URL` 및 `ANDROID_UPLOAD_CERT_SHA256` 환경 변수와 `ANDROID_KEYSTORE_B64`, `ANDROID_STORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` 환경 비밀을 등록. 워크플로를 `main`에서 직접 실행. `client/build/app/outputs/bundle/release/app-release.aab`. 잘못된 키는 Play에서 반려되므로 설치 ID와 업로드 인증서 지문을 출시 전에 기존 Play 등록과 비교. | 서명된 AAB도 업로드 및 승인과 다르다. 워크플로가 스토어에 연결하거나 게시하지 않는다. 비밀을 리포지토리·메시지에 남기지 않는다. |
| Windows x64 설치기 | Visual Studio의 **Desktop development with C++**, Windows SDK, Flutter, Inno Setup 필요. `cd client`; `flutter build windows --release --dart-define=APP_BASE_URL=https://<승인된-테스트-호스트>`; 루트에서 `ISCC.exe client/packaging/windows/BaroIeum.iss`. `client/dist/BaroIeum-Windows-Setup.exe`. | CI 설치기는 미서명. 깨끗한 Windows에서 설치·실행·제거, 런타임 의존성, 서명과 타임스탬프는 출시 전 별도 검증. |
| Apple 시뮬레이터 | `cd client`; `flutter build ios --simulator --debug --dart-define=APP_BASE_URL=https://<승인된-테스트-호스트>`. CI는 Runner.app과 안에 내장된 `.appex`의 존재를 검사하고 ZIP을 남긴다. | 시뮬레이터 전용. iPhone/iPad 설치용 IPA가 아니다. |
| iOS/iPadOS 서명 아카이브 | macOS + Xcode 및 승인된 Apple Developer 팀. 앱 `kr.eumsoft.baroieum`과 확장 `kr.eumsoft.baroieum.share` 각각 App ID·프로필과 동일 App Group `group.kr.eumsoft.baroieum`을 설정. Xcode에서 `client/ios/Runner.xcworkspace`의 두 대상 서명을 확인하고, 기기 대상에서 테스트. 승인된 배포 팀을 선택한 뒤 `cd client`; `flutter build ipa --dart-define=APP_BASE_URL=https://<승인된-운영-호스트>` 또는 Xcode Archive 및 설치 목적에 맞게 Export. `client/build/ios/archive/`, `client/build/ios/ipa/`. | 스토어 제출·TestFlight·사용자 설치 자동화 없음. 계정·프로필이나 호스트가 없으면 미검증. |

원문: [Flutter Android 출시](https://docs.flutter.dev/deployment/android), [Flutter iOS 출시](https://docs.flutter.dev/deployment/ios), [Flutter Windows 출시](https://docs.flutter.dev/deployment/windows).

### 현재 검증 기록

- GitHub 워크플로 2개: `actionlint` 및 Bash `-n` 검증을 통과했다. 실제 GitHub Actions 빌드 성공과는 별개다.
- Android 서명 검증 절차: 로컬에서 만든 테스트 인증서 1개와 합성 ZIP 서명으로 올바른/다른 지문, 빠진 자격 증명, 서명 파일 정리, 운영 URL 형식 검사 분기를 확인했다. 실제 안드로이드 빌드, Play 업로드 인증서 또는 게시 검증은 아니다.
- CI 대상 OS, 실기기 전체 검수는 실행 결과가 확보되기 전까지 미검증이다.

## 로컬 서버 실행 증거

Linux에서 TypeScript 프로덕션 빌드와 OpenAPI 린트 성공. 별도 PostgreSQL 17 인스턴스와 로컬 Moto S3 에뮬레이터를 사용한 `server/test/api.test.ts` 2건 통과. 실제 API 경계: Ed25519 일회성 인증, 다른 그룹 승인·수신 차단, 초대 재사용 거부, 같은 전송 ID 멱등 처리, 8MiB 단위 2파트 이어 올리기, 한글 파일명, 원본 SHA-256, 수신 확인 중복 방지, 토큰 회전·해제, 만료 후 접근 거부를 자동 검증함. 이 결과는 실기기, 실제 클라우드 S3 또는 대상 운영 환경 검증이 아님. CI 별도 PostgreSQL+MinIO 경로는 GitHub Actions에서 확인.

첫 GitHub 검수(46147500575)는 저장소 컨테이너 이미지 접근 오류와 Flutter/Dart 의존성 충돌로 플랫폼 빌드 전 실패. 직접 MinIO 실행도 클라우드 로컬 환경의 네트워크 인터페이스 열거 제한으로 시작하지 못함. 후속 CI는 공식 릴리스 다운로드와 체크섬을 사용하는 개발 전용 이미지를 준비하며, 본 로컬 API 테스트는 S3 에뮬레이터를 사용함.

후속 GitHub 검수 [46147866751](https://github.com/sangjindl9-lab/apk/actions/runs/46147866751): OpenAPI, PostgreSQL 마이그레이션, 실제 MinIO 멀티파트 및 Backend API 통합 테스트 2건 통과. Flutter 패키지 해석 성공. 이 실행의 Flutter 분석은 nullable 경로/미사용 코드로 실패해 산출물 빌드 단계는 실행되지 않았다.

Third CI [46148331741](https://github.com/sangjindl9-lab/apk/actions/runs/46148331741) verified Flutter 3.44.0 analyze and the rotated/cropped PDF, signing and transfer rules tests. The onboarding widget test was fixed afterward by using one deterministic storage-initialization seam through the actual onboarding screen. Local Flutter 3.44 then passed the five tests. This remains separate from real-device validation.
