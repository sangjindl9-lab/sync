import 'package:flutter/material.dart';

import '../contract/contract.g.dart';
import '../core/models.dart';
import 'common.dart';
import 'transfer_detail.dart';

enum _Filter { all, photo, file, link, text }

class InboxScreen extends StatelessWidget {
  const InboxScreen({super.key, this.initialOutgoing = false});
  final bool initialOutgoing;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(initialOutgoing ? '보낸 항목' : '받은 항목')),
      body: SafeArea(child: InboxPane(initialOutgoing: initialOutgoing)),
    );
  }
}

class _Row {
  _Row(this.transfer, this.item);
  final LocalTransfer transfer;
  final LocalItem item;
}

/// 받은(또는 보낸) 항목 목록. 최신순이며 사진·파일·링크·텍스트로 거를 수 있다.
/// 넓은 화면(태블릿·Windows)에서는 목록과 상세를 나란히 보여 준다.
class InboxPane extends StatefulWidget {
  const InboxPane({super.key, this.initialOutgoing = false});
  final bool initialOutgoing;

  @override
  State<InboxPane> createState() => _InboxPaneState();
}

class _InboxPaneState extends State<InboxPane> {
  _Filter _filter = _Filter.all;
  late bool _outgoing = widget.initialOutgoing;
  String? _selectedTransfer;

  bool _matches(LocalItem i) {
    switch (_filter) {
      case _Filter.all:
        return true;
      case _Filter.photo:
        return i.kind == ItemKind.photo || i.kind == ItemKind.video;
      case _Filter.file:
        return i.kind == ItemKind.file || i.kind == ItemKind.pdf;
      case _Filter.link:
        return i.kind == ItemKind.url;
      case _Filter.text:
        return i.kind == ItemKind.text;
    }
  }

  @override
  Widget build(BuildContext context) {
    // 이 영역의 실제 너비로 판단한다: 넓으면 목록과 상세를 나란히 둔다.
    return LayoutBuilder(builder: (context, constraints) => _buildPane(context, constraints.maxWidth >= 720));
  }

  Widget _buildPane(BuildContext context, bool split) {
    final app = AppScope.of(context);
    final rows = <_Row>[
      for (final t in app.db.transfers(outgoing: _outgoing))
        for (final i in t.items)
          if (_matches(i)) _Row(t, i),
    ];
    final text = Theme.of(context).textTheme;

    const labels = {_Filter.all: '전체', _Filter.photo: '사진', _Filter.file: '파일', _Filter.link: '링크', _Filter.text: '텍스트'};

    final list = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('받은 항목'), icon: Icon(Icons.south_west)),
              ButtonSegment(value: true, label: Text('보낸 항목'), icon: Icon(Icons.north_east)),
            ],
            selected: {_outgoing},
            onSelectionChanged: (s) => setState(() {
              _outgoing = s.first;
              _selectedTransfer = null;
            }),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(children: [
            for (final f in _Filter.values)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilterChip(label: Text(labels[f]!), selected: _filter == f, onSelected: (_) => setState(() => _filter = f)),
              ),
          ]),
        ),
        Expanded(
          child: rows.isEmpty
              ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_outgoing ? '아직 보낸 항목이 없습니다.' : '아직 받은 항목이 없습니다.', style: text.bodyLarge)))
              : RefreshIndicator(
                  onRefresh: () => app.syncNow(),
                  child: ListView.separated(
                    itemCount: rows.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final row = rows[index];
                      final status = describeItem(row.item, outgoing: _outgoing);
                      final scheme = Theme.of(context).colorScheme;
                      return ListTile(
                        selected: split && _selectedTransfer == row.transfer.localId,
                        leading: Icon(iconForKind(row.item.kind)),
                        title: Text(itemTitle(row.item), maxLines: 2, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          '${app.deviceLabel(row.transfer.peerDeviceId)} · ${formatTime(row.transfer.createdAt)}\n${status.label}',
                          style: status.isError ? TextStyle(color: scheme.error) : null,
                        ),
                        isThreeLine: true,
                        trailing: status.isDone ? Icon(Icons.check_circle_outline, color: scheme.primary) : (status.isError ? Icon(Icons.error_outline, color: scheme.error) : null),
                        onTap: () {
                          if (split) {
                            setState(() => _selectedTransfer = row.transfer.localId);
                          } else {
                            Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => TransferStatusScreen(localTransferId: row.transfer.localId)));
                          }
                        },
                      );
                    },
                  ),
                ),
        ),
      ],
    );

    if (!split) return list;
    return Row(children: [
      SizedBox(width: 380, child: list),
      const VerticalDivider(width: 1),
      Expanded(
        child: _selectedTransfer == null
            ? Center(child: Text('왼쪽 목록에서 항목을 고르면 여기에 내용이 보입니다.', style: text.bodyLarge))
            : TransferDetail(key: ValueKey(_selectedTransfer), localTransferId: _selectedTransfer!, onRemoved: () => setState(() => _selectedTransfer = null)),
      ),
    ]);
  }
}
