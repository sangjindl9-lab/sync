import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../core/app_controller.dart';

/// 시스템 공유 메뉴로 들어온 항목.
/// 네이티브 쪽(Android MainActivity, iOS Share Extension + App Group)이 공유 URI 권한이
/// 끝나기 전에 앱 관리 공간으로 복사해 두고, 여기서는 그 결과만 받는다.
class SharedBatch {
  SharedBatch({required this.files, required this.texts});
  final List<OutgoingFile> files;
  final List<String> texts;

  bool get isEmpty => files.isEmpty && texts.isEmpty;
  List<OutgoingFile> get failed => files.where((f) => f.copyError != null).toList();
}

class ShareIntake {
  static const _channel = MethodChannel('kr.eumsoft.baroieum/share');

  final _controller = StreamController<void>.broadcast();

  /// 앱이 켜져 있는 동안 새 공유가 들어오면 알린다.
  Stream<void> get onShare => _controller.stream;

  void attach() {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onShare') _controller.add(null);
      return null;
    });
  }

  /// 대기 중인 공유 항목을 꺼낸다(한 번 꺼내면 네이티브 쪽 목록에서 지워진다).
  Future<SharedBatch> takePending() async {
    if (!Platform.isAndroid && !Platform.isIOS) return SharedBatch(files: [], texts: []);
    final List<dynamic> raw;
    try {
      raw = await _channel.invokeMethod<List<dynamic>>('takePending') ?? const [];
    } on PlatformException {
      return SharedBatch(files: [], texts: []);
    } on MissingPluginException {
      return SharedBatch(files: [], texts: []);
    }
    final files = <OutgoingFile>[];
    final texts = <String>[];
    for (final entry in raw) {
      final m = Map<String, dynamic>.from(entry as Map);
      if (m['type'] == 'text') {
        final text = (m['text'] as String? ?? '').trim();
        if (text.isNotEmpty) texts.add(text);
      } else {
        files.add(OutgoingFile(
          path: m['path'] as String? ?? '',
          name: m['name'] as String? ?? '공유 파일',
          mediaType: m['mime'] as String?,
          copyError: m['error'] as String?,
        ));
      }
    }
    return SharedBatch(files: files, texts: texts);
  }
}
