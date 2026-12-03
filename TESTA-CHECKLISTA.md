# Checklista: det som måste testas för hand

Det här har **inte** gått att testa automatiskt eller i molnmiljön. Bocka av och skriv datum,
telefonmodell och vad som gick fel. Detaljerna står i TESTA.md (avsnitt inom parentes).

Förberedelse: starta backend med demodata (TESTA.md avsnitt 2) och ha admin-webben öppen på datorn.
Telefonen och datorn ska vara på samma nät. `192.168.1.50` nedan = datorns IP.

## A. Bygga och installera på Android

- [ ] `cd mobile && ./setup.sh --allow-http` går igenom (analys och tester gröna)
- [ ] `./bygg_apk.sh` bygger utan fel och skriver "OK: appikonen är Korgrundans logo"
      (första riktiga Gradle-bygget, skriv upp felmeddelandet om det stannar)
- [ ] Appens ikon (blå med vit korg och grön bock) och namnet **Korgrundan** syns bland apparna
- [ ] Appen startar i emulatorn och visar inloggningen med logon och versionsnumret 1.6.0
- [ ] Hela tabellen i TESTA.md avsnitt 5 (logga in, välj leg, admins ordning, ytor, TÖMD, KLAR, ÅNGRA, Lista,
      FULL syns i admin, menyn, största textstorlek, TalkBack)
- [ ] Bygg för riktig telefon: `./bygg_apk.sh http://192.168.1.50:8000` (bygg inte med bara
      `flutter build apk`: en gammal `android/` ger då Flutters ikon). Avinstallera en äldre Korgrundan och installera `build/app/outputs/flutter-apk/app-debug.apk`
- [ ] Platsfrågan visas första gången, och kartan visar din position
- [ ] Kartan laddar (kartrutor syns, inte grå yta)

## B. iPhone (kräver Mac med Xcode och ett Apple-utvecklarkonto)

- [ ] `./setup.sh --allow-http` på Macen, sedan `flutter run --dart-define=API_URL=http://192.168.1.50:8000`
- [ ] Bygget går igenom (CocoaPods, signering med ditt team i Xcode)
- [ ] iOS frågar om **lokalt nätverk** första gången: svara Tillåt, annars når appen inte servern
- [ ] Platsfrågan visas med den svenska texten
- [ ] Appens ikon och namnet **Korgrundan** syns på hemskärmen
- [ ] Samma tabell som TESTA.md avsnitt 5, med VoiceOver i stället för TalkBack
- [ ] "Visa vägen" öppnar Apple Kartor
- [ ] Inloggningen finns kvar efter att appen stängts (token i Keychain)
- [ ] Offline-testet i avsnitt C nedan, även på iPhone

## C. Offline med flygplansläge (TESTA.md avsnitt 6, det viktigaste testet)

- [ ] Välj leg med täckning
- [ ] Slå på flygplansläge
- [ ] Töm tre korgar, rapportera en som FULL, ångra en tömning, markera en yta som KLAR: gul remsa "Offline" och en siffra på molnikonen
- [ ] Stäng appen helt och öppna igen: allt är kvar, siffran också
- [ ] Slå av flygplansläge: siffran försvinner inom 30 s
- [ ] Admin → Tömningslogg: två tömningar med tiden du tryckte, den ångrade syns inte
- [ ] Korgen du ångrade visas som **otömd** i appen även efter synken

Nya fall efter rättningarna av synken (F1–F3):

- [ ] **Förlorat svar:** töm en korg och slå på flygplansläge direkt efteråt (inom en sekund).
      Tryck ÅNGRA. Slå av flygplansläge. Korgen ska vara otömd i appen och inte räknas i admin.
- [ ] **Appen dödas mitt i synken:** töm en korg, svep bort appen direkt, öppna den, ångra tömningen.
      Efter synk: korgen otömd, tömningen räknas inte i admin.
- [ ] **Klockan ställs om:** i flygplansläge, töm en korg, ställ telefonens klocka en timme bakåt,
      ångra, slå av flygplansläge. Korgen ska vara otömd och inte räknas. Ställ tillbaka klockan.
- [ ] **Utgången inloggning:** byt lösenord i admin medan appen är öppen, töm en korg, logga in igen: korgen synkas
- [ ] **Två telefoner i samma leg:** töm på den ena, den andra visar det inom 30 s
- [ ] **Utloggning med osynkade tömningar:** appen varnar, och kön skickas när samma person loggar in igen

## D. Låst serveradress (säkerhet)

- [ ] Installera först ett testbygge och ändra serveradressen under Serverinställning
- [ ] Installera sedan ett bygge med `--dart-define=ALLOW_SERVER_CHANGE=false` och rätt `API_URL` ovanpå
- [ ] Serverfältet syns inte, och inloggningen går mot adressen från bygget (kontrollera i serverns logg)

## E. Fälttest med handskar (TESTA.md avsnitt 9)

- [ ] Riktiga korgpositioner inlagda i leget som testas (demopositionerna är ungefärliga)
- [ ] En kollega som inte känner till leget tömmer alla korgar utan hjälp
- [ ] Med arbetshandskar: går TÖMD, ÅNGRA och FULL att träffa utan feltryck?
- [ ] I direkt solljus: går karta, nummer och status att läsa?
- [ ] I regn med blöt skärm, och med en hand
- [ ] I mörker med mörkt tema
- [ ] Anteckna: tid till första korg, tid för hela leget, antal ÅNGRA, var kollegan tvekade
- [ ] Batteri efter ett helt pass, och att appen klarar sträckor utan täckning (tunnel, källare)
