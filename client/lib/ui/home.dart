import 'dart:io' as io;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';

import '../contract/contract.g.dart';
import '../core/app_controller.dart';
import '../core/models.dart';
import '../platform/windows_shell.dart';
import 'common.dart';
import 'devices.dart';
import 'inbox.dart';
import 'send.dart';
import 'settings.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _dragging = false;

  void _open(Widget screen) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final wide = isWide(context);
    final waiting = app.db.itemsInStates([LocalState.pending, LocalState.manual, LocalState.failed], outgoing: false).where((i) => !(i.actionDone && !i.isFile)).length;

    final actions = ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (!app.online && app.syncError != null) ...[
          NoticeCard(
            icon: Icons.wifi_off,
            message: '${app.syncError}\n보낸 항목은 대기열에 남고, 연결되면 이어서 보냅니다.',
            actions: [TextButton(onPressed: () => app.syncNow(), child: const Text('다시 연결'))],
          ),
          const SizedBox(height: 12),
        ],
        if (app.pendingRequests.isNotEmpty) ...[
          NoticeCard(
            icon: Icons.add_link,
            message: '새 기기가 연결을 요청했습니다 (${app.pendingRequests.length}건). 이름과 확인 숫자를 본 뒤 승인해 주세요.',
            actions: [FilledButton(onPressed: () => _open(const DevicesScreen()), child: const Text('확인하기'))],
          ),
          const SizedBox(height: 12),
        ],
        if (app.isWindows) ...[
          NoticeCard(
            icon: app.autoSave ? Icons.folder_outlined : Icons.create_new_folder_outlined,
            message: app.autoSave
                ? '받은 파일 자동 저장 켜짐\n기본 폴더: ${app.defaultFolder?.folder ?? "미지정"}'
                : 'PC에서 받은 파일을 자동 저장하려면 수신 폴더를 지정하고 자동 저장을 켜세요.',
            actions: [
              TextButton(
                onPressed: () => _open(const SettingsScreen()),
                child: Text(app.autoSave ? '저장 규칙 보기' : '자동 저장 설정'),
              ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        _BigAction(
          icon: Icons.desktop_windows_outlined,
          title: '내 PC로 보내기',
          subtitle: _targetHint(app, FormFactor.pc),
          onTap: () => startSend(context, form: FormFactor.pc),
        ),
        _BigAction(
          icon: Icons.tablet_mac_outlined,
          title: '내 태블릿으로 보내기',
          subtitle: _targetHint(app, FormFactor.tablet),
          onTap: () => startSend(context, form: FormFactor.tablet),
        ),
        if (!wide)
          _BigAction(
            icon: Icons.inbox_outlined,
            title: '받은 항목',
            subtitle: waiting > 0 ? '확인할 항목 $waiting건' : '받은 사진·파일·링크·텍스트',
            badge: waiting,
            onTap: () => _open(const InboxScreen()),
          ),
        const SizedBox(height: 8),
        ListTile(
          leading: const Icon(Icons.devices_other),
          title: const Text('다른 기기로 보내기'),
          subtitle: const Text('휴대폰을 포함해 연결된 기기 중에서 선택'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => startSend(context),
        ),
        ListTile(
          leading: const Icon(Icons.outbox_outlined),
          title: const Text('보낸 항목'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _open(const InboxScreen(initialOutgoing: true)),
        ),
        if (io.Platform.isWindows)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                border: Border.all(color: _dragging ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.outlineVariant, width: _dragging ? 2 : 1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Text('파일을 이 창에 끌어다 놓으면 보낼 기기를 고를 수 있습니다.', textAlign: TextAlign.center),
            ),
          ),
      ],
    );

    Widget body = wide
        ? Row(children: [
            SizedBox(width: 360, child: actions),
            const VerticalDivider(width: 1),
            const Expanded(child: InboxPane()),
          ])
        : actions;

    if (io.Platform.isWindows) {
      body = DropTarget(
        onDragEntered: (_) => setState(() => _dragging = true),
        onDragExited: (_) => setState(() => _dragging = false),
        onDragDone: (details) {
          setState(() => _dragging = false);
          final files = [
            for (final f in details.files)
              if (io.FileSystemEntity.isFileSync(f.path)) OutgoingFile(path: f.path, name: f.name),
          ];
          if (files.isNotEmpty) startSend(context, files: files, pickOnOpen: false);
        },
        child: body,
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('바로이음'),
        actions: [
          IconButton(tooltip: '새로 고침', icon: const Icon(Icons.refresh), onPressed: () => app.syncNow(full: true)),
          IconButton(tooltip: '내 기기', icon: const Icon(Icons.devices), onPressed: () => _open(const DevicesScreen())),
          IconButton(tooltip: '설정', icon: const Icon(Icons.settings_outlined), onPressed: () => _open(const SettingsScreen())),
        ],
      ),
      body: SafeArea(child: body),
    );
  }

  String _targetHint(AppController app, FormFactor form) {
    final list = app.targets(form);
    if (list.isEmpty) return '연결된 ${formName(form)}가 없습니다 · 눌러서 연결';
    if (list.length == 1) return list.first.label;
    return '${list.length}대 중에서 선택';
  }
}

class _BigAction extends StatelessWidget {
  const _BigAction({required this.icon, required this.title, required this.subtitle, required this.onTap, this.badge = 0});
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final int badge;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Semantics(
        button: true,
        label: '$title. $subtitle',
        child: Material(
          color: scheme.primaryContainer,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onTap,
            child: ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Row(children: [
                  Badge(isLabelVisible: badge > 0, label: Text('$badge'), child: Icon(icon, size: 32, color: scheme.onPrimaryContainer)),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(title, style: text.titleLarge?.copyWith(color: scheme.onPrimaryContainer)),
                      const SizedBox(height: 2),
                      Text(subtitle, style: text.bodyMedium?.copyWith(color: scheme.onPrimaryContainer)),
                    ]),
                  ),
                  Icon(Icons.chevron_right, color: scheme.onPrimaryContainer),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
