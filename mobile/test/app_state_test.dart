import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:korgrundan/models/models.dart';
import 'package:korgrundan/services/local_store.dart';
import 'package:korgrundan/state/app_state.dart';

/// Minnesbaserad LocalStore. Kön sorteras som i den riktiga (PendingOp.compareQueueOrder).
class FakeStore implements LocalStore {
  final Map<String, String> kv = {};
  final Map<String, String> queue = {};
  String? token;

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
  Future<void> clearSession() async {
    kv.clear();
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

  int countedFor(int binId) => emptyings.values.where((e) => e['bin_id'] == binId && e['undone'] == false).length;

  Map<String, dynamic> _bin(int id) {
    final mine = emptyings.values.where((e) => e['bin_id'] == id && e['undone'] == false).toList()
      ..sort((a, b) => (a['at'] as String).compareTo(b['at'] as String));
    return {
      'id': id,
      'name': 'Korg $id',
      'lat': 57.70 + id / 1000,
      'lng': 11.96,
      'area_id': 1,
      'status': 'ok',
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
        body = {
          'access_token': 'tok',
          'staff': {'id': 2, 'name': 'Anna', 'username': 'anna', 'role': 'staff', 'default_area_id': 1},
        };
      case '/api/areas':
        body = [
          {
            'id': 1,
            'name': 'Centrum Nord',
            'bin_ids': [1, 2],
          },
        ];
      case '/api/areas/1/bins':
        body = [_bin(1), _bin(2)];
      case '/api/sync':
        final g = gate;
        if (g != null) await g.future;
        // Täckningen kan försvinna medan anropet är på väg: då når det aldrig servern.
        if (mode == 'offline') throw http.ClientException('ingen täckning');
        final results = [];
        for (final o in ((jsonDecode(req.body) as Map)['ops'] as List).cast<Map<String, dynamic>>()) {
          if (o['type'] == 'empty' && failNextEmpty) {
            failNextEmpty = false;
            results.add({'id': o['id'], 'ok': false, 'error': 'Konflikt, försök igen', 'permanent': false});
            continue;
          }
          if (o['type'] == 'empty') {
            emptyings.putIfAbsent(o['id'] as String, () => {'bin_id': o['bin_id'], 'at': o['at'], 'undone': false});
          } else if (o['type'] == 'undo_empty') {
            emptyings[o['target_id']]?['undone'] = true;
          }
          results.add({'id': o['id'], 'ok': true, 'error': null, 'permanent': false});
        }
        if (mode == 'lostResponse') throw http.ClientException('anslutningen bröts');
        body = {'results': results, 'bins': []};
      default:
        return http.Response('{"detail":"Not Found"}', 404);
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

Future<(AppState, FakeServer, FakeStore)> start({DateTime Function()? now}) async {
  final server = FakeServer();
  final store = FakeStore();
  final state = http.runWithClient(() => AppState(store, now: now), () => MockClient(server.handle));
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
}
