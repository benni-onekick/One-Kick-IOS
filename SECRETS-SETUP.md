# API-Keys & Backend-Proxy

Die App enthält **keine API-Keys mehr**. Alle Anfragen an API-Football und NewsData.io laufen über
**Firebase Cloud Functions** (`footballProxy`, `newsProxy`), die die Keys serverseitig als **Secrets**
halten. Vorteil: Keys können jederzeit rotiert werden, **ohne** dass eine bereits ausgelieferte App bricht.

## Architektur
```
App (mit Firebase-ID-Token)  →  footballProxy / newsProxy  →  api-sports.io / newsdata.io
                                  (Cloud Function, Key als Secret)
```
- Die App schickt das Firebase-ID-Token im `Authorization: Bearer …`-Header.
- Der Proxy prüft das Token (`admin.auth().verifyIdToken`), hängt den Key serverseitig an und leitet weiter.

## Einmaliges Setup (Benni)

### 1. Secrets setzen
```bash
cd "/Users/benni/Desktop/One Kick/functions"
firebase functions:secrets:set API_FOOTBALL_KEY     # neuen api-sports Key eingeben (4320c9b3…)
firebase functions:secrets:set NEWS_API_KEY         # NewsData.io Key eingeben (pub_…)
```

### 2. Functions deployen
```bash
npm run build
firebase deploy --only functions
```
Die URLs lauten danach:
`https://europe-west1-one-kick-ff24b.cloudfunctions.net/footballProxy` und `…/newsProxy`
(sind in `APIFootballService.swift` / `NewsService.swift` bereits hinterlegt).

### 3. WICHTIG: Reihenfolge
Functions **müssen deployt + Secrets gesetzt** sein, **bevor** das App-Update live geht — sonst ruft die
neue App einen Proxy ohne Key/Deploy. Also: erst Schritt 1+2, dann App-Update einreichen.

### 4. App-Update
In Xcode bauen (Simulator: Spiele + News laden über den Proxy), dann App-Update einreichen.
Da die aktuell ausgelieferte Version für alle Nutzer ohne Daten ist: bei Apple **Expedited App Review**
beantragen (App Store Connect → Kontakt/Anfrage), das verkürzt die Prüfung auf meist < 1 Tag.

## Key-Rotation (künftig — jetzt gefahrlos)
Neuen Key beim Anbieter erzeugen → `firebase functions:secrets:set …` mit neuem Wert → `firebase deploy
--only functions`. Kein App-Update nötig, keine ausgelieferte App bricht.

## Obsolet (kann entfernt werden)
`Secrets.xcconfig`, `Secrets.example.xcconfig` und die xcconfig-Verknüpfung in den Build-Konfigurationen
werden **nicht mehr gebraucht** (die App liest keine Keys mehr aus der Info.plist). Du kannst sie lassen
(harmlos, gitignored) oder entfernen: in Xcode Project → Info → Configurations die Verknüpfung auf „None"
setzen und die Dateien löschen.
