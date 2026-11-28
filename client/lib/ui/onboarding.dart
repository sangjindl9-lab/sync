import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../config.dart';
import '../contract/contract.g.dart';
import '../core/api_client.dart';
import '../core/app_controller.dart';
import 'common.dart';

class DetectedDevice {
  DetectedDevice(this.platform, this.form, this.defaultLabel);
  final DevicePlatform platform;
  final FormFactor form;
  final String defaultLabel;
}

DetectedDevice detectDevice(BuildContext context) {
  if (io.Platform.isWindows) {
    final host = io.Platform.localHostname;
    return DetectedDevice(DevicePlatform.windows, FormFactor.pc, host.isEmpty ? '내 PC' : host);
  }
  final tablet = MediaQuery.sizeOf(context).shortestSide >= 600;
  if (io.Platform.isIOS) {
    return DetectedDevice(tablet ? DevicePlatform.ipados : DevicePlatform.ios, tablet ? FormFactor.tablet : FormFactor.phone, tablet ? '내 아이패드' : '내 아이폰');
  }
  return DetectedDevice(DevicePlatform.android, tablet ? FormFactor.tablet : FormFactor.phone, tablet ? '내 태블릿' : '내 휴대폰');
}

/// 최초 실행: "이 기기로 시작" 또는 "기기 연결하기". 별도의 ID·비밀번호 가입은 없다.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _label = TextEditingController();
  bool _busy = false;
  String? _error;
  bool _checkedSaved = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_label.text.isEmpty) _label.text = detectDevice(context).defaultLabel;
    if (!_checkedSaved) {
      _checkedSaved = true;
      // 승인 대기 중에 앱이 꺼졌다면 그 화면으로 돌아간다.
      AppScope.of(context).savedPairingAttempt().then((attempt) {
        if (attempt != null && mounted) {
          Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => WaitingApprovalScreen(attempt: attempt)));
        }
      });
    }
  }

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  String? _validName() {
    final name = _label.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '다른 기기에서 알아볼 수 있게 이 기기의 이름을 적어 주세요.');
      return null;
    }
    return name;
  }

  Future<void> _start() async {
    final name = _validName();
    if (name == null) return;
    final d = detectDevice(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await AppScope.of(context).startWithThisDevice(label: name, platform: d.platform, form: d.form);
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _join() {
    final name = _validName();
    if (name == null) return;
    setState(() => _error = null);
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => JoinScreen(label: name)));
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(Icons.swap_horizontal_circle_outlined, size: 56, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(height: 16),
                  Semantics(header: true, child: Text(AppConfig.appName, style: text.headlineMedium, textAlign: TextAlign.center)),
                  const SizedBox(height: 8),
                  Text(AppConfig.tagline, style: text.bodyLarge, textAlign: TextAlign.center),
                  const SizedBox(height: 32),
                  TextField(
                    controller: _label,
                    maxLength: 40,
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(labelText: '이 기기의 이름', helperText: '다른 기기의 목록에 이 이름으로 보입니다.', border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 16),
                  if (_error != null) ...[NoticeCard(message: _error!, isError: true, icon: Icons.error_outline), const SizedBox(height: 16)],
                  FilledButton.icon(
                    onPressed: _busy ? null : _start,
                    icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.play_arrow),
                    label: const Text('이 기기로 시작'),
                  ),
                  const SizedBox(height: 4),
                  Text('처음 쓰는 기기라면 여기서 내 기기 그룹을 만듭니다.', style: text.bodySmall, textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  OutlinedButton.icon(onPressed: _busy ? null : _join, icon: const Icon(Icons.qr_code_scanner), label: const Text('기기 연결하기')),
                  const SizedBox(height: 4),
                  Text('이미 바로이음을 쓰는 기기가 있다면 그 기기의 QR이나 코드로 연결합니다.', style: text.bodySmall, textAlign: TextAlign.center),
                  const SizedBox(height: 24),
                  const _RecoveryInfo(),
                  if (AppConfig.isInsecure) ...[
                    const SizedBox(height: 12),
                    NoticeCard(message: '개발용 서버 주소(${AppConfig.baseUrl})로 빌드된 앱입니다. 실제 사용에는 HTTPS 주소로 빌드해 주세요.', icon: Icons.lock_open),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 기기를 잃어버렸을 때 무엇이 남고 무엇을 되찾을 수 없는지 안내한다.
class _RecoveryInfo extends StatelessWidget {
  const _RecoveryInfo();

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: ExpansionTile(
        leading: const Icon(Icons.shield_outlined),
        title: const Text('시작하기 전에 알아 둘 것'),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: const [
          Text('• 계정이나 비밀번호가 없습니다. 연결된 기기 자체가 열쇠입니다.'),
          SizedBox(height: 6),
          Text('• 기기가 하나라도 남아 있으면 그 기기에서 새 기기를 연결하고, 잃어버린 기기는 "연결 해제"로 막을 수 있습니다.'),
          SizedBox(height: 6),
          Text('• 연결된 기기를 모두 잃으면 그 그룹은 되살릴 수 없습니다. 새로 시작해야 하고, 서버에 남아 있던 중계 파일은 받을 수 없습니다.'),
          SizedBox(height: 6),
          Text('• 이미 기기에 저장한 파일은 어떤 경우에도 그 기기에 그대로 남습니다.'),
          SizedBox(height: 6),
          Text('• 파일은 서버를 거쳐 전달되며 보관 기간(기본 7일)이 지나면 서버에서 지워집니다. 전송 구간은 암호화되지만 종단간 암호화는 아닙니다.'),
        ],
      ),
    );
  }
}

/// 기존 기기의 QR 또는 8자 코드로 연결을 요청한다.
class JoinScreen extends StatefulWidget {
  const JoinScreen({super.key, required this.label});
  final String label;

  @override
  State<JoinScreen> createState() => _JoinScreenState();
}

class _JoinScreenState extends State<JoinScreen> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;
  bool _scanned = false;

  bool get _canScan => io.Platform.isAndroid || io.Platform.isIOS;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit({String? secret, String? code}) async {
    if (_busy) return;
    final d = detectDevice(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final attempt = await AppScope.of(context).requestPairing(secret: secret, code: code, label: widget.label, platform: d.platform, form: d.form);
      if (!mounted) return;
      await Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => WaitingApprovalScreen(attempt: attempt)));
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _scanned = false;
        _error = e.retryAfter != null ? '${e.message} (${e.retryAfter!.inSeconds}초 뒤 다시 시도할 수 있습니다)' : e.message;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _onDetect(BarcodeCapture capture) {
    if (_scanned || _busy) return;
    for (final barcode in capture.barcodes) {
      final uri = Uri.tryParse(barcode.rawValue ?? '');
      final secret = uri?.queryParameters['s'];
      if (uri != null && uri.scheme == 'baroieum' && uri.host == 'pair' && secret != null) {
        _scanned = true;
        _submit(secret: secret);
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('기기 연결하기')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text('이미 연결된 기기에서 [내 기기 → 기기 추가]를 열면 QR과 8자 코드가 보입니다. 코드는 5분 동안 한 번만 쓸 수 있습니다.', style: text.bodyMedium),
            const SizedBox(height: 16),
            if (_error != null) ...[
              NoticeCard(
                message: _error!,
                isError: true,
                icon: Icons.error_outline,
                actions: [TextButton(onPressed: () => setState(() => _error = null), child: const Text('다시 시도'))],
              ),
              const SizedBox(height: 16),
            ],
            if (_canScan) ...[
              Semantics(
                label: 'QR 코드 스캔 화면. 다른 기기에 보이는 QR을 비춰 주세요.',
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: AspectRatio(aspectRatio: 1, child: _busy ? const ColoredBox(color: Colors.black12, child: Center(child: CircularProgressIndicator())) : MobileScanner(onDetect: _onDetect)),
                ),
              ),
              const SizedBox(height: 20),
              Text('카메라를 쓸 수 없다면 코드를 직접 입력하세요.', style: text.bodyMedium),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _code,
              autofocus: !_canScan,
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9\- ]')), LengthLimitingTextInputFormatter(12)],
              style: text.headlineSmall?.copyWith(letterSpacing: 4),
              decoration: const InputDecoration(labelText: '연결 코드 8자', hintText: 'ABCD2345', border: OutlineInputBorder()),
              onSubmitted: (v) => _submit(code: v.trim()),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _busy
                  ? null
                  : () {
                      final code = _code.text.trim();
                      if (code.replaceAll(RegExp(r'[\s-]'), '').length < 8) {
                        setState(() => _error = '코드 8자를 모두 입력해 주세요.');
                      } else {
                        _submit(code: code);
                      }
                    },
              child: const Text('연결 요청'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 요청을 보낸 뒤: 확인 숫자를 보여 주고 기존 기기의 승인을 기다린다.
class WaitingApprovalScreen extends StatefulWidget {
  const WaitingApprovalScreen({super.key, required this.attempt});
  final PairingAttempt attempt;

  @override
  State<WaitingApprovalScreen> createState() => _WaitingApprovalScreenState();
}

class _WaitingApprovalScreenState extends State<WaitingApprovalScreen> {
  Timer? _timer;
  PairingStatus _status = PairingStatus.pending;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _poll() async {
    if (_status != PairingStatus.pending) return;
    final app = AppScope.of(context);
    if (widget.attempt.expiresAt.isBefore(DateTime.now())) {
      _timer?.cancel();
      await app.cancelPairingAttempt();
      if (mounted) setState(() => _status = PairingStatus.expired);
      return;
    }
    try {
      final status = await app.checkPairing(widget.attempt);
      if (!mounted) return;
      if (status == PairingStatus.approved) {
        _timer?.cancel();
        Navigator.of(context).popUntil((r) => r.isFirst);
        return;
      }
      setState(() {
        _status = status;
        _notice = null;
      });
      if (status != PairingStatus.pending) _timer?.cancel();
    } on ApiException catch (e) {
      if (mounted) setState(() => _notice = e.isNetwork ? '서버에 연결할 수 없습니다. 연결되면 계속 확인합니다.' : e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final code = widget.attempt.confirmCode;
    final failed = _status == PairingStatus.rejected || _status == PairingStatus.expired;
    return PopScope(
      canPop: failed,
      child: Scaffold(
        appBar: AppBar(title: const Text('승인을 기다리는 중'), automaticallyImplyLeading: failed),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              if (!failed) ...[
                Text('기존 기기 화면에 이 기기의 이름과 아래 숫자가 보입니다. 숫자가 같은지 확인한 뒤 승인해 주세요.', style: text.bodyLarge),
                const SizedBox(height: 24),
                Semantics(
                  label: '확인 숫자 ${code.split('').join(' ')}',
                  child: ExcludeSemantics(
                    child: Center(child: Text('${code.substring(0, 3)} ${code.substring(3)}', style: text.displayMedium?.copyWith(letterSpacing: 6, fontFeatures: const [FontFeature.tabularFigures()]))),
                  ),
                ),
                const SizedBox(height: 24),
                const Center(child: CircularProgressIndicator()),
                const SizedBox(height: 16),
                if (_notice != null) NoticeCard(message: _notice!, icon: Icons.wifi_off),
                const SizedBox(height: 16),
                OutlinedButton(
                  onPressed: () async {
                    _timer?.cancel();
                    await AppScope.of(context).cancelPairingAttempt();
                    if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
                  },
                  child: const Text('요청 취소'),
                ),
              ] else
                NoticeCard(
                  isError: true,
                  icon: Icons.error_outline,
                  message: _status == PairingStatus.rejected
                      ? '기존 기기에서 요청을 거절했거나, 같은 코드로 다른 기기가 먼저 연결되었습니다.'
                      : '연결 코드가 만료되었습니다. 기존 기기에서 새 QR이나 코드를 만들어 주세요.',
                  actions: [FilledButton(onPressed: () => Navigator.of(context).popUntil((r) => r.isFirst), child: const Text('처음으로'))],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 다른 기기에서 이 기기의 연결을 해제한 경우
class RevokedScreen extends StatelessWidget {
  const RevokedScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Icon(Icons.link_off, size: 48),
                  const SizedBox(height: 16),
                  Text('이 기기의 연결이 해제되었습니다', style: Theme.of(context).textTheme.headlineSmall, textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  const Text('다른 기기에서 이 기기의 연결을 해제했습니다. 더 이상 보내거나 받을 수 없습니다.\n이미 이 기기에 저장한 파일은 그대로 남아 있습니다.', textAlign: TextAlign.center),
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: () => AppScope.of(context).resetLocal(),
                    child: const Text('다시 연결하거나 새로 시작'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
