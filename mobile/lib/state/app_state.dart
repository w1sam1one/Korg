import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:uuid/uuid.dart';

import '../config.dart';
import '../models/models.dart';
import '../services/api_client.dart';
import '../services/issue_alerts.dart';
import '../services/local_router.dart';
import '../services/local_store.dart';
import '../services/location_service.dart';
import '../services/offline_login.dart';

/// Appens samlade tillstånd.
///
/// Principen för offline: allt personalen gör skrivs först till en lokal kö (Hive)
/// och visas direkt i appen. Kön skickas till servern så fort det finns täckning.
/// Varje händelse har ett UUID, så servern registrerar den bara en gång även om
/// den skickas flera gånger.
class AppState extends ChangeNotifier {
  /// Parametrarna utöver [store] finns för testerna: [now] ställer om klockan, och
  /// [allowServerChange] och [buildApiUrl] ersätter värdena från bygget (AppConfig).
  AppState(this.store,
      {DateTime Function()? now, bool? allowServerChange, String? buildApiUrl, OfflineLogin? offlineLogin, this.alerts})
      : _now = now ?? DateTime.now,
        _offlineLogin = offlineLogin ?? OfflineLogin(),
        allowServerChange = allowServerChange ?? AppConfig.allowServerChange,
        _buildApiUrl = buildApiUrl ?? AppConfig.defaultApiUrl,
        api = ApiClient(
          baseUrl: (allowServerChange ?? AppConfig.allowServerChange)
              ? store.getString('server_url') ?? buildApiUrl ?? AppConfig.defaultApiUrl
              : buildApiUrl ?? AppConfig.defaultApiUrl,
        );

  final LocalStore store;

  /// false i skarpa byggen (ALLOW_SERVER_CHANGE=false). Då används alltid byggets
  /// adress (API_URL). En adress som sparats av ett tidigare testbygge, eller som
  /// skickas in till [login], används aldrig – annars kunde lösenordet hamna hos
  /// en server som personalen inte ser namnet på.
  final bool allowServerChange;
  final String _buildApiUrl;
  final DateTime Function() _now;
  final OfflineLogin _offlineLogin;
  final ApiClient api;
  final Uuid _uuid = const Uuid();
  final ValueNotifier<ThemeMode> themeMode = ValueNotifier(ThemeMode.system);

  /// Notiser om nya ärenden (null i testerna, eller där notiser inte finns).
  final IssueAlerts? alerts;

  /// Ber arbetsvyn visa en viss flik (t.ex. Ärenden när någon trycker på en notis).
  final ValueNotifier<int?> tabRequest = ValueNotifier(null);

  Staff? staff;
  List<Area> areas = [];
  Area? currentArea;
  List<Bin> bins = [];

  /// Ytuppgifterna i dagens leg (plocka skräp, blåsa till sopmaskin).
  List<AreaTask> tasks = [];
  RoutePlan? route;
  LatLng? myPosition;

  /// Ärendena i dagens leg: öppna, och de som avslutats det senaste dygnet.
  List<Issue> issues = [];

  /// Ärenden (klient-id) som personen redan fått notis om eller sett.
  Set<String> _seenIssues = {};

  /// Hämtade bilder (bild-id på servern -> bilden). Hålls i minnet medan appen är igång.
  final Map<int, Uint8List> _photoCache = {};

  bool online = true;

  /// Kunde personalens position användas som startpunkt vid senaste ruttberäkningen?
  bool lastRouteUsedPosition = false;
  bool authExpired = false;
  bool syncing = false;
  bool routing = false;
  DateTime? lastSyncAt;
  String? lastError;

  DateTime? _manualRoundStart;

  /// Mina tömningar i denna runda: opId -> {bin_id, at, prev}. Används för "Ångra".
  Map<String, Map<String, dynamic>> _myEmpties = {};

  /// Mina utförda ytuppgifter i denna runda: opId -> {task_id, at, prev}. Används för "Ångra".
  Map<String, Map<String, dynamic>> _myTasks = {};
  final Set<String> _inFlight = {};
  int _lastSeq = 0;

  /// Bad någon om en synk medan en annan pågick? Se [syncNow].
  bool _syncAgain = false;
  bool _syncAgainRefresh = false;

  /// Räknar händelser som lämnat kön. Se [refreshBins].
  int _acked = 0;
  Timer? _timer;

  /// Lösenordet från en inloggning utan server. Finns bara i minnet, tills appen
  /// lyckats logga in mot servern med det (se [syncNow]).
  String? _offlinePassword;

  /// Inloggad utan kontakt med servern: tömningar köas tills appen nått servern.
  bool get offlineSession => staff != null && api.token == null;

  // ================================================================ getters
  bool get loggedIn => staff != null;

  /// Leget väljs en gång per dag (personal kan vikariera i olika leg olika dagar).
  /// Frågan ställs vid start och när appen öppnas igen en ny dag – aldrig mitt i ett pass.
  bool get needsArea => currentArea == null || _areaPickRequired;
  bool _areaPickRequired = false;

  /// Anropas när appen kommer tillbaka från bakgrunden.
  void checkNewDay() {
    if (currentArea != null && store.getString('area_date') != _today() && !_areaPickRequired) {
      _areaPickRequired = true;
      notifyListeners();
    }
  }

  int get pendingCount => staff == null ? 0 : store.pendingCountFor(staff!.id);

  /// Rundan börjar vid midnatt, eller när personalen trycker "Starta ny runda".
  DateTime get roundStart {
    final n = _now();
    final midnight = DateTime(n.year, n.month, n.day);
    final manual = _manualRoundStart;
    return manual != null && manual.isAfter(midnight) ? manual : midnight;
  }

  bool isDone(Bin b) => b.lastEmptiedAt != null && !b.lastEmptiedAt!.isBefore(roundStart);

  int get doneCount => bins.where(isDone).length;

  /// Plats i admins tömningsordning: korg-id -> 1, 2, 3 … Räknas från sort_order,
  /// så att numren blir i följd även om en korg i ordningen tagits bort.
  Map<int, int> get _adminRank {
    final ordered = bins.where((b) => b.sortOrder != null).toList()
      ..sort((a, b) {
        final c = a.sortOrder!.compareTo(b.sortOrder!);
        return c != 0 ? c : a.id.compareTo(b.id);
      });
    return {for (var i = 0; i < ordered.length; i++) ordered[i].id: i + 1};
  }

  /// Har admin bestämt tömningsordningen i dagens leg?
  bool get hasAdminOrder => bins.any((b) => b.sortOrder != null);

  /// Korgar i den ordning de ska tömmas: kvarvarande först, tömda sist.
  /// Ordningen är admins (eller ruttförslaget om optimering är påslagen och använd).
  List<Bin> get orderedBins {
    final idx = <int, int>{};
    final r = route;
    if (r != null) {
      for (var i = 0; i < r.order.length; i++) {
        idx[r.order[i]] = i;
      }
    } else {
      idx.addAll(_adminRank);
    }
    final pending = bins.where((b) => !isDone(b)).toList()
      ..sort((a, b) {
        final ia = idx[a.id], ib = idx[b.id];
        if (ia != null && ib != null) return ia.compareTo(ib);
        if (ia != null) return -1;
        if (ib != null) return 1;
        return a.name.compareTo(b.name);
      });
    final done = bins.where(isDone).toList()..sort((a, b) => b.lastEmptiedAt!.compareTo(a.lastEmptiedAt!));
    return [...pending, ...done];
  }

  /// Nummer i tömningsordningen (1, 2, 3 …) eller null om korgen saknar plats.
  int? routeNumber(Bin b) {
    final r = route;
    if (r == null) return _adminRank[b.id];
    final i = r.order.indexOf(b.id);
    return i >= 0 ? i + 1 : null;
  }

  /// Nästa korg att tömma enligt ordningen. Korgar som saknar plats i ordningen
  /// (t.ex. en ny korg som admin inte hunnit ordna) kommer sist, i namnordning.
  /// Finns ingen ordning alls visas ingen nästa korg.
  Bin? get nextBin {
    if (route == null && !hasAdminOrder) return null;
    for (final b in orderedBins) {
      if (!isDone(b)) return b;
    }
    return null;
  }

  // ---------------------------------------------------------------- ytuppgifter
  bool isTaskDone(AreaTask t) => t.lastDoneAt != null && !t.lastDoneAt!.isBefore(roundStart);

  int get taskDoneCount => tasks.where(isTaskDone).length;

  /// Ytuppgifter: kvarvarande först (admins plats, sedan namn), klara sist.
  List<AreaTask> get orderedTasks {
    int cmp(AreaTask a, AreaTask b) {
      final sa = a.sortOrder, sb = b.sortOrder;
      if (sa != null && sb != null && sa != sb) return sa.compareTo(sb);
      if (sa != null && sb == null) return -1;
      if (sa == null && sb != null) return 1;
      return a.name.compareTo(b.name);
    }

    final pending = tasks.where((t) => !isTaskDone(t)).toList()..sort(cmp);
    final done = tasks.where(isTaskDone).toList()..sort((a, b) => b.lastDoneAt!.compareTo(a.lastDoneAt!));
    return [...pending, ...done];
  }

  AreaTask? taskById(int? id) {
    for (final t in tasks) {
      if (t.id == id) return t;
    }
    return null;
  }

  /// Kan personalen ångra att den senast gjorde klart ytan?
  String? undoableTaskOpFor(AreaTask t) {
    final me = staff;
    if (me == null || !isTaskDone(t) || t.lastDoneBy != me.id) return null;
    String? best;
    DateTime? bestAt;
    _myTasks.forEach((opId, e) {
      if (e['task_id'] != t.id) return;
      final at = DateTime.parse(e['at'] as String);
      if (bestAt == null || at.isAfter(bestAt!)) {
        best = opId;
        bestAt = at;
      }
    });
    return best;
  }

  // ---------------------------------------------------------------- ärenden
  /// Öppna ärenden först (hög → låg, nyast först), avslutade sist.
  List<Issue> get orderedIssues {
    int rank(Severity s) => switch (s) { Severity.hog => 0, Severity.medel => 1, Severity.lag => 2 };
    final open = issues.where((i) => !i.closed).toList()
      ..sort((a, b) {
        final c = rank(a.severity).compareTo(rank(b.severity));
        return c != 0 ? c : b.createdAt.compareTo(a.createdAt);
      });
    final closed = issues.where((i) => i.closed).toList()
      ..sort((a, b) => (b.closedAt ?? b.createdAt).compareTo(a.closedAt ?? a.createdAt));
    return [...open, ...closed];
  }

  int get openIssueCount => issues.where((i) => !i.closed).length;

  Issue? issueByClientId(String clientId) {
    for (final i in issues) {
      if (i.clientId == clientId) return i;
    }
    return null;
  }

  /// Ligger ärendet (eller dess avslut) kvar i kön, alltså inte skickat än?
  bool isIssuePending(Issue i) {
    final me = staff;
    if (me == null) return false;
    return store.pendingOps().any((o) =>
            o.staffId == me.id &&
            ((o.type == 'issue_create' && o.id == i.clientId) ||
                (o.type == 'issue_close' && o.targetId == i.clientId))) ||
        store.pendingPhotos().any((p) => p.staffId == me.id && p.issueClientId == i.clientId);
  }

  Bin? binById(int? id) {
    for (final b in bins) {
      if (b.id == id) return b;
    }
    return null;
  }

  /// Kan personalen ångra sin senaste tömning av korgen?
  String? undoableOpFor(Bin b) {
    final me = staff;
    if (me == null || !isDone(b) || b.lastEmptiedBy != me.id) return null;
    String? best;
    DateTime? bestAt;
    _myEmpties.forEach((opId, e) {
      if (e['bin_id'] != b.id) return;
      final at = DateTime.parse(e['at'] as String);
      if (bestAt == null || at.isAfter(bestAt!)) {
        best = opId;
        bestAt = at;
      }
    });
    return best;
  }

  // ================================================================ start
  Future<void> init() async {
    themeMode.value = switch (store.getString('theme_mode')) {
      'dark' => ThemeMode.dark,
      'light' => ThemeMode.light,
      _ => ThemeMode.system,
    };
    final token = await store.readToken();
    final staffJson = store.getJson('staff');
    if (token == null || staffJson is! Map) return;

    api.token = token;
    staff = Staff.fromJson(staffJson.cast<String, dynamic>());
    areas = _readCachedAreas();
    final areaJson = store.getJson('current_area');
    if (areaJson is Map) {
      currentArea = Area.fromJson(areaJson.cast<String, dynamic>());
      _loadAreaCache(currentArea!.id);
    }
    _areaPickRequired = store.getString('area_date') != _today();
    _manualRoundStart = DateTime.tryParse(store.getString('round_start') ?? '');
    final me = store.getJson('my_empties');
    if (me is Map) {
      _myEmpties = me.map((k, v) => MapEntry(k as String, (v as Map).cast<String, dynamic>()));
    }
    final mt = store.getJson('my_tasks');
    if (mt is Map) {
      _myTasks = mt.map((k, v) => MapEntry(k as String, (v as Map).cast<String, dynamic>()));
    }
    final seen = store.getJson('seen_issues');
    if (seen is List) _seenIssues = {for (final s in seen) s as String};
    _startTimer();
    unawaited(syncNow());
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(AppConfig.syncInterval, (_) => syncNow());
  }

  @override
  void dispose() {
    _timer?.cancel();
    themeMode.dispose();
    tabRequest.dispose();
    super.dispose();
  }

  // ================================================================ inloggning
  ///
  /// Nås inte servern får den som loggat in på telefonen förut logga in ändå
  /// (se [OfflineLogin]). Appen loggar då in mot servern i bakgrunden så fort den kan.
  Future<void> login(String serverUrl, String username, String password) async {
    api.baseUrl = allowServerChange ? serverUrl : _buildApiUrl;
    final previousId = staff?.id;
    final ({String token, Staff staff}) r;
    try {
      r = await api.login(username, password);
    } on ApiException catch (e) {
      if (!e.offline) rethrow;
      final offlineStaff = await _checkOfflineLogin(username, password);
      api.token = null;
      await store.deleteToken();
      _offlinePassword = password;
      await _startSession(offlineStaff, previousId);
      online = false;
      notifyListeners();
      return;
    }
    api.token = r.token;
    _offlinePassword = null;
    await store.writeToken(r.token);
    if (allowServerChange) {
      await store.setString('server_url', api.baseUrl);
    } else {
      await store.remove('server_url');
    }
    await _rememberOfflineLogin(username, password, r.staff);
    await _startSession(r.staff, previousId);
    online = true;
    notifyListeners();
    await refreshData();
    unawaited(syncNow());
  }

  Future<Staff> _checkOfflineLogin(String username, String password) async {
    final all = OfflineLogin.decode(await store.readOfflineLogins());
    final res = await OfflineLogin.check(all, username, password, _now());
    await store.writeOfflineLogins(OfflineLogin.encode(all)); // antal fel i rad
    if (res is OfflineLoginError) {
      throw ApiException(res == OfflineLoginError.wrongPassword ? 401 : null, res.message);
    }
    return res as Staff;
  }

  Future<void> _rememberOfflineLogin(String username, String password, Staff s) async {
    final all = OfflineLogin.decode(await store.readOfflineLogins());
    final updated = await _offlineLogin.remember(all, username: username, password: password, staff: s, now: _now());
    await store.writeOfflineLogins(OfflineLogin.encode(updated));
  }

  Future<void> _startSession(Staff s, int? previousId) async {
    await store.setJson('staff', s.toJson());
    if (previousId != null && previousId != s.id) {
      // En annan person loggar in utan att den förra loggat ut (inloggningen hade gått ut).
      // Rensa även det som sparats i telefonen, annars får den nya personen den förras
      // leg och runda när appen startas om. Kön rörs inte: den är märkt per person.
      currentArea = null;
      bins = [];
      tasks = [];
      issues = [];
      _seenIssues = {};
      _photoCache.clear();
      route = null;
      _myEmpties = {};
      _myTasks = {};
      _manualRoundStart = null;
      _areaPickRequired = false;
      for (final k in ['current_area', 'area_date', 'my_empties', 'my_tasks', 'round_start', 'seen_issues']) {
        await store.remove(k);
      }
    }
    staff = s;
    authExpired = false;
    lastError = null;
    if (areas.isEmpty) areas = _readCachedAreas();
    _startTimer();
    unawaited(alerts?.requestPermission());
  }

  /// Loggar in mot servern med lösenordet från en inloggning utan server.
  /// true = appen har nu en giltig inloggning.
  Future<bool> _reconnect(Staff me) async {
    final pw = _offlinePassword;
    if (pw == null) {
      authExpired = true;
      return false;
    }
    try {
      final r = await api.login(me.username, pw);
      if (r.staff.id != me.id) throw const ApiException(401, 'Fel användare');
      api.token = r.token;
      _offlinePassword = null;
      await store.writeToken(r.token);
      await store.setJson('staff', r.staff.toJson());
      await _rememberOfflineLogin(me.username, pw, r.staff);
      staff = r.staff;
      online = true;
      return true;
    } on ApiException catch (e) {
      if (e.offline) {
        online = false;
      } else {
        // Lösenordet har bytts, kontot är avstängt eller servern spärrar: logga in igen.
        // Tömningarna ligger kvar i kön tills dess.
        _offlinePassword = null;
        authExpired = true;
      }
      return false;
    }
  }

  /// Loggar ut. Osynkade händelser ligger kvar i kön och skickas nästa gång
  /// samma person loggar in.
  Future<void> logout() async {
    _timer?.cancel();
    staff = null;
    currentArea = null;
    areas = [];
    bins = [];
    tasks = [];
    issues = [];
    _seenIssues = {};
    _photoCache.clear();
    route = null;
    myPosition = null;
    authExpired = false;
    lastError = null;
    _manualRoundStart = null;
    _myEmpties = {};
    _myTasks = {};
    api.token = null;
    _offlinePassword = null;
    await store.clearSession();
    await alerts?.clearBackgroundState();
    notifyListeners();
  }

  // ================================================================ leg, korgar och ytuppgifter
  List<Area> _readCachedAreas() {
    final j = store.getJson('areas');
    if (j is! List) return [];
    return j.map((e) => Area.fromJson((e as Map).cast<String, dynamic>())).toList();
  }

  void _loadAreaCache(int areaId) {
    final b = store.getJson('bins_$areaId');
    // Det som köats men inte skickats läggs ovanpå, även för ett leg som sparats från servern.
    bins = _applyPending(b is List ? b.map((e) => Bin.fromJson((e as Map).cast<String, dynamic>())).toList() : <Bin>[]);
    final t = store.getJson('tasks_$areaId');
    tasks = _applyPendingTasks(
        t is List ? t.map((e) => AreaTask.fromJson((e as Map).cast<String, dynamic>())).toList() : <AreaTask>[]);
    final i = store.getJson('issues_$areaId');
    issues = _applyPendingIssues(
        i is List ? i.map((e) => Issue.fromJson((e as Map).cast<String, dynamic>())).toList() : <Issue>[]);
    // Ett sparat ruttförslag används bara om optimeringen är påslagen. Annars gäller admins ordning.
    final r = AppConfig.routeOptimizationEnabled ? store.getJson('route_$areaId') : null;
    route = r is Map ? RoutePlan.fromJson(r.cast<String, dynamic>()) : null;
  }

  Future<void> _saveBins() async {
    final a = currentArea;
    if (a != null) await store.setJson('bins_${a.id}', bins.map((b) => b.toJson()).toList());
  }

  Future<void> _saveTasks() async {
    final a = currentArea;
    if (a != null) await store.setJson('tasks_${a.id}', tasks.map((t) => t.toJson()).toList());
  }

  Future<void> _saveIssues() async {
    final a = currentArea;
    if (a != null) await store.setJson('issues_${a.id}', issues.map((i) => i.toJson()).toList());
  }

  /// Hämtar ärendena. En server före API 1.3 saknar dem (404): då finns inga.
  Future<List<Issue>> _fetchIssues(int areaId) async {
    try {
      return await api.areaIssues(areaId);
    } on ApiException catch (e) {
      if (e.statusCode == 404) return const [];
      rethrow;
    }
  }

  /// Hämtar dagens legs ärenden. Görs vid varje synk (ärendena ingår inte i ändringsräknaren),
  /// så att ett ärende från admin syns och ger en notis inom en synkperiod.
  Future<void> refreshIssues({int attempt = 0}) async {
    final area = currentArea;
    if (area == null || api.token == null) return;
    try {
      final ackedBefore = _acked;
      final fresh = await _fetchIssues(area.id);
      if (currentArea?.id != area.id) return; // bytte leg under tiden
      // Som i refreshBins: ett svar som är äldre än ett nyss kvitterat ärende visas inte.
      if (ackedBefore != _acked && attempt < 3) {
        await refreshIssues(attempt: attempt + 1);
        return;
      }
      issues = _applyPendingIssues(fresh);
      await _saveIssues();
      await _notifyNewIssues();
    } on ApiException catch (e) {
      _handleError(e);
    }
    notifyListeners();
  }

  /// Hämtar ytuppgifterna. En server före API 1.2 saknar dem (404): då finns inga.
  Future<List<AreaTask>> _fetchTasks(int areaId) async {
    try {
      return await api.areaTasks(areaId);
    } on ApiException catch (e) {
      if (e.statusCode == 404) return const [];
      rethrow;
    }
  }

  Future<void> refreshAreas() async {
    if (api.token == null) return; // inloggad utan server: listan i telefonen gäller
    try {
      areas = await api.areas();
      online = true;
      await store.setJson('areas', areas.map((a) => a.toJson()).toList());
      final cur = currentArea;
      if (cur != null) {
        for (final a in areas) {
          if (a.id == cur.id) currentArea = a;
        }
      }
    } on ApiException catch (e) {
      _handleError(e);
    }
    notifyListeners();
  }

  Future<void> selectArea(Area a) async {
    final changed = currentArea?.id != a.id;
    currentArea = a;
    _areaPickRequired = false;
    await store.setJson('current_area', a.toJson());
    await store.setString('area_date', _today());
    if (changed) _loadAreaCache(a.id);
    // Berätta för servern vilket leg personen har idag, så att admins ärenden kommer rätt.
    final me = staff;
    if (me != null) {
      final now = _now().toUtc();
      await _enqueue(
          PendingOp(id: _uuid.v4(), type: 'area_day', staffId: me.id, areaId: a.id, at: now, createdAt: now));
    }
    notifyListeners();
    await syncNow();
  }

  Future<void> refreshBins({int attempt = 0}) async {
    final area = currentArea;
    if (area == null || api.token == null) return;
    try {
      final ackedBefore = _acked;
      final fresh = await api.areaBins(area.id);
      final freshTasks = await _fetchTasks(area.id);
      online = true;
      if (currentArea?.id != area.id) return; // bytte leg under tiden
      // Har en händelse kvitterats medan vi väntade kan svaret vara äldre än den.
      // Händelsen ligger då inte längre i kön och skulle "försvinna" ur listan
      // (en tömd korg ser otömd ut). Hämta om i stället för att visa det gamla svaret.
      if (ackedBefore != _acked && attempt < 3) {
        await refreshBins(attempt: attempt + 1);
        return;
      }
      await _setCurrentFromServer(area, fresh, freshTasks);
    } on ApiException catch (e) {
      _handleError(e);
    }
    notifyListeners();
  }

  /// Visar serverns korgar och ytor för dagens leg, med det som ännu inte skickats ovanpå.
  Future<void> _setCurrentFromServer(Area area, List<Bin> fresh, List<AreaTask> freshTasks) async {
    bins = _applyPending(fresh);
    tasks = _applyPendingTasks(freshTasks);
    await _saveTasks();
    // Ta bort korgar ur rutten som inte längre hör till leget.
    final r = route;
    if (r != null) {
      final ids = bins.map((b) => b.id).toSet();
      if (r.order.any((id) => !ids.contains(id))) {
        route = null;
        await store.remove('route_${area.id}');
      }
    }
    await _saveBins();
  }

  /// Senaste ändringsräknaren från servern (se [refreshData]).
  int? get _rev => int.tryParse(store.getString('rev') ?? '');

  /// Hämtar admins ändringar i bakgrunden. Frågar först om något har ändrats (ett
  /// litet svar) och hämtar i så fall alla leg med korgar och ytor på en gång, så att
  /// appen kan användas i vilket leg som helst utan täckning. En server före API 1.3
  /// saknar räknaren: då hämtas listan med leg och dagens leg som förut.
  Future<void> refreshData({int attempt = 0}) async {
    if (staff == null || api.token == null) return;
    try {
      final ackedBefore = _acked;
      final int rev;
      try {
        rev = await api.changes();
      } on ApiException catch (e) {
        if (e.statusCode != 404) rethrow;
        await refreshAreas();
        await refreshBins();
        return;
      }
      online = true;
      if (rev == _rev) {
        notifyListeners();
        return;
      }
      final snap = await api.snapshot();
      // Som i refreshBins: ett svar som är äldre än en nyss kvitterad händelse visas inte.
      if (ackedBefore != _acked && attempt < 3) {
        await refreshData(attempt: attempt + 1);
        return;
      }
      await _applySnapshot(snap);
    } on ApiException catch (e) {
      _handleError(e);
    }
    notifyListeners();
  }

  Future<void> _applySnapshot(Snapshot snap) async {
    areas = snap.areas;
    await store.setJson('areas', areas.map((a) => a.toJson()).toList());
    final binsBy = <int, List<Bin>>{};
    for (final b in snap.bins) {
      if (b.areaId != null) binsBy.putIfAbsent(b.areaId!, () => []).add(b);
    }
    final tasksBy = <int, List<AreaTask>>{};
    for (final t in snap.tasks) {
      if (t.areaId != null) tasksBy.putIfAbsent(t.areaId!, () => []).add(t);
    }
    final ids = <int>{};
    for (final a in areas) {
      ids.add(a.id);
      await store.setJson('bins_${a.id}', (binsBy[a.id] ?? const <Bin>[]).map((b) => b.toJson()).toList());
      await store.setJson('tasks_${a.id}', (tasksBy[a.id] ?? const <AreaTask>[]).map((t) => t.toJson()).toList());
    }
    // Städa bort leg som admin tagit bort.
    final stale = RegExp(r'^(bins|tasks|route)_(\d+)$');
    for (final k in store.keys.toList()) {
      final m = stale.firstMatch(k);
      if (m != null && !ids.contains(int.parse(m.group(2)!))) await store.remove(k);
    }
    final cur = currentArea;
    if (cur != null) {
      for (final a in areas) {
        if (a.id == cur.id) currentArea = a;
      }
      await _setCurrentFromServer(currentArea!, binsBy[cur.id] ?? const [], tasksBy[cur.id] ?? const []);
    }
    await store.setString('rev', '${snap.rev}');
  }

  /// Lägger köade (ännu inte skickade) händelser ovanpå serverns data,
  /// så att det personalen gjort inte "försvinner" när listan uppdateras.
  List<Bin> _applyPending(List<Bin> server) {
    final me = staff;
    if (me == null) return server;
    final byId = {for (final b in server) b.id: b};
    for (final op in store.pendingOps()) {
      if (op.staffId != me.id) continue;
      final b = byId[op.binId];
      if (b == null) continue;
      switch (op.type) {
        case 'empty':
          byId[b.id] = _applyEmpty(b, op.at);
        case 'status':
          if (b.statusUpdatedAt == null || !op.at.isBefore(b.statusUpdatedAt!)) {
            byId[b.id] = b.withStatus(binStatusFromApi(op.status), op.at);
          }
        case 'undo_empty':
          final prev = op.prevBin;
          if (prev != null) {
            final p = Bin.fromJson(prev);
            var nb = b.withEmptied(p.lastEmptiedAt, p.lastEmptiedBy, p.lastEmptiedByName);
            // Tömningen satte fyllnadsgraden till OK. Ställ tillbaka den som gällde före,
            // som servern gör när den tar emot ångrat.
            if (nb.status == BinStatus.ok && p.status != BinStatus.ok) {
              nb = nb.withStatus(p.status, p.statusUpdatedAt);
            }
            byId[b.id] = nb;
          }
      }
    }
    return server.map((b) => byId[b.id]!).toList();
  }

  /// Samma sak för ytuppgifterna.
  List<AreaTask> _applyPendingTasks(List<AreaTask> server) {
    final me = staff;
    if (me == null) return server;
    final byId = {for (final t in server) t.id: t};
    for (final op in store.pendingOps()) {
      if (op.staffId != me.id) continue;
      final t = byId[op.taskId];
      if (t == null) continue;
      switch (op.type) {
        case 'task_done':
          byId[t.id] = _applyTaskDone(t, op.at);
        case 'undo_task_done':
          final prev = op.prevTask;
          if (prev != null) {
            final p = AreaTask.fromJson(prev);
            byId[t.id] = t.withDone(p.lastDoneAt, p.lastDoneBy, p.lastDoneByName);
          }
      }
    }
    return server.map((t) => byId[t.id]!).toList();
  }

  /// Samma sak för ärenden: egna ärenden och avslut som inte skickats än, och bilder
  /// som inte laddats upp än, läggs ovanpå serverns lista.
  List<Issue> _applyPendingIssues(List<Issue> server) {
    final me = staff;
    final area = currentArea;
    if (me == null || area == null) return server;
    final byId = {for (final i in server) i.clientId: i};
    final order = [for (final i in server) i.clientId];
    for (final op in store.pendingOps()) {
      if (op.staffId != me.id) continue;
      if (op.type == 'issue_create' && !byId.containsKey(op.id) && op.areaId == area.id) {
        byId[op.id] = Issue(
          clientId: op.id,
          areaId: area.id,
          areaName: area.name,
          lat: op.lat ?? 0,
          lng: op.lng ?? 0,
          description: op.text ?? '',
          severity: severityFromApi(op.severity),
          createdBy: me.id,
          createdByName: me.name,
          createdAt: op.at,
        );
        order.add(op.id);
      } else if (op.type == 'issue_close') {
        final i = byId[op.targetId];
        if (i != null && !i.closed) {
          byId[i.clientId] = i.closedLocally(at: op.at, by: me.id, byName: me.name, note: op.text ?? '');
        }
      }
    }
    for (final p in store.pendingPhotos()) {
      final i = byId[p.issueClientId];
      if (p.staffId != me.id || i == null || i.photos.any((x) => x.clientId == p.id)) continue;
      byId[i.clientId] = Issue.fromJson({
        ...i.toJson(),
        'photos': [
          ...i.photos.map((x) => x.toJson()),
          IssuePhoto(clientId: p.id, kind: p.kind).toJson(),
        ],
      });
    }
    return [for (final id in order) byId[id]!];
  }

  /// Visar en notis om nya ärenden från admin och sparar dem som sedda.
  Future<void> _notifyNewIssues() async {
    final fresh = newAdminIssues(issues, _seenIssues);
    if (fresh.isNotEmpty) {
      _seenIssues.addAll(fresh.map((i) => i.clientId));
      if (_seenIssues.length > 500) _seenIssues = _seenIssues.skip(_seenIssues.length - 500).toSet();
      await store.setJson('seen_issues', _seenIssues.toList());
      await alerts?.show(fresh);
    }
    final me = staff, area = currentArea;
    if (me != null && area != null) {
      await alerts?.saveBackgroundState(BackgroundState(
        serverUrl: api.baseUrl,
        staffId: me.id,
        areaId: area.id,
        date: _today(),
        seen: _seenIssues,
      ));
    }
  }

  AreaTask _applyTaskDone(AreaTask t, DateTime at) {
    final me = staff!;
    if (t.lastDoneAt == null || !at.isBefore(t.lastDoneAt!)) return t.withDone(at, me.id, me.name);
    return t;
  }

  void _replaceTask(AreaTask nt) {
    tasks = [for (final t in tasks) t.id == nt.id ? nt : t];
  }

  Bin _applyEmpty(Bin b, DateTime at) {
    final me = staff!;
    var nb = b;
    if (b.lastEmptiedAt == null || !at.isBefore(b.lastEmptiedAt!)) {
      nb = nb.withEmptied(at, me.id, me.name);
    }
    if (b.statusUpdatedAt == null || !at.isBefore(b.statusUpdatedAt!)) {
      nb = nb.withStatus(BinStatus.ok, at);
    }
    return nb;
  }

  void _replaceBin(Bin nb) {
    bins = [for (final b in bins) b.id == nb.id ? nb : b];
  }

  // ================================================================ händelser
  /// Lägger en händelse sist i kön. Löpnumret sparas med händelsen (Hive) och är
  /// alltid högre än alla som redan ligger i kön, oavsett vad telefonens klocka visar.
  Future<void> _enqueue(PendingOp op) {
    for (final o in store.pendingOps()) {
      if (o.seq > _lastSeq) _lastSeq = o.seq;
    }
    _lastSeq++;
    return store.addOp(op.copyWith(seq: _lastSeq));
  }

  /// Markerar korgen som tömd. Returnerar händelsens id (för "Ångra").
  Future<String> markEmptied(Bin b) async {
    final me = staff!;
    final now = _now().toUtc();
    final op = PendingOp(
      id: _uuid.v4(),
      type: 'empty',
      staffId: me.id,
      binId: b.id,
      at: now,
      createdAt: now,
      prevBin: b.toJson(),
    );
    await _enqueue(op);
    _replaceBin(_applyEmpty(b, now));
    _myEmpties[op.id] = {'bin_id': b.id, 'at': now.toIso8601String(), 'prev': b.toJson()};
    await _saveMyEmpties();
    await _saveBins();
    notifyListeners();
    unawaited(syncNow(refresh: false));
    return op.id;
  }

  Future<void> undoEmptied(String opId) async {
    final me = staff;
    if (me == null) return;
    final info = _myEmpties.remove(opId);
    final queued = store.getOp(opId);
    final prevJson = (queued?.prevBin ?? info?['prev']) as Map<String, dynamic>?;
    final binId = queued?.binId ?? info?['bin_id'] as int?;

    if (!_mayHaveReachedServer(opId, queued)) {
      // Aldrig skickad – stryk den bara ur kön. _sendChunk hoppar över den.
      await store.removeOp(opId);
    } else {
      // Köa ett ångra. Tömningen ligger kvar i kön (om den inte är kvitterad) och
      // skickas före sitt ångra, så servern får båda i rätt ordning.
      final now = _now().toUtc();
      await _enqueue(PendingOp(
        id: _uuid.v4(),
        type: 'undo_empty',
        staffId: me.id,
        binId: binId,
        targetId: opId,
        at: now,
        createdAt: now,
        prevBin: prevJson,
      ));
    }
    final b = binById(binId);
    if (b != null && prevJson != null) {
      final p = Bin.fromJson(prevJson);
      _replaceBin(
          b.withEmptied(p.lastEmptiedAt, p.lastEmptiedBy, p.lastEmptiedByName).withStatus(p.status, p.statusUpdatedAt));
    }
    await _saveMyEmpties();
    await _saveBins();
    notifyListeners();
    unawaited(syncNow(refresh: false));
  }

  /// En händelse kan ha nått servern om den är kvitterad (borta ur kön), på väg just
  /// nu, eller om appen någon gång försökt skicka den – även om svaret aldrig kom.
  bool _mayHaveReachedServer(String opId, PendingOp? queued) =>
      queued == null || queued.sent || _inFlight.contains(opId);

  /// Markerar en ytuppgift som klar. Returnerar händelsens id (för "Ångra").
  /// Fungerar som [markEmptied]: köas offline och skickas när det finns täckning.
  Future<String> markTaskDone(AreaTask t) async {
    final me = staff!;
    final now = _now().toUtc();
    final op = PendingOp(
      id: _uuid.v4(),
      type: 'task_done',
      staffId: me.id,
      taskId: t.id,
      at: now,
      createdAt: now,
      prevTask: t.toJson(),
    );
    await _enqueue(op);
    _replaceTask(_applyTaskDone(t, now));
    _myTasks[op.id] = {'task_id': t.id, 'at': now.toIso8601String(), 'prev': t.toJson()};
    await _saveMyTasks();
    await _saveTasks();
    notifyListeners();
    unawaited(syncNow(refresh: false));
    return op.id;
  }

  /// Ångrar en utförd ytuppgift. Samma regler som [undoEmptied]: en händelse som
  /// kan ha nått servern stryks aldrig lokalt, i stället köas undo_task_done efter den.
  Future<void> undoTaskDone(String opId) async {
    final me = staff;
    if (me == null) return;
    final info = _myTasks.remove(opId);
    final queued = store.getOp(opId);
    final prevJson = (queued?.prevTask ?? info?['prev']) as Map<String, dynamic>?;
    final taskId = queued?.taskId ?? info?['task_id'] as int?;
    if (!_mayHaveReachedServer(opId, queued)) {
      await store.removeOp(opId);
    } else {
      final now = _now().toUtc();
      await _enqueue(PendingOp(
        id: _uuid.v4(),
        type: 'undo_task_done',
        staffId: me.id,
        taskId: taskId,
        targetId: opId,
        at: now,
        createdAt: now,
        prevTask: prevJson,
      ));
    }
    final t = taskById(taskId);
    if (t != null && prevJson != null) {
      final p = AreaTask.fromJson(prevJson);
      _replaceTask(t.withDone(p.lastDoneAt, p.lastDoneBy, p.lastDoneByName));
    }
    await _saveMyTasks();
    await _saveTasks();
    notifyListeners();
    unawaited(syncNow(refresh: false));
  }

  Future<void> _saveMyTasks() async {
    final start = roundStart;
    _myTasks.removeWhere((_, e) => DateTime.parse(e['at'] as String).isBefore(start));
    await store.setJson('my_tasks', _myTasks);
  }

  Future<void> reportStatus(Bin b, BinStatus status) async {
    final me = staff!;
    final now = _now().toUtc();
    await _enqueue(PendingOp(
      id: _uuid.v4(),
      type: 'status',
      staffId: me.id,
      binId: b.id,
      status: binStatusToApi(status),
      at: now,
      createdAt: now,
    ));
    _replaceBin(b.withStatus(status, now));
    await _saveBins();
    notifyListeners();
    unawaited(syncNow(refresh: false));
  }

  // ---------------------------------------------------------------- ärenden
  /// Skapar ett ärende på [position]. Köas som alla andra händelser och fungerar utan
  /// täckning. Bilderna sparas i telefonen och laddas upp när ärendet nått servern.
  Future<Issue> createIssue({
    required LatLng position,
    required Severity severity,
    String description = '',
    List<({Uint8List bytes, String contentType})> photos = const [],
  }) async {
    final me = staff!;
    final area = currentArea!;
    final now = _now().toUtc();
    final id = _uuid.v4();
    await _enqueue(PendingOp(
      id: id,
      type: 'issue_create',
      staffId: me.id,
      areaId: area.id,
      lat: position.latitude,
      lng: position.longitude,
      severity: severityToApi(severity),
      text: description.trim(),
      at: now,
      createdAt: now,
    ));
    for (final p in photos) {
      await store.addPhoto(
        PendingPhoto(id: _uuid.v4(), issueClientId: id, staffId: me.id, createdAt: now, contentType: p.contentType),
        p.bytes,
      );
    }
    issues = _applyPendingIssues(issues);
    _seenIssues.add(id);
    await store.setJson('seen_issues', _seenIssues.toList());
    await _saveIssues();
    notifyListeners();
    unawaited(syncNow(refresh: false));
    return issueByClientId(id)!;
  }

  /// Markerar ett ärende som avslutat, med valfri kommentar och bild.
  Future<void> closeIssue(Issue issue, {String note = '', ({Uint8List bytes, String contentType})? photo}) async {
    final me = staff!;
    final now = _now().toUtc();
    await _enqueue(PendingOp(
      id: _uuid.v4(),
      type: 'issue_close',
      staffId: me.id,
      targetId: issue.clientId,
      text: note.trim(),
      at: now,
      createdAt: now,
    ));
    if (photo != null) {
      await store.addPhoto(
        PendingPhoto(
          id: _uuid.v4(),
          issueClientId: issue.clientId,
          staffId: me.id,
          createdAt: now,
          kind: 'avslut',
          contentType: photo.contentType,
        ),
        photo.bytes,
      );
    }
    issues = _applyPendingIssues(issues);
    await _saveIssues();
    notifyListeners();
    unawaited(syncNow(refresh: false));
  }

  /// En bild som väntar på att laddas upp (null om den redan finns på servern).
  Uint8List? localPhoto(String photoClientId) => store.photoData(photoClientId);

  /// Hämtar en bild från servern. Sparas i minnet så att den inte hämtas igen.
  Future<Uint8List?> serverPhoto(Issue issue, IssuePhoto photo) async {
    final issueId = issue.id, photoId = photo.id;
    if (issueId == null || photoId == null) return null;
    final cached = _photoCache[photoId];
    if (cached != null) return cached;
    try {
      final data = await api.issuePhoto(issueId, photoId);
      if (_photoCache.length > 40) _photoCache.remove(_photoCache.keys.first);
      _photoCache[photoId] = data;
      return data;
    } on ApiException catch (e) {
      _handleError(e);
      return null;
    }
  }

  /// Laddar upp bilder vars ärende (och avslut) redan nått servern.
  Future<void> _uploadPhotos() async {
    final me = staff;
    if (me == null) return;
    final waiting = <String?>{
      for (final o in store.pendingOps())
        if (o.staffId == me.id && (o.type == 'issue_create' || o.type == 'issue_close'))
          o.type == 'issue_create' ? o.id : o.targetId,
    };
    for (final p in store.pendingPhotos()) {
      if (p.staffId != me.id || waiting.contains(p.issueClientId)) continue;
      final data = store.photoData(p.id);
      if (data == null) {
        await store.removePhoto(p.id);
        continue;
      }
      try {
        await api.uploadIssuePhoto(
          issueClientId: p.issueClientId,
          photoClientId: p.id,
          kind: p.kind,
          data: data,
          contentType: p.contentType,
        );
        _acked++;
        await store.removePhoto(p.id);
      } on ApiException catch (e) {
        // Ingen täckning, utloggad eller fel på servern: försök igen senare.
        if (e.offline || e.unauthorized || (e.statusCode ?? 500) >= 500 || e.statusCode == 429) rethrow;
        // Servern sa nej (t.ex. ärendet borttaget eller för stor bild): ge upp just den bilden.
        await store.removePhoto(p.id);
        lastError = 'En bild kunde inte sparas: ${e.message}';
      }
    }
  }

  Future<void> startNewRound() async {
    _manualRoundStart = _now();
    await store.setString('round_start', _manualRoundStart!.toIso8601String());
    _myEmpties = {};
    await _saveMyEmpties();
    _myTasks = {};
    await _saveMyTasks();
    route = null;
    final a = currentArea;
    if (a != null) await store.remove('route_${a.id}');
    notifyListeners();
  }

  Future<void> _saveMyEmpties() async {
    // Spara bara denna rundas tömningar.
    final start = roundStart;
    _myEmpties.removeWhere((_, e) => DateTime.parse(e['at'] as String).isBefore(start));
    await store.setJson('my_empties', _myEmpties);
  }

  // ================================================================ synk
  Future<void> syncNow({bool refresh = true}) async {
    final me = staff;
    if (me == null) return;
    if (syncing) {
      // En synk pågår redan. Kom ihåg att köra en till direkt efteråt, så att det
      // som köats under tiden inte får vänta till nästa tidsstyrda synk.
      _syncAgain = true;
      _syncAgainRefresh = _syncAgainRefresh || refresh;
      return;
    }
    syncing = true;
    _syncAgain = false;
    final refreshAfter = _syncAgainRefresh;
    _syncAgainRefresh = false;
    refresh = refresh || refreshAfter;
    var failed = false;
    notifyListeners();
    try {
      // Inloggad utan server: logga in mot servern först, annars kan inget skickas.
      if (api.token == null && !await _reconnect(me)) return;
      final ops = store.pendingOps().where((o) => o.staffId == me.id).toList();
      for (var i = 0; i < ops.length; i += 100) {
        await _sendChunk(ops.sublist(i, math.min(i + 100, ops.length)));
      }
      await _uploadPhotos();
      online = true;
      authExpired = false;
      lastSyncAt = _now();
      if (refresh) {
        await refreshData();
        await refreshIssues();
      }
    } on ApiException catch (e) {
      failed = true;
      _handleError(e);
    } finally {
      syncing = false;
      notifyListeners();
    }
    // Bara efter en lyckad synk: utan täckning väntar vi på nästa tidsstyrda försök.
    if (_syncAgain && !failed && staff != null) {
      await syncNow(refresh: false);
    }
  }

  /// Skickar en grupp köade händelser. Underkänner servern hela gruppen
  /// (t.ex. för att en händelse är trasig) skickas de en och en, så att en
  /// enda dålig händelse aldrig kan blockera kön för alltid.
  Future<void> _sendChunk(List<PendingOp> snapshot) async {
    // Hoppa över händelser som strukits ur kön sedan synken började (ångrade innan
    // de hann skickas). Inget await mellan kontrollen och _inFlight, så ett ångra
    // kan inte smita emellan.
    final chunk = <PendingOp>[
      for (final o in snapshot)
        if (store.getOp(o.id) != null) o,
    ];
    if (chunk.isEmpty) return;
    final ids = chunk.map((o) => o.id).toList();
    _inFlight.addAll(ids);
    try {
      // Spara att händelserna skickats INNAN anropet. Dödas appen eller försvinner
      // svaret vet vi efteråt att de kan ha nått servern.
      for (final o in chunk) {
        final cur = store.getOp(o.id);
        if (cur != null && !cur.sent) await store.addOp(cur.copyWith(sent: true));
      }
      final results = await api.sync(chunk.map((o) => o.toApi()).toList());
      // Händelser som servern inte sparade men som ska skickas igen.
      final retry = <String>{
        for (final r in results)
          if (r['ok'] != true && r['permanent'] != true) r['id'] as String,
      };
      final targets = {for (final o in chunk) o.id: o.targetId};
      for (final r in results) {
        final id = r['id'] as String;
        if (r['ok'] == true) {
          // Ett ångra vars tömning måste skickas igen ligger kvar, annars skulle
          // tömningen räknas när den väl sparas.
          if (retry.contains(targets[id])) continue;
          _acked++;
          await store.removeOp(id);
        } else if (r['permanent'] == true) {
          _acked++;
          await store.removeOp(id);
          lastError = 'Kunde inte spara en händelse: ${r['error']}';
        }
      }
    } on ApiException catch (e) {
      final rejected = e.statusCode == 400 || e.statusCode == 422;
      if (!rejected) rethrow;
      if (chunk.length == 1) {
        await store.removeOp(chunk.first.id);
        // En äldre server (före API 1.3) känner inte till area_day. Det är inget personalen behöver se.
        if (chunk.first.type != 'area_day') {
          lastError = 'En händelse kunde inte sparas och togs bort: ${e.message}';
        }
      } else {
        for (final op in chunk) {
          await _sendChunk([op]);
        }
      }
    } finally {
      _inFlight.removeAll(ids);
    }
  }

  void _handleError(ApiException e) {
    if (e.offline) {
      online = false;
    } else if (e.unauthorized) {
      authExpired = true;
    } else {
      lastError = e.message;
    }
  }

  void clearError() {
    lastError = null;
    notifyListeners();
  }

  // ================================================================ rutt och position
  Future<LatLng?> locate() async {
    final p = await LocationService.current();
    if (p != null) {
      myPosition = p;
      notifyListeners();
    }
    return p;
  }

  /// Ber servern (OSRM/Google) om bästa ordning för de korgar som är kvar.
  /// Utan täckning räknas en enklare ordning ut i telefonen.
  Future<RoutePlan?> optimizeRoute() async {
    final area = currentArea;
    if (area == null) return null;
    final pending = bins.where((b) => !isDone(b)).toList();
    if (pending.isEmpty) return null;
    routing = true;
    notifyListeners();
    try {
      final pos = await LocationService.current();
      if (pos != null) myPosition = pos;
      lastRouteUsedPosition = pos != null;
      RoutePlan plan;
      try {
        plan = await api.optimizeRoute(
          areaId: area.id,
          binIds: pending.map((b) => b.id).toList(),
          start: pos,
        );
        online = true;
      } on ApiException catch (e) {
        _handleError(e);
        // Servern nåddes men sa nej (t.ex. för många försök i rad): behåll
        // nuvarande rutt och visa serverns meddelande i stället för att gissa.
        final serverSaidNo = !e.offline && !e.unauthorized && (e.statusCode ?? 500) < 500;
        if (serverSaidNo) return null;
        plan = LocalRouter.plan(pending, pos);
      }
      if (currentArea?.id == area.id) {
        route = plan;
        await store.setJson('route_${area.id}', plan.toJson());
      }
      return plan;
    } finally {
      routing = false;
      notifyListeners();
    }
  }

  // ================================================================ inställningar
  Future<void> setThemeMode(ThemeMode m) async {
    themeMode.value = m;
    await store.setString(
        'theme_mode',
        switch (m) {
          ThemeMode.dark => 'dark',
          ThemeMode.light => 'light',
          ThemeMode.system => 'system',
        });
  }

  String _today() {
    final n = _now();
    return '${n.year}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
  }
}
