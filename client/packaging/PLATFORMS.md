# 바로동기화 네이티브 빌드

Display name: **바로동기화**. Internal app and installation identifiers remain
`kr.eumsoft.baroieum`, `kr.eumsoft.baroieum.share`, `group.kr.eumsoft.baroieum`,
and `baroieum.exe`. No store application, upload key, or App Group registration
is created by checking in these files.

## Android

Android 7.0+/API 24, compile/target API 36, NDK 27.0.12077973. Install Flutter
3.44.0, Java 17, and Android SDK. Build from `client/`:

```sh
flutter pub get
flutter build apk --debug --dart-define=APP_BASE_URL=https://relay.example.test
flutter build appbundle --release --dart-define=APP_BASE_URL=https://relay.example.test
```

Debug APK is for testing. For release place a local `android/key.properties`
with `storeFile` (relative to `android/` or absolute), `storePassword`,
`keyAlias`, and `keyPassword`; these and the actual keystore are gitignored.
Never distribute or submit an unsigned production bundle. Keep any app-store
upload/signing keys in the approved secret store. The release manifest rejects
HTTP. Debug alone permits development HTTP if the Flutter app opts into using it.

The Android Sharesheet accepts single/multiple streams and text. A content URI
is opened with the grant held by the receiving Activity and copied in bounded
chunks to private storage, with each successful index committed before appearing
in Flutter. The original shared bytes, as supplied by the source app, are not
re-encoded. The camera permission is to scan pairing QR codes; no media-library
permission is needed for incoming shares. Nothing is sent until the user chooses
a recipient. A closed/suspended app cannot promise immediate relay reception.

## iOS/iPadOS

iOS/iPadOS 14+, Xcode and CocoaPods. From `client/`, run `flutter pub get` and
`flutter build ios --simulator` for a build-only check. A simulator build does
not verify entitled App Group access on a real device.

For a device build/archive configure App ID `kr.eumsoft.baroieum` and App ID
`kr.eumsoft.baroieum.share` with App Group `group.kr.eumsoft.baroieum`. Select
the approved Developer Team and provisioning profiles for Runner and
ShareExtension in `ios/Runner.xcworkspace`. The default iOS Keychain access group
is app-only; do not add the ShareExtension to the app's credential group. Archive
Runner or run the configured CI archive workflow, then verify the embedded
`PlugIns/ShareExtension.appex`, entitlements, version/build match and signatures.
See [Apple's extension guide](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/ExtensionScenarios.html).
The extension copies the source app's supplied representation then stops. It
does not open its host app programmatically, upload in the background, read
credentials, or fetch links. The user reopens the app to select a recipient.

## Windows

Windows 10/11 x64, Visual Studio Desktop development with C++ (including ATL
for secure storage), Flutter 3.44.0, and Inno Setup 6.5+. On Windows from repo root:

```powershell
cd client
flutter pub get
flutter build windows --release --dart-define=APP_BASE_URL=https://relay.example.test
cd ..
iscc client/packaging/windows/BaroIeum.iss
```

Installer output: `client/dist/BaroIeum-Windows-Setup.exe`. Unsigned builds
are suitable only for authorized local QA; for public distribution apply the
approved Authenticode certificate to the executable and installer and verify
them before download publication. Windows uses the signed-in user's configured
Desktop known folder rather than a hard-coded drive/path. Auto-run and close-to-tray
are off until opted into independently. The tray exit item fully terminates the
app. Uninstall removes the startup entry but not downloaded files.

File commit requires app-created verified staging and final files to be in the
same local, non-reparse directory. It denies reserved names, traversal, UNC/ADS,
reparse point ancestors and non-regular staging files. It uses a no-replace OS
rename and returns `FILE_EXISTS` on a collision so the caller can journal a
new suffix and retry. Directories that are redirected through junctions or
unavailable cannot be silently bypassed; choose another approved folder.
Native usage is not a grant of write access to arbitrary remote paths. Local
document and journal handling is the Flutter client's responsibility.

Windows native tests (from repo root):

```powershell
cmake -S client/windows/tests -B client/build/windows-native-test
cmake --build client/build/windows-native-test --config Release
ctest --test-dir client/build/windows-native-test -C Release --output-on-failure
```

This checks the native known-folder/write boundary, not the live Flutter
transfer or OS notifications. Acceptance still needs real Android, iPad and
Windows devices, signing credentials, and the user's authorized relay.

Windows Release: run `pwsh -File client/packaging/windows/Stage-Sqlite.ps1` after building and before Inno Setup. It copies the resolved SQLite runtime next to the executable; debug SQLite auto-provisioning does not guarantee runtime startup in an installer.
