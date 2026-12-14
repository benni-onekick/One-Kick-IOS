//
//  CommunityPunkteViewModel.swift
//  One Kick
//
//  ViewModel für Leaderboard, Spielwoche und Bonus-Tab.
//

import SwiftUI
import Combine
import FirebaseFirestore
import FirebaseAuth

// MARK: - ViewModel

@MainActor
class CommunityPunkteViewModel: ObservableObject {
    @Published var totalLeaderboard:    [UserPointsEntry]  = []
    @Published var liveLeagues:         Set<String>        = []
    @Published var isLoading           = false

    // Spielwoche-Tab
    @Published var spielwocheLeaderboard: [UserPointsEntry]    = []
    @Published var currentWeekLabel:      String               = ""
    @Published var weekMatchesByLeague:   [String: [MatchData]] = [:]

    // Gesamt-Tab
    @Published var isLoadingGesamt     = false
    // true, wenn der Gesamt-Score (noch) nicht EXAKT berechenbar ist (Server-Meta fehlt) → Ladeanzeige
    // statt einer möglicherweise falschen Zahl (kein Dip / keine Doppelzählung anzeigen).
    @Published var gesamtScoreUnavailable = false

    // Bonus-Tab
    @Published var bonusEntries:        [UserBonusEntry]   = []
    @Published var bonusLockedLeagues:  Set<String>        = []
    @Published var isLoadingBonus      = false
    // bonusCorrectAnswers: leagueName → { category → correctAnswer }
    @Published var bonusCorrectAnswers: [String: [String: String]] = [:]
    /// Zwischenstand „wenn jetzt Schluss wäre" je Wettbewerb → nur Vorschau im Bonus-Reiter.
    @Published var bonusProvisionalAnswers: [String: [String: String]] = [:]
    /// Plätze 1–3 je Wettbewerb und Kategorie („1:A;2:B;3:C") – endgültig bzw. Zwischenstand.
    @Published var bonusCorrectPodium: [String: [String: String]] = [:]
    @Published var bonusProvisionalPodium: [String: [String: String]] = [:]
    /// Wettbewerbe, die vor der Regeländerung ausgewertet wurden → alte Punktwerte (nicht rückwirkend).
    @Published var bonusLegacyLeagues: Set<String> = []

    private let db  = Firestore.firestore()
    private let api = APIFootballService()
    let community: CommunityModel

    // Cache für Wochen-Navigation ohne erneutes Bets-Laden
    private var cachedBetsByUser:             [String: [CommunityBet]] = [:]
    private var cachedLeagueIdToDisplayName:  [Int: String]            = [:]
    private var cachedMemberNames:            [String: String]         = [:]
    private var cachedMemberPhotos:           [String: String?]        = [:]

    // Gespeicherte Wochengrenzen – loadGesamtData aktualisiert damit die Spielwoche
    private var storedWeekFrom = ""
    private var storedWeekTo   = ""

    // Verhindert Race Conditions: kein zweiter loadGesamtData startet während einer läuft
    private var gesamtTask: Task<Void, Never>?

    // Drosselung des On-Demand-Server-Recompute (max. 1× / 30s je Community)
    private var lastServerRecompute: Date?

    @Published var isLoadingSpielwoche = false
    var weekOffsetForRefresh = 0   // Wird vom View gesetzt; verhindert Auto-Refresh bei vergangenen Wochen

    // Kickoff-Heuristik: true wenn Live-Badges sichtbar sein könnten (auch ohne expliziten Live-Status)
    var hasPotentiallyLive: Bool {
        if !liveLeagues.isEmpty { return true }
        let now = Date()
        let isoFmt = ISO8601DateFormatter()
        return weekMatchesByLeague.values.flatMap { $0 }.contains { match in
            if ["1H","2H","HT","ET","P","LIVE"].contains(match.fixture.status.short) { return true }
            guard let kickoff = isoFmt.date(from: match.fixture.date) else { return false }
            let elapsed = now.timeIntervalSince(kickoff) / 60
            return elapsed > -5 && elapsed < 120
        }
    }

    // Zeitpunkt, an dem zuletzt ein (potentiell) laufendes Spiel gesehen wurde.
    private(set) var lastLiveSeen: Date = .distantPast

    /// Für den Auto-Refresh-Loop: true, solange weiter aktualisiert werden soll.
    /// Läuft nach dem letzten Live-Spiel noch 5 Minuten weiter, damit frisch
    /// beendete Spiele ihre Endpunkte/Punkte ziehen, bevor der Loop stoppt.
    func liveRefreshTick() -> Bool {
        if hasPotentiallyLive {
            lastLiveSeen = Date()
            return true
        }
        return Date().timeIntervalSince(lastLiveSeen) < 300
    }

    init(community: CommunityModel) {
        self.community = community
    }

    // MARK: Bonus-Daten laden

    nonisolated private func isPlayoffRoundName(_ round: String) -> Bool {
        let intra = ["championship round", "relegation round", "championship group", "relegation group"]
        if intra.contains(where: { round.lowercased().contains($0) }) { return false }
        let kw = ["relegation", "playoff", "play-off", "barrage",
                  "qualification", "qualifying", "promotion", "playout", "maintien"]
        // "final" entfernt: Finale-Runden sind reguläre Saisonspiele, keine Playoffs
        return kw.contains { round.lowercased().contains($0) }
    }

    func loadBonusData() async {
        guard let communityId = community.id else { return }
        isLoadingBonus = true

        // Gedrosselt (4er-Sliding-Window) statt „alle parallel" + gecachtes hasSeasonStarted →
        // kein Rate-Limit-Sturm mehr, stabile Sperren (kein Flackern).
        var locked = Set<String>()
        let leagueNames = Array(community.activeLeagues)
        await withTaskGroup(of: (String, Bool).self) { group in
            var it = leagueNames.makeIterator()
            for _ in 0..<min(4, leagueNames.count) {
                if let name = it.next() {
                    let lid = LeagueMapper.getID(for: name)
                    let max = LeagueMapper.getMaxMatchday(for: name)
                    group.addTask { (name, await self.api.bonusLockedCached(leagueID: lid, maxMatchday: max)) }
                }
            }
            for await (name, isLocked) in group {
                if isLocked { locked.insert(name) }
                if let next = it.next() {
                    let lid = LeagueMapper.getID(for: next)
                    let max = LeagueMapper.getMaxMatchday(for: next)
                    group.addTask { (next, await self.api.bonusLockedCached(leagueID: lid, maxMatchday: max)) }
                }
            }
        }
        bonusLockedLeagues = locked

        // Zwischenstand je Wettbewerb (global) – nur Vorschau, fließt nicht in die Punkte.
        var provisional: [String: [String: String]] = [:]
        var provisionalPodium: [String: [String: String]] = [:]
        await withTaskGroup(of: (String, [String: String]?, [String: String]?).self) { group in
            for name in leagueNames where LeagueMapper.getID(for: name) != 9999 {
                group.addTask {
                    let data = (try? await self.db.collection("bonusProvisional").document(name).getDocument())?.data()
                    return (name, data?["answers"] as? [String: String], data?["podium"] as? [String: String])
                }
            }
            for await (name, answers, podium) in group {
                if let answers { provisional[name] = answers }
                if let podium { provisionalPodium[name] = podium }
            }
        }
        bonusProvisionalAnswers = provisional
        bonusProvisionalPodium = provisionalPodium

        async let betsSnap    = db.collection("communities").document(communityId)
            .collection("bonusBets").getDocuments()
        async let resultsSnap = db.collection("communities").document(communityId)
            .collection("bonusCorrectAnswers").getDocuments()
        let (bets, results) = (try? await betsSnap, try? await resultsSnap)

        if let snap = bets {
            // Echte Anzeigenamen aus users/{uid} (statt UID).
            let names: [String: String] = cachedMemberNames.isEmpty
                ? await loadMemberDisplayNames().names
                : cachedMemberNames
            // Antworten je Mitglied aus den vorhandenen bonusBets-Docs.
            var answersByUid: [String: [String: String]] = [:]
            for doc in snap.documents {
                if let a = doc.data()["answers"] as? [String: String] { answersByUid[doc.documentID] = a }
            }
            // ALLE Mitglieder anzeigen (auch ohne Bonus-Tipp → leere Antworten → "–").
            bonusEntries = community.memberIds.map { uid in
                UserBonusEntry(id: uid,
                               displayName: names[uid] ?? String(uid.prefix(8)),
                               answers: answersByUid[uid] ?? [:])
            }.sorted { $0.displayName.localizedCompare($1.displayName) == .orderedAscending }
        }

        if let snap = results {
            var correct: [String: [String: String]] = [:]
            var podium: [String: [String: String]] = [:]
            var legacy = Set<String>()
            for doc in snap.documents {
                let data = doc.data()
                guard let answers = data["answers"] as? [String: String] else { continue }
                correct[doc.documentID] = answers
                if let p = data["podium"] as? [String: String] { podium[doc.documentID] = p }
                // Ohne `season` = Auswertung vor der Regeländerung → alte Punktwerte.
                if data["season"] == nil { legacy.insert(doc.documentID) }
            }
            bonusCorrectAnswers = correct
            bonusCorrectPodium = podium
            bonusLegacyLeagues = legacy
            var seasons: [String: Int] = [:]
            for doc in snap.documents {
                let raw = doc.data()["season"] ?? doc.data()["legacySeason"]
                if let n = (raw as? NSNumber)?.intValue ?? (raw as? String).flatMap({ Int($0) }) {
                    seasons[doc.documentID] = n
                }
            }
            bonusSeasonByLeague = seasons
            // Server-autoritativ: Ligen mit abgeleiteten Antworten sind beendet → Auswertungs-Ansicht
            // (BonusAnswerCard) statt editierbarer Karte, unabhängig vom client-lokalen Lock/Cold-Start.
            bonusLockedLeagues.formUnion(correct.filter { !$0.value.isEmpty }.keys)
        }

        isLoadingBonus = false
    }

    // MARK: Ligen-Rankings

    func leagueRanking(for leagueName: String) -> [UserPointsEntry] {
        totalLeaderboard.map { entry in
            if let lp = entry.leagueBreakdown.first(where: { $0.leagueName == leagueName }) {
                return UserPointsEntry(id: entry.id, displayName: entry.displayName,
                                       points: lp.points, leagueBreakdown: [lp],
                                       photoBase64: entry.photoBase64)
            }
            return UserPointsEntry(id: entry.id, displayName: entry.displayName,
                                   points: 0, leagueBreakdown: [],
                                   photoBase64: entry.photoBase64)
        }.sorted { $0.points > $1.points }
    }

    func leagueLeader(for leagueName: String) -> (name: String, points: Int)? {
        leagueRanking(for: leagueName).first.map { ($0.displayName, $0.points) }
    }

    // MARK: Load

    func loadData() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        guard let communityId = community.id else { return }

        // Abzeichen (Spieltags-/Wochensieger) nebenher laden.
        Task { await CommunityBadgeStore.shared.load(communityId: communityId) }

        // Member-Namen + Fotos + Bets parallel laden
        async let memberDataTask = loadMemberDisplayNames()
        async let allBetsTask    = loadAllBets(communityId: communityId)
        async let metaTask: Void = loadScoringMeta(cid: communityId)
        let (memberData, allBets, _) = await (memberDataTask, allBetsTask, metaTask)
        let memberNames  = memberData.names
        let memberPhotos = memberData.photos

        var leagueIdToDisplayName: [Int: String] = [:]
        for name in community.activeLeagues {
            leagueIdToDisplayName[LeagueMapper.getID(for: name)] = name
        }

        var betsByUser: [String: [CommunityBet]] = [:]
        for bet in allBets { betsByUser[bet.userId, default: []].append(bet) }

        cachedBetsByUser            = betsByUser
        cachedLeagueIdToDisplayName = leagueIdToDisplayName
        cachedMemberNames           = memberNames
        cachedMemberPhotos          = memberPhotos

        // Lokale Datumsformatierung: verhindert UTC-Verschiebung (Mo 00:00 CET → So 22:00 UTC → "Sonntag")
        let localDateFmt = DateFormatter()
        localDateFmt.dateFormat = "yyyy-MM-dd"

        let isoCalendar = Calendar(identifier: .iso8601)
        var weekFromStr = localDateFmt.string(from: Date())
        var weekToStr   = localDateFmt.string(from: Date())
        if let interval = isoCalendar.dateInterval(of: .weekOfYear, for: Date()) {
            weekFromStr = localDateFmt.string(from: interval.start)
            let sunday = interval.start.addingTimeInterval(7 * 86400 - 1)
            weekToStr  = localDateFmt.string(from: sunday)
            let df = DateFormatter()
            df.locale = Locale(identifier: "de_DE")
            df.dateFormat = "d. MMM"
            currentWeekLabel = "\(df.string(from: interval.start)) – \(df.string(from: sunday))"
        }

        storedWeekFrom = weekFromStr
        storedWeekTo   = weekToStr

        // Phase "vollständig" (sequenziell, rate-limit-sicher) als parallelen Task starten
        let weekMatchesTask = Task<[MatchData], Never> {
            var wm: [MatchData] = []
            for leagueName in self.community.activeLeagues {
                let lid = LeagueMapper.getID(for: leagueName)
                wm += await self.api.fetchMatchesByDateRange(for: lid, from: weekFromStr, to: weekToStr)
            }
            return wm
        }

        // Phase "schnell" (parallel, meist gecacht) gleichzeitig abarbeiten.
        // Datums-basiert: alle Spiele der aktuellen KW, unabhängig vom Spieltag.
        // SEQUENZIELL (nicht parallel): fetchCurrentAndUpcomingMatches darf laut Rate-Limit-Regeln
        // nie parallel über mehrere Ligen/ViewModels laufen (sonst 429 → alle geben [] zurück).
        var currentMatches: [MatchData] = []
        for leagueName in community.activeLeagues {
            let lid = LeagueMapper.getID(for: leagueName)
            guard lid != 9999 else { continue }
            currentMatches += await api.fetchCurrentAndUpcomingMatches(for: lid)
        }

        let weekMatches = await weekMatchesTask.value

        applyWeekData(
            weekMatches: weekMatches,
            currentMatches: currentMatches,
            leagueIdToDisplayName: leagueIdToDisplayName,
            betsByUser: betsByUser,
            memberNames: memberNames,
            memberPhotos: memberPhotos,
            weekFrom: weekFromStr,
            weekTo: weekToStr
        )

        // Nur FRISCHEN Cache sofort anzeigen — loadGesamtData() lädt die Server-Punkte. KEIN stale-Fallback
        // (zeigte sonst alte, falsche Werte wie 77/112) und KEINE fabrizierten 0-Punkte; sonst Ladezustand.
        if let cached = LeaderboardCache.shared.get(for: communityId, liveActive: hasPotentiallyLive) {
            totalLeaderboard = cached
            isLoadingGesamt = false
        } else if totalLeaderboard.isEmpty {
            isLoadingGesamt = true
        }

        gesamtTask?.cancel()
        gesamtTask = Task { await loadGesamtData() }
    }

    /// Cache-Warming (TippenView): lädt vollständig inkl. Gesamt-Berechnung und **wartet**, bis der
    /// LeaderboardCache gefüllt ist. So kann der Aufrufer nach Abschluss zuverlässig reagieren –
    /// ohne sich allein auf die `.leaderboardUpdated`-Notification zu verlassen.
    func warmLeaderboard() async {
        await loadData()
        await gesamtTask?.value
    }

    // Gemeinsame Auswertung für loadData + loadSpielwoche
    private func applyWeekData(
        weekMatches: [MatchData],
        currentMatches: [MatchData],
        leagueIdToDisplayName: [Int: String],
        betsByUser: [String: [CommunityBet]],
        memberNames: [String: String],
        memberPhotos: [String: String?] = [:],
        weekFrom: String = "",
        weekTo: String = ""
    ) {
        let liveStatuses: Set<String> = ["1H", "2H", "HT", "ET", "P", "LIVE"]

        // currentMatches (roundCache, ggf. veraltet) als Basis.
        // Filterung auf Wochengrenzen verhindert, dass die nächste Runde (z.B. Mo/Do) in die
        // aktuelle Woche (Mo–So) läuft, wenn determineDisplayRoundWithMatches bereits vorausschaut.
        let filteredCurrent: [MatchData]
        if !weekFrom.isEmpty && !weekTo.isEmpty {
            filteredCurrent = currentMatches.filter { match in
                let d = String(match.fixture.date.prefix(10))
                return d >= weekFrom && d <= weekTo
            }
        } else {
            filteredCurrent = currentMatches
        }

        // weekMatches (gecacht, aber bei laufenden/angepfiffenen Spielen immer frisch geladen) überschreibt → verhindert,
        // dass veraltete NS-Cache-Daten Live/FT-Ergebnisse zunichte machen.
        var weekDict: [Int: MatchData] = [:]
        for m in filteredCurrent { weekDict[m.fixture.id] = m }
        for m in weekMatches     { weekDict[m.fixture.id] = m }

        // liveLeagues aus ALLEN Matches (inkl. max==0 Ligen wie CL, Conference)
        liveLeagues = Set(weekDict.values
            .filter { liveStatuses.contains($0.fixture.status.short) }
            .map { leagueIdToDisplayName[$0.league.id] ?? $0.league.name }
        )

        // „Nur von allen getippte Spiele": nicht gewertete Spiele komplett ausblenden (Liste, Spielwoche,
        // Live-Overlay der Gesamtwertung – alle bauen auf diesen Wochenspielen auf).
        let excludedWeek = scoringExclusions(in: weekDict, betsByUser: betsByUser,
                                             leagueNames: leagueIdToDisplayName)
        weekExcluded = excludedWeek
        for fid in excludedWeek { weekDict[fid] = nil }

        // Teamfilter: nicht ausgewählte Spiele ausblenden – außer jemand hat sie schon getippt
        // (z. B. vor dem Setzen des Filters), dann bleiben sie samt Punkten sichtbar.
        let bettedFixtureIds = Set(betsByUser.values.flatMap { $0.map(\.fixtureId) })
        var wml: [String: [MatchData]] = [:]
        for m in weekDict.values where community.includes(m) || bettedFixtureIds.contains(m.fixture.id) {
            let lName = leagueIdToDisplayName[m.league.id] ?? m.league.name
            wml[lName, default: []].append(m)
        }
        weekMatchesByLeague = wml.mapValues { $0.sortedLiveFirst() }

        spielwocheLeaderboard = buildSpielwocheLeaderboard(
            betsByUser: betsByUser, matchDict: weekDict,
            nameOverride: leagueIdToDisplayName,
            memberNames: memberNames,
            memberPhotos: memberPhotos
        ).sorted { $0.points > $1.points }
    }

    // Jeden Spieltag einzeln durchgehen: abgeschlossene Spieltage permanent cachen,
    // offene Spieltage live tracken.
    func loadGesamtData() async {
        guard !cachedMemberNames.isEmpty else {
            isLoadingGesamt = false
            return
        }
        defer { isLoadingGesamt = false }

        guard let cid = community.id else { return }
        gesamtScoreUnavailable = false   // nur im counted-nil-Zweig unten wieder auf true

        // Bonus-Daten (Antworten + Mitglieder-Tipps) laden, BEVOR die Rangliste gebaut wird — sonst rechnet
        // calcBonusPoints mit leeren Daten (Bonus = 0) und die Bonus-Punkte fehlen im Gesamt-Score.
        if bonusCorrectAnswers.isEmpty { await loadBonusData() }

        // Server-autoritative Match-Punkte lesen. Der 30-Min-Scheduler hält sie frisch; die App triggert
        // KEINEN Recompute mehr — der App-getriggerte Recompute bei jedem Öffnen rechnete unter
        // API-Rate-Limit auf unvollständigen Daten und überschrieb korrekte Scores (315 → 177 → 0).
        // Laufende Spiele deckt das clientseitige Live-Overlay in buildLeaderboardFromServer ab.
        let server = await loadServerMatchPoints(cid: cid)
        if !server.match.isEmpty {
            // Exaktes Live-Overlay nur mit Server-Meta (countedFixtureIds) möglich. Fehlt es (alter
            // Function-Stand / Scheduler noch nicht gelaufen), lieber Ladeanzeige als eine evtl. falsche
            // Zahl (Dip). _meta kommt beim nächsten Scoring-Lauf (≤30 Min).
            guard let counted = server.counted else {
                gesamtScoreUnavailable = true
                return
            }
            gesamtScoreUnavailable = false
            buildLeaderboardFromServer(cid: cid, serverMatch: server.match,
                                       serverPerLeague: server.perLeague, countedIds: counted)
            return
        }

        // 1. Juni = Frische-Saison-Stichtag (spiegelt Server SEASON_START), damit der Offline-Fallback
        // für Cup/KO-Ligen keine alten 2025/26-Spiele mitzählt; WM 2026 (ab 11. Juni) bleibt voll drin.
        let seasonStart = "\(APIConfig.currentSeason)-06-01"
        let toStr = "\(APIConfig.currentSeason + 1)-06-30"
        let finishedStatuses: Set<String> = ["FT", "AET", "PEN", "AWD", "WO"]

        var stablePointsPerUser: [String: Int] = [:]
        var stableLeaguePointsPerUser: [String: [String: Int]] = [:]
        var currentDict: [Int: MatchData] = [:]
        var currentMatchesList: [MatchData] = []
        var processedLeagueIds = Set<Int>()
        var stableFixtureIds = Set<Int>()

        func matchdayNumber(from round: String) -> Int {
            guard let dash = round.lastIndex(of: "-") else { return 0 }
            let s = round[round.index(after: dash)...].trimmingCharacters(in: .whitespaces)
            return Int(s) ?? 0
        }

        var allPlayoffMatchesPool: [MatchData] = []
        let hasRelegation = community.activeLeagues.contains("Relegation")

        for leagueName in community.activeLeagues {
            let lid = LeagueMapper.getID(for: leagueName)
            guard lid != 9999 else { continue }
            let max = LeagueMapper.getMaxMatchday(for: leagueName)
            guard processedLeagueIds.insert(lid).inserted else { continue }

            if max > 0 {
                // Alle Saisondaten laden (permanenter Disk-Cache nach erstem Laden)
                var allMatches = await api.fetchAllSeasonFixtures(for: lid)

                // Fallback: Runden-Disk-Cache parallel wenn season_v2_ leer
                if allMatches.isEmpty {
                    var fallback: [MatchData] = []
                    await withTaskGroup(of: [MatchData].self) { group in
                        for n in 1...max {
                            group.addTask {
                                await self.api.fetchMatchesForRoundCached(lid, round: "Regular Season - \(n)")
                            }
                        }
                        for await rm in group { fallback += rm }
                    }
                    allMatches = fallback
                }

                // Letzter Fallback: date-range (hat Stale-Support, nutzt TippenView-Cache)
                if allMatches.isEmpty {
                    allMatches = await api.fetchMatchesByDateRange(for: lid, from: seasonStart, to: toStr)
                }

                // Nach Spieltag gruppieren; Playoff-Runden nur für Relegations-fähige Ligen sammeln
                var playoffMatches: [MatchData] = []
                var byMatchday: [Int: [MatchData]] = [:]
                let canContributeToRelegation = LeagueMapper.hasRelegationPlayoff(leagueID: lid)
                let intraRoundPatterns = ["championship round", "relegation round",
                                         "championship group", "relegation group"]
                for m in allMatches {
                    let r = m.league.round ?? ""
                    let n = matchdayNumber(from: r)
                    let isIntra = intraRoundPatterns.contains(where: { r.lowercased().contains($0) })
                    if n > 0 && n <= max {
                        byMatchday[n, default: []].append(m)
                    } else if canContributeToRelegation && !isIntra && isPlayoffRoundName(r) {
                        // Nur echte Playoff/Relegations-Runden → Pool (Finale gehört NICHT dazu)
                        playoffMatches.append(m)
                    } else {
                        // Alle anderen Runden (incl. Finale) → reguläres Scoring
                        currentDict[m.fixture.id] = m
                        if !currentMatchesList.contains(where: { $0.fixture.id == m.fixture.id }) {
                            currentMatchesList.append(m)
                        }
                    }
                }

                for n in 1...max {
                    guard let mdMatches = byMatchday[n], !mdMatches.isEmpty else { continue }
                    let allFT = mdMatches.allSatisfy { finishedStatuses.contains($0.fixture.status.short) }

                    if allFT {
                        for m in mdMatches { stableFixtureIds.insert(m.fixture.id) }
                        if let cached = MatchdayPointsCache.shared.get(
                            communityId: cid, leagueId: lid, upToMatchday: n
                        ) {
                            for (uid, pts) in cached {
                                stablePointsPerUser[uid, default: 0] += pts
                                stableLeaguePointsPerUser[uid, default: [:]][leagueName, default: 0] += pts
                            }
                        } else {
                            let matchDict = Dictionary(uniqueKeysWithValues: mdMatches.map { ($0.fixture.id, $0) })
                            let lb = buildLeaderboard(
                                betsByUser: cachedBetsByUser,
                                matchDict: matchDict,
                                nameOverride: cachedLeagueIdToDisplayName,
                                memberNames: cachedMemberNames,
                                memberPhotos: cachedMemberPhotos
                            )
                            var mdPts: [String: Int] = [:]
                            for e in lb where e.points > 0 { mdPts[e.id] = e.points }
                            if !mdPts.isEmpty {
                                MatchdayPointsCache.shared.store(
                                    mdPts, communityId: cid, leagueId: lid, upToMatchday: n
                                )
                            }
                            for (uid, pts) in mdPts {
                                stablePointsPerUser[uid, default: 0] += pts
                                stableLeaguePointsPerUser[uid, default: [:]][leagueName, default: 0] += pts
                            }
                        }
                    } else {
                        for m in mdMatches {
                            currentDict[m.fixture.id] = m
                            currentMatchesList.append(m)
                        }
                    }
                }

                // Playoff/Relegations-Matches: nur in Pool (zählen nur wenn "Relegation"-Liga aktiv)
                for m in playoffMatches where !stableFixtureIds.contains(m.fixture.id) {
                    allPlayoffMatchesPool.append(m)
                }

                // Playoff-Runden direkt laden: nur für Relegations-fähige Ligen, classifyRounds statt Keywords
                if hasRelegation && canContributeToRelegation {
                    let allRounds = await api.fetchAllRounds(for: lid)
                    let (_, rawPlayoff) = api.classifyRounds(allRounds, maxMatchday: max)
                    for roundName in rawPlayoff where !intraRoundPatterns.contains(where: { roundName.lowercased().contains($0) }) {
                        let rm = await api.fetchMatchesForRoundCached(lid, round: roundName)
                        for m in rm
                            where !stableFixtureIds.contains(m.fixture.id)
                            && !allPlayoffMatchesPool.contains(where: { $0.fixture.id == m.fixture.id }) {
                            allPlayoffMatchesPool.append(m)
                        }
                    }
                }

                // Live- und bevorstehende Spiele ergänzen (2-Min-TTL, überschreibt stale NS)
                let liveMatches = await api.fetchCurrentAndUpcomingMatches(for: lid)
                for m in liveMatches where !stableFixtureIds.contains(m.fixture.id) {
                    currentDict[m.fixture.id] = m
                    if !currentMatchesList.contains(where: { $0.fixture.id == m.fixture.id }) {
                        currentMatchesList.append(m)
                    }
                }

            } else {
                // Cup/KO-Turnier: date-range
                let m = await api.fetchMatchesByDateRange(for: lid, from: seasonStart, to: toStr)
                for match in m { currentDict[match.fixture.id] = match }
                currentMatchesList += m
                let upcoming = await api.fetchCurrentAndUpcomingMatches(for: lid)
                for u in upcoming { currentDict[u.fixture.id] = u }
                currentMatchesList += upcoming
            }
        }

        // Playoff-Matches bleiben NICHT in currentDict — sie werden separat unter "Relegation" gescort

        // Keine Daten geladen → stale Cache nutzen
        if currentDict.isEmpty && stablePointsPerUser.isEmpty {
            if let stale = LeaderboardCache.shared.get(for: cid, staleOkay: true) {
                totalLeaderboard = stale
            }
            return
        }

        // Supplemental: Alle Bet-FixtureIDs direkt nachladen die nicht stabil gecacht sind.
        // → entspricht Android-Logik (fetchFixturesByIds) und stellt sicher dass keine Bet-Fixtures
        //   fehlen die nicht in regulären „Regular Season - N" Runden gelistet sind.
        let allBetIds = Set(cachedBetsByUser.values.flatMap { $0 }.map { $0.fixtureId })
        let nonStableIds = Array(allBetIds.subtracting(stableFixtureIds))
        if !nonStableIds.isEmpty {
            let playoffIds = Set(allPlayoffMatchesPool.map { $0.fixture.id })
            let freshMatches = await api.fetchFixturesByIds(nonStableIds)
            for m in freshMatches {
                guard !playoffIds.contains(m.fixture.id) else { continue }
                currentDict[m.fixture.id] = m
                if !currentMatchesList.contains(where: { $0.fixture.id == m.fixture.id }) {
                    currentMatchesList.append(m)
                }
            }
        }

        // Leaderboard aus offenen/aktuellen Spielen
        var leaderboard = buildLeaderboard(
            betsByUser: cachedBetsByUser,
            matchDict: currentDict,
            nameOverride: cachedLeagueIdToDisplayName,
            memberNames: cachedMemberNames,
            memberPhotos: cachedMemberPhotos
        )

        // Gecachte stabile Punkte addieren
        for i in leaderboard.indices {
            let uid = leaderboard[i].id
            leaderboard[i].points += stablePointsPerUser[uid] ?? 0
            if let leagueStable = stableLeaguePointsPerUser[uid] {
                for (lName, stablePts) in leagueStable {
                    if let idx = leaderboard[i].leagueBreakdown.firstIndex(where: { $0.leagueName == lName }) {
                        leaderboard[i].leagueBreakdown[idx].points += stablePts
                    } else {
                        leaderboard[i].leagueBreakdown.append(
                            LeaguePointsEntry(id: lName, leagueName: lName, points: stablePts, matchTips: [])
                        )
                    }
                }
            }
        }

        // Playoff-Matches separat unter "Relegation" scoren (nie unter Elternliga)
        if hasRelegation && !allPlayoffMatchesPool.isEmpty {
            let playoffDict = Dictionary(uniqueKeysWithValues: allPlayoffMatchesPool.map { ($0.fixture.id, $0) })
            var playoffNameOverride = cachedLeagueIdToDisplayName
            for m in allPlayoffMatchesPool { playoffNameOverride[m.league.id] = "Relegation" }
            let playoffLb = buildLeaderboard(
                betsByUser: cachedBetsByUser,
                matchDict: playoffDict,
                nameOverride: playoffNameOverride,
                memberNames: cachedMemberNames,
                memberPhotos: cachedMemberPhotos
            )
            for pEntry in playoffLb where pEntry.points > 0 {
                if let idx = leaderboard.firstIndex(where: { $0.id == pEntry.id }) {
                    leaderboard[idx].points += pEntry.points
                    for bd in pEntry.leagueBreakdown {
                        if let bIdx = leaderboard[idx].leagueBreakdown.firstIndex(where: { $0.leagueName == bd.leagueName }) {
                            leaderboard[idx].leagueBreakdown[bIdx].points += bd.points
                            leaderboard[idx].leagueBreakdown[bIdx].matchTips.append(contentsOf: bd.matchTips)
                        } else {
                            leaderboard[idx].leagueBreakdown.append(bd)
                        }
                    }
                }
            }
        }

        // Fallback-Pfad (Server-Scores fehlen): rein lokale Berechnung wie zuvor.
        totalLeaderboard = applyAdjustments(leaderboard)
        LeaderboardCache.shared.store(totalLeaderboard, for: cid)
        NotificationCenter.default.post(name: .leaderboardUpdated, object: nil,
                                        userInfo: ["communityId": cid])

        // Community-Rang für Badges prüfen
        if let uid = Auth.auth().currentUser?.uid,
           let rank = totalLeaderboard.firstIndex(where: { $0.id == uid }) {
            await BadgeSystem.shared.checkAndUnlockCommunity(
                rank: rank + 1, totalUsers: totalLeaderboard.count)
        }
        // Globale Community ist jetzt eigenständig (eigene Tipps) – kein Score-Übertrag mehr
        // aus regulären Communities.
    }

    // MARK: Spielwoche-Navigation

    func loadSpielwoche(offset: Int) async {
        guard !cachedBetsByUser.isEmpty else { return }
        isLoadingSpielwoche = true
        defer { isLoadingSpielwoche = false }

        let isoCalendar = Calendar(identifier: .iso8601)
        guard let targetDate = Calendar.current.date(byAdding: .weekOfYear, value: offset, to: Date()),
              let interval   = isoCalendar.dateInterval(of: .weekOfYear, for: targetDate) else { return }

        let localDateFmt = DateFormatter()
        localDateFmt.dateFormat = "yyyy-MM-dd"
        let weekFromStr = localDateFmt.string(from: interval.start)
        let sunday      = interval.start.addingTimeInterval(7 * 86400 - 1)
        let weekToStr   = localDateFmt.string(from: sunday)

        storedWeekFrom = weekFromStr
        storedWeekTo   = weekToStr

        let df = DateFormatter()
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "d. MMM"
        currentWeekLabel = "\(df.string(from: interval.start)) – \(df.string(from: sunday))"

        let weekMatchesTask = Task<[MatchData], Never> {
            var wm: [MatchData] = []
            await withTaskGroup(of: [MatchData].self) { group in
                for leagueName in self.community.activeLeagues {
                    let lid = LeagueMapper.getID(for: leagueName)
                    guard lid != 9999 else { continue }
                    group.addTask {
                        await self.api.fetchMatchesByDateRange(for: lid, from: weekFromStr, to: weekToStr)
                    }
                }
                for await matches in group { wm += matches }
            }
            return wm
        }

        let weekMatches = await weekMatchesTask.value

        applyWeekData(
            weekMatches: weekMatches,
            currentMatches: [],
            leagueIdToDisplayName: cachedLeagueIdToDisplayName,
            betsByUser: cachedBetsByUser,
            memberNames: cachedMemberNames,
            memberPhotos: cachedMemberPhotos,
            weekFrom: weekFromStr,
            weekTo: weekToStr
        )
    }

    // MARK: Builder

    private func buildLeaderboard(
        betsByUser: [String: [CommunityBet]],
        matchDict: [Int: MatchData],
        nameOverride: [Int: String],
        memberNames: [String: String],
        memberPhotos: [String: String?] = [:]
    ) -> [UserPointsEntry] {
        var allIds = Set(memberNames.keys)
        allIds.formUnion(betsByUser.keys)
        let excluded = scoringExclusions(in: matchDict, betsByUser: betsByUser, leagueNames: nameOverride)

        return allIds.map { userId in
            let displayName = memberNames[userId]
                ?? shortName(betsByUser[userId]?.first?.displayName ?? userId)
            let userBets = betsByUser[userId] ?? []

            var leaguePointsMap: [String: Int] = [:]
            var leagueTipsMap:   [String: [MatchTipEntry]] = [:]

            for bet in userBets {
                guard let match = matchDict[bet.fixtureId], !excluded.contains(bet.fixtureId) else { continue }
                let lName = nameOverride[match.league.id] ?? match.league.name
                let pts   = calcPoints(tip: (bet.homeGoals, bet.awayGoals), match: match)
                leaguePointsMap[lName, default: 0] += pts
                let isStarted = !["NS", "TBD"].contains(match.fixture.status.short)
                leagueTipsMap[lName, default: []].append(
                    MatchTipEntry(id: bet.fixtureId, match: match,
                                  tipHome: bet.homeGoals, tipAway: bet.awayGoals,
                                  points: pts, isStarted: isStarted)
                )
            }

            for name in community.activeLeagues where leaguePointsMap[name] == nil {
                leaguePointsMap[name] = 0
            }

            let bonusPL = bonusPointsPerLeague(userId: userId)
            let breakdown = leaguePointsMap.map { name, pts in
                LeaguePointsEntry(id: name, leagueName: name, points: pts + (bonusPL[name] ?? 0),
                                  matchTips: (leagueTipsMap[name] ?? []).sorted {
                                      $0.match.fixture.date < $1.match.fixture.date
                                  })
            }.sorted { LeagueMapper.sortOrder(for: $0.leagueName) < LeagueMapper.sortOrder(for: $1.leagueName) }

            let matchPts = leaguePointsMap.values.reduce(0, +)
            let bonusPts = bonusPL.values.reduce(0, +)

            return UserPointsEntry(id: userId, displayName: displayName,
                                   points: matchPts,
                                   bonusPoints: bonusPts,
                                   scoringExcluded: excluded,
                                   leagueBreakdown: breakdown,
                                   photoBase64: memberPhotos[userId] ?? nil)
        }
    }

    /// Bonus-Punkte pro Liga für einen Nutzer (leagueName → Punkte). Basis für Gesamt- UND Pro-Liga-Score.
    private func bonusPointsPerLeague(userId: String) -> [String: Int] {
        guard !bonusCorrectAnswers.isEmpty else { return [:] }
        let userAnswers = bonusEntries.first(where: { $0.id == userId })?.answers ?? [:]
        var out: [String: Int] = [:]
        for leagueName in community.activeLeagues {
            // „Wertung ab": Bonus eines vorher beendeten Wettbewerbs (z. B. WM 2026) zählt nicht mehr.
            guard bonusCounts(leagueName, from: community.scoringStartAt, to: nil),
                  let correct = bonusCorrectAnswers[leagueName] else { continue }
            let activeCatSet = community.activeBonusCats(for: leagueName)
            var sum = 0
            for cat in bonusCategoriesForLeague(leagueName, activeCategorySet: activeCatSet) {
                let ua = userAnswers["\(leagueName)|\(cat)"] ?? ""
                let ca = correct[cat] ?? ""
                guard !ua.isEmpty, !ca.isEmpty else { continue }
                sum += BonusScoringEngine.score(userAnswer: ua, correctAnswer: ca, category: cat,
                                                podium: bonusCorrectPodium[leagueName]?[cat],
                                                legacy: bonusLegacyLeagues.contains(leagueName))
            }
            if sum != 0 { out[leagueName] = sum }
        }
        return out
    }

    private func calcBonusPoints(userId: String) -> Int {
        bonusPointsPerLeague(userId: userId).values.reduce(0, +)
    }

    private func buildSpielwocheLeaderboard(
        betsByUser: [String: [CommunityBet]],
        matchDict: [Int: MatchData],
        nameOverride: [Int: String],
        memberNames: [String: String],
        memberPhotos: [String: String?] = [:]
    ) -> [UserPointsEntry] {
        var allIds = Set(memberNames.keys)
        allIds.formUnion(betsByUser.keys)

        return allIds.map { userId in
            let displayName = memberNames[userId]
                ?? shortName(betsByUser[userId]?.first?.displayName ?? userId)
            let userBets = betsByUser[userId] ?? []

            var leaguePointsMap: [String: Int] = [:]
            var leagueTipsMap:   [String: [MatchTipEntry]] = [:]

            for bet in userBets {
                guard let match = matchDict[bet.fixtureId] else { continue }
                let lName = nameOverride[match.league.id] ?? match.league.name
                let pts   = calcPoints(tip: (bet.homeGoals, bet.awayGoals), match: match)
                leaguePointsMap[lName, default: 0] += pts
                let isStarted = !["NS", "TBD"].contains(match.fixture.status.short)
                leagueTipsMap[lName, default: []].append(
                    MatchTipEntry(id: bet.fixtureId, match: match,
                                  tipHome: bet.homeGoals, tipAway: bet.awayGoals,
                                  points: pts, isStarted: isStarted)
                )
            }

            let breakdown = leaguePointsMap.map { name, pts in
                LeaguePointsEntry(id: name, leagueName: name, points: pts,
                                  matchTips: (leagueTipsMap[name] ?? []).sorted {
                                      $0.match.fixture.date < $1.match.fixture.date
                                  })
            }.sorted { LeagueMapper.sortOrder(for: $0.leagueName) < LeagueMapper.sortOrder(for: $1.leagueName) }

            return UserPointsEntry(id: userId, displayName: displayName,
                                   points: leaguePointsMap.values.reduce(0, +),
                                   leagueBreakdown: breakdown,
                                   photoBase64: memberPhotos[userId] ?? nil)
        }
    }

    // MARK: Member-Namen laden

    private func loadMemberDisplayNames() async -> (names: [String: String], photos: [String: String?]) {
        var names:  [String: String]  = [:]
        var photos: [String: String?] = [:]
        await withTaskGroup(of: (String, String, String?).self) { group in
            for uid in community.memberIds {
                group.addTask {
                    let doc  = try? await self.db.collection("users").document(uid).getDocument()
                    let data = doc?.data()
                    let name: String
                    if let displayName = data?["displayName"] as? String, !displayName.isEmpty {
                        name = displayName
                    } else if let email = data?["email"] as? String {
                        let local = email.components(separatedBy: "@").first ?? email
                        name = local.prefix(1).uppercased() + local.dropFirst()
                    } else {
                        name = String(uid.prefix(8))
                    }
                    let photo = data?["photoBase64"] as? String
                    return (uid, name, photo)
                }
            }
            for await (uid, name, photo) in group {
                names[uid]  = name
                photos[uid] = photo
            }
        }
        return (names, photos)
    }

    // MARK: Firestore

    private func loadAllBets(communityId: String) async -> [CommunityBet] {
        let betsRef = db.collection("communities").document(communityId).collection("bets")
        let myUid = Auth.auth().currentUser?.uid

        // Spicken-Schutz: eigene Tipps immer; fremde Tipps nur, wenn das Spiel bereits angepfiffen
        // ist (kickoff <= jetzt). Beide Queries werden UNABHÄNGIG behandelt – schlägt eine fehl,
        // darf das nicht die ganze Rangliste leeren (die andere trägt weiterhin bei).
        let mineQuery = (myUid != nil)
            ? betsRef.whereField("userId", isEqualTo: myUid!)
            : betsRef.whereField("userId", isEqualTo: "__none__")
        let startedQuery = betsRef.whereField(
            "kickoff", isLessThanOrEqualTo: Timestamp(date: BetManager.foreignBetsCutoff))

        func docs(_ query: Query) async -> [QueryDocumentSnapshot] {
            do { return try await query.getDocuments().documents }
            catch { AppLog.info("🚨 loadAllBets query: \(error)"); return [] }
        }

        async let mineDocsTask = docs(mineQuery)
        async let startedDocsTask = docs(startedQuery)
        let (mineDocs, startedDocs) = await (mineDocsTask, startedDocsTask)

        var byId: [String: QueryDocumentSnapshot] = [:]
        for doc in mineDocs    { byId[doc.documentID] = doc }
        for doc in startedDocs { byId[doc.documentID] = doc }

        return byId.values.compactMap { doc in
            let d = doc.data()
            guard let userId    = d["userId"] as? String,
                  let fixtureId = fsInt(d["fixtureId"]),
                  let home      = fsInt(d["homeGoals"]),
                  let away      = fsInt(d["awayGoals"]) else { return nil }
            // Anzeigename kommt aus users/{uid} (memberNames); hier nur uid als Fallback.
            return CommunityBet(id: doc.documentID, userId: userId, displayName: userId,
                                fixtureId: fixtureId, homeGoals: home, awayGoals: away,
                                kickoff: (d["kickoff"] as? Timestamp)?.dateValue())
        }
        // „Wertung ab" (Admin): Tipps auf frühere Spiele zählen nicht – spiegelt scoreOneCommunity.
        .filter { community.countsForScoring(kickoff: $0.kickoff) }
    }

    /// Liest die server-autoritativen Match-Punkte aus `communities/{cid}/scores/*`.
    /// Rückgabe: [userId: matchPoints]. Leer, wenn die Cloud Function noch nicht gelaufen ist
    /// oder offline → Aufrufer nutzt dann die lokale Berechnung als Fallback.
    /// Fordert eine frische server-seitige Neuberechnung DIESER Community an (HTTP + Firebase-ID-Token,
    /// Muster wie footballProxy). Läuft über den Server-API-Key → belastet NICHT das Client-Rate-Limit.
    /// Gedrosselt auf max. 1× / 30s, damit häufiges Öffnen/Refreshen den Server nicht hämmert.
    private func requestServerRecompute(cid: String) async {
        if let last = lastServerRecompute, Date().timeIntervalSince(last) < 30 { return }
        lastServerRecompute = Date()
        guard let token = try? await Auth.auth().currentUser?.getIDToken(),
              let url = URL(string: "https://europe-west1-one-kick-ff24b.cloudfunctions.net/recomputeCommunityScore?communityId=\(cid)")
        else { return }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 12
        _ = try? await URLSession.shared.data(for: req)
    }

    private func loadServerMatchPoints(cid: String) async -> (match: [String: Int], perLeague: [String: [String: Int]], counted: Set<Int>?) {
        let ref = db.collection("communities").document(cid).collection("scores")
        var snap = try? await ref.getDocuments()
        if snap == nil {
            // Kalt-Start: Auth/Firestore evtl. noch nicht bereit → einmal kurz retry, damit der erste
            // Read nicht fehlschlägt und fälschlich 0 zeigt.
            try? await Task.sleep(nanoseconds: 400_000_000)
            snap = try? await ref.getDocuments()
        }
        guard let snap else { return ([:], [:], nil) }
        var match: [String: Int] = [:]
        var perLeague: [String: [String: Int]] = [:]
        var counted: Set<Int>? = nil
        for doc in snap.documents {
            // Meta-Doc: gewertete (kürzlich angepfiffene) Fixture-IDs → exaktes Live-Overlay (kein Dip).
            if doc.documentID == "_meta" {
                if let ids = doc.data()["countedFixtureIds"] as? [Any] {
                    counted = Set(ids.compactMap { fsInt($0) })
                }
                applyScoringMeta(doc.data())
                continue
            }
            let d = doc.data()
            match[doc.documentID] = fsInt(d["matchPoints"]) ?? 0
            if let pl = d["perLeague"] as? [String: Any] {
                var m: [String: Int] = [:]
                for (k, v) in pl { m[k] = fsInt(v) ?? 0 }
                perLeague[doc.documentID] = m
            }
        }
        return (match, perLeague, counted)
    }

    /// Fast-Path: baut die Gesamt-Rangliste rein aus den server-autoritativen Scores
    /// (kumulativ bis zum letzten beendeten Spiel = „Sicherungslinie") + lokalem Live-Overlay
    /// der aktuellen Woche + lokalem Bonus. KEINE Saison-API-Calls → sofort & stabil.
    private func buildLeaderboardFromServer(cid: String,
                                            serverMatch: [String: Int],
                                            serverPerLeague: [String: [String: Int]],
                                            countedIds: Set<Int>) {
        // Live-Overlay aus den bereits geladenen Wochenspielen (kein zusätzlicher Fetch).
        var weekDict: [Int: MatchData] = [:]
        for arr in weekMatchesByLeague.values { for m in arr { weekDict[m.fixture.id] = m } }

        let livePts      = liveMatchPoints(currentDict: weekDict, counted: countedIds)
        let liveByLeague = liveLeaguePoints(currentDict: weekDict, counted: countedIds)

        var allIds = Set(cachedMemberNames.keys)
        allIds.formUnion(cachedBetsByUser.keys)

        let board: [UserPointsEntry] = allIds.map { uid in
            let displayName = cachedMemberNames[uid]
                ?? shortName(cachedBetsByUser[uid]?.first?.displayName ?? uid)

            let matchPts = (serverMatch[uid] ?? 0) + (livePts[uid] ?? 0)
            let bonusPL  = bonusPointsPerLeague(userId: uid)
            let bonusPts = bonusPL.values.reduce(0, +)

            var leaguePts = serverPerLeague[uid] ?? [:]
            for (lName, lp) in (liveByLeague[uid] ?? [:]) { leaguePts[lName, default: 0] += lp }
            for name in community.activeLeagues where leaguePts[name] == nil { leaguePts[name] = 0 }

            // matchTips: aktuelle Woche (echte MatchData, korrekte Liga) für die Detailansicht.
            var tipsByLeague: [String: [MatchTipEntry]] = [:]
            for bet in cachedBetsByUser[uid] ?? [] {
                guard let m = weekDict[bet.fixtureId] else { continue }
                let lName = cachedLeagueIdToDisplayName[m.league.id] ?? m.league.name
                let isStarted = !["NS", "TBD"].contains(m.fixture.status.short)
                tipsByLeague[lName, default: []].append(
                    MatchTipEntry(id: bet.fixtureId, match: m,
                                  tipHome: bet.homeGoals, tipAway: bet.awayGoals,
                                  points: calcPoints(tip: (bet.homeGoals, bet.awayGoals), match: m),
                                  isStarted: isStarted))
            }

            let breakdown = leaguePts.map { name, pts in
                LeaguePointsEntry(id: name, leagueName: name, points: pts + (bonusPL[name] ?? 0),
                                  matchTips: (tipsByLeague[name] ?? []).sorted {
                                      $0.match.fixture.date < $1.match.fixture.date
                                  })
            }.sorted { LeagueMapper.sortOrder(for: $0.leagueName) < LeagueMapper.sortOrder(for: $1.leagueName) }

            return UserPointsEntry(id: uid, displayName: displayName,
                                   points: matchPts, bonusPoints: bonusPts,
                                   scoringExcluded: community.onlyFullyTipped == true ? serverExcluded.union(weekExcluded) : [],
                                   leagueBreakdown: breakdown,
                                   photoBase64: cachedMemberPhotos[uid] ?? nil)
        }.sorted { $0.totalPoints > $1.totalPoints }

        let ranked = applyAdjustments(board)
        totalLeaderboard = ranked
        LeaderboardCache.shared.store(ranked, for: cid)
        NotificationCenter.default.post(name: .leaderboardUpdated, object: nil,
                                        userInfo: ["communityId": cid])

        if let uid = Auth.auth().currentUser?.uid,
           let rank = ranked.firstIndex(where: { $0.id == uid }) {
            Task { await BadgeSystem.shared.checkAndUnlockCommunity(rank: rank + 1, totalUsers: ranked.count) }
        }
    }

    // Ein Spiel zählt ins lokale Overlay, wenn es LIVE ist ODER beendet, aber vom Server noch NICHT
    // gewertet (fixtureId nicht in `counted`). So kein Punkte-Dip bei Abpfiff und keine Doppelzählung
    // bereits gewerteter Spiele.
    private func overlayCounts(_ m: MatchData, fixtureId: Int, counted: Set<Int>) -> Bool {
        let live: Set<String> = ["1H", "2H", "HT", "ET", "P", "LIVE"]
        let finished: Set<String> = ["FT", "AET", "PEN", "AWD", "WO"]
        let s = m.fixture.status.short
        if live.contains(s) { return true }
        if finished.contains(s) { return !counted.contains(fixtureId) }
        return false
    }

    /// Live-Overlay-Punkte je Liga — für den Pro-Liga-Split im Fast-Path.
    private func liveLeaguePoints(currentDict: [Int: MatchData], counted: Set<Int>) -> [String: [String: Int]] {
        var out: [String: [String: Int]] = [:]
        for (uid, bets) in cachedBetsByUser {
            for bet in bets {
                guard let m = currentDict[bet.fixtureId],
                      overlayCounts(m, fixtureId: bet.fixtureId, counted: counted) else { continue }
                let p = calcPoints(tip: (bet.homeGoals, bet.awayGoals), match: m)
                guard p != 0 else { continue }
                let lName = cachedLeagueIdToDisplayName[m.league.id] ?? m.league.name
                out[uid, default: [:]][lName, default: 0] += p
            }
        }
        return out
    }

    /// Overlay-Punkte (live + frisch beendet, die der Server noch nicht kennt). Werden auf die
    /// server-autoritativen Match-Punkte addiert.
    private func liveMatchPoints(currentDict: [Int: MatchData], counted: Set<Int>) -> [String: Int] {
        var out: [String: Int] = [:]
        for (uid, bets) in cachedBetsByUser {
            var sum = 0
            for bet in bets {
                guard let m = currentDict[bet.fixtureId],
                      overlayCounts(m, fixtureId: bet.fixtureId, counted: counted) else { continue }
                sum += calcPoints(tip: (bet.homeGoals, bet.awayGoals), match: m)
            }
            if sum != 0 { out[uid] = sum }
        }
        return out
    }

    // MARK: Frühere Wertungen

    /// Saison der Bonus-Auswertung je Wettbewerb (aus `season` bzw. `legacySeason`).
    private var bonusSeasonByLeague: [String: Int] = [:]

    /// Ungefähres Ende der Saison/des Turniers, zu dem eine Bonus-Auswertung gehört.
    private func bonusSeasonEnd(_ leagueName: String) -> Date? {
        guard let y = bonusSeasonByLeague[leagueName] else { return nil }
        var c = DateComponents()
        switch LeagueMapper.getID(for: leagueName) {
        case 1, 4, 8, 743: c.year = y; c.month = 7; c.day = 31          // WM/EM: Sommer
        case 253: c.year = y; c.month = 12; c.day = 15                   // MLS: Kalenderjahr
        default: c.year = y + 1; c.month = 6; c.day = 30                 // Ligen/Pokale: bis Juni
        }
        return Calendar(identifier: .gregorian).date(from: c)
    }

    /// Zählt der Bonus dieses Wettbewerbs im Zeitraum [from, to)? Ohne bekannte Saison: nur in der aktuellen Wertung.
    private func bonusCounts(_ leagueName: String, from: Date?, to: Date?) -> Bool {
        guard let end = bonusSeasonEnd(leagueName) else { return to == nil }
        if let from, end < from { return false }
        if let to, end >= to { return false }
        return true
    }

    /// Rangliste eines früheren Zeitraums aus den gespeicherten Tipps (Ergebnisse per ID) und Bonus-Auswertungen.
    func loadArchive(_ period: ArchivedPeriod) async -> [UserPointsEntry] {
        guard let cid = community.id else { return [] }
        if bonusCorrectAnswers.isEmpty { await loadBonusData() }
        if cachedMemberNames.isEmpty { cachedMemberNames = await loadMemberDisplayNames().names }

        var query: Query = db.collection("communities").document(cid).collection("bets")
            .whereField("kickoff", isLessThan: Timestamp(date: min(period.to, BetManager.foreignBetsCutoff)))
        if let from = period.from { query = query.whereField("kickoff", isGreaterThanOrEqualTo: Timestamp(date: from)) }
        let docs = (try? await query.getDocuments().documents) ?? []
        let bets: [CommunityBet] = docs.compactMap { doc in
            let d = doc.data()
            guard let uid = d["userId"] as? String, let fid = fsInt(d["fixtureId"]),
                  let h = fsInt(d["homeGoals"]), let a = fsInt(d["awayGoals"]) else { return nil }
            return CommunityBet(id: doc.documentID, userId: uid, displayName: uid, fixtureId: fid,
                                homeGoals: h, awayGoals: a, kickoff: (d["kickoff"] as? Timestamp)?.dateValue())
        }
        var matchById: [Int: MatchData] = [:]
        for m in await api.fetchFixturesByIds(Array(Set(bets.map(\.fixtureId))).sorted()) { matchById[m.fixture.id] = m }

        // Wettbewerbsnamen wie in der App (auch für inzwischen abgewählte Wettbewerbe).
        var nameById: [Int: String] = [:]
        let known = Set(community.activeLeagues).union(bonusCorrectAnswers.keys)
            .union(competitionCategories.flatMap(\.leagues)).union(["Weltmeisterschaft"])
        for n in known { nameById[LeagueMapper.getID(for: n)] = n }

        let bonusLeagues = bonusCorrectAnswers.keys.filter { bonusCounts($0, from: period.from, to: period.to) }
        var userIds = Set(bets.map(\.userId))
        let answersByUid = Dictionary(uniqueKeysWithValues: bonusEntries.map { ($0.id, $0.answers) })
        for (uid, answers) in answersByUid where answers.keys.contains(where: { k in bonusLeagues.contains { k.hasPrefix("\($0)|") } }) {
            userIds.insert(uid)
        }

        return userIds.map { uid in
            var leaguePts: [String: Int] = [:]
            var tips: [String: [MatchTipEntry]] = [:]
            for bet in bets where bet.userId == uid {
                guard let m = matchById[bet.fixtureId] else { continue }
                let l = nameById[m.league.id] ?? m.league.name
                let p = calcPoints(tip: (bet.homeGoals, bet.awayGoals), match: m)
                leaguePts[l, default: 0] += p
                tips[l, default: []].append(MatchTipEntry(id: bet.fixtureId, match: m, tipHome: bet.homeGoals,
                                                          tipAway: bet.awayGoals, points: p, isStarted: true))
            }
            var bonusPL: [String: Int] = [:]
            let ua = answersByUid[uid] ?? [:]
            for league in bonusLeagues {
                guard let correct = bonusCorrectAnswers[league] else { continue }
                var sum = 0
                for cat in bonusCategoriesForLeague(league, activeCategorySet: community.activeBonusCats(for: league)) {
                    let a = ua["\(league)|\(cat)"] ?? "", c = correct[cat] ?? ""
                    guard !a.isEmpty, !c.isEmpty else { continue }
                    sum += BonusScoringEngine.score(userAnswer: a, correctAnswer: c, category: cat,
                                                    podium: bonusCorrectPodium[league]?[cat],
                                                    legacy: bonusLegacyLeagues.contains(league))
                }
                if sum != 0 { bonusPL[league] = sum }
            }
            let names = Set(leaguePts.keys).union(bonusPL.keys)
            let breakdown = names.map { n in
                LeaguePointsEntry(id: n, leagueName: n, points: (leaguePts[n] ?? 0) + (bonusPL[n] ?? 0),
                                  matchTips: (tips[n] ?? []).sorted { $0.match.fixture.date < $1.match.fixture.date })
            }.sorted { LeagueMapper.sortOrder(for: $0.leagueName) < LeagueMapper.sortOrder(for: $1.leagueName) }
            return UserPointsEntry(id: uid, displayName: cachedMemberNames[uid] ?? String(uid.prefix(8)),
                                   points: leaguePts.values.reduce(0, +), bonusPoints: bonusPL.values.reduce(0, +),
                                   leagueBreakdown: breakdown, photoBase64: cachedMemberPhotos[uid] ?? nil)
        }
        .sorted { $0.totalPoints > $1.totalPoints }
    }

    // MARK: Nur von allen getippte Spiele

    /// Vom Server: nicht gewertete (beendete) Spiele und erster Tipp je Wettbewerb/Mitglied.
    private var serverExcluded: Set<Int> = []
    private var serverFirstTip: [String: [String: Date]] = [:]
    /// Lokal ermittelt (Wochenspiele inkl. laufender).
    private var weekExcluded: Set<Int> = []

    private func loadScoringMeta(cid: String) async {
        guard community.onlyFullyTipped == true else { return applyScoringMeta([:]) }
        let doc = try? await db.collection("communities").document(cid)
            .collection("scores").document("_meta").getDocument()
        applyScoringMeta(doc?.data() ?? [:])
    }

    private func applyScoringMeta(_ data: [String: Any]) {
        serverExcluded = Set((data["excludedFixtureIds"] as? [Any] ?? []).compactMap { fsInt($0) })
        var first: [String: [String: Date]] = [:]
        for (league, raw) in data["firstTipMs"] as? [String: Any] ?? [:] {
            for (uid, ms) in raw as? [String: Any] ?? [:] {
                if let v = (ms as? NSNumber)?.doubleValue {
                    first[league, default: [:]][uid] = Date(timeIntervalSince1970: v / 1000)
                }
            }
        }
        serverFirstTip = first
    }

    /// Spiegelt scoreOneCommunity: ein angepfiffenes Spiel zählt nicht, wenn ein Mitglied fehlt, das beim
    /// Anpfiff schon Mitglied war und in diesem Wettbewerb bis dahin schon getippt hatte.
    private func scoringExclusions(in matchDict: [Int: MatchData],
                                   betsByUser: [String: [CommunityBet]],
                                   leagueNames: [Int: String]) -> Set<Int> {
        guard community.onlyFullyTipped == true else { return [] }
        let now = Date()
        let iso = ISO8601DateFormatter()
        func kickoff(_ m: MatchData) -> Date? { iso.date(from: m.fixture.date) }
        func started(_ m: MatchData) -> Bool {
            !["NS", "TBD", "PST", "CANC"].contains(m.fixture.status.short) && (kickoff(m).map { $0 <= now } ?? false)
        }

        var first = serverFirstTip
        var tippers: [Int: Set<String>] = [:]
        for (uid, bets) in betsByUser {
            for bet in bets {
                tippers[bet.fixtureId, default: []].insert(uid)
                guard let m = matchDict[bet.fixtureId], started(m), let ko = kickoff(m) else { continue }
                let l = leagueNames[m.league.id] ?? m.league.name
                if let f = first[l]?[uid], f <= ko { continue }
                first[l, default: [:]][uid] = ko
            }
        }

        var out = serverExcluded
        for (fid, m) in matchDict where started(m) && !out.contains(fid) {
            guard let ko = kickoff(m) else { continue }
            let l = leagueNames[m.league.id] ?? m.league.name
            let who = tippers[fid] ?? []
            let strict = community.fullyTippedStrict == true
            let missing = community.memberIds.contains { uid in
                if strict { return !who.contains(uid) }
                guard let f = first[l]?[uid], f <= ko else { return false }
                if let j = community.memberJoinedAt?[uid], j > ko { return false }
                return !who.contains(uid)
            }
            if missing { out.insert(fid) }
        }
        return out
    }

    // MARK: Ausgleichspunkte (Spätstarter)

    static let adjustmentBreakdownId = "_adjustment"

    /// Addiert die vom Admin vergebenen Ausgleichspunkte auf die Spielpunkte und zeigt sie in der
    /// Aufschlüsselung als eigene Zeile „Ausgleich".
    private func applyAdjustments(_ board: [UserPointsEntry]) -> [UserPointsEntry] {
        let adjustments = community.pointAdjustments ?? [:]
        return board.map { entry in
            guard let adj = adjustments[entry.id], adj != 0 else { return entry }
            var e = entry
            e.points += adj
            e.leagueBreakdown.append(LeaguePointsEntry(
                id: Self.adjustmentBreakdownId,
                leagueName: LanguageManager.shared.t("latejoin.adjustment"),
                points: adj, matchTips: []))
            return e
        }.sorted { $0.totalPoints > $1.totalPoints }
    }

    // MARK: Helpers

    private func calcPoints(tip: (home: Int, away: Int), match: MatchData) -> Int {
        let live = ["1H", "2H", "HT", "ET", "P", "LIVE"]
        let done = ["FT", "AET", "PEN", "AWD", "WO"]
        let s = match.fixture.status.short
        guard live.contains(s) || done.contains(s) else { return 0 }
        let aH = live.contains(s) ? (match.goals.home ?? 0) : (match.goals.home ?? -1)
        let aA = live.contains(s) ? (match.goals.away ?? 0) : (match.goals.away ?? -1)
        guard aH >= 0, aA >= 0 else { return 0 }
        var p = 0
        if tip.home == aH { p += 1 }
        if tip.away == aA { p += 1 }
        let td = tip.home - tip.away; let ad = aH - aA
        if td == ad { p += 2 }
        let tr = td > 0 ? 1 : (td < 0 ? -1 : 0)
        let ar = ad > 0 ? 1 : (ad < 0 ? -1 : 0)
        if tr == ar { p += 3 }
        return p
    }

    func shortName(_ email: String) -> String {
        let part = email.split(separator: "@").first.map(String.init) ?? email
        return part.prefix(1).uppercased() + part.dropFirst()
    }
}
