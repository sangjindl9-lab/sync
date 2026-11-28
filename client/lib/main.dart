import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:path/path.dart' as p;
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'pdf_workbench.dart';
import 'transfer_rules.dart';
import 'transfers.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BaroApp());
}

class BaroApp extends StatelessWidget {
  const BaroApp({super.key, this.home});
  final Widget? home;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '바로동기화',
    locale: const Locale('ko'),
    supportedLocales: const [Locale('ko'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff006c61)),
      useMaterial3: true,
    ),
    home: home ?? const DeviceHome(),
  );
}

class DeviceHome extends StatefulWidget {
  const DeviceHome({super.key, this.openStore});
  final Future<ClientStore> Function()? openStore;
  @override
  State<DeviceHome> createState() => _DeviceHomeState();
}

class _DeviceHomeState extends State<DeviceHome> with WidgetsBindingObserver {
  final api = RelayApi();
  ClientStore? store;
  TransferEngine? engine;
  Timer? timer;
  bool loading = true, busy = false, syncing = false, foreground = true;
  bool autoSave = false, autoCopy = false, largeText = false;
  bool keepInTray = false, startOnLogin = false;
  String? initError, syncError, shareError, folder, inboxCursor;
  final sessionStarted = DateTime.now().toUtc();
  String filter = '전체';
  int page = 0;
  List<Json> devices = [],
      inbox = [],
      jobs = [],
      shares = [],
      pairing = [],
      shortcuts = [];
  Json? focused;
  final Map<String, String> saveErrors = {};
  List<Json> get peers => devices
      .where((d) => d['id'] != api.deviceId && d['revokedAt'] == null)
      .toList();
  String get platform =>
      Platform.isWindows ? 'windows' : (Platform.isIOS ? 'ios' : 'android');
  bool get wide => MediaQuery.sizeOf(context).width >= 780;
  String get shape => Platform.isWindows
      ? 'desktop'
      : (MediaQuery.sizeOf(context).shortestSide >= 600 ? 'tablet' : 'phone');
  String get fallbackLabel => Platform.isWindows
      ? '내 Windows PC'
      : (shape == 'tablet' ? '내 태블릿' : '내 휴대폰');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (Platform.isAndroid || Platform.isIOS) {
      sharedChannel.setMethodCallHandler((call) async {
        if (call.method == 'sharesAvailable') unawaited(_sync());
      });
    }
    unawaited(_init());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (Platform.isAndroid || Platform.isIOS)
      sharedChannel.setMethodCallHandler(null);
    timer?.cancel();
    api.http.close(force: true);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground || (Platform.isWindows && keepInTray)) unawaited(_sync());
  }

  Future<void> _init() async {
    if (mounted)
      setState(() {
        loading = true;
        initError = null;
      });
    try {
      await api.load();
      final opened = await (widget.openStore ?? ClientStore.open)();
      store = opened;
      folder = await opened.get('receiveFolder');
      autoSave = await opened.get('autoSave') == '1';
      autoCopy = await opened.get('autoCopy') == '1';
      largeText = await opened.get('largeText') == '1';
      if (Platform.isWindows) {
        final flags = await windowsChannel.invokeMapMethod<String, bool>(
          'getWindowPreferences',
        );
        keepInTray = flags?['keepInTray'] ?? false;
        startOnLogin = flags?['startOnLogin'] ?? false;
      }
      final savedShortcuts = await opened.get('shortcuts');
      if (savedShortcuts != null) loadRules(savedShortcuts);
      engine = TransferEngine(
        api,
        opened,
        onUpdate: () {
          if (mounted) setState(() {});
          unawaited(_jobs());
        },
      );
      timer?.cancel();
      timer = Timer.periodic(const Duration(seconds: 8), (_) {
        if (foreground || (Platform.isWindows && keepInTray))
          unawaited(_sync());
      });
    } catch (e) {
      initError = errorLabel(e);
    }
    if (mounted) setState(() => loading = false);
    unawaited(_sync());
  }

  Future<void> _jobs() async {
    if (store == null) return;
    try {
      final list = await store!.jobs();
      if (mounted) setState(() => jobs = list);
    } catch (_) {
      /* refresh on next poll */
    }
  }

  Future<void> _sync() async {
    if (syncing || store == null || engine == null) return;
    syncing = true;
    try {
      try {
        final pending = await engine!.readShares();
        if (mounted)
          setState(() {
            shares = pending;
            shareError = null;
          });
      } on PlatformException {
        if (mounted)
          setState(
            () => shareError = '공유 목록을 불러오지 못했습니다. 앱에서 직접 파일을 선택할 수 있습니다.',
          );
      }
      await _jobs();
      if (api.deviceId == null) return;
      final d = await api.request('GET', '/devices');
      final requests = await api.request('GET', '/pairing/requests');
      String? cursor = inboxCursor;
      final index = {
        if (cursor != null)
          for (final item in inbox) item['id'] as String: item,
      };
      for (var n = 0; n < 20; n++) {
        final reply = await api.request(
          'GET',
          '/inbox${cursor == null ? '' : '?cursor=${Uri.encodeQueryComponent(cursor)}'}',
        );
        for (final item in jsonRows(reply['items'])) {
          index[item['id'] as String] = item;
        }
        final next = reply['cursor']?.toString();
        if (next == null || next == cursor) break;
        cursor = next;
        if (reply['hasMore'] != true) break;
      }
      final items = index.values.toList()
        ..sort(
          (a, b) => (b['createdAt'] as String? ?? '').compareTo(
            a['createdAt'] as String? ?? '',
          ),
        );
      if (items.length > 500) items.removeRange(500, items.length);
      if (!mounted) return;
      setState(() {
        devices = jsonRows(d['devices']);
        pairing = jsonRows(requests['requests']);
        inbox = items;
        inboxCursor = cursor;
        syncError = null;
        if (focused case final Json selected) {
          final match = items.where((i) => i['id'] == selected['id']);
          if (match.isNotEmpty) focused = match.first;
        }
      });
      unawaited(engine!.runPending());
      unawaited(_refreshOutgoing());
      if (Platform.isWindows) await _windowsAutomatic(items);
    } catch (e) {
      if (mounted) setState(() => syncError = errorLabel(e));
    } finally {
      syncing = false;
    }
  }

  bool refreshingOutgoing = false;
  Future<void> _refreshOutgoing() async {
    if (refreshingOutgoing || page != 2) return;
    refreshingOutgoing = true;
    try {
      for (final job
          in jobs
              .where(
                (j) =>
                    j['transferId'] != null &&
                    const {'READY', 'PARTIAL'}.contains(j['state']),
              )
              .take(8)) {
        final status = await api.request(
          'GET',
          '/transfers/${job['transferId']}',
        );
        final cached = {
          for (final item in jsonRows(job['remoteItems'])) item['id']: item,
        };
        job['remoteItems'] = [
          for (final item in jsonRows(status['items']))
            {...?(cached[item['id']]), ...item},
        ];
        await store!.updateJob(job);
      }
      if (mounted) setState(() {});
    } catch (_) {
      /* optional status refresh */
    } finally {
      refreshingOutgoing = false;
    }
  }

  Future<void> _windowsAutomatic(List<Json> items) async {
    final watermark = await store!.get('clipboardWatermark');
    for (final item in items.reversed) {
      if (item['state'] != 'READY') continue;
      final id = item['id'] as String;
      if (item['kind'] == 'TEXT' && autoCopy && watermark != null) {
        final timestamp = DateTime.tryParse(
          item['createdAt']?.toString() ?? '',
        );
        final since = DateTime.tryParse(watermark);
        if (timestamp == null ||
            since == null ||
            !timestamp.isAfter(since) ||
            !timestamp.isAfter(sessionStarted))
          continue;
        if (await store!.journal('clipboard:$id') == null) {
          await store!.mark('clipboard:$id', {'state': 'ATTEMPTED'});
          try {
            await Clipboard.setData(
              ClipboardData(text: item['text'] as String),
            );
            await _recordAction(item, 'COPIED');
          } catch (_) {
            saveErrors[id] = '자동 복사하지 못했습니다. 복사 버튼을 사용해 주세요.';
          }
        }
      }
      if (item['kind'] == 'FILE' &&
          autoSave &&
          item['receiptStatus'] != 'SAVED' &&
          !saveErrors.containsKey(id)) {
        try {
          final target = _resolveFolder(item);
          if (target != null) {
            await engine!.save(item, target);
            item['receiptStatus'] = 'SAVED';
          }
        } catch (e) {
          saveErrors[id] = errorLabel(e);
        }
      }
    }
    if (mounted) setState(() {});
  }

  void loadRules(String value) {
    // The persisted list is encoded by the local rule editor, never sent as a folder path.
    shortcuts = value.split('\n').where((line) => line.isNotEmpty).map((line) {
      final f = line.split('\t').map(Uri.decodeComponent).toList();
      return <String, dynamic>{
        'id': f[0],
        'label': f[1],
        'folder': f[2],
        'type': f[3],
      };
    }).toList();
  }

  Future<void> persistRules() => store!.set(
    'shortcuts',
    shortcuts
        .map(
          (d) => [
            'id',
            'label',
            'folder',
            'type',
          ].map((k) => Uri.encodeComponent(d[k] as String)).join('\t'),
        )
        .join('\n'),
  );
  String? _resolveFolder(Json item) {
    if (item['shortcutId'] case final String id) {
      for (final rule in shortcuts) {
        if (rule['id'] == id) return rule['folder'] as String;
      }
      throw const TransferError(
        'FOLDER_ACCESS_DENIED',
        '이 바로가기의 폴더가 삭제되었습니다. 폴더를 직접 선택하세요.',
      );
    }
    for (final rule in shortcuts) {
      final type = rule['type'] as String;
      if (type.isNotEmpty &&
          (item['mediaType']?.toString().startsWith(type) ?? false))
        return rule['folder'] as String;
    }
    return folder;
  }

  void _toast(String value) {
    if (mounted)
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(value)));
  }

  Future<void> act(Future<void> Function() work, {bool refresh = true}) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await work();
      if (refresh) unawaited(_sync());
    } catch (e) {
      _toast(errorLabel(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<String?> _entry(
    String title,
    String field, {
    String initial = '',
    int lines = 1,
    int maxLength = 64,
    bool obscure = false,
  }) async {
    final edit = TextEditingController(text: initial);
    final result = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: edit,
          autofocus: true,
          maxLength: maxLength,
          maxLines: lines,
          obscureText: obscure,
          autocorrect: !obscure,
          enableSuggestions: !obscure,
          decoration: InputDecoration(
            labelText: field,
            border: const OutlineInputBorder(),
          ),
          onSubmitted: lines == 1 ? (v) => Navigator.pop(dialog, v) : null,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, edit.text),
            child: const Text('확인'),
          ),
        ],
      ),
    );
    // TextField can remain mounted during route exit animation.
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 350), edit.dispose),
    );
    return result;
  }

  Future<void> _register() async {
    final label = await _entry('첫 기기로 시작', '기기 이름', initial: fallbackLabel);
    if (label == null || label.trim().isEmpty || !mounted) return;
    final formFactor = shape;
    const pilotEnrollmentCode = String.fromEnvironment('PILOT_ENROLLMENT_CODE');
    await act(() async {
      final publicKey = await api.publicKey();
      Future<Json> createGroup(String code) => api.request(
        'POST',
        '/groups',
        auth: false,
        data: {
          'publicKey': publicKey,
          'platform': platform,
          'formFactor': formFactor,
          'label': label.trim(),
          if (code.isNotEmpty) 'enrollmentCode': code,
        },
      );
      Json result;
      try {
        result = await createGroup(pilotEnrollmentCode);
      } on ApiError catch (error) {
        if (error.code != 'PILOT_ENROLLMENT_REQUIRED') rethrow;
        if (!mounted) return;
        final code = await _entry(
          '테스트 참가',
          '받은 테스트 참가 코드',
          obscure: true,
          maxLength: 128,
        );
        if (code == null || code.trim().isEmpty) return;
        result = await createGroup(code.trim());
      }
      await api.useDevice(result['deviceId'] as String);
      if (mounted) setState(() {});
    });
  }

  Future<void> _pair() async {
    final mobile = Platform.isAndroid || Platform.isIOS;
    final method = mobile
        ? await showDialog<String>(
            context: context,
            builder: (dialog) => SimpleDialog(
              title: const Text('기기 연결하기'),
              children: [
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(dialog, 'qr'),
                  child: const ListTile(
                    leading: Icon(Icons.qr_code_scanner),
                    title: Text('카메라로 QR 스캔'),
                  ),
                ),
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(dialog, 'code'),
                  child: const ListTile(
                    leading: Icon(Icons.keyboard),
                    title: Text('코드 직접 입력'),
                  ),
                ),
              ],
            ),
          )
        : 'code';
    if (!mounted || method == null) return;
    final code = method == 'qr'
        ? await Navigator.of(context).push<String>(
            MaterialPageRoute(builder: (_) => const _ScanPairCode()),
          )
        : await _entry('기기 연결하기', '8자리 코드 또는 QR 링크', maxLength: 600);
    if (code == null || code.trim().isEmpty || !mounted) return;
    final label = await _entry(
      '이 기기를 알아보기 쉽게',
      '기기 이름',
      initial: fallbackLabel,
    );
    if (label == null || label.trim().isEmpty || !mounted) return;
    final formFactor = shape;
    await act(() async {
      final value = code.trim();
      final uri = Uri.tryParse(value);
      final secret = uri?.scheme == 'baroieum' && uri?.host == 'pair'
          ? uri?.queryParameters['secret']
          : null;
      final reply = await api.request(
        'POST',
        '/pairing/requests',
        auth: false,
        data: {
          if (secret != null) 'secret': secret else 'code': value.toUpperCase(),
          'publicKey': await api.publicKey(),
          'platform': platform,
          'formFactor': formFactor,
          'label': label.trim(),
          'installationId': await api.publicKey(),
        },
      );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => _PairWait(api: api, reply: reply),
      );
      if (mounted) setState(() {});
    });
  }

  Future<void> _invite() async {
    await act(() async {
      final result = await api.request('POST', '/pairing/invites');
      if (!mounted) return;
      final qr = Uri(
        scheme: 'baroieum',
        host: 'pair',
        queryParameters: {'secret': result['secret'] as String},
      ).toString();
      await showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('새 기기 연결'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                label: '기기 연결 QR 코드',
                image: true,
                child: QrImageView(
                  data: qr,
                  size: 180,
                  backgroundColor: Colors.white,
                ),
              ),
              SelectableText(
                result['code'].toString(),
                style: Theme.of(context).textTheme.headlineLarge,
              ),
              const Text(
                '새 기기에 8자리 코드를 입력하거나 QR을 읽고, 양쪽 화면의 확인 숫자가 같은지 확인하세요. 코드는 5분 후 만료됩니다.',
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('닫기'),
            ),
          ],
        ),
      );
    });
  }

  Future<Json?> _target(Iterable<Json> candidates) async {
    final list = candidates.toList();
    if (list.isEmpty) {
      setState(() => page = 3);
      _toast('연결된 대상 기기가 없습니다. 기기 연결부터 진행해 주세요.');
      return null;
    }
    if (list.length == 1) return list.first;
    final last = await store!.get('lastTarget');
    if (!mounted) return null;
    if (last != null)
      list.sort(
        (a, b) => (a['id'] == last ? 0 : 1).compareTo(b['id'] == last ? 0 : 1),
      );
    return showDialog<Json>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: const Text('보낼 기기 고르기'),
        children: [
          for (final device in list)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, device),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  '${device['label']}${device['id'] == last ? ' (최근)' : ''}',
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _compose({
    String? type,
    List<Json>? initial,
    Json? replyItem,
    Json? preset,
  }) async {
    final candidates = peers
        .where(
          (d) => switch (type) {
            'windows' => d['platform'] == 'windows',
            'tablet' =>
              d['formFactor'] == 'tablet' ||
                  RegExp(
                    '태블릿|ipad|tablet',
                    caseSensitive: false,
                  ).hasMatch(d['label']?.toString() ?? ''),
            _ => true,
          },
        )
        .toList();
    var recipient = preset ?? await _target(candidates);
    if (!mounted || recipient == null) return;
    if (recipient['platform'] == 'windows') {
      try {
        final data = await api.request(
          'GET',
          '/devices/${recipient['id']}/shortcuts',
        );
        recipient = {...recipient, 'shortcuts': data['shortcuts']};
      } catch (e) {
        _toast('저장 바로가기를 불러오지 못했습니다. 기본 전송은 가능합니다.');
      }
    }
    if (!mounted) return;
    final Json selected = recipient!;
    final result = await showDialog<_Draft>(
      context: context,
      builder: (_) => _Compose(recipient: selected, initial: initial ?? []),
    );
    if (!mounted || result == null) return;
    await act(() async {
      await engine!.queue(
        selected['id'] as String,
        result.items,
        shortcutId: result.shortcutId,
        replyToTransferId: replyItem?['transferId'] as String?,
      );
      await store!.set('lastTarget', selected['id'] as String);
      if (mounted) setState(() => page = 2);
      _toast('보낼 목록에 추가했습니다.');
    });
  }

  Future<void> _chooseFolder() async {
    final chosen = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '받은 파일을 저장할 폴더 선택',
    );
    if (chosen != null) {
      await validateWindowsFolder(chosen);
      await store!.set('receiveFolder', chosen);
      if (mounted) setState(() => folder = chosen);
    }
  }

  Future<void> _toggleSave(bool value) async {
    if (value && folder == null) {
      final candidate = await windowsChannel.invokeMethod<String>(
        'defaultReceiveFolder',
      );
      if (!mounted) return;
      final okay = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('자동 저장 폴더 만들기'),
          content: Text(candidate ?? '기본 폴더를 가져오지 못했습니다. 직접 선택하세요.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('직접 선택'),
            ),
            if (candidate != null)
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('이 폴더 사용'),
              ),
          ],
        ),
      );
      if (okay == true && candidate != null) {
        await validateWindowsFolder(candidate, create: true);
        await store!.set('receiveFolder', candidate);
        folder = candidate;
      } else {
        await _chooseFolder();
      }
      if (folder == null) return;
    }
    await store!.set('autoSave', value ? '1' : '0');
    if (mounted) setState(() => autoSave = value);
  }

  Future<void> _toggleCopy(bool value) async {
    if (value)
      await store!.set(
        'clipboardWatermark',
        DateTime.now().toUtc().toIso8601String(),
      );
    await store!.set('autoCopy', value ? '1' : '0');
    if (mounted) setState(() => autoCopy = value);
  }

  Future<void> _addRule() async {
    final label = await _entry('저장 바로가기 추가', '이름', initial: '영수증 보내기');
    if (label == null || label.trim().isEmpty || !mounted) return;
    final target = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '이 바로가기의 받은 파일 폴더',
    );
    if (target == null || !mounted) return;
    await validateWindowsFolder(target);
    if (!mounted) return;
    final type = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('자동 분류 조건'),
        children: [
          for (final option in {
            '': '바로가기에서만 사용',
            'image/': '사진',
            'video/': '동영상',
            'application/pdf': 'PDF',
          }.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, option.key),
              child: Text(option.value),
            ),
        ],
      ),
    );
    if (type == null || !mounted) return;
    shortcuts.add({
      'id': newId(),
      'label': label.trim(),
      'folder': target,
      'type': type,
    });
    await persistRules();
    await _publishRules();
    if (mounted) setState(() {});
  }

  Future<void> _publishRules() async {
    final id = api.deviceId;
    if (id == null) return;
    await api.request(
      'PUT',
      '/devices/$id/shortcuts',
      data: {
        'shortcuts': [
          for (final rule in shortcuts)
            {'id': rule['id'], 'label': rule['label']},
        ],
      },
    );
  }

  Future<void> _manualSave(Json item, {bool useRule = false}) async {
    await act(() async {
      final id = item['id'].toString();
      try {
        final dest = useRule
            ? _resolveFolder(item)
            : await FilePicker.platform.getDirectoryPath(
                dialogTitle: '저장할 폴더 선택',
              );
        if (dest == null) return;
        saveErrors.remove(id);
        final out = await engine!.save(item, dest);
        if (mounted) setState(() => item['receiptStatus'] = 'SAVED');
        _toast('${p.basename(out.path)} 저장됨');
      } catch (e) {
        saveErrors[id] = errorLabel(e);
        rethrow;
      }
    });
  }

  Future<void> _openLink(Json item) async {
    final uri = webUri(item['url']?.toString() ?? '');
    if (uri == null) {
      _toast('열 수 없는 링크입니다.');
      return;
    }
    await act(() async {
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        throw const TransferError('OPEN_FAILED', '브라우저에서 주소를 열지 못했습니다.');
      }
    }, refresh: false);
  }

  Future<void> _copy(Json item) async {
    await act(() async {
      await Clipboard.setData(
        ClipboardData(text: item['text']?.toString() ?? ''),
      );
      _toast('텍스트를 복사했습니다.');
      await _recordAction(item, 'COPIED');
    }, refresh: false);
  }

  Future<void> _recordAction(Json item, String action) async {
    try {
      await api.request(
        'PUT',
        '/items/${item['id']}/receipt',
        data: {'status': action},
      );
      if (mounted) setState(() => item['receiptStatus'] = action);
    } catch (_) {
      /* successful local action remains successful if receipt is offline */
    }
  }

  Future<void> _openPdf(Json item) async {
    if ((item['sizeBytes'] as num? ?? 0) > 32 * 1024 * 1024) {
      _toast('32MB를 넘는 PDF는 기기에 먼저 저장해 주세요.');
      return;
    }
    File? file;
    await act(() async {
      final dir = await Directory(
        p.join(store!.root.path, 'pdf-original'),
      ).create(recursive: true);
      file = await engine!.save(item, dir.path, recordReceipt: false);
    }, refresh: false);
    if (!mounted || file == null) return;
    final result = await Navigator.of(context).push<File>(
      MaterialPageRoute(
        builder: (_) => PdfWorkbench(
          source: file!,
          workDir: store!.root,
          originalName: item['name']?.toString() ?? '문서.pdf',
        ),
      ),
    );
    if (!mounted || result == null) return;
    final origins = peers.where((d) => d['id'] == item['senderId']);
    if (origins.isEmpty) _toast('보낸 기기가 연결 해제됐습니다. 다른 기기로 보내거나 저장하세요.');
    final send = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('서명본 준비 완료'),
        children: [
          if (origins.isNotEmpty)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, 'reply'),
              child: const Text('보낸 기기로 회신'),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(c, 'other'),
            child: const Text('다른 내 기기에 보내기'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(c, 'save'),
            child: const Text('기기에 따로 저장'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    final displayName = safeName(
      '${p.basenameWithoutExtension(item['name']?.toString() ?? '문서.pdf')}_서명.pdf',
    );
    if (send == 'save') {
      await act(() async {
        final dir = await FilePicker.platform.getDirectoryPath(
          dialogTitle: '서명본 저장 폴더',
        );
        if (dir == null) return;
        await exportPdfCopy(result, dir, displayName);
        _toast('서명본을 저장했습니다. 원본은 변경되지 않았습니다.');
      }, refresh: false);
    } else if (send == 'reply' || send == 'other') {
      await _compose(
        initial: [
          {
            'kind': 'FILE',
            'path': result.path,
            'name': displayName,
            'mediaType': 'application/pdf',
          },
        ],
        replyItem: send == 'reply' ? item : null,
        preset: send == 'reply' && origins.isNotEmpty ? origins.first : null,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final base = MediaQuery.of(context);
    final scaled = largeText
        ? base.copyWith(
            textScaler: TextScaler.linear(base.textScaler.scale(1) * 1.2),
          )
        : base;
    return MediaQuery(
      data: scaled,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('바로동기화'),
          actions: [
            if (api.deviceId != null)
              IconButton(
                onPressed: busy ? null : _sync,
                tooltip: '새로 고침',
                icon: const Icon(Icons.refresh),
              ),
          ],
        ),
        body: SafeArea(
          child: loading
              ? const Center(
                  child: CircularProgressIndicator(semanticsLabel: '로딩 중'),
                )
              : initError != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(initError!),
                      FilledButton(
                        onPressed: _init,
                        child: const Text('다시 시도'),
                      ),
                    ],
                  ),
                )
              : api.deviceId == null
              ? _onboard()
              : Column(
                  children: [
                    if (busy)
                      const LinearProgressIndicator(semanticsLabel: '작업 처리 중'),
                    if (syncError != null)
                      Material(
                        color: Theme.of(context).colorScheme.errorContainer,
                        child: ListTile(
                          leading: const Icon(Icons.info_outline),
                          title: Text(syncError!),
                          trailing: TextButton(
                            onPressed: _sync,
                            child: const Text('다시 시도'),
                          ),
                        ),
                      ),
                    Expanded(
                      child: switch (page) {
                        0 => _home(),
                        1 => _inbox(),
                        2 => _outgoing(),
                        _ => _devices(),
                      },
                    ),
                  ],
                ),
        ),
        bottomNavigationBar: api.deviceId == null
            ? null
            : NavigationBar(
                selectedIndex: page,
                onDestinationSelected: (i) {
                  setState(() => page = i);
                  if (i == 2) unawaited(_refreshOutgoing());
                },
                destinations: const [
                  NavigationDestination(
                    icon: Icon(Icons.home_outlined),
                    label: '홈',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.inbox_outlined),
                    label: '받은 항목',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.outbox_outlined),
                    label: '보낸 항목',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.devices),
                    label: '내 기기',
                  ),
                ],
              ),
      ),
    );
  }

  Widget _onboard() => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.all(24),
        children: [
          const Icon(Icons.devices, size: 60),
          const SizedBox(height: 24),
          Text(
            '사진, 파일, 링크를\n내 다른 기기로 바로.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.headlineMedium,
          ),
          const SizedBox(height: 20),
          const Text(
            '별도 가입은 필요 없습니다. 기존 기기에서 승인해 내 기기만 연결합니다. 마지막 연결 기기를 잃으면 서버 그룹은 복구되지 않지만, 이미 기기에 저장한 파일은 그대로 남습니다.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          const Text(
            '파일은 인증된 중계 서버를 통해 전송됩니다. 종단간 암호화 방식은 아닙니다.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: busy ? null : _register,
            icon: const Icon(Icons.add),
            label: const Text('이 기기로 시작'),
          ),
          OutlinedButton.icon(
            onPressed: busy ? null : _pair,
            icon: const Icon(Icons.link),
            label: const Text('기기 연결하기'),
          ),
          if (busy) const LinearProgressIndicator(),
        ],
      ),
    ),
  );
  Widget _home() {
    final accepted = shares.where((i) => i['error'] == null).toList();
    final body = ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('내 기기로 보내기', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 8),
        Card(
          child: ListTile(
            leading: const Icon(Icons.computer),
            title: const Text('내 PC로 보내기'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _compose(type: 'windows'),
          ),
        ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.tablet),
            title: const Text('내 태블릿으로 보내기'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _compose(type: 'tablet'),
          ),
        ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.send_outlined),
            title: const Text('다른 내 기기로 보내기'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _compose,
          ),
        ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.inbox),
            title: const Text('받은 항목'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => setState(() => page = 1),
          ),
        ),
        if (shareError != null) Text(shareError!),
        if (shares.isNotEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '공유 메뉴에서 받은 항목 ${accepted.length}개',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  for (final item in shares.take(8))
                    Text(
                      item['error']?.toString() ??
                          item['name']?.toString() ??
                          (item['kind'] == 'URL' ? '웹 링크' : '텍스트'),
                    ),
                  Wrap(
                    spacing: 8,
                    children: [
                      FilledButton(
                        onPressed: accepted.isEmpty
                            ? null
                            : () => _compose(initial: accepted),
                        child: const Text('공유 항목 보내기'),
                      ),
                      TextButton(
                        onPressed: () =>
                            act(() => engine!.discardShares(shares)),
                        child: const Text('목록 비우기'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        if (Platform.isWindows)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text('파일을 이 화면에 끌어 놓아 보낼 수 있습니다.'),
          ),
        if (pairing.isNotEmpty)
          TextButton.icon(
            onPressed: () => setState(() => page = 3),
            icon: const Icon(Icons.link),
            label: const Text('연결 승인 요청 확인'),
          ),
      ],
    );
    if (!Platform.isWindows) return body;
    return DropTarget(
      onDragDone: (details) async {
        final files = details.files
            .map(
              (x) => <String, dynamic>{
                'kind': 'FILE',
                'path': x.path,
                'name': x.name,
              },
            )
            .toList();
        if (files.isNotEmpty) await _compose(initial: files);
      },
      child: body,
    );
  }

  Widget _inbox() {
    final visible = inbox
        .where(
          (item) => switch (filter) {
            '사진' => item['mediaType']?.toString().startsWith('image/') ?? false,
            '파일' =>
              item['kind'] == 'FILE' &&
                  !(item['mediaType']?.toString().startsWith('image/') ??
                      false),
            '링크' => item['kind'] == 'URL',
            '텍스트' => item['kind'] == 'TEXT',
            _ => true,
          },
        )
        .toList();
    final list = Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final f in const ['전체', '사진', '파일', '링크', '텍스트'])
                ChoiceChip(
                  label: Text(f),
                  selected: f == filter,
                  onSelected: (_) => setState(() => filter = f),
                ),
            ],
          ),
        ),
        Expanded(
          child: visible.isEmpty
              ? const Center(child: Text('받은 항목이 없습니다.'))
              : ListView.builder(
                  itemCount: visible.length,
                  itemBuilder: (c, i) {
                    final item = visible[i];
                    return ListTile(
                      selected: wide && focused?['id'] == item['id'],
                      leading: Icon(_itemIcon(item)),
                      title: Text(
                        _itemTitle(item),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(_inState(item)),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => wide
                          ? setState(() => focused = item)
                          : showModalBottomSheet<void>(
                              context: context,
                              isScrollControlled: true,
                              builder: (c) => SafeArea(
                                child: FractionallySizedBox(
                                  heightFactor: 0.73,
                                  child: _detail(item),
                                ),
                              ),
                            ),
                    );
                  },
                ),
        ),
      ],
    );
    return wide
        ? Row(
            children: [
              Expanded(flex: 5, child: list),
              const VerticalDivider(width: 1),
              Expanded(
                flex: 6,
                child: focused == null
                    ? const Center(child: Text('받은 항목을 선택하세요.'))
                    : _detail(focused!),
              ),
            ],
          )
        : list;
  }

  IconData _itemIcon(Json item) => switch (item['kind']) {
    'URL' => Icons.link,
    'TEXT' => Icons.notes,
    _ => Icons.insert_drive_file_outlined,
  };
  String _itemTitle(Json item) => switch (item['kind']) {
    'URL' => webUri(item['url']?.toString() ?? '')?.host ?? '웹 링크',
    'TEXT' => '받은 텍스트',
    _ => item['name']?.toString() ?? '받은 파일',
  };
  String _inState(Json item) => switch (item['receiptStatus']) {
    'SAVED' => '기기에 저장됨',
    'OPENED' => '브라우저에서 열었음',
    'COPIED' => '복사함',
    _ =>
      item['state'] == 'EXPIRED'
          ? '만료됨'
          : item['state'] == 'READY'
          ? '받을 수 있음'
          : '대기 중',
  };
  Widget _detail(Json item) {
    final id = item['id'].toString(), kind = item['kind'];
    final sender = devices.where((d) => d['id'] == item['senderId']);
    final received = DateTime.tryParse(
      item['createdAt']?.toString() ?? '',
    )?.toLocal();
    final expires = DateTime.tryParse(
      item['expiresAt']?.toString() ?? '',
    )?.toLocal();
    final ready = item['state'] == 'READY';
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(
          _itemTitle(item),
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 8),
        Text(_inState(item)),
        if (sender.isNotEmpty) Text('보낸 기기: ${sender.first['label']}'),
        if (received != null)
          Text(
            '받은 시간: ${MaterialLocalizations.of(context).formatMediumDate(received)}',
          ),
        if (expires != null)
          Text(
            '서버 보관 만료: ${MaterialLocalizations.of(context).formatMediumDate(expires)}',
          ),
        if (saveErrors[id] case final error?)
          Text(
            error,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (engine!.progress['download/$id'] case final progress?)
          LinearProgressIndicator(value: progress, semanticsLabel: '다운로드 진행률'),
        const SizedBox(height: 12),
        if (kind == 'URL' && ready) ...[
          SelectableText(item['url']?.toString() ?? ''),
          FilledButton.icon(
            onPressed: () => _openLink(item),
            icon: const Icon(Icons.open_in_browser),
            label: const Text('브라우저에서 열기'),
          ),
        ],
        if (kind == 'TEXT' && ready) ...[
          SelectableText(item['text']?.toString() ?? ''),
          FilledButton.icon(
            onPressed: () => _copy(item),
            icon: const Icon(Icons.copy),
            label: const Text('복사'),
          ),
        ],
        if (kind == 'FILE' && ready) ...[
          Text('${item['sizeBytes'] ?? '–'} 바이트'),
          if (item['mediaType'] == 'application/pdf' ||
              (item['name']?.toString().toLowerCase().endsWith('.pdf') ??
                  false))
            OutlinedButton.icon(
              onPressed: () => _openPdf(item),
              icon: const Icon(Icons.draw_outlined),
              label: const Text('PDF 열기 · 서명 추가'),
            ),
          FilledButton.icon(
            onPressed: () => _manualSave(item),
            icon: const Icon(Icons.save_alt),
            label: const Text('폴더를 선택해 저장'),
          ),
          if (Platform.isWindows &&
              folder != null &&
              saveErrors.containsKey(id))
            OutlinedButton(
              onPressed: () => _manualSave(item, useRule: true),
              child: const Text('설정 폴더로 다시 시도'),
            ),
        ],
        if (item['receiptStatus'] == 'SAVED')
          const Text('서버 보관본이 만료돼도 기기에 저장한 파일은 남습니다.'),
      ],
    );
  }

  Widget _outgoing() => jobs.isEmpty
      ? const Center(child: Text('보낸 항목이 없습니다.'))
      : ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: jobs.length,
          itemBuilder: (context, index) {
            final job = jobs[index], id = job['id'] as String;
            final local = jsonRows(job['items']),
                remote = jsonRows(job['remoteItems']);
            final status = switch (job['state']) {
              'READY' => '받을 수 있음',
              'UPLOADING' => '전송 중',
              'RETRY_WAIT' => '연결 대기 · 자동 재시도',
              'FAILED' => '실패',
              'PARTIAL' => '일부 항목 실패 또는 만료',
              'CANCELED' => '취소됨',
              _ => '대기 중',
            };
            final names = peers.where(
              (d) => d['id'] == job['recipientDeviceId'],
            );
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${names.isEmpty ? '연결 기기' : names.first['label']} · ${local.length}건',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(status),
                    if (job['error'] case final error?) Text(error.toString()),
                    for (final item in local.take(100))
                      _jobItem(id, item, remote),
                    Wrap(
                      spacing: 8,
                      children: [
                        if (const {
                          'FAILED',
                          'PARTIAL',
                          'RETRY_WAIT',
                        }.contains(job['state']))
                          OutlinedButton(
                            onPressed: () =>
                                act(() => engine!.retry(job), refresh: false),
                            child: const Text('실패 항목 다시 시도'),
                          ),
                        if (const {
                          'PENDING',
                          'UPLOADING',
                          'RETRY_WAIT',
                        }.contains(job['state']))
                          TextButton(
                            onPressed: () =>
                                act(() => engine!.cancel(job), refresh: false),
                            child: const Text('전송 취소'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
  Widget _jobItem(String jobId, Json local, List<Json> remote) {
    final match = remote.where(
      (i) => i['clientItemId'] == local['clientItemId'],
    );
    final item = match.isEmpty ? null : match.first;
    final progress = item == null
        ? null
        : engine!.progress['$jobId/${item['id']}'];
    final state = item?['receiptStatus'] == 'SAVED'
        ? '상대 기기 저장됨'
        : switch (item?['state']) {
            'READY' => '받을 수 있음',
            'FAILED' => '실패',
            'EXPIRED' => '만료됨',
            'CANCELED' => '취소됨',
            'UPLOADING' || 'VERIFYING' => '전송 중',
            _ => '대기 중',
          };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${local['name'] ?? (local['kind'] == 'URL' ? '웹 링크' : '텍스트')} · $state',
          ),
          if (item?['error'] case final error?) Text(error.toString()),
          if (progress != null)
            LinearProgressIndicator(
              value: progress,
              semanticsLabel: '파일 전송 진행률',
            ),
        ],
      ),
    );
  }

  Widget _devices() => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      FilledButton.icon(
        onPressed: busy ? null : _invite,
        icon: const Icon(Icons.qr_code),
        label: const Text('새 기기 연결 코드 만들기'),
      ),
      for (final d in devices.where((d) => d['revokedAt'] == null))
        ListTile(
          leading: Icon(
            d['platform'] == 'windows'
                ? Icons.desktop_windows
                : Icons.smartphone,
          ),
          title: Text(
            '${d['label']}${d['id'] == api.deviceId ? ' (이 기기)' : ''}',
          ),
          subtitle: Text(
            d['lastSeenAt'] != null
                ? '최근 접속 ${DateTime.tryParse(d['lastSeenAt'].toString())?.toLocal().toString().split('.').first ?? '–'}'
                : '연결됨',
          ),
          trailing: PopupMenuButton<String>(
            tooltip: '기기 관리',
            onSelected: (option) => unawaited(_manageDevice(d, option)),
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'rename', child: Text('이름 바꾸기')),
              if (d['id'] != api.deviceId)
                const PopupMenuItem(value: 'revoke', child: Text('연결 해제')),
            ],
          ),
        ),
      if (pairing.isNotEmpty) const Divider(),
      for (final request in pairing)
        ListTile(
          leading: const Icon(Icons.link),
          title: Text(request['label']?.toString() ?? '새 기기'),
          subtitle: Text('확인 숫자: ${request['verificationCode'] ?? '–'}'),
          trailing: FilledButton(
            onPressed: busy ? null : () => _approve(request),
            child: const Text('승인'),
          ),
        ),
      const Divider(),
      SwitchListTile(
        title: const Text('큰 글자'),
        value: largeText,
        onChanged: (value) async {
          await store!.set('largeText', value ? '1' : '0');
          if (mounted) setState(() => largeText = value);
        },
      ),
      if (Platform.isWindows) ...[
        SwitchListTile(
          title: const Text('닫아도 트레이에서 실행'),
          value: keepInTray,
          onChanged: (v) => act(() async {
            await windowsChannel.invokeMethod<bool>('setKeepInTray', {
              'enabled': v,
            });
            if (mounted) setState(() => keepInTray = v);
          }),
        ),
        SwitchListTile(
          title: const Text('Windows 로그인 시 시작'),
          value: startOnLogin,
          onChanged: (v) => act(() async {
            await windowsChannel.invokeMethod<bool>('setStartOnLogin', {
              'enabled': v,
            });
            if (mounted) setState(() => startOnLogin = v);
          }),
        ),
        SwitchListTile(
          title: const Text('받은 파일 자동 저장'),
          subtitle: Text(folder ?? '기본 폴더 미설정'),
          value: autoSave,
          onChanged: (v) => act(() => _toggleSave(v)),
        ),
        OutlinedButton(
          onPressed: () => act(_chooseFolder),
          child: const Text('기본 폴더 변경'),
        ),
        SwitchListTile(
          title: const Text('새 텍스트 자동 복사'),
          subtitle: const Text('활성 세션에서 새로 온 텍스트만 복사합니다.'),
          value: autoCopy,
          onChanged: (v) => act(() => _toggleCopy(v)),
        ),
        const Divider(),
        OutlinedButton.icon(
          onPressed: () => act(_addRule),
          icon: const Icon(Icons.add),
          label: const Text('저장 바로가기 추가'),
        ),
        for (final rule in shortcuts)
          ListTile(
            title: Text(rule['label'] as String),
            subtitle: Text(rule['folder'] as String),
            trailing: IconButton(
              onPressed: () => act(() async {
                shortcuts.remove(rule);
                await persistRules();
                await _publishRules();
                if (mounted) setState(() {});
              }),
              tooltip: '바로가기 삭제',
              icon: const Icon(Icons.delete_outline),
            ),
          ),
      ],
      const SizedBox(height: 12),
      const Text(
        '개인 파일은 연결된 기기만 조회할 수 있습니다. 중계 보관본의 기본 기간은 7일입니다. 앱을 닫으면 OS에 따라 전송이 멈추고 다음 실행에서 재개됩니다.',
      ),
    ],
  );

  Future<void> _manageDevice(Json device, String option) async {
    final id = device['id'];
    if (option == 'rename') {
      final label = await _entry(
        '기기 이름 바꾸기',
        '새 이름',
        initial: device['label'] as String,
      );
      if (label == null || label.trim().isEmpty) return;
      await act(() async {
        await api.request(
          'PATCH',
          '/devices/$id',
          data: {'label': label.trim()},
        );
      });
    } else {
      final approved = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('기기 연결 해제'),
          content: Text(
            '${device['label']}의 전송 권한을 해제합니다. 기기에 저장한 파일은 삭제되지 않습니다.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('취소'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('해제'),
            ),
          ],
        ),
      );
      if (approved == true)
        await act(() async {
          await api.request('DELETE', '/devices/$id');
        });
    }
  }

  Future<void> _approve(Json request) async {
    final okay = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('연결 승인'),
        content: Text(
          '새 기기 화면에도 ${request['verificationCode']}가 표시되나요? 숫자가 같은 경우에만 승인하세요.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('같습니다. 승인'),
          ),
        ],
      ),
    );
    if (okay == true)
      await act(() async {
        await api.request(
          'POST',
          '/pairing/requests/${request['id']}/approve',
          data: {'verificationCode': request['verificationCode']},
        );
      });
  }
}

class _PairWait extends StatefulWidget {
  const _PairWait({required this.api, required this.reply});
  final RelayApi api;
  final Json reply;
  @override
  State<_PairWait> createState() => _PairWaitState();
}

class _PairWaitState extends State<_PairWait> {
  Timer? timer;
  bool checking = false;
  String? error;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(poll()),
    );
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> poll() async {
    if (checking) return;
    checking = true;
    try {
      final reply = await widget.api.request(
        'GET',
        '/pairing/requests/${widget.reply['id']}',
        auth: false,
        pollSecret: widget.reply['pollSecret'] as String,
      );
      if (reply['status']?.toString().toUpperCase() == 'APPROVED') {
        await widget.api.useDevice(reply['deviceId'] as String);
        if (mounted) Navigator.pop(context);
      } else if (const {
        'EXPIRED',
        'REJECTED',
        'CANCELED',
      }.contains(reply['status']?.toString().toUpperCase())) {
        timer?.cancel();
        if (mounted) setState(() => error = '연결을 완료할 수 없습니다. 새 코드로 다시 시도하세요.');
      }
    } catch (e) {
      if (mounted) setState(() => error = errorLabel(e));
      if (e is ApiError && !e.retryable) timer?.cancel();
    } finally {
      checking = false;
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('기존 기기에서 승인해 주세요'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SelectableText(
          widget.reply['verificationCode']?.toString() ?? '–',
          style: Theme.of(context).textTheme.headlineLarge,
        ),
        const Text('양쪽 화면의 확인 숫자가 같을 때만 승인하세요.'),
        if (error != null) Text(error!),
        if (error == null)
          const Padding(
            padding: EdgeInsets.all(12),
            child: LinearProgressIndicator(),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('닫기'),
      ),
    ],
  );
}

class _Draft {
  _Draft(this.items, this.shortcutId);
  final List<Json> items;
  final String? shortcutId;
}

class _Compose extends StatefulWidget {
  const _Compose({required this.recipient, required this.initial});
  final Json recipient;
  final List<Json> initial;
  @override
  State<_Compose> createState() => _ComposeState();
}

class _ComposeState extends State<_Compose> {
  final input = TextEditingController();
  final List<Json> items = [];
  String mode = 'TEXT';
  String? error, shortcutId;
  bool picking = false;
  @override
  void initState() {
    super.initState();
    items.addAll(widget.initial);
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> pick() async {
    setState(() => picking = true);
    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        withData: false,
      );
      if (!mounted || result == null) return;
      final chosen = result.files.where((f) => f.path != null).toList();
      setState(() {
        if (chosen.length + items.length > maxBatchItems) {
          error = '한 번에 최대 100개까지 보낼 수 있습니다.';
          return;
        }
        items.addAll(
          chosen.map(
            (f) => {
              'kind': 'FILE',
              'name': f.name,
              'path': f.path,
              'mediaType': mediaType(f.name),
            },
          ),
        );
      });
    } catch (e) {
      if (mounted) setState(() => error = errorLabel(e));
    } finally {
      if (mounted) setState(() => picking = false);
    }
  }

  bool add() {
    final value = input.text;
    if (value.trim().isEmpty) return true;
    if (items.length >= maxBatchItems) {
      setState(() => error = '한 번에 최대 100개까지 보낼 수 있습니다.');
      return false;
    }
    final url = mode == 'URL' ? webUri(value) : null;
    if (mode == 'URL' && url == null) {
      setState(() => error = 'http 또는 https 주소를 입력하세요.');
      return false;
    }
    setState(() {
      items.add(
        url != null
            ? {'kind': 'URL', 'url': url.toString()}
            : {'kind': 'TEXT', 'text': value},
      );
      error = null;
    });
    input.clear();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final shortcuts = jsonRows(widget.recipient['shortcuts']);
    return AlertDialog(
      title: Text('${widget.recipient['label']}에 보내기'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (shortcuts.isNotEmpty)
                DropdownButtonFormField<String>(
                  decoration: const InputDecoration(labelText: '저장 바로가기'),
                  items: [
                    const DropdownMenuItem(value: '', child: Text('기본 저장 규칙')),
                    for (final s in shortcuts)
                      DropdownMenuItem(
                        value: s['id'] as String,
                        child: Text(s['label'] as String),
                      ),
                  ],
                  onChanged: (v) => shortcutId = v == '' ? null : v,
                ),
              OutlinedButton.icon(
                onPressed: picking ? null : pick,
                icon: const Icon(Icons.attach_file),
                label: const Text('파일 고르기'),
              ),
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('텍스트'),
                    selected: mode == 'TEXT',
                    onSelected: (_) => setState(() => mode = 'TEXT'),
                  ),
                  ChoiceChip(
                    label: const Text('웹 링크'),
                    selected: mode == 'URL',
                    onSelected: (_) => setState(() => mode = 'URL'),
                  ),
                ],
              ),
              TextField(
                controller: input,
                decoration: InputDecoration(
                  labelText: mode == 'URL' ? 'https:// 주소' : '보낼 텍스트',
                ),
                maxLines: mode == 'URL' ? 1 : 3,
                keyboardType: mode == 'URL'
                    ? TextInputType.url
                    : TextInputType.multiline,
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(onPressed: add, child: const Text('목록에 추가')),
              ),
              for (var i = 0; i < items.length; i++)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    items[i]['name']?.toString() ??
                        (items[i]['kind'] == 'URL' ? '웹 링크' : '텍스트'),
                  ),
                  trailing: IconButton(
                    onPressed: () => setState(() => items.removeAt(i)),
                    tooltip: '이 항목 제외',
                    icon: const Icon(Icons.close),
                  ),
                ),
              if (error != null)
                Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('취소'),
        ),
        FilledButton(
          onPressed: picking
              ? null
              : () {
                  if (add() && items.isNotEmpty)
                    Navigator.pop(context, _Draft(items, shortcutId));
                  else if (items.isEmpty)
                    setState(() => error = '보낼 항목을 선택하세요.');
                },
          child: const Text('보내기'),
        ),
      ],
    );
  }
}

class _ScanPairCode extends StatefulWidget {
  const _ScanPairCode();
  @override
  State<_ScanPairCode> createState() => _ScanPairCodeState();
}

class _ScanPairCodeState extends State<_ScanPairCode> {
  final scanner = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
  );
  bool finished = false;
  @override
  void dispose() {
    unawaited(scanner.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('연결 QR 스캔')),
    body: Column(
      children: [
        const Padding(
          padding: EdgeInsets.all(16),
          child: Text('기존 기기에서 만든 바로동기화 QR 코드를 카메라에 보여 주세요.'),
        ),
        Expanded(
          child: MobileScanner(
            controller: scanner,
            onDetect: (capture) {
              if (finished || !mounted) return;
              for (final barcode in capture.barcodes) {
                final value = barcode.rawValue;
                final uri = value == null ? null : Uri.tryParse(value);
                if (uri?.scheme != 'baroieum' ||
                    uri?.host != 'pair' ||
                    uri?.queryParameters['secret']?.isNotEmpty != true)
                  continue;
                finished = true;
                Navigator.pop(context, value);
                break;
              }
            },
          ),
        ),
      ],
    ),
  );
}
