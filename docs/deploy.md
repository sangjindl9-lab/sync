# 운영 릴레이와 배포 전 확인

운영 플랫폼 및 리소스 승인을 받은 경우에만 사용자 데이터를 처리하는 서비스를 엽니다. 로컬 Compose는 개발 환경이며 인터넷에 공개하지 않습니다. 기존 다른 서비스/버킷을 재사용하거나 덮어쓰지 않습니다.

1. 전용 PostgreSQL, 전용 비공개 S3 호환 버킷과 최소 권한 서비스 자격 증명을 준비합니다. 객체 키는 `relay/` 아래에서만 관리하고 업로드 다중 파트 List/Complete/Abort와 정리 권한을 검증합니다. 고아 다중 파트를 정리하는 버킷 수명 주기 규칙을 운영 정책의 미완료 기간에 맞춰 적용합니다. 예제 자격 증명은 교체합니다.
2. `server/Dockerfile`을 `server/` 컨텍스트에서 빌드합니다. `DATABASE_URL`, `APP_SECRET`(별도 CSPRNG 생성), `S3_ENDPOINT`, `S3_PUBLIC_ENDPOINT`(외부 기기용 HTTPS), `S3_BUCKET`, `S3_ACCESS_KEY`, `S3_SECRET_KEY`를 비밀 저장소에서 설정합니다. 연결 URL과 자격 증명을 로그에 기록하지 않습니다.
3. 릴레이와 객체 호스트의 TLS, 요청 크기/시간 제한, 서명 URL에 포함된 호스트 및 Path 보존, 정확한 Content-Length 전달을 확인합니다. 외부에서 DB 및 S3 관리 콘솔에 접근하지 못하게 하고 객체 다운로드 자체는 단기 서명 검증을 통해서만 허용합니다. 접근 로그에서 서명 쿼리 문자열을 지웁니다. 프록시 IP 신뢰/전역 속도 제한은 실제 토폴로지에 맞게 조정합니다.
4. 실행 시 마이그레이션이 적용됩니다. `GET /health`는 DB 확인만 하므로, 송수신용 더미 기기와 합성 파일로 TLS·환경·용량·양방향 전송·만료 청소를 추가 검증합니다. 장애 알림과 롤백/백업 복구를 리허설합니다.
5. 같은 릴레이에 고정한 플랫폼별 산출물을 서명해 실기기에 설치하고 검수표의 해당 행을 채웁니다. 공개 배포 전 개인정보 문구(중계, 해제와 만료, 종단간 암호화 없음), 서명 ID와 업데이트 경로, 스토어 검수 및 다운로드 경로를 확정합니다.

현재 서버는 커서 기반 폴링을 사용합니다. APNs/FCM을 연결한 OS 백그라운드 알림, 상용 환경 부하 및 실제 기기 간 OS 동작은 별도 검증이 필요합니다. 객체 저장소는 AWS S3 멀티파트 의미론을 사용하지만 운영 공급자의 호환성은 운영 대상에서 다시 테스트해야 합니다. [AWS 멀티파트 무결성](https://docs.aws.amazon.com/AmazonS3/latest/userguide/checking-object-integrity-upload.html).

### Railway 사전 구성 (배포 전)

신규 분리 프로젝트에 앱 API 서비스, PostgreSQL(+전용 볼륨), 비공개 파일 버킷을 각각 구성합니다. 앱 서비스의 빌드 루트는 `server`, 헬스체크는 `/health`입니다. PostgreSQL은 Railway 내부 연결을 사용합니다. 최신 Railway 버킷은 가상 호스트 형식을 사용하므로 버킷 공급자가 안내하는 기본 HTTPS 엔드포인트를 사용하고 `S3_FORCE_PATH_STYLE=false`, 지원 지역 문자열(예: `auto`)과 실제 버킷 ID를 환경 참조로 설정합니다. 기존 MinIO 로컬 구성은 `true`를 유지합니다. [Railway 버킷 연결·URL 방식](https://docs.railway.com/storage-buckets).

Railway 버킷은 현재 S3 서버 측 암호화 옵션, 객체 버전 관리, 버킷 수명 주기 설정을 지원하지 않습니다. 최초 검증은 합성 데이터로만 하고, 운영 사용자 파일을 받기 전에 저장 암호화와 실패한 멀티파트 정리 정책을 저장소 공급자에서 검증합니다. 문서 사양상 멀티파트 지원과 실제 호환성은 구분합니다. 계정/기존 앱/전역 비용 제한을 수정하지 않습니다.

비공개 테스트 환경에만 `PILOT_ENROLLMENT_CODE`를 별도 비밀 변수로 설정할 수 있습니다. 이 경우 첫 그룹 생성에만 승인된 임시 코드가 필요하고, 추가 기기는 기존의 확인 및 승인 흐름을 따릅니다. 이는 일반 앱 가입이나 사용자 ID/비밀번호가 아닙니다. 코드 자체를 저장소, 공용 산출물, 로그에 넣지 않습니다.

PDF feature dependencies: `dart_pdf_editor` 2.1.0 is Apache-2.0. Preserve its upstream notices and license files on redistribution (including its bundled DejaVu fonts with Bitstream Vera/Arev notices and Fira Sans, Spectral and Lobster assets with SIL Open Font License). `flutter` bundles dependency license notices where packages expose them; verify the packaged notices before publishing.
