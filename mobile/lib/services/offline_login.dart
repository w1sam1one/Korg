import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../models/models.dart';

/// Inloggning utan kontakt med servern.
///
/// När någon loggar in med kontakt sparas en saltad hash av lösenordet (PBKDF2-SHA256)
/// i telefonens säkra lagring (Keystore/Keychain), aldrig själva lösenordet. Samma
/// person kan sedan logga in utan server i [maxAge]. Efter [maxFailures] fel lösenord
/// i rad är det spärrat tills personen loggat in med kontakt igen, så att någon som
/// hittar en telefon inte kan prova lösenord hur länge som helst.
///
/// Servern kontrollerar fortfarande allt: tömningarna skickas först när appen har
/// loggat in mot servern (med det lösenord som skrevs, som bara finns i minnet).
/// Har kontot stängts av eller lösenordet bytts får personen logga in på nytt.
class OfflineLogin {
  OfflineLogin({this.iterations = defaultIterations});

  static const int defaultIterations = 60000;
  static const Duration maxAge = Duration(days: 7);
  static const int maxFailures = 5;

  /// Högst så här många personer per telefon (de som loggat in senast behålls).
  static const int maxPeople = 10;

  final int iterations;

  /// username -> {staff, salt, hash, iterations, at, failures}
  static Map<String, Map<String, dynamic>> decode(String? json) {
    if (json == null) return {};
    try {
      final j = jsonDecode(json);
      if (j is! Map) return {};
      return {
        for (final e in j.entries)
          if (e.value is Map) e.key as String: (e.value as Map).cast<String, dynamic>(),
      };
    } catch (_) {
      return {};
    }
  }

  static String encode(Map<String, Map<String, dynamic>> all) => jsonEncode(all);

  static String key(String username) => username.trim().toLowerCase();

  /// Lägger till eller uppdaterar en person efter en lyckad inloggning med kontakt.
  Future<Map<String, Map<String, dynamic>>> remember(
    Map<String, Map<String, dynamic>> all, {
    required String username,
    required String password,
    required Staff staff,
    required DateTime now,
  }) async {
    final hash = await _pbkdf2Async(utf8.encode(password), salt16(), iterations);
    final out = Map<String, Map<String, dynamic>>.from(all)
      ..[key(username)] = {
        'staff': staff.toJson(),
        'salt': base64Encode(hash.salt),
        'hash': base64Encode(hash.hash),
        'iterations': iterations,
        'at': now.toUtc().toIso8601String(),
        'failures': 0,
      };
    if (out.length > maxPeople) {
      final oldest = out.entries.toList()..sort((a, b) => (a.value['at'] as String).compareTo(b.value['at'] as String));
      for (final e in oldest.take(out.length - maxPeople)) {
        out.remove(e.key);
      }
    }
    return out;
  }

  /// Kontrollerar lösenordet. Returnerar personen, eller ett [OfflineLoginError].
  /// [all] uppdateras (antal fel i rad) och ska sparas efteråt.
  static Future<Object> check(
      Map<String, Map<String, dynamic>> all, String username, String password, DateTime now) async {
    final e = all[key(username)];
    if (e == null) return OfflineLoginError.unknown;
    final at = DateTime.tryParse(e['at'] as String? ?? '');
    if (at == null || now.difference(at) > maxAge) return OfflineLoginError.tooOld;
    final failures = (e['failures'] as int?) ?? 0;
    if (failures >= maxFailures) return OfflineLoginError.locked;
    final h = await _pbkdf2Async(
        utf8.encode(password), base64Decode(e['salt'] as String), (e['iterations'] as int?) ?? defaultIterations);
    final ok = _sameBytes(h.hash, base64Decode(e['hash'] as String));
    if (!ok) {
      e['failures'] = failures + 1;
      return e['failures'] as int >= maxFailures ? OfflineLoginError.locked : OfflineLoginError.wrongPassword;
    }
    e['failures'] = 0;
    return Staff.fromJson((e['staff'] as Map).cast<String, dynamic>());
  }

  static Uint8List salt16() {
    final rnd = Random.secure();
    return Uint8List.fromList(List.generate(16, (_) => rnd.nextInt(256)));
  }

  /// Räknas i en egen tråd, så att inloggningsskärmen inte fryser medan hashen räknas.
  static Future<({List<int> salt, List<int> hash})> _pbkdf2Async(List<int> password, List<int> salt, int iterations) =>
      Isolate.run(() => (salt: salt, hash: pbkdf2(password, salt, iterations)));

  /// PBKDF2-HMAC-SHA256 med 32 bytes utdata (ett block).
  static List<int> pbkdf2(List<int> password, List<int> salt, int iterations) {
    final hmac = Hmac(sha256, password);
    var u = hmac.convert([...salt, 0, 0, 0, 1]).bytes;
    final t = Uint8List.fromList(u);
    for (var i = 1; i < iterations; i++) {
      u = hmac.convert(u).bytes;
      for (var j = 0; j < t.length; j++) {
        t[j] ^= u[j];
      }
    }
    return t;
  }

  static bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}

enum OfflineLoginError {
  unknown('Ingen kontakt med servern. Första gången du loggar in på den här telefonen behövs kontakt med servern.'),
  tooOld(
      'Ingen kontakt med servern. Du har inte loggat in med kontakt på över 7 dagar. Försök igen där det finns täckning.'),
  locked('För många fel lösenord. Logga in där det finns täckning.'),
  wrongPassword('Fel användarnamn eller lösenord.');

  const OfflineLoginError(this.message);
  final String message;
}
