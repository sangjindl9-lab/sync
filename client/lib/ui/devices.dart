import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import 'common.dart';

/// 내 기기: 이름 변경, 최근 연결 상태, 연결 해제, 기기 추가(QR·코드), 연결 요청 승인.
class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key, this.emptyReason});

  /// 보낼 대상이 없어 이 화면으로 왔을 때의 안내
  final String? emptyReason;

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _loaded = true;
      final app = AppScope.of(context);
      unawaited(Future.wait([app.refreshDevices(), app.refreshPendingRequests()]).catchError((Object _) => <void>[]));
    }
  }

  Future<void> _rename(DeviceInfo d) async {
    final name = await promptText(context, title: '기기 이름 변경', initial: d.label);
    if (name == null || name.isEmpty || name == d.label || !mounted) return;
    await runGuarded(context, () => AppScope.of(context).renameDevice(d.id, name), success: '이름을 바꿨습니다.');
  }

  Future<void> _revoke(DeviceInfo d, bool isSelf, int activeCount) async {
    final last = isSelf && activeCount == 1;
    final ok = await confirm(
      context,
      title: isSelf ? '이 기기의 연결 해제' : '"${d.label}" 연결 해제',
      body: [
        isSelf ? '이 기기는 더 이상 보내거나 받을 수 없게 됩니다.' : '이 기기는 즉시 접근이 막히고 다시 로그인할 수 없습니다.',
        '이미 기기에 저장한 파일은 지워지지 않습니다.',
        if (last) '\n주의: 이 기기가 마지막 기기입니다. 해제하면 이 그룹은 되살릴 수 없고 서버에 남은 중계 파일도 받을 수 없습니다.',
      ].join('\n'),
      ok: '연결 해제',
      danger: true,
    );
    if (!ok || !mounted) return;
    await runGuarded(context, () => AppScope.of(context).revokeDevice(d.id), success: isSelf ? null : '연결을 해제했습니다.');
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final text = Theme.of(context).textTheme;
    final active = app.devices.where((d) => d.isActive).toList();
    final revoked = app.devices.where((d) => !d.isActive).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('내 기기')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const InviteScreen())),
        icon: const Icon(Icons.add),
        label: const Text('기기 추가'),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
          children: [
            if (widget.emptyReason != null) ...[
              NoticeCard(
                message: '${widget.emptyReason}\n아래 [기기 추가]로 QR이나 코드를 만든 뒤, 연결할 기기의 바로이음에서 [기기 연결하기]를 눌러 주세요.',
                icon: Icons.info_outline,
              ),
              const SizedBox(height: 12),
            ],
            for (final r in app.pendingRequests)
              Card(
                color: Theme.of(context).colorScheme.tertiaryContainer,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('연결 요청', style: text.labelLarge),
                    const SizedBox(height: 4),
                    Row(children: [
                      Icon(iconForForm(r.formFactor)),
                      const SizedBox(width: 8),
                      Expanded(child: Text(r.label, style: text.titleLarge)),
                    ]),
                    const SizedBox(height: 8),
                    Semantics(
                      label: '확인 숫자 ${r.confirmCode.split('').join(' ')}',
                      child: ExcludeSemantics(child: Text('확인 숫자  ${r.confirmCode.substring(0, 3)} ${r.confirmCode.substring(3)}', style: text.headlineSmall)),
                    ),
                    const SizedBox(height: 4),
                    const Text('새 기기 화면의 숫자와 같고, 직접 연결하려던 기기가 맞을 때만 승인하세요.'),
                    const SizedBox(height: 12),
                    Wrap(spacing: 8, children: [
                      FilledButton(onPressed: () => runGuarded(context, () => app.approveRequest(r.id), success: '"${r.label}"을(를) 연결했습니다.'), child: const Text('승인')),
                      OutlinedButton(onPressed: () => runGuarded(context, () => app.rejectRequest(r.id)), child: const Text('거절')),
                    ]),
                  ]),
                ),
              ),
            for (final d in active)
              Card(
                child: ListTile(
                  leading: Icon(iconForForm(d.formFactor)),
                  title: Text(d.id == app.selfId ? '${d.label} (이 기기)' : d.label),
                  subtitle: Text('${formName(d.formFactor)} · ${d.id == app.selfId ? '사용 중' : formatLastSeen(d.lastSeenAt)}'),
                  trailing: PopupMenuButton<String>(
                    tooltip: '${d.label} 관리',
                    onSelected: (v) => v == 'rename' ? _rename(d) : _revoke(d, d.id == app.selfId, active.length),
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'rename', child: Text('이름 변경')),
                      PopupMenuItem(value: 'revoke', child: Text('연결 해제')),
                    ],
                  ),
                ),
              ),
            if (revoked.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text('연결 해제한 기기', style: text.titleSmall),
              for (final d in revoked)
                ListTile(
                  leading: Icon(iconForForm(d.formFactor), color: Theme.of(context).disabledColor),
                  title: Text(d.label),
                  subtitle: Text('${formatTime(d.revokedAt)} 해제됨 · 접근 차단'),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 기기 추가: 5분 동안 한 번만 쓸 수 있는 QR과 8자 코드를 보여 준다.
class InviteScreen extends StatefulWidget {
  const InviteScreen({super.key});

  @override
  State<InviteScreen> createState() => _InviteScreenState();
}

class _InviteScreenState extends State<InviteScreen> {
  InviteInfo? _invite;
  String? _error;
  Timer? _tick;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _create();
      // 남은 시간 표시와 들어온 요청 확인
      _tick = Timer.periodic(const Duration(seconds: 2), (_) {
        if (!mounted) return;
        setState(() {});
        unawaited(AppScope.of(context).refreshPendingRequests().catchError((Object _) {}));
      });
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _create() async {
    setState(() {
      _error = null;
      _invite = null;
    });
    try {
      final invite = await AppScope.of(context).createInvite();
      if (mounted) setState(() => _invite = invite);
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final text = Theme.of(context).textTheme;
    final invite = _invite;
    final remaining = invite?.expiresAt.difference(DateTime.now());
    final expired = remaining != null && remaining.isNegative;
    return Scaffold(
      appBar: AppBar(title: const Text('기기 추가')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text('연결할 기기에서 바로이음을 열고 [기기 연결하기]를 누른 뒤, 아래 QR을 비추거나 코드를 입력하세요.', style: text.bodyLarge),
            const SizedBox(height: 16),
            if (_error != null)
              NoticeCard(message: _error!, isError: true, icon: Icons.error_outline, actions: [TextButton(onPressed: _create, child: const Text('다시 시도'))])
            else if (invite == null)
              const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
            else if (expired)
              NoticeCard(message: '코드가 만료되었습니다.', icon: Icons.timer_off_outlined, actions: [FilledButton(onPressed: _create, child: const Text('새 코드 만들기'))])
            else ...[
              Center(
                child: Semantics(
                  label: '연결용 QR 코드',
                  image: true,
                  child: Container(
                    color: Colors.white,
                    padding: const EdgeInsets.all(12),
                    child: QrImageView(data: invite.qrPayload, size: 220, backgroundColor: Colors.white),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Center(
                child: Semantics(
                  label: '연결 코드 ${invite.manualCode.split('').join(' ')}',
                  child: ExcludeSemantics(
                    child: SelectableText('${invite.manualCode.substring(0, 4)} ${invite.manualCode.substring(4)}', style: text.displaySmall?.copyWith(letterSpacing: 4)),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Center(child: Text('남은 시간 ${remaining!.inMinutes}분 ${remaining.inSeconds % 60}초 · 한 번만 사용할 수 있습니다', style: text.bodyMedium)),
              const SizedBox(height: 8),
              Center(child: TextButton(onPressed: _create, child: const Text('새 코드 만들기'))),
            ],
            const SizedBox(height: 16),
            for (final r in app.pendingRequests)
              Card(
                color: Theme.of(context).colorScheme.tertiaryContainer,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('"${r.label}" (${formName(r.formFactor)})이(가) 연결을 요청했습니다', style: text.titleMedium),
                    const SizedBox(height: 8),
                    Text('확인 숫자  ${r.confirmCode.substring(0, 3)} ${r.confirmCode.substring(3)}', style: text.headlineSmall),
                    const SizedBox(height: 4),
                    const Text('새 기기 화면의 숫자와 같을 때만 승인하세요.'),
                    const SizedBox(height: 12),
                    Wrap(spacing: 8, children: [
                      FilledButton(
                        onPressed: () async {
                          final ok = await runGuarded(context, () async {
                            await app.approveRequest(r.id);
                            return true;
                          }, success: '"${r.label}"을(를) 연결했습니다.');
                          if (ok == true && context.mounted) Navigator.of(context).pop();
                        },
                        child: const Text('승인'),
                      ),
                      OutlinedButton(onPressed: () => runGuarded(context, () => app.rejectRequest(r.id)), child: const Text('거절')),
                    ]),
                  ]),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
