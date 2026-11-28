import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'core/app_controller.dart';
import 'platform/share_intake.dart';
import 'platform/windows_shell.dart';
import 'ui/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final support = await getApplicationSupportDirectory();
  final documents = await getApplicationDocumentsDirectory();
  final controller = AppController(paths: AppPaths(support: support.path, documents: documents.path));
  await controller.init();

  WindowsShell? shell;
  if (Platform.isWindows) {
    shell = WindowsShell(controller.db);
    await shell.init();
  }
  final intake = ShareIntake()..attach();

  runApp(BaroIeumApp(controller: controller, shell: shell, intake: intake));
}
