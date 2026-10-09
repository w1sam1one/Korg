import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:korgrundan/models/models.dart';
import 'package:korgrundan/services/local_store.dart';
import 'package:korgrundan/state/app_state.dart';

/// Minnesbaserad LocalStore. Kön sorteras som i den riktiga (efter createdAt).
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
        ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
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
  /// händelse-id -> {bin_id, at, undone}
  final Map<String, Map<String, dynamic>> emptyings = {};

  /// normal | offline (når inte servern) | lostResponse (servern sparar, svaret försvinner)
  String mode = 'normal';

  /// Håller kvar /api/sync-anrop tills testet släpper dem (händelsen är "på väg").
  Completer<void>? gate;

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
        final results = [];
        for (final o in ((jsonDecode(req.body) as Map)['ops'] as List).cast<Map<String, dynamic>>()) {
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

Future<(AppState, FakeServer, FakeStore)> start() async {
  final server = FakeServer();
  final store = FakeStore();
  final state = http.runWithClient(() => AppState(store), () => MockClient(server.handle));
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

  test('ångra när ingen täckning alls: ingenting når servern', () async {
    final (state, server, store) = await start();
    final bin = state.bins.first;

    server.mode = 'offline';
    final opId = await state.markEmptied(bin);
    await settle(state);
    await state.undoEmptied(opId);
    await settle(state);
    server.mode = 'normal';
    await state.syncNow();

    expect(store.queue, isEmpty);
    expect(server.emptyings, isEmpty);
    expect(state.isDone(state.binById(bin.id)!), isFalse);
  });
}
