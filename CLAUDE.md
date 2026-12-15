# ONE Kick – Projektwissen für Claude

iOS-Fußball-Tippspiel (SwiftUI) mit Firebase-Backend. Privates Projekt von Benni, Repo `benni-onekick/One-Kick-IOS` (privat, nie OMR).

## Arbeitsweise (verbindlich)
- Antworten auf Deutsch, Benni duzen. Jede Antwort endet mit **„Offene Tasks"** (Für dich / Für mich).
- **Nie selbst bauen** (`xcodebuild` tabu). Benni baut mit ⌘R und testet auf dem iPhone.
- Deploy und `git push` macht Benni per `!`-Befehl. Ich committe (Ende: `Co-Authored-By`-Zeile), pushe nicht.
- Secrets nie lesen/ausgeben (`.env`, `.p8`, API-Keys). API-Football-Key nur per Skript in eine Variable:
  `AKEY=$(gcloud secrets versions access latest --secret=API_FOOTBALL_KEY --project one-kick-ff24b)`.
- Ausgewertete Screenshots/Aufnahmen danach in den Papierkorb (`mv … ~/.Trash/`).
- Keine Features ohne Auftrag; bei Designfragen: nur das, was Benni will (kein Layout-Umbau ohne Ansage). Keine Logos (Lizenzen).
- Versionstexte für den App Store ohne Symbole.

## Aufbau
- `One Kick/` App-Target (Swift, `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`), Xcode-„synchronized folders".
- `OneKickWidget/` Widget-Extension (iOS 17, App Group `group.com.Benni.One-Kick`). `LiveMatchActivity.swift` liegt im App-Ordner
  und ist per Membership-Ausnahme auch im Widget-Target. Snapshot App→Widget: `WidgetSnapshot.swift` / `OneKickWidget/WidgetData.swift`
  (Strukturen müssen identisch bleiben; neue Felder **optional**, sonst scheitert das Dekodieren alter Snapshots).
- `TipNotificationExtension/` Benachrichtigung mit Tipp-Chips.
- `One KickTests/` Swift Testing (`BonusScoringTests`), Benni startet mit ⌘U.
- `functions/index.ts` Cloud Functions (TypeScript, firebase-functions 7.4 / firebase-admin **13** – v14 entfernt `admin.firestore()` usw.).
  Nach Änderungen: `cd functions && npx tsc`.
- `firestore.rules`, `firestore.indexes.json` (collectionGroup-Index `bets.kickoff`).
- Texte in 7 Sprachen: `One Kick/{de,en,fr,it,es,da,nl}.lproj/Localizable.strings` (danach `plutil -lint`).
- Versionen in `project.pbxproj` (`MARKETING_VERSION` / `CURRENT_PROJECT_VERSION`, App + beide Extensions).

## Firebase / Server
- Projekt `one-kick-ff24b`, Region `europe-west1`. Deploy: `firebase deploy --only functions` (bzw. `firestore:rules`, `firestore:indexes`).
- Scheduler-Jobs liegen in **us-central1**: `gcloud scheduler jobs run firebase-schedule-<name>-europe-west1 --location us-central1`.
- Firestore per REST: Token `gcloud auth print-access-token` + Header `x-goog-user-project: one-kick-ff24b`; in zsh `${var}` statt `$var:` (sonst Modifier).
- **Regeln nah an der Komplexitätsgrenze** – vor jedem Deploy testen (`POST https://firebaserules.googleapis.com/v1/projects/one-kick-ff24b:test`).
- `footballProxy` (Gen2, Cache) und `newsProxy`: App Check scharf (`ENFORCE_APP_CHECK = true`).
- Wichtige Jobs: `recomputeCommunityScores` (30 Min., Wertung + Abzeichen `communities/{cid}/badges/current` + Pushes überholt/Spieltag),
  `recomputeBonusCorrectAnswers` (stündlich nach beendeten Spielen), `updateLiveActivities` (1 Min., inkl. Auto-Start per Push-to-Start),
  `publishLiveScores` (5 Min., `liveScores/current`, öffentlich).
- Update-Hinweis: `config/app` (`latestBuild`, `latestVersion`, `minBuild`).

## Pushes (seit 1.22 funktionsfähig)
Voraussetzungen: Capability Push + Background Mode remote-notification, APNs-Key in Firebase (Team `FCGG86Y2QQ`),
`registerForRemoteNotifications` im AppDelegate. Die App schreibt `fcmToken`, `liveActivityStartToken`, `language` per
`LiveActivityManager.syncUserFields()` nach `users/{uid}`. Bei Problemen zuerst diese Felder prüfen.

## Fachliche Regeln
- Tipp-Punkte: Heim-/Auswärtstore je 1, Tordifferenz 2, Tendenz 3 (max. 7).
- Bonus: Einzelkategorien 30/20/10 (geteilte Plätze zählen für alle), Sieger 50, Finalisten/Halbfinalisten 20 je Team,
  Endtabelle 20 − 2 je Platz Abweichung, Gruppen 10/5. **Nicht rückwirkend**: alte Auswertungen (`legacySeason`) behalten alte Regeln.
- Abzeichen: Spieltagssieger je Liga (letzter komplett beendeter Spieltag), Doppelsieger, Wochensieger (Mo–So), Tabellenführer; Gleichstand → alle, 0 Punkte → keiner.
- „Nur von allen getippte Spiele" (`onlyFullyTipped`, Admin-Schalter): ein Spiel fällt für alle raus, wenn ein Mitglied fehlt,
  das beim Anpfiff Mitglied war und im Wettbewerb bis dahin schon getippt hatte. Variante streng (`fullyTippedStrict`): alle aktuellen Mitglieder. Server: `scoreOneCommunity` (+ `_meta.excludedFixtureIds`,
  `firstTipMs`), App: `scoringExclusions` im CommunityPunkteViewModel (gleiche Regel für laufende Spiele).
- Widgets: offene Tipps = aktueller Spieltag je Wettbewerb (Runde des nächsten anstehenden Spiels) und nur Anstoß in den nächsten 7 Tagen.
- Liga-IDs (API-Football): vollständige Liste in `COMMUNITY_LEAGUE_ID` (functions/index.ts). Wichtig: BL 78, CL 2, PL 39, WM 1,
  EM 4 (Saison 2028), Frauen-WM 8 (2027), Frauen-EM 743, Frauen-CL 525, Frauen-BL 82 (nicht 6/1191 – das sind Afrika-Cup/Europa Cup).
  Saison je Liga: `seasonFor()`; „Relegation" 9999 ist virtuell.

## Wertungszeiträume
- `scoringStartAt` = Beginn der aktuellen Wertung; `archivedPeriods` = frühere Zeiträume (für alle Mitglieder abrufbar, berechnet in `loadArchive` aus Tipps + Bonus).
- Neustart: jährlich automatisch (Standard 1.8., `autoResetMonth/Day`, aus mit `autoResetEnabled = false`) oder einmalig (`plannedResetAt`) über den Job `applyScoringResets` (täglich 00:10). Erster automatischer Neustart für Bestandscommunities: 1.8.2027.
- „Zusammenführen" (`mergeLastPeriod`) macht den letzten Neustart rückgängig; `lastAutoResetAt` verhindert erneutes Auslösen.
- Bonus zählt nur im Zeitraum, in dem der Wettbewerb endete (`bonusCounts`).

## Wettbewerbe-Bereich (seit 14.12.2026, bleibt dauerhaft)
- Menü-Knopf (drei Striche) im Kopf der Startseite → `View/Competitions/` (Spiele, Tabelle mit Formkurve, Statistiken, Elf des Spieltags, Historie, Jetzt tippen, Tipp-Trend).
- Bestenlisten direkt über den Proxy (`/players/top*`); Spielerstatistiken, Elf des Spieltags, Historie vorberechnet vom Job `publishLeagueInsights` (täglich 05:00, nur von Communities genutzte Ligen) → `leagueStats`, `teamOfMatchday`, `leagueHistory`. Manuell: onCall `runLeagueInsights`.
- Beschluss 15.12.2026: bleibt, wird bei Bedarf nachgebessert, kein Rückbau mehr. (Alter Tag `vor-wettbewerbe` nur noch historisch.)

## Geplant
- Saisonwechsel jeden 1.8. mit Archiv (muss vor 1.8.2027 live sein).
- Gruppenphase-Bonustipps für EM, Frauen-WM, Frauen-EM (bisher nur WM).
