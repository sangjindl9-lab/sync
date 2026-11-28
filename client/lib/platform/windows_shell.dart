import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:path/path.dart' as p;
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../config.dart';
import '../core/local_db.dart';

/// Windows 전용: 트레이로 계속 실행, 로그인 시 시작, 기본 수신 폴더 후보.
/// 두 설정 모두 처음에는 꺼져 있다.
class WindowsShell with TrayListener, WindowListener {
  WindowsShell(this._db);

  final LocalDb _db;
  bool _trayReady = false;

  bool get keepInTray => _db.getFlag('keep_in_tray');
  bool get launchAtLogin => _db.getFlag('launch_at_login');

  static bool get supported => Platform.isWindows;

  Future<void> init() async {
    if (!supported) return;
    await windowManager.ensureInitialized();
    windowManager.addListener(this);
    launchAtStartup.setup(appName: AppConfig.appName, appPath: Platform.resolvedExecutable);
    await _applyTray();
  }

  Future<void> setKeepInTray(bool value) async {
    _db.setFlag('keep_in_tray', value);
    await _applyTray();
  }

  Future<void> setLaunchAtLogin(bool value) async {
    _db.setFlag('launch_at_login', value);
    if (value) {
      await launchAtStartup.enable();
    } else {
      await launchAtStartup.disable();
    }
  }

  Future<void> _applyTray() async {
    await windowManager.setPreventClose(keepInTray);
    if (keepInTray && !_trayReady) {
      await trayManager.setIcon('assets/tray_icon.ico');
      await trayManager.setToolTip(AppConfig.appName);
      await trayManager.setContextMenu(Menu(items: [
        MenuItem(key: 'open', label: '바로이음 열기'),
        MenuItem.separator(),
        MenuItem(key: 'quit', label: '완전히 종료'),
      ]));
      trayManager.addListener(this);
      _trayReady = true;
    } else if (!keepInTray && _trayReady) {
      trayManager.removeListener(this);
      await trayManager.destroy();
      _trayReady = false;
    }
  }

  // 창 닫기: 트레이 설정이 켜져 있으면 숨기기만 하고 계속 받는다.
  @override
  void onWindowClose() async {
    if (keepInTray) {
      await windowManager.hide();
    } else {
      await windowManager.destroy();
    }
  }

  @override
  void onTrayIconMouseDown() => _show();

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem menuItem) async {
    if (menuItem.key == 'open') {
      await _show();
    } else if (menuItem.key == 'quit') {
      // 완전히 종료하면 다음에 실행할 때 서버 상태를 맞춰 밀린 항목을 받는다.
      await windowManager.setPreventClose(false);
      await trayManager.destroy();
      await windowManager.destroy();
    }
  }

  Future<void> _show() async {
    await windowManager.show();
    await windowManager.focus();
  }

  /// 기본 수신 폴더 후보: 현재 사용자의 바탕화면 아래 "휴대폰에서 받은 파일".
  /// 바탕화면 위치는 OS에 물어본다(폴더 리디렉션·OneDrive 이동을 반영). 폴더는 사용자가 확인한 뒤에 만든다.
  static Future<String> suggestedReceiveFolder() async {
    String? desktop;
    try {
      final result = await Process.run('powershell', ['-NoProfile', '-NonInteractive', '-Command', "[Environment]::GetFolderPath('Desktop')"]);
      final out = (result.stdout as String).trim();
      if (result.exitCode == 0 && out.isNotEmpty) desktop = out;
    } catch (_) {
      // 아래의 대체 경로를 쓴다.
    }
    desktop ??= p.join(Platform.environment['USERPROFILE'] ?? '.', 'Desktop');
    return p.join(desktop, '휴대폰에서 받은 파일');
  }
}

/// 태블릿·Windows처럼 넓은 화면인지
bool isWide(BuildContext context) => MediaQuery.sizeOf(context).width >= 840;
