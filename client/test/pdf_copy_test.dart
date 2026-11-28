import 'dart:convert';
import 'dart:typed_data';
import 'package:baroieum/pdf_workbench.dart';
import 'package:crypto/crypto.dart';
import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List twoPages() {
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] /CropBox [10 10 190 280] /Rotate 90 /Resources << >> >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 600] /Resources << >> >>',
  ];
  final buffer = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(buffer.length);
    buffer.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = buffer.length;
  buffer.write('xref\n0 ${offsets.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    buffer.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  buffer.write(
    'trailer\n<< /Root 1 0 R /Size ${offsets.length + 1} >>\nstartxref\n$xref\n%%EOF\n',
  );
  return Uint8List.fromList(ascii.encode(buffer.toString()));
}

void main() {
  test('ink on a rotated and cropped page becomes derivative page content', () {
    final original = twoPages();
    final priorHash = sha256.convert(original);
    final working = PdfEditingController(Uint8List.fromList(original));
    addTearDown(working.dispose);
    working.addInkStroke(0, [(24.0, 25.0), (44.0, 52.0), (64.0, 44.0)]);
    working.finishInk();
    expect(working.document.page(0).annotations.length, 1);
    final result = flattenSignedPdfCopy(working.bytes, expectedPages: 2);
    final parsed = PdfDocument.open(result);
    expect(parsed.pageCount, 2);
    expect(parsed.page(0).rotation, 90);
    expect(parsed.page(0).cropBox.left, 10);
    expect(parsed.page(1).mediaBox.right, 400);
    expect(parsed.page(0).annotations, isEmpty);
    expect(parsed.page(0).dict['Contents'], isNotNull);
    expect(sha256.convert(original), priorHash);
    expect(sha256.convert(result), isNot(priorHash));
  });
}
