import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'file_naming.dart';

/// 파일 내용을 통째로 메모리에 올리지 않고 SHA-256 을 계산한다.
Future<String> sha256OfFile(String path) async {
  final digest = await sha256.bind(File(path).openRead()).first;
  return digest.toString();
}

/// 저장 실패를 서버·화면과 같은 오류 코드로 분류한다.
class SaveException implements Exception {
  SaveException(this.code, this.message);

  /// 'DISK_FULL' | 'FOLDER_ACCESS_DENIED' | 'HASH_MISMATCH'
  final String code;
  final String message;
  @override
  String toString() => '$code: $message';

  static SaveException from(Object error) {
    if (error is SaveException) return error;
    if (error is FolderAccessException) return SaveException('FOLDER_ACCESS_DENIED', error.message);
    if (error is FileSystemException) {
      final code = error.osError?.errorCode;
      // Windows: 112 ERROR_DISK_FULL, 39 ERROR_HANDLE_DISK_FULL / POSIX: 28 ENOSPC, 122 EDQUOT
      if (code == 112 || code == 39 || code == 28 || code == 122) {
        return SaveException('DISK_FULL', '디스크 공간이 부족합니다. 공간을 확보한 뒤 다시 시도해 주세요.');
      }
      return SaveException('FOLDER_ACCESS_DENIED', '폴더에 저장할 수 없습니다. 폴더 권한을 확인하거나 다른 폴더를 선택해 주세요.');
    }
    return SaveException('FOLDER_ACCESS_DENIED', '저장하지 못했습니다: $error');
  }
}

/// 저장 직전에 수신 저널에 남기는 후보 경로를 기록하는 콜백.
typedef CandidateRecorder = Future<void> Function(String candidatePath);

class FileSaver {
  /// 임시 파일은 최종 폴더와 같은 볼륨에 둔다(원자적 이동을 위해).
  static const tempDirName = '.baroieum-tmp';

  static String tempPathFor(String realFolder, String itemId) => p.join(realFolder, tempDirName, '$itemId.part');

  static Future<File> ensureTempFile(String realFolder, String itemId) async {
    final dir = Directory(p.join(realFolder, tempDirName));
    try {
      await dir.create(recursive: true);
      if (Platform.isWindows) {
        // 임시 폴더는 탐색기에서 숨긴다(실패해도 저장에는 지장이 없다).
        await Process.run('attrib', ['+h', dir.path]).catchError((_) => ProcessResult(0, 0, '', ''));
      }
    } on FileSystemException catch (e) {
      throw SaveException.from(e);
    }
    return File(tempPathFor(realFolder, itemId));
  }

  /// 검증을 마친 임시 파일을 최종 이름으로 옮긴다.
  ///
  /// - 기존 파일은 절대 덮어쓰지 않는다. 이름이 겹치면 `이름 (1).ext` 순으로 비켜 간다.
  /// - 이름 선점: 후보 이름으로 빈 파일을 "없을 때만 생성"해 자리를 잡은 뒤, 그 자리(우리가 만든 빈 파일)로
  ///   임시 파일을 옮긴다. 다른 프로그램의 파일을 지우거나 바꾸는 일이 없다.
  /// - 옮기기 전에 [recordCandidate] 로 후보 경로를 저널에 남긴다. 옮긴 직후 앱이 죽어도
  ///   [recover] 가 그 경로와 해시로 저장 여부를 판단해 두 번 저장하지 않는다.
  static Future<String> commit({
    required String tempPath,
    required String realFolder,
    required String fileName,
    required String expectedSha256,
    required int expectedSize,
    required CandidateRecorder recordCandidate,
  }) async {
    final temp = File(tempPath);
    try {
      if (!await temp.exists()) throw SaveException('HASH_MISMATCH', '받은 임시 파일이 없습니다. 다시 받습니다.');
      if (await temp.length() != expectedSize || await sha256OfFile(tempPath) != expectedSha256) {
        throw SaveException('HASH_MISMATCH', '받은 파일이 원본과 다릅니다. 다시 받습니다.');
      }
      final safeName = sanitizeFileName(fileName);
      for (var n = 0; n < 10000; n++) {
        final candidate = p.join(realFolder, numberedName(safeName, n));
        ensureDirectChild(realFolder, candidate);
        // 링크·폴더·기존 파일이 있으면 건드리지 않고 다음 이름으로 간다.
        if (FileSystemEntity.typeSync(candidate, followLinks: false) != FileSystemEntityType.notFound) continue;
        await recordCandidate(candidate);
        try {
          await File(candidate).create(exclusive: true);
        } on FileSystemException catch (e) {
          if (await FileSystemEntity.type(candidate, followLinks: false) != FileSystemEntityType.notFound) continue; // 그 사이 생김
          throw SaveException.from(e);
        }
        await temp.rename(candidate);
        return candidate;
      }
      throw SaveException('FOLDER_ACCESS_DENIED', '같은 이름의 파일이 너무 많습니다.');
    } catch (e) {
      throw SaveException.from(e);
    }
  }

  /// 앱이 저장 도중 종료된 뒤의 복구.
  /// 저널에 남은 [candidatePath] 를 검사해 이미 저장됐는지 알려 준다.
  static Future<RecoveryResult> recover({
    required String? candidatePath,
    required String? tempPath,
    required String expectedSha256,
    required int expectedSize,
  }) async {
    if (candidatePath != null) {
      final candidate = File(candidatePath);
      if (await candidate.exists()) {
        final length = await candidate.length();
        if (length == expectedSize && await sha256OfFile(candidatePath) == expectedSha256) {
          return RecoveryResult.saved(candidatePath);
        }
        final tempExists = tempPath != null && await File(tempPath).exists();
        if (length == 0 && tempExists) {
          // 자리만 잡고 죽었다: 우리가 만든 빈 파일이므로 치우고 처음부터 다시 저장한다.
          await candidate.delete();
        }
        // 그 밖의 내용이 다른 파일은 남의 것으로 보고 건드리지 않는다.
      }
    }
    if (tempPath != null && await File(tempPath).exists()) return const RecoveryResult.resume();
    return const RecoveryResult.restart();
  }
}

enum RecoveryKind { saved, resume, restart }

class RecoveryResult {
  const RecoveryResult.saved(String this.path) : kind = RecoveryKind.saved;
  const RecoveryResult.resume()
      : kind = RecoveryKind.resume,
        path = null;
  const RecoveryResult.restart()
      : kind = RecoveryKind.restart,
        path = null;
  final RecoveryKind kind;
  final String? path;
}
