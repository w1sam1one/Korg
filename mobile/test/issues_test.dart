import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:korgrundan/config.dart';
import 'package:korgrundan/models/models.dart';
import 'package:korgrundan/screens/home_screen.dart';
import 'package:korgrundan/screens/issue_screens.dart';
import 'package:korgrundan/services/issue_alerts.dart';
import 'package:korgrundan/services/photo_picker.dart';
import 'package:korgrundan/state/app_scope.dart';
import 'package:korgrundan/state/app_state.dart';
import 'package:korgrundan/theme.dart';
import 'package:korgrundan/widgets/issue_widgets.dart';
import 'package:latlong2/latlong.dart';

import 'app_state_test.dart' show FakeServer, settle, start;
import 'ui_test.dart' show app, contrast;

/// Fångar notiserna i stället för att visa dem.
class FakeAlerts extends IssueAlerts {
  final List<List<Issue>> shown = [];
  BackgroundState? background;
  bool cleared = false;

  @override
  Future<void> show(List<Issue> issues) async => shown.add(issues);
  @override
  Future<void> saveBackgroundState(BackgroundState state) async => background = state;
  @override
  Future<void> clearBackgroundState() async => cleared = true;
  @override
  Future<void> requestPermission() async {}
}

/// Som ui_test.app, men med AppScope ovanför MaterialApp (som i appen), så att skärmar
/// som öppnas med Navigator också når appens tillstånd.
Widget root(AppState state, Widget child, {Brightness brightness = Brightness.light}) =>
    AppScope(state: state, child: MaterialApp(theme: buildTheme(brightness), home: child));

/// Skärmens lista (inte textfältets egen rullning).
final listScroll = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;

/// En riktig bild (1 x 1 pixel), så att Image.memory kan visa den i testerna.
final jpeg = (
  bytes: Uint8List.fromList([
    137,
    80,
    78,
    71,
    13,
    10,
    26,
    10,
    0,
    0,
    0,
    13,
    73,
    72,
    68,
    82,
    0,
    0,
    0,
    1,
    0,
    0,
    0,
    1,
    8,
    2,
    0,
    0,
    0,
    144,
    119,
    83,
    222,
    0,
    0,
    0,
    12,
    73,
    68,
    65,
    84,
    120,
    156,
    99,
    248,
    207,
    192,
    0,
    0,
    3,
    1,
    1,
    0,
    201,
    254,
    146,
    239,
    0,
    0,
    0,
    0,
    73,
    69,
    78,
    68,
    174,
    66,
    96,
    130
  ]),
  contentType: 'image/png'
);
const pos = LatLng(57.7071, 11.9685);

void main() {
  // Kartans cache (flutter_map) frågar efter en katalog. Ingen riktig telefon i testerna.
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => Directory.systemTemp.createTempSync('korg').path,
    );
  });

  test('nytt ärende offline: köas, syns direkt, skickas med bild när täckningen kommer', () async {
    final (state, server, store) = await start();
    server.mode = 'offline';
    final issue = await state
        .createIssue(position: pos, severity: Severity.hog, description: 'Krossat glas', photos: [jpeg, jpeg]);
    await settle(state);

    expect(state.issues.single.description, 'Krossat glas');
    expect(state.issues.single.severity, Severity.hog);
    expect(state.issues.single.photos, hasLength(2), reason: 'bilderna syns innan de laddats upp');
    expect(state.isIssuePending(issue), isTrue);
    expect(state.localPhoto(state.issues.single.photos.first.clientId), isNotNull);
    expect(store.photos, hasLength(2));
    expect(server.issues, isEmpty);

    server.mode = 'normal';
    await state.syncNow();
    expect(server.issues.keys, [issue.clientId]);
    expect(server.issues[issue.clientId]!['severity'], 'hog');
    expect(server.photos.values.map((p) => p['issue']), [issue.clientId, issue.clientId]);
    expect(server.photos.values.map((p) => p['kind']), ['rapport', 'rapport']);
    expect(store.queue, isEmpty);
    expect(store.photos, isEmpty);
    expect(state.isIssuePending(state.issues.single), isFalse);
    expect(state.issues.single.photos, hasLength(2), reason: 'nu från servern');
  });

  test('bilden laddas aldrig upp före ärendet (svaret på ärendet försvann)', () async {
    final (state, server, store) = await start();
    server.mode = 'lostResponse';
    final issue = await state.createIssue(position: pos, severity: Severity.lag, photos: [jpeg]);
    await settle(state);
    // Servern fick ärendet men appen vet inte om det: bilden väntar.
    expect(server.photos, isEmpty);
    expect(store.photos, hasLength(1));

    server.mode = 'normal';
    await state.syncNow();
    expect(server.issues, hasLength(1), reason: 'samma ärende skickat två gånger blir ett');
    expect(server.photos.values.single['issue'], issue.clientId);
    expect(store.photos, isEmpty);
  });

  test('avsluta offline med kommentar och bild: avslutet och bilden når servern i rätt ordning', () async {
    final (state, server, store) = await start();
    final admin = server.addAdminIssue('Spola trappan');
    await state.refreshIssues();
    final issue = state.issueByClientId(admin['client_id'] as String)!;

    server.mode = 'offline';
    await state.closeIssue(issue, note: 'Klart', photo: jpeg);
    await settle(state);
    expect(state.issueByClientId(issue.clientId)!.closed, isTrue, reason: 'syns som avslutat direkt');
    expect(state.issueByClientId(issue.clientId)!.closeNote, 'Klart');
    expect(state.openIssueCount, 0);

    server.mode = 'normal';
    await state.syncNow();
    expect(server.issues[issue.clientId]!['status'], 'avslutad');
    expect(server.issues[issue.clientId]!['close_note'], 'Klart');
    expect(server.photos.values.single['kind'], 'avslut');
    expect(store.queue, isEmpty);
    expect(store.photos, isEmpty);
  });

  test('avslut av ett ärende som admin tagit bort ger ett fel och fastnar inte i kön', () async {
    final (state, server, store) = await start();
    final admin = server.addAdminIssue('Tas bort');
    await state.refreshIssues();
    final issue = state.issueByClientId(admin['client_id'] as String)!;
    server.issues.clear();
    await state.closeIssue(issue, photo: jpeg);
    await settle(state);
    await state.syncNow();
    expect(store.queue, isEmpty);
    expect(store.photos, isEmpty, reason: 'bilden till ett borttaget ärende ges upp');
    expect(state.lastError, isNotNull);
  });

  test('ett ärende från admin kommer med vanliga synken, även när leg och korgar inte ändrats', () async {
    final alerts = FakeAlerts();
    final (state, server, _) = await start(alerts: alerts, snapshot: true);
    await state.syncNow();
    server.addAdminIssue('Krossat glas');
    await state.syncNow(); // ändringsräknaren är densamma: ingen ögonblicksbild hämtas
    expect(state.issues.map((i) => i.description), ['Krossat glas']);
    expect(alerts.shown, hasLength(1));
  });

  test('notis om nya ärenden från admin, en gång per ärende, aldrig om egna', () async {
    final alerts = FakeAlerts();
    final (state, server, _) = await start(alerts: alerts);
    expect(alerts.shown, isEmpty);

    server.addAdminIssue('Glas vid busshållplatsen');
    await state.refreshIssues();
    expect(alerts.shown, hasLength(1));
    expect(alerts.shown.single.single.description, 'Glas vid busshållplatsen');

    await state.refreshIssues();
    expect(alerts.shown, hasLength(1), reason: 'samma ärende ger ingen ny notis');

    await state.createIssue(position: pos, severity: Severity.medel, description: 'Eget');
    await settle(state);
    await state.refreshIssues();
    expect(alerts.shown, hasLength(1), reason: 'egna ärenden ger ingen notis');

    server.addAdminIssue('Två');
    server.addAdminIssue('Tre');
    await state.refreshIssues();
    expect(alerts.shown.last.map((i) => i.description), unorderedEquals(['Två', 'Tre']));

    // Bakgrunden (Android) vet vilket leg och vilka ärenden som redan visats.
    expect(alerts.background!.areaId, 1);
    expect(alerts.background!.seen, containsAll(server.issues.keys));
    await state.logout();
    expect(alerts.cleared, isTrue);
  });

  test('bakgrunden: bara öppna, osedda ärenden från admin räknas som nya', () {
    final server = FakeServer();
    final a = Issue.fromJson(server.addAdminIssue('A'));
    final b = Issue.fromJson(server.addAdminIssue('B'));
    final closed = Issue.fromJson({...server.addAdminIssue('C'), 'status': 'avslutad'});
    final own = Issue.fromJson({...server.addAdminIssue('D'), 'source': 'personal'});
    expect(newAdminIssues([a, b, closed, own], {a.clientId}).map((i) => i.description), ['B']);
    final st = BackgroundState(serverUrl: 'https://x', staffId: 2, areaId: 1, date: '2026-12-03', seen: {'x'});
    expect(BackgroundState.fromJson(st.toJson()).seen, {'x'});
  });

  test('valt leg rapporteras till servern, så att admins ärenden kommer rätt', () async {
    final (state, server, _) = await start();
    expect(server.areaDays, [1]);
    await state.selectArea(state.areas.first);
    await settle(state);
    expect(server.areaDays, [1, 1]);
  });

  test('äldre server utan ärenden: inga fel för personalen', () async {
    final server = FakeServer()
      ..issuesEnabled = false
      ..rejectIssueOps = true;
    final (state, _, store) = await start(server: server);
    expect(state.issues, isEmpty);
    expect(store.queue, isEmpty, reason: 'area_day som servern inte känner till tas bort');
    expect(state.lastError, isNull);
  });

  test('en bild som servern inte tar emot ges upp, men inte vid serverfel', () async {
    final (state, server, store) = await start();
    server.nextPhotoStatus = 500;
    await state.createIssue(position: pos, severity: Severity.hog, photos: [jpeg]);
    await settle(state);
    expect(store.photos, hasLength(1), reason: 'serverfel: försök igen senare');
    server.nextPhotoStatus = 413;
    await state.syncNow();
    expect(store.photos, isEmpty);
    expect(state.lastError, contains('bild'));
  });

  test('listan: öppna först, hög före låg, nyast först, avslutade sist', () async {
    final (state, server, _) = await start();
    server.addAdminIssue('låg', severity: 'lag');
    server.addAdminIssue('hög', severity: 'hog');
    server.addAdminIssue('medel', severity: 'medel');
    final closed = server.addAdminIssue('klar', severity: 'hog');
    closed['status'] = 'avslutad';
    closed['closed_at'] = DateTime.now().toUtc().toIso8601String();
    await state.refreshIssues();
    expect(state.orderedIssues.map((i) => i.description), ['hög', 'medel', 'låg', 'klar']);
    expect(state.openIssueCount, 3);
  });

  test('en annan person som loggar in får inte den förras sedda ärenden', () async {
    final alerts = FakeAlerts();
    final (state, server, store) = await start(alerts: alerts);
    server.addAdminIssue('Till Anna');
    await state.refreshIssues();
    expect(store.getJson('seen_issues'), isNotEmpty);
    server.staffId = 3;
    await state.login('http://test', 'bertil', 'hemligt');
    expect(store.getJson('seen_issues'), isNull);
    await settle(state);
  });

  // ------------------------------------------------------------------ gränssnitt
  testWidgets('fliken Ärenden: nivå i text, från admin, ej skickat och räknare i fliken', (tester) async {
    final (state, server, _) = (await tester.runAsync(start))!;
    server.addAdminIssue('Glas vid hållplatsen', severity: 'hog');
    await tester.runAsync(state.refreshIssues);
    server.mode = 'offline';
    await tester.runAsync(() => state.createIssue(position: pos, severity: Severity.lag, description: 'Klotter'));
    await tester.runAsync(() => settle(state));

    await tester.pumpWidget(app(state, const IssueList()));
    await tester.pump();
    expect(find.text('NYTT ÄRENDE'), findsOneWidget);
    expect(find.text('HÖG'), findsOneWidget);
    expect(find.text('LÅG'), findsOneWidget);
    expect(find.text('FRÅN ADMIN'), findsOneWidget);
    expect(find.text('EJ SKICKAT'), findsOneWidget);
    expect(tester.getSize(find.widgetWithText(FilledButton, 'NYTT ÄRENDE')).height, greaterThanOrEqualTo(64));

    await tester.pumpWidget(app(state, const HomeScreen(), scaffold: false));
    await tester.pump();
    expect(find.text('Ärenden'), findsOneWidget);
    expect(find.text('2'), findsWidgets, reason: 'två öppna ärenden i fliken');
    // En notis ber om fliken Ärenden.
    state.tabRequest.value = HomeTab.issues;
    await tester.pump();
    expect(find.text('NYTT ÄRENDE'), findsOneWidget);
  });

  testWidgets('nytt ärende: nivån måste väljas, bild och text är valfria', (tester) async {
    final (state, server, _) = (await tester.runAsync(start))!;
    PhotoPicker.pick = () async => jpeg;
    addTearDown(() => PhotoPicker.pick = () async => null);
    // Hög skärm, så att hela formuläret syns utan att rulla.
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    state.myPosition = pos;

    await tester.pumpWidget(root(state, const NewIssueScreen()));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    final send = find.widgetWithText(FilledButton, 'SKICKA ÄRENDE');
    expect(tester.widget<FilledButton>(send).onPressed, isNull, reason: 'ingen nivå vald');

    await tester.tap(find.text('MEDEL'));
    await tester.pump();
    for (final s in Severity.values) {
      expect(tester.getSize(find.bySemanticsLabel('Nivå ${severityLabel(s).toLowerCase()}')).height,
          greaterThanOrEqualTo(64));
    }
    await tester.tap(find.text('TA BILD'));
    await tester.pump();
    await tester.pump();
    expect(find.text('TA EN BILD TILL'), findsOneWidget);
    expect(find.textContaining('Fotografera inte personer'), findsOneWidget);

    expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
    await tester.tap(send);
    await tester.runAsync(() => settle(state));
    await tester.pump();
    expect(server.issues.values.single['severity'], 'medel');
    expect(server.photos, hasLength(1));
  });

  testWidgets('detaljer: AVSLUTAT leder till avslut med valfri kommentar', (tester) async {
    final (state, server, _) = (await tester.runAsync(start))!;
    final admin = server.addAdminIssue('Spola trappan');
    await tester.runAsync(state.refreshIssues);
    final cid = admin['client_id'] as String;

    await tester.pumpWidget(root(state, IssueDetailScreen(clientId: cid)));
    await tester.pump();
    expect(find.text('Spola trappan'), findsOneWidget);
    final done = find.widgetWithText(FilledButton, 'AVSLUTAT');
    await tester.scrollUntilVisible(done, 300, scrollable: listScroll);
    expect(tester.getSize(done).height, greaterThanOrEqualTo(64));
    await tester.tap(done);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Spolat');
    await tester.tap(find.text('MARKERA SOM AVSLUTAT'));
    await tester.runAsync(() => settle(state));
    await tester.pumpAndSettle();
    expect(server.issues[cid]!['status'], 'avslutad');
    expect(server.issues[cid]!['close_note'], 'Spolat');
    expect(find.textContaining('Avslutat'), findsWidgets);
  });

  test('nivåerna har text med god kontrast mot sin färg', () {
    for (final s in Severity.values) {
      expect(contrast(onSeverityColor(s), severityColor(s)), greaterThanOrEqualTo(4.5), reason: '$s');
    }
  });

  testWidgets('inget svämmar över på en liten telefon med största textstorleken (ärenden)', (tester) async {
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 2;
    tester.platformDispatcher.textScaleFactorTestValue = AppConfig.maxTextScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final (state, server, _) = (await tester.runAsync(start))!;
    final admin = server.addAdminIssue('En ganska lång beskrivning av ett ärende som måste få plats på skärmen');
    await tester.runAsync(state.refreshIssues);
    state.myPosition = pos;
    for (final b in Brightness.values) {
      Future<void> show(Widget w, {bool scaffold = true}) async {
        await tester.pumpWidget(app(state, w, brightness: b, scaffold: scaffold));
        await tester.pump();
      }

      await show(const IssueList());
      await show(const NewIssueScreen(), scaffold: false);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
      await tester.drag(find.byType(ListView), const Offset(0, -2000));
      await tester.pump();
      await show(IssueDetailScreen(clientId: admin['client_id'] as String), scaffold: false);
      await show(CloseIssueScreen(clientId: admin['client_id'] as String), scaffold: false);
    }
  });
}
