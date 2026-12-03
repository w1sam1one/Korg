import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:korgrundan/models/models.dart';
import 'package:korgrundan/services/issue_alerts.dart';
import 'package:korgrundan/services/api_client.dart';
import 'package:korgrundan/services/local_store.dart';
import 'package:korgrundan/services/offline_login.dart';
import 'package:korgrundan/state/app_state.dart';

/// Minnesbaserad LocalStore. Kön sorteras som i den riktiga (PendingOp.compareQueueOrder).
class FakeStore implements LocalStore {
  final Map<String, String> kv = {};
  final Map<String, String> queue = {};
  final Map<String, String> photos = {};
  String? token;

  /// Kön utan area_day (dagens leg, som appen köar när ett leg väljs).
  Map<String, String> get work => {
        for (final e in queue.entries)
          if (!e.value.contains('"type":"area_day"')) e.key: e.value,
      };

  @override
  Future<void> init() async {}
  @override
  String? getString(String key) => kv[key];
  @override
  Future<void> setString(String key, String value) async => kv[key] = value;
  @override
  Future<void> remove(String key) async => kv.remove(key);
  @override
  dynamic getJson(String key) {
    final s = kv[key];
    return s == null ? null : jsonDecode(s);
  }

  @override
  Future<void> setJson(String key, Object? value) async => kv[key] = jsonEncode(value);
  @override
  Iterable<String> get keys => kv.keys.toList();
  String? offlineLogins;
  @override
  Future<String?> readOfflineLogins() async => offlineLogins;
  @override
  Future<void> writeOfflineLogins(String json) async => offlineLogins = json;
  @override
  Future<String?> readToken() async => token;
  @override
  Future<void> writeToken(String t) async => token = t;
  @override
  Future<void> deleteToken() async => token = null;
  @override
  List<PendingOp> pendingOps() =>
      queue.values.map((s) => PendingOp.fromJson(jsonDecode(s) as Map<String, dynamic>)).toList()
        ..sort(PendingOp.compareQueueOrder);
  @override
  int pendingCountFor(int staffId) => pendingOps().where((o) => o.staffId == staffId).length;
  @override
  PendingOp? getOp(String id) {
    final s = queue[id];
    return s == null ? null : PendingOp.fromJson(jsonDecode(s) as Map<String, dynamic>);
  }

  @override
  Future<void> addOp(PendingOp op) async => queue[op.id] = jsonEncode(op.toJson());
  @override
  Future<void> removeOp(String id) async => queue.remove(id);
  @override
  List<PendingPhoto> pendingPhotos() =>
      photos.values.map((s) => PendingPhoto.fromJson(jsonDecode(s) as Map<String, dynamic>)).toList()
        ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  @override
  Uint8List? photoData(String id) {
    final s = photos[id];
    return s == null ? null : base64Decode((jsonDecode(s) as Map)['data'] as String);
  }

  @override
  Future<void> addPhoto(PendingPhoto p, Uint8List data) async =>
      photos[p.id] = jsonEncode({...p.toJson(), 'data': base64Encode(data)});
  @override
  Future<void> removePhoto(String id) async => photos.remove(id);
  @override
  Future<void> clearSession() async {
    kv.removeWhere((k, _) => !LocalStore.keepOnLogout(k));
    token = null;
  }
}

/// Simulerad server med samma regler som backend/app/services.py:
/// tömningar är idempotenta på händelse-id, och ett ångra vars mål saknas svarar ok.
class FakeServer {
  /// Värdnamnen som anropen gått till.
  final Set<String> hosts = {};

  /// händelse-id -> {bin_id, at, undone}
  final Map<String, Map<String, dynamic>> emptyings = {};

  /// normal | offline (når inte servern) | lostResponse (servern sparar, svaret försvinner)
  String mode = 'normal';

  /// Håller kvar /api/sync-anrop tills testet släpper dem (händelsen är "på väg").
  Completer<void>? gate;

  /// Nästa tömning svarar "försök igen" (som vid en konflikt i databasen) utan att sparas.
  bool failNextEmpty = false;

  /// true = servern är äldre än API 1.3: anrop med ärendehändelser eller area_day underkänns (422).
  bool rejectIssueOps = false;

  /// Ett anrop som innehåller en händelse för den här korgen underkänns helt (422),
  /// som när servern inte kan tolka en händelse.
  int? rejectBinId;

  /// Håller kvar svaret på korglistan. Svaret visar läget när frågan kom in.
  Completer<void>? binsGate;

  /// Admins tömningsordning: korg-id -> sort_order.
  Map<int, int> sortOrders = {};

  /// Fyllnadsgrad per korg (saknas = ok).
  Map<int, String> statuses = {};

  /// Personen som loggar in.
  int staffId = 2;

  /// Lösenordet servern godtar.
  String password = 'hemligt';

  /// true = servern har API 1.3 (/api/changes och /api/snapshot). false = äldre server (404).
  bool snapshotEnabled = false;

  /// Ändringsräknaren. Ökas av servern vid varje sparad händelse och av testerna vid "adminändringar".
  int rev = 1;

  /// Antal hämtade ögonblicksbilder.
  int snapshots = 0;

  /// Håller kvar svaret på ögonblicksbilden. Svaret visar läget när frågan kom in.
  Completer<void>? snapshotGate;

  /// false = servern är äldre än API 1.2 och saknar ytuppgifter (svarar 404).
  bool tasksEnabled = true;

  /// händelse-id -> {task_id, at, undone}
  final Map<String, Map<String, dynamic>> taskDones = {};

  int taskCountedFor(int taskId) =>
      taskDones.values.where((e) => e['task_id'] == taskId && e['undone'] == false).length;

  Map<String, dynamic> _task(int id) {
    final mine = taskDones.values.where((e) => e['task_id'] == id && e['undone'] == false).toList()
      ..sort((a, b) => (a['at'] as String).compareTo(b['at'] as String));
    return {
      'id': id,
      'area_id': 1,
      'kind': id == 10 ? 'blasa' : 'plocka',
      'name': 'Yta $id',
      'note': '',
      'polygon': [
        [57.70, 11.96],
        [57.70, 11.97],
        [57.71, 11.97],
      ],
      'sort_order': null,
      'last_done_at': mine.isEmpty ? null : mine.last['at'],
      'last_done_by': mine.isEmpty ? null : 2,
    };
  }

  /// false = servern är äldre än API 1.3 och saknar ärenden.
  bool issuesEnabled = true;

  /// Ärenden: klient-id -> ärendet som servern skickar det.
  final Map<String, Map<String, dynamic>> issues = {};

  /// Leg som appen rapporterat (area_day), i ordning.
  final List<int> areaDays = [];

  /// Uppladdade bilder: bild-id -> {issue, kind, bytes}.
  final Map<String, Map<String, dynamic>> photos = {};

  /// Nästa bilduppladdning svarar så här (t.ex. 413), annars 200.
  int? nextPhotoStatus;
  int _nextIssueId = 1;

  /// Admin skapar ett ärende i leget.
  Map<String, dynamic> addAdminIssue(String text, {String severity = 'hog', String? clientId}) {
    final cid = clientId ?? 'admin-${_nextIssueId.toString().padLeft(4, '0')}-0000';
    return issues[cid] = _newIssue(cid, text, severity, 'admin', 1, DateTime.now().toUtc().toIso8601String());
  }

  Map<String, dynamic> _newIssue(String cid, String text, String severity, String source, int by, String at) => {
        'id': _nextIssueId++,
        'client_id': cid,
        'area_id': 1,
        'area_name': 'Centrum Nord',
        'lat': 57.705,
        'lng': 11.965,
        'description': text,
        'severity': severity,
        'status': 'oppen',
        'source': source,
        'created_by': by,
        'created_by_name': source == 'admin' ? 'Admin' : 'Anna',
        'created_at': at,
        'closed_at': null,
        'closed_by': null,
        'closed_by_name': null,
        'close_note': '',
        'photos': <Map<String, dynamic>>[],
      };

  List<Map<String, dynamic>> _areas() => [
        {
          'id': 1,
          'name': 'Centrum Nord',
          'bin_ids': [1, 2],
        },
        if (snapshotEnabled)
          {
            'id': 2,
            'name': 'Centrum Syd',
            'bin_ids': [3, 4],
          },
      ];

  int countedFor(int binId) => emptyings.values.where((e) => e['bin_id'] == binId && e['undone'] == false).length;

  int _areaOf(int binId) => binId <= 2 ? 1 : 2;

  Map<String, dynamic> _bin(int id) {
    final mine = emptyings.values.where((e) => e['bin_id'] == id && e['undone'] == false).toList()
      ..sort((a, b) => (a['at'] as String).compareTo(b['at'] as String));
    return {
      'id': id,
      'name': 'Korg $id',
      'lat': 57.70 + id / 1000,
      'lng': 11.96,
      'area_id': _areaOf(id),
      'status': statuses[id] ?? 'ok',
      'sort_order': sortOrders[id],
      'last_emptied_at': mine.isEmpty ? null : mine.last['at'],
      'last_emptied_by': mine.isEmpty ? null : 2,
    };
  }

  Future<http.Response> handle(http.Request req) async {
    hosts.add(req.url.host);
    if (mode == 'offline') throw http.ClientException('ingen täckning');
    Object? body;
    switch (req.url.path) {
      case '/api/auth/login':
        if ((jsonDecode(req.body) as Map)['password'] != password) {
          return http.Response('{"detail":"Fel losenord"}', 401);
        }
        body = {
          'access_token': 'tok',
          'staff': {'id': staffId, 'name': 'Anna', 'username': 'anna', 'role': 'staff', 'default_area_id': 1},
        };
      case '/api/areas':
        body = _areas();
      case '/api/changes':
        if (!snapshotEnabled) return http.Response('{"detail":"Not Found"}', 404);
        body = {'rev': rev};
      case '/api/snapshot':
        if (!snapshotEnabled) return http.Response('{"detail":"Not Found"}', 404);
        snapshots++;
        final snap = {
          'rev': rev,
          'areas': _areas(),
          'bins': [
            for (final id in [1, 2, 3, 4]) _bin(id)
          ],
          'tasks': [_task(10), _task(11)],
        };
        final sg = snapshotGate;
        if (sg != null) await sg.future;
        body = snap;
      case '/api/areas/1/bins':
        body = [_bin(1), _bin(2)];
        final bg = binsGate;
        if (bg != null) await bg.future;
      case '/api/areas/1/tasks':
        if (!tasksEnabled) return http.Response('{"detail":"Not Found"}', 404);
        body = [_task(10), _task(11)];
      case '/api/areas/1/issues':
        if (!issuesEnabled) return http.Response('{"detail":"Not Found"}', 404);
        body = issues.values.toList();
      case '/api/sync':
        final g = gate;
        if (g != null) await g.future;
        // Täckningen kan försvinna medan anropet är på väg: då når det aldrig servern.
        if (mode == 'offline') throw http.ClientException('ingen täckning');
        final results = [];
        final ops = ((jsonDecode(req.body) as Map)['ops'] as List).cast<Map<String, dynamic>>();
        const newTypes = {'issue_create', 'issue_close', 'area_day'};
        if (rejectIssueOps && ops.any((o) => newTypes.contains(o['type']))) {
          return http.Response('{"detail":"Ogiltig händelse"}', 422, headers: {'content-type': 'application/json'});
        }
        if (rejectBinId != null && ops.any((o) => o['bin_id'] == rejectBinId)) {
          return http.Response('{"detail":"Ogiltig händelse"}', 422, headers: {'content-type': 'application/json'});
        }
        for (final o in ops) {
          if (o['type'] == 'empty' && failNextEmpty) {
            failNextEmpty = false;
            results.add({'id': o['id'], 'ok': false, 'error': 'Konflikt, försök igen', 'permanent': false});
            continue;
          }
          if (o['type'] == 'empty') {
            emptyings.putIfAbsent(o['id'] as String, () => {'bin_id': o['bin_id'], 'at': o['at'], 'undone': false});
          } else if (o['type'] == 'undo_empty') {
            emptyings[o['target_id']]?['undone'] = true;
          } else if (o['type'] == 'task_done') {
            taskDones.putIfAbsent(o['id'] as String, () => {'task_id': o['task_id'], 'at': o['at'], 'undone': false});
          } else if (o['type'] == 'undo_task_done') {
            taskDones[o['target_id']]?['undone'] = true;
          } else if (o['type'] == 'area_day') {
            areaDays.add(o['area_id'] as int);
          } else if (o['type'] == 'issue_create') {
            issues.putIfAbsent(
                o['id'] as String,
                () => _newIssue(o['id'] as String, (o['text'] as String?) ?? '', o['severity'] as String, 'personal',
                    staffId, o['at'] as String));
          } else if (o['type'] == 'issue_close') {
            final i = issues[o['target_id']];
            if (i == null) {
              results.add({'id': o['id'], 'ok': false, 'error': 'Ärendet finns inte längre', 'permanent': true});
              continue;
            }
            if (i['status'] == 'oppen') {
              i['status'] = 'avslutad';
              i['closed_at'] = o['at'];
              i['closed_by'] = staffId;
              i['closed_by_name'] = 'Anna';
              i['close_note'] = o['text'] ?? '';
            }
          }
          results.add({'id': o['id'], 'ok': true, 'error': null, 'permanent': false});
          rev++;
        }
        if (mode == 'lostResponse') throw http.ClientException('anslutningen bröts');
        body = {'results': results, 'bins': []};
      default:
        final m = RegExp(r'^/api/issues/([^/]+)/photos/([^/]+)$').firstMatch(req.url.path);
        if (m != null && req.method == 'PUT') {
          final issue = issues[m.group(1)];
          if (issue == null) return http.Response('{"detail":"Ärendet finns inte (än)"}', 404);
          final st = nextPhotoStatus;
          nextPhotoStatus = null;
          if (st != null && st != 200) return http.Response('{"detail":"Nej"}', st);
          if (!photos.containsKey(m.group(2))) {
            photos[m.group(2)!] = {
              'issue': m.group(1),
              'kind': req.url.queryParameters['kind'],
              'bytes': req.bodyBytes
            };
            (issue['photos'] as List)
                .add({'id': photos.length, 'client_id': m.group(2), 'kind': req.url.queryParameters['kind']});
          }
          body = {'id': photos.length, 'client_id': m.group(2)};
        } else if (m != null && req.method == 'GET') {
          final p = photos.values.where((x) => true).toList();
          final idx = int.tryParse(m.group(2)!) ?? 0;
          if (idx < 1 || idx > p.length) return http.Response('', 404);
          return http.Response.bytes(p[idx - 1]['bytes'] as List<int>, 200, headers: {'content-type': 'image/jpeg'});
        } else {
          return http.Response('{"detail":"Not Found"}', 404);
        }
    }
    return http.Response.bytes(utf8.encode(jsonEncode(body)), 200, headers: {'content-type': 'application/json'});
  }
}

/// Väntar tills bakgrundssynken (unawaited syncNow) är klar.
Future<void> settle(AppState s) async {
  for (var i = 0; i < 200; i++) {
    await Future<void>.delayed(Duration.zero);
    if (!s.syncing) return;
  }
  fail('synken blev aldrig klar');
}

/// Låter påbörjade anrop hinna fram till den simulerade servern.
Future<void> pump() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<(AppState, FakeServer, FakeStore)> start(
    {DateTime Function()? now, bool snapshot = false, IssueAlerts? alerts, FakeServer? server}) async {
  server ??= FakeServer();
  server.snapshotEnabled = snapshot;
  final store = FakeStore();
  final state = http.runWithClient(
    // Få varv i lösenordshashen, så att testerna går fort. Riktiga appen använder standardvärdet.
    () => AppState(store, now: now, offlineLogin: OfflineLogin(iterations: 1000), alerts: alerts),
    () => MockClient(server!.handle),
  );
  addTearDown(state.dispose);
  await state.login('http://test', 'anna', 'hemligt');
  await settle(state);
  await state.selectArea(state.areas.first);
  await settle(state);
  return (state, server, store);
}

void main() {
  test('svaret försvinner: tömningen skickas igen men räknas en gång', () async {
    final (state, server, store) = await start();
    final bin = state.bins.first;

    server.mode = 'lostResponse';
    await state.markEmptied(bin);
    await settle(state);
    expect(store.queue, hasLength(1), reason: 'inget svar – händelsen ska ligga kvar i kön');
    expect(server.countedFor(bin.id), 1);

    server.mode = 'normal';
    await state.syncNow();
    expect(store.queue, isEmpty);
    expect(server.countedFor(bin.id), 1);
  });

  test('ångra medan tömningen är på väg skickar ett ångra till servern', () async {
    final (state, server, store) = await start();
    final bin = state.bins.first;

    server.gate = Completer<void>();
    final opId = await state.markEmptied(bin); // synken väntar vid grinden
    await state.undoEmptied(opId);
    server.gate!.complete();
    server.gate = null;
    await settle(state);
    await state.syncNow();

    expect(store.queue, isEmpty);
    expect(server.countedFor(bin.id), 0);
    expect(state.isDone(state.binById(bin.id)!), isFalse);
  });

  test('ångra innan appen hunnit försöka skicka: ingenting når servern', () async {
    final (state, server, store) = await start();
    final bin = state.bins.first;

    // En synk pågår redan (väntar vid grinden), så tömningen skickas inte direkt.
    await state.reportStatus(state.bins.last, BinStatus.full);
    server.gate = Completer<void>();
    final sync = state.syncNow();
    await pump();
    final opId = await state.markEmptied(bin);
    await state.undoEmptied(opId);
    server.gate!.complete();
    server.gate = null;
    await sync;
    await settle(state);
    await state.syncNow();

    expect(store.queue, isEmpty);
    expect(server.emptyings, isEmpty);
    expect(state.isDone(state.binById(bin.id)!), isFalse);
  });

  test('ångra när ingen täckning alls: tömningen räknas inte', () async {
    final (state, server, store) = await start();
    final bin = state.bins.first;

    server.mode = 'offline';
    final opId = await state.markEmptied(bin);
    await settle(state);
    await state.undoEmptied(opId);
    await settle(state);
    server.mode = 'normal';
    await state.syncNow();

    // Appen har försökt skicka tömningen och kan inte veta om den kom fram. Därför
    // skickas både tömningen och ångrat. I loggen står den som ångrad, inte räknad.
    expect(store.queue, isEmpty);
    expect(server.countedFor(bin.id), 0);
    expect(state.isDone(state.binById(bin.id)!), isFalse);
  });

  test('F1: ångra efter ett förlorat svar når servern', () async {
    final (state, server, store) = await start();
    final bin = state.bins.first;

    server.mode = 'lostResponse';
    final opId = await state.markEmptied(bin);
    await settle(state);
    expect(server.countedFor(bin.id), 1, reason: 'servern fick tömningen, men appen vet inte om det');

    await state.undoEmptied(opId);
    await settle(state);
    server.mode = 'normal';
    await state.syncNow();

    expect(store.queue, isEmpty);
    expect(server.countedFor(bin.id), 0, reason: 'den ångrade tömningen får inte räknas');
    expect(state.isDone(state.binById(bin.id)!), isFalse);
  });

  test('F1: ångra efter att appen dödats mitt i en synk når servern', () async {
    final (state, server, store) = await start();
    final bin = state.bins.first;

    server.mode = 'lostResponse';
    final opId = await state.markEmptied(bin);
    await settle(state);

    // Appen startas om. Det enda som finns kvar är det som sparats i telefonen.
    server.mode = 'offline';
    final restarted = http.runWithClient(() => AppState(store), () => MockClient(server.handle));
    addTearDown(restarted.dispose);
    await restarted.init();
    await settle(restarted);
    expect(restarted.undoableOpFor(restarted.binById(bin.id)!), opId);

    await restarted.undoEmptied(opId);
    await settle(restarted);
    server.mode = 'normal';
    await restarted.syncNow();

    expect(store.queue, isEmpty);
    expect(server.countedFor(bin.id), 0);
    expect(restarted.isDone(restarted.binById(bin.id)!), isFalse);
  });

  test('F2: telefonens klocka ställs bakåt, ångra skickas ändå efter sin tömning', () async {
    var clock = DateTime(2026, 6, 1, 12);
    final (state, server, store) = await start(now: () => clock);
    final bin = state.bins.first;

    server.gate = Completer<void>();
    final opId = await state.markEmptied(bin); // på väg, väntar vid grinden
    await pump();
    clock = clock.subtract(const Duration(hours: 1)); // klockan rättas bakåt
    await state.undoEmptied(opId);
    server.mode = 'offline'; // täckningen försvinner innan anropet kom fram
    server.gate!.complete();
    server.gate = null;
    await settle(state);
    expect(server.emptyings, isEmpty);
    expect(store.queue, hasLength(2));

    server.mode = 'normal';
    await state.syncNow();

    expect(store.queue, isEmpty);
    expect(server.countedFor(bin.id), 0, reason: 'ångra måste komma efter tömningen');
    expect(state.isDone(state.binById(bin.id)!), isFalse);
  });

  test('F3: ångra under pågående synk av fler än 100 händelser skickar inte tömningen', () async {
    final (state, server, store) = await start();
    final bin = state.bins.first;
    final other = state.bins.last;

    server.mode = 'offline';
    for (var i = 0; i < 100; i++) {
      await state.reportStatus(other, i.isEven ? BinStatus.full : BinStatus.ok);
    }
    final opId = await state.markEmptied(bin); // händelse 101, hamnar i andra gruppen
    await settle(state);
    expect(store.queue, hasLength(101));

    server.mode = 'normal';
    server.gate = Completer<void>();
    final sync = state.syncNow(); // första gruppen väntar vid grinden
    await pump();
    await state.undoEmptied(opId);
    server.gate!.complete();
    server.gate = null;
    await sync;
    await settle(state);
    await state.syncNow();

    expect(store.queue, isEmpty);
    expect(server.emptyings, isEmpty, reason: 'en struken händelse får inte skickas');
    expect(state.isDone(state.binById(bin.id)!), isFalse);
  });

  test('ångra ligger kvar i kön när servern ber appen skicka tömningen igen', () async {
    final (state, server, store) = await start();
    final bin = state.bins.first;

    server.mode = 'offline';
    final opId = await state.markEmptied(bin);
    await settle(state);
    await state.undoEmptied(opId);
    await settle(state);

    server.mode = 'normal';
    server.failNextEmpty = true;
    await state.syncNow();
    expect(store.queue, hasLength(2), reason: 'ångrat får inte försvinna före sin tömning');

    await state.syncNow();
    expect(store.queue, isEmpty);
    expect(server.countedFor(bin.id), 0);
  });

  group('låst serveradress (ALLOW_SERVER_CHANGE=false)', () {
    test('en sparad adress från ett tidigare bygge används inte', () async {
      final server = FakeServer();
      final store = FakeStore()..kv['server_url'] = 'http://falsk.example';
      final state = http.runWithClient(
        () => AppState(store, allowServerChange: false, buildApiUrl: 'https://riktig.example'),
        () => MockClient(server.handle),
      );
      addTearDown(state.dispose);
      expect(state.api.baseUrl, 'https://riktig.example');

      // Inte ens en adress som skickas in vid inloggningen får användas.
      await state.login('http://falsk.example', 'anna', 'hemligt');
      await settle(state);

      expect(server.hosts, {'riktig.example'}, reason: 'lösenordet får bara gå till byggets server');
      expect(state.api.baseUrl, 'https://riktig.example');
      expect(store.kv.containsKey('server_url'), isFalse, reason: 'den gamla adressen ska rensas');
    });

    test('olåst bygge (test) använder den sparade adressen', () async {
      final store = FakeStore()..kv['server_url'] = 'http://labb.example';
      final state = AppState(store, allowServerChange: true, buildApiUrl: 'https://riktig.example');
      addTearDown(state.dispose);
      expect(state.api.baseUrl, 'http://labb.example');
    });
  });

  test('ny dag kräver att leget väljs igen', () async {
    var clock = DateTime(2026, 6, 1, 15);
    final (state, _, _) = await start(now: () => clock);
    expect(state.needsArea, isFalse);

    state.checkNewDay();
    expect(state.needsArea, isFalse, reason: 'samma dag: ingen fråga mitt i passet');

    clock = DateTime(2026, 6, 2, 6);
    state.checkNewDay();
    expect(state.needsArea, isTrue);

    await state.selectArea(state.areas.first);
    await settle(state);
    expect(state.needsArea, isFalse);
  });

  test('ny dag kräver nytt leg även när appen startas om', () async {
    var clock = DateTime(2026, 6, 1, 15);
    final (_, server, store) = await start(now: () => clock);

    clock = DateTime(2026, 6, 2, 6);
    final restarted = http.runWithClient(() => AppState(store, now: () => clock), () => MockClient(server.handle));
    addTearDown(restarted.dispose);
    await restarted.init();
    await settle(restarted);

    expect(restarted.currentArea, isNotNull);
    expect(restarted.needsArea, isTrue);
  });

  test('köade händelser ligger kvar ovanpå serverns korglista', () async {
    final (state, server, store) = await start();
    final bin = state.bins.first;
    final other = state.bins.last;

    server.gate = Completer<void>(); // synken fastnar, händelserna ligger kvar i kön
    await state.markEmptied(bin);
    await state.reportStatus(other, BinStatus.full);
    await state.refreshBins(); // servern känner inte till något av detta än

    expect(store.queue, hasLength(2));
    expect(state.isDone(state.binById(bin.id)!), isTrue);
    expect(state.binById(other.id)!.status, BinStatus.full);

    server.gate!.complete();
    server.gate = null;
    await settle(state);
  });

  test('en trasig händelse (422) blockerar inte resten av kön', () async {
    final (state, server, store) = await start();
    final bin = state.bins.first;
    final other = state.bins.last;

    server.mode = 'offline';
    await state.reportStatus(other, BinStatus.full); // den här underkänner servern
    await state.markEmptied(bin);
    await settle(state);

    server.mode = 'normal';
    server.rejectBinId = other.id;
    await state.syncNow();

    expect(store.queue, isEmpty, reason: 'den trasiga händelsen tas bort, resten skickas');
    expect(server.countedFor(bin.id), 1);
    expect(state.lastError, isNotNull);
  });

  test('ett gammalt svar på korglistan skriver inte över en nyss synkad tömning', () async {
    final (state, server, store) = await start();
    final bin = state.bins.first;

    server.binsGate = Completer<void>();
    final refresh = state.refreshBins(); // servern svarar med läget FÖRE tömningen
    await pump();
    await state.markEmptied(bin);
    await settle(state);
    expect(store.queue, isEmpty, reason: 'tömningen är synkad och kvitterad');
    expect(server.countedFor(bin.id), 1);

    server.binsGate!.complete(); // nu kommer det gamla svaret fram
    server.binsGate = null;
    await refresh;
    await settle(state);

    expect(state.isDone(state.binById(bin.id)!), isTrue);
  });

  test('en tömning under pågående synk skickas direkt efteråt, utan att vänta på nästa tidsstyrda synk', () async {
    final (state, server, store) = await start();
    server.gate = Completer<void>();
    await state.markEmptied(state.binById(1)!); // synken väntar vid grinden
    await pump();
    await state.markEmptied(state.binById(2)!); // köas medan synken pågår
    expect(store.queue, hasLength(2));

    server.gate!.complete();
    server.gate = null;
    await pump();
    await settle(state);

    expect(store.queue, isEmpty, reason: 'den andra tömningen ska skickas av en ny synk direkt');
    expect(server.countedFor(2), 1);
  });

  test('utan täckning startas ingen extra synk i en slinga', () async {
    final (state, server, store) = await start();
    server.gate = Completer<void>();
    await state.markEmptied(state.binById(1)!);
    await pump();
    await state.markEmptied(state.binById(2)!);
    server.mode = 'offline';
    server.gate!.complete();
    server.gate = null;
    await pump();
    await settle(state);

    expect(state.syncing, isFalse);
    expect(state.online, isFalse);
    expect(store.queue, hasLength(2), reason: 'allt ligger kvar till nästa försök');
  });

  test('en annan person loggar in utan utloggning: förra personens leg och runda rensas', () async {
    final (state, server, store) = await start();
    await state.markEmptied(state.binById(1)!);
    await settle(state);
    await state.startNewRound();
    expect(store.kv.containsKey('current_area'), isTrue);

    server.staffId = 3;
    await state.login('http://test', 'bertil', 'hemligt');
    await settle(state);

    expect(state.currentArea, isNull);
    expect(state.needsArea, isTrue);
    for (final k in ['current_area', 'area_date', 'my_empties', 'my_tasks', 'round_start']) {
      expect(store.kv.containsKey(k), isFalse, reason: '$k ska inte ligga kvar till nästa start');
    }
  });

  test('köat ångra ställer tillbaka fyllnadsgraden ovanpå serverns korglista', () async {
    final (state, server, _) = await start();
    server.statuses = {1: 'full'};
    await state.refreshBins();
    expect(state.binById(1)!.status, BinStatus.full);

    final opId = await state.markEmptied(state.binById(1)!);
    await settle(state);
    server.statuses = {}; // servern har sparat tömningen: korgen är OK
    server.gate = Completer<void>();
    await state.undoEmptied(opId); // ångrat väntar vid grinden
    await pump();
    await state.refreshBins();

    expect(state.binById(1)!.status, BinStatus.full, reason: 'ångrat ligger i kön och ska synas');
    expect(state.isDone(state.binById(1)!), isFalse);
    server.gate!.complete();
    server.gate = null;
    await settle(state);
  });

  group('admins tömningsordning', () {
    test('en korg utan plats i ordningen kommer sist och blir nästa när de andra är tömda', () async {
      final (state, server, _) = await start();
      server.sortOrders = {2: 1}; // korg 1 är ny och saknar plats
      await state.refreshBins();

      expect(state.orderedBins.map((b) => b.id), [2, 1]);
      expect(state.nextBin?.id, 2);
      expect(state.routeNumber(state.binById(1)!), isNull);

      await state.markEmptied(state.binById(2)!);
      await settle(state);
      expect(state.nextBin?.id, 1, reason: 'korgen utan plats ska inte glömmas bort');
    });

    test('listan och numren följer admins ordning, inte namnen', () async {
      final (state, server, _) = await start();
      server.sortOrders = {2: 1, 1: 2};
      await state.refreshBins();

      expect(state.hasAdminOrder, isTrue);
      expect(state.orderedBins.map((b) => b.id), [2, 1]);
      expect(state.routeNumber(state.binById(2)!), 1);
      expect(state.nextBin?.id, 2);

      await state.markEmptied(state.binById(2)!);
      await settle(state);
      expect(state.nextBin?.id, 1, reason: 'tömd korg hamnar sist, nästa i ordningen visas');
    });

    test('numren blir i följd även om en korg i ordningen tagits bort', () async {
      final (state, server, _) = await start();
      server.sortOrders = {1: 3, 2: 7};
      await state.refreshBins();
      expect(state.routeNumber(state.binById(1)!), 1);
      expect(state.routeNumber(state.binById(2)!), 2);
    });

    test('utan ordning finns ingen nästa korg och listan är i namnordning', () async {
      final (state, _, _) = await start();
      expect(state.hasAdminOrder, isFalse);
      expect(state.nextBin, isNull);
      expect(state.orderedBins.map((b) => b.name), ['Korg 1', 'Korg 2']);
    });

    test('ett sparat ruttförslag från en äldre app används inte', () async {
      final (_, server, store) = await start();
      store.kv['route_1'] = jsonEncode({
        'provider': 'local',
        'order': [2, 1],
        'distance_m': 100.0,
        'duration_s': null,
        'geometry': <List<double>>[],
        'road_geometry': false,
        'warnings': <String>[],
        'created_at': DateTime.utc(2026, 11, 30).toIso8601String(),
      });
      final restarted = http.runWithClient(() => AppState(store), () => MockClient(server.handle));
      addTearDown(restarted.dispose);
      await restarted.init();
      await settle(restarted);
      expect(restarted.route, isNull);
    });
  });

  group('ytuppgifter', () {
    test('ytorna hämtas med korgarna', () async {
      final (state, _, store) = await start();
      expect(state.tasks.map((t) => t.id), [10, 11]);
      expect(state.taskById(10)!.kind, TaskKind.blasa);
      expect(state.taskById(10)!.polygon, hasLength(3));
      expect(store.kv.containsKey('tasks_1'), isTrue, reason: 'sparas för offline');
    });

    test('en äldre server utan ytuppgifter (404) stoppar inte korglistan', () async {
      final server = FakeServer()..tasksEnabled = false;
      final store = FakeStore();
      final state = http.runWithClient(() => AppState(store), () => MockClient(server.handle));
      addTearDown(state.dispose);
      await state.login('http://test', 'anna', 'hemligt');
      await settle(state);
      await state.selectArea(state.areas.first);
      await settle(state);
      expect(state.bins, hasLength(2));
      expect(state.tasks, isEmpty);
      expect(state.lastError, isNull);
    });

    test('klar offline: köas, syns direkt och räknas en gång när täckningen kommer', () async {
      final (state, server, store) = await start();
      final task = state.taskById(11)!;

      server.mode = 'offline';
      await state.markTaskDone(task);
      await settle(state);
      expect(store.queue, hasLength(1));
      expect(state.isTaskDone(state.taskById(11)!), isTrue);
      expect(state.taskDoneCount, 1);

      server.mode = 'normal';
      await state.syncNow();
      await state.syncNow();
      expect(store.queue, isEmpty);
      expect(server.taskCountedFor(11), 1);
      expect(state.isTaskDone(state.taskById(11)!), isTrue);
      expect(state.orderedTasks.last.id, 11, reason: 'klara ytor hamnar sist');
    });

    test('ångra efter ett förlorat svar når servern', () async {
      final (state, server, store) = await start();
      final task = state.taskById(10)!;

      server.mode = 'lostResponse';
      final opId = await state.markTaskDone(task);
      await settle(state);
      expect(server.taskCountedFor(10), 1);
      expect(state.undoableTaskOpFor(state.taskById(10)!), opId);

      server.mode = 'normal';
      await state.undoTaskDone(opId);
      await settle(state);
      await state.syncNow();
      expect(store.queue, isEmpty);
      expect(server.taskCountedFor(10), 0, reason: 'servern fick undo_task_done');
      expect(state.isTaskDone(state.taskById(10)!), isFalse);
    });

    test('ångra innan appen hunnit skicka: ingenting når servern', () async {
      final (state, server, store) = await start();

      // En synk pågår redan (väntar vid grinden), så uppgiften skickas inte direkt.
      await state.reportStatus(state.bins.last, BinStatus.full);
      server.gate = Completer<void>();
      final sync = state.syncNow();
      await pump();
      final opId = await state.markTaskDone(state.taskById(10)!);
      expect(store.getOp(opId)!.sent, isFalse);
      await state.undoTaskDone(opId);
      server.gate!.complete();
      server.gate = null;
      await sync;
      await settle(state);
      await state.syncNow();

      expect(store.queue, isEmpty);
      expect(server.taskDones, isEmpty);
      expect(state.isTaskDone(state.taskById(10)!), isFalse);
    });

    test('köade ytuppgifter ligger kvar ovanpå serverns lista', () async {
      final (state, server, store) = await start();
      server.gate = Completer<void>();
      await state.markTaskDone(state.taskById(10)!);
      await state.refreshBins(); // servern känner inte till uppgiften än
      expect(store.work, hasLength(1));
      expect(state.isTaskDone(state.taskById(10)!), isTrue);
      server.gate!.complete();
      server.gate = null;
      await settle(state);
    });

    test('ny runda visar ytorna som inte klara igen', () async {
      var clock = DateTime(2026, 6, 1, 8);
      final (state, _, _) = await start(now: () => clock);
      await state.markTaskDone(state.taskById(10)!);
      await settle(state);
      clock = DateTime(2026, 6, 1, 13);
      await state.startNewRound();
      expect(state.isTaskDone(state.taskById(10)!), isFalse);
      expect(state.undoableTaskOpFor(state.taskById(10)!), isNull);
    });
  });

  group('bakgrundsuppdatering och alla leg i telefonen (API 1.3)', () {
    test('alla leg sparas, och ett annat leg kan väljas och tömmas utan täckning', () async {
      final (state, server, store) = await start(snapshot: true);
      expect(state.areas.map((a) => a.id), [1, 2]);
      expect(store.getJson('bins_2'), hasLength(2), reason: 'leg 2 ska finnas i telefonen fast det inte valts');

      server.mode = 'offline';
      await state.selectArea(state.areas.firstWhere((a) => a.id == 2));
      expect(state.bins.map((b) => b.id), [3, 4]);
      await state.markEmptied(state.bins.first);
      await settle(state);
      expect(store.work, hasLength(1));
      expect(state.isDone(state.binById(3)!), isTrue);

      // Byt fram och tillbaka offline: tömningen syns fortfarande.
      await state.selectArea(state.areas.firstWhere((a) => a.id == 1));
      await state.selectArea(state.areas.firstWhere((a) => a.id == 2));
      expect(state.isDone(state.binById(3)!), isTrue);

      server.mode = 'normal';
      await state.syncNow();
      expect(store.queue, isEmpty);
      expect(server.countedFor(3), 1);
      expect(state.isDone(state.binById(3)!), isTrue);
    });

    test('allt hämtas bara när något ändrats, och admins ändring syns vid nästa synk', () async {
      final (state, server, _) = await start(snapshot: true);
      final before = server.snapshots;
      await state.syncNow();
      await state.syncNow();
      expect(server.snapshots, before, reason: 'ingen ändring: bara den lilla frågan, ingen ny hämtning');

      // Admin sätter tömningsordningen.
      server.sortOrders = {2: 1, 1: 2};
      server.rev++;
      await state.syncNow();
      expect(server.snapshots, before + 1);
      expect(state.orderedBins.map((b) => b.id), [2, 1]);
    });

    test('ett gammalt svar på ögonblicksbilden döljer inte en nyss kvitterad tömning', () async {
      final (state, server, store) = await start(snapshot: true);
      final bin = state.bins.first;
      server.mode = 'offline';
      await state.markEmptied(bin);
      await settle(state);
      server.mode = 'normal';

      // Bakgrundshämtningen startar före tömningen men svarar efter att den kvitterats.
      server.rev++;
      server.snapshotGate = Completer<void>();
      final refresh = state.refreshData();
      await pump();
      await state.syncNow(refresh: false);
      expect(store.queue, isEmpty);
      server.snapshotGate!.complete();
      server.snapshotGate = null;
      await refresh;

      expect(state.isDone(state.binById(bin.id)!), isTrue);
    });

    test('en äldre server utan räknaren (404) fungerar som förut', () async {
      final (state, server, _) = await start();
      expect(server.snapshots, 0);
      expect(state.bins.map((b) => b.id), [1, 2]);
      server.sortOrders = {2: 1, 1: 2};
      await state.syncNow();
      expect(state.orderedBins.map((b) => b.id), [2, 1]);
    });
  });

  group('inloggning utan server', () {
    Future<(AppState, FakeServer, FakeStore)> loggedOutOffline({DateTime Function()? now}) async {
      final (state, server, store) = await start(snapshot: true, now: now);
      await state.logout();
      server.mode = 'offline';
      return (state, server, store);
    }

    test('den som loggat in förut kommer in, tömmer, och allt skickas när servern nås', () async {
      final (state, server, store) = await loggedOutOffline();
      expect(store.token, isNull);
      expect(store.offlineLogins, isNot(contains('hemligt')), reason: 'lösenordet får aldrig sparas');

      await state.login('http://test', 'Anna', 'hemligt');
      expect(state.loggedIn, isTrue);
      expect(state.offlineSession, isTrue);
      expect(state.online, isFalse);
      expect(state.areas.map((a) => a.id), [1, 2], reason: 'leglistan finns kvar i telefonen');

      await state.selectArea(state.areas.firstWhere((a) => a.id == 2));
      expect(state.bins.map((b) => b.id), [3, 4]);
      await state.markEmptied(state.bins.first);
      await settle(state);
      expect(store.work, hasLength(1));

      server.mode = 'normal';
      await state.syncNow();
      expect(state.offlineSession, isFalse);
      expect(store.token, 'tok');
      expect(store.queue, isEmpty);
      expect(server.countedFor(3), 1);
      expect(state.authExpired, isFalse);
    });

    test('ingen tidigare inloggning på telefonen: kräver server', () async {
      final server = FakeServer()..mode = 'offline';
      final store = FakeStore();
      final state = http.runWithClient(
        () => AppState(store, offlineLogin: OfflineLogin(iterations: 1000)),
        () => MockClient(server.handle),
      );
      addTearDown(state.dispose);
      await expectLater(state.login('http://test', 'anna', 'hemligt'), throwsA(isA<ApiException>()));
      expect(state.loggedIn, isFalse);
    });

    test('fel lösenord släpps inte in, och efter 5 fel i rad är det spärrat', () async {
      final (state, _, _) = await loggedOutOffline();
      for (var i = 0; i < OfflineLogin.maxFailures; i++) {
        await expectLater(state.login('http://test', 'anna', 'fel$i'), throwsA(isA<ApiException>()));
      }
      expect(state.loggedIn, isFalse);
      await expectLater(
        state.login('http://test', 'anna', 'hemligt'),
        throwsA(isA<ApiException>().having((e) => e.message, 'message', contains('För många'))),
      );
      expect(state.loggedIn, isFalse);
    });

    test('mer än 7 dagar sedan inloggning med kontakt: kräver server', () async {
      var clock = DateTime(2026, 12, 1, 7);
      final (state, _, _) = await loggedOutOffline(now: () => clock);
      clock = clock.add(const Duration(days: 8));
      await expectLater(state.login('http://test', 'anna', 'hemligt'), throwsA(isA<ApiException>()));
      expect(state.loggedIn, isFalse);
    });

    test('bytt lösenord på servern: logga in igen, kön ligger kvar', () async {
      final (state, server, store) = await loggedOutOffline();
      await state.login('http://test', 'anna', 'hemligt');
      await state.selectArea(state.areas.first);
      await state.markEmptied(state.bins.first);
      await settle(state);

      server.password = 'nytt-losen';
      server.mode = 'normal';
      await state.syncNow();
      expect(state.authExpired, isTrue);
      expect(store.work, hasLength(1), reason: 'tömningen får inte försvinna');
      expect(server.countedFor(1), 0);

      await state.login('http://test', 'anna', 'nytt-losen');
      await settle(state);
      expect(store.queue, isEmpty);
      expect(server.countedFor(1), 1);
    });
  });

  test('PBKDF2-SHA256 ger samma svar som testvektorn i RFC 7914', () {
    final out = OfflineLogin.pbkdf2(utf8.encode('passwd'), utf8.encode('salt'), 1);
    final hex = out.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    expect(hex, '55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc');
  });
}
