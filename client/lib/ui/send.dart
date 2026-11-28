import 'dart:convert';
import 'dart:io' as io;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../contract/contract.g.dart';
import '../core/app_controller.dart';
import '../core/link_validation.dart';
import '../core/models.dart';
import '../platform/share_intake.dart';
import 'common.dart';
import 'devices.dart';
import 'transfer_detail.dart';

/// 홈의 "내 PC로 보내기" 등에서 부른다.
/// 대상이 0대면 연결 화면, 1대면 바로 보낼 항목 선택, 2대 이상이면 대상 선택 후 진행.
Future<void> startSend(BuildContext context, {FormFactor? form, List<OutgoingFile> files = const [], bool pickOnOpen = true}) async {
  final app = AppScope.of(context);
  final candidates = form == null ? app.otherDevices : app.targets(form);
  if (candidates.isEmpty) {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => DevicesScreen(emptyReason: form == null ? '보낼 수 있는 다른 기기가 아직 없습니다.' : '연결된 ${formName(form)}가 아직 없습니다. 먼저 연결해 주세요.'),
    ));
    return;
  }
  DeviceInfo? target;
  if (candidates.length == 1) {
    target = candidates.first;
  } else {
    target = await showTargetPicker(context, candidates, preselected: app.lastTarget(form));
  }
  if (target == null || !context.mounted) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SendScreen(target: target, initialFiles: files, pickOnOpen: pickOnOpen && files.isEmpty)));
}

Future<DeviceInfo?> showTargetPicker(BuildContext context, List<DeviceInfo> candidates, {String? preselected}) {
  return showModalBottomSheet<DeviceInfo>(
    context: context,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Semantics(header: true, child: Text('어느 기기로 보낼까요?', style: Theme.of(context).textTheme.titleLarge)),
          ),
          for (final d in candidates)
            ListTile(
              leading: Icon(iconForForm(d.formFactor)),
              title: Text(d.label),
              subtitle: Text('${formName(d.formFactor)} · ${formatLastSeen(d.lastSeenAt)}'),
              trailing: d.id == preselected ? const Chip(label: Text('최근')) : null,
              onTap: () => Navigator.pop(context, d),
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
}

class _Draft {
  _Draft.file(OutgoingFile this.file)
      : text = null,
        url = null;
  _Draft.text(String this.text)
      : file = null,
        url = null;
  _Draft.link(String this.url)
      : file = null,
        text = null;
  final OutgoingFile? file;
  final String? text;
  final String? url;
}

/// 보낼 항목과 대상·바로가기를 정하는 화면. 공유 메뉴로 들어온 항목도 여기서 보낸다.
class SendScreen extends StatefulWidget {
  const SendScreen({super.key, this.target, this.shared, this.initialFiles = const [], this.pickOnOpen = false, this.replyToServerTransferId});
  final DeviceInfo? target;
  final SharedBatch? shared;
  final List<OutgoingFile> initialFiles;
  final bool pickOnOpen;
  final String? replyToServerTransferId;

  @override
  State<SendScreen> createState() => _SendScreenState();
}

class _SendScreenState extends State<SendScreen> {
  final List<_Draft> _drafts = [];
  DeviceInfo? _target;
  String? _shortcutId;
  bool _sending = false;
  bool _dragging = false;
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    final app = AppScope.of(context);
    _target = widget.target;
    if (_target == null) {
      // 마지막으로 보낸 대상을 기억해 미리 골라 둔다.
      final last = app.lastTarget();
      final others = app.otherDevices;
      for (final d in others) {
        if (d.id == last) _target = d;
      }
      _target ??= others.length == 1 ? others.first : null;
    }
    _restoreShortcut();
    for (final f in widget.initialFiles) {
      _drafts.add(_Draft.file(f));
    }
    final shared = widget.shared;
    if (shared != null) {
      for (final f in shared.files) {
        _drafts.add(_Draft.file(f));
      }
      for (final t in shared.texts) {
        final link = singleLinkIn(t);
        _drafts.add(link != null ? _Draft.link(link) : _Draft.text(t));
      }
    }
    if (widget.pickOnOpen) WidgetsBinding.instance.addPostFrameCallback((_) => _pickFiles());
  }

  void _restoreShortcut() {
    final app = AppScope.of(context);
    final target = _target;
    _shortcutId = null;
    if (target == null) return;
    final saved = app.db.getValue('last_shortcut_${target.id}');
    if (saved != null && app.shortcuts.any((s) => s.id == saved && s.deviceId == target.id)) _shortcutId = saved;
  }

  Future<void> _pickFiles() async {
    final result = await FilePicker.platform.pickFiles(allowMultiple: true, withData: false);
    if (result == null || !mounted) return;
    setState(() {
      for (final f in result.files) {
        if (f.path != null) _drafts.add(_Draft.file(OutgoingFile(path: f.path!, name: f.name)));
      }
    });
  }

  Future<void> _addText() async {
    final text = await _longTextDialog(context);
    if (text == null || text.trim().isEmpty || !mounted) return;
    if (utf8.encode(text).length > 64 * 1024) {
      showMessage(context, '텍스트가 너무 깁니다(64KB까지).');
      return;
    }
    setState(() => _drafts.add(_Draft.text(text)));
  }

  Future<void> _addLink() async {
    final input = await promptText(context, title: '링크 보내기', hint: 'https://', maxLength: maxLinkLength, ok: '추가');
    if (input == null || input.isEmpty || !mounted) return;
    final check = checkLink(input);
    if (!check.isValid) {
      showMessage(context, check.error!);
      return;
    }
    setState(() => _drafts.add(_Draft.link(input.trim())));
  }

  Future<void> _chooseTarget() async {
    final app = AppScope.of(context);
    final picked = await showTargetPicker(context, app.otherDevices, preselected: app.lastTarget());
    if (picked == null) return;
    setState(() {
      _target = picked;
      _restoreShortcut();
    });
  }

  Future<void> _send() async {
    final app = AppScope.of(context);
    final target = _target;
    if (target == null) {
      showMessage(context, '보낼 기기를 선택해 주세요.');
      return;
    }
    final sendable = _drafts.where((d) => d.file?.copyError == null).toList();
    if (sendable.isEmpty) {
      showMessage(context, '보낼 항목을 추가해 주세요.');
      return;
    }
    if (_drafts.length > 100) {
      showMessage(context, '한 번에 100개까지 보낼 수 있습니다.');
      return;
    }
    setState(() => _sending = true);
    try {
      var files = [for (final d in _drafts) if (d.file != null) d.file!];
      // 모바일: 선택·공유한 파일을 앱이 관리하는 임시 공간으로 옮겨 둔다(원본 접근 권한이 사라져도 보낼 수 있게).
      if (!io.Platform.isWindows) files = await app.stageFiles(files);
      final id = app.enqueueTransfer(
        targetDeviceId: target.id,
        files: files,
        texts: [for (final d in _drafts) if (d.text != null) d.text!],
        links: [for (final d in _drafts) if (d.url != null) (url: d.url!, title: null)],
        shortcutId: _shortcutId,
        replyToServerTransferId: widget.replyToServerTransferId,
      );
      if (!mounted) return;
      await Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => TransferStatusScreen(localTransferId: id)));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final target = _target;
    final shortcuts = target == null ? const <ShortcutInfo>[] : app.shortcuts.where((s) => s.deviceId == target.id).toList();
    final failed = _drafts.where((d) => d.file?.copyError != null).toList();
    final text = Theme.of(context).textTheme;

    Widget body = ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: ListTile(
            leading: Icon(target == null ? Icons.devices_other : iconForForm(target.formFactor)),
            title: Text(target?.label ?? '보낼 기기 선택'),
            subtitle: Text(target == null ? '받을 기기를 골라 주세요' : '${formName(target.formFactor)} · ${formatLastSeen(target.lastSeenAt)}'),
            trailing: app.otherDevices.length > 1 ? TextButton(onPressed: _chooseTarget, child: const Text('변경')) : null,
          ),
        ),
        if (shortcuts.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text('바로가기', style: text.titleSmall),
          const SizedBox(height: 4),
          Wrap(spacing: 8, runSpacing: 4, children: [
            ChoiceChip(label: const Text('사용 안 함'), selected: _shortcutId == null, onSelected: (_) => setState(() => _shortcutId = null)),
            for (final s in shortcuts)
              ChoiceChip(label: Text(s.label), selected: _shortcutId == s.id, onSelected: (_) => setState(() => _shortcutId = s.id)),
          ]),
          Text('바로가기를 고르면 받는 PC가 그 바로가기에 지정해 둔 폴더로 저장합니다.', style: text.bodySmall),
        ],
        const SizedBox(height: 16),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.tonalIcon(onPressed: _pickFiles, icon: const Icon(Icons.attach_file), label: const Text('사진·파일 선택')),
          OutlinedButton.icon(onPressed: _addText, icon: const Icon(Icons.notes), label: const Text('텍스트')),
          OutlinedButton.icon(onPressed: _addLink, icon: const Icon(Icons.link), label: const Text('링크')),
        ]),
        if (io.Platform.isWindows) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              border: Border.all(color: _dragging ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.outlineVariant, width: _dragging ? 2 : 1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Center(child: Text('여기로 파일을 끌어다 놓아도 됩니다')),
          ),
        ],
        const SizedBox(height: 16),
        if (failed.isNotEmpty) ...[
          NoticeCard(
            isError: true,
            icon: Icons.error_outline,
            message: '복사하지 못해 보낼 수 없는 항목 ${failed.length}건:\n${failed.map((d) => '• ${d.file!.name} — ${d.file!.copyError}').join('\n')}',
            actions: [TextButton(onPressed: () => setState(() => _drafts.removeWhere((d) => d.file?.copyError != null)), child: const Text('목록에서 빼기'))],
          ),
          const SizedBox(height: 12),
        ],
        if (_drafts.isEmpty)
          Padding(padding: const EdgeInsets.symmetric(vertical: 32), child: Center(child: Text('보낼 항목을 추가해 주세요.', style: text.bodyLarge)))
        else
          for (final d in _drafts)
            ListTile(
              leading: Icon(d.file != null ? iconForKind(kindForFile(d.file!.name, d.file!.mediaType)) : (d.url != null ? Icons.link : Icons.notes)),
              title: Text(d.file?.name ?? d.url ?? d.text!.replaceAll('\n', ' '), maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: d.url != null ? Text(checkLink(d.url!).host) : (d.file?.copyError != null ? Text(d.file!.copyError!, style: TextStyle(color: Theme.of(context).colorScheme.error)) : null),
              trailing: IconButton(tooltip: '이 항목 빼기', icon: const Icon(Icons.close), onPressed: () => setState(() => _drafts.remove(d))),
            ),
      ],
    );

    if (io.Platform.isWindows) {
      body = DropTarget(
        onDragEntered: (_) => setState(() => _dragging = true),
        onDragExited: (_) => setState(() => _dragging = false),
        onDragDone: (details) => setState(() {
          _dragging = false;
          for (final f in details.files) {
            if (io.FileSystemEntity.isFileSync(f.path)) _drafts.add(_Draft.file(OutgoingFile(path: f.path, name: f.name)));
          }
        }),
        child: body,
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(widget.shared != null ? '공유한 항목 보내기' : (target == null ? '보내기' : '${target.label}(으)로 보내기'))),
      body: SafeArea(child: body),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.all(16),
        child: FilledButton.icon(
          onPressed: _sending ? null : _send,
          icon: _sending ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.send),
          label: Text(_drafts.isEmpty ? '보내기' : '${_drafts.where((d) => d.file?.copyError == null).length}개 보내기'),
        ),
      ),
    );
  }
}

Future<String?> _longTextDialog(BuildContext context) {
  final controller = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('텍스트 보내기'),
      content: SizedBox(
        width: 480,
        child: TextField(
          controller: controller,
          autofocus: true,
          minLines: 4,
          maxLines: 10,
          decoration: const InputDecoration(hintText: '주소, 메모 등 보낼 내용을 적으세요', border: OutlineInputBorder()),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('취소')),
        FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: const Text('추가')),
      ],
    ),
  );
}
