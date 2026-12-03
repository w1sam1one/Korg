import 'package:latlong2/latlong.dart';

/// Inställningar som sätts vid bygget, t.ex.:
///   flutter build apk --dart-define=API_URL=https://korgrundan.example.se --dart-define=ALLOW_SERVER_CHANGE=false
class AppConfig {
  /// Appens version. Skickas till servern i varje anrop (X-App-Version) så att
  /// servern kan be gamla appar uppdatera (MIN_APP_VERSION). Håll i takt med pubspec.yaml.
  static const String appVersion = '1.6.0';

  /// 10.0.2.2 = datorn som kör Android-emulatorn.
  static const String defaultApiUrl = String.fromEnvironment('API_URL', defaultValue: 'http://10.0.2.2:8000');

  /// Får användaren ändra serveradress på inloggningsskärmen? Nej som standard
  /// (sedan 1.5.0): personalen ska inte behöva ställa in något, och ingen ska kunna
  /// peka appen mot en falsk server som samlar in lösenord. Adressen byggs in med
  /// API_URL. Sätt ALLOW_SERVER_CHANGE=true bara i testbyggen.
  static const bool allowServerChange = bool.fromEnvironment('ALLOW_SERVER_CHANGE', defaultValue: false);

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

  /// Hur ofta appen skickar kön och frågar servern om admin ändrat något.
  /// Frågan är liten (/api/changes); allt hämtas bara när något har ändrats.
  static const Duration syncInterval = Duration(seconds: 15);

  /// Största textförstoring som layouten klarar (texten är redan större än standard).
  static const double maxTextScale = 1.3;

  static final LatLng defaultCenter = LatLng(57.7065, 11.9670); // Göteborg centrum
}
