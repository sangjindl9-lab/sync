import 'dart:convert';
import 'package:path/path.dart' as p;

const maxFileBytes = 1024 * 1024 * 1024;
const maxBatchBytes = 2 * maxFileBytes;
const maxBatchItems = 100;
const maxTextBytes = 65536;

Uri? webUri(String raw) {
  final value = raw.trim();
  if (value.length > 4096 || value.contains(RegExp(r'[\x00-\x20\x7f\\]')))
    return null;
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !const {'https', 'http'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty)
    return null;
  return uri;
}

String safeName(String value) {
  var name = value
      .replaceAll(
        RegExp(r'[<>:"/\\|?*\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]'),
        '_',
      )
      .trim();
  name = name.replaceAll(RegExp(r'[ .]+$'), '');
  if (name.isEmpty) name = '받은 파일';
  if (RegExp(
    r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(?:\.|$)',
    caseSensitive: false,
  ).hasMatch(name))
    name = '_$name';
  if (utf8.encode(name).length > 220) {
    final base = p.basenameWithoutExtension(name);
    final extension = String.fromCharCodes(p.extension(name).runes.take(15));
    final shortened = StringBuffer();
    var length = utf8.encode(extension).length;
    for (final rune in base.runes) {
      final char = String.fromCharCode(rune);
      final bytes = utf8.encode(char).length;
      if (length + bytes > 220) break;
      shortened.write(char);
      length += bytes;
    }
    name = '$shortened$extension';
  }
  return name;
}

String availableName(String original, int index) {
  final safe = safeName(original);
  return index == 0
      ? safe
      : '${p.basenameWithoutExtension(safe)} ($index)${p.extension(safe)}';
}

String mediaType(String value) => switch (p.extension(value).toLowerCase()) {
  '.pdf' => 'application/pdf',
  '.jpg' || '.jpeg' => 'image/jpeg',
  '.png' => 'image/png',
  '.webp' => 'image/webp',
  '.heic' => 'image/heic',
  '.gif' => 'image/gif',
  '.mp4' => 'video/mp4',
  '.mov' => 'video/quicktime',
  '.mkv' => 'video/x-matroska',
  '.txt' => 'text/plain',
  '.zip' => 'application/zip',
  _ => 'application/octet-stream',
};
