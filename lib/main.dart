import 'package:flutter/material.dart';

import 'screens/bot_list_screen.dart';
import 'screens/settings_screen.dart';
import 'state/app_state.dart';
import 'theme/app_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Settings are loaded before the first frame so the app can route straight
  // to the bot list on a configured device, with no flash of the setup screen.
  await appState.boot();
  runApp(const MiniClosedAiApp());
}

class MiniClosedAiApp extends StatelessWidget {
  const MiniClosedAiApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MiniClosedAI',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: ThemeMode.system,
      home: const _Root(),
    );
  }
}

/// Sends a first-run user to Settings and everyone else to their bots.
///
/// This listens to settings rather than deciding once, so saving a server
/// address for the first time moves the user forward without a manual pop.
class _Root extends StatelessWidget {
  const _Root();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appState.settings,
      builder: (context, _) {
        if (!appState.settings.isConfigured) {
          return const SettingsScreen(isFirstRun: true);
        }
        return const BotListScreen();
      },
    );
  }
}
