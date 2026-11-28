import 'package:baroieum/api.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'a device seed is persistent and signs raw challenge bytes with Ed25519',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final first = RelayApi();
      final restarted = RelayApi();
      addTearDown(() {
        first.http.close(force: true);
        restarted.http.close(force: true);
      });
      final pub = await first.publicKey();
      expect(decodeToken(pub), hasLength(32));
      expect(await restarted.publicKey(), pub);
      final nonce = List<int>.generate(32, (i) => i);
      final signed = await first.algorithm.sign(
        nonce,
        keyPair: await first.key,
      );
      expect(signed.bytes, hasLength(64));
      expect(
        await Ed25519().verify(
          nonce,
          signature: Signature(
            signed.bytes,
            publicKey: SimplePublicKey(
              decodeToken(pub),
              type: KeyPairType.ed25519,
            ),
          ),
        ),
        isTrue,
      );
      expect(
        await Ed25519().verify(
          nonce.reversed.toList(),
          signature: Signature(
            signed.bytes,
            publicKey: SimplePublicKey(
              decodeToken(pub),
              type: KeyPairType.ed25519,
            ),
          ),
        ),
        isFalse,
      );
    },
  );
}
