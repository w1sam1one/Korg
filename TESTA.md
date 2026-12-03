# Så testar du Korgrundan

Testa i den här ordningen. Varje steg bygger på det förra, och de första stegen tar bara några minuter.

| # | Vad | Tid | Hittar |
|---|---|---|---|
| 1 | Automatiska tester (backend) | 2 min | Logikfel, säkerhetsregler, migreringar |
| 2 | Starta servern lokalt med demodata | 5 min | – (förberedelse) |
| 3 | Röktest-skriptet | 1 min | Att allt hänger ihop mot en körande server |
| 4 | Admin-webben i webbläsaren | 10 min | Fel i admin-flödet |
| 5 | Appen i Android-emulatorn | 20 min | Kompileringsfel, gränssnitt |
| 6 | Appen på riktig telefon + offline | 20 min | Synk, kö, täckningsbortfall |
| 7 | Riktig OSRM på Proxmox | 30 min | Gatubaserade rutter |
| 8 | Säkerhetstester | 20 min | Behörighet, spärrar, nätverk |
| 9 | Fälttest med en kollega | ett pass | Användbarhet på riktigt |
| 10 | Checklista före skarp drift | – | Det man glömmer |

---

## 1. Automatiska tester (backend)

```bash
cd korgrundan/backend
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements-dev.txt
pytest -q          # 42 tester
ruff check .       # kodfel + säkerhetsregler (bandit)
```

Testerna täcker bland annat inloggning och spärrar, behörigheter (personal mot admin),
offline-synk (dubbletter, fel ordning, ångra, för gamla händelser), ruttberäkning (jämförs mot den
bästa möjliga lösningen på små exempel), OSRM- och Google-anrop mot simulerade servrar,
säkerhetsheaders, CSV-injektion, versionskrav, gallring och att databasmigreringarna stämmer med modellerna.

## 2. Starta servern lokalt med demodata

```bash
cd korgrundan/backend && source .venv/bin/activate
DEMO_SEED=1 DEMO_PASSWORD=demo12345 DOCS_ENABLED=1 ROUTE_PROVIDER=local \
  uvicorn app.main:app --reload --host 0.0.0.0 --port 8000
```

- Admin: <http://localhost:8000/admin/> (`admin` / `demo12345`)
- API-dokumentation: <http://localhost:8000/docs>. Logga in med `POST /api/auth/login`, kopiera
  `access_token`, tryck **Authorize** och klistra in den. Nu kan du prova alla anrop.
- Personal: `anna` (Centrum Nord), `bertil` (Centrum Syd), `cecilia` (Haga/Linné), alla med `demo12345`.

Ska en telefon på samma wifi nå din Fedora-dator? Öppna porten tillfälligt:

```bash
sudo firewall-cmd --add-port=8000/tcp      # försvinner vid omstart
ip -4 addr | grep inet                     # din IP, t.ex. 192.168.1.50
```

## 3. Röktest-skriptet

Kör det mot servern efter varje ny installation eller uppdatering, lokalt, på Proxmox och i
produktion. Det kräver bara Python 3.

```bash
python3 scripts/smoke_test.py --url http://localhost:8000 --user anna --password demo12345
```

Skriptet kontrollerar att servern svarar, säkerhetsheaders, att `/docs` är avstängd, att
inloggning krävs, att fel lösenord nekas, att personal stoppas från admin-funktioner, att synken
tar emot en tömning (och ignorerar en dubblett), att ångra fungerar och att ruttberäkningen når OSRM.
Det avslutas med felkod om något misslyckas. Använd `--read-only` mot produktion om inga
testtömningar ska skapas.

## 4. Admin-webben

Gå igenom listan och bocka av:

- [ ] Logga in som `anna` → nekas ("saknar admin-behörighet"). Logga in som `admin` → fungerar.
- [ ] Fliken **Karta**: klicka i kartan utan att ha valt något → ingenting händer.
- [ ] **+ Korg** → remsan överst säger "klicka i kartan där korgen står" → klicka → skriv namn → **Spara korg**.
      Korgen syns i listan och på kartan. **Avbryt** (eller Esc) stänger utan att spara.
- [ ] Välj en korg och **dra den** på kartan → koordinaterna ändras → Spara.
- [ ] Byt leg på en korg → filtret på det gamla leget visar en korg mindre.
- [ ] Ta bort en ny korg → raderas. Ta bort en korg som har tömts → *arkiveras* (historiken finns kvar).
- [ ] Leg: skapa, byt namn, ta bort (korgarna blir "utan leg").
- [ ] **+ Blås till sopmaskin** → klicka 4 hörn i kartan → skriv namn → **Spara yta**. Ytan syns med streckad
      kant och i listan **Ytor**. **+ Plocka skräp** ger heldragen kant. Klicka på en yta → dra ett hörn → spara.
      Ta bort en yta utan historik → raderas. Förklaringen i kartans hörn visar korg, plocka och blås.
- [ ] Fliken **Ordning** → välj Centrum Nord → flytta korgar med ▲ ▼ → **Spara ordning**. Numren på
      kartan följer. Fliken **Leg** visar "Ordning satt: Ja".
- [ ] Personal: skapa en person med ordinarie leg. Byt lösenord på `anna` → hennes app loggas ut.
- [ ] Logg: filtrera på leg/person/datum → **Exportera CSV** → öppna i LibreOffice/Excel.
      Å, ä och ö ska visas rätt.
- [ ] **Ärenden:** fliken Karta → **+ Ärende till personalen** → klicka i kartan → välj **Hög** → skriv en
      beskrivning. Raden "Går till: …" visar vem som valt leget i appen idag → **Skicka ärende**.
- [ ] Fliken **Ärenden** (räknare i fliken, röd när något är högt): listan står hög → låg. Klicka på ett ärende →
      bilderna visas (klicka för större) → **Avsluta** med kommentar → ärendet hamnar under *Avslutade*. **Öppna
      igen** och **Ta bort** fungerar. Ett nytt ärende från appen syns inom 30 s med ett meddelande.
- [ ] Gör fönstret smalt (mobilbredd) → sidan ska fortfarande gå att använda.

## 5. Appen i Android-emulatorn

Kräver Flutter 3.44 eller senare (`flutter --version`) och en emulator i Android Studio.

```bash
cd korgrundan/mobile
./setup.sh --allow-http          # skapar android/ios, kör analys + tester
flutter run --dart-define=API_URL=http://10.0.2.2:8000
./bygg_apk.sh                    # test-APK med appikonen (kör även efter git pull)
```

> `flutter analyze` och `flutter test` ska vara gröna innan du går vidare. Själva APK-bygget
> (Gradle och pluginernas Android-kod) är inte provat ännu, så räkna med att något kan behöva
> rättas första gången. Bocka av det du testar i **TESTA-CHECKLISTA.md**.

Sätt emulatorns position: **⋯ (Extended controls) → Location →** sök "Brunnsparken Göteborg" → *Set location*.

| Gör | Förväntat |
|---|---|
| Appens ikon på hemskärmen | Blå ikon med vit korg och grön bock, och namnet **Korgrundan** |
| Inloggningsskärmen | Logon, namnet Korgrundan och versionsnumret (1.5.0) längst ner |
| Efter inloggningen (Android 13+) | Telefonen frågar om appen får visa notiser → Tillåt |
| Logga in som `anna` | "Välj leg för idag", **Centrum Nord** överst |
| Välj **Centrum Syd** (vikariat) | Bara Centrum Syds korgar på kartan. Under appfältet en förloppsrad och texten "0 av … tömda" |
| Meny → Byt leg | Leget du har valt har brickan **VALT NU** |
| Admin sparar en ordning för leget (avsnitt 4) och appen dras nedåt i listan | Nummer på korgarna i admins ordning och kortet **NÄSTA** längst ner med en bred **TÖMD**-knapp. Med platstjänster på står avståndet ("ca 120 m") i kortet. Ingen knapp *Optimera rutt* |
| Leg utan ordning | Korgarna i namnordning, kortet säger "Tryck på en korg för att tömma den" |
| Ytorna på kartan | Fyrkantig symbol mitt i ytan, heldragen kant = plocka, streckad = blås |
| **TÖMD** på NÄSTA-kortet | Korgen blir grå med bock, förloppsraden växer, och **ÅNGRA** visas i 6 s |
| Tryck **ÅNGRA** | Korgen blir otömd igen |
| Fliken **Lista** | Överst "x korgar kvar". Nästa korg är ett inramat kort med bred **TÖMD**-knapp, övriga i admins ordning med stora bock-knappar. Tömda korgar under rubriken **Tömda** utan knapp (tryck på raden för att ångra). Sist **Ytor att städa** |
| **KLAR** på en yta → **ÅNGRA** | Ytan blir grå med bock, sedan inte klar igen. Admin → Logg visar bara den som inte ångrats |
| Tryck på en korg → **FULL** | I admin-webben blir korgen röd |
| Meny → Byt leg / Starta ny runda / Min historik / Mörkt tema | Varje rad har en symbol som syns. Fungerar och går tillbaka rätt |
| Mörkt tema: gå igenom karta, lista och en korg | Svart bakgrund, vit text, inget som är svårt att läsa |
| Telefonens textstorlek på max | Inget text- eller knappfel i layouten. TÖMD-knappen ligger under korgens namn |
| Slå på TalkBack | Markörerna läses upp ("Nästa, nummer 1, Brunnsparken, full") |
| Fliken **Ärenden** → **NYTT ÄRENDE** | Tre stora knappar LÅG/MEDEL/HÖG, TA BILD (kameran öppnas, emulatorns kamera räcker), beskrivning och en liten karta med en prick. SKICKA går inte att trycka förrän en nivå är vald |
| Skicka ärendet | Det syns i listan och som en romb på kartan. I admin-webben inom 30 s, med bilden |
| Admin skickar ett ärende till leget (avsnitt 4) | Inom 30 s: notis "Nytt ärende (hög)" och siffra på fliken Ärenden. Tryck på notisen → fliken Ärenden öppnas |
| Stäng appen helt, admin skickar ett ärende, vänta upp till 15–20 min | Notisen kommer ändå (Android, kräver nät). Den kan dröja om telefonen sparar batteri |
| Ett ärende → **AVSLUTAT** → ta bild, skriv kommentar → **MARKERA SOM AVSLUTAT** | Ärendet hamnar under *Avslutade idag*. Admin ser bild och kommentar |

## 6. Riktig telefon + offline-test

```bash
flutter run --dart-define=API_URL=http://192.168.1.50:8000     # din dators IP
```

**Offline-testet (det viktigaste testet av appen):**

1. Välj leg medan du har täckning.
2. Slå på **flygplansläge**.
3. Töm tre korgar, rapportera en som **FULL**, ångra en tömning och markera en yta som **KLAR**.
   Skapa ett ärende **med bild** och avsluta ett annat. Båda visar **EJ SKICKAT**.
   → Gul remsa "Offline", och molnikonen visar en siffra (köade händelser).
4. **Stäng appen helt** (svep bort den) och öppna den igen → allt är kvar, siffran också.
5. Slå av flygplansläge → inom 30 s försvinner siffran.
6. Admin → Tömningslogg: tömningarna har tiden då du *tryckte*, och "Mottagen av servern" är senare.
   Den ångrade tömningen syns inte. Admin → Ärenden: det nya ärendet med bild och det avslutade ärendet.

**Fler fall att prova:**

- **Utgången inloggning:** byt lösenord på personen i admin medan appen är öppen → röd remsa
  "Inloggningen har gått ut". Töm en korg (den köas) → logga in igen → korgen synkas.
- **Två telefoner i samma leg** (extrapersonal): töm på den ena. Den andra visar det inom 30 s.
- **Utloggning med osynkade tömningar:** appen varnar. Logga in igen som samma person → kön skickas.

## 7. Riktig OSRM på Proxmox

Följ README avsnitt 2 och testa sedan:

```bash
curl "http://<osrm-ip>:5000/route/v1/foot/11.9686,57.7070;11.9796,57.6969?overview=false"
# ska innehålla "code":"Ok"
```

Sätt `ROUTE_PROVIDER=osrm` och `OSRM_URL` i backendens `.env`, starta om och kör röktestet. Det ska
nu stå **PASS Ruttoptimering – osrm**. I appen följer linjen gatorna (heldragen).
Stoppa OSRM (`docker compose stop`) → appen visar en prickad linje och en remsa om reservberäkning.
Starta OSRM igen.

## 8. Säkerhetstester

```bash
sudo dnf install jq nmap        # om de saknas
URL=http://localhost:8000
TOKEN=$(curl -s -X POST $URL/api/auth/login -H 'Content-Type: application/json' \
  -d '{"username":"anna","password":"demo12345"}' | jq -r .access_token)
```

| Test | Kommando | Förväntat |
|---|---|---|
| Säkerhetsheaders | `curl -sI $URL/admin/ \| grep -iE "content-security\|x-frame\|nosniff"` | Tre rader |
| Personal ≠ admin | `curl -s -o /dev/null -w "%{http_code}\n" -H "Authorization: Bearer $TOKEN" $URL/api/staff` | `403` |
| Ingen token | `curl -s -o /dev/null -w "%{http_code}\n" $URL/api/areas` | `401` |
| Lösenordsgissning | `for i in $(seq 9); do curl -s -o /dev/null -w "%{http_code} " -X POST $URL/api/auth/login -H 'Content-Type: application/json' -d '{"username":"bertil","password":"fel"}'; done` | Åtta `401`, sedan `429` |
| Kollega ej utelåst | Logga in som `cecilia` direkt efteråt | Fungerar (samma IP spärras inte för andra) |
| Bakåtdatering | se nedan | `"permanent": true`, "äldre än 7 dygn" |
| CSV-injektion | Döp en korg till `=1+1`, töm den, exportera CSV, öppna | Visas som text, inte `2` |
| Gammal app | Starta med `MIN_APP_VERSION=1.2.0`, kör `curl -s -H 'X-App-Version: 1.1.0' $URL/api/health` | `426` + "Uppdatera" |

```bash
OLD=$(date -u -d '8 days ago' +%Y-%m-%dT%H:%M:%SZ)
curl -s -X POST $URL/api/sync -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d "{\"ops\":[{\"id\":\"test-old-0001\",\"type\":\"empty\",\"bin_id\":1,\"at\":\"$OLD\"}]}" | jq
```

**Nätverk (på Proxmox/UniFi):**

```bash
nmap -p 5000,8000,443 <server-ip>     # kör från en annan dator, t.ex. på gäst-VLAN
```

- OSRM (5000) ska **inte** gå att nå utifrån, bara från backend. Lås med en brandväggsregel i UniFi
  eller med Proxmox-brandväggen.
- Backend (8000) ska bara nås via den omvända proxyn (443 med TLS).

**Valfritt:** en automatisk sårbarhetsskanning av admin-webben med OWASP ZAP:

```bash
docker run --rm -t ghcr.io/zaproxy/zaproxy:stable zap-baseline.py -t https://korgrundan.example.se/admin/
```

**Skarpt app-bygge (serveradressen låst och bara HTTPS):**

```bash
flutter build apk --release \
  --dart-define=API_URL=https://korgrundan.example.se \
  --dart-define=ALLOW_SERVER_CHANGE=false
```

Kontrollera att inloggningsskärmen **inte** har någon "Serverinställning".

## 9. Fälttest med en kollega (användbarhet)

Det här testet säger mest om appen fungerar på riktigt. Ta en kollega som **inte känner till**
leget, och se till att korgarnas positioner är riktiga först (demopositionerna är ungefärliga).

**Uppgift att ge kollegan:** "Du vikarierar i Haga/Linné idag. Töm alla korgar." Hjälp inte till.
Observera och anteckna:

- Tid till första tömda korg, och tid för hela leget.
- Hittade de varje korg? Var stod de och letade?
- Antal feltryck (hur ofta ÅNGRA användes).
- Frågor de ställde, ställen där de tvekade.

Testa under verkliga förhållanden: **med arbetshandskar**, i **direkt solljus**, i **regn** (blöt
skärm), med **en hand** och tidig morgon i **mörker** (mörkt tema).

Fråga efteråt: *Vad var svårast? Vad saknades? Skulle du vilja använda den här appen?*
Gör en lista av svaren och prioritera.

## 10. Checklista före skarp drift

- [ ] `DEMO_SEED=0` och `DOCS_ENABLED=0` i `.env`
- [ ] `JWT_SECRET` satt till ett långt slumpvärde
- [ ] Demokontona borttagna (inaktiverade), riktiga konton med egna lösenord
- [ ] HTTPS via omvänd proxy, `FORWARDED_ALLOW_IPS` satt till proxyns IP
- [ ] OSRM-porten bara nåbar från backend (kontrollerat med `nmap`)
- [ ] Appen byggd med `ALLOW_SERVER_CHANGE=false` och en `https://`-adress
- [ ] **Säkerhetskopiering** av data-volymen, och **återställningen testad**:
      `sqlite3 korgrundan.db ".backup 'backup-$(date +%F).db'"`
- [ ] Röktestet grönt mot produktionsadressen
- [ ] Gallring bestämd och schemalagd, t.ex. varje månad:
      `python -m app.cli purge-log --older-than-days 365`
- [ ] **Prata med samordnaren/IT om personuppgifter:** loggen visar vem som tömde vad och när.
      Det är personuppgifter om anställda (GDPR), och ett system som kan användas för att följa
      upp anställdas arbete kan kräva information till eller förhandling med facket (MBL)
      innan det börjar användas.
