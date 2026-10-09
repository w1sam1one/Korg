import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';

import '../models/models.dart';

/// Lokal lagring:
///  - Hive-boxen "kv":    cache för dagens läge, korgar, rutt och inställningar (JSON-strängar)
///  - Hive-boxen "queue": händelser som väntar på att skickas (överlever omstart av appen)
///  - Säker lagring:      inloggningstoken (Keychain / Android Keystore)
class LocalStore {
  late Box<String> _kv;
  late Box<String> _queue;
  // ignore: prefer_const_constructors
  final FlutterSecureStorage _secure = FlutterSecureStorage();

  Future<void> init() async {
    await Hive.initFlutter('korgrundan');
    _kv = await Hive.openBox<String>('kv');
    _queue = await Hive.openBox<String>('queue');
  }

  // ---------------------------------------------------------------- nyckel/värde
  String? getString(String key) => _kv.get(key);
  Future<void> setString(String key, String value) => _kv.put(key, value);
  Future<void> remove(String key) => _kv.delete(key);

  dynamic getJson(String key) {
    final s = _kv.get(key);
    if (s == null) return null;
    try {
      return jsonDecode(s);
    } catch (_) {
      return null;
    }
  }

  Future<void> setJson(String key, Object? value) => _kv.put(key, jsonEncode(value));

  // ---------------------------------------------------------------- token
  Future<String?> readToken() => _secure.read(key: 'token');
  Future<void> writeToken(String token) => _secure.write(key: 'token', value: token);
  Future<void> deleteToken() => _secure.delete(key: 'token');

  // ---------------------------------------------------------------- kö
  List<PendingOp> pendingOps() {
    final ops = <PendingOp>[];
    for (final s in _queue.values) {
      try {
        ops.add(PendingOp.fromJson(jsonDecode(s) as Map<String, dynamic>));
      } catch (_) {
        // trasig post – hoppa över
      }
    }
    ops.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return ops;
  }

  int pendingCountFor(int staffId) => pendingOps().where((o) => o.staffId == staffId).length;

  PendingOp? getOp(String id) {
    final s = _queue.get(id);
    return s == null ? null : PendingOp.fromJson(jsonDecode(s) as Map<String, dynamic>);
  }

  Future<void> addOp(PendingOp op) => _queue.put(op.id, jsonEncode(op.toJson()));
  Future<void> removeOp(String id) => _queue.delete(id);

  /// Rensar cache men behåller kön, så att osynkade tömningar inte går förlorade vid utloggning.
  Future<void> clearSession() async {
    final keep = <String, String>{};
    for (final k in ['server_url', 'theme_mode']) {
      final v = _kv.get(k);
      if (v != null) keep[k] = v;
    }
    await _kv.clear();
    await _kv.putAll(keep);
    await deleteToken();
  }
}
