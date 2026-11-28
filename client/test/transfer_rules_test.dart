import 'package:baroieum/main.dart';
import 'package:baroieum/api.dart';
import 'package:baroieum/transfers.dart';
import 'package:baroieum/transfer_rules.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('rejects executable, local and deceptive link schemes', () {
    for (final value in [
      'javascript:alert(1)',
      'file:///etc/hosts',
      'https://',
      'https://legit.test@evil.test/',
      'https://foo.test/a b',
      'https://foo.test\\bad',
    ]) {
      expect(webUri(value), isNull, reason: value);
    }
    expect(webUri('https://example.com/guide?q=1')!.host, 'example.com');
  });
  test(
    'filenames never contain separators and preserve ordinary Korean names',
    () {
      expect(safeName('한글 사진.jpg'), '한글 사진.jpg');
      expect(safeName('CON.txt'), '_CON.txt');
      expect(safeName('../영수증/사진.jpg'), '.._영수증_사진.jpg');
      expect(availableName('사진.jpg', 2), '사진 (2).jpg');
      expect(safeName('   ..  '), '받은 파일');
    },
  );
  testWidgets('first launch shows both real Korean onboarding actions', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    await tester.pumpWidget(
      BaroApp(home: DeviceHome(openStore: () async => _EmptyStore())),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('바로동기화'), findsOneWidget);
    expect(find.text('이 기기로 시작'), findsOneWidget);
    expect(find.text('기기 연결하기'), findsOneWidget);
    expect(find.text('기기에 저장됨'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _EmptyStore implements ClientStore {
  @override
  Future<String?> get(String key) async => null;
  @override
  Future<List<Json>> jobs() async => [];
  @override
  Future<List<Json>> shares() async => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
