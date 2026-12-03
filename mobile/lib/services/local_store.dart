import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';

import '../models/models.dart';

/// Lokal lagring:
///  - Hive-boxen "kv":    cache för dagens leg, korgar, rutt och inställningar (JSON-strängar)
///  - Hive-boxen "queue": händelser som väntar på att skickas (överlever omstart av appen)
///  - Hive-boxen "photos": ärendebilder som väntar på att laddas upp (uppgifter + bilden i base64)
///  - Säker lagring:      inloggningstoken (Keychain / Android Keystore)
class LocalStore {
  late Box<String> _kv;
  late Box<String> _queue;
  late Box<String> _photos;
  // ignore: prefer_const_constructors
  final FlutterSecureStorage _secure = FlutterSecureStorage();

  Future<void> init() async {
    await Hive.initFlutter('korgrundan');
    _kv = await Hive.openBox<String>('kv');
    _queue = await Hive.openBox<String>('queue');
    _photos = await Hive.openBox<String>('photos');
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

  /// Alla nycklar i cachen (för att städa bort leg som inte finns längre).
  Iterable<String> get keys => _kv.keys.cast<String>();

  // ---------------------------------------------------------------- token
  Future<String?> readToken() => _secure.read(key: 'token');
  Future<void> writeToken(String token) => _secure.write(key: 'token', value: token);
  Future<void> deleteToken() => _secure.delete(key: 'token');

  // ---------------------------------------------------------------- offline-inloggning
  /// Uppgifterna för inloggning utan server (saltade lösenordshashar, se OfflineLogin).
  /// Ligger i säker lagring och finns kvar efter utloggning.
  Future<String?> readOfflineLogins() => _secure.read(key: 'offline_logins');
  Future<void> writeOfflineLogins(String json) => _secure.write(key: 'offline_logins', value: json);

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
    ops.sort(PendingOp.compareQueueOrder);
    return ops;
  }

  int pendingCountFor(int staffId) => pendingOps().where((o) => o.staffId == staffId).length;

  PendingOp? getOp(String id) {
    final s = _queue.get(id);
    return s == null ? null : PendingOp.fromJson(jsonDecode(s) as Map<String, dynamic>);
  }

  Future<void> addOp(PendingOp op) => _queue.put(op.id, jsonEncode(op.toJson()));
  Future<void> removeOp(String id) => _queue.delete(id);

  // ---------------------------------------------------------------- bilder som väntar
  List<PendingPhoto> pendingPhotos() {
    final list = <PendingPhoto>[];
    for (final s in _photos.values) {
      try {
        list.add(PendingPhoto.fromJson(jsonDecode(s) as Map<String, dynamic>));
      } catch (_) {
        // trasig post – hoppa över
      }
    }
    list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return list;
  }

  Uint8List? photoData(String id) {
    final s = _photos.get(id);
    if (s == null) return null;
    try {
      final data = (jsonDecode(s) as Map<String, dynamic>)['data'] as String?;
      return data == null ? null : base64Decode(data);
    } catch (_) {
      return null;
    }
  }

  Future<void> addPhoto(PendingPhoto p, Uint8List data) =>
      _photos.put(p.id, jsonEncode({...p.toJson(), 'data': base64Encode(data)}));
  Future<void> removePhoto(String id) => _photos.delete(id);

  /// Det som finns kvar efter utloggning: inställningar, och leg, korgar och ytor
  /// (samma för all personal), så att nästa person kan logga in och arbeta utan server.
  /// Personens egna uppgifter (vem, dagens leg, runda, ångra) rensas.
  static bool keepOnLogout(String key) =>
      key == 'server_url' ||
      key == 'theme_mode' ||
      key == 'areas' ||
      key == 'rev' ||
      RegExp(r'^(bins|tasks)_\d+$').hasMatch(key);

  /// Rensar personens uppgifter men behåller kön, så att osynkade tömningar inte går
  /// förlorade vid utloggning, och det som [keepOnLogout] behåller.
  Future<void> clearSession() async {
    final keep = <String, String>{};
    for (final k in keys) {
      final v = _kv.get(k);
      if (v != null && keepOnLogout(k)) keep[k] = v;
    }
    await _kv.clear();
    await _kv.putAll(keep);
    await deleteToken();
  }
}
