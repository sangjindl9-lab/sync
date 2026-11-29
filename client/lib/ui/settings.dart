import 'dart:io' as io;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../config.dart';
import '../contract/contract.g.dart';
import '../core/identity.dart';
import '../core/save_rules.dart';
import '../platform/windows_shell.dart';
import 'common.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _loaded = true;
      AppScope.of(context).refreshLimits().catchError((Object _) {});
    }
  }

  /// 폴더를 고르고 승인한다(없으면 만든다). 실패하면 이유를 보여 준다.
  Future<ApprovedFolder?> _pickFolder({String? suggestion, String title = '폴더 선택'}) async {
    final app = AppScope.of(context);
    String? folder;
    if (suggestion != null) {
      final use = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('받은 파일을 저장할 폴더'),
          content: Text('아래 폴더를 만들고 받은 파일을 여기에 저장할까요?\n\n$suggestion'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('취소')),
            OutlinedButton(onPressed: () => Navigator.pop(context, 'other'), child: const Text('다른 폴더 선택')),
            FilledButton(onPressed: () => Navigator.pop(context, 'use'), child: const Text('이 폴더 사용')),
          ],
        ),
      );
      if (use == null) return null;
      if (use == 'use') folder = suggestion;
    }
    folder ??= await FilePicker.platform.getDirectoryPath(dialogTitle: title);
    if (folder == null) return null;
    try {
      return app.approveFolder(folder);
    } on io.FileSystemException {
      if (mounted) showMessage(context, '이 폴더를 만들거나 쓸 수 없습니다. 다른 폴더를 선택해 주세요.');
      return null;
    }
  }

  Future<void> _toggleAutoSave(bool value) async {
    final app = AppScope.of(context);
    if (!value) {
      app.setAutoSave(false);
      return;
    }
    var folder = app.defaultFolder;
    if (folder == null) {
      // 처음 켤 때: 바탕화면 아래 "휴대폰에서 받은 파일"을 제안하고, 확인한 뒤에 만든다.
      final suggestion = await WindowsShell.suggestedReceiveFolder();
      if (!mounted) return;
      folder = await _pickFolder(suggestion: suggestion);
      if (folder == null) return;
    }
    if (!mounted) return;
    app.setAutoSave(true, folder: folder);
    showMessage(context, '자동 저장을 켰습니다. 이 PC에서 바로이음이 실행 중이면 지정 폴더에 저장합니다.');
  }

  Future<void> _changeDefaultFolder() async {
    final app = AppScope.of(context);
    final suggestion = app.defaultFolder == null ? await WindowsShell.suggestedReceiveFolder() : null;
    if (!mounted) return;
    final folder = await _pickFolder(suggestion: suggestion, title: '기본 수신 폴더');
    if (!mounted || folder == null) return;
    app.setDefaultFolder(folder);
    showMessage(context, '기본 수신 폴더를 변경했습니다.');
  }

  Future<void> _addTypeRule() async {
    final app = AppScope.of(context);
    final kind = await showDialog<ItemKind>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('어떤 종류의 파일인가요?'),
        children: [
          for (final k in const [ItemKind.photo, ItemKind.video, ItemKind.pdf, ItemKind.file])
            SimpleDialogOption(onPressed: () => Navigator.pop(context, k), child: Text(kindName(k))),
        ],
      ),
    );
    if (kind == null || !mounted) return;
    final folder = await _pickFolder(title: '${kindName(kind)} 저장 폴더');
    if (folder == null) return;
    app.saveTypeRules([...app.typeRules, TypeRule(id: randomId(8), kind: kind, folder: folder.folder, realPath: folder.realPath)]);
  }

  Future<void> _addShortcut() async {
    final app = AppScope.of(context);
    final label = await promptText(context, title: '바로가기 이름', hint: '예: 영수증 보내기', maxLength: 30, ok: '다음');
    if (label == null || label.isEmpty || !mounted) return;
    final folder = await _pickFolder(title: '"$label" 저장 폴더');
    if (folder == null || !mounted) return;
    await runGuarded(context, () => app.createShortcut(label, folder), success: '바로가기를 만들었습니다. 휴대폰에서 보낼 때 고를 수 있습니다.');
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final shell = AppScope.scope(context).shell;
    final text = Theme.of(context).textTheme;
    final limits = app.limits;
    final rules = app.typeRules;
    final myShortcuts = app.shortcuts.where((s) => s.deviceId == app.selfId).toList();
    final folders = app.shortcutFolders;

    Widget header(String title) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
          child: Semantics(header: true, child: Text(title, style: text.titleMedium?.copyWith(color: Theme.of(context).colorScheme.primary))),
        );

    return Scaffold(
      appBar: AppBar(title: const Text('설정')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            if (app.isWindows) ...[
              header('받은 파일 저장'),
              SwitchListTile(
                title: const Text('받으면 자동 저장'),
                subtitle: Text(app.autoSave ? '규칙에 맞는 폴더로 바로 저장합니다.' : '꺼져 있습니다. 받은 항목에서 폴더를 골라 직접 저장합니다.'),
                value: app.autoSave,
                onChanged: _toggleAutoSave,
              ),
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: const Text('기본 수신 폴더'),
                subtitle: Text(app.defaultFolder?.folder ?? '아직 정하지 않음 (제안: 바탕화면 › 휴대폰에서 받은 파일)'),
                trailing: TextButton(
                  onPressed: app.defaultFolder == null ? () => _toggleAutoSave(true) : _changeDefaultFolder,
                  child: Text(app.defaultFolder == null ? '폴더 지정 후 자동 저장 켜기' : '변경'),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text('저장 순서: ① 보낼 때 고른 바로가기 → ② 종류별 규칙(위에서부터 첫 번째로 켜진 규칙) → ③ 기본 폴더.\n같은 이름의 파일이 있으면 덮어쓰지 않고 "이름 (1)"처럼 구분합니다. 받은 파일을 자동으로 실행하지 않습니다.', style: text.bodySmall),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text('PC에서 바로이음이 실행 중이어야 받습니다. 창을 닫아도 받으려면 아래에서 트레이 실행을 켜세요. PC가 꺼져 있거나 앱을 완전히 종료하면, 보관 기한이 지나지 않은 파일을 다음 실행 때 받습니다.', style: text.bodySmall),
              ),
              header('종류별 규칙'),
              for (var i = 0; i < rules.length; i++)
                ListTile(
                  leading: Icon(iconForKind(rules[i].kind)),
                  title: Text('${kindName(rules[i].kind)} → ${rules[i].folder}'),
                  subtitle: Text(rules[i].enabled ? '${i + 1}번째 규칙' : '꺼짐'),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(
                      tooltip: '위로',
                      icon: const Icon(Icons.arrow_upward),
                      onPressed: i == 0 ? null : () => app.saveTypeRules([...rules]..insert(i - 1, [...rules].removeAt(i))..removeAt(i + 1)),
                    ),
                    Switch(
                      value: rules[i].enabled,
                      onChanged: (v) => app.saveTypeRules([
                        for (var j = 0; j < rules.length; j++)
                          j == i ? TypeRule(id: rules[j].id, kind: rules[j].kind, folder: rules[j].folder, realPath: rules[j].realPath, enabled: v) : rules[j],
                      ]),
                    ),
                    IconButton(tooltip: '규칙 삭제', icon: const Icon(Icons.delete_outline), onPressed: () => app.saveTypeRules([...rules]..removeAt(i))),
                  ]),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Align(alignment: Alignment.centerLeft, child: OutlinedButton.icon(onPressed: _addTypeRule, icon: const Icon(Icons.add), label: const Text('규칙 추가'))),
              ),
              header('바로가기'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text('예: "영수증 보내기". 휴대폰에서 이 바로가기를 골라 보내면 이 PC의 지정 폴더에 저장됩니다. 폴더 위치는 이 PC에만 저장되고, 다른 기기에는 이름만 보입니다.', style: text.bodySmall),
              ),
              for (final s in myShortcuts)
                ListTile(
                  leading: const Icon(Icons.bolt_outlined),
                  title: Text(s.label),
                  subtitle: Text(folders[s.id]?.folder ?? '폴더가 지정되지 않음 — 이 바로가기로 받은 파일은 저장되지 않고 실패로 표시됩니다',
                      style: folders[s.id] == null ? TextStyle(color: Theme.of(context).colorScheme.error) : null),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    TextButton(
                      onPressed: () async {
                        final folder = await _pickFolder(title: '"${s.label}" 저장 폴더');
                        if (folder != null) app.setShortcutFolder(s.id, folder);
                      },
                      child: const Text('폴더'),
                    ),
                    IconButton(
                      tooltip: '바로가기 삭제',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () async {
                        final ok = await confirm(context, title: '바로가기 삭제', body: '"${s.label}" 바로가기를 지웁니다. 폴더와 그 안의 파일은 그대로 둡니다.', ok: '삭제', danger: true);
                        if (ok && context.mounted) await runGuarded(context, () => app.deleteShortcut(s.id));
                      },
                    ),
                  ]),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Align(alignment: Alignment.centerLeft, child: OutlinedButton.icon(onPressed: _addShortcut, icon: const Icon(Icons.add), label: const Text('바로가기 만들기'))),
              ),
              header('텍스트'),
              SwitchListTile(
                title: const Text('받으면 자동 복사'),
                subtitle: const Text('켜면 앱이 실행 중일 때 새로 받은 텍스트를 한 번 복사합니다. 앱은 클립보드를 읽거나 지켜보지 않습니다.'),
                value: app.autoCopy,
                onChanged: app.setAutoCopy,
              ),
              if (shell != null) ...[
                header('실행'),
                SwitchListTile(
                  title: const Text('창을 닫아도 트레이에서 계속 실행'),
                  subtitle: const Text('켜면 창을 닫아도 계속 받습니다. 트레이에서 "완전히 종료"하면 다음 실행 때 밀린 항목을 받습니다.'),
                  value: shell.keepInTray,
                  onChanged: (v) async {
                    await shell.setKeepInTray(v);
                    if (mounted) setState(() {});
                  },
                ),
                SwitchListTile(
                  title: const Text('Windows 로그인 시 시작'),
                  value: shell.launchAtLogin,
                  onChanged: (v) async {
                    await shell.setLaunchAtLogin(v);
                    if (mounted) setState(() {});
                  },
                ),
              ],
            ],
            if (!app.isWindows) ...[
              header('받기'),
              const ListTile(
                leading: Icon(Icons.info_outline),
                title: Text('앱이 열려 있을 때 받습니다'),
                subtitle: Text('휴대폰·태블릿에서는 시스템이 백그라운드 실행을 제한합니다. 앱이 닫혀 있는 동안 온 항목은 "대기"로 남고, 앱을 다시 열면 이어서 받습니다. 받은 파일은 앱 안에 보관되며 원하는 위치로 내보낼 수 있습니다.'),
              ),
            ],
            header('한도와 보관 기간'),
            if (limits == null)
              const ListTile(title: Text('서버에 연결되면 표시됩니다.'))
            else ...[
              ListTile(
                title: const Text('서버 보관 기간'),
                subtitle: Text('받을 수 있게 된 때부터 ${limits['retentionDays']}일. 기간이 지나면 서버 중계본은 지워지고, 이미 기기에 저장한 파일은 남습니다.\n끝내지 못한 업로드는 ${limits['incompleteUploadHours']}시간 뒤 정리됩니다.'),
              ),
              ListTile(
                title: const Text('크기 한도'),
                subtitle: Text('파일 하나 ${formatBytes(limits['maxFileBytes'] as int)}, 한 번에 ${formatBytes(limits['maxTransferBytes'] as int)}·${limits['maxItemsPerTransfer']}개까지'),
              ),
              ListTile(
                title: const Text('중계 저장 공간'),
                subtitle: Text('${formatBytes(limits['groupUsedBytes'] as int)} / ${formatBytes(limits['groupQuotaBytes'] as int)} 사용 중'),
              ),
            ],
            header('정보'),
            ListTile(title: const Text('서버'), subtitle: Text(AppConfig.baseUrl)),
            const ListTile(
              title: Text('보호 범위'),
              subtitle: Text('기기와 서버 사이는 HTTPS로 보호되고 파일은 비공개 저장소에 잠시 보관됩니다. 서버를 거쳐 전달하는 방식이며 종단간 암호화는 제공하지 않습니다.'),
            ),
            ListTile(
              title: const Text('오픈소스 라이선스'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showLicensePage(context: context, applicationName: AppConfig.appName, applicationLegalese: AppConfig.tagline),
            ),
          ],
        ),
      ),
    );
  }
}
