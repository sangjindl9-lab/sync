import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:pdfx/pdfx.dart' as px;
import 'package:share_plus/share_plus.dart';

import '../core/app_controller.dart';
import '../core/file_naming.dart';
import '../core/file_saver.dart';
import '../core/models.dart';
import '../pdf/pdf_flatten.dart';
import '../pdf/pdf_geometry.dart';
import 'common.dart';
import 'send.dart';
import 'transfer_detail.dart';

enum _Tool { view, pen, sign }

class _PageImage {
  _PageImage(this.bytes, this.width, this.height);
  final Uint8List bytes;
  final int width;
  final int height;
  double get aspect => width / height;
}

/// 받은 PDF를 앱 내부 작업 사본으로 열어 손그림 서명·펜 주석을 넣고 새 PDF로 저장한다.
/// 원본 파일은 건드리지 않는다.
class PdfSignScreen extends StatefulWidget {
  const PdfSignScreen({super.key, required this.transfer, required this.item});
  final LocalTransfer transfer;
  final LocalItem item;

  @override
  State<PdfSignScreen> createState() => _PdfSignScreenState();
}

class _PdfSignScreenState extends State<PdfSignScreen> {
  px.PdfDocument? _doc;
  String? _workCopy;
  String? _error;
  int _page = 0;
  int _pageCount = 0;
  final Map<int, _PageImage> _images = {};
  final PdfEdits _edits = PdfEdits();
  _Tool _tool = _Tool.view;
  List<NormPoint>? _current;
  List<List<NormPoint>>? _lastSignature;
  bool _saving = false;
  bool _opened = false;
  final _viewer = TransformationController();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_opened) {
      _opened = true;
      _open();
    }
  }

  @override
  void dispose() {
    _doc?.close();
    _viewer.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    final app = AppScope.of(context);
    try {
      final source = widget.item.finalPath!;
      // 편집용 작업 사본을 앱 내부에 만든다. 받은 원본은 읽기만 한다.
      final dir = io.Directory(p.join(app.paths.pdfWorkDir, widget.item.localId));
      await dir.create(recursive: true);
      final copy = p.join(dir.path, 'original.pdf');
      await io.File(source).copy(copy);
      final doc = await px.PdfDocument.openFile(copy);
      if (!mounted) {
        await doc.close();
        return;
      }
      setState(() {
        _workCopy = copy;
        _doc = doc;
        _pageCount = doc.pagesCount;
      });
      await _render(0);
    } catch (_) {
      if (mounted) setState(() => _error = '이 PDF를 열 수 없습니다. 암호가 걸려 있거나 손상된 파일일 수 있습니다. 원본은 "열기 · 공유"로 다른 앱에서 열어 볼 수 있습니다.');
    }
  }

  Future<void> _render(int index) async {
    final doc = _doc;
    if (doc == null || _images.containsKey(index)) return;
    final page = await doc.getPage(index + 1);
    try {
      // 큰 글자·확대에서도 선명하도록 2배로 그리되 너무 커지지 않게 제한한다.
      final scale = (2000 / page.width).clamp(1.0, 2.5).toDouble();
      final image = await page.render(width: page.width * scale, height: page.height * scale, format: px.PdfPageImageFormat.png, backgroundColor: '#FFFFFF');
      if (image != null && mounted) {
        setState(() => _images[index] = _PageImage(image.bytes, image.width ?? 1, image.height ?? 1));
      }
    } finally {
      await page.close();
    }
  }

  void _go(int index) {
    if (index < 0 || index >= _pageCount) return;
    setState(() {
      _page = index;
      _viewer.value = Matrix4.identity();
    });
    _render(index);
  }

  Future<void> _addSignature() async {
    final strokes = await showDialog<List<List<NormPoint>>>(context: context, builder: (_) => _SignaturePad(previous: _lastSignature));
    if (strokes == null || strokes.isEmpty || !mounted) return;
    final image = _images[_page];
    final pageAspect = image?.aspect ?? 0.7;
    const width = 0.42;
    // 서명 패드는 3:1. 페이지 기준 정규화 높이로 바꾼다.
    final height = width * pageAspect / 3;
    final sig = PlacedSignature(strokes: strokes, left: 0.5 - width / 2, top: 0.72, width: width, height: height)..clampToPage();
    setState(() {
      _lastSignature = strokes;
      _edits.signatures.putIfAbsent(_page, () => []).add(sig);
      _tool = _Tool.sign;
    });
  }

  void _undo() {
    setState(() {
      if (_tool == _Tool.sign && (_edits.signatures[_page]?.isNotEmpty ?? false)) {
        _edits.signatures[_page]!.removeLast();
      } else if (_edits.ink[_page]?.isNotEmpty ?? false) {
        _edits.ink[_page]!.removeLast();
      } else if (_edits.signatures[_page]?.isNotEmpty ?? false) {
        _edits.signatures[_page]!.removeLast();
      }
    });
  }

  Future<Uint8List?> _flatten() async {
    try {
      final original = await io.File(_workCopy!).readAsBytes();
      return await flattenEdits(original, _edits);
    } on PdfEditException catch (e) {
      if (mounted) showMessage(context, e.message);
      return null;
    }
  }

  Future<void> _preview() async {
    setState(() => _saving = true);
    final bytes = await _flatten();
    if (bytes == null || !mounted) {
      if (mounted) setState(() => _saving = false);
      return;
    }
    Uint8List? png;
    try {
      final doc = await px.PdfDocument.openData(bytes);
      final page = await doc.getPage(_page + 1);
      final image = await page.render(width: page.width * 2, height: page.height * 2, format: px.PdfPageImageFormat.png, backgroundColor: '#FFFFFF');
      png = image?.bytes;
      await page.close();
      await doc.close();
    } catch (_) {
      png = null;
    }
    if (!mounted) return;
    setState(() => _saving = false);
    if (png == null) {
      showMessage(context, '미리보기를 만들지 못했습니다.');
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(padding: const EdgeInsets.all(12), child: Text('저장될 모습 미리보기 (${_page + 1}쪽)', style: Theme.of(context).textTheme.titleMedium)),
          Flexible(child: InteractiveViewer(child: Image.memory(png!, semanticLabel: '서명이 들어간 ${_page + 1}쪽 미리보기'))),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('닫기')),
        ]),
      ),
    );
  }

  Future<void> _save() async {
    if (_edits.isEmpty) {
      showMessage(context, '서명이나 주석을 먼저 넣어 주세요.');
      return;
    }
    final app = AppScope.of(context);
    setState(() => _saving = true);
    try {
      final bytes = await _flatten();
      if (bytes == null) return;
      // 새 파일로 저장한다: 원본이름_서명.pdf
      final name = signedPdfName(widget.item.name ?? '문서.pdf');
      final outPath = p.join(p.dirname(_workCopy!), name);
      await io.File(outPath).writeAsBytes(bytes, flush: true);
      // 원본이 그대로인지 다시 확인한다.
      final originalIntact = widget.item.sha256 == null || await sha256OfFile(widget.item.finalPath!) == widget.item.sha256;
      if (!mounted) return;
      await _afterSave(app, outPath, name, originalIntact);
    } on io.FileSystemException {
      if (mounted) showMessage(context, '저장하지 못했습니다. 기기 저장 공간을 확인해 주세요.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _afterSave(AppController app, String outPath, String name, bool originalIntact) async {
    final sender = app.device(widget.transfer.peerDeviceId);
    final senderActive = sender?.isActive ?? false;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('"$name"(으)로 저장했습니다', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(originalIntact ? '받은 원본은 그대로 남아 있습니다.' : '원본 파일을 확인하지 못했습니다.'),
            const SizedBox(height: 16),
            if (senderActive && sender != null)
              FilledButton.icon(
                onPressed: () {
                  Navigator.pop(sheet);
                  _reply(app, sender.id, outPath, name);
                },
                icon: const Icon(Icons.reply),
                label: Text('보낸 기기로 회신 (${sender.label})'),
              )
            else ...[
              const NoticeCard(icon: Icons.link_off, message: '보낸 기기의 연결이 해제되어 그 기기로는 회신할 수 없습니다. 다른 기기로 보내거나 이 기기에 보관하세요.'),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: () async {
                  Navigator.pop(sheet);
                  final target = await showTargetPicker(context, app.otherDevices);
                  if (target != null) _reply(app, target.id, outPath, name);
                },
                icon: const Icon(Icons.devices_other),
                label: const Text('다른 기기로 보내기'),
              ),
            ],
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.pop(sheet);
                SharePlus.instance.share(ShareParams(files: [XFile(outPath, name: name)]));
              },
              icon: const Icon(Icons.save_alt),
              label: const Text('이 기기에 보관 · 내보내기'),
            ),
          ]),
        ),
      ),
    );
  }

  void _reply(AppController app, String targetId, String outPath, String name) {
    final id = app.enqueueTransfer(
      targetDeviceId: targetId,
      files: [OutgoingFile(path: outPath, name: name, mediaType: 'application/pdf')],
      replyToServerTransferId: widget.transfer.serverId,
    );
    Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => TransferStatusScreen(localTransferId: id)));
  }

  @override
  Widget build(BuildContext context) {
    final image = _images[_page];
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.item.name ?? 'PDF', overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(tooltip: '되돌리기', icon: const Icon(Icons.undo), onPressed: _edits.isEmpty ? null : _undo),
          IconButton(tooltip: '미리보기', icon: const Icon(Icons.visibility_outlined), onPressed: _saving || _edits.isEmpty ? null : _preview),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(onPressed: _saving || _doc == null ? null : _save, child: const Text('새 PDF로 저장')),
          ),
        ],
      ),
      body: SafeArea(
        child: _error != null
            ? Padding(padding: const EdgeInsets.all(20), child: NoticeCard(message: _error!, isError: true, icon: Icons.error_outline))
            : Column(children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: SegmentedButton<_Tool>(
                    segments: const [
                      ButtonSegment(value: _Tool.view, label: Text('보기·확대'), icon: Icon(Icons.pan_tool_outlined)),
                      ButtonSegment(value: _Tool.pen, label: Text('펜 주석'), icon: Icon(Icons.edit_outlined)),
                      ButtonSegment(value: _Tool.sign, label: Text('서명'), icon: Icon(Icons.draw_outlined)),
                    ],
                    selected: {_tool},
                    onSelectionChanged: (s) => setState(() => _tool = s.first),
                  ),
                ),
                if (_tool == _Tool.sign)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(children: [
                      FilledButton.tonalIcon(onPressed: _addSignature, icon: const Icon(Icons.add), label: const Text('서명 추가')),
                      const SizedBox(width: 12),
                      Expanded(child: Text('서명을 끌어 옮기고, 모서리를 끌어 크기를 바꿉니다.', style: text.bodySmall)),
                    ]),
                  ),
                Expanded(
                  child: image == null
                      ? const Center(child: CircularProgressIndicator())
                      : InteractiveViewer(
                          transformationController: _viewer,
                          panEnabled: _tool == _Tool.view,
                          scaleEnabled: _tool == _Tool.view,
                          maxScale: 6,
                          child: Center(
                            child: AspectRatio(
                              aspectRatio: image.aspect,
                              child: LayoutBuilder(builder: (context, c) => _pageStack(image, Size(c.maxWidth, c.maxHeight))),
                            ),
                          ),
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    IconButton(tooltip: '이전 쪽', icon: const Icon(Icons.chevron_left), onPressed: _page > 0 ? () => _go(_page - 1) : null),
                    Semantics(liveRegion: true, child: Text('${_page + 1} / $_pageCount 쪽', style: text.titleMedium)),
                    IconButton(tooltip: '다음 쪽', icon: const Icon(Icons.chevron_right), onPressed: _page < _pageCount - 1 ? () => _go(_page + 1) : null),
                  ]),
                ),
              ]),
      ),
    );
  }

  Widget _pageStack(_PageImage image, Size size) {
    NormPoint norm(Offset local) => NormPoint((local.dx / size.width).clamp(0.0, 1.0).toDouble(), (local.dy / size.height).clamp(0.0, 1.0).toDouble());
    final signatures = _edits.signatures[_page] ?? const <PlacedSignature>[];
    return Stack(children: [
      Positioned.fill(child: Image.memory(image.bytes, fit: BoxFit.fill, gaplessPlayback: true, semanticLabel: 'PDF ${_page + 1}쪽')),
      Positioned.fill(
        child: IgnorePointer(
          child: CustomPaint(painter: _InkPainter(strokes: _edits.strokesFor(_page), current: _current)),
        ),
      ),
      if (_tool == _Tool.pen)
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (d) => setState(() => _current = [norm(d.localPosition)]),
            onPanUpdate: (d) => setState(() => _current!.add(norm(d.localPosition))),
            onPanEnd: (_) => setState(() {
              final pts = _current;
              _current = null;
              if (pts != null && pts.isNotEmpty) _edits.ink.putIfAbsent(_page, () => []).add(InkStroke(points: pts));
            }),
          ),
        ),
      if (_tool == _Tool.sign)
        for (final sig in signatures)
          Positioned(
            left: sig.left * size.width,
            top: sig.top * size.height,
            width: sig.width * size.width,
            height: sig.height * size.height,
            child: _SignatureBox(
              onMove: (delta) => setState(() {
                sig.left += delta.dx / size.width;
                sig.top += delta.dy / size.height;
                sig.clampToPage();
              }),
              onResize: (delta) => setState(() {
                final ratio = sig.height / sig.width;
                sig.width += delta.dx / size.width;
                sig.width = sig.width.clamp(0.08, 1.0 - sig.left).toDouble();
                sig.height = sig.width * ratio;
                sig.clampToPage();
              }),
              onRemove: () => setState(() => _edits.signatures[_page]!.remove(sig)),
            ),
          ),
    ]);
  }
}

class _InkPainter extends CustomPainter {
  _InkPainter({required this.strokes, this.current});
  final List<InkStroke> strokes;
  final List<NormPoint>? current;

  @override
  void paint(Canvas canvas, Size size) {
    void draw(List<NormPoint> points, double width, int color) {
      final paint = Paint()
        ..color = Color(color)
        ..strokeWidth = width * size.width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      if (points.length == 1) {
        canvas.drawCircle(Offset(points.first.u * size.width, points.first.v * size.height), paint.strokeWidth / 2, paint..style = PaintingStyle.fill);
        return;
      }
      final path = Path()..moveTo(points.first.u * size.width, points.first.v * size.height);
      for (final pt in points.skip(1)) {
        path.lineTo(pt.u * size.width, pt.v * size.height);
      }
      canvas.drawPath(path, paint);
    }

    for (final s in strokes) {
      draw(s.points, s.width, s.color);
    }
    final live = current;
    if (live != null && live.isNotEmpty) draw(live, 0.004, 0xFF1A237E);
  }

  @override
  bool shouldRepaint(covariant _InkPainter oldDelegate) => true;
}

/// 페이지 위의 서명 상자: 끌어서 이동, 오른쪽 아래 손잡이로 크기 조정, X로 제거.
class _SignatureBox extends StatelessWidget {
  const _SignatureBox({required this.onMove, required this.onResize, required this.onRemove});
  final ValueChanged<Offset> onMove;
  final ValueChanged<Offset> onResize;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return Stack(clipBehavior: Clip.none, children: [
      Positioned.fill(
        child: Semantics(
          label: '서명. 끌어서 위치를 옮길 수 있습니다.',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanUpdate: (d) => onMove(d.delta),
            child: DecoratedBox(decoration: BoxDecoration(border: Border.all(color: color, width: 1.5))),
          ),
        ),
      ),
      Positioned(
        right: -18,
        top: -18,
        child: IconButton.filled(tooltip: '서명 제거', iconSize: 16, constraints: const BoxConstraints(minWidth: 36, minHeight: 36), onPressed: onRemove, icon: const Icon(Icons.close)),
      ),
      Positioned(
        right: -14,
        bottom: -14,
        child: Semantics(
          label: '서명 크기 조정 손잡이',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanUpdate: (d) => onResize(d.delta),
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              child: const Icon(Icons.open_in_full, size: 16, color: Colors.white),
            ),
          ),
        ),
      ),
    ]);
  }
}

/// 화면에 손으로 그리는 서명 패드(3:1). 획을 패드 기준 정규화 좌표로 돌려준다.
class _SignaturePad extends StatefulWidget {
  const _SignaturePad({this.previous});
  final List<List<NormPoint>>? previous;

  @override
  State<_SignaturePad> createState() => _SignaturePadState();
}

class _SignaturePadState extends State<_SignaturePad> {
  final List<List<NormPoint>> _strokes = [];

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('서명 그리기'),
      content: SizedBox(
        width: 520,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          AspectRatio(
            aspectRatio: 3,
            child: LayoutBuilder(builder: (context, c) {
              final size = Size(c.maxWidth, c.maxHeight);
              NormPoint norm(Offset o) => NormPoint((o.dx / size.width).clamp(0.0, 1.0).toDouble(), (o.dy / size.height).clamp(0.0, 1.0).toDouble());
              return Semantics(
                label: '서명 입력 영역. 손가락이나 펜으로 서명을 그리세요.',
                child: DecoratedBox(
                  decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Theme.of(context).colorScheme.outline), borderRadius: BorderRadius.circular(8)),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onPanStart: (d) => setState(() => _strokes.add([norm(d.localPosition)])),
                    onPanUpdate: (d) => setState(() => _strokes.last.add(norm(d.localPosition))),
                    child: CustomPaint(
                      size: size,
                      painter: _InkPainter(strokes: [for (final s in _strokes) InkStroke(points: s, width: 0.008, color: 0xFF000000)]),
                    ),
                  ),
                ),
              );
            }),
          ),
          const SizedBox(height: 8),
          const Text('서명은 화면에 그린 그림으로 문서에 들어갑니다(전자서명 인증서가 아닙니다).'),
        ]),
      ),
      actions: [
        if (widget.previous != null) TextButton(onPressed: () => Navigator.pop(context, widget.previous), child: const Text('이전 서명 사용')),
        TextButton(onPressed: () => setState(_strokes.clear), child: const Text('지우기')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('취소')),
        FilledButton(onPressed: _strokes.isEmpty ? null : () => Navigator.pop(context, _strokes), child: const Text('사용')),
      ],
    );
  }
}
