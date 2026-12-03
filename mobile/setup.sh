#!/usr/bin/env bash
# Skapar plattformsmapparna (android/, ios/), lägger in behörigheter och appikon
# och kör kodanalys + tester.
#   ./setup.sh               -> kräver https mot servern
#   ./setup.sh --allow-http  -> tillåter http:// (bara för test i lokalt nät)
set -euo pipefail
cd "$(dirname "$0")"

flutter create --org se.korgrundan --project-name korgrundan --platforms=android,ios .
python3 tool/patch_platforms.py "$@"
flutter pub get
dart run flutter_launcher_icons   # appikonen (logon) för Android och iOS, se pubspec.yaml
python3 tool/check_app_icon.py    # fäller om ikonen fortfarande är Flutters
dart format lib test

analyze_ok=1
test_ok=1
flutter analyze --no-fatal-infos || analyze_ok=0
flutter test || test_ok=0

echo
if [ "$analyze_ok" = 1 ] && [ "$test_ok" = 1 ]; then
  echo "Klart: analys och tester gick igenom."
else
  [ "$analyze_ok" = 0 ] && echo "OBS: flutter analyze hittade fel – se ovan. Rätta dem innan du bygger."
  [ "$test_ok" = 0 ] && echo "OBS: flutter test misslyckades – se ovan."
fi
echo
echo "Starta mot din server med t.ex.:"
echo "  flutter run --dart-define=API_URL=http://192.168.1.50:8000"
echo "Bygg ett test-APK (med appikonen) med:"
echo "  ./bygg_apk.sh http://192.168.1.50:8000"
