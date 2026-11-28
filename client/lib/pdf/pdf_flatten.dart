import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'pdf_geometry.dart';

class PdfEditException implements Exception {
  PdfEditException(this.message);
  final String message;
  @override
  String toString() => message;
}

int _angle(sf.PdfPageRotateAngle a) {
  switch (a) {
    case sf.PdfPageRotateAngle.rotateAngle90:
      return 90;
    case sf.PdfPageRotateAngle.rotateAngle180:
      return 180;
    case sf.PdfPageRotateAngle.rotateAngle270:
      return 270;
    default:
      return 0;
  }
}

/// 원본 PDF 바이트에 주석·서명을 합쳐 새 PDF 바이트를 만든다.
/// - 원본 파일은 건드리지 않는다(호출자가 새 파일로 저장한다).
/// - 페이지를 추가·삭제·재배열하지 않으므로 페이지 수와 순서가 그대로다.
/// - 획은 벡터 선으로 그리며, 좌표는 페이지 회전을 반영해 변환한다.
/// - 암호가 걸려 열 수 없는 PDF는 [PdfEditException] 을 던진다.
Future<Uint8List> flattenEdits(Uint8List original, PdfEdits edits) async {
  final sf.PdfDocument doc;
  try {
    doc = sf.PdfDocument(inputBytes: original);
  } catch (_) {
    throw PdfEditException('이 PDF는 암호가 걸려 있거나 형식이 맞지 않아 서명을 넣을 수 없습니다. 원본은 그대로 열어 볼 수 있습니다.');
  }
  try {
    final pageCount = doc.pages.count;
    for (final index in edits.editedPages) {
      if (index < 0 || index >= pageCount) continue;
      final page = doc.pages[index];
      final size = page.size;
      final box = PageBox(width: size.width, height: size.height, rotation: _angle(page.rotation));
      final g = page.graphics;
      for (final stroke in edits.strokesFor(index)) {
        if (stroke.points.isEmpty) continue;
        final color = sf.PdfColor((stroke.color >> 16) & 0xFF, (stroke.color >> 8) & 0xFF, stroke.color & 0xFF);
        final widthPt = box.strokeWidth(stroke.width);
        if (stroke.points.length == 1) {
          final c = box.toPage(stroke.points.first.u, stroke.points.first.v);
          g.drawEllipse(Rect.fromCircle(center: Offset(c.x, c.y), radius: widthPt / 2), brush: sf.PdfSolidBrush(color));
          continue;
        }
        final pen = sf.PdfPen(color, width: widthPt)
          ..lineCap = sf.PdfLineCap.round
          ..lineJoin = sf.PdfLineJoin.round;
        for (var i = 1; i < stroke.points.length; i++) {
          final a = box.toPage(stroke.points[i - 1].u, stroke.points[i - 1].v);
          final b = box.toPage(stroke.points[i].u, stroke.points[i].v);
          g.drawLine(pen, Offset(a.x, a.y), Offset(b.x, b.y));
        }
      }
    }
    if (doc.pages.count != pageCount) throw PdfEditException('페이지 구성이 바뀌어 저장을 중단했습니다.');
    final bytes = await doc.save();
    return Uint8List.fromList(bytes);
  } on PdfEditException {
    rethrow;
  } catch (_) {
    throw PdfEditException('이 PDF는 편집이 제한되어 있어 서명을 합쳐 저장할 수 없습니다.');
  } finally {
    doc.dispose();
  }
}
