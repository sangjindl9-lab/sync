# 플랫폼별 지원 수준

범위: Android, iOS/iPadOS, Windows. macOS·Linux 는 이번 범위에서 제외합니다.
표의 "구현"은 코드가 들어 있다는 뜻이고, 실기기에서 확인했는지는 [qa-matrix.md](qa-matrix.md) 에 따로 적습니다.

| 기능 | Android | iOS / iPadOS | Windows |
|---|---|---|---|
| 시스템 공유 메뉴로 보내기 | 구현: `SEND`·`SEND_MULTIPLE` 인텐트, 콘텐츠 URI를 받자마자 앱 캐시 `share_inbox/` 로 복사(`MainActivity.kt`) | 구현: Share Extension → App Group `group.kr.eumsoft.baroieum` 컨테이너로 복사 후 "바로이음 앱을 열면 전송됩니다" 표시 | 해당 없음(파일 선택·드래그 앤 드롭) |
| 공유 처리 중 네트워크 | 쓰지 않음. 복사 성공 항목만 큐에 넣고 실패 항목은 따로 표시 | 쓰지 않음(확장의 실행 시간·메모리 제한). 앱을 열면 전송 | — |
| 앱 안에서 파일 선택·다중 선택 | 구현(file_picker) | 구현 | 구현 + 드래그 앤 드롭(desktop_drop) |
| 받은 파일 저장 | 앱 내부에서 열기 또는 사용자가 시스템 저장 위치를 골라 내보내기 | 앱 내부에서 열기 또는 공유 시트로 내보내기 | 승인한 로컬 폴더에 자동 저장(바로가기 → 유형별 규칙 → 기본 폴더), 끄면 수동 저장(폴더 선택 창) |
| 기본 수신 폴더 | — | — | 바탕화면\\휴대폰에서 받은 파일 (OS가 알려 주는 바탕화면 위치, 사용자 확인 후 생성) |
| 실시간 수신 알림 | 앱이 켜져 있을 때 WebSocket(`/v1/events`, 전송 ID만), 90초 주기 동기화 | 같음 | 같음 + 트레이 상주(설정, 기본 꺼짐) |
| 앱이 종료되었거나 OS가 실행을 제한할 때 | 대기 상태로 남고, 앱을 다시 열면 서버 상태부터 동기화 후 수신·전송 재개 | 같음 | 트레이에서 완전히 종료하면 다음 실행 때 수신 |
| OS 푸시 알림 | **미구현(클라이언트)**. 서버는 FCM 설정이 있으면 식별자만 담아 보내도록 준비됨(`server/src/push.ts`), 비밀값이 없으면 꺼진 채 동작 | **미구현**(APNs 키 필요) | 해당 없음 |
| 백그라운드 업로드·다운로드 | 앱이 전경에 있는 동안. 중단되면 저장소 파트 목록/Range 기준으로 이어서 | 같음(백그라운드 URLSession 미사용) | 앱이 실행 중이면 창을 닫아도 트레이에서 계속(설정 시) |
| 로그인 시 시작 | — | — | 구현(launch_at_startup, 기본 꺼짐) |
| 텍스트 받기 | 명시적 "복사" 버튼·공유 | 같음 | "복사" 버튼, 사용자가 켠 경우에만 새 텍스트 1회 자동 복사. 클립보드를 읽거나 감시하지 않음 |
| 링크 열기 | 시스템 브라우저(`LaunchMode.externalApplication`), HTTP/HTTPS만 | 같음 | 같음 |
| PDF 서명·주석 | 구현(태블릿 기준 UI, 휴대폰도 동작) | 구현(iPad 기준) | 열기·회신 가능 |
| QR 연결 | 카메라 스캔(mobile_scanner) + 8자 코드 입력 | 같음 | QR 표시 + 코드 입력(카메라 없음) |
| 키 보관 | Android Keystore 기반 EncryptedSharedPreferences(flutter_secure_storage, minSdk 23) | Keychain | Windows 자격 증명 관리자(DPAPI) |
| 큰 글자·화면 읽기·키보드 | 시스템 글자 크기 반영, Semantics 라벨 | 같음(Dynamic Type) | 같음 + Tab 포커스 이동 |
| 목록·상세 함께 보기 | 태블릿 가로 폭에서 | iPad | 창 폭이 넓을 때 |

## 참고한 공식 제약

- Android: 공유로 받은 `content://` URI 권한은 받는 컴포넌트가 살아 있는 동안만 보장 → 즉시 복사. Android 11+ 패키지 가시성은 `canLaunchUrl` 을 쓰지 않아 `<queries>` 불필요.
- iOS: Share Extension 은 메모리·실행 시간이 제한되고 장시간 네트워크 작업에 적합하지 않음 → App Group 인계 후 본 앱에서 전송.
- Windows: 데스크톱 앱은 승인한 폴더에 직접 쓰며, 자동 저장 파일은 실행하지 않음.
