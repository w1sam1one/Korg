import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:workmanager/workmanager.dart';

import '../models/models.dart';
import 'api_client.dart';

/// Nya ärenden från admin som personen inte fått notis om än (öppna, inte sedda).
List<Issue> newAdminIssues(Iterable<Issue> issues, Set<String> seen) => [
      for (final i in issues)
        if (i.fromAdmin && !i.closed && !seen.contains(i.clientId)) i
    ];

/// Det som koll i bakgrunden behöver veta. Sparas i säker lagring, eftersom bakgrunden
/// körs i en egen process och inte ska öppna Hive-boxarna samtidigt som appen.
class BackgroundState {
  final String serverUrl;
  final int staffId;
  final int areaId;

  /// Dagen (ÅÅÅÅ-MM-DD) som leget valdes. Bakgrunden gör inget en annan dag.
  final String date;
  final Set<String> seen;

  const BackgroundState({
    required this.serverUrl,
    required this.staffId,
    required this.areaId,
    required this.date,
    required this.seen,
  });

  factory BackgroundState.fromJson(Map<String, dynamic> j) => BackgroundState(
        serverUrl: j['server_url'] as String,
        staffId: j['staff_id'] as int,
        areaId: j['area_id'] as int,
        date: j['date'] as String,
        seen: {for (final s in (j['seen'] as List? ?? const [])) s as String},
      );

  Map<String, dynamic> toJson() => {
        'server_url': serverUrl,
        'staff_id': staffId,
        'area_id': areaId,
        'date': date,
        // Bara de senaste, så att lagringen inte växer för evigt.
        'seen': seen.length > 300 ? seen.skip(seen.length - 300).toList() : seen.toList(),
      };
}

/// Notiser om nya ärenden från admin. Utan Firebase: appen frågar själv servern,
/// var 30:e sekund när den är igång och ungefär var 15:e minut i bakgrunden (Android).
///
/// Klassen är en egen typ så att testerna kan byta ut den (se [AppState]).
class IssueAlerts {
  IssueAlerts();

  static const _bgKey = 'bg_issue_state';
  static const _taskName = 'korgrundan-arenden';
  static const _channelId = 'arenden';
  static const _channelName = 'Ärenden';

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  // ignore: prefer_const_constructors
  final FlutterSecureStorage _secure = FlutterSecureStorage();
  bool _ready = false;

  /// Anropas när personen trycker på en notis. Appen visar då fliken Ärenden.
  VoidCallback? onOpen;

  bool get _supported => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  Future<void> init() async {
    if (!_supported) return;
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: DarwinInitializationSettings(
            // Frågan om notiser ställs först när personen loggat in (requestPermission).
            requestAlertPermission: false,
            requestSoundPermission: false,
            requestBadgePermission: false,
          ),
        ),
        onDidReceiveNotificationResponse: (_) => onOpen?.call(),
      );
      _ready = true;
      final launch = await _plugin.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp ?? false) {
        WidgetsBinding.instance.addPostFrameCallback((_) => onOpen?.call());
      }
      if (Platform.isAndroid) {
        await Workmanager().initialize(issueBackgroundDispatcher);
      }
    } catch (e) {
      debugPrint('Notiser kunde inte startas: $e');
    }
  }

  /// Ber om lov att visa notiser (Android 13+ och iPhone). Frågas en gång av telefonen.
  Future<void> requestPermission() async {
    if (!_ready) return;
    try {
      if (Platform.isAndroid) {
        await _plugin
            .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
            ?.requestNotificationsPermission();
      } else if (Platform.isIOS) {
        await _plugin
            .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()
            ?.requestPermissions(alert: true, sound: true, badge: false);
      }
    } catch (e) {
      debugPrint('Kunde inte fråga om notiser: $e');
    }
  }

  /// Visar en notis om nya ärenden.
  Future<void> show(List<Issue> issues) async {
    if (!_ready || issues.isEmpty) return;
    await showIssueNotification(_plugin, issues);
  }

  /// Sparar det som bakgrunden behöver och startar kollen (Android).
  Future<void> saveBackgroundState(BackgroundState state) async {
    if (!_ready) return;
    try {
      await _secure.write(key: _bgKey, value: jsonEncode(state.toJson()));
      if (Platform.isAndroid) {
        await Workmanager().registerPeriodicTask(
          _taskName,
          _taskName,
          frequency: const Duration(minutes: 15), // det kortaste Android tillåter
          constraints: Constraints(networkType: NetworkType.connected),
          existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
        );
      }
    } catch (e) {
      debugPrint('Kunde inte starta koll i bakgrunden: $e');
    }
  }

  /// Vid utloggning: ingen koll och inga sparade uppgifter.
  Future<void> clearBackgroundState() async {
    if (!_ready) return;
    try {
      await _secure.delete(key: _bgKey);
      if (Platform.isAndroid) await Workmanager().cancelByUniqueName(_taskName);
    } catch (e) {
      debugPrint('Kunde inte stoppa koll i bakgrunden: $e');
    }
  }

  static Future<void> showIssueNotification(FlutterLocalNotificationsPlugin plugin, List<Issue> issues) async {
    final first = issues.first;
    final title = issues.length == 1
        ? 'Nytt ärende (${severityLabel(first.severity).toLowerCase()})'
        : '${issues.length} nya ärenden';
    final body = issues.length == 1
        ? (first.description.isEmpty ? 'Öppna appen för att se var.' : first.description)
        : issues.map((i) => '${severityLabel(i.severity)}: ${i.description}').join('\n');
    await plugin.show(
      id: first.clientId.hashCode & 0x7fffffff,
      title: title,
      body: body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: 'Ärenden från arbetsledningen i ditt leg',
          importance: Importance.high,
          priority: Priority.high,
          styleInformation: BigTextStyleInformation(body),
        ),
        iOS: const DarwinNotificationDetails(presentAlert: true, presentSound: true),
      ),
      payload: 'issues',
    );
  }

  /// Körs i bakgrunden (Android): hämtar legets ärenden och visar en notis om nya.
  static Future<bool> runBackgroundCheck() async {
    // ignore: prefer_const_constructors
    final secure = FlutterSecureStorage();
    final raw = await secure.read(key: _bgKey);
    final token = await secure.read(key: 'token');
    if (raw == null || token == null) return true;
    final state = BackgroundState.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    final n = DateTime.now();
    final today = '${n.year}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
    if (state.date != today) return true; // ny dag: personen väljer leg först
    final api = ApiClient(baseUrl: state.serverUrl)..token = token;
    final List<Issue> issues;
    try {
      issues = await api.areaIssues(state.areaId);
    } on ApiException {
      return true; // ingen täckning eller utloggad – försök nästa gång
    }
    final fresh = newAdminIssues(issues, state.seen);
    if (fresh.isEmpty) return true;
    final plugin = FlutterLocalNotificationsPlugin();
    await plugin.initialize(
      settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
    );
    await showIssueNotification(plugin, fresh);
    final updated = BackgroundState(
      serverUrl: state.serverUrl,
      staffId: state.staffId,
      areaId: state.areaId,
      date: state.date,
      seen: {...state.seen, ...fresh.map((i) => i.clientId)},
    );
    await secure.write(key: _bgKey, value: jsonEncode(updated.toJson()));
    return true;
  }
}

/// Startpunkt för Androids WorkManager. Måste vara en funktion på toppnivå.
@pragma('vm:entry-point')
void issueBackgroundDispatcher() {
  Workmanager().executeTask((task, _) async {
    try {
      return await IssueAlerts.runBackgroundCheck();
    } catch (e) {
      debugPrint('Koll i bakgrunden misslyckades: $e');
      return true; // försök igen vid nästa period, inte direkt
    }
  });
}
