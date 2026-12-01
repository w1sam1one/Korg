import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:korgrundan/config.dart';
import 'package:korgrundan/models/models.dart';
import 'package:korgrundan/screens/area_picker_screen.dart';
import 'package:korgrundan/screens/home_screen.dart';
import 'package:korgrundan/screens/login_screen.dart';
import 'package:korgrundan/state/app_scope.dart';
import 'package:korgrundan/state/app_state.dart';
import 'package:korgrundan/theme.dart';
import 'package:korgrundan/widgets/bin_list.dart';
import 'package:korgrundan/widgets/bin_widgets.dart';
import 'package:korgrundan/widgets/next_card.dart';
import 'package:korgrundan/widgets/task_widgets.dart';
import 'package:latlong2/latlong.dart';

import 'app_state_test.dart' show settle, start;

/// Kontrast enligt WCAG 2: 1 (ingen) till 21 (svart mot vitt).
double contrast(Color a, Color b) {
  double lum(Color c) {
    double ch(double v) => v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
    return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
  }

  final la = lum(a), lb = lum(b);
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

/// Appens tema runt en widget, med appens tillstånd.
Widget app(AppState state, Widget child, {Brightness brightness = Brightness.light, bool scaffold = true}) =>
    MaterialApp(
      theme: buildTheme(brightness),
      home: AppScope(state: state, child: scaffold ? Scaffold(body: child) : child),
    );

/// Väntar ut ÅNGRA-rutan så att testet inte lämnar en timer efter sig.
Future<void> letSnackBarGo(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 10));
  await tester.pump(const Duration(seconds: 1));
}

/// Låter ett tryck som sparar något (tömning, klar yta) hinna bli klart.
Future<void> afterTap(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  await tester.pump();
}

void main() {
  test('temat har hög kontrast i både ljust och mörkt läge', () {
    for (final b in Brightness.values) {
      final cs = buildTheme(b).colorScheme;
      expect(contrast(cs.onSurface, cs.surface), greaterThanOrEqualTo(15), reason: 'text mot bakgrund ($b)');
      expect(contrast(cs.onSurfaceVariant, cs.surface), greaterThanOrEqualTo(7), reason: 'dämpad text ($b)');
      expect(contrast(cs.onSurface, cs.surfaceContainer), greaterThanOrEqualTo(12), reason: 'rubrikremsor ($b)');
      expect(contrast(cs.onPrimary, cs.primary), greaterThanOrEqualTo(7), reason: 'knappar och vald flik ($b)');
      expect(contrast(okOn(b), cs.surface), greaterThanOrEqualTo(4.5), reason: 'gröna bockar ($b)');
    }
    // Vit eller svart text på statusfärgerna och ytornas färger.
    for (final s in BinStatus.values) {
      expect(contrast(onStatusColor(s), statusColor(s)), greaterThanOrEqualTo(4.5), reason: '$s');
    }
    for (final c in [kOk, kDone, kTaskPick, kTaskBlow, kBrand]) {
      expect(contrast(Colors.white, c), greaterThanOrEqualTo(4.5), reason: '$c');
    }
  });

  testWidgets('status visas med både symbol och text, aldrig bara med färg', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.light),
      home: Column(children: [for (final s in BinStatus.values) StatusChip(status: s)]),
    ));
    for (final s in BinStatus.values) {
      expect(find.text(binStatusLabel(s)), findsOneWidget);
      expect(find.byIcon(statusIcon(s)), findsOneWidget);
    }
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.light),
      home: Column(children: [for (final k in TaskKind.values) TaskKindChip(kind: k)]),
    ));
    for (final k in TaskKind.values) {
      expect(find.text(taskKindLabel(k)), findsOneWidget);
      expect(find.byIcon(taskIcon(k)), findsOneWidget);
    }
  });

  testWidgets('listan: nästa korg är ett kort med bred TÖMD-knapp, och tömda korgar får egen rubrik', (tester) async {
    final (state, server, _) = (await tester.runAsync(start))!;
    server.sortOrders = {2: 1, 1: 2};
    await tester.runAsync(state.refreshBins);
    await tester.pumpWidget(app(state, const BinList()));
    await tester.pump();

    expect(find.text('2 korgar kvar'), findsOneWidget);
    expect(find.text('0 av 2 tömda'), findsOneWidget);
    expect(find.text('Tömda'), findsNothing);
    // Raderna säger inte "Ingen tömning registrerad" på varje korg: det står i korgens detaljvy.
    expect(find.text('Ingen tömning registrerad'), findsNothing);

    // Kortet för nästa korg: knappen har text, är minst 64 dp hög och går över nästan hela bredden.
    final button = find.widgetWithText(FilledButton, 'TÖMD');
    expect(button, findsOneWidget);
    final size = tester.getSize(button);
    expect(size.height, greaterThanOrEqualTo(64));
    expect(size.width, greaterThan(600), reason: 'testskärmen är 800 bred');
    expect(tester.getTopLeft(find.text('Korg 2')).dy, lessThan(tester.getTopLeft(button).dy));

    await tester.tap(button);
    await afterTap(tester);
    expect(state.isDone(state.binById(2)!), isTrue);
    expect(find.text('1 korg kvar'), findsOneWidget);
    expect(find.text('Tömda'), findsOneWidget);
    // Nästa korg är nu Korg 1, och den tömda står under rubriken utan knapp.
    expect(tester.getTopLeft(find.text('Korg 1')).dy, lessThan(tester.getTopLeft(find.text('Tömda')).dy));
    expect(tester.getTopLeft(find.text('Korg 2')).dy, greaterThan(tester.getTopLeft(find.text('Tömda')).dy));
    expect(find.textContaining('Tömd '), findsWidgets);
    await letSnackBarGo(tester);

    await tester.tap(find.widgetWithText(FilledButton, 'TÖMD'));
    await afterTap(tester);
    expect(find.text('Alla korgar är tömda'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'TÖMD'), findsNothing);
    await letSnackBarGo(tester);
  });

  testWidgets('kartans kort visar avståndet till nästa korg när positionen är känd', (tester) async {
    final (state, server, _) = (await tester.runAsync(start))!;
    server.sortOrders = {1: 1, 2: 2};
    await tester.runAsync(state.refreshBins);
    final next = state.nextBin!;

    await tester.pumpWidget(app(state, Align(child: NextBinCard(next: next))));
    expect(find.text('NÄSTA'), findsOneWidget);
    expect(find.textContaining('ca '), findsNothing, reason: 'ingen position än');

    // Ungefär 111 m rakt söder om korgen.
    state.myPosition = LatLng(next.lat - 0.001, next.lng);
    await tester.pumpWidget(app(state, Align(child: NextBinCard(next: state.nextBin))));
    expect(find.text('ca 111 m'), findsOneWidget);

    final button = find.widgetWithText(FilledButton, 'TÖMD');
    expect(tester.getSize(button).height, greaterThanOrEqualTo(64));
    await tester.tap(button);
    await afterTap(tester);
    expect(state.isDone(state.binById(next.id)!), isTrue);
    await letSnackBarGo(tester);
  });

  testWidgets('kartans kort: knappen ligger under namnet på en telefon och bredvid på en bred skärm', (tester) async {
    final (state, server, _) = (await tester.runAsync(start))!;
    server.sortOrders = {1: 1, 2: 2};
    await tester.runAsync(state.refreshBins);

    Widget card(double width, double scale) => MediaQuery(
          data: MediaQueryData(size: Size(width, 640), textScaler: TextScaler.linear(scale)),
          child: app(state, Align(child: SizedBox(width: width - 24, child: NextBinCard(next: state.nextBin)))),
        );
    final button = find.widgetWithText(FilledButton, 'TÖMD');
    final name = find.text('Korg 1');

    // Telefon (360 dp): namnet får hela bredden och knappen går över hela kortet.
    await tester.pumpWidget(card(360, 1));
    expect(tester.getTopLeft(button).dy, greaterThan(tester.getBottomLeft(name).dy), reason: 'under');
    expect(tester.getSize(button).width, greaterThan(300));
    expect(tester.getSize(button).height, greaterThanOrEqualTo(64));

    // Bred skärm: bredvid varandra.
    await tester.pumpWidget(card(700, 1));
    expect(tester.getTopLeft(button).dy, lessThan(tester.getBottomLeft(name).dy), reason: 'bredvid');
    expect(tester.getTopLeft(button).dx, greaterThan(tester.getTopRight(name).dx));

    // Bred skärm med största texten: under igen.
    await tester.pumpWidget(card(700, AppConfig.maxTextScale));
    expect(tester.getTopLeft(button).dy, greaterThan(tester.getBottomLeft(name).dy), reason: 'under med stor text');
  });

  testWidgets('menyns symboler syns mot menyns bakgrund', (tester) async {
    for (final b in Brightness.values) {
      final theme = buildTheme(b);
      await tester.pumpWidget(MaterialApp(
        key: ValueKey(b), // ny app per tema, annars tonar temat över medan menyn öppnas
        theme: theme,
        home: Scaffold(appBar: AppBar(actions: [HomeMenuButton(onSelected: (_) {})])),
      ));
      await tester.tap(find.byTooltip('Meny'));
      await tester.pumpAndSettle();
      for (final icon in [Icons.swap_horiz, Icons.restart_alt, Icons.history, Icons.logout]) {
        final e = tester.element(find.byIcon(icon));
        // Utan egen färg ärver symbolen appfältets vita färg, som inte syns mot en vit meny.
        final color = (e.widget as Icon).color ?? IconTheme.of(e).color!;
        expect(contrast(color, theme.popupMenuTheme.color!), greaterThanOrEqualTo(7), reason: '$icon i $b');
      }
      await tester.tapAt(const Offset(5, 500));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('inloggningen visar logon och appens version', (tester) async {
    final (state, _, _) = (await tester.runAsync(start))!;
    await tester.pumpWidget(app(state, const LoginScreen(), scaffold: false));
    expect(find.bySemanticsLabel('Korgrundans logo'), findsOneWidget);
    expect(find.text('Korgrundan'), findsOneWidget);
    expect(find.text('Version ${AppConfig.appVersion}'), findsOneWidget);
    expect(tester.getSize(find.widgetWithText(FilledButton, 'LOGGA IN')).height, greaterThanOrEqualTo(64));
  });

  testWidgets('legväljaren märker valt leg med text, inte bara med färg', (tester) async {
    final (state, _, _) = (await tester.runAsync(start))!;
    await tester.pumpWidget(app(state, const AreaPickerScreen(isSwitch: true), scaffold: false));
    await tester.runAsync(() => settle(state));
    await tester.pump();
    expect(find.text('Centrum Nord'), findsOneWidget);
    expect(find.text('VALT NU'), findsOneWidget);
    expect(tester.getSize(find.byType(FilledButton)).height, greaterThanOrEqualTo(64));
  });

  testWidgets('inget svämmar över på en liten telefon med största textstorleken', (tester) async {
    // 360 x 640 dp och textskala 1,3 (AppConfig.maxTextScale). Ett överfullt fält fäller testet.
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 2;
    tester.platformDispatcher.textScaleFactorTestValue = AppConfig.maxTextScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final (state, server, _) = (await tester.runAsync(start))!;
    server.sortOrders = {2: 1, 1: 2};
    server.statuses = {1: 'snart_full', 2: 'full'};
    await tester.runAsync(state.refreshBins);
    state.myPosition = LatLng(57.7, 11.96);

    for (final b in Brightness.values) {
      Future<void> show(Widget w, {bool scaffold = true}) async {
        await tester.pumpWidget(app(state, w, brightness: b, scaffold: scaffold));
        await tester.pump();
      }

      await show(const LoginScreen(), scaffold: false);
      await show(const AreaPickerScreen(isSwitch: true), scaffold: false);
      await tester.runAsync(() => settle(state));
      await show(const BinList());
      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await tester.pump();
      await show(Align(alignment: Alignment.bottomCenter, child: NextBinCard(next: state.nextBin)));
      await show(const SingleChildScrollView(child: BinSheet(binId: 1)));
      await show(const SingleChildScrollView(child: TaskSheet(taskId: 10)));
    }
  });
}
