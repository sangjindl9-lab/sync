#!/usr/bin/env python3
"""flutter create 가 만든 플랫폼 폴더에 바로이음 전용 설정을 입힌다.

플랫폼 폴더(android/, ios/, windows/)는 Flutter SDK가 만드는 뼈대라 저장소에 넣지 않고,
빌드 전에 다음 순서로 준비한다(CI와 로컬 공통):

    cd client
    flutter create --platforms=android,ios,windows --org kr.eumsoft --project-name baroieum .
    python3 tool/apply_platform_overlay.py

여러 번 실행해도 결과가 같다.
"""
import re
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OVERLAY = ROOT / "platform_overlay"
APP_ID = "kr.eumsoft.baroieum"
APP_NAME = "바로이음"

SHARE_FILTERS = """
            <!-- 시스템 공유 메뉴: 사진·동영상·PDF·일반 파일(단일·다중), 링크·텍스트 -->
            <intent-filter android:label="{name}">
                <action android:name="android.intent.action.SEND" />
                <category android:name="android.intent.category.DEFAULT" />
                <data android:mimeType="*/*" />
            </intent-filter>
            <intent-filter android:label="{name}">
                <action android:name="android.intent.action.SEND_MULTIPLE" />
                <category android:name="android.intent.category.DEFAULT" />
                <data android:mimeType="*/*" />
            </intent-filter>
""".format(name=APP_NAME)

PLUGIN_SDK_KTS = """// 바로이음: 오래된 플러그인 모듈(compileSdk 33 등)을 최신 AndroidX 요구(34+)에 맞춘다.
subprojects {
    val bumpSdk: Project.() -> Unit = {
        if (name != "app") extensions.findByName("android")?.withGroovyBuilder { setProperty("compileSdk", 36) }
    }
    if (state.executed) bumpSdk() else afterEvaluate { bumpSdk() }
}

"""

PLUGIN_SDK_GROOVY = """// 바로이음: 오래된 플러그인 모듈(compileSdk 33 등)을 최신 AndroidX 요구(34+)에 맞춘다.
subprojects {
    def bumpSdk = { p ->
        def ext = p.extensions.findByName("android")
        if (ext != null && p.name != "app") ext.compileSdk = 36
    }
    if (state.executed) bumpSdk(project) else afterEvaluate { bumpSdk(project) }
}

"""

def android() -> None:
    base = ROOT / "android"
    if not base.exists():
        print("android/ 없음 — 건너뜀")
        return
    manifest = base / "app/src/main/AndroidManifest.xml"
    text = manifest.read_text(encoding="utf-8")
    if "android.intent.action.SEND_MULTIPLE" not in text:
        text = text.replace("</activity>", SHARE_FILTERS + "        </activity>", 1)
    for perm in ("android.permission.INTERNET", "android.permission.CAMERA"):
        if perm not in text:
            text = text.replace("<application", f'<uses-permission android:name="{perm}" />\n    <application', 1)
    text = re.sub(r'android:label="[^"]*"', f'android:label="{APP_NAME}"', text, count=1)
    manifest.write_text(text, encoding="utf-8")

    # 개발용 http 서버(APP_BASE_URL=http://…)는 디버그 빌드에서만 허용한다.
    debug = base / "app/src/debug/AndroidManifest.xml"
    if debug.exists():
        d = debug.read_text(encoding="utf-8")
        if "usesCleartextTraffic" not in d:
            if "<application" in d:
                d = d.replace("<application", '<application android:usesCleartextTraffic="true"', 1)
            else:
                d = d.replace("</manifest>", '    <application android:usesCleartextTraffic="true" />\n</manifest>')
            debug.write_text(d, encoding="utf-8")

    kotlin = base / "app/src/main/kotlin" / Path(*APP_ID.split("."))
    kotlin.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(OVERLAY / "android/MainActivity.kt", kotlin / "MainActivity.kt")

    for gradle in (base / "app/build.gradle", base / "app/build.gradle.kts"):
        if gradle.exists():
            g = gradle.read_text(encoding="utf-8")
            # 보안 저장소(EncryptedSharedPreferences)에 필요한 최소 버전
            g = g.replace("flutter.minSdkVersion", "23")
            gradle.write_text(g, encoding="utf-8")
    for root, snippet in ((base / "build.gradle.kts", PLUGIN_SDK_KTS), (base / "build.gradle", PLUGIN_SDK_GROOVY)):
        if root.exists():
            r = root.read_text(encoding="utf-8")
            if "바로이음: 오래된 플러그인" not in r:
                # :app 평가를 앞당기는 evaluationDependsOn 보다 먼저 등록되도록 맨 앞에 둔다.
                root.write_text(snippet + r, encoding="utf-8")
    print("android 설정 적용")


def ios() -> None:
    base = ROOT / "ios"
    if not base.exists():
        print("ios/ 없음 — 건너뜀")
        return
    shutil.copyfile(OVERLAY / "ios/Runner/AppDelegate.swift", base / "Runner/AppDelegate.swift")
    shutil.copyfile(OVERLAY / "ios/AppGroup.entitlements", base / "Runner/Runner.entitlements")
    shutil.copyfile(OVERLAY / "ios/ExportOptions.plist", base / "ExportOptions.plist")
    ext = base / "ShareExtension"
    ext.mkdir(exist_ok=True)
    shutil.copyfile(OVERLAY / "ios/ShareExtension/ShareViewController.swift", ext / "ShareViewController.swift")
    shutil.copyfile(OVERLAY / "ios/ShareExtension/Info.plist", ext / "Info.plist")
    shutil.copyfile(OVERLAY / "ios/AppGroup.entitlements", ext / "ShareExtension.entitlements")

    plist = base / "Runner/Info.plist"
    p = plist.read_text(encoding="utf-8")
    additions = {
        "NSCameraUsageDescription": "다른 기기의 연결용 QR 코드를 읽는 데 카메라를 사용합니다.",
        "NSPhotoLibraryUsageDescription": "보낼 사진과 동영상을 고르는 데 사용합니다.",
        "LSSupportsOpeningDocumentsInPlace": None,
        # 표준 HTTPS·OS 암호화만 사용 → 수출 규정 면제(업로드마다 묻는 질문 생략)
        "ITSAppUsesNonExemptEncryption": None,
    }
    for key, value in additions.items():
        if f"<key>{key}</key>" in p:
            continue
        entry = f"\t<key>{key}</key>\n\t<string>{value}</string>\n" if value else f"\t<key>{key}</key>\n\t<false/>\n"
        p = p.replace("</dict>\n</plist>", entry + "</dict>\n</plist>")
    pbx = base / "Runner.xcodeproj/project.pbxproj"
    if pbx.exists():
        x = pbx.read_text(encoding="utf-8")
        pbx.write_text(re.sub(r"IPHONEOS_DEPLOYMENT_TARGET = [0-9.]+;", "IPHONEOS_DEPLOYMENT_TARGET = 15.5;", x), encoding="utf-8")
    p = re.sub(r"(<key>CFBundleDisplayName</key>\s*<string>)[^<]*(</string>)", rf"\g<1>{APP_NAME}\g<2>", p)
    plist.write_text(p, encoding="utf-8")

    podfile = base / "Podfile"
    if not podfile.exists():
        shutil.copyfile(OVERLAY / "ios/Podfile", podfile)
    if podfile.exists():
        pod = podfile.read_text(encoding="utf-8")
        # mobile_scanner 6 이상은 iOS 15.5 이상이 필요하다.
        pod = re.sub(r"^#?\s*platform :ios, '[^']*'", "platform :ios, '15.5'", pod, flags=re.M)
        if "platform :ios" not in pod:
            pod = "platform :ios, '15.5'\n" + pod
        podfile.write_text(pod, encoding="utf-8")
    print("ios 설정 적용 (Share Extension 타깃은 macOS에서 add_share_extension.rb 로 추가)")


def windows() -> None:
    base = ROOT / "windows"
    if not base.exists():
        print("windows/ 없음 — 건너뜀")
        return
    main = base / "runner/main.cpp"
    if main.exists():
        m = main.read_text(encoding="utf-8")
        # 한글 창 제목은 소스 인코딩에 좌우되지 않도록 유니코드 이스케이프로 넣는다.
        m = re.sub(r'window\.Create\(L"[^"]*"', r'window.Create(L"\\uBC14\\uB85C\\uC774\\uC74C"', m)
        main.write_text(m, encoding="utf-8")
    print("windows 설정 적용")


if __name__ == "__main__":
    # Windows 콘솔(cp1252 등)에서도 한글 안내가 깨지거나 멈추지 않게 한다.
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    targets = sys.argv[1:] or ["android", "ios", "windows"]
    for t in targets:
        {"android": android, "ios": ios, "windows": windows}[t]()
