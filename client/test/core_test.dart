import 'dart:io';
import 'dart:math';

import 'package:baroieum/contract/contract.g.dart';
import 'package:baroieum/core/backoff.dart';
import 'package:baroieum/core/file_naming.dart';
import 'package:baroieum/core/file_saver.dart';
import 'package:baroieum/core/link_validation.dart';
import 'package:baroieum/core/save_rules.dart';
import 'package:baroieum/pdf/pdf_geometry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

void main() {
  group('계약 일치', () {
    test('Dart ENUM 이 contract/openapi.yaml 과 같다', () {
      final doc = loadYaml(File('../contract/openapi.yaml').readAsStringSync()) as YamlMap;
      final schemas = (doc['components'] as YamlMap)['schemas'] as YamlMap;
      List<String> of(String name) => ((schemas[name] as YamlMap)['enum'] as YamlList).cast<String>().toList();
      expect(DevicePlatform.values.map((v) => v.wire), of('Platform'));
      expect(FormFactor.values.map((v) => v.wire), of('FormFactor'));
      expect(ItemKind.values.map((v) => v.wire), of('ItemKind'));
      expect(ItemState.values.map((v) => v.wire), of('ItemState'));
      expect(TransferStatus.values.map((v) => v.wire), of('TransferStatus'));
      expect(ReceiptStatus.values.map((v) => v.wire), of('ReceiptStatus'));
      expect(PairingStatus.values.map((v) => v.wire), of('PairingStatus'));
      expect(EventKind.values.map((v) => v.wire), of('EventKind'));
      expect(ErrorCode.values.map((v) => v.wire), of('ErrorCode'));
    });

    test('로컬 앱이 쓰는 저장 오류 키가 서버 오류 코드에 있다', () {
      expect(ErrorCode.tryParse('DISK_FULL'), ErrorCode.diskFull);
      expect(ErrorCode.tryParse('FOLDER_ACCESS_DENIED'), ErrorCode.folderAccessDenied);
      expect(ErrorCode.tryParse('HASH_MISMATCH'), ErrorCode.hashMismatch);
    });
  });

  group('링크 검증 (QA-03)', () {
    test('http·https 와 호스트가 있는 주소만 허용', () {
      expect(checkLink('https://example.com/a?b=1#c').isValid, isTrue);
      expect(checkLink('http://192.168.0.10:8080/').isValid, isTrue);
      expect(checkLink('https://한글.kr/경로').host, isNotEmpty);
      for (final bad in ['file:///etc/passwd', 'javascript:alert(1)', 'ftp://a.com', 'https://', 'http:///x', 'data:text/html,hi', 'https://a b.com', '', 'example.com']) {
        expect(checkLink(bad).isValid, isFalse, reason: bad);
      }
      expect(checkLink('https://example.com/${'a' * 4096}').isValid, isFalse);
    });

    test('공유된 글이 주소 하나뿐이면 링크로 본다', () {
      expect(singleLinkIn('  https://example.com/x  '), 'https://example.com/x');
      expect(singleLinkIn('이것 좀 봐 https://example.com'), isNull);
    });
  });

  group('파일 이름·경로 보호', () {
    test('경로 구분자·제어문자·예약 이름·후행 점과 공백을 처리한다', () {
      expect(sanitizeFileName('../../evil.exe'), '.._.._evil.exe');
      expect(sanitizeFileName(r'a\b/c:d*e?.txt'), 'a_b_c_d_e_.txt');
      expect(sanitizeFileName('보고서\u0000\u001f.pdf'), '보고서.pdf');
      expect(sanitizeFileName('CON'), '_CON');
      expect(sanitizeFileName('nul.txt'), '_nul.txt');
      expect(sanitizeFileName('com1.log'), '_com1.log');
      expect(sanitizeFileName('사진.jpg. . '), '사진.jpg');
      expect(sanitizeFileName('...'), '받은 파일');
      expect(sanitizeFileName(''), '받은 파일');
      expect(sanitizeFileName('한글 파일명 (최종).jpg'), '한글 파일명 (최종).jpg');
      final long = sanitizeFileName('${'가' * 300}.pdf');
      expect(long.length, lessThanOrEqualTo(180));
      expect(long.endsWith('.pdf'), isTrue);
    });

    test('동명 파일 이름은 사진.jpg, 사진 (1).jpg 순이다', () {
      expect(numberedName('사진.jpg', 0), '사진.jpg');
      expect(numberedName('사진.jpg', 1), '사진 (1).jpg');
      expect(numberedName('사진.jpg', 2), '사진 (2).jpg');
      expect(numberedName('README', 1), 'README (1)');
    });

    test('서명본 이름은 원본이름_서명.pdf', () {
      expect(signedPdfName('계약서.pdf'), '계약서_서명.pdf');
      expect(signedPdfName('scan.PDF'), 'scan_서명.pdf');
    });

    test('폴더 밖으로 벗어나는 경로와 바뀐 폴더를 거부한다', () {
      final dir = Directory.systemTemp.createTempSync('baro_path_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final real = verifyFolder(dir.path);
      ensureDirectChild(real, p.join(real, '사진.jpg'));
      expect(() => ensureDirectChild(real, p.join(real, 'sub', 'x.jpg')), throwsA(isA<FolderAccessException>()));
      expect(() => ensureDirectChild(real, p.join(real, '..', 'x.jpg')), throwsA(isA<FolderAccessException>()));
      expect(() => verifyFolder(p.join(dir.path, '없는 폴더')), throwsA(isA<FolderAccessException>()));
      // 승인 때의 실제 경로와 달라지면(링크로 바꿔치기 등) 거부한다.
      expect(() => verifyFolder(dir.path, approvedRealPath: p.join(real, 'elsewhere')), throwsA(isA<FolderAccessException>()));
    });

    test('심볼릭 링크로 바꿔치기한 폴더는 승인한 폴더로 보지 않는다', () {
      if (Platform.isWindows) return; // Windows 정션은 실기기 검수(QA-06) 항목
      final base = Directory.systemTemp.createTempSync('baro_link_');
      addTearDown(() => base.deleteSync(recursive: true));
      final approved = Directory(p.join(base.path, 'approved'))..createSync();
      final approvedReal = approved.resolveSymbolicLinksSync();
      final outside = Directory(p.join(base.path, 'outside'))..createSync();
      approved.deleteSync();
      Link(approved.path).createSync(outside.path);
      expect(() => verifyFolder(approved.path, approvedRealPath: approvedReal), throwsA(isA<FolderAccessException>()));
    });
  });

  group('저장 (QA-02, QA-08)', () {
    late Directory dir;
    late String real;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('baro_save_');
      real = dir.resolveSymbolicLinksSync();
    });
    tearDown(() => dir.deleteSync(recursive: true));

    Future<({String temp, String sha, int size})> makeTemp(String id, List<int> bytes) async {
      final temp = await FileSaver.ensureTempFile(real, id);
      await temp.writeAsBytes(bytes);
      return (temp: temp.path, sha: await sha256OfFile(temp.path), size: bytes.length);
    }

    test('같은 이름의 기존 파일을 덮어쓰지 않고 이름을 구분한다', () async {
      final existing = File(p.join(real, '사진.jpg'))..writeAsStringSync('원래 있던 파일');
      final t = await makeTemp('item1', List.generate(1000, (i) => i % 251));
      String? recorded;
      final saved = await FileSaver.commit(tempPath: t.temp, realFolder: real, fileName: '사진.jpg', expectedSha256: t.sha, expectedSize: t.size, recordCandidate: (c) async => recorded = c);
      expect(p.basename(saved), '사진 (1).jpg');
      expect(recorded, saved);
      expect(existing.readAsStringSync(), '원래 있던 파일');
      expect(await sha256OfFile(saved), t.sha);
      expect(File(t.temp).existsSync(), isFalse);

      final t2 = await makeTemp('item2', [1, 2, 3]);
      final saved2 = await FileSaver.commit(tempPath: t2.temp, realFolder: real, fileName: '사진.jpg', expectedSha256: t2.sha, expectedSize: t2.size, recordCandidate: (_) async {});
      expect(p.basename(saved2), '사진 (2).jpg');
    });

    test('해시가 다르면 저장하지 않는다', () async {
      final t = await makeTemp('item3', [1, 2, 3, 4]);
      await expectLater(
        FileSaver.commit(tempPath: t.temp, realFolder: real, fileName: 'a.bin', expectedSha256: 'f' * 64, expectedSize: t.size, recordCandidate: (_) async {}),
        throwsA(isA<SaveException>().having((e) => e.code, 'code', 'HASH_MISMATCH')),
      );
      expect(File(p.join(real, 'a.bin')).existsSync(), isFalse);
    });

    test('위험한 이름은 폴더 안의 안전한 이름으로 저장된다', () async {
      final t = await makeTemp('item4', [9, 9, 9]);
      final saved = await FileSaver.commit(tempPath: t.temp, realFolder: real, fileName: r'..\..\Windows\evil.exe', expectedSha256: t.sha, expectedSize: t.size, recordCandidate: (_) async {});
      expect(p.dirname(saved), real);
      expect(p.basename(saved).contains(r'\'), isFalse);
    });

    test('이동 직후 강제 종료: 저널의 후보 경로와 해시로 저장을 확인하고 두 번 저장하지 않는다', () async {
      final t = await makeTemp('item5', List.generate(5000, (i) => i % 7));
      String? journal;
      final saved = await FileSaver.commit(tempPath: t.temp, realFolder: real, fileName: '영수증.pdf', expectedSha256: t.sha, expectedSize: t.size, recordCandidate: (c) async => journal = c);
      // 여기서 앱이 죽었다고 보고(저장됨 표시를 못 남김) 다시 실행한 뒤의 복구
      final r = await FileSaver.recover(candidatePath: journal, tempPath: t.temp, expectedSha256: t.sha, expectedSize: t.size);
      expect(r.kind, RecoveryKind.saved);
      expect(r.path, saved);
      expect(dir.listSync().whereType<File>().length, 1);
    });

    test('자리만 잡고 종료된 경우: 빈 자리 파일을 치우고 이어서 저장한다', () async {
      final t = await makeTemp('item6', [5, 5, 5, 5]);
      final candidate = p.join(real, '메모.txt');
      File(candidate).createSync();
      final r = await FileSaver.recover(candidatePath: candidate, tempPath: t.temp, expectedSha256: t.sha, expectedSize: t.size);
      expect(r.kind, RecoveryKind.resume);
      expect(File(candidate).existsSync(), isFalse);
      final saved = await FileSaver.commit(tempPath: t.temp, realFolder: real, fileName: '메모.txt', expectedSha256: t.sha, expectedSize: t.size, recordCandidate: (_) async {});
      expect(p.basename(saved), '메모.txt');
    });

    test('후보 경로에 남의 파일이 있으면 건드리지 않는다', () async {
      final candidate = p.join(real, '남의 파일.txt');
      File(candidate).writeAsStringSync('다른 프로그램이 만든 파일');
      final r = await FileSaver.recover(candidatePath: candidate, tempPath: null, expectedSha256: 'a' * 64, expectedSize: 3);
      expect(r.kind, RecoveryKind.restart);
      expect(File(candidate).readAsStringSync(), '다른 프로그램이 만든 파일');
    });

    test('저장 오류를 DISK_FULL / FOLDER_ACCESS_DENIED 로 분류한다', () {
      expect(SaveException.from(const FileSystemException('x', 'p', OSError('no space', 28))).code, 'DISK_FULL');
      expect(SaveException.from(const FileSystemException('x', 'p', OSError('disk full', 112))).code, 'DISK_FULL');
      expect(SaveException.from(const FileSystemException('x', 'p', OSError('denied', 5))).code, 'FOLDER_ACCESS_DENIED');
      expect(SaveException.from(FolderAccessException('없음')).code, 'FOLDER_ACCESS_DENIED');
    });
  });

  group('저장 규칙 (QA-06)', () {
    const receipts = ApprovedFolder(r'C:\영수증', r'C:\영수증');
    const photos = ApprovedFolder(r'C:\사진', r'C:\사진');
    const def = ApprovedFolder(r'C:\받은 파일', r'C:\받은 파일');
    final rules = [
      const TypeRule(id: 'off', kind: ItemKind.photo, folder: r'C:\꺼진 규칙', realPath: r'C:\꺼진 규칙', enabled: false),
      TypeRule(id: 'r1', kind: ItemKind.photo, folder: photos.folder, realPath: photos.realPath),
      const TypeRule(id: 'r2', kind: ItemKind.photo, folder: r'C:\두 번째', realPath: r'C:\두 번째'),
    ];

    SaveDecision decide({bool autoSave = true, String? shortcut, ItemKind kind = ItemKind.photo, ApprovedFolder? defaultFolder = def}) => decideSaveFolder(
        autoSave: autoSave, kind: kind, shortcutId: shortcut, shortcutFolders: {'sc-receipt': receipts}, typeRules: rules, defaultFolder: defaultFolder);

    test('바로가기 → 유형별 규칙 → 기본 폴더 순서', () {
      final a = decide(shortcut: 'sc-receipt');
      expect(a.target!.folder, receipts.folder);
      expect(a.source, 'shortcut');
      final b = decide();
      expect(b.target!.folder, photos.folder, reason: '화면 순서의 첫 활성 규칙');
      expect(b.source, 'type');
      final c = decide(kind: ItemKind.pdf);
      expect(c.target!.folder, def.folder);
      expect(c.source, 'default');
    });

    test('지정한 바로가기의 폴더가 없으면 다른 폴더로 조용히 저장하지 않고 실패한다', () {
      final d = decide(shortcut: 'deleted-shortcut');
      expect(d.kind, SaveDecisionKind.error);
      expect(d.errorCode, 'FOLDER_ACCESS_DENIED');
    });

    test('자동 저장이 꺼져 있으면 직접 저장, 기본 폴더가 없으면 오류', () {
      expect(decide(autoSave: false, shortcut: 'sc-receipt').kind, SaveDecisionKind.manual);
      expect(decide(kind: ItemKind.file, defaultFolder: null).kind, SaveDecisionKind.error);
    });
  });

  group('재시도 간격', () {
    test('지수로 늘고 상한과 지터를 지킨다', () {
      final b = Backoff(base: const Duration(seconds: 2), max: const Duration(minutes: 5), random: Random(1));
      for (var attempt = 1; attempt <= 12; attempt++) {
        final base = min(2000 * pow(2, attempt - 1), 300000).toDouble();
        final d = b.delayFor(attempt).inMilliseconds;
        expect(d, greaterThanOrEqualTo(base.round()));
        expect(d, lessThanOrEqualTo((base * 1.5).round()));
      }
    });
  });

  group('PDF 좌표 변환 (QA-04)', () {
    // 세로 A4(595×842pt)
    const w = 595.0, h = 842.0;

    test('회전 없는 페이지', () {
      const box = PageBox(width: w, height: h);
      expect(box.toPage(0, 0), const PagePoint(0, 0));
      expect(box.toPage(1, 1), const PagePoint(w, h));
      expect(box.toPage(0.5, 0.25), const PagePoint(w / 2, h / 4));
      expect(box.displayWidth, w);
    });

    test('90도 회전: 보이는 페이지는 가로가 되고 모서리가 맞게 대응한다', () {
      const box = PageBox(width: w, height: h, rotation: 90);
      expect(box.displayWidth, h);
      expect(box.displayHeight, w);
      // 회전 전 왼쪽 위(0,0) → 보이는 화면의 오른쪽 위
      expect(box.toPage(1, 0), const PagePoint(0, 0));
      // 회전 전 오른쪽 위(w,0) → 보이는 화면의 오른쪽 아래
      expect(box.toPage(1, 1), const PagePoint(w, 0));
      // 회전 전 왼쪽 아래(0,h) → 보이는 화면의 왼쪽 위
      expect(box.toPage(0, 0), const PagePoint(0, h));
    });

    test('180도·270도 회전', () {
      const r180 = PageBox(width: w, height: h, rotation: 180);
      expect(r180.toPage(0, 0), const PagePoint(w, h));
      expect(r180.toPage(1, 1), const PagePoint(0, 0));
      const r270 = PageBox(width: w, height: h, rotation: 270);
      expect(r270.displayWidth, h);
      expect(r270.toPage(0, 0), const PagePoint(w, 0));
      expect(r270.toPage(0, 1), const PagePoint(0, 0));
      expect(r270.toPage(1, 1), const PagePoint(0, h));
    });

    test('모든 회전에서 변환과 역변환이 일치한다(자르기 영역 포함)', () {
      final random = Random(7);
      for (final rotation in [0, 90, 180, 270, 450, -90]) {
        final box = PageBox(width: 500, height: 700, offsetX: 20, offsetY: 35, rotation: rotation);
        for (var i = 0; i < 50; i++) {
          final u = random.nextDouble(), v = random.nextDouble();
          final pt = box.toPage(u, v);
          expect(pt.x, inInclusiveRange(20, 520));
          expect(pt.y, inInclusiveRange(35, 735));
          final back = box.toDisplay(pt.x, pt.y);
          expect(back.u, closeTo(u, 1e-9));
          expect(back.v, closeTo(v, 1e-9));
        }
      }
    });

    test('서명 상자의 획이 페이지 좌표로 펼쳐지고 페이지 밖으로 나가지 않는다', () {
      final sig = PlacedSignature(strokes: [
        [const NormPoint(0, 0), const NormPoint(1, 1)],
      ], left: 0.9, top: 0.95, width: 0.4, height: 0.1)
        ..clampToPage();
      expect(sig.left + sig.width, lessThanOrEqualTo(1.0 + 1e-9));
      expect(sig.top + sig.height, lessThanOrEqualTo(1.0 + 1e-9));
      final ink = sig.toInk().single;
      expect(ink.points.first.u, closeTo(sig.left, 1e-9));
      expect(ink.points.last.u, closeTo(sig.left + sig.width, 1e-9));
      expect(ink.points.last.v, closeTo(sig.top + sig.height, 1e-9));

      final edits = PdfEdits();
      edits.signatures[2] = [sig];
      edits.ink[0] = [InkStroke(points: [const NormPoint(0.1, 0.1)])];
      edits.ink[1] = [];
      expect(edits.editedPages.toSet(), {0, 2});
      expect(edits.strokesFor(2).length, 1);
      expect(edits.isEmpty, isFalse);
    });
  });
}
