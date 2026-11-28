import 'dart:io' as io;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import '../contract/contract.g.dart';
import '../core/link_validation.dart';
import '../core/models.dart';
import 'common.dart';
import 'pdf_sign.dart';
import 'settings.dart';

/// 보내기 직후의 상태 화면
class TransferStatusScreen extends StatelessWidget {
  const TransferStatusScreen({super.key, required this.localTransferId});
  final String localTransferId;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('전송 상태')),
      body: SafeArea(child: TransferDetail(localTransferId: localTransferId)),
    );
  }
}

/// 전송 하나의 상세: 항목별 진행률·상태·오류와 그 자리에서 할 수 있는 동작.
class TransferDetail extends StatelessWidget {
  const TransferDetail({super.key, required this.localTransferId, this.onRemoved});
  final String localTransferId;
  final VoidCallback? onRemoved;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final transfer = app.db.transfer(localTransferId);
    if (transfer == null) return const Center(child: Text('목록에서 지운 전송입니다.'));
    final text = Theme.of(context).textTheme;
    final items = transfer.items;
    final outgoing = transfer.outgoing;

    // 한 항목이라도 실패하면 성공·실패 건수를 나눠 보여 준다.
    final failed = items.where((i) => i.localState == LocalState.failed || i.localState == LocalState.copyFailed).length;
    final done = items.where((i) => describeItem(i, outgoing: outgoing).isDone || (outgoing && i.localState == LocalState.sent)).length;
    final sender = app.device(transfer.peerDeviceId);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(children: [
          Icon(outgoing ? Icons.north_east : Icons.south_west, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Semantics(
              header: true,
              child: Text('${outgoing ? '보낸 곳' : '보낸 기기'}: ${app.deviceLabel(transfer.peerDeviceId)}', style: text.titleMedium),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: '더 보기',
            onSelected: (value) async {
              if (value == 'relay') {
                final ok = await confirm(context,
                    title: '서버 중계본 삭제',
                    body: '서버에 보관 중인 사본만 지웁니다.\n• 이미 기기에 저장한 파일은 그대로 남습니다.\n• 아직 받지 않은 항목은 더 이상 받을 수 없습니다.',
                    ok: '중계본 삭제',
                    danger: true);
                if (ok && context.mounted) await runGuarded(context, () => app.deleteRelayCopy(transfer), success: '서버 중계본을 지웠습니다.');
              } else if (value == 'history') {
                final ok = await confirm(context, title: '목록에서 지우기', body: '이 기기의 목록에서만 지웁니다. 저장한 파일과 서버 중계본은 그대로입니다.', ok: '지우기');
                if (ok) {
                  app.removeFromHistory(transfer);
                  onRemoved?.call();
                }
              }
            },
            itemBuilder: (_) => [
              if (transfer.serverId != null) const PopupMenuItem(value: 'relay', child: Text('서버 중계본 삭제')),
              const PopupMenuItem(value: 'history', child: Text('목록에서 지우기')),
            ],
          ),
        ]),
        Text(formatTime(transfer.createdAt), style: text.bodySmall),
        if (transfer.expiresAt != null && transfer.serverId != null)
          Text(
            transfer.expiresAt!.isBefore(DateTime.now()) ? '서버 보관 기간이 끝났습니다.' : '서버 보관: ${formatTime(transfer.expiresAt)}까지',
            style: text.bodySmall,
          ),
        if (transfer.shortcutId != null) ...[
          const SizedBox(height: 4),
          Text('바로가기: ${_shortcutLabel(app.shortcuts, transfer.shortcutId!)}', style: text.bodySmall),
        ],
        if (transfer.replyTo != null) Text('이전에 받은 전송에 대한 회신입니다.', style: text.bodySmall),
        const SizedBox(height: 8),
        if (failed > 0)
          NoticeCard(isError: true, icon: Icons.error_outline, message: '성공 $done건 · 실패 $failed건. 실패한 항목만 다시 시도할 수 있습니다.')
        else if (outgoing && items.isNotEmpty && items.every((i) => i.localState == LocalState.sent))
          NoticeCard(
            icon: Icons.cloud_done_outlined,
            message: items.every((i) => i.receiptStatus == ReceiptStatus.saved || i.receiptStatus == ReceiptStatus.opened || i.receiptStatus == ReceiptStatus.copied)
                ? '받은 기기에서 모두 확인했습니다.'
                : '서버까지 올라갔습니다. 받는 기기가 켜지면 받아서 저장하고, 저장되면 여기에 "기기에 저장됨"으로 표시됩니다.',
          ),
        if (!app.online) ...[
          const SizedBox(height: 8),
          const NoticeCard(icon: Icons.wifi_off, message: '지금은 서버에 연결되어 있지 않습니다. 대기 중인 항목은 연결되면 이어서 처리합니다.'),
        ],
        const SizedBox(height: 8),
        for (final item in items) _ItemCard(transfer: transfer, item: item, senderActive: sender?.isActive ?? false),
      ],
    );
  }

  static String _shortcutLabel(List<ShortcutInfo> shortcuts, String id) {
    for (final s in shortcuts) {
      if (s.id == id) return s.label;
    }
    return '삭제된 바로가기';
  }
}

class _ItemCard extends StatelessWidget {
  const _ItemCard({required this.transfer, required this.item, required this.senderActive});
  final LocalTransfer transfer;
  final LocalItem item;
  final bool senderActive;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final outgoing = transfer.outgoing;
    final status = describeItem(item, outgoing: outgoing);
    final working = const [LocalState.uploading, LocalState.completing, LocalState.downloading, LocalState.hashing, LocalState.verified].contains(item.localState);
    final waitingRetry = item.nextAttemptAt != null && item.nextAttemptAt!.isAfter(DateTime.now()) && item.localState != LocalState.failed;

    final actions = <Widget>[];
    if (outgoing) {
      if (const [LocalState.queued, LocalState.hashing, LocalState.creating, LocalState.uploading, LocalState.completing].contains(item.localState) && item.isFile) {
        actions.add(TextButton(onPressed: () => app.cancelItem(item.localId), child: const Text('취소')));
      }
      if (item.localState == LocalState.failed || item.localState == LocalState.copyFailed) {
        actions.add(FilledButton.tonal(
          onPressed: () async {
            if (app.retrySend(item.localId)) return;
            // 같은 항목으로는 이어 갈 수 없는 경우: 사용자가 원하면 새 전송으로 다시 보낸다.
            final ok = await confirm(context, title: '다시 보내기', body: '이 항목은 이어서 올릴 수 없습니다. 새 전송으로 다시 보낼까요?', ok: '다시 보내기');
            if (!ok || !context.mounted) return;
            final id = app.resend(transfer, [item]);
            if (id == null) {
              showMessage(context, '원본 파일을 찾을 수 없어 다시 보낼 수 없습니다. 파일을 다시 선택해 주세요.');
            } else {
              await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => TransferStatusScreen(localTransferId: id)));
            }
          },
          child: const Text('다시 시도'),
        ));
      }
    } else {
      actions.addAll(_incomingActions(context));
    }

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(iconForKind(item.kind)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (item.kind == ItemKind.text)
                    SelectableText(item.text ?? '(서버 보관이 끝나 내용을 볼 수 없습니다)', style: text.bodyLarge)
                  else
                    Text(itemTitle(item), style: text.titleSmall),
                  if (item.kind == ItemKind.url && item.url != null) ...[
                    // 실제로 열릴 호스트와 주소를 그대로 보여 준다.
                    Text(checkLink(item.url!).host, style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                    Text(item.url!, style: text.bodySmall, maxLines: 3, overflow: TextOverflow.ellipsis),
                  ],
                  if (item.isFile) Text('${kindName(item.kind)} · ${formatBytes(item.sizeBytes)}', style: text.bodySmall),
                ]),
              ),
            ]),
            const SizedBox(height: 8),
            if (working && item.isFile) ...[
              Semantics(
                label: '${status.label} ${item.progress == null ? '' : '${(item.progress! * 100).round()}퍼센트'}',
                child: LinearProgressIndicator(value: item.localState == LocalState.hashing || item.localState == LocalState.verified ? null : item.progress),
              ),
              const SizedBox(height: 6),
            ],
            Row(children: [
              Icon(status.isError ? Icons.error_outline : (status.isDone ? Icons.check_circle_outline : Icons.schedule),
                  size: 18, color: status.isError ? scheme.error : (status.isDone ? scheme.primary : scheme.onSurfaceVariant)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  waitingRetry ? '${status.label} · 잠시 후 자동으로 다시 시도 (${item.lastErrorMessage ?? ''})' : status.label,
                  style: text.bodyMedium?.copyWith(color: status.isError ? scheme.error : null),
                ),
              ),
            ]),
            if (!outgoing && item.localState == LocalState.saved && item.finalPath != null && io.Platform.isWindows)
              Padding(padding: const EdgeInsets.only(top: 4), child: Text(item.finalPath!, style: text.bodySmall)),
            if (actions.isNotEmpty) ...[const SizedBox(height: 8), Wrap(spacing: 8, runSpacing: 4, children: actions)],
          ],
        ),
      ),
    );
  }

  List<Widget> _incomingActions(BuildContext context) {
    final app = AppScope.of(context);
    final actions = <Widget>[];
    if (item.kind == ItemKind.url && item.url != null) {
      actions.add(FilledButton.icon(
        onPressed: () async {
          final ok = await app.openLink(item);
          if (!ok && context.mounted) showMessage(context, '이 주소는 열 수 없습니다.');
        },
        icon: const Icon(Icons.open_in_browser),
        label: const Text('열기'),
      ));
      return actions;
    }
    if (item.kind == ItemKind.text && item.text != null) {
      actions.add(FilledButton.icon(
        onPressed: () async {
          final ok = await app.copyText(item);
          if (context.mounted) showMessage(context, ok ? '복사했습니다. 원하는 곳에 붙여 넣으세요.' : '복사하지 못했습니다. 텍스트를 길게 눌러 직접 복사해 주세요.');
        },
        icon: const Icon(Icons.copy),
        label: const Text('복사'),
      ));
      if (!io.Platform.isWindows) {
        actions.add(OutlinedButton.icon(onPressed: () => SharePlus.instance.share(ShareParams(text: item.text!)), icon: const Icon(Icons.ios_share), label: const Text('공유')));
      }
      return actions;
    }
    if (!item.isFile) return actions;

    Future<void> pickAndSave() async {
      final folder = await FilePicker.platform.getDirectoryPath(dialogTitle: '저장할 폴더 선택');
      if (folder != null) app.retryReceive(item.localId, folder: folder);
    }

    switch (item.localState) {
      case LocalState.manual:
        // 자동 저장이 꺼져 있을 때: 받은 목록에서 직접 저장한다.
        actions.add(FilledButton.icon(onPressed: pickAndSave, icon: const Icon(Icons.save_alt), label: const Text('폴더를 골라 저장')));
        break;
      case LocalState.failed:
        // 저장 실패: 원인 옆에 다음에 할 수 있는 동작을 둔다.
        if (io.Platform.isWindows) {
          actions.add(OutlinedButton.icon(onPressed: pickAndSave, icon: const Icon(Icons.folder_open), label: const Text('폴더 변경')));
        }
        actions.add(FilledButton.tonal(onPressed: () => app.retryReceive(item.localId), child: const Text('다시 시도')));
        if (io.Platform.isWindows && item.lastErrorCode == 'FOLDER_ACCESS_DENIED') {
          actions.add(TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen())),
            child: const Text('저장 규칙 열기'),
          ));
        }
        break;
      case LocalState.saved:
        final path = item.finalPath;
        if (path == null) break;
        if (item.kind == ItemKind.pdf) {
          actions.add(FilledButton.icon(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PdfSignScreen(transfer: transfer, item: item))),
            icon: const Icon(Icons.draw_outlined),
            label: const Text('열기 · 서명'),
          ));
        }
        if (io.Platform.isWindows) {
          // 받은 파일은 실행하지 않는다. 탐색기에서 위치만 보여 준다.
          actions.add(OutlinedButton.icon(
            onPressed: () => io.Process.run('explorer.exe', ['/select,$path']),
            icon: const Icon(Icons.folder_open),
            label: const Text('폴더에서 보기'),
          ));
        } else {
          actions.add(OutlinedButton.icon(
            onPressed: () => SharePlus.instance.share(ShareParams(files: [XFile(path, name: p.basename(path))])),
            icon: const Icon(Icons.ios_share),
            label: const Text('열기 · 공유'),
          ));
          actions.add(OutlinedButton.icon(
            onPressed: () async {
              // 사용자가 고른 시스템 저장 위치로 내보낸다.
              if ((item.sizeBytes ?? 0) > 200 * 1024 * 1024) {
                showMessage(context, '200MB가 넘는 파일은 "열기 · 공유"로 원하는 앱에 저장해 주세요.');
                return;
              }
              final bytes = await io.File(path).readAsBytes();
              final saved = await FilePicker.platform.saveFile(dialogTitle: '내보낼 위치 선택', fileName: p.basename(path), bytes: bytes);
              if (saved != null && context.mounted) showMessage(context, '내보냈습니다.');
            },
            icon: const Icon(Icons.save_alt),
            label: const Text('내보내기'),
          ));
        }
        break;
      default:
        break;
    }
    return actions;
  }
}
