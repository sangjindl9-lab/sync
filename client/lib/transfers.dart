import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' as mobile;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'api.dart';
import 'transfer_rules.dart';

const sharedChannel = MethodChannel('kr.eumsoft.baroieum/transfer');
const windowsChannel = MethodChannel('kr.eumsoft.baroieum/windows');
Json jsonMap(Object? x) => Map<String, dynamic>.from(x as Map);
List<Json> jsonRows(Object? x) =>
    (x as List? ?? const []).map(jsonMap).toList();

Future<void> validateWindowsFolder(String folder, {bool create = false}) async {
  if (Platform.isWindows) {
    await windowsChannel.invokeMethod<String>('validateReceiveFolder', {
      'folderPath': folder,
      'createIfMissing': create,
    });
  }
}

class ClientStore {
  ClientStore(this.db, this.root);
  final Database db;
  final Directory root;
  static Future<ClientStore> open() async {
    final root = await getApplicationSupportDirectory();
    await root.create(recursive: true);
    final DatabaseFactory factory;
    if (Platform.isWindows || Platform.isLinux) {
      sqfliteFfiInit();
      factory = databaseFactoryFfi;
    } else {
      factory = mobile.databaseFactory;
    }
    final db = await factory.openDatabase(
      p.join(root.path, 'baroieum.sqlite'),
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE state (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
          );
          await db.execute(
            'CREATE TABLE shared (id TEXT PRIMARY KEY, data TEXT NOT NULL)',
          );
          await db.execute(
            'CREATE TABLE outgoing (id TEXT PRIMARY KEY, data TEXT NOT NULL, created INTEGER NOT NULL)',
          );
          await db.execute(
            'CREATE TABLE inbound (id TEXT PRIMARY KEY, data TEXT NOT NULL)',
          );
        },
      ),
    );
    return ClientStore(db, root);
  }

  Future<String?> get(String key) async {
    final r = await db.query(
      'state',
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    return r.isEmpty ? null : r.first['value'] as String;
  }

  Future<void> set(String key, String value) async {
    await db.insert('state', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<Json?> journal(String id) async {
    final r = await db.query(
      'inbound',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return r.isEmpty ? null : jsonMap(jsonDecode(r.first['data'] as String));
  }

  Future<void> mark(String id, Json value) async {
    await db.insert('inbound', {
      'id': id,
      'data': jsonEncode(value),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<Json>> jobs() async => (await db.query(
    'outgoing',
    orderBy: 'created DESC',
  )).map((r) => jsonMap(jsonDecode(r['data'] as String))).toList();
  Future<void> updateJob(Json value) async {
    await db.insert('outgoing', {
      'id': value['id'],
      'created': value['created'],
      'data': jsonEncode(value),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<Json>> shares() async => (await db.query(
    'shared',
  )).map((r) => jsonMap(jsonDecode(r['data'] as String))).toList();
  Future<void> removeShare(String id) async {
    await db.delete('shared', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> writeShare(String id, Json value) async {
    await db.insert('shared', {
      'id': id,
      'data': jsonEncode(value),
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<File> draftFile(String source, {String? label, String? mime}) async {
    final stat = await File(source).stat();
    if (stat.type != FileSystemEntityType.file || stat.size > maxFileBytes) {
      throw const TransferError('FILE_SIZE', '파일 하나의 최대 크기는 1GB입니다.');
    }
    final dir = await Directory(
      p.join(root.path, 'queue'),
    ).create(recursive: true);
    final dst = File(
      p.join(dir.path, '${newId()}${p.extension(safeName(label ?? source))}'),
    );
    try {
      await File(source).openRead().pipe(dst.openWrite());
      if (await dst.length() != stat.size)
        throw const TransferError('SOURCE_CHANGED', '원본 파일이 복사 중에 변경되었습니다.');
      return dst;
    } catch (_) {
      if (await dst.exists()) await dst.delete();
      rethrow;
    }
  }
}

class TransferError implements Exception {
  const TransferError(this.code, this.message);
  final String code, message;
  @override
  String toString() => message;
}

String errorLabel(Object error) {
  if (error is ApiError || error is TransferError) return '$error';
  if (error is FileSystemException) {
    if (error.osError?.errorCode == 28 || error.osError?.errorCode == 112)
      return '디스크 공간이 부족합니다. 공간을 확보하고 다시 시도하세요.';
    return '파일이나 폴더에 접근하지 못했습니다. 다른 폴더를 선택하거나 권한을 확인해 주세요.';
  }
  if (error is PlatformException) {
    return switch (error.code) {
      'FILE_EXISTS' => '이미 같은 이름의 파일이 있습니다. 다시 시도해 주세요.',
      'DISK_FULL' => '디스크 공간이 부족합니다.',
      _ => '선택한 폴더에 저장하지 못했습니다. 폴더 권한을 확인하거나 다른 폴더를 선택해 주세요.',
    };
  }
  return '작업을 완료하지 못했습니다. 네트워크와 저장 공간을 확인한 뒤 다시 시도해 주세요.';
}

class TransferEngine {
  TransferEngine(this.api, this.store, {required this.onUpdate});
  final RelayApi api;
  final ClientStore store;
  final void Function() onUpdate;
  final Set<String> _running = {}, _canceled = {}, _saving = {};
  bool _readingShares = false;
  final Map<String, double> progress = {};

  Future<List<Json>> readShares() async {
    if (_readingShares || !(Platform.isAndroid || Platform.isIOS))
      return store.shares();
    _readingShares = true;
    try {
      final list =
          await sharedChannel.invokeListMethod<dynamic>('takeSharedItems') ??
          [];
      final seen = (await store.shares()).map((e) => e['shareId']).toSet();
      final checked = <String>[];
      for (final raw in list) {
        final item = jsonMap(raw), id = item['shareId'] as String?;
        if (id == null) continue;
        if (seen.contains(id)) {
          checked.add(id);
          continue;
        }
        Json entry = {'shareId': id};
        if (item['path'] case final String source) {
          try {
            final name = item['name'] as String? ?? p.basename(source);
            final file = await store.draftFile(source, label: name);
            entry.addAll({
              'kind': 'FILE',
              'name': name,
              'mediaType': item['mediaType'] ?? mediaType(name),
              'path': file.path,
            });
            await store.writeShare(id, entry);
            checked.add(id);
            // Only clean up a native-owned copy after a persistent local copy exists.
            try {
              await File(source).delete();
            } on FileSystemException {
              /* native may already have cleaned it */
            }
            continue;
          } catch (e) {
            entry['error'] = errorLabel(e);
          }
        } else if (item['text'] case final String content) {
          final uri = webUri(content);
          entry.addAll(
            uri == null
                ? {'kind': 'TEXT', 'text': content}
                : {'kind': 'URL', 'url': uri.toString()},
          );
        } else {
          entry['error'] = item['error'] ?? '공유 항목을 복사하지 못했습니다.';
        }
        await store.writeShare(id, entry);
        checked.add(id);
      }
      if (checked.isNotEmpty)
        await sharedChannel.invokeMethod<void>('ackSharedItems', {
          'ids': checked,
        });
    } on MissingPluginException {
      /* optional bridge during development */
    } finally {
      _readingShares = false;
    }
    return store.shares();
  }

  Future<void> discardShares(List<Json> shares) async {
    for (final share in shares) {
      if (share['shareId'] case final String id) {
        await store.removeShare(id);
        if (share['path'] case final String path) {
          try {
            await File(path).delete();
          } on FileSystemException {
            /* already moved or removed */
          }
        }
      }
    }
  }

  Future<void> queue(
    String destination,
    List<Json> sources, {
    String? shortcutId,
    String? replyToTransferId,
  }) async {
    if (sources.isEmpty || sources.length > maxBatchItems)
      throw const TransferError('ITEM_LIMIT', '한 번에 1개부터 100개까지 보낼 수 있습니다.');
    final items = <Json>[];
    var sum = 0;
    final copied = <File>[];
    try {
      for (final source in sources) {
        final kind = source['kind'] as String;
        final item = <String, dynamic>{'clientItemId': newId(), 'kind': kind};
        if (kind == 'FILE') {
          final name = safeName(source['name'] as String);
          var file = File(source['path'] as String);
          if (source['shareId'] == null) {
            file = await store.draftFile(file.path, label: name);
            copied.add(file);
          }
          final length = await file.length();
          sum += length;
          if (length == 0 || length > maxFileBytes || sum > maxBatchBytes)
            throw const TransferError(
              'FILE_SIZE',
              '빈 파일은 보낼 수 없습니다. 파일당 1GB, 한 번에 최대 2GB까지 보낼 수 있습니다.',
            );
          item.addAll({
            'path': file.path,
            'name': name,
            'mediaType': source['mediaType'] ?? mediaType(name),
            'sizeBytes': length,
            'sha256': (await sha256.bind(file.openRead()).first).toString(),
          });
        } else if (kind == 'TEXT') {
          final value = source['text'] as String;
          if (value.isEmpty || utf8.encode(value).length > maxTextBytes)
            throw const TransferError('TEXT_LIMIT', '64KB 이하의 텍스트를 입력하세요.');
          item['text'] = value;
        } else if (kind == 'URL') {
          final uri = webUri(source['url'] as String);
          if (uri == null)
            throw const TransferError(
              'INVALID_LINK',
              '올바른 http 또는 https 주소를 입력하세요.',
            );
          item['url'] = uri.toString();
        } else {
          throw const TransferError('INVALID_ITEM', '보낼 수 없는 형식입니다.');
        }
        items.add(item);
      }
      final id = newId();
      await store.db.transaction((tx) async {
        final value = {
          'id': id,
          'created': DateTime.now().millisecondsSinceEpoch,
          'recipientDeviceId': destination,
          if (shortcutId != null) 'shortcutId': shortcutId,
          if (replyToTransferId != null) 'replyToTransferId': replyToTransferId,
          'items': items,
          'state': 'PENDING',
        };
        await tx.insert('outgoing', {
          'id': id,
          'created': value['created'],
          'data': jsonEncode(value),
        });
        for (final item in sources) {
          if (item['shareId'] case final String shareId) {
            await tx.delete('shared', where: 'id = ?', whereArgs: [shareId]);
          }
        }
      });
      onUpdate();
      unawaited(runPending());
    } catch (_) {
      for (final file in copied) {
        try {
          await file.delete();
        } on FileSystemException {
          /* reclaim later */
        }
      }
      rethrow;
    }
  }

  bool _draining = false;
  Future<void> runPending() async {
    if (_draining || api.deviceId == null) return;
    _draining = true;
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final job in (await store.jobs()).reversed) {
        if ((job['nextAttempt'] as int? ?? 0) > now) continue;
        if (const {'PENDING', 'UPLOADING', 'RETRY_WAIT'}.contains(job['state']))
          await run(job);
      }
    } finally {
      _draining = false;
    }
  }

  Future<void> run(Json job) async {
    final id = job['id'] as String;
    if (!_running.add(id)) return;
    job['state'] = 'UPLOADING';
    job.remove('error');
    await store.updateJob(job);
    onUpdate();
    try {
      final items = jsonRows(job['items']);
      final body = <String, dynamic>{
        'clientRequestId': id,
        'recipientDeviceId': job['recipientDeviceId'],
        if (job['shortcutId'] != null) 'shortcutId': job['shortcutId'],
        if (job['replyToTransferId'] != null)
          'replyToTransferId': job['replyToTransferId'],
        'items': items
            .map((e) => Map<String, dynamic>.of(e)..remove('path'))
            .toList(),
      };
      final response = await api.request('POST', '/transfers', data: body);
      job['transferId'] = response['transferId'];
      final remotes = jsonRows(response['items']);
      job['remoteItems'] = remotes;
      await store.updateJob(job);
      for (final local in items) {
        if (_canceled.contains(id)) break;
        if (local['kind'] != 'FILE') continue;
        final item = remotes.firstWhere(
          (e) => e['clientItemId'] == local['clientItemId'],
        );
        final itemId = item['id'] as String;
        if (item['state'] == 'READY') continue;
        if (const {'CANCELED', 'EXPIRED', 'FAILED'}.contains(item['state']))
          continue;
        try {
          final path = local['path'] as String;
          await _upload(id, itemId, File(path), local['sizeBytes'] as int);
          if (!_canceled.contains(id)) item['state'] = 'READY';
        } on ApiError catch (e) {
          if (e.retryable || e.status == 0 && e.code == 'NETWORK') rethrow;
          item['state'] = 'FAILED';
          item['error'] = e.toString();
        } on FileSystemException catch (e) {
          item['state'] = 'FAILED';
          item['error'] = errorLabel(e);
        }
        await store.updateJob(job);
        onUpdate();
      }
      if (_canceled.contains(id)) {
        for (final item in remotes.where(
          (e) => !const {
            'READY',
            'EXPIRED',
            'FAILED',
            'CANCELED',
          }.contains(e['state']),
        )) {
          await api.request('DELETE', '/items/${item['id']}/upload');
          item['state'] = 'CANCELED';
        }
        job['state'] = 'CANCELED';
      } else {
        job['state'] =
            remotes.any(
              (e) =>
                  const {'FAILED', 'EXPIRED', 'CANCELED'}.contains(e['state']),
            )
            ? 'PARTIAL'
            : 'READY';
      }
      for (final item in items.where((e) => e['kind'] == 'FILE')) {
        final remote = remotes.firstWhere(
          (e) => e['clientItemId'] == item['clientItemId'],
        );
        if (const {'READY', 'CANCELED', 'EXPIRED'}.contains(remote['state'])) {
          try {
            await File(item['path'] as String).delete();
          } on FileSystemException {
            /* may already be cleaned */
          }
        }
      }
    } catch (e) {
      job['error'] = errorLabel(e);
      final tries = (job['attempt'] as int? ?? 0) + 1;
      job['attempt'] = tries;
      final retry =
          e is ApiError && e.retryable ||
          e is SocketException ||
          e is TimeoutException;
      job['state'] = retry && tries < 12 ? 'RETRY_WAIT' : 'FAILED';
      if (retry) {
        job['nextAttempt'] =
            DateTime.now().millisecondsSinceEpoch +
            (min(300, 1 << min(tries, 8)) + Random().nextInt(6)) * 1000;
      }
    } finally {
      progress.removeWhere((key, _) => key.startsWith('$id/'));
      if (job['state'] == 'CANCELED') _canceled.remove(id);
      _running.remove(id);
      await store.updateJob(job);
      onUpdate();
    }
  }

  Future<void> retry(Json job) async {
    if (_running.contains(job['id'])) return;
    job['attempt'] = 0;
    job['nextAttempt'] = 0;
    await run(job);
  }

  Future<void> cancel(Json job) async {
    final id = job['id'] as String;
    _canceled.add(id);
    if (_running.contains(id)) return;
    final items = jsonRows(job['remoteItems']);
    for (final item in items.where(
      (e) => !const {
        'READY',
        'EXPIRED',
        'FAILED',
        'CANCELED',
      }.contains(e['state']),
    )) {
      await api.request('DELETE', '/items/${item['id']}/upload');
      item['state'] = 'CANCELED';
    }
    job['state'] = 'CANCELED';
    for (final source in jsonRows(job['items'])) {
      if (source['path'] case final String path) {
        try {
          await File(path).delete();
        } on FileSystemException {
          /* already deleted */
        }
      }
    }
    await store.updateJob(job);
    _canceled.remove(id);
    onUpdate();
  }

  Uri _signedUri(Object? raw) {
    final value = Uri.tryParse(raw?.toString() ?? '');
    final local = const bool.fromEnvironment('ALLOW_INSECURE_DEV_HTTP');
    if (value == null ||
        value.host.isEmpty ||
        value.userInfo.isNotEmpty ||
        (value.scheme != 'https' && !(local && value.scheme == 'http'))) {
      throw const ApiError(0, 'INVALID_STORAGE_URL', '', false);
    }
    return value;
  }

  Future<void> _upload(String jobId, String id, File file, int bytes) async {
    final progressKey = '$jobId/$id';
    final start = await api.request('POST', '/items/$id/upload');
    if (start['state'] == 'READY') return;
    if (start['state'] == 'VERIFYING') {
      await api.request(
        'POST',
        '/items/$id/upload/complete',
        data: {'parts': []},
      );
      return;
    }
    final size = (start['partSize'] as num?)?.toInt() ?? 8 * 1024 * 1024;
    if (size <= 0) throw const ApiError(0, 'INVALID_PART_SIZE', '', false);
    final parts = <int, String>{
      for (final part in jsonRows(start['parts']))
        (part['number'] as num).toInt(): part['etag'] as String,
    };
    final count = max(1, (bytes + size - 1) ~/ size);
    final missing = [
      for (var n = 1; n <= count; n++)
        if (!parts.containsKey(n)) n,
    ];
    void tick() {
      progress[progressKey] = parts.length / count;
      onUpdate();
    }

    tick();
    for (var i = 0; i < missing.length; i += 3) {
      if (_canceled.contains(jobId)) return;
      await Future.wait(
        missing.skip(i).take(3).map((n) async {
          final start = (n - 1) * size, end = min(n * size, bytes);
          final signed = await api.request(
            'POST',
            '/items/$id/upload/parts',
            data: {'number': n},
          );
          final req = await api.http
              .putUrl(_signedUri(signed['url']))
              .timeout(const Duration(seconds: 20));
          req.followRedirects = false;
          req.contentLength = end - start;
          if (end > start)
            await req
                .addStream(file.openRead(start, end))
                .timeout(const Duration(minutes: 5));
          final res = await req.close().timeout(const Duration(seconds: 60));
          final etag = res.headers.value(HttpHeaders.etagHeader);
          await res.drain<void>().timeout(const Duration(seconds: 30));
          if (res.statusCode < 200 || res.statusCode >= 300 || etag == null) {
            throw ApiError(res.statusCode, 'UPLOAD_PART_FAILED', '', true);
          }
          parts[n] = etag;
          tick();
        }),
      );
    }
    if (_canceled.contains(jobId)) return;
    await api.request(
      'POST',
      '/items/$id/upload/complete',
      data: {
        'parts': [
          for (var n = 1; n <= count; n++) {'number': n, 'etag': parts[n]},
        ],
      },
    );
  }

  Future<File> save(
    Json item,
    String folder, {
    bool recordReceipt = true,
  }) async {
    final id = item['id'] as String;
    if (!RegExp(r'^[a-zA-Z0-9-]{1,100}$').hasMatch(id))
      throw const TransferError('INVALID_ITEM', '파일 정보가 올바르지 않습니다.');
    if (!_saving.add(id))
      throw const TransferError('ALREADY_SAVING', '이미 이 파일을 저장하고 있습니다.');
    try {
      final size = (item['sizeBytes'] as num?)?.toInt();
      final hash = item['sha256'] as String?;
      if (size == null ||
          size < 0 ||
          size > maxFileBytes ||
          hash == null ||
          !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(hash)) {
        throw const TransferError('INVALID_ITEM', '파일 검증 정보가 올바르지 않습니다.');
      }
      final journalId = recordReceipt ? id : 'preview:$id';
      final prior = await store.journal(journalId);
      if (prior?['finalPath'] case final String previous) {
        final file = File(previous);
        final entry = await FileSystemEntity.type(
          file.path,
          followLinks: false,
        );
        if (entry == FileSystemEntityType.file &&
            await file.length() == size &&
            (await sha256.bind(file.openRead()).first).toString() ==
                hash.toLowerCase()) {
          await store.mark(journalId, {
            'state': 'SAVED',
            'finalPath': file.path,
          });
          if (recordReceipt)
            await api.request(
              'PUT',
              '/items/$id/receipt',
              data: {'status': 'SAVED'},
            );
          return file;
        }
      }
      await validateWindowsFolder(folder);
      final root = Directory(folder);
      if (await FileSystemEntity.type(root.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const TransferError(
          'FOLDER_ACCESS_DENIED',
          '폴더에 접근할 수 없습니다. 폴더를 다시 선택하세요.',
        );
      }
      final tempPath =
          prior?['tempPath'] as String? ??
          p.join(folder, '.baroieum-$id-${newId()}.part');
      final temp = File(
        p.dirname(tempPath) == folder
            ? tempPath
            : p.join(folder, '.baroieum-$id-${newId()}.part'),
      );
      final entity = await FileSystemEntity.type(temp.path, followLinks: false);
      if (entity != FileSystemEntityType.notFound &&
          entity != FileSystemEntityType.file) {
        throw const TransferError(
          'FOLDER_ACCESS_DENIED',
          '안전하지 않은 임시 경로입니다. 다른 폴더를 선택하세요.',
        );
      }
      final download = await api.request('POST', '/items/$id/download');
      final uri = _signedUri(download['url']);
      int offset = await temp.exists() ? await temp.length() : 0;
      String? etag = prior?['etag'] as String?;
      if (offset > size || etag == null) offset = 0;
      final tempIsVerified =
          entity == FileSystemEntityType.file &&
          offset == size &&
          (await sha256.bind(temp.openRead()).first).toString() ==
              hash.toLowerCase();
      if (!tempIsVerified) {
        if (offset == size) offset = 0;
        if (entity == FileSystemEntityType.notFound)
          await temp.create(exclusive: true);
        for (var attempt = 0; attempt < 2; attempt++) {
          final req = await api.http
              .getUrl(uri)
              .timeout(const Duration(seconds: 20));
          req.followRedirects = false;
          req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
          if (offset > 0) {
            req.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
            req.headers.set('If-Range', etag!);
          }
          final res = await req.close().timeout(const Duration(seconds: 60));
          final newTag = res.headers.value(HttpHeaders.etagHeader);
          final range = res.headers.value(HttpHeaders.contentRangeHeader);
          if (offset > 0 &&
              (res.statusCode != 206 ||
                  range != 'bytes $offset-${size - 1}/$size' ||
                  newTag != etag)) {
            if (res.statusCode != 200 &&
                res.statusCode != 206 &&
                res.statusCode != 416) {
              await res.drain<void>();
              throw ApiError(res.statusCode, 'DOWNLOAD_FAILED', '', true);
            }
            // Terminate rather than download and discard a potentially large response.
            final sub = res.listen(null);
            await sub.cancel();
            offset = 0;
            etag = null;
            continue;
          }
          if ((offset == 0 && res.statusCode != 200) ||
              (res.contentLength >= 0 && res.contentLength != size - offset)) {
            final sub = res.listen(null);
            await sub.cancel();
            throw ApiError(res.statusCode, 'DOWNLOAD_FAILED', '', true);
          }
          await store.mark(journalId, {
            'state': 'DOWNLOADING',
            'tempPath': temp.path,
            'etag': newTag,
          });
          final sink = await temp.open(
            mode: offset > 0 ? FileMode.append : FileMode.write,
          );
          var received = offset;
          try {
            await for (final chunk in res.timeout(
              const Duration(seconds: 60),
            )) {
              received += chunk.length;
              if (received > size)
                throw const TransferError(
                  'HASH_MISMATCH',
                  '수신 파일 크기가 일치하지 않습니다.',
                );
              await sink.writeFrom(chunk);
              progress['download/$id'] = size == 0 ? 1 : received / size;
              onUpdate();
            }
            await sink.flush();
          } finally {
            await sink.close();
          }
          break;
        }
      }
      if (await temp.length() != size ||
          (await sha256.bind(temp.openRead()).first).toString() !=
              hash.toLowerCase()) {
        await temp.delete();
        await store.mark(journalId, {'state': 'FAILED'});
        throw const TransferError(
          'HASH_MISMATCH',
          '수신 파일 확인값이 일치하지 않습니다. 다시 받아 주세요.',
        );
      }
      final name = item['name']?.toString() ?? '받은 파일';
      for (var n = 0; n < 10000; n++) {
        final output = File(p.join(folder, availableName(name, n)));
        if (await FileSystemEntity.type(output.path, followLinks: false) !=
            FileSystemEntityType.notFound)
          continue;
        await store.mark(journalId, {
          'state': 'VERIFIED',
          'tempPath': temp.path,
          'finalPath': output.path,
          'etag': etag,
        });
        try {
          if (Platform.isWindows) {
            await windowsChannel.invokeMethod<String>('commitVerifiedFile', {
              'temporaryPath': temp.path,
              'finalPath': output.path,
            });
          } else {
            // Reserve without overwrite on mobile; export folder is user-selected.
            await output.create(exclusive: true);
            try {
              await temp.rename(output.path);
            } catch (_) {
              await output.delete();
              rethrow;
            }
          }
        } on PlatformException catch (e) {
          if (e.code == 'FILE_EXISTS') continue;
          rethrow;
        } catch (_) {
          if (await FileSystemEntity.type(output.path, followLinks: false) !=
              FileSystemEntityType.notFound)
            continue;
          rethrow;
        }
        await store.mark(journalId, {
          'state': 'SAVED',
          'finalPath': output.path,
        });
        if (recordReceipt)
          await api.request(
            'PUT',
            '/items/$id/receipt',
            data: {'status': 'SAVED'},
          );
        return output;
      }
      throw const TransferError(
        'FOLDER_ACCESS_DENIED',
        '파일 이름을 정하지 못했습니다. 다른 폴더를 선택하세요.',
      );
    } finally {
      progress.remove('download/$id');
      _saving.remove(id);
      onUpdate();
    }
  }
}
