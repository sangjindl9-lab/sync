import 'package:flutter/material.dart';

import '../contract/contract.g.dart';
import '../core/api_client.dart';
import '../core/app_controller.dart';
import '../core/models.dart';
import '../platform/share_intake.dart';
import '../platform/windows_shell.dart';

/// 화면 어디서나 컨트롤러를 꺼내 쓰고, 상태가 바뀌면 다시 그린다.
class AppScope extends InheritedNotifier<AppController> {
  const AppScope({super.key, required AppController controller, required this.shell, required this.intake, required super.child})
      : super(notifier: controller);

  final WindowsShell? shell;
  final ShareIntake intake;

  static AppController of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
  static AppScope scope(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AppScope>()!;
}

String formatBytes(int? bytes) {
  if (bytes == null) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// DB 시각은 UTC, 화면에는 기기 현지 시간으로 보여 준다.
String formatTime(DateTime? time) {
  if (time == null) return '';
  final t = time.toLocal();
  final now = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  final clock = '${t.hour < 12 ? '오전' : '오후'} ${t.hour % 12 == 0 ? 12 : t.hour % 12}:${two(t.minute)}';
  if (t.year == now.year && t.month == now.month && t.day == now.day) return '오늘 $clock';
  if (t.year == now.year) return '${t.month}월 ${t.day}일 $clock';
  return '${t.year}. ${t.month}. ${t.day}. $clock';
}

String formatLastSeen(DateTime? time) {
  if (time == null) return '아직 연결 기록 없음';
  final diff = DateTime.now().difference(time.toLocal());
  if (diff.inMinutes < 3) return '방금 연결됨';
  if (diff.inHours < 1) return '${diff.inMinutes}분 전 연결';
  if (diff.inDays < 1) return '${diff.inHours}시간 전 연결';
  return '${diff.inDays}일 전 연결';
}

IconData iconForForm(FormFactor form) {
  switch (form) {
    case FormFactor.pc:
      return Icons.desktop_windows_outlined;
    case FormFactor.tablet:
      return Icons.tablet_mac_outlined;
    case FormFactor.phone:
      return Icons.smartphone_outlined;
  }
}

String formName(FormFactor form) {
  switch (form) {
    case FormFactor.pc:
      return 'PC';
    case FormFactor.tablet:
      return '태블릿';
    case FormFactor.phone:
      return '휴대폰';
  }
}

IconData iconForKind(ItemKind kind) {
  switch (kind) {
    case ItemKind.photo:
      return Icons.image_outlined;
    case ItemKind.video:
      return Icons.movie_outlined;
    case ItemKind.pdf:
      return Icons.picture_as_pdf_outlined;
    case ItemKind.url:
      return Icons.link;
    case ItemKind.text:
      return Icons.notes;
    case ItemKind.file:
      return Icons.insert_drive_file_outlined;
  }
}

String kindName(ItemKind kind) {
  switch (kind) {
    case ItemKind.photo:
      return '사진';
    case ItemKind.video:
      return '동영상';
    case ItemKind.pdf:
      return 'PDF';
    case ItemKind.url:
      return '링크';
    case ItemKind.text:
      return '텍스트';
    case ItemKind.file:
      return '파일';
  }
}

/// 목록에 보여 줄 항목 제목. 텍스트는 앞부분만.
String itemTitle(LocalItem item) {
  if (item.kind == ItemKind.text) {
    final t = (item.text ?? '').replaceAll('\n', ' ').trim();
    return t.length > 60 ? '${t.substring(0, 60)}…' : (t.isEmpty ? '텍스트' : t);
  }
  if (item.kind == ItemKind.url) return item.title?.isNotEmpty == true ? item.title! : (item.url ?? '링크');
  return item.name ?? '파일';
}

String errorText(Object error) {
  if (error is ApiException) return error.message;
  return '문제가 생겼습니다. 잠시 후 다시 시도해 주세요.';
}

void showMessage(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// 버튼을 누른 뒤 비동기 작업 동안 중복 입력을 막고, 실패하면 이유를 같은 화면에 보여 준다.
Future<T?> runGuarded<T>(BuildContext context, Future<T> Function() action, {String? success}) async {
  try {
    final result = await action();
    if (success != null && context.mounted) showMessage(context, success);
    return result;
  } catch (e) {
    if (context.mounted) showMessage(context, errorText(e));
    return null;
  }
}

Future<bool> confirm(BuildContext context, {required String title, required String body, String ok = '확인', bool danger = false}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('취소')),
        FilledButton(
          style: danger ? FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error) : null,
          onPressed: () => Navigator.pop(context, true),
          child: Text(ok),
        ),
      ],
    ),
  );
  return result ?? false;
}

Future<String?> promptText(BuildContext context, {required String title, String initial = '', String? hint, int maxLength = 40, String ok = '저장'}) {
  final controller = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        maxLength: maxLength,
        decoration: InputDecoration(hintText: hint, border: const OutlineInputBorder()),
        onSubmitted: (v) => Navigator.pop(context, v.trim()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('취소')),
        FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: Text(ok)),
      ],
    ),
  );
}

/// 오류와 다음에 할 수 있는 동작을 한 자리에 보여 주는 카드
class NoticeCard extends StatelessWidget {
  const NoticeCard({super.key, required this.message, this.icon = Icons.info_outline, this.isError = false, this.actions = const []});
  final String message;
  final IconData icon;
  final bool isError;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = isError ? scheme.errorContainer : scheme.secondaryContainer;
    final fg = isError ? scheme.onErrorContainer : scheme.onSecondaryContainer;
    return Semantics(
      liveRegion: isError,
      container: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(icon, color: fg, size: 20),
              const SizedBox(width: 10),
              Expanded(child: Text(message, style: TextStyle(color: fg))),
            ]),
            if (actions.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 4, children: actions),
            ],
          ],
        ),
      ),
    );
  }
}
