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

## Status – vad som är verifierat och inte

- Backend: **41 pytest-tester gröna**, `ruff check` (inklusive bandit-reglerna `S`) är rent och
  röktestet går igenom.
- Admin-webben är testad i Chromium under den strikta CSP:n.
- **Flutter-appen har ALDRIG kompilerats.** Den skrevs utan tillgång till Flutter-SDK:n och är bara
  syntaxkontrollerad. Räkna med typfel och API-avvikelser i paketen. **Första uppgiften är att få
  `flutter analyze` och `flutter test` gröna.**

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

1. **Få appen att kompilera:** kör `mobile/setup.sh`, rätta allt från `flutter analyze`. Kontrollera
   särskilt paket-API:erna: flutter_map 8 (`MapOptions`, `CameraFit`, `StrokePattern`), hive_ce,
   flutter_secure_storage 10/11, geolocator 14 och `AppBarThemeData`/`InputDecorationThemeData` (Flutter 3.35+).
2. **Enhetstester för `lib/state/app_state.dart`:** lägg `LocalStore` bakom ett interface och testa
   kön, ångra (även när händelsen är på väg till servern), `_applyPending`, att en ny dag kräver
   nytt läge och att en trasig händelse inte blockerar kön.
3. **Manuellt test enligt TESTA.md** (emulator, sedan offline-test på riktig telefon).
4. **Riktiga korgar:** ersätt demopositionerna (ungefärliga) via CSV-import eller admin-vyn.
5. **Driftsättning på Proxmox:** backend i Docker, OSRM i egen LXC, omvänd proxy med TLS,
   brandväggsregler (OSRM bara nåbar från backend), säkerhetskopiering.
6. Senare: flytta inloggningsspärren till databasen vid flera serverprocesser, ETag i stället för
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
