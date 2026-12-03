#!/usr/bin/env bash
# Bygger ett debug-APK för test, med Korgrundans appikon. Kör det här i stället för
# bara `flutter build apk`, även efter `git pull`.
#
# Varför: android/ och ios/ skapas av `flutter create` och committas inte. En android/
# som skapades före version 1.4.0 har Flutters standardikon, och `flutter build apk`
# byter inte ut den. Skriptet lägger in ikonen varje gång och kontrollerar resultatet.
#
#   ./bygg_apk.sh                              # för Android-emulatorn (10.0.2.2), adressen kan ändras i appen
#   ./bygg_apk.sh http://192.168.1.50:8000     # adressen byggs in, personalen ser ingen serverinställning
#
# APK:n tillåter http: bara för test, aldrig i skarp drift (använd https där).
set -euo pipefail
cd "$(dirname "$0")"
if [ $# -ge 1 ]; then
  API_URL="$1"
  ALLOW_SERVER_CHANGE=false
else
  API_URL="http://10.0.2.2:8000"
  ALLOW_SERVER_CHANGE=true
fi

flutter create --org se.korgrundan --project-name korgrundan --platforms=android,ios .
python3 tool/patch_platforms.py --allow-http
flutter pub get
dart run flutter_launcher_icons
python3 tool/check_app_icon.py
flutter build apk --debug --dart-define=API_URL="$API_URL" --dart-define=ALLOW_SERVER_CHANGE="$ALLOW_SERVER_CHANGE"
python3 tool/check_app_icon.py --apk build/app/outputs/flutter-apk/app-debug.apk

echo
echo "Klart: build/app/outputs/flutter-apk/app-debug.apk"
echo "Har telefonen en äldre Korgrundan med Flutters ikon: avinstallera den först,"
echo "annars kan hemskärmen visa den gamla ikonen kvar."
