# 사용한 라이브러리와 배포 조건

상용 릴리스 전에 아래 표를 다시 확인하세요. 버전이 바뀌면 조건이 바뀔 수 있습니다.

## PDF (주의 필요)

| 라이브러리 | 용도 | 라이선스 / 배포 조건 |
|---|---|---|
| `syncfusion_flutter_pdf` | 받은 PDF에 서명·펜 주석을 합쳐 **새 PDF로 쓰기**(`client/lib/pdf/pdf_flatten.dart`). 원본 파일은 건드리지 않고 페이지 순서를 그대로 둠 | **Syncfusion 상용 라이선스 또는 Community License.** Community License 는 연 매출 100만 달러 미만, 개발자 5명 이하, 전체 직원 10명 이하 등의 조건을 만족하는 개인·조직만 무료이며 Syncfusion 계정에서 라이선스 등록이 필요합니다. 조건을 벗어나면 유료 라이선스를 사야 합니다. 앱 바이너리에 포함해 배포하는 것은 허용되지만 라이브러리 자체를 재배포·재판매할 수는 없습니다. 출시 전에 Syncfusion 의 현재 약관을 확인하고 등록 증빙을 보관하세요. |
| `pdfx` | 페이지 표시·확대(화면 미리보기) | MIT. Android·Windows 는 PDFium(BSD-3-Clause, Apache-2.0 구성 요소 포함), iOS 는 시스템 PDFKit 사용. 앱 정보 화면이나 동봉 문서에 고지 포함 |

대체 방안: 무료 조건을 맞추기 어렵다면 `pdf_flatten.dart` 한 파일만 바꾸면 되도록 분리해 두었습니다(쓰기 부분만 다른 라이브러리로 교체).

## 그 밖의 앱 의존성 (모두 앱 포함 배포 허용, 고지 필요)

| 라이브러리 | 라이선스 |
|---|---|
| Flutter SDK, `http`, `crypto`, `path`, `path_provider`, `url_launcher`, `share_plus`, `flutter_lints` | BSD-3-Clause |
| `cryptography` | Apache-2.0 |
| `sqlite3`, `sqlite3_flutter_libs` (SQLite 는 퍼블릭 도메인) | MIT |
| `flutter_secure_storage` | BSD-3-Clause |
| `file_picker` | MIT |
| `desktop_drop`, `window_manager`, `tray_manager`, `launch_at_startup` | MIT |
| `qr_flutter` | BSD-3-Clause |
| `mobile_scanner` | BSD-3-Clause (Android 는 Google ML Kit 사용 — Google 서비스 약관 적용) |

Flutter 의 `LicenseRegistry`/`showLicensePage` 로 앱 안에서 전체 고지를 볼 수 있습니다(설정 → 정보).

## 서버

| 라이브러리 | 라이선스 |
|---|---|
| `fastify`, `@fastify/websocket`, `pg` | MIT |
| `@aws-sdk/*` | Apache-2.0 |
| PostgreSQL | PostgreSQL License |
| MinIO (로컬 개발용 compose) | AGPL-3.0 — 로컬 개발·자체 운영용으로만 사용. 수정해 외부에 서비스로 제공하면 소스 공개 의무가 생기므로 운영에서는 다른 S3 호환 저장소도 쓸 수 있게 설정만으로 교체 가능 |
