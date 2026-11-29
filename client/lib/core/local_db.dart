import 'package:sqlite3/sqlite3.dart';

import '../contract/contract.g.dart';
import 'models.dart';
import 'save_rules.dart';

/// 이 기기의 SQLite 저장소.
/// 대기열, 임시 경로, 해시, 마지막 오류, 수신 저널(후보 경로 포함)을 보관해
/// 앱이 다시 실행돼도 전송을 이어 가고 같은 파일을 두 번 저장하지 않게 한다.
class LocalDb {
  LocalDb(this._db) {
    _migrate();
  }

  factory LocalDb.open(String path) => LocalDb(sqlite3.open(path));
  factory LocalDb.memory() => LocalDb(sqlite3.openInMemory());

  final Database _db;

  static const _migrations = <String>[
    '''
    CREATE TABLE kv (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE devices (
      id TEXT PRIMARY KEY, label TEXT NOT NULL, platform TEXT NOT NULL, form_factor TEXT NOT NULL,
      last_seen_at TEXT, revoked_at TEXT, position INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE shortcuts (id TEXT PRIMARY KEY, device_id TEXT NOT NULL, label TEXT NOT NULL);
    CREATE TABLE transfers (
      local_id TEXT PRIMARY KEY, server_id TEXT UNIQUE, outgoing INTEGER NOT NULL, peer_device_id TEXT NOT NULL,
      shortcut_id TEXT, reply_to TEXT, created_at TEXT NOT NULL, expires_at TEXT);
    CREATE TABLE items (
      local_id TEXT PRIMARY KEY, transfer_id TEXT NOT NULL REFERENCES transfers(local_id) ON DELETE CASCADE,
      position INTEGER NOT NULL, server_id TEXT UNIQUE, kind TEXT NOT NULL,
      name TEXT, media_type TEXT, size_bytes INTEGER, sha256 TEXT, text TEXT, url TEXT, title TEXT,
      server_state TEXT, local_state TEXT NOT NULL,
      source_path TEXT, temp_path TEXT, final_path TEXT, candidate_path TEXT, target_folder TEXT,
      bytes_done INTEGER NOT NULL DEFAULT 0, etag TEXT,
      last_error_code TEXT, last_error_message TEXT, attempts INTEGER NOT NULL DEFAULT 0, next_attempt_at TEXT,
      receipt_status TEXT, receipt_pending TEXT, action_done INTEGER NOT NULL DEFAULT 0,
      auto_copy_checked INTEGER NOT NULL DEFAULT 0);
    CREATE INDEX items_transfer_idx ON items(transfer_id, position);
    CREATE INDEX items_state_idx ON items(local_state);
    -- Windows 전용: 실제 폴더 경로는 이 PC에만 있다.
    CREATE TABLE type_rules (
      id TEXT PRIMARY KEY, position INTEGER NOT NULL, kind TEXT NOT NULL,
      folder TEXT NOT NULL, real_path TEXT NOT NULL, enabled INTEGER NOT NULL DEFAULT 1);
    CREATE TABLE shortcut_folders (shortcut_id TEXT PRIMARY KEY, folder TEXT NOT NULL, real_path TEXT NOT NULL);
    ''',
  ];

  void _migrate() {
    _db.execute('PRAGMA foreign_keys = ON');
    _db.execute('PRAGMA journal_mode = WAL');
    final current = _db.select('PRAGMA user_version').first.values.first as int;
    for (var v = current; v < _migrations.length; v++) {
      _db.execute('BEGIN');
      _db.execute(_migrations[v]);
      _db.execute('PRAGMA user_version = ${v + 1}');
      _db.execute('COMMIT');
    }
  }

  T transaction<T>(T Function() body) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      final result = body();
      _db.execute('COMMIT');
      return result;
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  void close() => _db.dispose();

  // ---- 설정 ----
  String? getValue(String key) {
    final rows = _db.select('SELECT value FROM kv WHERE key = ?', [key]);
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  void setValue(String key, String? value) {
    if (value == null) {
      _db.execute('DELETE FROM kv WHERE key = ?', [key]);
    } else {
      _db.execute('INSERT INTO kv(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value', [key, value]);
    }
  }

  bool getFlag(String key, {bool fallback = false}) {
    final v = getValue(key);
    return v == null ? fallback : v == '1';
  }

  void setFlag(String key, bool value) => setValue(key, value ? '1' : '0');

  // ---- 기기·바로가기 캐시 ----
  void replaceDevices(List<DeviceInfo> devices) => transaction(() {
        _db.execute('DELETE FROM devices');
        var i = 0;
        for (final d in devices) {
          _db.execute('INSERT INTO devices(id, label, platform, form_factor, last_seen_at, revoked_at, position) VALUES (?,?,?,?,?,?,?)',
              [d.id, d.label, d.platform.wire, d.formFactor.wire, d.lastSeenAt?.toIso8601String(), d.revokedAt?.toIso8601String(), i++]);
        }
      });

  List<DeviceInfo> devices() => _db
      .select('SELECT * FROM devices ORDER BY position')
      .map((r) => DeviceInfo(
            id: r['id'] as String,
            label: r['label'] as String,
            platform: DevicePlatform.tryParse(r['platform'] as String?) ?? DevicePlatform.android,
            formFactor: FormFactor.tryParse(r['form_factor'] as String?) ?? FormFactor.phone,
            lastSeenAt: _date(r['last_seen_at']),
            revokedAt: _date(r['revoked_at']),
          ))
      .toList();

  void replaceShortcuts(List<ShortcutInfo> shortcuts) => transaction(() {
        _db.execute('DELETE FROM shortcuts');
        for (final s in shortcuts) {
          _db.execute('INSERT INTO shortcuts(id, device_id, label) VALUES (?,?,?)', [s.id, s.deviceId, s.label]);
        }
      });

  List<ShortcutInfo> shortcuts() => _db
      .select('SELECT * FROM shortcuts ORDER BY label')
      .map((r) => ShortcutInfo(id: r['id'] as String, deviceId: r['device_id'] as String, label: r['label'] as String))
      .toList();

  // ---- 전송 ----
  void insertTransfer(LocalTransfer t, List<LocalItem> items) => transaction(() {
        _db.execute(
            'INSERT INTO transfers(local_id, server_id, outgoing, peer_device_id, shortcut_id, reply_to, created_at, expires_at) VALUES (?,?,?,?,?,?,?,?)',
            [t.localId, t.serverId, t.outgoing ? 1 : 0, t.peerDeviceId, t.shortcutId, t.replyTo, t.createdAt.toUtc().toIso8601String(), t.expiresAt?.toUtc().toIso8601String()]);
        var pos = 0;
        for (final i in items) {
          _insertItem(i, pos++);
        }
      });

  void _insertItem(LocalItem i, int position) {
    _db.execute(
        '''INSERT INTO items(local_id, transfer_id, position, server_id, kind, name, media_type, size_bytes, sha256, text, url, title,
             server_state, local_state, source_path, receipt_status, auto_copy_checked)
           VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)''',
        [
          i.localId, i.transferId, position, i.serverId, i.kind.wire, i.name, i.mediaType, i.sizeBytes, i.sha256, i.text, i.url, i.title,
          i.serverState?.wire, i.localState.name, i.sourcePath, i.receiptStatus?.wire, 0,
        ]);
  }

  LocalTransfer? transferByServerId(String serverId) {
    final rows = _db.select('SELECT * FROM transfers WHERE server_id = ?', [serverId]);
    return rows.isEmpty ? null : _transfer(rows.first);
  }

  LocalTransfer? transfer(String localId) {
    final rows = _db.select('SELECT * FROM transfers WHERE local_id = ?', [localId]);
    return rows.isEmpty ? null : _transfer(rows.first);
  }

  /// 최신순 목록. [outgoing] 이 null 이면 모두.
  List<LocalTransfer> transfers({bool? outgoing, int limit = 200}) {
    final rows = outgoing == null
        ? _db.select('SELECT * FROM transfers ORDER BY created_at DESC LIMIT ?', [limit])
        : _db.select('SELECT * FROM transfers WHERE outgoing = ? ORDER BY created_at DESC LIMIT ?', [outgoing ? 1 : 0, limit]);
    return rows.map(_transfer).toList();
  }

  LocalTransfer _transfer(Row r) => LocalTransfer(
        localId: r['local_id'] as String,
        serverId: r['server_id'] as String?,
        outgoing: (r['outgoing'] as int) == 1,
        peerDeviceId: r['peer_device_id'] as String,
        shortcutId: r['shortcut_id'] as String?,
        replyTo: r['reply_to'] as String?,
        createdAt: DateTime.parse(r['created_at'] as String),
        expiresAt: _date(r['expires_at']),
        items: itemsOf(r['local_id'] as String),
      );

  List<LocalItem> itemsOf(String transferId) =>
      _db.select('SELECT * FROM items WHERE transfer_id = ? ORDER BY position', [transferId]).map(_item).toList();

  LocalItem? item(String localId) {
    final rows = _db.select('SELECT * FROM items WHERE local_id = ?', [localId]);
    return rows.isEmpty ? null : _item(rows.first);
  }

  LocalItem? itemByServerId(String serverId) {
    final rows = _db.select('SELECT * FROM items WHERE server_id = ?', [serverId]);
    return rows.isEmpty ? null : _item(rows.first);
  }

  LocalItem _item(Row r) => LocalItem(
        localId: r['local_id'] as String,
        transferId: r['transfer_id'] as String,
        serverId: r['server_id'] as String?,
        kind: ItemKind.tryParse(r['kind'] as String?) ?? ItemKind.file,
        name: r['name'] as String?,
        mediaType: r['media_type'] as String?,
        sizeBytes: r['size_bytes'] as int?,
        sha256: r['sha256'] as String?,
        text: r['text'] as String?,
        url: r['url'] as String?,
        title: r['title'] as String?,
        serverState: ItemState.tryParse(r['server_state'] as String?),
        localState: LocalState.parse(r['local_state'] as String),
        sourcePath: r['source_path'] as String?,
        tempPath: r['temp_path'] as String?,
        finalPath: r['final_path'] as String?,
        candidatePath: r['candidate_path'] as String?,
        targetFolder: r['target_folder'] as String?,
        bytesDone: r['bytes_done'] as int,
        etag: r['etag'] as String?,
        lastErrorCode: r['last_error_code'] as String?,
        lastErrorMessage: r['last_error_message'] as String?,
        attempts: r['attempts'] as int,
        nextAttemptAt: _date(r['next_attempt_at']),
        receiptStatus: ReceiptStatus.tryParse(r['receipt_status'] as String?),
        receiptPending: r['receipt_pending'] as String?,
        actionDone: (r['action_done'] as int) == 1,
      );

  void setTransferServer(String localId, String serverId, DateTime? expiresAt) => _db.execute(
      'UPDATE transfers SET server_id = ?, expires_at = ? WHERE local_id = ?', [serverId, expiresAt?.toUtc().toIso8601String(), localId]);

  void setTransferExpiry(String localId, DateTime? expiresAt) =>
      _db.execute('UPDATE transfers SET expires_at = ? WHERE local_id = ?', [expiresAt?.toUtc().toIso8601String(), localId]);

  /// 항목의 일부 열만 바꾼다. 값이 null 인 키는 NULL 로 저장한다.
  void updateItem(String localId, Map<String, Object?> columns) {
    if (columns.isEmpty) return;
    final sets = columns.keys.map((k) => '$k = ?').join(', ');
    _db.execute('UPDATE items SET $sets WHERE local_id = ?', [...columns.values, localId]);
  }

  void setItemState(String localId, LocalState state, {String? errorCode, String? errorMessage}) => updateItem(localId, {
        'local_state': state.name,
        'last_error_code': errorCode,
        'last_error_message': errorMessage,
      });

  /// 일할 차례가 된 항목들([states] 중 하나이고 재시도 시각이 지난 것)
  List<LocalItem> itemsInStates(List<LocalState> states, {required bool outgoing}) {
    final marks = List.filled(states.length, '?').join(',');
    return _db
        .select(
            '''SELECT i.* FROM items i JOIN transfers t ON t.local_id = i.transfer_id
               WHERE t.outgoing = ? AND i.local_state IN ($marks) ORDER BY t.created_at, i.position''',
            [outgoing ? 1 : 0, ...states.map((s) => s.name)])
        .map(_item)
        .toList();
  }

  List<LocalItem> itemsWithPendingReceipt() =>
      _db.select('SELECT * FROM items WHERE receipt_pending IS NOT NULL AND server_id IS NOT NULL').map(_item).toList();

  /// 서버에서 받은 전송을 반영한다(받은 전송은 없으면 만들고, 있으면 서버 상태만 갱신).
  /// 이미 받은 항목의 로컬 상태는 건드리지 않으므로 같은 이벤트를 다시 받아도 다시 저장하지 않는다.
  /// 새로 생긴 받은 항목의 local_id 목록을 돌려준다.
  List<String> applyServerTransfer(Map<String, dynamic> t, {required String selfDeviceId}) => transaction(() {
        final serverId = t['transferId'] as String;
        final outgoing = t['senderDeviceId'] == selfDeviceId;
        final created = <String>[];
        var local = transferByServerId(serverId);
        if (local == null && outgoing) {
          // 보낸 전송은 clientRequestId 가 로컬 ID다(서버 응답을 못 받고 끊긴 경우의 연결).
          local = transfer(t['clientRequestId'] as String);
          if (local != null) setTransferServer(local.localId, serverId, _date(t['expiresAt']));
        }
        if (local == null) {
          if (outgoing) return created; // 이 기기의 기록에 없는 보낸 전송(재설치 등)은 목록에 만들지 않는다
          _db.execute(
              'INSERT INTO transfers(local_id, server_id, outgoing, peer_device_id, shortcut_id, reply_to, created_at, expires_at) VALUES (?,?,?,?,?,?,?,?)',
              [serverId, serverId, 0, t['senderDeviceId'], t['shortcutId'], t['replyToTransferId'], t['createdAt'], t['expiresAt']]);
        } else {
          setTransferExpiry(local.localId, _date(t['expiresAt']));
        }
        final localTransferId = local?.localId ?? serverId;
        var pos = 0;
        for (final raw in (t['items'] as List).cast<Map<String, dynamic>>()) {
          final itemServerId = raw['id'] as String;
          final receipt = raw['receipt'] as Map<String, dynamic>?;
          final state = raw['state'] as String;
          var existing = itemByServerId(itemServerId);
          if (existing == null && outgoing) {
            existing = item(raw['clientItemId'] as String);
            if (existing != null) updateItem(existing.localId, {'server_id': itemServerId});
          }
          if (existing == null) {
            if (outgoing) {
              pos++;
              continue;
            }
            final kind = ItemKind.tryParse(raw['kind'] as String?) ?? ItemKind.file;
            final isFile = kind != ItemKind.url && kind != ItemKind.text;
            final localState = state == 'READY'
                ? LocalState.pending
                : (state == 'EXPIRED' ? LocalState.expired : (state == 'CANCELED' ? LocalState.canceled : (state == 'FAILED' ? LocalState.failed : LocalState.queued)));
            _db.execute(
                '''INSERT INTO items(local_id, transfer_id, position, server_id, kind, name, media_type, size_bytes, sha256, text, url, title, server_state, local_state)
                   VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)''',
                [itemServerId, localTransferId, pos, itemServerId, kind.wire, raw['name'], raw['mediaType'], raw['sizeBytes'], raw['sha256'], raw['text'], raw['url'], raw['title'], state, localState.name]);
            if (state == 'READY' || !isFile) created.add(itemServerId);
          } else {
            final cols = <String, Object?>{'server_state': state};
            if (outgoing) {
              cols['receipt_status'] = receipt?['status'];
              if (state == 'READY' && (existing.localState == LocalState.uploading || existing.localState == LocalState.completing)) {
                cols['local_state'] = LocalState.sent.name;
              }
            } else {
              // 받는 쪽: 아직 올라오는 중이던 항목이 READY 가 되면 받을 차례로 바꾼다.
              if (state == 'READY' && existing.localState == LocalState.queued) {
                cols['local_state'] = LocalState.pending.name;
                created.add(existing.localId);
              }
              if ((state == 'EXPIRED' || state == 'CANCELED' || state == 'FAILED') &&
                  const [LocalState.queued, LocalState.pending, LocalState.manual, LocalState.failed, LocalState.downloading].contains(existing.localState)) {
                cols['local_state'] = state == 'EXPIRED' ? LocalState.expired.name : (state == 'CANCELED' ? LocalState.canceled.name : LocalState.failed.name);
              }
              // 만료돼 서버가 지운 내용은 받은 사본이 있을 때만 남긴다(텍스트·링크는 받은 그대로 보관).
            }
            updateItem(existing.localId, cols);
          }
          pos++;
        }
        return created;
      });

  /// 자동 복사 대상(아직 한 번도 검토하지 않은 받은 텍스트). 검토 표시는 호출 즉시 남긴다.
  List<LocalItem> takeUncheckedTexts() => transaction(() {
        final rows = _db
            .select('''SELECT i.* FROM items i JOIN transfers t ON t.local_id = i.transfer_id
                       WHERE t.outgoing = 0 AND i.kind = 'TEXT' AND i.auto_copy_checked = 0 ORDER BY t.created_at, i.position''')
            .map(_item)
            .toList();
        _db.execute("UPDATE items SET auto_copy_checked = 1 WHERE kind = 'TEXT' AND auto_copy_checked = 0");
        return rows;
      });

  void deleteTransfer(String localId) => _db.execute('DELETE FROM transfers WHERE local_id = ?', [localId]);

  // ---- Windows 저장 규칙 ----
  List<TypeRule> typeRules() => _db
      .select('SELECT * FROM type_rules ORDER BY position')
      .map((r) => TypeRule(
            id: r['id'] as String,
            kind: ItemKind.tryParse(r['kind'] as String?) ?? ItemKind.file,
            folder: r['folder'] as String,
            realPath: r['real_path'] as String,
            enabled: (r['enabled'] as int) == 1,
          ))
      .toList();

  void saveTypeRules(List<TypeRule> rules) => transaction(() {
        _db.execute('DELETE FROM type_rules');
        var i = 0;
        for (final r in rules) {
          _db.execute('INSERT INTO type_rules(id, position, kind, folder, real_path, enabled) VALUES (?,?,?,?,?,?)',
              [r.id, i++, r.kind.wire, r.folder, r.realPath, r.enabled ? 1 : 0]);
        }
      });

  Map<String, ApprovedFolder> shortcutFolders() => {
        for (final r in _db.select('SELECT * FROM shortcut_folders'))
          r['shortcut_id'] as String: ApprovedFolder(r['folder'] as String, r['real_path'] as String),
      };

  void setShortcutFolder(String shortcutId, ApprovedFolder? folder) {
    if (folder == null) {
      _db.execute('DELETE FROM shortcut_folders WHERE shortcut_id = ?', [shortcutId]);
    } else {
      _db.execute(
          'INSERT INTO shortcut_folders(shortcut_id, folder, real_path) VALUES (?,?,?) ON CONFLICT(shortcut_id) DO UPDATE SET folder = excluded.folder, real_path = excluded.real_path',
          [shortcutId, folder.folder, folder.realPath]);
    }
  }

  ApprovedFolder? defaultFolder() {
    final folder = getValue('default_folder');
    final real = getValue('default_folder_real');
    return folder == null || real == null ? null : ApprovedFolder(folder, real);
  }

  void setDefaultFolder(ApprovedFolder? folder) {
    setValue('default_folder', folder?.folder);
    setValue('default_folder_real', folder?.realPath);
  }

  /// 설정과 아직 수동 저장을 기다리는 수신 항목을 함께 반영한다.
  /// 이미 저장했거나 만료된 파일, 보낸 파일은 다시 받지 않는다.
  void configureAutoSave(bool enabled, {ApprovedFolder? folder}) => transaction(() {
        if (folder != null) setDefaultFolder(folder);
        if (enabled && defaultFolder() == null) {
          throw StateError('자동 저장은 승인한 기본 폴더가 필요합니다.');
        }
        setFlag('auto_save', enabled);
        if (enabled) {
          _db.execute(
            """UPDATE items
               SET local_state = ?, attempts = 0, next_attempt_at = NULL,
                   last_error_code = NULL, last_error_message = NULL
               WHERE local_state = ? AND transfer_id IN
                 (SELECT local_id FROM transfers WHERE outgoing = 0)""",
            [LocalState.pending.name, LocalState.manual.name],
          );
        }
      });

  /// 모든 로컬 기록을 지운다(연결 초기화). 기기에 저장한 파일은 지우지 않는다.
  void wipe() => transaction(() {
        for (final table in ['items', 'transfers', 'devices', 'shortcuts', 'kv', 'type_rules', 'shortcut_folders']) {
          _db.execute('DELETE FROM $table');
        }
      });
}

DateTime? _date(Object? v) => v is String ? DateTime.parse(v) : null;
