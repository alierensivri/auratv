import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import 'src/state/app_controller.dart';
import 'src/ui/screens/home_shell.dart';
import 'src/ui/theme/aura_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  // Düşük RAM'li telefonlar ve Android TV Box'lar için görsel önbellek tavanı (48 MB)
  PaintingBinding.instance.imageCache.maximumSize = 110;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 48 * 1024 * 1024;

  final controller = AppController();
  controller.initialize();
  controller.lanRelay.startDiscovery();

  runApp(AuraTvApp(controller: controller));
}

class AuraTvApp extends StatelessWidget {
  final AppController controller;

  const AuraTvApp({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return AuraTvModeScope(
          isTvMode: controller.isTvMode,
          child: MaterialApp(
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
          ),
        );
      },
    );
  }
}
