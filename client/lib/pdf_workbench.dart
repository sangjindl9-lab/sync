import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'api.dart';
import 'transfer_rules.dart';
import 'transfers.dart';

class PdfWorkbench extends StatefulWidget {
  const PdfWorkbench({
    super.key,
    required this.source,
    required this.workDir,
    required this.originalName,
  });
  final File source;
  final Directory workDir;
  final String originalName;
  @override
  State<PdfWorkbench> createState() => _PdfWorkbenchState();
}

class _PdfWorkbenchState extends State<PdfWorkbench> {
  late final Future<PdfEditingController> loading;
  PdfEditingController? controller;
  bool saving = false, locked = false;
  @override
  void initState() {
    super.initState();
    loading = _load();
  }

  Future<PdfEditingController> _load() async {
    if (await widget.source.length() > 32 * 1024 * 1024) {
      throw const TransferError(
        'PDF_SIZE',
        '32MB를 넘는 문서는 이 화면에서 편집할 수 없습니다. 원본을 저장해 다른 PDF 앱에서 열어 주세요.',
      );
    }
    final bytes = await widget.source.readAsBytes();
    final next = PdfEditingController(bytes);
    locked =
        next.document.cos.trailer['Encrypt'] != null ||
        next.document.catalog['Perms'] != null;
    if (!mounted) {
      next.dispose();
      throw const TransferError('CLOSED', '편집 화면이 닫혔습니다.');
    }
    return controller = next;
  }

  @override
  void dispose() {
    controller?.dispose();
    super.dispose();
  }

  Future<void> _save(Uint8List bytes) async {
    if (saving || locked) return;
    setState(() => saving = true);
    File? partial;
    try {
      final rendered = flattenSignedPdfCopy(
        bytes,
        expectedPages: controller!.document.pageCount,
      );
      final base = await Directory(
        p.join(widget.workDir.path, 'pdf-signed'),
      ).create(recursive: true);
      final path = p.join(base.path, '${newId()}.pdf');
      partial = File('$path.part');
      await partial.create(exclusive: true);
      await partial.writeAsBytes(rendered, flush: true);
      final result = await partial.rename(path);
      partial = null;
      if (mounted) Navigator.pop(context, result);
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(errorLabel(e))));
    } finally {
      if (partial != null) {
        try {
          await partial.delete();
        } on FileSystemException {
          /* no published partial */
        }
      }
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        widget.originalName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    ),
    body: FutureBuilder<PdfEditingController>(
      future: loading,
      builder: (context, result) {
        if (result.hasError) {
          final error = result.error;
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                error is TransferError
                    ? error.message
                    : '암호가 필요하거나 읽을 수 없는 PDF입니다. 원본 파일은 그대로 유지됩니다.',
              ),
            ),
          );
        }
        if (!result.hasData)
          return const Center(
            child: CircularProgressIndicator(semanticsLabel: 'PDF 여는 중'),
          );
        if (locked)
          return Column(
            children: [
              const Padding(
                padding: EdgeInsets.all(10),
                child: Text('암호화 또는 편집 제한이 적용된 PDF는 읽기만 지원합니다.'),
              ),
              Expanded(
                child: PdfReader(
                  bytes: result.data!.bytes,
                  onLaunchUrl: (_) async => false,
                ),
              ),
            ],
          );
        return Column(
          children: [
            const Padding(
              padding: EdgeInsets.all(8),
              child: Text(
                '서명 또는 펜 도구를 사용하세요. 사본 저장 시 화면에 보이는 주석이 PDF에 합쳐지며 원본은 유지됩니다.',
              ),
            ),
            if (saving)
              const LinearProgressIndicator(semanticsLabel: '서명본 저장 중'),
            Expanded(
              child: PdfEditorView(
                controller: result.data!,
                features: const PdfEditorFeatures(
                  pageEditing: false,
                  author: false,
                  reflowView: false,
                  bookmarks: false,
                  colorProcessing: false,
                  flatten: false,
                  tools: {
                    PdfEditTool.select,
                    PdfEditTool.ink,
                    PdfEditTool.signature,
                    PdfEditTool.eraser,
                  },
                ),
                showSaveButton: false,
                toolbarBuilder: (context, editing, viewer) => _KoreanPdfTools(
                  editing: editing,
                  saving: saving,
                  save: () {
                    editing.finishInk();
                    if (editing.canUndo) unawaited(_save(editing.bytes));
                  },
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

class _KoreanPdfTools extends StatelessWidget {
  const _KoreanPdfTools({
    required this.editing,
    required this.saving,
    required this.save,
  });
  final PdfEditingController editing;
  final bool saving;
  final VoidCallback save;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: editing,
    builder: (context, _) => Material(
      elevation: 2,
      color: Theme.of(context).colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Wrap(
          alignment: WrapAlignment.center,
          spacing: 6,
          children: [
            TextButton(
              onPressed: () => editing.tool = PdfEditTool.select,
              child: const Text('선택·이동'),
            ),
            TextButton(
              onPressed: () => editing.tool = PdfEditTool.ink,
              child: const Text('펜'),
            ),
            TextButton(
              onPressed: () async {
                final signature = await showPdfSignatureDialog(context);
                if (!context.mounted || signature == null) return;
                editing.preferences.signature = signature;
                editing.color = Color(0xff000000 | signature.color);
                editing.tool = PdfEditTool.signature;
              },
              child: const Text('서명 그리기'),
            ),
            TextButton(
              onPressed: () => editing.tool = PdfEditTool.eraser,
              child: const Text('지우기'),
            ),
            TextButton(
              onPressed: editing.canUndo ? editing.undo : null,
              child: const Text('되돌리기'),
            ),
            FilledButton.icon(
              onPressed: !saving && (editing.canUndo || editing.hasPendingInk)
                  ? save
                  : null,
              icon: const Icon(Icons.save_alt),
              label: const Text('서명본 사본 저장'),
            ),
          ],
        ),
      ),
    ),
  );
}

Uint8List flattenSignedPdfCopy(Uint8List bytes, {required int expectedPages}) {
  final scratch = PdfEditingController(Uint8List.fromList(bytes));
  try {
    if (scratch.document.cos.trailer['Encrypt'] != null ||
        scratch.document.catalog['Perms'] != null) {
      throw const TransferError(
        'PDF_LOCKED',
        '암호화 또는 편집 제한이 적용된 PDF는 저장할 수 없습니다.',
      );
    }
    if (scratch.document.pageCount != expectedPages) {
      throw const TransferError('PDF_PAGE_COUNT', '문서 페이지 수가 달라져 저장하지 않았습니다.');
    }
    scratch.flattenAllAnnotations();
    if (scratch.document.pageCount != expectedPages) {
      throw const TransferError('PDF_PAGE_COUNT', '문서 페이지 수가 달라져 저장하지 않았습니다.');
    }
    return Uint8List.fromList(scratch.bytes);
  } finally {
    scratch.dispose();
  }
}

Future<File> exportPdfCopy(File source, String folder, String basename) async {
  if (await FileSystemEntity.type(folder, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw const TransferError('FOLDER_ACCESS_DENIED', '저장 폴더에 접근할 수 없습니다.');
  }
  await validateWindowsFolder(folder);
  final temporary = File(p.join(folder, '.barosync-${newId()}.part'));
  await temporary.create(exclusive: true);
  try {
    await source.openRead().pipe(temporary.openWrite());
    for (var n = 0; n < 10000; n++) {
      final dest = File(p.join(folder, availableName(basename, n)));
      if (await FileSystemEntity.type(dest.path, followLinks: false) !=
          FileSystemEntityType.notFound)
        continue;
      if (Platform.isWindows) {
        try {
          await windowsChannel.invokeMethod<String>('commitVerifiedFile', {
            'temporaryPath': temporary.path,
            'finalPath': dest.path,
          });
          return dest;
        } on PlatformException catch (e) {
          if (e.code == 'FILE_EXISTS') continue;
          rethrow;
        }
      }
      try {
        await dest.create(exclusive: true);
      } on FileSystemException {
        if (await FileSystemEntity.type(dest.path, followLinks: false) !=
            FileSystemEntityType.notFound)
          continue;
        rethrow;
      }
      try {
        return await temporary.rename(dest.path);
      } catch (_) {
        await dest.delete();
        rethrow;
      }
    }
    throw const TransferError('FOLDER_ACCESS_DENIED', '저장할 파일 이름을 정할 수 없습니다.');
  } finally {
    if (await temporary.exists()) await temporary.delete();
  }
}
