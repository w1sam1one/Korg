import 'package:latlong2/latlong.dart';

/// Inställningar som sätts vid bygget, t.ex.:
///   flutter build apk --dart-define=API_URL=https://korgrundan.example.se --dart-define=ALLOW_SERVER_CHANGE=false
class AppConfig {
  /// Appens version. Skickas till servern i varje anrop (X-App-Version) så att
  /// servern kan be gamla appar uppdatera (MIN_APP_VERSION). Håll i takt med pubspec.yaml.
  static const String appVersion = '1.4.1';

  /// 10.0.2.2 = datorn som kör Android-emulatorn.
  static const String defaultApiUrl = String.fromEnvironment('API_URL', defaultValue: 'http://10.0.2.2:8000');

  /// Får användaren ändra serveradress på inloggningsskärmen?
  /// Sätt false i skarpa byggen, så att ingen kan peka appen mot en falsk server
  /// som samlar in lösenord.
  static const bool allowServerChange = bool.fromEnvironment('ALLOW_SERVER_CHANGE', defaultValue: true);

  /// Byt till egen kartserver för större drift (OSM:s publika server har en användarpolicy).
  static const String tileUrl = String.fromEnvironment(
    'TILE_URL',
    defaultValue: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
  );

  /// Identifierar appen mot kartservern (krävs av OSM).
  static const String userAgentPackageName = 'se.korgrundan.app';

  /// Knappen "Optimera rutt". Avstängd sedan 1.3.0: admin bestämmer tömningsordningen
  /// i varje leg. Koden (och serverns /api/route/optimize) finns kvar så att den kan
  /// slås på igen senare.
  static const bool routeOptimizationEnabled = false;

  /// Hur ofta appen försöker synka och hämta ändringar.
  static const Duration syncInterval = Duration(seconds: 30);

  /// Största textförstoring som layouten klarar (texten är redan större än standard).
  static const double maxTextScale = 1.3;

  static final LatLng defaultCenter = LatLng(57.7065, 11.9670); // Göteborg centrum
}
