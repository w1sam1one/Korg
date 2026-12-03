import 'package:flutter/material.dart';

import 'config.dart';
import 'screens/area_picker_screen.dart';
import 'screens/home_screen.dart';
import 'screens/login_screen.dart';
import 'services/issue_alerts.dart';
import 'services/local_store.dart';
import 'state/app_scope.dart';
import 'state/app_state.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = LocalStore();
  await store.init();
  final alerts = IssueAlerts();
  final state = AppState(store, alerts: alerts);
  // Trycker man på en notis om ett nytt ärende visas fliken Ärenden.
  alerts.onOpen = () => state.tabRequest.value = HomeTab.issues;
  await alerts.init();
  await state.init();
  runApp(KorgrundanApp(state: state));
}

class KorgrundanApp extends StatelessWidget {
  const KorgrundanApp({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return AppScope(
      state: state,
      child: ValueListenableBuilder<ThemeMode>(
        valueListenable: state.themeMode,
        builder: (context, mode, _) => MaterialApp(
          title: 'Korgrundan',
          debugShowCheckedModeBanner: false,
          theme: buildTheme(Brightness.light),
          darkTheme: buildTheme(Brightness.dark),
          themeMode: mode,
          // Respektera telefonens textstorlek, men inte mer än layouten klarar.
          builder: (context, child) => MediaQuery.withClampedTextScaling(
            maxScaleFactor: AppConfig.maxTextScale,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const RootScreen(),
        ),
      ),
    );
  }
}

/// Visar rätt skärm: inloggning -> val av dagens leg -> arbetsvy.
class RootScreen extends StatelessWidget {
  const RootScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    if (!s.loggedIn) return const LoginScreen();
    if (s.needsArea) return const AreaPickerScreen();
    return const HomeScreen();
  }
}
