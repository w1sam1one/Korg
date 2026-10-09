import 'package:flutter/widgets.dart';

import 'app_state.dart';

/// Gör AppState tillgänglig i hela widget-trädet utan extra paket.
class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child}) : super(notifier: state);

  /// Använd i build(): widgeten byggs om när tillståndet ändras.
  static AppState of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;

  /// Använd i knapptryck och andra callbacks.
  static AppState read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<AppScope>()!.notifier!;
}
