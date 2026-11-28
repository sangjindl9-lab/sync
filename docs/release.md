# 릴리스: 패키지 ID · 서명 · 산출물

## 식별자

| 항목 | 값 |
|---|---|
| Android applicationId | `kr.eumsoft.baroieum` |
| iOS 번들 ID | `kr.eumsoft.baroieum` |
| iOS Share Extension | `kr.eumsoft.baroieum.ShareExtension` |
| iOS App Group | `group.kr.eumsoft.baroieum` |
| Windows 설치 AppId | `{6C0B0C0A-7E3B-4E0E-9E55-2B1F0E7A61D4}` (바꾸면 업그레이드가 아닌 별도 앱으로 설치됨) |
| 표시 이름 | 바로이음 |

## 서명 방식 (키·인증서는 저장소에 넣지 않음 — `.gitignore` 에서 막음)

### Android
- Google Play 앱 서명 사용. 우리가 보관하는 것은 **업로드 키**(`upload-keystore.jks`)뿐입니다.
- 로컬: `client/android/key.properties` (커밋 금지)에 `storeFile/storePassword/keyAlias/keyPassword` 를 두고 `android/app/build.gradle(.kts)` 의 `release` signingConfig 에서 읽습니다.
- CI: 저장소 Secrets 에 `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` 를 넣고 빌드 전에 파일로 복원합니다. 비밀값이 없으면 현재 CI처럼 디버그 키로 서명된 설치 확인용 산출물만 나옵니다(스토어 업로드 불가).

### Windows
- 설치 파일(`BaroIeum-Setup.exe`)과 `baroieum.exe` 에 코드 서명 인증서(OV/EV)로 `signtool sign /fd sha256 /tr http://timestamp.digicert.com /td sha256` 를 적용합니다. 서명이 없으면 SmartScreen 경고가 뜹니다.

### iOS / iPadOS 아카이브 절차 (macOS + Xcode 필요)
1. Apple 개발자 계정에서 App ID 2개(앱·Share Extension)와 App Group `group.kr.eumsoft.baroieum` 을 만들고 두 App ID 모두에 App Groups 기능을 켭니다.
2. `cd client && flutter create --platforms=ios --org kr.eumsoft --project-name baroieum . && python3 tool/apply_platform_overlay.py ios && ruby platform_overlay/ios/add_share_extension.rb`
3. `open ios/Runner.xcworkspace` → Runner·ShareExtension 두 타깃의 Signing & Capabilities 에서 팀 선택(자동 서명).
4. `ios/ExportOptions.plist` 의 `TEAM_ID` 를 팀 ID로 바꿉니다.
5. `flutter build ipa --release --dart-define=APP_BASE_URL=https://<운영 서버> --export-options-plist=ios/ExportOptions.plist`
   → `build/ios/archive/Runner.xcarchive`, `build/ios/ipa/*.ipa`
6. Transporter 또는 `xcrun altool --upload-app` 로 App Store Connect 에 올리고 TestFlight 로 실기기 확인.

CI(`ios` 작업)는 서명 없이 `flutter build ios --no-codesign` 까지만 확인합니다. 실기기 설치·제출은 위 절차가 필요합니다.

## 산출물 경로

| 산출물 | 경로 | 서명 필요 |
|---|---|---|
| Android APK | `client/build/app/outputs/flutter-apk/app-release.apk` (CI 아티팩트 `baroieum-android`) | 설치 확인용은 디버그 키로 가능 |
| Android AAB | `client/build/app/outputs/bundle/release/app-release.aab` | Play 업로드에는 업로드 키 필요 |
| Windows 설치 파일 | `client/build/installer/BaroIeum-Setup.exe` (CI 아티팩트 `baroieum-windows`) | 배포 시 코드 서명 권장 |
| iOS | `client/build/baroieum-ios-unsigned.zip` (CI, 서명 없음) / `build/ios/ipa/*.ipa` (위 절차) | 필수 |
| 서버 이미지 | `docker build -f server/Dockerfile .` | — |

운영 서버 배포와 유료 리소스 생성은 별도 승인 후에 진행합니다.
