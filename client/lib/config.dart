/// 빌드 설정. 서버 주소는 빌드할 때 넘긴다:
///   flutter run --dart-define=APP_BASE_URL=http://192.168.0.10:8080
/// 실제 휴대폰에서는 localhost 가 PC를 가리키지 않으므로 PC의 LAN 주소나 도메인을 쓴다.
class AppConfig {
  static const String baseUrl = String.fromEnvironment('APP_BASE_URL', defaultValue: 'http://localhost:8080');

  static Uri api(String path, [Map<String, String>? query]) {
    final base = Uri.parse(baseUrl);
    final prefix = base.path.endsWith('/') ? base.path.substring(0, base.path.length - 1) : base.path;
    return base.replace(path: '$prefix/v1$path', queryParameters: query);
  }

  static Uri get eventsUri {
    final base = Uri.parse(baseUrl);
    final prefix = base.path.endsWith('/') ? base.path.substring(0, base.path.length - 1) : base.path;
    return base.replace(scheme: base.scheme == 'https' ? 'wss' : 'ws', path: '$prefix/v1/events');
  }

  /// 암호화되지 않은 주소로 빌드했는지(개발용). 화면에 경고를 띄우는 데 쓴다.
  static bool get isInsecure => !baseUrl.startsWith('https://');

  static const String appName = '바로이음';
  static const String tagline = '사진, 파일, 링크를 내 다른 기기로 바로.';
}
