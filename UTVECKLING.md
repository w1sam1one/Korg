# Utveckla Korgrundan vidare

Den här guiden är till för den som ska bygga vidare på koden, till exempel i RFID-fasen.

## Hur delarna hänger ihop

```
 ┌──────────────┐   HTTPS/JSON   ┌───────────────────┐   SQL    ┌──────────────┐
 │ Flutter-app  │ ─────────────▶ │  FastAPI-backend   │ ───────▶ │ SQLite /     │
 │ (personal)   │ ◀───────────── │  app/routers/*     │          │ Postgres     │
 └──────────────┘                │  app/services.py   │          └──────────────┘
        ▲                        │  app/routing.py ───┼──▶ OSRM (Proxmox) / Google
 ┌──────┴───────┐                └─────────▲──────────┘
 │ Hive-cache + │                          │
 │ offline-kö   │                ┌─────────┴─────────┐
 └──────────────┘                │ Admin-webb        │
                                 │ (backend/admin)   │
                                 └───────────────────┘
```

**Grundprinciper. Bryt inte mot dem utan att tänka efter:**

1. **Servern är sanningen.** Appen visar en lokal kopia och lägger sina egna köade händelser ovanpå.
2. **Allt personalen gör går via `POST /api/sync`** som händelser med ett UUID från klienten. Servern
   är *idempotent*: samma händelse kan skickas flera gånger utan dubbletter.
3. **Ordningsoberoende.** Händelser kan komma fram i fel ordning efter en offline-period. Varje
   ändring jämför tidsstämplar (`at >= senast_ändrad`) i stället för att skriva över blint.
   I appen bestäms köns ordning av ett **löpnummer** per händelse (`PendingOp.seq`, sparat i Hive),
   inte av telefonens klocka, så ett ångra skickas alltid efter sin tömning. Innan en händelse
   skickas sparas `sent = true`. En tömning som *kan* ha nått servern stryks aldrig lokalt: ångra
   köar då `undo_empty` och låter tömningen ligga kvar i kön.
4. **Loggen är bevis.** Tömningar raderas aldrig av vanliga användare. Ångra sätter `undone_at`,
   och korgar med historik arkiveras i stället för att raderas.
5. **Säkert som standard.** Demodata och `/docs` är avstängda om de inte slås på. Admin-funktioner
   kräver rollen `admin` på servern. Det räcker inte att dölja dem i gränssnittet.

## Kodkarta

| Del | Fil | Ansvar |
|---|---|---|
| Backend | `app/models.py` | Datamodell (Korg, Leg, Personal, Tömning, Ytuppgift, Utförd yta) |
| | `app/schemas.py` | Vad API:t tar emot och skickar (validering) |
| | `app/services.py` | Affärslogik för tömning, ångra och status, gemensam för synk och REST |
| | `app/routing.py` | Ruttoptimering (OSRM, Google, lokal reserv) |
| | `app/security.py` | Lösenord, token, inloggningsspärr, gräns för anrop |
| | `app/main.py` | Start, säkerhetsheaders, versionskrav |
| | `migrations/` | Alembic-migreringar (databasens historik) |
| Admin | `admin/admin.js` | Allt i admin-vyn, ren JS utan byggsteg |
| App | `lib/state/app_state.dart` | All logik: synk, kö, ordning, ytor, ångra |
| | `lib/services/api_client.dart` | HTTP, felmeddelanden, versionshuvud |
| | `lib/services/local_store.dart` | Hive-cache, offline-kö, säker lagring av token |
| | `lib/widgets/`, `lib/screens/` | Gränssnitt (inga API-anrop direkt härifrån) |
| | `lib/theme.dart`, `lib/widgets/common.dart` | Färger, tema och delar som återanvänds (bricka, rubrikremsa, listrad, förloppsrad) |
| | `tool/logo/`, `assets/` | Logons källfiler (SVG) och bilderna som appen och appikonen byggs av |

## Ordning och ytor (sedan 1.3.0)

- **Admin-webben:** fliken **Karta** (`#tab-bins`) har tre lägesknappar (`.add-btn`, `state.mode`). Ett klick i
  kartan gör bara något när ett läge är valt. Fliken **Ordning** (`#tab-plan`) sköter tömningsordningen.

- **Leg** är det personalen kallar arbetsområdet (hette "läge" förut). I koden och API:t heter det
  fortfarande `area`, så att äldre appar fungerar. Byt inte namn i API:t.
- **Tömningsordning:** `bins.sort_order` per korg, satt av admin med `PUT /api/areas/{id}/order`.
  En korg som flyttas till ett annat leg eller arkiveras tappar sin plats. Appen räknar om numren
  i följd (`AppState._adminRank`), så en borttagen korg lämnar inget hål.
- **Optimera rutt** är avstängd i appen (`AppConfig.routeOptimizationEnabled = false`). Serverns
  `/api/route/optimize` och appens kod finns kvar. Slå på flaggan för att få tillbaka knappen;
  bestäm då hur den ska samspela med admins ordning.
- **Ytuppgifter:** `area_tasks` (typ `plocka`/`blasa`, namn, instruktion, polygon som `[[lat, lng], ...]`)
  och loggen `task_completions`, som fungerar exakt som `emptyings`: `client_event_id` gör den
  idempotent, ångra sätter `undone_at`, och en yta med historik arkiveras. `purge-log` gallrar båda.

## Ärenden (sedan 1.6.0)

- **Servern:** tabellerna `issues` och `issue_photos` (migrering 0005) och `staff.current_area_id/at`, alltså
  vilket leg personen valde i appen och när. `backend/app/routers/issues.py` har API:t, `services.py` reglerna
  för `issue_create`, `issue_close` och `area_day` i `/api/sync`, och `photos.py` bildkontrollen.
- **Idempotens:** ett ärende identifieras av klientens UUID (`issues.client_id` = händelsens id). Ett avslut
  sparar sitt händelse-id (`close_event_id`). Ett ärende som redan är avslutat behåller sitt första avslut, och
  ett avslut som gjordes ute *före* att admin öppnade ärendet igen (`reopened_at`) räknas inte.
- **Bilder:** laddas upp med `PUT`, kroppen är själva bilden. Samma bild-id kan skickas flera gånger. Appen
  sparar bilden i Hive-boxen `photos` och laddar upp den först när ärendet (och avslutet) lämnat kön, se
  `AppState._uploadPhotos`. Servern sparar om bilden med Pillow (förminskad till 2048 px, utan EXIF).
- **Vem får admins ärende?** Alla som valt leget i appen idag (`current_area_today`). Appen skickar
  `area_day` varje gång personen väljer leg. Ärendet syns ändå för alla i leget, även den som väljer det senare.
- **Notiser** (`lib/services/issue_alerts.dart`): utan Firebase. `AppState._notifyNewIssues` visar en lokal notis
  för öppna ärenden från admin som personen inte sett (`seen_issues` i Hive). På Android registreras en
  WorkManager-uppgift (var 15:e minut) som läser token och leg ur säker lagring (`bg_issue_state`), aldrig ur
  Hive, eftersom den körs i en egen process. På iPhone finns ingen bakgrundskoll. Vill man ha riktig push
  senare (FCM/APNs) läggs det till i `IssueAlerts`, och resten av appen påverkas inte.
- **Testerna:** `backend/tests/test_issues.py` och `mobile/test/issues_test.dart`. Kameran byts ut med
  `PhotoPicker.pick` och notiserna med en egen `IssueAlerts` (`FakeAlerts`).

## Utseende och logo (sedan 1.4.0)

- **Tema:** `buildTheme` i `lib/theme.dart`. Ytorna är rent vita, grå eller svarta (ingen färgton från
  Material 3), hörnradien är `kRadius` överallt och vald flik är fylld i appens färg. Ändra färger och
  storlekar där, inte i varje skärm. `test/ui_test.dart` räknar ut kontrasten och fäller om den blir för låg.
- **Status och typ visas alltid med symbol och text** (`StatusChip`, `TaskKindChip`), aldrig bara med färg.
  "OK" är en ram utan fyllning så att SNART FULL och FULL sticker ut.
- **Nästa korg** är det viktigaste på skärmen: ett inramat kort i listan (`_NextBinCard`) och kortet längst
  ner på kartan (`NextBinCard` i `lib/widgets/next_card.dart`). På telefoner ligger TÖMD-knappen under
  namnet i full bredd, på breda skärmar bredvid.
- **Stor text och små telefoner:** använd minsta höjd (`ConstrainedBox`), `Wrap` och `Flexible` i stället
  för fasta höjder och rader som inte kan brytas. Testet "inget svämmar över på en liten telefon med
  största textstorleken" (360 dp, textskala 1,3) fäller annars.
- **Menyer och rutor ovanpå appfältet** ärver appfältets vita symbolfärg. Sätt färgen uttryckligen
  (se `HomeMenuButton`), annars syns symbolerna inte mot en vit meny.
- **Logon** (vit korg med grön bock på blå botten, ingen kommunlogga) finns som SVG i `mobile/tool/logo/`:
  `logo.svg` (rundade hörn, visas på inloggningen som `assets/logo.png`), `icon.svg`, `icon_foreground.svg`
  och `icon_monochrome.svg` (underlag till appikonen i `assets/icon/`). Ändrar du logon: rendera om
  PNG-filerna från SVG-filerna (logon 512 px, ikonerna 1024 px, t.ex. med Inkscape eller `rsvg-convert`)
  och kör `dart run flutter_launcher_icons`. `setup.sh` och CI-jobbet `apk` kör det kommandot efter
  `flutter create`, eftersom `android/` och `ios/` inte ligger i git. Inställningarna står i `pubspec.yaml`.
  Kommandot kräver att både `android/` och `ios/` finns (därför skapar CI-jobbet `apk` båda).
  `tool/check_app_icon.py` fäller `setup.sh`, `bygg_apk.sh` och CI-jobbet `apk` om ikonen fortfarande är
  Flutters (den kollar den adaptiva ikonen och att ikonens hörn har logons blå färg, även inne i APK:n).
  Testerna för kontrollen ligger i `tool/test_check_app_icon.py` och körs i CI-jobbet `mobile`.

## Bakgrundsuppdatering, alla leg offline och inloggning utan server (sedan 1.5.0)

- **Ändringsräknaren** `sync_state.rev` (en rad, migrering 0004) ökas av en lyssnare på alla
  sessioner (`app/changes.py`) i samma transaktion som varje ändring av `Area`, `Bin` eller `AreaTask`.
  Ingen endpoint behöver komma ihåg att öka den. Tömningar ändrar korgen och ökar den alltså också.
  Under Postgres låser ökningen raden till commit, så skrivningar köas efter varandra (inget problem
  i den här skalan).
- `GET /api/changes` ger `{rev}`. `GET /api/snapshot` ger `rev`, alla leg, alla aktiva korgar och ytor.
  Räknaren läses först, så en ändring under tiden ger en äldre `rev` och hämtas vid nästa fråga.
- **Appen** (`AppState.refreshData`): var 15:e sekund (`AppConfig.syncInterval`) och när appen öppnas
  frågar den efter räknaren och hämtar ögonblicksbilden bara när den ändrats. Allt sparas per leg
  (`bins_<id>`, `tasks_<id>`) och räknaren som `rev`. Köade händelser läggs ovanpå även när ett leg
  läses från telefonen. Svarar servern 404 på `/api/changes` (före API 1.3) hämtas leglistan och
  dagens leg som förut.
- **Inloggning utan server** (`lib/services/offline_login.dart`): vid varje inloggning med kontakt
  sparas en saltad PBKDF2-SHA256-hash (60 000 varv) och personuppgifterna i säker lagring
  (`offline_logins`, finns kvar efter utloggning). Nås inte servern prövas lösenordet mot hashen:
  högst 7 dagar sedan senaste inloggningen med kontakt, spärr efter 5 fel i rad, högst 10 personer per
  telefon. Lösenordet hålls sedan bara i minnet och `syncNow` loggar in mot servern med det
  (`_reconnect`) innan kön skickas. Utan token anropas inget annat på servern.
- **Säkerhet att känna till:** en stulen telefon kan användas för att gissa lösenord mot hashen utan
  servern (PBKDF2 gör varje gissning långsam, men svaga lösenord hittas ändå). Ett konto som stängs av
  kan logga in offline i upp till 7 dagar, men inget når servern förrän inloggningen mot servern lyckas.

## Vanliga ändringar steg för steg

### Lägga till ett fält (exempel: `rfid_tag` på korg)

1. `app/models.py`: lägg till `rfid_tag: Mapped[str | None] = mapped_column(String(64), nullable=True)`.
2. Skapa migrering:
   ```bash
   cd backend
   alembic revision --autogenerate -m "rfid tag pa korg"   # använd ASCII i meddelandet
   ```
   Läs igenom filen i `migrations/versions/`. Den körs automatiskt vid nästa start.
3. `app/schemas.py`: lägg till fältet i `BinOut`, `BinCreate` och `BinUpdate`.
4. Admin: lägg till ett fält i formuläret i `admin/index.html` och i `body` i `admin.js`.
5. App: lägg till fältet i `Bin` (`fromJson`, `toJson`, `withStatus`, `withEmptied`) i `lib/models/models.dart`.
6. Tester: `pytest` kontrollerar automatiskt att migreringen matchar modellerna (`test_migrations.py`).

### Lägga till en ny händelsetyp i offline-kön (exempel: `unlock` i RFID-fasen)

1. `app/schemas.py`: lägg till typen i `SyncOp.type` (Literal).
2. `app/services.py`: ny funktion och en gren i `apply_ops`. Gör den **idempotent**, till exempel en
   tabell med `client_event_id` som unik nyckel, som `Emptying`.
3. App: ny metod i `AppState` som skapar en `PendingOp`, och en gren i `_applyPending`.
4. Testa: samma händelse två gånger, fel ordning, och en händelse som är för gammal.

### Ändringar som påverkar appen

- Höj `API_VERSION` i `app/main.py` när API:t ändras.
- Höj `AppConfig.appVersion` **och** `version:` i `pubspec.yaml` vid varje ny app.
- Måste gamla appar sluta fungera (t.ex. efter en säkerhetsfix)? Sätt `MIN_APP_VERSION` på
  servern. Äldre appar får då ett tydligt "Uppdatera appen" i stället för konstiga fel.
- Ta aldrig bort fält ur API-svaren direkt. Lägg till nya, låt gamla vara kvar en version.

### Ny ruttleverantör

Skriv en `plan_xxx(points, fixed_start, roundtrip, cfg) -> Plan` i `app/routing.py` och lägg till den
i `plan_route`. Kasta `RoutingError` vid fel, så används reservberäkningen automatiskt.

## Inför RFID-fasen

`lock_method` finns redan på varje korg. Saker att tänka på när låsen kopplas in:

- **Lägg aldrig permanenta låsnycklar i telefonen.** Låt servern ge ut kortlivade, signerade
  upplåsningsbehörigheter för en viss korg och person, och logga varje upplåsning.
- Upplåsning bör vara en egen händelsetyp med egen tabell, så att den syns i samma typ av logg.
- Fundera på vad som händer offline: ska man kunna låsa upp utan täckning? Det är ett
  säkerhetsbeslut som verksamheten bör ta, inte koden.

## Inför AI-kameror och sensorer

`POST /api/bins/{id}/status` och status-händelsen i synken kan ta emot fyllnadsgrad från kameror
eller sensorer. Ge dem **inte** personalkonton. Lägg i stället till en roll `sensor` med egen
API-nyckel, behörighet bara till statusändringar och en egen gräns för antal anrop.

## Kodregler

- **Python:** `ruff check .` och `ruff format .` (regler i `backend/pyproject.toml`, inklusive
  säkerhetsreglerna `S` från bandit).
- **Dart:** `dart format lib test` och `flutter analyze`.
- **Varje buggfix får ett test** som hade fångat buggen.
- Gränssnittstexter och kommentarer skrivs på svenska. Tryckytor ska vara minst 64 dp.
- Ändringar i utseendet får ett widgettest (`test/ui_test.dart`), och provas i emulator eller på telefon.
- CI (`.github/workflows/ci.yml`) kör allt detta vid varje push. Dependabot föreslår
  beroendeuppdateringar varje vecka.

## Kända begränsningar (teknisk skuld)

| Begränsning | Varför det spelar roll | Förslag |
|---|---|---|
| Inloggningsspärr och anropsgräns ligger i minnet | Fungerar bara med **en** serverprocess | Flytta till databasen eller Redis vid fler processer |
| Ångra offline syns i loggen som ångrad | Efter ett misslyckat sändningsförsök vet appen inte om tömningen kom fram, så både tömning och ångra skickas | Inget att göra: tömningen räknas inte, och loggen döljer ångrade som standard |
| Appen frågar servern var 15:e sekund när den är öppen | Admins ändringar når en stängd app först när den öppnas | Push (Firebase/APNs) i en senare version, t.ex. med ärenden |
| OSM:s publika kartserver | Användarpolicy vid större drift | Egen kartserver, ändra `TILE_URL` |
| SQLite | Bra för ett fåtal samtidiga användare | Postgres via `DATABASE_URL` |
