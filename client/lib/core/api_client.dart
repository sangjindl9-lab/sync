import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../config.dart';

/// 서버의 공통 오류 형식 {code, message, requestId, retryable}
class ApiException implements Exception {
  ApiException({required this.status, required this.code, required this.message, required this.retryable, this.retryAfter});

  final int status;
  final String code;
  final String message;
  final bool retryable;
  final Duration? retryAfter;

  /// 연결 끊김 등 서버에 닿지 못한 경우
  factory ApiException.network(Object error) =>
      ApiException(status: 0, code: 'NETWORK', message: '서버에 연결할 수 없습니다. 네트워크를 확인해 주세요.', retryable: true);

  bool get isRevoked => code == 'DEVICE_REVOKED' && status == 401;
  bool get isNetwork => status == 0;

  @override
  String toString() => '$code: $message';
}

typedef TokenRefresher = Future<String?> Function();

/// HTTP 클라이언트. 401 이면 토큰을 갱신한 뒤 한 번만 다시 시도한다.
/// 로그에 토큰이나 본문을 남기지 않는다.
class ApiClient {
  ApiClient({http.Client? httpClient}) : _http = httpClient ?? http.Client();

  final http.Client _http;
  String? accessToken;

  /// 토큰이 만료됐을 때 호출된다. 새 access token 을 돌려주거나, 갱신할 수 없으면 null.
  TokenRefresher? onUnauthorized;

  Future<dynamic> get(String path, {Map<String, String>? query, bool auth = true, Map<String, String>? headers}) =>
      _send('GET', path, query: query, auth: auth, headers: headers);
  Future<dynamic> post(String path, {Object? body, bool auth = true}) => _send('POST', path, body: body, auth: auth);
  Future<dynamic> put(String path, {Object? body}) => _send('PUT', path, body: body);
  Future<dynamic> patch(String path, {Object? body}) => _send('PATCH', path, body: body);
  Future<dynamic> delete(String path) => _send('DELETE', path);

  Future<dynamic> _send(String method, String path,
      {Map<String, String>? query, Object? body, bool auth = true, Map<String, String>? headers, bool retried = false}) async {
    final request = http.Request(method, AppConfig.api(path, query));
    if (auth && accessToken != null) request.headers['authorization'] = 'Bearer $accessToken';
    if (headers != null) request.headers.addAll(headers);
    if (body != null) {
      request.headers['content-type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    http.Response response;
    try {
      response = await http.Response.fromStream(await _http.send(request).timeout(const Duration(seconds: 30)));
    } on SocketException catch (e) {
      throw ApiException.network(e);
    } on http.ClientException catch (e) {
      throw ApiException.network(e);
    } on TimeoutException catch (e) {
      throw ApiException.network(e);
    } on HandshakeException catch (e) {
      throw ApiException.network(e);
    }
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return response.body.isEmpty ? null : jsonDecode(utf8.decode(response.bodyBytes));
    }
    final error = _parseError(response);
    if (response.statusCode == 401 && auth && !retried && !error.isRevoked && onUnauthorized != null) {
      final fresh = await onUnauthorized!();
      if (fresh != null) {
        accessToken = fresh;
        return _send(method, path, query: query, body: body, auth: auth, headers: headers, retried: true);
      }
    }
    throw error;
  }

  ApiException _parseError(http.Response response) {
    Duration? retryAfter;
    final ra = int.tryParse(response.headers['retry-after'] ?? '');
    if (ra != null) retryAfter = Duration(seconds: ra);
    try {
      final json = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      return ApiException(
        status: response.statusCode,
        code: json['code'] as String? ?? 'INTERNAL',
        message: json['message'] as String? ?? '요청을 처리하지 못했습니다.',
        retryable: json['retryable'] as bool? ?? response.statusCode >= 500,
        retryAfter: retryAfter,
      );
    } catch (_) {
      return ApiException(
        status: response.statusCode,
        code: 'INTERNAL',
        message: '서버 응답을 이해하지 못했습니다(${response.statusCode}).',
        retryable: response.statusCode >= 500,
        retryAfter: retryAfter,
      );
    }
  }

  /// 서명 URL로 파일의 한 조각을 올린다(스트리밍).
  Future<void> putPart(Uri url, File file, int start, int end) async {
    final request = http.StreamedRequest('PUT', url)..contentLength = end - start;
    unawaited(file.openRead(start, end).pipe(_SinkAdapter(request.sink)).catchError((Object _) {
      request.sink.close();
    }));
    try {
      final response = await _http.send(request).timeout(const Duration(minutes: 10));
      await response.stream.drain<void>();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ApiException(
          status: response.statusCode,
          code: 'UPLOAD_INCOMPLETE',
          message: '조각을 올리지 못했습니다(${response.statusCode}).',
          retryable: true,
        );
      }
    } on SocketException catch (e) {
      throw ApiException.network(e);
    } on http.ClientException catch (e) {
      throw ApiException.network(e);
    } on TimeoutException catch (e) {
      throw ApiException.network(e);
    }
  }

  /// 서명 URL에서 내려받는다. [rangeStart] 가 0보다 크면 이어받기를 요청한다.
  Future<http.StreamedResponse> openDownload(Uri url, {int rangeStart = 0}) async {
    final request = http.Request('GET', url);
    if (rangeStart > 0) request.headers['range'] = 'bytes=$rangeStart-';
    try {
      return await _http.send(request).timeout(const Duration(seconds: 30));
    } on SocketException catch (e) {
      throw ApiException.network(e);
    } on http.ClientException catch (e) {
      throw ApiException.network(e);
    } on TimeoutException catch (e) {
      throw ApiException.network(e);
    }
  }

  void close() => _http.close();
}

class _SinkAdapter implements StreamConsumer<List<int>> {
  _SinkAdapter(this._sink);
  final EventSink<List<int>> _sink;

  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.forEach(_sink.add);

  @override
  Future<void> close() async => _sink.close();
}
