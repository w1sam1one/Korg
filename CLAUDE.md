# Korgrundan – instruktioner för Claude Code

## Vad appen är

Ett internt driftverktyg för gaturenhållningen i Göteborgs kommun (Centrum). Personal som
vikarierar i ett okänt **leg** (arbetsområde, hette "läge" före 1.3.0) ska se vilka papperskorgar som hör dit, var de står
och i vilken ordning de bör tömmas. Varje tömning sparas på servern med tid och person, även
när mobiltäckningen är dålig.

- **mobile/**: Flutter-app (Android + iOS) för personalen: inloggning, val av dagens leg,
  karta (flutter_map + OSM), admins tömningsordning, ytor att städa (plocka skräp / blåsa till
  sopmaskin), avbockningslista, offline-kö (Hive). "Optimera rutt" är avstängd sedan 1.3.0. Logon och
  appikonen (vit korg med grön bock) har källfiler i `mobile/tool/logo/`.
- **backend/**: FastAPI + SQLAlchemy + Alembic (SQLite eller Postgres). REST-API, synk av
  offline-kön, ruttoptimering (OSRM på Proxmox, Google Routes API eller en lokal reserv).
- **backend/admin/**: admin-webb (vanlig HTML/JS och Leaflet, inget byggsteg) för korgar, leg,
  tömningsordning, ytor att städa, personal och logg.
- **osrm/**: skript för en egen OSRM-server (gångprofil, Göteborg).

Läs **README.md** (översikt), **UTVECKLING.md** (arkitektur, hur man gör ändringar) och
**TESTA.md** (testplan) innan större ändringar.

## Fokus i det här projektet (prioritera i denna ordning vid konflikt)

1. **Säkerhet:** behörighet kontrolleras på servern, säkra standardvärden, inga hemligheter i koden.
2. **Lätt att använda för slutanvändaren:** personal ute med handskar, i solljus och med dålig täckning.
3. **Framtida utveckling:** läsbar kod, tester, migreringar, bakåtkompatibelt API.

## Status – vad som är verifierat och inte (senast 2026-12-03)

- **Version 1.6.0 (2026-12-03): ärenden.** Personal skapar ett ärende med bild (högst 3), nivå LÅG/MEDEL/HÖG
  och valfri text, och kan markera det AVSLUTAT med valfri bild och text. Admin ser alla ärenden i fliken
  **Ärenden** i admin-webben (öppna först, sedan nivå) och skapar egna med en prick på kartan och en
  beskrivning till ett leg. Appen visar dem i en tredje flik (Karta – Lista – Ärenden). Wisam valde notiser
  **utan Firebase**: appen frågar servern vid varje synk (var 15:e sekund) när den är öppen och ungefär var 15:e minut i
  bakgrunden på Android (WorkManager), och visar en lokal notis. Appen skickar dagens leg till servern
  (`area_day`), så admin ser vem som får ärendet. Allt går via offline-kön (`issue_create`, `issue_close`);
  bilderna laddas upp efteråt (`PUT /api/issues/{id}/photos/{id}`). Servern kodar om bilderna med Pillow
  (tar bort EXIF/GPS, högst 6 MB, bara JPEG/PNG) och sparar dem i `DATA_DIR/issue_photos` (ta med i
  säkerhetskopian). `purge-log` gallrar också avslutade ärenden och deras bilder. Ärendena hämtas vid varje synk (`refreshIssues`), utanför ändringsräknaren. Migrering 0005, API 1.4.
  Backend **87 tester**, appen **77 tester** (Flutter 3.50.1). Admin-fliken är provad i Chromium mot en
  lokal server (skapa, lista, bild, avsluta, inga CSP-fel). Appens synk av ärenden och bilder är körd mot
  den riktiga backend-servern lokalt. **Inte verifierat:** kamera, notiser och bakgrundskoll på riktig
  telefon, APK med de nya pluginen (CI-jobbet `apk` bygger det), och iOS. En liten telefon (360 dp, 1,3)
  med kartfliken ger ett överflöd i flutter_maps attributionsruta (fanns före 1.6.0, inte appens kod).
- **Version 1.5.0 (2026-12-03): bakgrundsuppdatering, alla leg offline, inloggning utan server och inbyggd
  serveradress.** Wisam valde offline-inloggning med lösenord (saltad PBKDF2-hash i säker lagring, 7 dagar,
  spärr efter 5 fel). Servern har API 1.3: `/api/changes` och `/api/snapshot` (migrering 0004, `app/changes.py`).
  Appen frågar var 15:e sekund och hämtar alla leg bara när räknaren ändrats. Utloggning behåller leg, korgar
  och ytor i telefonen. `ALLOW_SERVER_CHANGE` är nu `false` som standard, och CI-jobbet `apk` bygger in
  repo-variabeln `API_URL` (saknas den blir det ett emulatorbygge med ändringsbar adress). Backend **68 tester**,
  appen **60 tester** (Flutter 3.50.1). Appens kod är också körd mot en riktig lokal backend med ett tillfälligt
  test (alla leg hämtas, admin döper om en korg och appen ser det, offline-inloggning, tömning och synk). Se
  avsnittet om 1.5.0 i UTVECKLING.md. **Inte provat** i emulator eller på telefon. Push-notiser när appen är
  stängd finns inte (kräver Firebase). `bygg_apk.sh <adress>` bygger in adressen utan serverinställning.
- **Version 1.4.1 (2026-12-03): appikonen i egna byggen.** Wisam installerade ett APK och såg Flutters
  ikon. CI:s APK från main har logon (loggen visar att `flutter_launcher_icons` körs), men ett eget bygge
  med `flutter build apk` från en `android/` som skapades före 1.4.0 behåller Flutters ikon utan fel.
  Nu finns `mobile/bygg_apk.sh` (lägger in ikonen och bygger) och `tool/check_app_icon.py`, som fäller
  `setup.sh`, `bygg_apk.sh` och CI-jobbet `apk` om ikonen är Flutters, också inne i det byggda APK:t.
  Kontrollen är provad mot en färsk `flutter create` (fäller) och efter `flutter_launcher_icons` (godkänd).
  Ingen ändring i appens kod utom versionsnumret. Ikonen på en riktig hemskärm är inte sedd av Claude.
- **Version 1.4.0 (2026-12-01): nytt utseende och logo.** Wisam valde logo A: en vit korg med grön bock på
  blå botten (ingen kommunlogga). Den är appikon på Android och iOS (`flutter_launcher_icons`, körs av
  `setup.sh` och CI-jobbet `apk`) och visas på inloggningen tillsammans med versionsnumret. Nästa korg är ett
  inramat kort med bred TÖMD-knapp i listan, och kortet på kartan visar också avståndet dit. Tömda korgar
  ligger under rubriken Tömda, en förloppsrad sitter under appfältet, status visas med symbol och text, och
  ytorna är rent vita eller svarta. Rättat: menyns symboler var vita mot en ljus meny och syntes inte.
  Bara appens utseende är ändrat (ingen logik, synk eller API). Appen **50 tester** (Flutter 3.50.1), varav
  9 nya i `test/ui_test.dart` (bland annat kontrast och en liten telefon, 360 dp, med textskala 1,3).
  `flutter analyze` ger 18 upplysningar, alla om föråldrade delar (importen i punkt 7 nedan och flutter_maps
  `SimpleAttributionWidget`). Utseendet är bara sett
  i testrenderingar (appens riktiga widgetar med demodata, utan kartbilder), inte i emulator eller på telefon.
  Appikonen är kontrollerad som genererade filer, inte i ett installerat APK. Se "Utseende och logo" i UTVECKLING.md.
- **Admin-webben, fliken Karta (2026-12-01):** Wisam tyckte det var svårt att skilja på att lägga en korg och
  att markera en yta. Nu finns en flik **Karta** med tre stora knappar (+ Korg, + Plocka skräp, + Blås till
  sopmaskin). Man väljer först, sedan klickar man i kartan; utan val gör ett klick ingenting. En remsa över
  kartan säger vad nästa klick gör och har Avbryt (även Esc). Tömningsordningen ligger i en egen flik **Ordning**.
  Bara admin-webben ändrad. Provad i Chromium mot en lokal server (korg, yta, ordning, inga CSP-fel).
- **Version 1.3.1 (2026-12-01): papperskorgsikon och logikrättningar.** Korgar visas som en papperskorg i
  statusfärgen (appen: `BinPin`/`kBinIcon`, admin-webben: `BIN_SVG`), med numret i en bricka i hörnet.
  "Plocka skräp" har en kvast. Rättat, med ett test per fel: ångra ställer tillbaka fyllnadsgraden
  (`emptyings.prev_status`, migrering 0003), admin som sparar en korg utan att ändra status skriver inte över
  en offline-rapport, en synk som begärs under pågående synk körs direkt efteråt, en annan person som loggar
  in utan utloggning får inte den förras leg, och korgar utan plats i admins ordning blir "NÄSTA" sist.
  Backend **62 tester**, appen **41 tester** (Flutter 3.50.1). Admin-webbens ikoner är provade i Chromium
  (inga CSP-fel). Appens ikon är bara sedd i en testrendering, inte i emulator eller på telefon.

- **Version 1.3.0 (2026-12-01): leg, admins ordning och ytor att städa.** Wisam bestämde: "läge" heter
  "leg" i all text (API:t heter fortfarande `area`), admins tömningsordning gäller alltid, och
  "Optimera rutt" ska vara borta ur appen "för nu" (`AppConfig.routeOptimizationEnabled = false`,
  serverns endpoint finns kvar). Migrering 0002. Admin-webbens flik "Ordning och ytor" (numera flikarna Karta och Ordning) är provad i
  Chromium mot en lokal server (ordna, spara, rita yta, inga CSP-fel). Appens nya skärmar är bara
  testade med `flutter test`, inte i emulator.
- Backend: **59 pytest-tester gröna**, `ruff check` (inklusive bandit-reglerna `S`) och
  `ruff format --check` är rena. Röktestet mot en lokal server med demodata ger 10 godkända och
  1 varning (att `/docs` är påslagen, vilket den ska vara i testläget).
- Admin-webben är testad i Chromium under den strikta CSP:n (2026-10-10). Kartlagret skickar bara
  ursprunget som Referer (`referrerPolicy: 'strict-origin'`). Svaret från den riktiga OSM-servern är
  inte kontrollerat från molnmiljön (den når inte OSM).
- **Flutter-appen, version 1.3.0:** `./setup.sh --allow-http`, `flutter analyze` (inga fel),
  `dart format --set-exit-if-changed` och `flutter test` gick igenom med Flutter 3.47.7 / Dart 3.13.5
  för 1.2.0. Version 1.3.0 är provad med senaste stabila (Flutter 3.50.1 / Dart 3.14.0): format och
  **35 gröna tester**, men `flutter analyze` ger 13 upplysningar: `package:flutter/material.dart` är
  föråldrad och ska bytas mot paketet `material_ui`. CI kör därför `flutter analyze --no-fatal-infos`
  (som `setup.sh`). `patch_platforms.py` är kontrollerad: behörigheter i manifestet,
  `minSdk 23`, platstexten och `NSAllowsLocalNetworking` i Info.plist blir rätt.
- **Synkfelen F1–F3 är rättade** (2026-11-30), med ett test per fel som var rött före rättningen:
  - Kön ordnas med ett löpnummer per händelse (`PendingOp.seq`, sparat i Hive), inte telefonens klocka.
  - Innan en händelse skickas sparas `sent = true`. `undoEmptied` stryker bara en tömning som aldrig
    skickats. Annars köas `undo_empty` och tömningen ligger kvar i kön.
  - `_sendChunk` hoppar över händelser som strukits ur kön, och ett ångra ligger kvar om servern ber
    appen skicka tömningen igen.
  - Följd att känna till: ångrar man offline efter ett misslyckat sändningsförsök skickas både tömning
    och ångra. I loggen står tömningen som ångrad (räknas inte, döljs som standard).
  - Servern (databas och idempotensregler) är oförändrad.
- **F4, hittat av de nya testerna och rättat:** ett gammalt svar på korglistan kunde dölja en nyss
  kvitterad tömning tills nästa hämtning. `refreshBins` hämtar nu om när en händelse kvitterats under väntan.
- **Serveradressen är låst** med `ALLOW_SERVER_CHANGE=false`: appen använder alltid `API_URL` från bygget,
  även om en annan adress är sparad eller skickas in vid inloggningen. Testat i `app_state_test.dart`.
- Appens synkkod är dessutom körd mot den riktiga backend-servern lokalt (inloggning, tömning, ångra,
  tömning och ångra i samma anrop) med ett tillfälligt test. Det gick igenom.
- **APK byggs** (2026-11-30): CI-jobbet `apk` bygger ett debug-APK med senaste stabila Flutter och laddar upp
  det som artefakten `korgrundan-debug-apk` (Actions → körningen → Artifacts). Wisam har också byggt APK:n på
  sin egen dator. CI är grön i alla fyra jobben (`backend`, `mobile`, `docker`, `apk`), inklusive `dart format`.
- **Repot är publikt** sedan 2026-11-30. Hela historiken är genomsökt efter hemligheter: inga hittade (bara
  testlösenord och demolösenordet). APK-artefakten är också publik och är ett testbygge (tillåter http och
  byte av serveradress). Använd den aldrig i skarp drift, och kör aldrig `DEMO_SEED=1` på en server som nås utifrån.
- **Inte verifierat:**
  - **Appen är inte genomgången i emulator eller på telefon av Claude.** Molnmiljön har ingen emulator.
    TESTA.md avsnitt 5–6 görs av Wisam, se **TESTA-CHECKLISTA.md**. Resultatet är inte rapporterat än.
  - **iOS** är inte byggt (kräver Mac med Xcode). Bara Info.plist är kontrollerad.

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

# App (kräver Flutter 3.44+)
cd mobile && ./setup.sh --allow-http   # flutter create + behörigheter + analyze + test
flutter analyze && flutter test
flutter run --dart-define=API_URL=http://10.0.2.2:8000   # Android-emulator
```

Demokonton (demodatan har också en yta att städa per leg): `admin`, `anna` (Centrum Nord), `bertil` (Centrum Syd), `cecilia` (Haga/Linné), alla med lösenordet `demo12345`.

## Regler – bryt inte mot dessa

- **Offline-synken är idempotent och ordningsoberoende.** Allt personalen gör går som händelser
  med klient-UUID till `POST /api/sync`. Servern jämför tidsstämplar, den skriver aldrig över blint.
  Ändra inte detta utan tester för dubbletter, fel ordning och ångra.
- **Tömningsloggen är bevis.** Ångra sätter `undone_at`, och korgar med historik arkiveras i
  stället för att raderas. Samma sak gäller loggen över utförda ytor (`task_completions`).
- **Ändrar du `app/models.py` ska det skapas en Alembic-migrering.** `test_migrations.py` fäller annars.
- **API:t ska vara bakåtkompatibelt.** Lägg till fält, ta inte bort dem. Vid app-ändringar höjer
  du `AppConfig.appVersion` **och** `version:` i `pubspec.yaml`. Gamla appar stoppas med `MIN_APP_VERSION`.
- **Säkert som standard.** `DEMO_SEED` och `DOCS_ENABLED` är av. Admin-endpoints använder `require_admin`.
  Admin-JS escapar all text (`esc()`). Inget inline-script eller inline-style (CSP).
- **RFID-lås är en SENARE fas.** Fältet `lock_method` finns, men bygg inget lås- eller
  hårdvarugränssnitt utan att jag uttryckligen ber om det.
- **Gränssnitt:** svensk text, tryckytor minst 64 dp, hög kontrast, och status visas aldrig bara
  med färg. Ingen onboarding och ingen marknadsföringsdesign. Layouten ska hålla för en liten
  telefon (360 dp) med textskala 1,3. Använd inte kommunens logga eller varumärke.
- Varje buggfix får ett test som hade fångat buggen. Kör testerna efter varje ändring.
- Inga hemligheter i git. `.env`, `data/` och `osrm/data/` ignoreras.

## Var utvecklingen ska fortsätta (i prioritetsordning)

1. **Gå igenom TESTA.md avsnitt 4 (admin: Karta, Ordning och Ärenden) och avsnitt 5 i emulatorn** (admins ordning,
   ytor, KLAR/ÅNGRA, och det nya utseendet och appikonen i 1.4.0) med APK:n från CI eller ett eget bygge,
   och rätta det som inte stämmer i gränssnittet.
2. **Gå igenom TESTA-CHECKLISTA.md:** riktig Android-telefon, flygplansläge (TESTA.md avsnitt 6, med de nya
   fallen för F1–F3), låst serveradress och fälttest med handskar.
3. **iPhone:** bygg på en Mac med Xcode och gör avsnitt B i TESTA-CHECKLISTA.md. Appen ska fungera på både
   Android och iPhone.
4. **Skarpt bygge:** signerat release-APK med `ALLOW_SERVER_CHANGE=false` och https. Signeringsnyckeln får
   aldrig ligga i git (repot är publikt); använd GitHub Secrets eller bygg lokalt.
5. **Kartan:** Wisam vill ha en tydlig, aktuell och gratis karta. Appen använder OSM:s publika kartserver
   via `TILE_URL`. Välj kartstil och leverantör (se förslaget i pull requesten) som ett eget steg.
6. **Dependabot:** alla förslag till och med 2026-12-01 är införda. Wisam har gett stående OK att merga när CI
   är grön. Flera Dependabot-PR:er som ändrar `ci.yml` krockar med varandra: gör då ändringarna i en egen PR,
   så stänger Dependabot sina. CI och Docker kör båda Python 3.15.
7. **Byt till paketet `material_ui`** (Flutter 3.50 har märkt `package:flutter/material.dart` som föråldrad).
   Inte bråttom, men görs innan importen tas bort i en senare Flutter-version.
8. **Riktiga korgar:** ersätt demopositionerna (ungefärliga) via CSV-import eller admin-vyn.
9. **Driftsättning på Proxmox:** backend i Docker, OSRM i egen LXC, omvänd proxy med TLS,
   brandväggsregler (OSRM bara nåbar från backend), säkerhetskopiering.
10. **Admin-webben kan få samma logo** (flikikon och sidhuvud). Erbjudet Wisam 2026-12-01, inte bestämt.
11. Senare: flytta inloggningsspärren till databasen vid flera serverprocesser, ETag i stället för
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
