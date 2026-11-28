import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import 'src/state/app_controller.dart';
import 'src/ui/screens/home_shell.dart';
import 'src/ui/theme/aura_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  final controller = AppController();
  controller.initialize();

  runApp(AuraTvApp(controller: controller));
}

class AuraTvApp extends StatelessWidget {
  final AppController controller;

  const AuraTvApp({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AuraTV',
      debugShowCheckedModeBanner: false,
      theme: AuraTheme.darkTheme(),
      shortcuts: <ShortcutActivator, Intent>{
        ...WidgetsApp.defaultShortcuts,
        const SingleActivator(LogicalKeyboardKey.select):
            const ActivateIntent(),
        const SingleActivator(LogicalKeyboardKey.gameButtonA):
            const ActivateIntent(),
      },
      home: HomeShell(controller: controller),
    );
  }
}
