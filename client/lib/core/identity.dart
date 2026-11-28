import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

String b64u(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

String randomId([int bytes = 16]) {
  final r = Random.secure();
  return b64u(List<int>.generate(bytes, (_) => r.nextInt(256)));
}

/// 값 저장소 추상화(테스트에서는 메모리 구현을 쓴다).
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// 플랫폼 보안 저장소(Android Keystore 기반 암호화 저장소, iOS 키체인, Windows 자격 증명 보관소)
class PlatformSecretStore implements SecretStore {
  const PlatformSecretStore();
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class MemorySecretStore implements SecretStore {
  final Map<String, String> _values = {};
  @override
  Future<String?> read(String key) async => _values[key];
  @override
  Future<void> write(String key, String value) async => _values[key] = value;
  @override
  Future<void> delete(String key) async => _values.remove(key);
}

/// 이 기기의 신원: Ed25519 키 쌍, 설치 ID, 그룹 가입 정보.
/// 개인키와 refresh token 은 보안 저장소에만 둔다.
class DeviceIdentity {
  DeviceIdentity(this._store);

  final SecretStore _store;
  final _algorithm = Ed25519();

  SimpleKeyPair? _keyPair;
  String? publicKey;
  String? installId;
  String? deviceId;
  String? groupId;

  bool get isPaired => deviceId != null && groupId != null;

  Future<void> load() async {
    installId = await _store.read('install_id');
    if (installId == null) {
      installId = randomId(18);
      await _store.write('install_id', installId!);
    }
    final seed = await _store.read('device_key_seed');
    if (seed != null) {
      _keyPair = await _algorithm.newKeyPairFromSeed(base64Url.decode(base64Url.normalize(seed)));
      publicKey = b64u((await _keyPair!.extractPublicKey()).bytes);
    }
    deviceId = await _store.read('device_id');
    groupId = await _store.read('group_id');
  }

  /// 기기 키가 없으면 만든다(기기마다 한 쌍).
  Future<String> ensureKey() async {
    if (_keyPair == null) {
      final r = Random.secure();
      final seed = List<int>.generate(32, (_) => r.nextInt(256));
      await _store.write('device_key_seed', b64u(seed));
      _keyPair = await _algorithm.newKeyPairFromSeed(seed);
      publicKey = b64u((await _keyPair!.extractPublicKey()).bytes);
    }
    return publicKey!;
  }

  /// 서버 난수에 서명해 기기 키 소유를 증명한다.
  Future<String> signChallenge(String challengeId, String nonce) async {
    final signature = await _algorithm.sign(utf8.encode('baroieum-auth-v1:$challengeId:$nonce'), keyPair: _keyPair!);
    return b64u(signature.bytes);
  }

  Future<void> setMembership(String device, String group) async {
    deviceId = device;
    groupId = group;
    await _store.write('device_id', device);
    await _store.write('group_id', group);
  }

  Future<String?> readRefreshToken() => _store.read('refresh_token');
  Future<void> writeRefreshToken(String token) => _store.write('refresh_token', token);

  /// 연결 해제·초기화: 그룹 가입 정보와 키를 지운다. 이미 기기에 저장한 파일은 건드리지 않는다.
  Future<void> reset() async {
    for (final key in ['device_key_seed', 'device_id', 'group_id', 'refresh_token']) {
      await _store.delete(key);
    }
    _keyPair = null;
    publicKey = null;
    deviceId = null;
    groupId = null;
  }
}
