import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../config.dart';
import '../core/app_controller.dart';
import '../platform/share_intake.dart';
import '../platform/windows_shell.dart';
import 'common.dart';
import 'home.dart';
import 'onboarding.dart';
import 'send.dart';

class BaroIeumApp extends StatefulWidget {
  const BaroIeumApp({super.key, required this.controller, required this.shell, required this.intake});
  final AppController controller;
  final WindowsShell? shell;
  final ShareIntake intake;

  @override
  State<BaroIeumApp> createState() => _BaroIeumAppState();
}

class _BaroIeumAppState extends State<BaroIeumApp> with WidgetsBindingObserver {
  final _navigator = GlobalKey<NavigatorState>();
  StreamSubscription<void>? _shareSub;
  bool _shareOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _shareSub = widget.intake.onShare.listen((_) => _checkShare());
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkShare());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _shareSub?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // 다시 실행·복귀하면 서버 상태부터 맞추고 대기 중인 전송을 이어 간다.
      widget.controller.onResume();
      _checkShare();
    }
  }

  /// 공유 메뉴로 들어온 항목이 있으면 대상 선택 화면을 연다.
  Future<void> _checkShare() async {
    if (_shareOpen || widget.controller.phase != AppPhase.ready) return;
    final batch = await widget.intake.takePending();
    if (batch.isEmpty) return;
    final nav = _navigator.currentState;
    if (nav == null) return;
    _shareOpen = true;
    await nav.push(MaterialPageRoute<void>(builder: (_) => SendScreen(shared: batch)));
    _shareOpen = false;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF1F6F5C));
    final dark = ColorScheme.fromSeed(seedColor: const Color(0xFF1F6F5C), brightness: Brightness.dark);
    ThemeData theme(ColorScheme s) => ThemeData(
          useMaterial3: true,
          colorScheme: s,
          visualDensity: VisualDensity.standard,
          // 큰 글자 설정에서도 버튼이 잘리지 않도록 최소 높이만 정하고 고정 높이는 쓰지 않는다.
          filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(minimumSize: const Size(64, 48))),
          outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(minimumSize: const Size(64, 48))),
          textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(minimumSize: const Size(48, 44))),
          focusColor: s.primary.withOpacity(0.18),
          appBarTheme: AppBarTheme(backgroundColor: s.surface, surfaceTintColor: Colors.transparent, centerTitle: false),
        );
    return AppScope(
      controller: widget.controller,
      shell: widget.shell,
      intake: widget.intake,
      child: MaterialApp(
        title: AppConfig.appName,
        navigatorKey: _navigator,
        debugShowCheckedModeBanner: false,
        theme: theme(scheme),
        darkTheme: theme(dark),
        locale: const Locale('ko', 'KR'),
        supportedLocales: const [Locale('ko', 'KR'), Locale('en', 'US')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: const _Root(),
      ),
    );
  }
}

class _Root extends StatelessWidget {
  const _Root();

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    switch (app.phase) {
      case AppPhase.loading:
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      case AppPhase.onboarding:
        return const OnboardingScreen();
      case AppPhase.revoked:
        return const RevokedScreen();
      case AppPhase.ready:
        return const HomeScreen();
    }
  }
}
