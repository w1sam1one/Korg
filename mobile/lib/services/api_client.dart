import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import '../config.dart';
import '../models/models.dart';

class ApiException implements Exception {
  final int? statusCode;
  final String message;

  /// true = ingen kontakt med servern (dålig täckning, server nere osv).
  final bool offline;

  const ApiException(this.statusCode, this.message) : offline = false;
  const ApiException.offline(this.message)
      : statusCode = null,
        offline = true;

  bool get unauthorized => statusCode == 401;

  @override
  String toString() => message;
}

class ApiClient {
  ApiClient({required String baseUrl}) : _baseUrl = _clean(baseUrl);

  final http.Client _http = http.Client();
  String _baseUrl;
  String? token;

  String get baseUrl => _baseUrl;
  set baseUrl(String v) => _baseUrl = _clean(v);

  /// Städar en serveradress: tar bort mellanslag och avslutande "/",
  /// och lägger till https:// om användaren bara skrev värdnamnet.
  static String _clean(String url) {
    var u = url.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    if (u.isNotEmpty && !u.contains('://')) u = 'https://$u';
    return u;
  }

  /// Returnerar ett felmeddelande om adressen inte går att använda, annars null.
  static String? validateUrl(String url) {
    final uri = Uri.tryParse(_clean(url));
    if (uri == null || uri.host.isEmpty || !(uri.scheme == 'https' || uri.scheme == 'http')) {
      return 'Ogiltig serveradress. Exempel: https://korgrundan.example.se';
    }
    return null;
  }

  /// Skickar ett anrop och returnerar svaret, eller kastar [ApiException].
  Future<http.Response> _raw(
    http.BaseRequest req, {
    Duration timeout = const Duration(seconds: 12),
  }) async {
    req.headers['X-App-Version'] = AppConfig.appVersion;
    if (token != null) req.headers['Authorization'] = 'Bearer $token';
    final http.Response res;
    try {
      final streamed = await _http.send(req).timeout(timeout);
      res = await http.Response.fromStream(streamed).timeout(timeout);
    } on TimeoutException {
      throw const ApiException.offline('Servern svarar inte (ingen täckning?)');
    } on SocketException {
      throw const ApiException.offline('Ingen anslutning till servern');
    } on http.ClientException {
      throw const ApiException.offline('Ingen anslutning till servern');
    } on HandshakeException {
      throw const ApiException.offline('Säker anslutning misslyckades');
    }
    if (res.statusCode >= 200 && res.statusCode < 300) return res;
    throw ApiException(res.statusCode, _errorMessage(res.statusCode, utf8.decode(res.bodyBytes, allowMalformed: true)));
  }

  Future<dynamic> _send(
    String method,
    String path, {
    Object? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    var uri = Uri.parse('$_baseUrl$path');
    if (query != null) uri = uri.replace(queryParameters: query);
    final req = http.Request(method, uri);
    req.headers['Accept'] = 'application/json';
    req.headers['X-App-Version'] = AppConfig.appVersion;
    if (token != null) req.headers['Authorization'] = 'Bearer $token';
    if (body != null) {
      req.headers['Content-Type'] = 'application/json; charset=utf-8';
      req.body = jsonEncode(body);
    }

    final http.Response res;
    try {
      final streamed = await _http.send(req).timeout(timeout);
      res = await http.Response.fromStream(streamed).timeout(timeout);
    } on TimeoutException {
      throw const ApiException.offline('Servern svarar inte (ingen täckning?)');
    } on SocketException {
      throw const ApiException.offline('Ingen anslutning till servern');
    } on http.ClientException {
      throw const ApiException.offline('Ingen anslutning till servern');
    } on HandshakeException {
      throw const ApiException.offline('Säker anslutning misslyckades');
    }

    final text = utf8.decode(res.bodyBytes);
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return text.isEmpty ? null : jsonDecode(text);
    }
    throw ApiException(res.statusCode, _errorMessage(res.statusCode, text));
  }

  /// Gör serverns felsvar läsbart för personalen.
  static String _errorMessage(int status, String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map) {
        final detail = j['detail'];
        if (detail is String) return detail;
        // Valideringsfel (422) kommer som en lista: [{loc: [...], msg: "..."}]
        if (detail is List && detail.isNotEmpty && detail.first is Map) {
          return 'Servern godtog inte uppgifterna: ${(detail.first as Map)['msg']}';
        }
      }
    } catch (_) {
      // inte JSON – använd standardmeddelandet nedan
    }
    if (status >= 500) return 'Fel på servern ($status). Försök igen om en stund.';
    return 'Serverfel ($status)';
  }

  // ---------------------------------------------------------------- endpoints
  Future<({String token, Staff staff})> login(String username, String password) async {
    final j =
        await _send('POST', '/api/auth/login', body: {'username': username.trim().toLowerCase(), 'password': password})
            as Map<String, dynamic>;
    return (
      token: j['access_token'] as String,
      staff: Staff.fromJson(j['staff'] as Map<String, dynamic>),
    );
  }

  Future<Staff> me() async => Staff.fromJson(await _send('GET', '/api/me') as Map<String, dynamic>);

  Future<List<Area>> areas() async {
    final list = await _send('GET', '/api/areas') as List;
    return list.map((e) => Area.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<List<Bin>> areaBins(int areaId) async {
    final list = await _send('GET', '/api/areas/$areaId/bins') as List;
    return list.map((e) => Bin.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// Ytuppgifterna i ett leg (plocka skräp, blåsa till sopmaskin).
  Future<List<AreaTask>> areaTasks(int areaId) async {
    final list = await _send('GET', '/api/areas/$areaId/tasks') as List;
    return list.map((e) => AreaTask.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// Ändringsräknaren (API 1.3). Ökar när admin ändrar leg, korgar eller ytor,
  /// eller när någon tömmer. Äldre servrar svarar 404.
  Future<int> changes() async {
    final j = await _send('GET', '/api/changes') as Map<String, dynamic>;
    return j['rev'] as int;
  }

  /// Alla leg med korgar och ytor (API 1.3), för att kunna arbeta offline i vilket leg som helst.
  Future<Snapshot> snapshot() async {
    final j = await _send('GET', '/api/snapshot', timeout: const Duration(seconds: 30)) as Map<String, dynamic>;
    return Snapshot.fromJson(j);
  }

  /// Skickar köade händelser. Returnerar resultat per händelse.
  Future<List<Map<String, dynamic>>> sync(List<Map<String, dynamic>> ops) async {
    final j = await _send('POST', '/api/sync', body: {'ops': ops}, timeout: const Duration(seconds: 20))
        as Map<String, dynamic>;
    return (j['results'] as List).cast<Map<String, dynamic>>();
  }

  Future<RoutePlan> optimizeRoute({
    required int areaId,
    required List<int> binIds,
    LatLng? start,
  }) async {
    final j = await _send(
      'POST',
      '/api/route/optimize',
      body: {
        'area_id': areaId,
        'bin_ids': binIds,
        if (start != null) 'start': {'lat': start.latitude, 'lng': start.longitude},
      },
      timeout: const Duration(seconds: 30),
    ) as Map<String, dynamic>;
    return RoutePlan.fromJson(j);
  }

  /// Ärendena i ett leg (öppna, och de som avslutats det senaste dygnet).
  Future<List<Issue>> areaIssues(int areaId) async {
    final list = await _send('GET', '/api/areas/$areaId/issues') as List;
    return list.map((e) => Issue.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// Laddar upp en bild till ett ärende. Servern sparar om den utan metadata (GPS m.m.).
  /// Samma [photoClientId] kan skickas flera gånger utan att bilden sparas två gånger.
  Future<void> uploadIssuePhoto({
    required String issueClientId,
    required String photoClientId,
    required String kind,
    required Uint8List data,
    required String contentType,
  }) async {
    final uri =
        Uri.parse('$_baseUrl/api/issues/$issueClientId/photos/$photoClientId').replace(queryParameters: {'kind': kind});
    final req = http.Request('PUT', uri)
      ..headers['Accept'] = 'application/json'
      ..headers['Content-Type'] = contentType
      ..bodyBytes = data;
    await _raw(req, timeout: const Duration(seconds: 60));
  }

  /// Hämtar en bild till ett ärende (kräver inloggning).
  Future<Uint8List> issuePhoto(int issueId, int photoId) async {
    final req = http.Request('GET', Uri.parse('$_baseUrl/api/issues/$issueId/photos/$photoId'));
    final res = await _raw(req, timeout: const Duration(seconds: 30));
    return res.bodyBytes;
  }

  Future<List<HistoryEntry>> myHistory({int days = 7}) async {
    final list = await _send('GET', '/api/me/history', query: {'days': '$days'}) as List;
    return list.map((e) => HistoryEntry.fromJson(e as Map<String, dynamic>)).toList();
  }
}
