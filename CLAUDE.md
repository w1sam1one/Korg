# Korgrundan – instruktioner för Claude Code

## Vad appen är

Ett internt driftverktyg för gaturenhållningen i Göteborgs kommun (Centrum). Personal som
vikarierar i ett okänt **läge** (arbetsområde) ska se vilka papperskorgar som hör dit, var de står
och i vilken ordning de bör tömmas. Varje tömning sparas på servern med tid och person, även
när mobiltäckningen är dålig.

- **mobile/**: Flutter-app (Android + iOS) för personalen: inloggning, val av dagens läge,
  karta (flutter_map + OSM), "Optimera rutt", avbockningslista, offline-kö (Hive).
- **backend/**: FastAPI + SQLAlchemy + Alembic (SQLite eller Postgres). REST-API, synk av
  offline-kön, ruttoptimering (OSRM på Proxmox, Google Routes API eller en lokal reserv).
- **backend/admin/**: admin-webb (vanlig HTML/JS och Leaflet, inget byggsteg) för korgar, lägen,
  personal och tömningslogg.
- **osrm/**: skript för en egen OSRM-server (gångprofil, Göteborg).

Läs **README.md** (översikt), **UTVECKLING.md** (arkitektur, hur man gör ändringar) och
**TESTA.md** (testplan) innan större ändringar.

## Fokus i det här projektet (prioritera i denna ordning vid konflikt)

1. **Säkerhet:** behörighet kontrolleras på servern, säkra standardvärden, inga hemligheter i koden.
2. **Lätt att använda för slutanvändaren:** personal ute med handskar, i solljus och med dålig täckning.
3. **Framtida utveckling:** läsbar kod, tester, migreringar, bakåtkompatibelt API.

## Status – vad som är verifierat och inte (senast 2026-10-10)

- Backend: **42 pytest-tester gröna**, `ruff check` (inklusive bandit-reglerna `S`) och
  `ruff format --check` är rena, och röktestet ger 11 godkända mot en lokal server med demodata.
- Admin-webben är testad i Chromium under den strikta CSP:n. 2026-10-10: kartan var tom (OSM svarade 403
  eftersom `Referrer-Policy: no-referrer` tog bort Referer). Kartlagret skickar nu bara ursprunget
  (`referrerPolicy: 'strict-origin'`), kontrollerat i Chromium. Svaret från den riktiga OSM-servern är
  inte kontrollerat härifrån (molnmiljön når inte OSM).
- **Flutter-appens Dart-kod kompilerar** med Flutter 3.47.7 / Dart 3.13.5: `./setup.sh --allow-http`
  går igenom, `flutter analyze` hittar inga fel, `flutter test` ger **7 gröna tester**, och hela appen
  från `lib/main.dart` har kompilerats med Flutters kompilator. Inga kodändringar behövdes, bara
  `dart format`. `patch_platforms.py` är kontrollerad: behörigheter i manifestet, `minSdk 23` och
  platstexten i Info.plist blir rätt.
- **Inte verifierat:** inget APK- eller iOS-bygge (Android SDK gick inte att hämta i molnmiljön).
  Gradle, pluginernas Android/iOS-kod och själva appen i emulator eller på telefon är alltså oprövade.
- `test/app_state_test.dart` testar `AppState` med en fejkad `LocalStore` (`implements LocalStore`) och
  en simulerad server (`http.runWithClient` + `MockClient`), utan ändringar i produktionskoden.
- **Kända fel i offline-synken, bekräftade med tester men INTE rättade** (se punkt 1 nedan):
  - **F1:** Ångra efter ett förlorat svar försvinner. Servern fick tömningen, men svaret kom aldrig fram.
    `undoEmptied` stryker då bara händelsen ur kön och skickar inget `undo_empty`. Tömningen räknas och
    korgen visas som tömd igen. Samma sak efter att appen dödats mitt i en synk.
  - **F2:** Kön sorteras på telefonens klocka (`createdAt`). Ställs klockan bakåt (NTP när täckningen
    kommer tillbaka) kan `undo_empty` skickas före sin tömning. Servern svarar `ok` på ett ångra utan
    mål, och tömningen räknas sedan ändå.
  - **F3:** Med fler än 100 köade händelser kan ett ångra under pågående synk stryka händelsen ur kön,
    men `syncNow` skickar den ändå från sin ögonblicksbild.

## Kommandon

```bash
# Backend
cd backend && python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements-dev.txt
pytest -q                  # alla tester
ruff check . && ruff format --check .
DEMO_SEED=1 DEMO_PASSWORD=demo12345 DOCS_ENABLED=1 ROUTE_PROVIDER=local uvicorn app.main:app --reload --host 0.0.0.0
python3 scripts/smoke_test.py --url http://localhost:8000 --user anna --password demo12345
alembic revision --autogenerate -m "beskrivning"   # efter varje ändring i app/models.py

# App (kräver Flutter 3.35+)
cd mobile && ./setup.sh --allow-http   # flutter create + behörigheter + analyze + test
flutter analyze && flutter test
flutter run --dart-define=API_URL=http://10.0.2.2:8000   # Android-emulator
```

Demokonton: `admin`, `anna` (Centrum Nord), `bertil` (Centrum Syd), `cecilia` (Haga/Linné), alla med lösenordet `demo12345`.

## Regler – bryt inte mot dessa

- **Offline-synken är idempotent och ordningsoberoende.** Allt personalen gör går som händelser
  med klient-UUID till `POST /api/sync`. Servern jämför tidsstämplar, den skriver aldrig över blint.
  Ändra inte detta utan tester för dubbletter, fel ordning och ångra.
- **Tömningsloggen är bevis.** Ångra sätter `undone_at`, och korgar med historik arkiveras i
  stället för att raderas.
- **Ändrar du `app/models.py` ska det skapas en Alembic-migrering.** `test_migrations.py` fäller annars.
- **API:t ska vara bakåtkompatibelt.** Lägg till fält, ta inte bort dem. Vid app-ändringar höjer
  du `AppConfig.appVersion` **och** `version:` i `pubspec.yaml`. Gamla appar stoppas med `MIN_APP_VERSION`.
- **Säkert som standard.** `DEMO_SEED` och `DOCS_ENABLED` är av. Admin-endpoints använder `require_admin`.
  Admin-JS escapar all text (`esc()`). Inget inline-script eller inline-style (CSP).
- **RFID-lås är en SENARE fas.** Fältet `lock_method` finns, men bygg inget lås- eller
  hårdvarugränssnitt utan att jag uttryckligen ber om det.
- **Gränssnitt:** svensk text, tryckytor minst 64 dp, hög kontrast, och status visas aldrig bara
  med färg. Ingen onboarding och ingen marknadsföringsdesign.
- Varje buggfix får ett test som hade fångat buggen. Kör testerna efter varje ändring.
- Inga hemligheter i git. `.env`, `data/` och `osrm/data/` ignoreras.

## Var utvecklingen ska fortsätta (i prioritetsordning)

1. **Rätta synkfelen F1–F3** (väntar på OK), med ett regressionstest per fel i `test/app_state_test.dart`:
   - F1 och F3: `undoEmptied` skickar alltid `undo_empty` och låter tömningen ligga kvar i kön, i stället
     för att stryka den lokalt. `_sendChunk` hoppar över händelser som inte längre finns i kön.
   - F2: ett löpnummer per händelse (sparas i Hive) i stället för `createdAt` för ordningen, eller att
     servern sparar ett ångra vars mål saknas (kräver tabell och migrering).
2. **Lås serveradressen i skarpa byggen:** med `ALLOW_SERVER_CHANGE=false` används ändå en sparad
   `server_url` från ett tidigare testbygge (`AppState`-konstruktorn och `LoginScreen`). Fältet är dolt,
   så personalen ser inte vart lösenordet skickas.
3. **Bygg APK på en dator med Android SDK** (`flutter build apk --debug`) och gör det **manuella testet
   enligt TESTA.md** avsnitt 5–6 (emulator, sedan offline-test på riktig telefon).
4. **Fler `AppState`-tester:** ny dag kräver nytt läge, `_applyPending`, att en trasig händelse
   (400/422) inte blockerar kön, och att ett gammalt `refreshBins`-svar inte skriver över en nyss synkad tömning.
5. **Slå på `dart format`-kontrollen i CI** (raden är bortkommenterad i `.github/workflows/ci.yml`;
   koden är nu formaterad).
6. **Riktiga korgar:** ersätt demopositionerna (ungefärliga) via CSV-import eller admin-vyn.
7. **Driftsättning på Proxmox:** backend i Docker, OSRM i egen LXC, omvänd proxy med TLS,
   brandväggsregler (OSRM bara nåbar från backend), säkerhetskopiering.
8. Senare: flytta inloggningsspärren till databasen vid flera serverprocesser, ETag i stället för
   att hämta allt var 30:e sekund, roll `sensor` för AI-kameror, och RFID-fasen (se UTVECKLING.md).

## Dubbelkolla extra noga

- `mobile/lib/state/app_state.dart`: synk, ångra och kö. Det mest komplexa och minst testade.
- `backend/app/services.py`: idempotens och tidsstämpelregler.
- `backend/app/security.py` och `backend/app/main.py`: spärrar, token, CSP och versionskrav.
- `mobile/tool/patch_platforms.py`: att Android-manifest och Info.plist blir rätt efter `flutter create`.
- Personuppgifter: tömningsloggen är personuppgifter om anställda (GDPR). Gallring görs med
  `python -m app.cli purge-log`.

## Hur du ska arbeta med mig

- Svara på svenska, med enkla ord, och var konkret.
- Berätta vad du tänker ändra innan större ändringar eller omstruktureringar, och vänta på mitt OK.
- Säg tydligt vad du har testat och vad du inte har kunnat testa.
- Flagga säkerhetsrisker även när jag inte frågar.
