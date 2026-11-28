import 'dart:io';

import 'package:path/path.dart' as p;

/// 받은 파일의 이름을 안전하게 만든다.
/// - 경로 구분자, 제어문자, Windows 금지 문자 제거
/// - 예약 이름(CON, NUL, COM1 …) 회피
/// - 끝의 점·공백 제거
String sanitizeFileName(String input, {String fallback = '받은 파일'}) {
  var name = input.replaceAll(RegExp(r'[\u0000-\u001f\u007f]'), '');
  name = name.replaceAll(RegExp(r'[/\\:*?"<>|]'), '_');
  name = name.replaceAll(RegExp(r'[. ]+$'), '');
  name = name.replaceAll(RegExp(r'^ +'), '');
  if (name.isEmpty || name == '.' || name == '..') name = fallback;
  final stem = name.split('.').first.trim().toUpperCase();
  const reserved = {
    'CON', 'PRN', 'AUX', 'NUL',
    'COM1', 'COM2', 'COM3', 'COM4', 'COM5', 'COM6', 'COM7', 'COM8', 'COM9',
    'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5', 'LPT6', 'LPT7', 'LPT8', 'LPT9',
  };
  if (reserved.contains(stem)) name = '_$name';
  // 너무 긴 이름은 확장자를 살리고 줄인다.
  const maxUnits = 180;
  if (name.length > maxUnits) {
    final ext = p.extension(name);
    final keepExt = ext.length <= 20 ? ext : '';
    name = name.substring(0, maxUnits - keepExt.length) + keepExt;
    name = name.replaceAll(RegExp(r'[. ]+$'), '');
  }
  return name;
}

/// 같은 이름이 있으면 `사진.jpg`, `사진 (1).jpg`, `사진 (2).jpg` … 순서의 n번째 후보를 만든다.
String numberedName(String name, int n) {
  if (n <= 0) return name;
  final ext = p.extension(name);
  final stem = name.substring(0, name.length - ext.length);
  return '$stem ($n)$ext';
}

/// 서명본 회신 이름: `원본이름_서명.pdf`
String signedPdfName(String original) {
  final safe = sanitizeFileName(original, fallback: '문서.pdf');
  final ext = p.extension(safe);
  final stem = ext.toLowerCase() == '.pdf' ? safe.substring(0, safe.length - ext.length) : safe;
  return '${stem}_서명.pdf';
}

class FolderAccessException implements Exception {
  FolderAccessException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 저장 폴더가 승인한 그 폴더인지 확인한다.
/// 폴더가 사라졌거나, 심볼릭 링크·재분석 지점(정션)으로 바뀌어 다른 곳을 가리키면 거부한다.
/// [approvedRealPath] 는 사용자가 폴더를 승인했을 때 기록해 둔 실제 경로다.
String verifyFolder(String folder, {String? approvedRealPath}) {
  final dir = Directory(folder);
  if (!dir.existsSync()) throw FolderAccessException('저장 폴더를 찾을 수 없습니다: $folder');
  final String real;
  try {
    real = dir.resolveSymbolicLinksSync();
  } on FileSystemException {
    throw FolderAccessException('저장 폴더에 접근할 수 없습니다: $folder');
  }
  if (approvedRealPath != null && !p.equals(real, approvedRealPath)) {
    throw FolderAccessException('저장 폴더가 다른 위치를 가리키도록 바뀌었습니다. 폴더를 다시 선택해 주세요.');
  }
  return real;
}

/// [candidate] 가 [realFolder] 바로 아래의 파일 경로인지 확인한다(폴더 밖으로 벗어나는 경로 거부).
void ensureDirectChild(String realFolder, String candidate) {
  final parent = p.normalize(p.dirname(p.absolute(candidate)));
  if (!p.equals(parent, p.normalize(realFolder)) || p.basename(candidate) != sanitizeFileName(p.basename(candidate))) {
    throw FolderAccessException('허용되지 않은 저장 경로입니다.');
  }
}
