# Korgrundan

Ett internt driftverktyg för gaturenhållningen. Personal som vikarierar i ett okänt **leg** (arbetsområde) ser
**vilka papperskorgar som hör dit, var de står och i vilken ordning de bör tömmas**. Varje tömning
sparas på servern med tid och person, även när mobiltäckningen är dålig.

```
korgrundan/
├── backend/          FastAPI + SQLite/Postgres, REST-API, ruttoptimering
│   ├── app/          API-kod (models, routers, routing, services …)
│   ├── admin/        Admin-webben (vanlig HTML/JS, Leaflet ingår lokalt)
│   ├── migrations/   Databasmigreringar (Alembic), körs automatiskt vid start
│   ├── scripts/      smoke_test.py – kontrollerar en körande server
│   └── tests/        pytest (87 tester)
├── mobile/           Flutter-appen (iOS + Android)
├── osrm/             Skript + compose för egen OSRM-server på Proxmox
├── .github/          CI (tester, lint, säkerhetsregler) + Dependabot
├── TESTA.md          Så testar du allt, steg för steg
├── UTVECKLING.md     Arkitektur och hur man bygger vidare (t.ex. RFID-fasen)
├── docker-compose.yml
└── .env.example
```

---

## 1. Snabbstart: backend + admin

**Med Docker:**

```bash
cp .env.example .env          # sätt JWT_SECRET och OSRM_URL
                              # för test: DEMO_SEED=1 (och ev. DOCS_ENABLED=1)
docker compose up -d --build
docker compose logs api       # demokontonas lösenord står här vid första start
```

**Utan Docker (för utveckling):**

```bash
cd backend
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
DEMO_SEED=1 DEMO_PASSWORD=demo12345 DOCS_ENABLED=1 ROUTE_PROVIDER=local \
  uvicorn app.main:app --reload --host 0.0.0.0
```

- Admin-vy: `http://<server>:8000/admin/`
- API-dokumentation (Swagger): `http://<server>:8000/docs` (bara när `DOCS_ENABLED=1`)
- Tester: se **[TESTA.md](TESTA.md)**

Demodatan innehåller tre leg i Göteborg centrum (Centrum Nord, Centrum Syd, Haga/Linné) med
ungefärliga, påhittade positioner, samt kontona `admin`, `anna`, `bertil` och `cecilia`.
**Byt lösenord och ersätt korgarna innan skarp drift.**

### Lägga in riktiga korgar

- I admin-vyn, fliken **Karta**: tryck **+ Korg**, klicka i kartan, spara. På samma sätt **+ Plocka skräp** och **+ Blås till sopmaskin** för ytor (klicka ut hörnen). Dra i en vald korg för att korrigera positionen.
- Många på en gång från CSV (semikolon, decimalkomma eller punkt går bra):

  ```bash
  python -m app.cli import-csv korgar.csv     # format: se backend/exempel_korgar.csv
  python -m app.cli create-admin --username kim --name "Kim Karlsson"
  python -m app.cli purge-log --older-than-days 365   # gallra gammal logg (GDPR)
  ```

---

## 2. OSRM på Proxmox (ruttoptimering utan API-kostnad)

OSRM räknar fram verkliga gångavstånd längs gatorna. Kör det i en egen LXC eller VM:

1. Skapa en Debian 12-LXC (2 vCPU, 2 GB RAM, 8 GB disk räcker för Göteborg).
   För Docker i LXC: slå på `nesting=1` och `keyctl=1` under *Options → Features*.
2. Installera Docker och `apt install osmium-tool`.
3. Kopiera mappen `osrm/` dit och kör:

   ```bash
   ./prepare.sh               # laddar ner Sverige, klipper ut Göteborg, bygger gångprofil
   docker compose up -d
   ```

4. Sätt `OSRM_URL=http://<lxc-ip>:5000` och `OSRM_PROFILE=foot` i backendens `.env`.

Kör `REFRESH=1 ./prepare.sh` ibland (t.ex. en gång i månaden) för färskare kartdata.
Port 5000 ska bara nås från backend – öppna den inte mot internet.

**Så räknas rutten:** backend hämtar en tidsmatris från OSRM (`/table`), väljer ordning med
närmaste granne + 2-opt + or-opt och hämtar sedan gatugeometrin (`/route`). OSRM:s `/trip`
används inte eftersom den inte klarar en öppen rutt med fri slutpunkt. Personalen slutar
oftast vid sista korgen, inte där de började.

**Google som alternativ:** `ROUTE_PROVIDER=google` + `GOOGLE_MAPS_API_KEY`. Gamla Directions API
(`optimizeWaypoints=true`) går inte att aktivera i nya projekt sedan mars 2025, så koden använder
Routes API (`computeRoutes` med `optimizeWaypointOrder`). Högst 25 mellanstopp per anrop, och
anropen debiteras som *Compute Routes Pro*. Googles villkor begränsar också att deras ruttdata
visas på en karta som inte kommer från Google, och appen använder OpenStreetMap. OSRM är därför
det rekommenderade valet.

**Reserv:** svarar inte OSRM/Google räknar backend ordningen på fågelvägen. Saknas täckning
helt räknar appen själv. Linjen ritas då prickad och en remsa förklarar varför.

---

## 3. Flutter-appen

Kräver Flutter 3.44 eller senare (notispaketet `flutter_local_notifications` kräver det sedan 1.6.0).

```bash
cd mobile
./setup.sh                 # flutter create + behörigheter + appikon + pub get + analyze + test
# eller för test mot http:// i lokalt nät:
./setup.sh --allow-http
./bygg_apk.sh http://192.168.1.50:8000   # test-APK med appikonen, se nedan
flutter run --dart-define=API_URL=http://192.168.1.50:8000

# Skarpt bygge: adressen byggs in och kan inte ändras i appen (standard sedan 1.5.0)
flutter build apk --release --dart-define=API_URL=https://korgrundan.example.se

# Testbygge där adressen kan ändras på inloggningsskärmen
flutter run --dart-define=API_URL=http://10.0.2.2:8000 --dart-define=ALLOW_SERVER_CHANGE=true
```

`setup.sh` skapar `android/` och `ios/` och lägger sedan in internet-, plats- och notisbehörighet,
`minSdk 23` (krävs av säker lagring), `compileSdk` minst 37 och desugaring i Android-bygget (krävs av notiserna), iOS-texterna för
plats, kamera och bilder, notisraden i `AppDelegate.swift`, appens namn och appikonen
(logon: en vit korg med grön bock på blå botten, `dart run flutter_launcher_icons`).

**Serveradressen** byggs in med `API_URL`, så personalen behöver aldrig ställa in något. Sedan 1.5.0
är fältet *Serverinställning* borta som standard och appen struntar i en adress som sparats av ett
tidigare testbygge. Bara testbyggen med `ALLOW_SERVER_CHANGE=true` visar fältet. CI-jobbet `apk`
hämtar adressen från repo-variabeln `API_URL` (GitHub: Settings → Secrets and variables → Actions →
Variables). Saknas variabeln byggs ett testbygge för emulatorn. Använd `https://` i skarp drift,
annars går lösenorden okrypterade.

**Bakgrundsuppdatering och offline (1.5.0).** Var 15:e sekund skickar appen kön och frågar servern
om något ändrats (`GET /api/changes`, ett litet svar). Har admin ändrat leg, korgar eller ytor, eller
någon tömt, hämtas alla leg på en gång (`GET /api/snapshot`) och sparas i telefonen. Appen frågar
också direkt när den öppnas igen. Därför går det att välja vilket leg som helst och tömma utan
täckning. **Inloggning utan server:** den som har loggat in med kontakt på telefonen de senaste
7 dagarna kan logga in utan server. Appen sparar då bara en saltad hash av lösenordet (PBKDF2-SHA256)
i säker lagring, och spärrar efter 5 fel lösenord i rad. Tömningarna köas, och appen loggar in mot
servern i bakgrunden när den når den. Har lösenordet bytts eller kontot stängts av får personen
logga in igen, och kön ligger kvar tills dess.

**Appikonen:** `android/` och `ios/` ligger inte i git. En `android/` som skapades före 1.4.0 har
Flutters standardikon, och `flutter build apk` byter inte ut den. Bygg därför test-APK:n med
`./bygg_apk.sh` (lägger in ikonen och kontrollerar den i APK:n med `tool/check_app_icon.py`), eller
kör `./setup.sh` igen efter `git pull` innan du bygger själv.

**Flöde i appen**

1. Logga in → **välj leg för dagen**: ditt ordinarie leg ligger överst, alla andra leg nedanför
   (vikariat/extrapersonal). Frågan kommer en gång per dag, aldrig mitt i ett pass.
2. **Karta**: bara legets korgar, färg efter status (grön OK, gul snart full, röd full, grå = tömd
   i denna runda). Status visas också som symbol och text, så färgen är aldrig enda ledtråden.
3. **Tömningsordning**: admin bestämmer i vilken ordning korgarna i varje leg ska tömmas.
   Ordningen visas som nummer på kartan och i listan, och kortet längst ner visar **NÄSTA** korg
   med en bred **TÖMD**-knapp och avståndet dit (när positionen är känd). En förloppsrad under
   appfältet visar hur många korgar som är tömda. (Knappen *Optimera rutt* är avstängd sedan 1.3.0, se
   `AppConfig.routeOptimizationEnabled`. Serverns ruttberäkning finns kvar.)
4. **Ytor att städa**: admin ritar ytor i legen där man ska **plocka skräp** eller **blåsa skräp
   till sopmaskinen**. De syns på kartan (heldragen kant = plocka, streckad = blås, med symbol) och
   under korgarna i listan, med en stor **KLAR**-knapp. Klar sparas på servern som tömningarna.
5. **Lista**: överst står hur många korgar som är kvar. Nästa korg är ett eget inramat kort med en
   bred **TÖMD**-knapp, övriga korgar har 72 dp stora bockknappar, och tömda korgar ligger under
   rubriken **Tömda**. Efter varje tömning visas **ÅNGRA** i 6 sekunder (felknapp med handskar). Tryck på en korg för detaljer, statusrapport
   (OK / snart full / full) och vägbeskrivning.
6. **Ärenden** (egen flik, sedan 1.6.0): personalen trycker **NYTT ÄRENDE**, väljer nivå (**LÅG**, **MEDEL**,
   **HÖG**), tar upp till tre bilder och skriver en kort beskrivning om de vill. Platsen tas från GPS och kan
   justeras på en liten karta. Admin ser alla ärenden i admin-webben (fliken **Ärenden**), sorterade på nivå,
   och kan själv skicka ett ärende med en prick på kartan till dem som har leget idag. De får en **notis**.
   Ärendet avslutas med **AVSLUTAT**, med valfri bild och kommentar. Öppna ärenden syns också på kartan (romber).
7. Menyn: byt leg, starta ny runda (t.ex. eftermiddag), min historik, mörkt tema, logga ut.

**Notiser utan Firebase:** appen frågar själv servern efter nya ärenden, var 15:e sekund när den är igång. På
Android kollar den dessutom ungefär var 15:e minut när appen är stängd (WorkManager; Android bestämmer exakt
när). På iPhone kommer notisen först när appen är igång. Ingen data går via Google eller Apple.

**Design för utomhusbruk:** alla tryckytor är minst 64 dp, texten är större än standard och
kontrasten hög (svart/vitt, inga färgtonade ytor). Status visas alltid med symbol och text. Mörkt tema finns för tidiga vintermorgnar. Telefonens textstorlek
respekteras upp till 130 %, lösenordet kan visas (lätt att skriva fel med handskar) och
skärmläsare (TalkBack/VoiceOver) läser upp kartmarkörerna.

### Offline – så fungerar det

- Dagens leg, korgar, ytor och ärenden cachas i Hive. Kartbilder cachas av flutter_map.
- Varje tömning, utförd yta, statusrapport, nytt eller avslutat ärende läggs först i en **lokal kö** (Hive)
  och syns direkt i appen. Bilderna sparas i telefonen och laddas upp först när ärendet nått servern.
- Kön skickas till `POST /api/sync` direkt, var 15:e sekund och när appen öppnas igen.
- Varje händelse har ett **UUID**. Servern registrerar den bara en gång, även om den skickas flera gånger.
- Servern tål händelser i fel ordning: en tömning kl. 08:10 som synkas efter en från 08:40 skriver
  inte över den senare. Tidsstämplar långt fram i tiden (fel klocka) sätts till serverns tid.
- Inloggningstoken ligger i Keychain/Keystore. Om den går ut ligger kön kvar tills samma person
  loggar in igen. Utloggning raderar aldrig osynkade tömningar.

---

## 4. API (urval)

| Metod | Sökväg | Vem | Beskrivning |
|---|---|---|---|
| POST | `/api/auth/login` | alla | Inloggning → token (spärr efter 8 felförsök) |
| GET | `/api/me`, `/api/me/history` | personal | Egen profil och historik av tömda korgar |
| GET | `/api/areas` | personal | Leg med lista av korg-id och admins ordning (`bin_order`) |
| GET | `/api/areas/{id}/bins` | personal | Korgar i ett leg, i admins ordning (`sort_order`) |
| GET | `/api/areas/{id}/tasks` | personal | Ytor att städa i ett leg |
| POST/PATCH/DELETE | `/api/areas…` | admin | Hantera leg |
| PUT | `/api/areas/{id}/order` | admin | Bestäm tömningsordningen (tom lista tar bort den) |
| GET/POST/PATCH/DELETE | `/api/tasks…` | admin | Ytor: `plocka` eller `blasa`, namn, instruktion, polygon |
| GET | `/api/task-completions` | admin | Logg över utförda ytor |
| GET/POST/PATCH/DELETE | `/api/bins…` | admin (GET: alla) | Korgar (CRUD) |
| POST | `/api/bins/{id}/status` | personal | Rapportera fyllnadsgrad |
| POST | `/api/sync` | personal | Offline-kö: `empty`, `undo_empty`, `status`, `task_done`, `undo_task_done`, `issue_create`, `issue_close`, `area_day` |
| GET | `/api/areas/{id}/issues` | personal | Ärenden i ett leg (öppna, och avslutade senaste dygnet) |
| PUT | `/api/issues/{klient-id}/photos/{bild-id}` | personal | Ladda upp en bild (JPEG/PNG, högst 6 MB) |
| GET | `/api/issues/{id}/photos/{bild-id}` | personal | Visa en bild (kräver inloggning) |
| GET/POST/PATCH/DELETE | `/api/issues…` | admin | Alla ärenden, sorterade på nivå. Skapa, avsluta, öppna igen, ta bort |
| GET | `/api/emptyings?format=csv` | admin | Tömningslogg med filter, CSV-export |
| POST | `/api/route/optimize` | personal | Föreslagen ordning + geometri (max 10/min per person) |
| GET/POST/PATCH | `/api/staff…` | admin | Personal, ordinarie leg, roll |
| GET | `/api/health`, `/api/client-config` | alla | Drift och klientinställningar (kartserver, versionskrav) |

I API:t heter ett leg fortfarande `area` (så att äldre appar fungerar). En korg eller yta som har historik **arkiveras** i stället för att raderas, så att loggen finns kvar
som underlag för utfört arbete.

---

## 5. Säkerhet och drift

Inbyggt skydd:

- **Inloggning:** scrypt-hashade lösenord och token som går ut efter 16 h. Spärr efter 8
  felförsök per konto. Per IP-adress spärras det först efter 40 försök, så att en person som
  skriver fel inte låser ute kollegor bakom samma nät.
- **Behörighet:** admin-funktioner kontrolleras på servern. Byte av lösenord eller inaktivering
  loggar ut personen från alla enheter direkt.
- **Webb:** strikt Content-Security-Policy, skydd mot inbäddning i ramar (clickjacking), `nosniff`,
  och API-svar sparas aldrig i cache.
- **Kostnadsskydd:** bara admin kan välja ruttleverantör (Google kostar per anrop), och varje person
  får räkna högst 10 rutter per minut.
- **Loggens trovärdighet:** händelser äldre än 7 dygn avvisas, och loggen visar både när tömningen
  gjordes och när servern tog emot den. CSV-exporten skyddar mot formelinjektion i Excel.
- **Säkert som standard:** demodata och `/docs` är avstängda om de inte slås på.

Det här behöver du själv ordna:

- Kör backend bakom en omvänd proxy med HTTPS (t.ex. Caddy eller Nginx Proxy Manager) och sätt
  `FORWARDED_ALLOW_IPS` till proxyns IP.
- Sätt `JWT_SECRET`. Exponera inte OSRM:s port 5000 utanför servernätet.
- Admin-vyn är tänkt för internt nät eller VPN.
- **Säkerhetskopiera** data-volymen och testa att återställningen fungerar.
- **Personuppgifter:** loggen visar vem som tömde vad och när, och bilder i ärenden kan visa personer eller
  registreringsskyltar. Bestäm en gallringstid (`purge-log` raderar även avslutade ärenden med bilder) och
  stäm av med arbetsgivaren om GDPR och eventuell MBL-förhandling innan skarp drift.
- **Bilder i ärenden:** servern tar bara emot JPEG och PNG (högst 6 MB), öppnar och sparar om varje bild som
  JPEG (då försvinner GPS-position och annan metadata) och sparar den med ett slumpat namn i
  `DATA_DIR/issue_photos`. Bilderna visas bara för inloggade. Säkerhetskopiera den katalogen med databasen.
- SQLite räcker för ett leg eller en stadsdel. Byt till Postgres via `DATABASE_URL` om många
  ska skriva samtidigt. Migreringarna körs automatiskt vid start.

En komplett checklista finns i [TESTA.md](TESTA.md#10-checklista-före-skarp-drift).

## 6. Avgränsning: RFID-lås

Låsintegrationen är en **separat, senare fas**. Just nu finns bara fältet `lock_method` på varje
korg (standard `"nyckel"`). Det kan redigeras i admin-vyn och visas som text i appen. Det finns
inget låsgränssnitt, ingen hårdvarukoppling och ingen låslogik.
