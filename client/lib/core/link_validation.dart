/// 링크 검증. HTTP/HTTPS 이고 호스트가 있는 주소만 보낸다(서버도 같은 규칙으로 다시 검사한다).
class LinkCheck {
  const LinkCheck.ok(this.uri) : error = null;
  const LinkCheck.invalid(this.error) : uri = null;

  final Uri? uri;
  final String? error;
  bool get isValid => uri != null;

  /// 받은 화면에 보여 줄 실제 호스트
  String get host => uri?.host ?? '';
}

const int maxLinkLength = 4096;

LinkCheck checkLink(String input) {
  final raw = input.trim();
  if (raw.isEmpty) return const LinkCheck.invalid('주소를 입력해 주세요.');
  if (raw.length > maxLinkLength) return const LinkCheck.invalid('주소가 너무 깁니다(4,096자까지).');
  if (RegExp(r'[\u0000- \u007f]').hasMatch(raw)) return const LinkCheck.invalid('주소에 공백이나 제어문자가 들어 있습니다.');
  if (!RegExp(r'^https?://[^/?#\\]', caseSensitive: false).hasMatch(raw)) {
    return const LinkCheck.invalid('http 또는 https 주소만 보낼 수 있습니다.');
  }
  final uri = Uri.tryParse(raw);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
    return const LinkCheck.invalid('http 또는 https 주소만 보낼 수 있습니다.');
  }
  return LinkCheck.ok(uri);
}

/// 공유로 들어온 글에서 주소 하나만 들어 있으면 그 주소를 돌려준다.
String? singleLinkIn(String text) {
  final t = text.trim();
  return checkLink(t).isValid ? t : null;
}
