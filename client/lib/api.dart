import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

typedef Json = Map<String, dynamic>;
String encodeToken(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');
List<int> decodeToken(String value) =>
    base64Url.decode(base64Url.normalize(value));
String newId() {
  final rng = Random.secure();
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  bytes[6] = (bytes[6] & 15) | 64;
  bytes[8] = (bytes[8] & 63) | 128;
  final hex = bytes.map((i) => i.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

class ApiError implements Exception {
  const ApiError(this.status, this.code, this.message, this.retryable);
  final int status;
  final String code, message;
  final bool retryable;
  @override
  String toString() => switch (code) {
    'DEVICE_REVOKED' => '연결이 해제된 기기입니다.',
    'PAIRING_EXPIRED' => '연결 코드가 만료되었습니다. 기존 기기에서 다시 만들어 주세요.',
    'PAIRING_ALREADY_USED' => '이미 사용한 연결 코드입니다.',
    'QUOTA_EXCEEDED' => '중계 저장 공간이 부족합니다.',
    'ITEM_EXPIRED' => '전송 파일의 서버 보관 기간이 지났습니다.',
    'HASH_MISMATCH' => '파일이 변경됐거나 전송 중 손상되었습니다.',
    'INVALID_LINK' => '올바른 http 또는 https 주소를 입력하세요.',
    'PILOT_ENROLLMENT_REQUIRED' => '테스트 참가 코드가 필요한 서버입니다.',
    'SERVICE_UNCONFIGURED' => '중계 서버 주소가 설정되지 않았습니다.',
    'UPLOAD_INCOMPLETE' => '파일을 아직 모두 보내지 못했습니다. 다시 시도해 주세요.',
    'NETWORK' => '중계 서버에 연결하지 못했습니다. 네트워크를 확인하세요.',
    _ =>
      status == 429 ? '요청이 너무 많습니다. 잠시 후 다시 시도하세요.' : '요청을 처리할 수 없습니다. ($code)',
  };
}

class RelayApi {
  RelayApi({
    String base = const String.fromEnvironment(
      'APP_BASE_URL',
      defaultValue: 'https://relay.baroieum.invalid',
    ),
    FlutterSecureStorage? storage,
  }) : base = Uri.parse(base),
       storage =
           storage ??
           const FlutterSecureStorage(
             iOptions: IOSOptions(
               accessibility: KeychainAccessibility.first_unlock_this_device,
             ),
           );
  final Uri base;
  final FlutterSecureStorage storage;
  final HttpClient http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15);
  final Ed25519 algorithm = Ed25519();
  String? deviceId, accessToken, refreshToken;
  Future<void>? _renewal;
  Future<SimpleKeyPair>? _key;

  Future<void> load() async {
    deviceId = await storage.read(key: 'deviceId');
    refreshToken = await storage.read(key: 'refreshToken');
  }

  Future<SimpleKeyPair> get key => _key ??= _loadKey();
  Future<SimpleKeyPair> _loadKey() async {
    final existing = await storage.read(key: 'deviceSeed');
    if (existing != null)
      return algorithm.newKeyPairFromSeed(decodeToken(existing));
    final generated = await algorithm.newKeyPair();
    await storage.write(
      key: 'deviceSeed',
      value: encodeToken(await generated.extractPrivateKeyBytes()),
    );
    return generated;
  }

  Future<String> publicKey() async =>
      encodeToken((await (await key).extractPublicKey()).bytes);
  Future<void> useDevice(String id) async {
    await storage.write(key: 'deviceId', value: id);
    deviceId = id;
    await renew();
  }

  Future<void> renew() {
    final ongoing = _renewal;
    if (ongoing != null) return ongoing;
    final future = _renew();
    _renewal = future;
    return future.whenComplete(() {
      _renewal = null;
    });
  }

  Future<void> _renew() async {
    final id = deviceId;
    if (id == null) throw const ApiError(401, 'UNPAIRED', '', false);
    Json? tokens;
    if (refreshToken case final refresh?) {
      try {
        tokens = await _send(
          'POST',
          '/auth/refresh',
          data: {'refreshToken': refresh},
        );
      } on ApiError catch (error) {
        if (error.code == 'DEVICE_REVOKED' || error.status != 401) rethrow;
      }
    }
    if (tokens == null) {
      final challenge = await _send(
        'POST',
        '/auth/challenge',
        data: {'deviceId': id},
      );
      final signature = await algorithm.sign(
        decodeToken(challenge['nonce'] as String),
        keyPair: await key,
      );
      tokens = await _send(
        'POST',
        '/auth/token',
        data: {
          'deviceId': id,
          'challengeId': challenge['challengeId'],
          'signature': encodeToken(signature.bytes),
        },
      );
    }
    final refresh = tokens['refreshToken'] as String;
    await storage.write(key: 'refreshToken', value: refresh);
    refreshToken = refresh;
    accessToken = tokens['accessToken'] as String;
  }

  Future<Json> request(
    String method,
    String route, {
    Json? data,
    bool auth = true,
    String? pollSecret,
  }) async {
    if (!auth) return _send(method, route, data: data, bearer: pollSecret);
    if (accessToken == null) await renew();
    final previous = accessToken;
    try {
      return await _send(method, route, data: data, bearer: previous);
    } on ApiError catch (error) {
      if (error.status != 401 || error.code == 'DEVICE_REVOKED') rethrow;
      if (previous == accessToken) await renew();
      return _send(method, route, data: data, bearer: accessToken);
    }
  }

  Future<Json> _send(
    String method,
    String route, {
    Json? data,
    String? bearer,
  }) async {
    final permittedLocal = const bool.fromEnvironment(
      'ALLOW_INSECURE_DEV_HTTP',
    );
    if (base.host.endsWith('.invalid') ||
        base.host.isEmpty ||
        base.userInfo.isNotEmpty ||
        (base.scheme != 'https' &&
            !(permittedLocal && base.scheme == 'http'))) {
      throw const ApiError(0, 'SERVICE_UNCONFIGURED', '', false);
    }
    try {
      final request = await http
          .openUrl(method, base.resolve('/v1$route'))
          .timeout(const Duration(seconds: 20));
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (bearer != null)
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
      if (data != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(data));
      }
      final response = await request.close().timeout(
        route.endsWith('/upload/complete')
            ? const Duration(minutes: 6)
            : const Duration(seconds: 30),
      );
      final body = await utf8.decoder
          .bind(response)
          .join()
          .timeout(const Duration(seconds: 30));
      final decoded = body.isEmpty ? <String, dynamic>{} : jsonDecode(body);
      final payload = decoded is Map<String, dynamic>
          ? decoded
          : <String, dynamic>{};
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ApiError(
          response.statusCode,
          payload['code']?.toString() ?? 'HTTP_${response.statusCode}',
          '',
          payload['retryable'] == true ||
              response.statusCode >= 500 ||
              response.statusCode == 429,
        );
      }
      return payload;
    } on SocketException {
      throw const ApiError(0, 'NETWORK', '', true);
    } on TimeoutException {
      throw const ApiError(0, 'NETWORK', '', true);
    } on HttpException {
      throw const ApiError(0, 'NETWORK', '', true);
    } on FormatException {
      throw const ApiError(0, 'INVALID_RESPONSE', '', false);
    }
  }
}
