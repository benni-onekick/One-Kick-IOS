//
//  StatistikView.swift
//  One Kick
//

import SwiftUI
import Charts
import Combine
import FirebaseFirestore
import FirebaseAuth

// MARK: - Cache-Modelle

struct StatsData: Codable {
    var loadedAt: Date = Date()
    var totalTips: Int = 0
    var evaluatedTips: Int = 0
    var totalPoints: Int = 0
    var avgPointsPerTip: Double = 0
    var correctWinner: Int = 0
    var correctDraw: Int = 0
    var actualDraws: Int = 0          // Spiele, die tatsächlich unentschieden ausgingen
    var exactScore: Int = 0
    var correctHomeGoals: Int = 0
    var correctAwayGoals: Int = 0
    var correctGoalDiff: Int = 0
    var currentStreak: Int = 0
    var bestStreak: Int = 0
    var bestLeague: BestLeagueEntry? = nil
    var leagueBreakdown: [LeagueStatsEntry] = []
    var pointsOverTime: [PointEntry] = []
}

struct BestLeagueEntry: Codable {
    let leagueName: String
    let points: Int
    let tips: Int
}

struct LeagueStatsEntry: Codable, Identifiable {
    var id: String { leagueName }
    let leagueName: String
    let points: Int
    let evaluated: Int
}

struct PointEntry: Codable, Identifiable {
    var id: Double { date.timeIntervalSince1970 }
    let date: Date
    let cumulativePoints: Int
    let matchPoints: Int
}

/// Ein einmal gewertetes (abgeschlossenes) Tipp-Spiel. Wird persistent gesammelt (Union, nie schrumpfen),
/// damit „bewertete Spiele" stabil bleibt und bei Netzwerk-/Rate-Limit-Aussetzern nicht fällt.
/// Team-Felder erst ab 1.20 (ältere Einträge werden einmalig per Fixture-ID ergänzt).
struct EvaluatedFixture: Codable {
    let league: String
    let date: Date
    let tipHome: Int
    let tipAway: Int
    let goalsHome: Int
    let goalsAway: Int
    var homeTeamId: Int? = nil
    var awayTeamId: Int? = nil
    var homeTeam: String? = nil
    var awayTeam: String? = nil
    /// API-Runde, z. B. „Regular Season - 14" (ab 1.20; ältere Einträge werden nachgeladen).
    var round: String? = nil

    var points: Int {
        var pts = 0
        if tipHome == goalsHome { pts += 1 }
        if tipAway == goalsAway { pts += 1 }
        let td = tipHome - tipAway, ad = goalsHome - goalsAway
        if td == ad { pts += 2 }
        if td.signum() == ad.signum() { pts += 3 }
        return pts
    }

    func involves(teamId: Int) -> Bool { homeTeamId == teamId || awayTeamId == teamId }
}

// MARK: - Zusatz-Auswertungen (nicht gecacht)

struct TeamStatsEntry: Identifiable {
    let id: Int
    let name: String
    let points: Int
    let games: Int
    var avg: Double { games > 0 ? Double(points) / Double(games) : 0 }
}

struct FanBiasEntry: Identifiable {
    let id: Int
    let name: String
    let games: Int
    let tippedWin: Int
    let actualWin: Int
}

struct TipProfile {
    var favoriteTip: String? = nil
    var favoriteTipCount = 0
    var drawTipped = 0
    var actualDraws = 0
    var games = 0
    var homeWins = 0
    var homeWinsHit = 0
    var awayWins = 0
    var awayWinsHit = 0
}

struct StatsDetail {
    var base: StatsData
    var teams: [TeamStatsEntry] = []
    var fanBias: [FanBiasEntry] = []
    var profile = TipProfile()
}

// MARK: - Zeiträume & Einstellungen

struct StatsPeriod: Identifiable, Hashable {
    let id: String
    let start: Date?
    let end: Date?
    let label: String

    func contains(_ date: Date) -> Bool {
        if let start, date < start { return false }
        if let end, date >= end { return false }
        return true
    }
}

enum StatsScope: Hashable {
    case current
    case all
    case period(String)
    /// Frei gewählter Zeitraum (beide Tage inklusive).
    case custom(Date, Date)
}

/// Anzeigename einer API-Runde: „Regular Season - 14" → „14. Spieltag", sonst unverändert.
func statsRoundLabel(_ round: String) -> String {
    let lower = round.lowercased()
    if lower.hasPrefix("regular season"),
       let n = round.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap({ Int($0) }).last {
        return String(format: LanguageManager.shared.t("stats.matchdayX"), n)
    }
    return round
}

/// Lokale Statistik-Einstellungen: automatischer Saison-Neustart, eigene Neustarts, sichtbare Bereiche.
/// Es wird nie etwas gelöscht – Neustarts setzen nur Abschnittsgrenzen.
final class StatsPreferences: ObservableObject {
    static let shared = StatsPreferences()
    private let defaults = UserDefaults.standard

    /// Stichtag Saisonwechsel: 1. August (nach WM/EM im Juli, vor dem Start der meisten Ligen).
    static let seasonStartMonth = 8

    @Published var autoSeasonReset: Bool {
        didSet { defaults.set(autoSeasonReset, forKey: "stats_autoSeasonReset") }
    }
    @Published var manualResets: [Date] {
        didSet { defaults.set(manualResets.map(\.timeIntervalSince1970), forKey: "stats_manualResets") }
    }
    @Published var hiddenSections: Set<String> {
        didSet { defaults.set(Array(hiddenSections), forKey: "stats_hiddenSections") }
    }

    private init() {
        autoSeasonReset = defaults.object(forKey: "stats_autoSeasonReset") as? Bool ?? true
        manualResets = (defaults.array(forKey: "stats_manualResets") as? [Double] ?? [])
            .map { Date(timeIntervalSince1970: $0) }
        hiddenSections = Set(defaults.stringArray(forKey: "stats_hiddenSections") ?? [])
    }

    func isVisible(_ section: String) -> Bool { !hiddenSections.contains(section) }

    /// Neuer Abschnitt ab diesem Tag (auch rückwirkend oder in der Zukunft).
    func reset(from date: Date) {
        let day = Calendar.current.startOfDay(for: date)
        guard !manualResets.contains(where: { Calendar.current.isDate($0, inSameDayAs: day) }) else { return }
        manualResets.append(day)
    }

    /// Abschnitte aus den Grenzen bilden (älteste zuerst). Der letzte ist der aktuelle Abschnitt.
    func periods(earliestData: Date?) -> [StatsPeriod] {
        let cal = Calendar.current
        let now = Date()
        // Zukünftige Neustarts zählen erst ab ihrem Tag.
        var boundaries: [(date: Date, isSeason: Bool)] = manualResets.filter { $0 <= now }.map { ($0, false) }
        if autoSeasonReset, let earliest = earliestData {
            let firstYear = cal.component(.year, from: earliest)
            let lastYear = cal.component(.year, from: now)
            for year in firstYear...max(firstYear, lastYear) {
                guard let d = cal.date(from: DateComponents(year: year, month: Self.seasonStartMonth, day: 1)),
                      d > earliest, d <= now else { continue }
                boundaries.append((d, true))
            }
        }
        boundaries.sort { $0.date < $1.date }
        var unique: [(date: Date, isSeason: Bool)] = []
        for b in boundaries where !unique.contains(where: { cal.isDate($0.date, inSameDayAs: b.date) }) {
            unique.append(b)
        }
        guard !unique.isEmpty else { return [] }

        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .none
        var result: [StatsPeriod] = []
        result.append(StatsPeriod(id: "p:start", start: nil, end: unique[0].date,
                                  label: String(format: LanguageManager.shared.t("stats.untilX"),
                                                df.string(from: unique[0].date.addingTimeInterval(-1)))))
        for (i, b) in unique.enumerated() {
            let end = i + 1 < unique.count ? unique[i + 1].date : nil
            let label: String
            if b.isSeason {
                let y = cal.component(.year, from: b.date) % 100
                label = String(format: LanguageManager.shared.t("stats.seasonX"),
                               String(format: "%02d/%02d", y, (y + 1) % 100))
            } else {
                label = String(format: LanguageManager.shared.t("stats.fromX"), df.string(from: b.date))
            }
            result.append(StatsPeriod(id: "p:\(Int(b.date.timeIntervalSince1970))", start: b.date, end: end, label: label))
        }
        return result
    }
}

// MARK: - ViewModel

@MainActor
class StatistikViewModel: ObservableObject {
    /// Alle jemals gewerteten Tipps (persistenter, monotoner Cache).
    @Published private(set) var evaluated: [String: EvaluatedFixture] = [:]
    @Published var isLoading = false
    @Published var isRefreshing = false

    private var totalTips = 0
    private let api = APIFootballService()
    private let db  = Firestore.firestore()
    /// Fixture-IDs, deren Teams in dieser Sitzung schon nachgeladen wurden (auch erfolglos).
    private var teamBackfillTried = Set<Int>()

    private var cacheKey: String {
        let uid = Auth.auth().currentUser?.uid ?? "anon"
        return "statsCache_v3_\(uid)"
    }

    func load(communities: [CommunityModel]) async {
        guard !communities.isEmpty else { return }
        // Sofort den gesammelten Stand zeigen, dann frisch nachladen.
        if evaluated.isEmpty { evaluated = loadEvaluatedCache() }
        if evaluated.isEmpty { isLoading = true }
        await compute(communities: communities)
        isLoading = false
        await publishAllTimeStats()
    }

    func refresh(communities: [CommunityModel]) async {
        isRefreshing = true
        await compute(communities: communities)
        isRefreshing = false
        await publishAllTimeStats()
    }

    /// Gesamt-Statistik für Badges + Cache (BadgeSystem liest `statsCache_v3_<uid>`).
    private func publishAllTimeStats() async {
        let all = buildStats(from: entries(period: nil, league: nil, teamId: nil), totalTips: totalTips)
        if let enc = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(enc, forKey: cacheKey)
        }
        await BadgeSystem.shared.checkAndUnlock(from: all)
    }

    // MARK: Auswahl

    var earliestDate: Date? { evaluated.values.map(\.date).min() }

    /// Feste Reihenfolge (Datum, dann Schlüssel „<community>|<fixture>"). Ohne Schlüssel-Tiebreak
    /// sortierten Spiele mit gleicher Anstoßzeit bei jedem Öffnen anders → Serien sprangen.
    func entries(period: StatsPeriod?, league: String?, teamId: Int?, round: String? = nil) -> [EvaluatedFixture] {
        evaluated
            .sorted { $0.value.date != $1.value.date ? $0.value.date < $1.value.date : $0.key < $1.key }
            .map(\.value)
            .filter { ev in
            if let period, !period.contains(ev.date) { return false }
            if let league, ev.league != league { return false }
            if let teamId, !ev.involves(teamId: teamId) { return false }
            if let round, ev.round != round { return false }
            return true
        }
    }

    /// Runden (Spieltage) in einer Auswahl, chronologisch nach dem ersten Spiel der Runde.
    func rounds(in entries: [EvaluatedFixture]) -> [String] {
        var first: [String: Date] = [:]
        for ev in entries {
            guard let r = ev.round else { continue }
            first[r] = min(first[r] ?? ev.date, ev.date)
        }
        return first.sorted { $0.value < $1.value }.map(\.key)
    }

    func detail(for entries: [EvaluatedFixture]) -> StatsDetail {
        var d = StatsDetail(base: buildStats(from: entries, totalTips: entries.count))
        d.teams = teamStats(entries)
        d.fanBias = fanBias(entries)
        d.profile = tipProfile(entries)
        return d
    }

    /// Alle Mannschaften mit gewerteten Tipps (für die Mannschafts-Suche).
    func allTeams(in entries: [EvaluatedFixture]) -> [TeamStatsEntry] {
        teamStats(entries).sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    // MARK: Laden

    private func compute(communities: [CommunityModel]) async {
        guard let userId = Auth.auth().currentUser?.uid else { return }

        // 1. Alle Tipps aus allen Communities laden (kein Dedup — gleiche Partie aus 2 Communities zählt 2x).
        //    Community-ID mitführen → Schlüssel "<cid>|<fixtureId>" hält die Mehrfachzählung.
        var allBets: [(cid: String, fixtureId: Int, tip: (home: Int, away: Int))] = []
        await withTaskGroup(of: (String, [Int: (home: Int, away: Int)]).self) { group in
            for community in communities {
                guard let cid = community.id else { continue }
                group.addTask { (cid, await self.fetchBets(communityId: cid, userId: userId)) }
            }
            for await (cid, bets) in group {
                for (k, v) in bets { allBets.append((cid: cid, fixtureId: k, tip: v)) }
            }
        }

        // Keine Bets ladbar (Netzwerkfehler) → gesammelten Stand behalten.
        guard !allBets.isEmpty else { return }
        totalTips = allBets.count

        // 2. Alle Saisonspiele pro Liga laden (1 API-Call pro Liga)
        let allLeagueNames = Set(communities.flatMap { $0.activeLeagues })
        var fixtureMap: [Int: MatchData] = [:]
        var leagueForFixture: [Int: String] = [:]

        // 1. Juni = Frische-Saison-Stichtag (spiegelt Server SEASON_START), einheitlich zur Rangliste;
        // WM 2026 (ab 11. Juni) bleibt voll, alte 2025/26-Spiele fallen im Date-Range-Fallback raus.
        let seasonStart = "\(APIConfig.currentSeason)-06-01"
        let seasonEnd   = "\(APIConfig.currentSeason + 1)-06-30"

        await withTaskGroup(of: ([MatchData], String).self) { group in
            for leagueName in allLeagueNames {
                let leagueID = LeagueMapper.getID(for: leagueName)
                guard leagueID != 9999 else { continue }
                let maxMd = LeagueMapper.getMaxMatchday(for: leagueName)
                group.addTask {
                    // Layer 1: Vollständige Saison (eigener Disk-Cache)
                    var matches = await self.api.fetchAllSeasonFixtures(for: leagueID)

                    // Layer 2: Runden-Cache (teilt 30-Tage-Disk-Cache mit CommunityPunkteView)
                    if matches.isEmpty && maxMd > 0 {
                        var roundMatches: [MatchData] = []
                        for n in 1...maxMd {
                            roundMatches += await self.api.fetchMatchesForRoundCached(
                                leagueID, round: "Regular Season - \(n)"
                            )
                        }
                        if !roundMatches.isEmpty { matches = roundMatches }
                    }

                    // Layer 3: Datums-Bereich als letzter Ausweg
                    if matches.isEmpty {
                        matches = await self.api.fetchMatchesByDateRange(
                            for: leagueID, from: seasonStart, to: seasonEnd
                        )
                    }
                    return (matches, leagueName)
                }
            }
            for await (matches, leagueName) in group {
                for match in matches where fixtureMap[match.fixture.id] == nil {
                    fixtureMap[match.fixture.id] = match
                    leagueForFixture[match.fixture.id] = leagueName
                }
            }
        }

        // Supplemental: Fehlende Bet-Fixtures direkt nachladen (Playoff-Rounds etc.)
        let missingIds = Array(Set(allBets.map { $0.fixtureId }).subtracting(fixtureMap.keys))
        if !missingIds.isEmpty {
            for match in await api.fetchFixturesByIds(missingIds) {
                fixtureMap[match.fixture.id] = match
                leagueForFixture[match.fixture.id] = match.league.name
            }
        }

        // 3. Frisch abgeschlossene Tipp-Spiele in den persistenten Cache mergen (Union, nie schrumpfen).
        var merged = loadEvaluatedCache()
        let iso = ISO8601DateFormatter()
        let finishedStatuses: Set<String> = ["FT", "AET", "PEN", "AWD", "WO"]
        for (cid, fixtureId, tip) in allBets {
            guard let match = fixtureMap[fixtureId],
                  finishedStatuses.contains(match.fixture.status.short),
                  let aH = match.goals.home,
                  let aA = match.goals.away else { continue }
            merged["\(cid)|\(fixtureId)"] = Self.makeEntry(
                match: match, league: leagueForFixture[fixtureId] ?? match.league.name,
                date: iso.date(from: match.fixture.date) ?? Date(),
                tip: tip, goals: (aH, aA))
        }

        // 4. Ältere Einträge ohne Teams einmalig ergänzen (für Mannschafts-Statistik & Fan-Brille).
        var needTeams: [Int: [String]] = [:]
        for (key, ev) in merged where ev.homeTeamId == nil || ev.round == nil {
            guard let fid = Int(key.split(separator: "|").last ?? "") else { continue }
            needTeams[fid, default: []].append(key)
        }
        let toFetch = needTeams.keys.filter { fixtureMap[$0] == nil && !teamBackfillTried.contains($0) }
        teamBackfillTried.formUnion(toFetch)
        if !toFetch.isEmpty {
            for match in await api.fetchFixturesByIds(Array(toFetch)) { fixtureMap[match.fixture.id] = match }
        }
        for (fid, keys) in needTeams {
            guard let match = fixtureMap[fid] else { continue }
            for key in keys {
                guard var ev = merged[key] else { continue }
                ev.homeTeamId = match.teams.home.id
                ev.awayTeamId = match.teams.away.id
                ev.homeTeam = match.teams.home.name
                ev.awayTeam = match.teams.away.name
                ev.round = match.league.round
                merged[key] = ev
            }
        }

        saveEvaluatedCache(merged)
        evaluated = merged
    }

    private static func makeEntry(match: MatchData, league: String, date: Date,
                                  tip: (home: Int, away: Int), goals: (Int, Int)) -> EvaluatedFixture {
        EvaluatedFixture(league: league, date: date,
                         tipHome: tip.home, tipAway: tip.away,
                         goalsHome: goals.0, goalsAway: goals.1,
                         homeTeamId: match.teams.home.id, awayTeamId: match.teams.away.id,
                         homeTeam: match.teams.home.name, awayTeam: match.teams.away.name,
                         round: match.league.round)
    }

    // MARK: Auswertungen

    /// Berechnet alle Kennzahlen aus einer Menge gewerteter Spiele.
    private func buildStats(from entries: [EvaluatedFixture], totalTips: Int) -> StatsData {
        var data = StatsData()
        data.totalTips = totalTips
        data.evaluatedTips = entries.count

        var leagueAcc: [String: (pts: Int, evaluated: Int)] = [:]
        var timeEntries: [(date: Date, pts: Int)] = []

        for ev in entries {
            let pts = ev.points
            data.totalPoints += pts

            let td = ev.tipHome - ev.tipAway
            let ad = ev.goalsHome - ev.goalsAway

            if td.signum() == ad.signum()                              { data.correctWinner += 1 }
            if ad == 0                                                 { data.actualDraws  += 1 }
            if td == 0 && ad == 0                                      { data.correctDraw   += 1 }
            if ev.tipHome == ev.goalsHome && ev.tipAway == ev.goalsAway { data.exactScore   += 1 }
            if ev.tipHome == ev.goalsHome                              { data.correctHomeGoals += 1 }
            if ev.tipAway == ev.goalsAway                              { data.correctAwayGoals += 1 }
            if td == ad                                                { data.correctGoalDiff  += 1 }

            var entry = leagueAcc[ev.league] ?? (pts: 0, evaluated: 0)
            entry.pts += pts
            entry.evaluated += 1
            leagueAcc[ev.league] = entry

            timeEntries.append((date: ev.date, pts: pts))
        }

        data.avgPointsPerTip = data.evaluatedTips > 0
            ? Double(data.totalPoints) / Double(data.evaluatedTips) : 0

        data.leagueBreakdown = leagueAcc.map {
            LeagueStatsEntry(leagueName: $0.key, points: $0.value.pts, evaluated: $0.value.evaluated)
        }.sorted {
            let a0 = $0.evaluated > 0 ? Double($0.points) / Double($0.evaluated) : 0
            let a1 = $1.evaluated > 0 ? Double($1.points) / Double($1.evaluated) : 0
            return a0 != a1 ? a0 > a1 : $0.leagueName < $1.leagueName
        }

        data.bestLeague = data.leagueBreakdown.first.map {
            BestLeagueEntry(leagueName: $0.leagueName, points: $0.points, tips: $0.evaluated)
        }

        // Punkteverlauf aufsteigend nach Datum – stabil (gleiche Zeit → Eingangsreihenfolge, die
        // `entries(...)` bereits eindeutig festlegt).
        let sorted = timeEntries.enumerated()
            .sorted { $0.element.date != $1.element.date ? $0.element.date < $1.element.date : $0.offset < $1.offset }
            .map(\.element)
        var cum = 0
        data.pointsOverTime = sorted.map {
            cum += $0.pts
            return PointEntry(date: $0.date, cumulativePoints: cum, matchPoints: $0.pts)
        }

        var streak = 0; var best = 0
        for e in sorted { streak = e.pts > 0 ? streak + 1 : 0; best = max(best, streak) }
        data.bestStreak = best

        var current = 0
        for e in sorted.reversed() {
            if e.pts > 0 { current += 1 } else { break }
        }
        data.currentStreak = current
        data.loadedAt = Date()
        return data
    }

    private func teamStats(_ entries: [EvaluatedFixture]) -> [TeamStatsEntry] {
        var acc: [Int: (name: String, pts: Int, games: Int)] = [:]
        for ev in entries {
            let pts = ev.points
            for (id, name) in [(ev.homeTeamId, ev.homeTeam), (ev.awayTeamId, ev.awayTeam)] {
                guard let id, let name else { continue }
                var e = acc[id] ?? (name: name, pts: 0, games: 0)
                e.pts += pts
                e.games += 1
                acc[id] = e
            }
        }
        return acc.map { TeamStatsEntry(id: $0.key, name: $0.value.name, points: $0.value.pts, games: $0.value.games) }
            .sorted {
                if $0.games != $1.games { return $0.games > $1.games }
                if $0.avg != $1.avg { return $0.avg > $1.avg }
                return $0.name < $1.name
            }
    }

    /// Fan-Brille: Wie oft wurde dem Lieblingsteam ein Sieg getippt vs. wie oft hat es gewonnen.
    private func fanBias(_ entries: [EvaluatedFixture]) -> [FanBiasEntry] {
        UserSettings.shared.favoriteTeams.compactMap { fav in
            var games = 0, tippedWin = 0, actualWin = 0
            for ev in entries where ev.involves(teamId: fav.id) {
                games += 1
                let isHome = ev.homeTeamId == fav.id
                let tipDiff = isHome ? ev.tipHome - ev.tipAway : ev.tipAway - ev.tipHome
                let realDiff = isHome ? ev.goalsHome - ev.goalsAway : ev.goalsAway - ev.goalsHome
                if tipDiff > 0 { tippedWin += 1 }
                if realDiff > 0 { actualWin += 1 }
            }
            guard games > 0 else { return nil }
            return FanBiasEntry(id: fav.id, name: fav.name, games: games, tippedWin: tippedWin, actualWin: actualWin)
        }
    }

    private func tipProfile(_ entries: [EvaluatedFixture]) -> TipProfile {
        var p = TipProfile()
        p.games = entries.count
        var tipCounts: [String: Int] = [:]
        for ev in entries {
            tipCounts["\(ev.tipHome):\(ev.tipAway)", default: 0] += 1
            if ev.tipHome == ev.tipAway { p.drawTipped += 1 }
            let ad = ev.goalsHome - ev.goalsAway
            let td = ev.tipHome - ev.tipAway
            if ad == 0 { p.actualDraws += 1 }
            if ad > 0 { p.homeWins += 1; if td > 0 { p.homeWinsHit += 1 } }
            if ad < 0 { p.awayWins += 1; if td < 0 { p.awayWinsHit += 1 } }
        }
        // Gleichstand → kleinster Tipp-String gewinnt (sonst wechselt die Anzeige zufällig).
        if let top = tipCounts.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }) {
            p.favoriteTip = top.key
            p.favoriteTipCount = top.value
        }
        return p
    }

    // MARK: Persistenz

    private func fetchBets(communityId: String, userId: String) async -> [Int: (home: Int, away: Int)] {
        do {
            let snapshot = try await db.collection("communities")
                .document(communityId).collection("bets")
                .whereField("userId", isEqualTo: userId)
                .getDocuments()
            var result: [Int: (home: Int, away: Int)] = [:]
            for doc in snapshot.documents {
                let d = doc.data()
                if let fId = d["fixtureId"] as? Int,
                   let h = d["homeGoals"] as? Int,
                   let a = d["awayGoals"] as? Int {
                    result[fId] = (home: h, away: a)
                }
            }
            return result
        } catch { return [:] }
    }

    private var evaluatedCacheKey: String {
        let uid = Auth.auth().currentUser?.uid ?? "anon"
        return "statsEvaluated_v1_\(uid)"
    }

    private func loadEvaluatedCache() -> [String: EvaluatedFixture] {
        guard let d = UserDefaults.standard.data(forKey: evaluatedCacheKey),
              let dec = try? JSONDecoder().decode([String: EvaluatedFixture].self, from: d) else { return [:] }
        return dec
    }

    private func saveEvaluatedCache(_ map: [String: EvaluatedFixture]) {
        if let enc = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(enc, forKey: evaluatedCacheKey)
        }
    }
}

// MARK: - StatistikView

struct StatistikView: View {
    @EnvironmentObject var communityManager: CommunityManager
    @StateObject private var viewModel = StatistikViewModel()
    @ObservedObject private var prefs = StatsPreferences.shared
    @ObservedObject private var userSettings = UserSettings.shared
    @State private var showProfileSheet = false
    @State private var showSettings = false
    @State private var showTeamPicker = false
    @State private var scope: StatsScope = .current
    @State private var leagueFilter: String? = nil
    @State private var teamFilter: TeamStatsEntry? = nil
    @State private var roundFilter: String? = nil
    @State private var showRangePicker = false

    private var periods: [StatsPeriod] { prefs.periods(earliestData: viewModel.earliestDate) }

    private var selectedPeriod: StatsPeriod? {
        switch scope {
        case .all: return nil
        case .current: return periods.last
        case .period(let id): return periods.first { $0.id == id }
        case .custom(let from, let to):
            let cal = Calendar.current
            let start = cal.startOfDay(for: from)
            let end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: to))
            return StatsPeriod(id: "custom", start: start, end: end, label: Self.rangeLabel(from, to))
        }
    }

    static func rangeLabel(_ from: Date, _ to: Date) -> String {
        let df = DateFormatter()
        df.dateFormat = "d.M.yy"
        return Calendar.current.isDate(from, inSameDayAs: to)
            ? df.string(from: from) : "\(df.string(from: from)) – \(df.string(from: to))"
    }

    private var scopeLabel: String {
        switch scope {
        case .all: return LanguageManager.shared.t("stats.scopeAll")
        case .current: return periods.isEmpty ? LanguageManager.shared.t("stats.scopeAll")
                                              : LanguageManager.shared.t("stats.scopeCurrent")
        case .period, .custom: return selectedPeriod?.label ?? LanguageManager.shared.t("stats.scopeAll")
        }
    }

    /// Spiele des gewählten Zeitraums (ohne Wettbewerbs-/Team-Filter) – Basis für die Filter-Menüs.
    private var periodEntries: [EvaluatedFixture] {
        viewModel.entries(period: selectedPeriod, league: nil, teamId: nil)
    }

    private var filteredEntries: [EvaluatedFixture] {
        viewModel.entries(period: selectedPeriod, league: leagueFilter, teamId: teamFilter?.id, round: roundFilter)
    }

    /// Spieltage des gewählten Wettbewerbs im gewählten Zeitraum.
    private var availableRounds: [String] {
        guard leagueFilter != nil else { return [] }
        return viewModel.rounds(in: viewModel.entries(period: selectedPeriod, league: leagueFilter, teamId: nil))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.oneKickBlack.ignoresSafeArea()

                VStack(spacing: 0) {
                    OneKickHeader(onProfile: {
                        HapticManager.instance.impact(style: .light)
                        showProfileSheet = true
                    })

                    if viewModel.isLoading {
                        loadingView
                    } else if viewModel.evaluated.isEmpty {
                        emptyState
                    } else {
                        filterBar
                        let detail = viewModel.detail(for: filteredEntries)
                        ScrollView {
                            LazyVStack(spacing: 18) {
                                if detail.base.evaluatedTips == 0 {
                                    noDataInSelection
                                } else {
                                    summaryCard(detail.base)
                                    if prefs.isVisible("precision") { praezisionSection(detail.base) }
                                    if prefs.isVisible("streak") { streakCard(detail.base) }
                                    if prefs.isVisible("profile") { profileSection(detail.profile) }
                                    if prefs.isVisible("fan") && teamFilter == nil && !detail.fanBias.isEmpty {
                                        fanSection(detail.fanBias)
                                    }
                                    if prefs.isVisible("leagues") && leagueFilter == nil && !detail.base.leagueBreakdown.isEmpty {
                                        ligaSection(detail.base)
                                    }
                                    if prefs.isVisible("teams") && teamFilter == nil && !detail.teams.isEmpty {
                                        teamSection(detail.teams)
                                    }
                                    if prefs.isVisible("chart") && detail.base.pointsOverTime.count >= 2 {
                                        chartSection(detail.base)
                                    }
                                }
                                Spacer(minLength: 80)
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                        }
                        .refreshable { await viewModel.refresh(communities: communityManager.communities) }
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showProfileSheet) {
                ProfileView()
            }
            .sheet(isPresented: $showSettings) {
                StatsSettingsSheet()
            }
            .sheet(isPresented: $showRangePicker) {
                StatsRangeSheet(earliest: viewModel.earliestDate) { from, to in
                    scope = .custom(from, to)
                    roundFilter = nil
                }
            }
            .onChange(of: leagueFilter) { _, _ in roundFilter = nil }
            .sheet(isPresented: $showTeamPicker) {
                StatsTeamPickerSheet(teams: viewModel.allTeams(in: periodEntries.filter {
                    leagueFilter == nil || $0.league == leagueFilter
                })) { teamFilter = $0 }
            }
            .task { await viewModel.load(communities: communityManager.communities) }
            .onChange(of: communityManager.communities) { _, communities in
                guard !communities.isEmpty else { return }
                Task { await viewModel.load(communities: communities) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .leaderboardUpdated)) { _ in
                Task { await viewModel.refresh(communities: communityManager.communities) }
            }
        }
    }

    // MARK: - Filterleiste

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    if !periods.isEmpty {
                        Button(LanguageManager.shared.t("stats.scopeCurrent")) { scope = .current }
                    }
                    Button(LanguageManager.shared.t("stats.scopeAll")) { scope = .all }
                    let older = periods.dropLast().reversed().filter { p in
                        viewModel.evaluated.values.contains { p.contains($0.date) }
                    }
                    if !older.isEmpty {
                        Divider()
                        ForEach(Array(older)) { p in
                            Button(p.label) { scope = .period(p.id) }
                        }
                    }
                    Divider()
                    Button(LanguageManager.shared.t("stats.customRange")) { showRangePicker = true }
                } label: {
                    filterChip(icon: "calendar", text: scopeLabel, active: true)
                }

                Menu {
                    Button(LanguageManager.shared.t("stats.allCompetitions")) { leagueFilter = nil }
                    Divider()
                    ForEach(Array(Set(periodEntries.map(\.league))).sorted {
                        LeagueMapper.sortOrder(for: $0) < LeagueMapper.sortOrder(for: $1)
                    }, id: \.self) { league in
                        Button(league) { leagueFilter = league }
                    }
                } label: {
                    filterChip(icon: "trophy",
                               text: leagueFilter ?? LanguageManager.shared.t("stats.allCompetitions"),
                               active: leagueFilter != nil)
                }

                if !availableRounds.isEmpty {
                    Menu {
                        Button(LanguageManager.shared.t("stats.allMatchdays")) { roundFilter = nil }
                        Divider()
                        ForEach(availableRounds, id: \.self) { r in
                            Button(statsRoundLabel(r)) { roundFilter = r }
                        }
                    } label: {
                        filterChip(icon: "list.number",
                                   text: roundFilter.map(statsRoundLabel) ?? LanguageManager.shared.t("stats.allMatchdays"),
                                   active: roundFilter != nil)
                    }
                }

                Button(action: {
                    HapticManager.instance.impact(style: .light)
                    if teamFilter != nil { teamFilter = nil } else { showTeamPicker = true }
                }) {
                    filterChip(icon: teamFilter == nil ? "shield" : "xmark.circle.fill",
                               text: teamFilter.map { teamNameWithFlag($0.name) } ?? LanguageManager.shared.t("stats.team"),
                               active: teamFilter != nil)
                }

                Button(action: {
                    HapticManager.instance.impact(style: .light)
                    showSettings = true
                }) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .background(Color.oneKickDarkGray)
                        .clipShape(Circle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }

    private func filterChip(icon: String, text: String, active: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold))
            Text(text).font(.system(size: 13, weight: .semibold)).lineLimit(1)
        }
        .foregroundColor(active ? .black : .white)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(active ? Color.oneKickNeon : Color.oneKickDarkGray)
        .clipShape(Capsule())
    }

    private var noDataInSelection: some View {
        VStack(spacing: 12) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 40)).foregroundColor(.gray.opacity(0.5))
            Text(LanguageManager.shared.t("stats.noData"))
                .font(.subheadline).foregroundColor(.gray).multilineTextAlignment(.center)
            Button(LanguageManager.shared.t("stats.resetFilters")) {
                scope = .current; leagueFilter = nil; teamFilter = nil; roundFilter = nil
            }
            .font(.subheadline.bold()).foregroundColor(.oneKickNeon)
        }
        .frame(maxWidth: .infinity).padding(.top, 60)
    }

    // MARK: - Tipp-Profil

    private func profileSection(_ p: TipProfile) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(LanguageManager.shared.t("stats.profile"))
            VStack(spacing: 0) {
                if let tip = p.favoriteTip {
                    profileRow(LanguageManager.shared.t("stats.favoriteTip"), value: tip,
                               detail: String(format: LanguageManager.shared.t("stats.timesX"), p.favoriteTipCount))
                    rowDivider
                }
                profileRow(LanguageManager.shared.t("stats.drawTipped"),
                           value: percent(p.drawTipped, of: p.games),
                           detail: String(format: LanguageManager.shared.t("stats.drawActualX"),
                                          percent(p.actualDraws, of: p.games)))
                rowDivider
                profileRow(LanguageManager.shared.t("stats.homeWinHit"),
                           value: percent(p.homeWinsHit, of: p.homeWins),
                           detail: "\(p.homeWinsHit) / \(p.homeWins)")
                rowDivider
                profileRow(LanguageManager.shared.t("stats.awayWinHit"),
                           value: percent(p.awayWinsHit, of: p.awayWins),
                           detail: "\(p.awayWinsHit) / \(p.awayWins)")
            }
            .background(Color.oneKickDarkGray)
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.05), lineWidth: 1))
        }
    }

    private func profileRow(_ title: String, value: String, detail: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline).foregroundColor(.white)
                Text(detail).font(.system(size: 10)).foregroundColor(.gray)
            }
            Spacer()
            Text(value).font(.system(size: 18, weight: .black)).foregroundColor(.oneKickNeon)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var rowDivider: some View {
        Divider().background(Color.white.opacity(0.06)).padding(.leading, 16)
    }

    private func percent(_ part: Int, of total: Int) -> String {
        guard total > 0 else { return "–" }
        return "\(Int((Double(part) / Double(total) * 100).rounded())) %"
    }

    // MARK: - Fan-Brille

    private func fanSection(_ entries: [FanBiasEntry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(LanguageManager.shared.t("stats.fanGlasses"))
            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { idx, e in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(teamNameWithFlag(e.name)).font(.subheadline).bold().foregroundColor(.white)
                            Spacer()
                            Text(String(format: LanguageManager.shared.t("stats.gamesX"), e.games))
                                .font(.system(size: 10)).foregroundColor(.gray)
                        }
                        fanBar(LanguageManager.shared.t("stats.fanTipped"), part: e.tippedWin, total: e.games, color: .oneKickNeon)
                        fanBar(LanguageManager.shared.t("stats.fanActual"), part: e.actualWin, total: e.games, color: .white)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    if idx < entries.count - 1 { rowDivider }
                }
            }
            .background(Color.oneKickDarkGray)
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.05), lineWidth: 1))
        }
    }

    private func fanBar(_ label: String, part: Int, total: Int, color: Color) -> some View {
        let pct = total > 0 ? Double(part) / Double(total) : 0
        return HStack(spacing: 10) {
            Text(label).font(.system(size: 11)).foregroundColor(.gray).frame(width: 130, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.06))
                    RoundedRectangle(cornerRadius: 3).fill(color).frame(width: max(0, geo.size.width * pct))
                }
            }
            .frame(height: 6)
            Text(percent(part, of: total)).font(.system(size: 12, weight: .bold)).foregroundColor(color)
                .frame(width: 44, alignment: .trailing)
        }
    }

    // MARK: - Mannschaften

    private func teamSection(_ teams: [TeamStatsEntry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionHeader(LanguageManager.shared.t("stats.teams"))
                Spacer()
                Button(LanguageManager.shared.t("stats.showAllTeams")) { showTeamPicker = true }
                    .font(.system(size: 11, weight: .bold)).foregroundColor(.oneKickNeon)
            }
            VStack(spacing: 0) {
                let top = Array(teams.prefix(5))
                ForEach(Array(top.enumerated()), id: \.element.id) { idx, t in
                    Button(action: {
                        HapticManager.instance.impact(style: .light)
                        teamFilter = t
                    }) {
                        HStack(spacing: 12) {
                            Text(teamNameWithFlag(t.name)).font(.subheadline).bold()
                                .foregroundColor(.white).lineLimit(1)
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(String(format: "%.1f Ø", t.avg))
                                    .font(.system(size: 13, weight: .black)).foregroundColor(.white)
                                Text(String(format: LanguageManager.shared.t("stats.gamesX"), t.games))
                                    .font(.system(size: 10)).foregroundColor(.gray)
                            }
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundColor(.gray)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if idx < top.count - 1 { rowDivider }
                }
            }
            .background(Color.oneKickDarkGray)
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.05), lineWidth: 1))
        }
    }

    // MARK: - Summary

    private func summaryCard(_ s: StatsData) -> some View {
        HStack(spacing: 0) {
            summaryCol(value: "\(s.totalPoints)", label: LanguageManager.shared.t("stats.totalPoints"), color: .oneKickNeon)
            Divider().background(Color.white.opacity(0.08)).frame(height: 50)
            summaryCol(value: String(format: "%.1f", s.avgPointsPerTip), label: LanguageManager.shared.t("stats.perGame"), sublabel: LanguageManager.shared.t("stats.maxPts"), color: .white)
            Divider().background(Color.white.opacity(0.08)).frame(height: 50)
            summaryCol(value: "\(s.evaluatedTips)", label: LanguageManager.shared.t("stats.evaluated"), sublabel: LanguageManager.shared.t("stats.tipsEvaluated"), color: .gray)
        }
        .padding(.vertical, 18)
        .background(Color.oneKickDarkGray)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.oneKickNeon.opacity(0.3), lineWidth: 1))
    }

    private func summaryCol(value: String, label: String, sublabel: String? = nil, color: Color) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 26, weight: .black))
                .foregroundColor(color)
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.gray)
            if let sub = sublabel {
                Text(sub)
                    .font(.system(size: 9))
                    .foregroundColor(.gray.opacity(0.5))
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Präzisions-Grid

    private func praezisionSection(_ s: StatsData) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(LanguageManager.shared.t("stats.precision"))

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                praezisionCard(
                    title: LanguageManager.shared.t("stats.correctTrend"),
                    count: s.correctWinner,
                    total: s.evaluatedTips,
                    color: .oneKickNeon
                )
                praezisionCard(
                    title: LanguageManager.shared.t("stats.draw"),
                    count: s.correctDraw,
                    total: s.actualDraws,
                    color: Color(red: 0.6, green: 0.6, blue: 1.0)
                )
                praezisionCard(
                    title: LanguageManager.shared.t("stats.exactScore"),
                    count: s.exactScore,
                    total: s.evaluatedTips,
                    color: Color(red: 1.0, green: 0.7, blue: 0.2)
                )
                praezisionCard(
                    title: LanguageManager.shared.t("stats.goalRatio"),
                    count: s.correctGoalDiff,
                    total: s.evaluatedTips,
                    color: Color(red: 0.35, green: 0.85, blue: 0.55)
                )
                praezisionCard(
                    title: LanguageManager.shared.t("stats.homeGoals"),
                    count: s.correctHomeGoals,
                    total: s.evaluatedTips,
                    color: Color(red: 0.4, green: 0.8, blue: 1.0)
                )
                praezisionCard(
                    title: LanguageManager.shared.t("stats.awayGoals"),
                    count: s.correctAwayGoals,
                    total: s.evaluatedTips,
                    color: Color(red: 1.0, green: 0.45, blue: 0.45)
                )
            }
        }
    }

    private func praezisionCard(title: String, count: Int, total: Int, color: Color) -> some View {
        let pct = total > 0 ? Double(count) / Double(total) : 0

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer()
                Text("\(Int(pct * 100))%")
                    .font(.system(size: 13, weight: .black))
                    .foregroundColor(color)
            }

            Text("\(count) / \(total)")
                .font(.system(size: 20, weight: .black))
                .foregroundColor(.white)

            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.gray)
                .lineLimit(1)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.white.opacity(0.06))
                        .frame(height: 3)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color)
                        .frame(width: max(0, geo.size.width * pct), height: 3)
                }
            }
            .frame(height: 3)
        }
        .padding(14)
        .background(Color.oneKickDarkGray)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.05), lineWidth: 1))
    }

    // MARK: - Streak

    private func streakCard(_ s: StatsData) -> some View {
        HStack(spacing: 0) {
            streakCol(
                value: "\(s.currentStreak)",
                label: LanguageManager.shared.t("stats.currentStreak"),
                sublabel: LanguageManager.shared.t("stats.consecutivePts"),
                icon: "flame.fill",
                color: s.currentStreak > 0 ? .orange : .gray
            )
            Divider().background(Color.white.opacity(0.08)).frame(height: 50)
            streakCol(
                value: "\(s.bestStreak)",
                label: LanguageManager.shared.t("stats.bestStreak"),
                sublabel: LanguageManager.shared.t("stats.longestStreak"),
                icon: "star.fill",
                color: .oneKickNeon
            )
        }
        .padding(.vertical, 16)
        .background(Color.oneKickDarkGray)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.05), lineWidth: 1))
    }

    private func streakCol(value: String, label: String, sublabel: String, icon: String, color: Color) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundColor(color)
                Text(value)
                    .font(.system(size: 28, weight: .black))
                    .foregroundColor(color)
            }
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.gray)
            Text(sublabel)
                .font(.system(size: 9))
                .foregroundColor(.gray.opacity(0.5))
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Liga-Breakdown

    private func ligaSection(_ s: StatsData) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(LanguageManager.shared.t("stats.top5Leagues"))

            VStack(spacing: 0) {
                let top5 = Array(s.leagueBreakdown.prefix(5))
                ForEach(Array(top5.enumerated()), id: \.element.id) { idx, entry in
                    let avg = entry.evaluated > 0 ? Double(entry.points) / Double(entry.evaluated) : 0.0
                    Button(action: {
                        HapticManager.instance.impact(style: .light)
                        leagueFilter = entry.leagueName
                    }) {
                        HStack(spacing: 12) {
                            Text("#\(idx + 1)")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(idx == 0 ? .oneKickNeon : .gray)
                                .frame(width: 28)

                            Text(entry.leagueName)
                                .font(.subheadline).bold()
                                .foregroundColor(.white)
                                .lineLimit(1)

                            Spacer()

                            VStack(alignment: .trailing, spacing: 2) {
                                Text(String(format: "%.1f Ø/Spiel", avg))
                                    .font(.system(size: 13, weight: .black))
                                    .foregroundColor(idx == 0 ? .oneKickNeon : .white)
                                Text(String(format: LanguageManager.shared.t("stats.gamesX"), entry.evaluated))
                                    .font(.system(size: 10))
                                    .foregroundColor(.gray)
                            }
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold)).foregroundColor(.gray)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if idx < top5.count - 1 {
                        Divider()
                            .background(Color.white.opacity(0.06))
                            .padding(.leading, 56)
                    }
                }
            }
            .background(Color.oneKickDarkGray)
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.05), lineWidth: 1))
        }
    }

    // MARK: - Chart

    private func chartSection(_ s: StatsData) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Punkteverlauf")

            Chart(s.pointsOverTime) { entry in
                LineMark(
                    x: .value("Datum", entry.date),
                    y: .value("Punkte", entry.cumulativePoints)
                )
                .foregroundStyle(Color.oneKickNeon)
                .lineStyle(StrokeStyle(lineWidth: 2))

                AreaMark(
                    x: .value("Datum", entry.date),
                    y: .value("Punkte", entry.cumulativePoints)
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color.oneKickNeon.opacity(0.25), Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .month)) { _ in
                    AxisValueLabel(format: .dateTime.month(.abbreviated))
                        .foregroundStyle(Color.gray)
                }
            }
            .chartYAxis {
                AxisMarks { val in
                    AxisValueLabel()
                        .foregroundStyle(Color.gray)
                    AxisGridLine()
                        .foregroundStyle(Color.white.opacity(0.06))
                }
            }
            .frame(height: 200)
            .padding(16)
            .background(Color.oneKickDarkGray)
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.05), lineWidth: 1))
        }
    }

    // MARK: - Helper Views

    private func sectionHeader(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .bold))
            .foregroundColor(.gray)
            .tracking(0.5)
            .padding(.leading, 4)
    }

    private var loadingView: some View {
        VStack(spacing: 14) {
            ProgressView().tint(.oneKickNeon).scaleEffect(1.2)
            Text(LanguageManager.shared.t("stats.calculating"))
                .font(.caption).foregroundColor(.gray)
            Text(LanguageManager.shared.t("stats.calculatingDesc"))
                .font(.system(size: 10)).foregroundColor(.gray.opacity(0.6))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 80)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 50))
                .foregroundColor(.gray.opacity(0.4))
            Text(LanguageManager.shared.t("stats.empty"))
                .font(.headline).bold().foregroundColor(.white)
            Text(LanguageManager.shared.t("stats.emptyDesc"))
                .font(.caption).foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 80)
    }
}

// MARK: - Statistik-Einstellungen

struct StatsSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var prefs = StatsPreferences.shared
    @State private var showResetConfirm = false
    @State private var resetDate = Date()

    private let sections: [(key: String, title: String)] = [
        ("precision", "stats.precision"),
        ("streak", "stats.sectionStreak"),
        ("profile", "stats.profile"),
        ("fan", "stats.fanGlasses"),
        ("leagues", "stats.sectionLeagues"),
        ("teams", "stats.teams"),
        ("chart", "stats.sectionChart"),
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                Color.oneKickBlack.ignoresSafeArea()
                List {
                    Section {
                        Toggle(isOn: $prefs.autoSeasonReset) {
                            Text(LanguageManager.shared.t("stats.autoReset")).foregroundColor(.white)
                        }
                        .tint(.oneKickNeon)
                        .listRowBackground(Color.oneKickDarkGray)

                        DatePicker(LanguageManager.shared.t("stats.resetFrom"),
                                   selection: $resetDate, displayedComponents: .date)
                            .foregroundColor(.white).tint(.oneKickNeon)
                            .listRowBackground(Color.oneKickDarkGray)

                        Button(action: { showResetConfirm = true }) {
                            Text(LanguageManager.shared.t("stats.resetNow"))
                                .font(.headline).foregroundColor(.oneKickNeon)
                        }
                        .listRowBackground(Color.oneKickDarkGray)
                    } footer: {
                        Text(LanguageManager.shared.t("stats.autoResetDesc"))
                            .font(.caption).foregroundColor(.gray)
                    }

                    if !prefs.manualResets.isEmpty {
                        Section {
                            ForEach(prefs.manualResets.sorted(by: >), id: \.self) { date in
                                HStack {
                                    Text(date.formatted(date: .long, time: .omitted)).foregroundColor(.white)
                                    Spacer()
                                    Button(LanguageManager.shared.t("stats.removeReset")) {
                                        prefs.manualResets.removeAll { $0 == date }
                                    }
                                    .font(.caption.bold()).foregroundColor(.red)
                                    .buttonStyle(.plain)
                                }
                                .listRowBackground(Color.oneKickDarkGray)
                            }
                        } header: {
                            Text(LanguageManager.shared.t("stats.resets"))
                                .font(.caption).bold().foregroundColor(.gray)
                        }
                    }

                    Section {
                        ForEach(sections, id: \.key) { section in
                            Toggle(isOn: Binding(
                                get: { prefs.isVisible(section.key) },
                                set: { visible in
                                    if visible { prefs.hiddenSections.remove(section.key) }
                                    else { prefs.hiddenSections.insert(section.key) }
                                }
                            )) {
                                Text(LanguageManager.shared.t(section.title).capitalized(with: .current))
                                    .foregroundColor(.white)
                            }
                            .tint(.oneKickNeon)
                            .listRowBackground(Color.oneKickDarkGray)
                        }
                    } header: {
                        Text(LanguageManager.shared.t("stats.sections"))
                            .font(.caption).bold().foregroundColor(.gray)
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle(LanguageManager.shared.t("stats.settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(LanguageManager.shared.t("action.done")) { dismiss() }
                        .font(.headline).foregroundColor(.oneKickNeon)
                }
            }
            .confirmationDialog(LanguageManager.shared.t("stats.resetConfirmTitle"),
                                isPresented: $showResetConfirm, titleVisibility: .visible) {
                Button(LanguageManager.shared.t("stats.resetNow")) {
                    HapticManager.instance.notification(type: .success)
                    prefs.reset(from: resetDate)
                }
                Button(LanguageManager.shared.t("action.cancel"), role: .cancel) {}
            } message: {
                Text(String(format: LanguageManager.shared.t("stats.resetConfirmMsg"),
                            resetDate.formatted(date: .long, time: .omitted)))
            }
        }
    }
}

// MARK: - Mannschafts-Suche

struct StatsTeamPickerSheet: View {
    let teams: [TeamStatsEntry]
    let onSelect: (TeamStatsEntry) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var filtered: [TeamStatsEntry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return teams }
        return teams.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.oneKickBlack.ignoresSafeArea()
                List(filtered) { team in
                    Button(action: {
                        HapticManager.instance.impact(style: .light)
                        onSelect(team)
                        dismiss()
                    }) {
                        HStack {
                            Text(teamNameWithFlag(team.name)).foregroundColor(.white).lineLimit(1)
                            Spacer()
                            Text(String(format: LanguageManager.shared.t("stats.gamesX"), team.games))
                                .font(.caption).foregroundColor(.gray)
                        }
                    }
                    .listRowBackground(Color.oneKickDarkGray)
                }
                .scrollContentBackground(.hidden)
                .overlay {
                    if teams.isEmpty {
                        Text(LanguageManager.shared.t("stats.noData"))
                            .font(.subheadline).foregroundColor(.gray)
                            .multilineTextAlignment(.center).padding()
                    }
                }
            }
            .searchable(text: $query, prompt: LanguageManager.shared.t("stats.searchTeam"))
            .navigationTitle(LanguageManager.shared.t("stats.teams").capitalized(with: .current))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(LanguageManager.shared.t("action.cancel")) { dismiss() }.foregroundColor(.white)
                }
            }
        }
    }
}

// MARK: - Eigener Zeitraum

struct StatsRangeSheet: View {
    let earliest: Date?
    let onApply: (Date, Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var from: Date
    @State private var to = Date()

    init(earliest: Date?, onApply: @escaping (Date, Date) -> Void) {
        self.earliest = earliest
        self.onApply = onApply
        _from = State(initialValue: Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date())
    }

    private func apply(_ f: Date, _ t: Date) {
        HapticManager.instance.impact(style: .light)
        onApply(min(f, t), max(f, t))
        dismiss()
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.oneKickBlack.ignoresSafeArea()
                List {
                    Section {
                        presetButton("stats.thisWeek") {
                            let cal = Calendar(identifier: .iso8601)
                            let start = cal.dateInterval(of: .weekOfYear, for: Date())?.start ?? Date()
                            apply(start, Date())
                        }
                        presetButton("stats.lastWeek") {
                            let cal = Calendar(identifier: .iso8601)
                            let lastWeek = cal.date(byAdding: .day, value: -7, to: Date()) ?? Date()
                            if let iv = cal.dateInterval(of: .weekOfYear, for: lastWeek) {
                                apply(iv.start, iv.end.addingTimeInterval(-1))
                            }
                        }
                        presetButton("stats.last30Days") {
                            apply(Calendar.current.date(byAdding: .day, value: -29, to: Date()) ?? Date(), Date())
                        }
                    } header: {
                        Text(LanguageManager.shared.t("stats.quickSelect"))
                            .font(.caption).bold().foregroundColor(.gray)
                    }

                    Section {
                        DatePicker(LanguageManager.shared.t("stats.rangeFrom"), selection: $from,
                                   in: (earliest ?? .distantPast)...Date(), displayedComponents: .date)
                            .foregroundColor(.white).tint(.oneKickNeon)
                            .listRowBackground(Color.oneKickDarkGray)
                        DatePicker(LanguageManager.shared.t("stats.rangeTo"), selection: $to,
                                   in: from...Date(), displayedComponents: .date)
                            .foregroundColor(.white).tint(.oneKickNeon)
                            .listRowBackground(Color.oneKickDarkGray)
                        Button(LanguageManager.shared.t("stats.applyRange")) { apply(from, to) }
                            .font(.headline).foregroundColor(.oneKickNeon)
                            .listRowBackground(Color.oneKickDarkGray)
                    } header: {
                        Text(LanguageManager.shared.t("stats.customRange"))
                            .font(.caption).bold().foregroundColor(.gray)
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle(LanguageManager.shared.t("stats.customRange"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(LanguageManager.shared.t("action.cancel")) { dismiss() }.foregroundColor(.white)
                }
            }
        }
    }

    private func presetButton(_ key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(LanguageManager.shared.t(key)).foregroundColor(.white)
        }
        .listRowBackground(Color.oneKickDarkGray)
    }
}
