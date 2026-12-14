//
//  APIFootballService.swift
//  One Kick
//

import Foundation
import FirebaseAuth

/// Thread-sicherer Dictionary-Wrapper. Die statischen API-Caches werden unter Nebenläufigkeit
/// (mehrere parallele Liga-Fetches) OFF-Main gleichzeitig gelesen/geschrieben — rohe Swift-Dictionaries
/// sind dabei nicht thread-sicher (→ EXC_BAD_ACCESS auf echten Geräten). Subscript/keys/removeAll sind
/// intern per NSLock serialisiert; die Aufruf-Syntax bleibt identisch zum rohen Dictionary.
final class ThreadSafeDict<K: Hashable, V> {
    private var storage: [K: V] = [:]
    private let lock = NSLock()
    subscript(key: K) -> V? {
        get { lock.lock(); defer { lock.unlock() }; return storage[key] }
        set { lock.lock(); defer { lock.unlock() }; storage[key] = newValue }
    }
    var keys: [K] { lock.lock(); defer { lock.unlock() }; return Array(storage.keys) }
    func removeValue(forKey key: K) { lock.lock(); defer { lock.unlock() }; storage.removeValue(forKey: key) }
    func removeAll() { lock.lock(); defer { lock.unlock() }; storage.removeAll() }
    // Expliziter deinit: der implizit generierte Destruktor bringt swift-frontend 6.3.3 im
    // SIL-Pass „EarlyPerfInliner" zum Absturz — nur bei -O, also ausschließlich Release/Archive.
    deinit { storage.removeAll() }
}

/// App-weite Drossel für Proxy-Requests: begrenzt die Zahl gleichzeitig laufender Netzwerk-Calls,
/// damit unter Last (Startseite lädt viele Ligen + Tippen-View + Odds parallel) gar kein 429-Sturm
/// entsteht. Ersetzt das Problem, dass es bisher KEIN globales Concurrency-Limit gab (nur Ad-hoc-
/// Drosseln pro Aufrufstelle) → 429 → 5s/10s-Backoff dominierte die Ladezeit.
actor RequestGate {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(limit: Int) { self.limit = limit }

    func acquire() async {
        if active < limit { active += 1; return }
        // Kein freier Slot → warten. Beim release() wird der Slot direkt an uns übergeben
        // (active bleibt unverändert), daher hier NICHT erneut inkrementieren.
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if !waiters.isEmpty {
            waiters.removeFirst().resume()   // Slot an nächsten Wartenden weiterreichen
        } else {
            active -= 1
        }
    }
}

/// Zustand des Bonus-Fensters eines Wettbewerbs (siehe `APIFootballService.bonusStatus`).
enum BonusStatus { case notYetAvailable, open, closed }

class APIFootballService {
    // Anfragen laufen über den Backend-Proxy (Firebase Cloud Function).
    // Der API-Key liegt serverseitig als Secret, nicht mehr im App-Binary.
    static let proxyBaseURL = "https://europe-west1-one-kick-ff24b.cloudfunctions.net/footballProxy"
    private let baseURL = APIFootballService.proxyBaseURL

    // Dedizierte Session mit kürzerem Request-Timeout: Fehler fallen nach 20s auf statt bis 60s
    // zu hängen (der Proxy fängt Transientes serverseitig via Retry ab).
    private static let httpSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        return URLSession(configuration: cfg)
    }()

    // Globales Concurrency-Limit für ALLE Proxy-Requests (siehe RequestGate). Der Proxy (2nd Gen,
    // concurrency 80) bedient alle parallel aus einer Instanz und cacht/bündelt identische Abrufe,
    // daher sind 8 gleichzeitig unkritisch fürs api-football-Minutenlimit.
    private static let requestGate = RequestGate(limit: 8)

    // ID-Token cachen: bei bis zu ~4 parallelen Requests nicht jedes Mal neu holen
    // (vermeidet Serialisierung im Firebase-SDK unter Nebenläufigkeit). NSLock, da off-MainActor.
    private static var cachedIDToken: (token: String, date: Date)?
    private static let idTokenTTL: TimeInterval = 50 * 60
    private static let idTokenLock = NSLock()

    // Standings-Cache (Instanz-Level, 6h)
    private var standingsCache: [Int: (entries: [StandingEntry], date: Date)] = [:]
    private var groupStandingsCache: [Int: (groups: [[StandingEntry]], date: Date)] = [:]
    private let cacheExpiry: TimeInterval = 6 * 3600

    // Lineups-Cache (5min – werden 1h vor Anpfiff veröffentlicht)
    private var lineupsCache: [Int: (lineups: [TeamLineup], date: Date)] = [:]
    private let lineupsCacheExpiry: TimeInterval = 5 * 60

    // Wettquoten-Cache (STATISCH, 1h) – wird zwischen allen ViewModels geteilt
    private static let oddsCache = ThreadSafeDict<Int, (odds: MatchWinnerOdds, date: Date)>()

    // Injuries-Cache (3h)
    private var injuriesCache: [Int: (injuries: [InjuryData], date: Date)] = [:]
    private let injuriesCacheExpiry: TimeInterval = 3 * 3600

    // Display-Round-Cache (STATISCH = wird zwischen allen ViewModels geteilt, 5min)
    // Löst "leere Liga beim ersten Tap" → zweiter Aufruf trifft sofort den Cache
    private static let roundCache = ThreadSafeDict<Int, (round: String, matchday: Int, matches: [MatchData], date: Date)>()
    private static let roundCacheExpiry: TimeInterval = 5 * 60

    // Letztes NICHT-leeres Display-Round-Ergebnis pro Liga (2h). Verhindert „Keine Spiele" beim ersten
    // Öffnen einer Liga, wenn der Fetch transient leer zurückkommt (analog upcomingLastGood).
    private static let roundLastGood = ThreadSafeDict<Int, (round: String, matchday: Int, matches: [MatchData], date: Date)>()
    private static let roundLastGoodTTL: TimeInterval = 2 * 3600

    // DateRange-Cache: In-Memory (STATISCH, 6h) + Disk-Fallback (24h)
    // Drei Schichten: Memory → Disk → API.
    // Disk-Cache überlebt App-Neustarts → verhindert 0-Punkte nach täglichem Rate-Limit.
    private static let dateRangeCache = ThreadSafeDict<String, (matches: [MatchData], date: Date)>()
    private static let dateRangeCacheTTL: TimeInterval     = 6 * 3600   // In-Memory: 6h
    private static let diskCacheTTL: TimeInterval          = 24 * 3600  // Disk: 24h
    // Application Support statt Caches: iOS leert Caches bei Updates/Speicherdruck →
    // Saison-Fixtures würden nach jedem Update verloren gehen. Application Support persistiert.
    private static let diskCacheDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent("OneKickMatchCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Regenerierbare Cache-Daten nicht ins iCloud-Backup aufnehmen
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }()

    // Upcoming-Cache (STATISCH, 5min) – StartseiteViewModel und TippenViewModel teilen Ergebnisse
    private static var upcomingCache: [Int: (matches: [MatchData], date: Date)] = [:]
    private static let upcomingCacheTTL: TimeInterval = 5 * 60

    // Letztes NICHT-leeres Upcoming-Ergebnis pro Liga (STATISCH, 2h). Fallback, damit ein
    // transienter Fehl-/Leerabruf eine Liga nicht aus allen Startseiten-Sektionen wirft.
    private static var upcomingLastGood: [Int: (matches: [MatchData], date: Date)] = [:]
    private static let upcomingLastGoodTTL: TimeInterval = 2 * 3600

    // Bestätigt leere Wettbewerbe (z. B. beendete WM) kurz merken. Sonst löst jeder Aufruf erneut
    // 2× drei Requests plus 0,5 s Wartezeit aus — beim Start dutzendfach hintereinander.
    private static var upcomingEmptyUntil: [Int: Date] = [:]
    private static let upcomingEmptyTTL: TimeInterval = 3 * 60

    // In-Flight-Deduplizierung: verhindert doppelte API-Calls wenn StartseiteView + TippenView
    // gleichzeitig dieselbe Liga laden (beide würden sonst Cache-Miss sehen und Rate-Limit auslösen)
    @MainActor private static var inFlightUpcoming: [Int: Task<[MatchData], Never>] = [:]

    // "Saison gestartet?"-Memo (STATISCH, 30min) + In-Flight-Dedup. Der Wert ist pro Saison stabil
    // (ändert sich nur einmal beim Saisonstart) → verhindert den Rate-Limit-Sturm der Bonus-Sperre,
    // die sonst aus 3 ViewModels ~32× parallel hasSeasonStarted (→ fetchAllSeasonFixtures) aufruft.
    @MainActor private static var seasonStartedCache: [Int: (value: Bool, date: Date)] = [:]
    @MainActor private static var inFlightSeasonStarted: [Int: Task<Bool, Never>] = [:]
    private static let seasonStartedTTL: TimeInterval = 30 * 60

    /// Leert alle season_v2_* Einträge aus dem In-Memory-dateRangeCache.
    /// Muss beim App-Start aufgerufen werden damit neue Saison-Daten vom API geladen werden.
    static func clearSeasonMemoryCaches() {
        let keys = dateRangeCache.keys.filter { $0.hasPrefix("season_v2_") }
        for key in keys { dateRangeCache.removeValue(forKey: key) }
    }

    /// Leert ALLE In-Memory- und Disk-Caches vollständig.
    static func clearAllDiskCaches() {
        dateRangeCache.removeAll()
        roundCache.removeAll()
        upcomingCache.removeAll()
        upcomingEmptyUntil.removeAll()
        allRoundsCache.removeAll()
        if let files = try? FileManager.default.contentsOfDirectory(atPath: diskCacheDir.path) {
            for file in files {
                try? FileManager.default.removeItem(at: diskCacheDir.appendingPathComponent(file))
            }
        }
    }

    /// Holt aktuelle Spieldaten direkt für spezifische Fixture-IDs (wie Android fetchFixturesByIds).
    /// Kein Cache – immer frische Daten für fehlende Bets.
    func fetchFixturesByIds(_ ids: [Int]) async -> [MatchData] {
        guard !ids.isEmpty else { return [] }
        var all: [MatchData] = []
        for chunkStart in stride(from: 0, to: ids.count, by: 20) {
            let slice = Array(ids[chunkStart..<min(chunkStart + 20, ids.count)])
            let idsStr = slice.map { String($0) }.joined(separator: "-")
            var comp = URLComponents(string: "\(baseURL)/fixtures")!
            comp.queryItems = [URLQueryItem(name: "ids", value: idsStr)]
            guard let url = comp.url,
                  let data = try? await performRequest(url: url),
                  let resp = AppLog.decode(APIFixturesResponse.self, from: data) else { continue }
            all += resp.response
        }
        return all
    }

    // AllRounds-Cache (STATISCH, 24h) – Saisonrunden ändern sich nie → kein API-Call nötig
    private static let allRoundsCache = ThreadSafeDict<Int, (rounds: [String], date: Date)>()
    private static let allRoundsCacheTTL: TimeInterval = 24 * 3600

    // MLS nutzt Kalenderjahr (2026), alle anderen Saison-Startjahr (2025)
    private func season(for leagueID: Int) -> Int {
        LeagueMapper.getSeason(for: leagueID)
    }

    private let playoffKeywords = [
        "Relegation", "Playoff", "Play-off", "Play Off", "Playout",
        "Promotion", "Barrage", "Barrages",
        "Qualification", "Qualifying", "relégation", "Maintien"
    ]

    // Ligatinterne Second-Phase-Runden (Swiss Super League Championship/Relegation Round etc.)
    // bleiben in der Elternliga — sie sind kein ligaübergreifender Playoff
    private let intraLeagueRoundPatterns = [
        "Championship Round", "Relegation Round",
        "Championship Group", "Relegation Group"
    ]

    private func isPlayoffRound(_ round: String, leagueID: Int = 0) -> Bool {
        // Ligen ohne ligaübergreifenden Relegations-Playoff (z.B. Saudi, MLS) haben keine
        // "echten" Playoff-Runden die herausgefiltert werden sollen.
        if leagueID != 0 && !LeagueMapper.hasRelegationPlayoff(leagueID: leagueID) { return false }
        if intraLeagueRoundPatterns.contains(where: { round.localizedCaseInsensitiveContains($0) }) {
            return false
        }
        return playoffKeywords.contains { round.localizedCaseInsensitiveContains($0) }
    }

    // Trennt reguläre Spieltage von Playoff/Relegation-Runden ohne Liga-spezifisches Hardcoding.
    // Strategie: Runden mit dem häufigsten Text-Prefix (vor der letzten Zahl) sind die reguläre
    // Saison. Alle anderen (Championship Round, Relegation Play-offs etc.) sind Playoffs.
    // Zusätzlich: Runden mit matchday > maxMatchday werden immer als Playoff eingestuft.
    func classifyRounds(_ allRounds: [String], maxMatchday: Int) -> (regular: [String], playoff: [String]) {
        guard maxMatchday > 0, !allRounds.isEmpty else { return (allRounds, []) }

        func roundPrefix(_ round: String) -> String {
            let parts = round.components(separatedBy: CharacterSet.decimalDigits)
            return parts.dropLast().joined().trimmingCharacters(in: .whitespaces)
        }

        var counts: [String: Int] = [:]
        for r in allRounds { counts[roundPrefix(r), default: 0] += 1 }

        guard let dominantPrefix = counts.max(by: { $0.value < $1.value })?.key,
              !dominantPrefix.isEmpty else {
            let regular = allRounds.filter { !isPlayoffRound($0) }
            return (regular: regular, playoff: allRounds.filter { !regular.contains($0) })
        }

        let regular = allRounds.filter { r in
            roundPrefix(r) == dominantPrefix &&
            extractMatchday(from: r) <= maxMatchday &&
            extractMatchday(from: r) > 0
        }
        let playoff = allRounds.filter { !regular.contains($0) }
        return (regular: regular, playoff: playoff)
    }

    // MARK: - Matchday

    func determineDisplayRound(for leagueID: Int, maxMatchday: Int) async -> (round: String, matchday: Int) {
        let result = await determineDisplayRoundWithMatches(for: leagueID, maxMatchday: maxMatchday)
        return (result.round, result.matchday)
    }

    /// Wählt aus den Saison-Fixtures die aktuell anzuzeigende Runde.
    /// Priorität: 1) Runde mit Live-Spiel  2) letzte begonnene Runde (mit 24-h-Regel zum
    /// Weiterschalten auf die nächste)  3) erste noch nicht begonnene Runde.
    /// Ligaübergreifende Playoffs werden ausgeschlossen, liga-interne Zweitphasen bleiben.
    private func pickCurrentRound(from fixtures: [MatchData], leagueID: Int, preMain: Set<String> = []) -> String? {
        let live:     Set<String> = ["1H", "2H", "HT", "ET", "P", "LIVE"]
        let finished: Set<String> = ["FT", "AET", "PEN", "AWD", "WO"]
        let iso = ISO8601DateFormatter()

        let relevant = fixtures.filter {
            let r = $0.league.round ?? ""
            return !isPlayoffRound(r, leagueID: leagueID)
                && !isUefaQualifierRound(r, leagueID: leagueID)
                && !preMain.contains(r)
        }
        guard !relevant.isEmpty else { return nil }

        let byRound = Dictionary(grouping: relevant) { $0.league.round ?? "" }
        func earliest(_ round: String) -> Date {
            byRound[round]?.compactMap { iso.date(from: $0.fixture.date) }.min() ?? .distantFuture
        }
        let ordered = byRound.keys.sorted { earliest($0) < earliest($1) }

        // a) Runde mit einem laufenden Spiel
        if let liveRound = ordered.first(where: { r in
            byRound[r]?.contains { live.contains($0.fixture.status.short) } ?? false
        }) { return liveRound }

        // b) letzte bereits begonnene Runde (irgendein Spiel ≠ NS/TBD)
        let startedRounds = ordered.filter { r in
            byRound[r]?.contains { !["NS", "TBD"].contains($0.fixture.status.short) } ?? false
        }
        guard let last = startedRounds.last, let lastMatches = byRound[last] else {
            return ordered.first   // c) noch keine Runde begonnen → erste Runde
        }

        let allFinished = lastMatches.allSatisfy { finished.contains($0.fixture.status.short) }
        if allFinished {
            let lastKickoff = lastMatches.compactMap { iso.date(from: $0.fixture.date) }.max() ?? .distantPast
            // Neuer Spieltag erst 3 h nach dem letzten Spiel des Spieltags — sonst aktueller bleibt
            if Date() >= lastKickoff.addingTimeInterval(3 * 3600),
               let idx = ordered.firstIndex(of: last), idx + 1 < ordered.count {
                return ordered[idx + 1]
            }
            return last
        }

        // `last` ist begonnen, aber nicht komplett beendet: normal laufender Spieltag ODER ein weit
        // entferntes Nachholspiel, das die Runde offen hält, während spätere Spieltage früher stattfinden.
        // Deshalb NICHT stur `last`, sondern die Runde mit dem zeitlich NÄCHSTEN anstehenden Anpfiff:
        // – normaler Spieltag: dessen eigene NS-Spiele sind am frühesten → `last` bleibt (kein Regress),
        // – Nachholspiel: der frühere folgende Spieltag wird gezeigt,
        // – kurz vor dem Nachholspiel (alle früheren Spieltage durch) rückt dessen Runde automatisch nach vorn.
        let graceCutoff = Date().addingTimeInterval(-3 * 3600)   // gerade angepfiffene/fällige einschließen
        func nextUpcomingKickoff(_ round: String) -> Date {
            byRound[round]?
                .filter { ["NS", "TBD"].contains($0.fixture.status.short) }
                .compactMap { iso.date(from: $0.fixture.date) }
                .filter { $0 >= graceCutoff }
                .min() ?? .distantFuture
        }
        if let soonest = ordered
            .filter({ nextUpcomingKickoff($0) != .distantFuture })
            .min(by: { nextUpcomingKickoff($0) < nextUpcomingKickoff($1) }) {
            return soonest
        }
        return last   // kein anstehender Anpfiff mehr → letzte begonnene Runde behalten
    }

    /// Status-Codes, die einen tatsächlich erfolgten Anstoß belegen (laufend, unterbrochen oder beendet).
    /// Bewusst eine WHITELIST: `PST`/`CANC`/`ABD`/`AWD`/`WO` heißen verlegt/abgesagt/am grünen Tisch —
    /// also gerade KEIN Anstoß. Die frühere Blacklist („alles außer NS/TBD") wertete ein einzelnes
    /// verlegtes Rückrundenspiel als Saisonstart und sperrte damit den ganzen Wettbewerb.
    private static let kickedOffStatuses: Set<String> = [
        "1H", "2H", "HT", "ET", "BT", "P", "SUSP", "INT", "LIVE", "FT", "AET", "PEN"
    ]
    /// Status-Codes ohne bestätigten Termin — ihr Datum taugt nicht als Deadline. `TBD` heißt
    /// ausdrücklich „Anstoßzeit noch offen"; das mitgelieferte Datum ist dann ein Platzhalter.
    private static let unconfirmedDateStatuses: Set<String> = ["TBD", "PST", "CANC", "ABD"]

    /// Zustand des Bonus-Fensters eines Wettbewerbs, hauptrunden-basiert:
    /// - `.notYetAvailable`: Teilnehmerfeld noch nicht bekannt → Wettbewerb erscheint noch NICHT.
    /// - `.open`: Hauptrunde noch nicht angepfiffen (oder noch gar nicht terminiert) → tippbar.
    /// - `.closed`: Hauptrunde angepfiffen → zu.
    func bonusStatus(leagueID: Int) async -> BonusStatus {
        // Sticky-Flag: schützt vor „Wettbewerb geht wieder auf", wenn die API mal keine Fixtures liefert.
        // Key V3 → ignoriert Alt-Flags, die die frühere Blacklist-Logik fälschlich gesetzt hat.
        let startedKey = "bonusStartedV3_\(leagueID)_\(season(for: leagueID))"
        let defaults = UserDefaults.standard
        let stickyClosed = defaults.bool(forKey: startedKey)

        let mf = await mainRoundFixtures(for: leagueID)
        guard !mf.isEmpty else {
            // Keine Hauptrunden-Fixtures. War der Wettbewerb schon zu, bleibt er zu (API-Ausfall-Schutz).
            if stickyClosed { return .closed }
            // UEFA-Wettbewerbe: Die Ligaphase wird erst kurz vor Saisonstart ausgelost — bis dahin gibt es
            // keine Hauptrunden-Fixtures. Stehen die Teilnehmer aber bereits fest (Ligaphasen-Tabelle
            // vorhanden), sind die Bonus-Tipps offen; die Deadline ist dann nur noch nicht bekannt und
            // liegt zwangsläufig in der Zukunft.
            if Self.uefaQualiLeagueIDs.contains(leagueID) {
                let table = await fetchStandings(for: leagueID)
                if !table.isEmpty {
                    // Absicherung: Hat die Ligaphase schon Spiele, ist das Fenster zu — auch wenn die
                    // Rundennamen nicht als Hauptrunde erkannt wurden (sonst bliebe sie ewig offen).
                    if table.contains(where: { $0.all.played > 0 }) {
                        defaults.set(true, forKey: startedKey)
                        return .closed
                    }
                    return .open
                }
                // Vor der Auslosung gibt es weder Ligaphasen-Fixtures noch -Tabelle, die TEILNEHMER stehen
                // nach den Play-offs aber fest — und mehr braucht „Sieger"/„Torschützenkönig" nicht.
                // Bewusst dieselbe Quelle wie die Picker (`fetchLeagueTeams`): Was tippbar angezeigt wird,
                // ist damit garantiert auch auswählbar. Nach der Auslosung liefert sie die Ligaphasen-
                // Tabelle und damit exakt die 36 Teilnehmer.
                if !(await fetchLeagueTeams(for: leagueID)).isEmpty {
                    return .open
                }
            }
            return .notYetAvailable   // Teilnehmerfeld noch nicht bekannt
        }

        let iso = ISO8601DateFormatter()
        let now = Date()

        // Ein echter Anstoß ist der eindeutigste Beleg. Zusätzlich zählt die Deadline: der FRÜHESTE
        // Anpfiff der Hauptrunde — nicht „irgendein Spiel mit vergangenem Datum", sonst sperrt ein
        // einzelner Platzhalter-Termin den Wettbewerb verfrüht.
        let kickedOff = mf.contains { Self.kickedOffStatuses.contains($0.fixture.status.short) }
        let deadline = mf
            .filter { !Self.unconfirmedDateStatuses.contains($0.fixture.status.short) }
            .compactMap { iso.date(from: $0.fixture.date) }
            .min()

        if kickedOff || (deadline.map { $0 <= now } ?? false) {
            defaults.set(true, forKey: startedKey)
            return .closed
        }
        // Selbstheilend: offen → ein evtl. gesetztes Flag wieder entfernen. Gefahrlos, weil die Deadline
        // nach einem echten Saisonstart nie wieder in der Zukunft liegen kann.
        if stickyClosed { defaults.removeObject(forKey: startedKey) }
        return .open
    }

    /// Gecachte, dedup-sichere Variante von `bonusStatus` (30min-Memo + In-Flight-Dedup).
    /// `.notYetAvailable` wird NICHT gecacht (transienter Cold-Start-Leerabruf soll nicht 30 min hängen bleiben).
    @MainActor
    func bonusStatusCached(leagueID: Int) async -> BonusStatus {
        if let c = Self.bonusStatusCache[leagueID],
           Date().timeIntervalSince(c.date) < Self.seasonStartedTTL {
            return c.value
        }
        if let existing = Self.inFlightBonusStatus[leagueID] {
            return await existing.value
        }
        let captured = self
        let task = Task<BonusStatus, Never> {
            await captured.bonusStatus(leagueID: leagueID)
        }
        Self.inFlightBonusStatus[leagueID] = task
        let result = await task.value
        if result != .notYetAvailable { Self.bonusStatusCache[leagueID] = (result, Date()) }
        Self.inFlightBonusStatus.removeValue(forKey: leagueID)
        return result
    }

    // MARK: - Bonus-Freischaltung (UEFA-Quali-bewusst)

    /// UEFA/UWCL-Wettbewerbe mit Qualifikation vor der Ligaphase:
    /// Champions (2) / Europa (3) / Conference (848) / Frauen Champions League (525).
    private static let uefaQualiLeagueIDs: Set<Int> = [2, 3, 848, 525]
    @MainActor private static var bonusStatusCache: [Int: (value: BonusStatus, date: Date)] = [:]
    @MainActor private static var inFlightBonusStatus: [Int: Task<BonusStatus, Never>] = [:]

    private func isQualifyingRoundName(_ round: String) -> Bool {
        let r = round.lowercased()
        return ["qualifying", "qualification", "play-off", "playoff", "preliminary", "barrage"]
            .contains { r.contains($0) }
    }

    /// Hauptrunde (offizielle Runde) einer UEFA/UWCL-Saison = Liga-/Gruppenphase. POSITIV am Rundennamen
    /// erkannt (enthält „league"/„group") — robuster als Quali-Keywords, weil die UWCL-Quali „Semi-finals"/
    /// „Final" heißt und sonst fälschlich als Hauptrunde zählen würde.
    func isMainRound(_ round: String) -> Bool {
        let r = round.lowercased()
        return r.contains("league") || r.contains("group")
    }

    /// Ist der Bonus für diese Liga gesperrt (= nicht tippbar)? = Status ≠ `.open`.
    /// „locked" umfasst also sowohl noch-nicht-verfügbar als auch bereits geschlossen. Für die reine
    /// Sichtbarkeit (erscheint der Wettbewerb?) `bonusAvailableCached` nutzen.
    @MainActor
    func bonusLockedCached(leagueID: Int, maxMatchday: Int) async -> Bool {
        return await bonusStatusCached(leagueID: leagueID) != .open
    }

    /// Anzeige-Label der aktuell gezeigten Runde bei laufender UEFA/UWCL-Qualifikation:
    /// „Qualifikation – Runde N" (N = zeitliche Position der Runde unter den Nicht-Hauptrunden der Saison,
    /// erste Quali-Runde = 1). Gibt nil zurück, wenn es keine solche Quali-Runde ist (z. B. Hauptrunde
    /// oder andere Liga) → dann normaler `localizedRoundName`. So wird die Frauen-CL-Quali „Semi-finals"
    /// als „Qualifikation – Runde 1" statt fälschlich „Halbfinale" angezeigt.
    func qualifyingRoundLabel(leagueID: Int, currentRound: String) async -> String? {
        guard Self.uefaQualiLeagueIDs.contains(leagueID), !currentRound.isEmpty,
              !isMainRound(currentRound) else { return nil }
        let fixtures = await fetchAllSeasonFixtures(for: leagueID)
        guard !fixtures.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        var earliest: [String: Date] = [:]
        for m in fixtures {
            let r = m.league.round ?? ""
            if r.isEmpty || isMainRound(r) { continue }
            let d = iso.date(from: m.fixture.date) ?? .distantFuture
            if earliest[r] == nil || d < earliest[r]! { earliest[r] = d }
        }
        let ordered = earliest.keys.sorted { (earliest[$0] ?? .distantFuture) < (earliest[$1] ?? .distantFuture) }
        guard let idx = ordered.firstIndex(of: currentRound) else { return nil }
        return "Qualifikation – Runde \(idx + 1)"
    }

    /// Zuordnung nationaler Pokal → zugehörige Erstliga. Der Einstieg der Erstliga-Klubs markiert die
    /// „Hauptrunde" des Pokals; alles davor (Vorrunden mit Unterklassigen) ist (noch) nicht tippbar.
    private static let cupTopLeague: [Int: Int] = [
        137: 135,  // Coppa Italia → Serie A
        81:  78,   // DFB-Pokal → Bundesliga
        45:  39,   // FA Cup → Premier League
        143: 140,  // Copa del Rey → La Liga
        66:  61,   // Coupe de France → Ligue 1
    ]

    /// Rundennamen VOR der Hauptrunde eines Wettbewerbs → (noch) nicht tippbar. Chronologisch:
    /// alle Runden mit Anpfiff VOR dem Hauptrunden-Start.
    /// - UEFA/UWCL (2/3/848/525): Hauptrunde = Liga-/Gruppenphase (`isMainRound`). Fehlt sie in den Daten
    ///   → alle vorhandenen Runden sind Quali.
    /// - Nationale Pokale: Hauptrunde = frühestes Fixture mit einem Erstliga-Klub (Einstieg der Topliga).
    /// - Alle anderen Wettbewerbe: leer (kein Gate). K.-o.-Runden nach der Hauptrunde bleiben tippbar.
    /// Die Spiele der HAUPTRUNDE eines Wettbewerbs (zeitliche Basis für Tipp-Sperre + Bonus-Fenster).
    /// - UEFA/UWCL (2/3/848/525): Liga-/Gruppenphase (`isMainRound`).
    /// - Nationale Pokale: Fixtures mit einem Erstliga-Klub des zugehörigen Ligawettbewerbs (Team-IDs via
    ///   `fetchLeagueTeams`); Teams nicht ladbar → `[]`.
    /// - Alle anderen (Ligen/Turniere/WM-EM-Quali): die gesamte Saison (Hauptrunde = Saisonstart).
    /// Leere Saison-Fixtures → `[]`.
    func mainRoundFixtures(for leagueID: Int) async -> [MatchData] {
        let fixtures = await fetchAllSeasonFixtures(for: leagueID)
        guard !fixtures.isEmpty else { return [] }
        if Self.uefaQualiLeagueIDs.contains(leagueID) {
            return fixtures.filter { isMainRound($0.league.round ?? "") }
        }
        if let topLeague = Self.cupTopLeague[leagueID] {
            let ids = Set(await fetchLeagueTeams(for: topLeague).map { $0.team.id })
            guard !ids.isEmpty else { return [] }
            return fixtures.filter { ids.contains($0.teams.home.id) || ids.contains($0.teams.away.id) }
        }
        return fixtures
    }

    func preMainRounds(for leagueID: Int) async -> Set<String> {
        let isUEFA = Self.uefaQualiLeagueIDs.contains(leagueID)
        guard isUEFA || Self.cupTopLeague[leagueID] != nil else { return [] }

        let fixtures = await fetchAllSeasonFixtures(for: leagueID)
        guard !fixtures.isEmpty else { return [] }
        let iso = ISO8601DateFormatter()

        let mainStart = await mainRoundFixtures(for: leagueID)
            .compactMap { iso.date(from: $0.fixture.date) }
            .min()
        guard let ms = mainStart else {
            // UEFA ohne Hauptrunde in den Daten → Quali-Phase → alle Runden gesperrt.
            // Pokal ohne Treffer/Teams → fail-open (nicht den ganzen Pokal blocken).
            return isUEFA ? Set(fixtures.compactMap { $0.league.round }) : []
        }
        var pre = Set<String>()
        for m in fixtures {
            let r = m.league.round ?? ""
            let d = iso.date(from: m.fixture.date) ?? .distantFuture
            if d < ms { pre.insert(r) }
        }
        return pre
    }

    /// Namensbasierte UEFA-Qualifikations-Erkennung (CL/EL/ECL/Frauen-CL). Robust ohne Fixture-Daten
    /// (Rundennamen kommen aus `fetchAllRounds`, immer verfügbar). Grenze = Hauptrunde: Quali inkl.
    /// Play-off-Runde gesperrt; K.-o. (Achtelfinale…Finale, „Knockout Round Play-offs") bleibt tippbar.
    func isUefaQualifierRound(_ round: String, leagueID: Int) -> Bool {
        guard Self.uefaQualiLeagueIDs.contains(leagueID) else { return false }
        let r = round.lowercased()
        if r.contains("knockout") { return false }        // „Knockout Round Play-offs" = K.-o. → tippbar
        return r.contains("qualif") || r.contains("preliminary") || r.contains("prelim")
            || r.contains("play-off") || r.contains("playoff") || r.contains("play off")
            || r.contains("barrage")
    }

    /// Alle tippbaren Runden einer Liga (Vor-Hauptrunde-Runden ausgeschlossen). Nicht-gated unverändert.
    /// Namensbasiert (robuster UEFA-Backstop bei leeren Fixtures) + chronologisch (`preMainRounds`).
    func tippableRounds(for leagueID: Int) async -> [String] {
        let rounds = await fetchAllRounds(for: leagueID)
        let pre = await preMainRounds(for: leagueID)
        return rounds.filter { !isUefaQualifierRound($0, leagueID: leagueID) && !pre.contains($0) }
    }

    /// Erscheint der Wettbewerb überhaupt für Bonus-Tipps? = Hauptrunden-Daten liegen vor (Status ≠
    /// `.notYetAvailable`). Für die reine Sperre (tippbar?) `bonusLockedCached` nutzen.
    @MainActor
    func bonusAvailableCached(leagueID: Int) async -> Bool {
        return await bonusStatusCached(leagueID: leagueID) != .notYetAvailable
    }

    /// Vereinsliste einer Liga für die Bonus-Picker. Ligen mit Tabelle → `fetchStandings`.
    /// Reine K.o.-Pokale (keine Tabelle) → Teams aus den Saison-Fixtures ableiten, damit überall
    /// eine Auswahlliste statt Freitext angeboten werden kann.
    func fetchLeagueTeams(for leagueID: Int) async -> [StandingEntry] {
        // 1. Standings — Ligen mit Tabelle (korrekte Reihenfolge).
        let standings = await fetchStandings(for: leagueID)
        if !standings.isEmpty { return standings }

        // 2. /teams?league=&season= — zuverlässige Team-Quelle AUCH für Pokale (ohne Tabelle) und die
        // neue Saison (currentSeason → Vorsaison-Fallback). Behebt „Freitext/Keine Tabellendaten".
        for s in [season(for: leagueID), season(for: leagueID) - 1] {
            let teams = await fetchTeamsRaw(leagueID: leagueID, season: s)
            if !teams.isEmpty { return teams }
        }

        // 3. Letzte Reserve: Teams aus Saison-Fixtures ableiten.
        let fixtures = await fetchAllSeasonFixtures(for: leagueID)
        var seen = Set<Int>()
        var teams: [StandingTeam] = []
        for m in fixtures {
            for t in [m.teams.home, m.teams.away] where seen.insert(t.id).inserted {
                teams.append(StandingTeam(id: t.id, name: t.name, logo: t.logo))
            }
        }
        return teams.sorted { $0.name < $1.name }.enumerated().map { idx, team in
            StandingEntry(
                rank: idx + 1, team: team, points: 0, goalsDiff: 0, form: nil,
                all: StandingStats(played: 0, win: 0, draw: 0, lose: 0,
                                   goals: StandingGoals(for: 0, against: 0)),
                group: nil)
        }
    }

    /// Alle Teams eines Wettbewerbs über `/teams?league=&season=` → `[StandingEntry]` (Dummy-Stats,
    /// alphabetisch). Zuverlässig auch für Pokale ohne Tabelle.
    private func fetchTeamsRaw(leagueID: Int, season: Int) async -> [StandingEntry] {
        var comp = URLComponents(string: "\(baseURL)/teams")!
        comp.queryItems = [
            URLQueryItem(name: "league", value: "\(leagueID)"),
            URLQueryItem(name: "season", value: "\(season)")
        ]
        guard let url = comp.url,
              let data = try? await performRequest(url: url),
              let resp = AppLog.decode(APITeamsResponse.self, from: data),
              !resp.response.isEmpty else { return [] }
        return resp.response.map(\.team)
            .sorted { $0.name < $1.name }
            .enumerated().map { idx, team in
                StandingEntry(
                    rank: idx + 1, team: team, points: 0, goalsDiff: 0, form: nil,
                    all: StandingStats(played: 0, win: 0, draw: 0, lose: 0,
                                       goals: StandingGoals(for: 0, against: 0)),
                    group: nil)
            }
    }

    // Wrapper: fängt transient leere Ergebnisse per Last-Good ab, damit eine Liga nie fälschlich
    // „Keine Spiele" zeigt. Die eigentliche Logik (inkl. roundCache-Throttle) steckt in _computeDisplayRound.
    func determineDisplayRoundWithMatches(
        for leagueID: Int,
        maxMatchday: Int
    ) async -> (round: String, matchday: Int, matches: [MatchData]) {
        // Cache-Treffer → sofort zurückgeben (löst "leer beim ersten Tap")
        if let c = Self.roundCache[leagueID], Date().timeIntervalSince(c.date) < Self.roundCacheExpiry {
            if !c.matches.isEmpty { return (c.round, c.matchday, c.matches) }
            // Gecachte leere Runde → lieber Last-Good (<2h) statt „keine Spiele".
            if let lg = Self.roundLastGood[leagueID], Date().timeIntervalSince(lg.date) < Self.roundLastGoodTTL {
                return (lg.round, lg.matchday, lg.matches)
            }
            return (c.round, c.matchday, c.matches)
        }

        let result = await _computeDisplayRound(for: leagueID, maxMatchday: maxMatchday)
        if !result.matches.isEmpty {
            Self.roundLastGood[leagueID] = (result.round, result.matchday, result.matches, Date())
            return result
        }
        // Frisch leer → Last-Good (<2h) bevorzugen statt leerer Anzeige.
        if let lg = Self.roundLastGood[leagueID], Date().timeIntervalSince(lg.date) < Self.roundLastGoodTTL {
            return (lg.round, lg.matchday, lg.matches)
        }
        return result
    }

    private func _computeDisplayRound(
        for leagueID: Int,
        maxMatchday: Int
    ) async -> (round: String, matchday: Int, matches: [MatchData]) {
        // Datengetrieben aus den vollständigen Saisondaten — zuverlässiger als der
        // API-"current=true"-Endpoint (löst falsche/leere Spieltage am Saisonende).
        var seasonFixtures = await fetchAllSeasonFixtures(for: leagueID)
        // Bei leerem Ergebnis (Cold-Start-Rate-Limit) einmal kurz erneut versuchen — die Saison-Fixtures
        // sind die verlässliche Quelle für pickCurrentRound. Sonst greift der Fallback und landet bei der
        // WM fälschlich auf „Group Stage - 1" (statt Finale) bzw. auf einer bereits abgeschlossenen Runde.
        if seasonFixtures.isEmpty {
            try? await Task.sleep(nanoseconds: 600_000_000)
            seasonFixtures = await fetchAllSeasonFixtures(for: leagueID)
        }
        let preMain = await preMainRounds(for: leagueID)
        if let round = pickCurrentRound(from: seasonFixtures, leagueID: leagueID, preMain: preMain) {
            let roundMatches = seasonFixtures
                .filter { ($0.league.round ?? "") == round }
                .sorted { $0.fixture.date < $1.fixture.date }
            let dataResult = (round, extractMatchday(from: round), roundMatches)
            Self.roundCache[leagueID] = (dataResult.0, dataResult.1, dataResult.2, Date())
            UserDefaults.standard.set(["r": dataResult.0, "md": dataResult.1], forKey: "lmd_\(leagueID)_\(season(for: leagueID))")
            return dataResult
        }

        // Gated Wettbewerbe (UEFA-Quali / nationale Pokale): Saisondaten liegen vor, aber pickCurrentRound
        // fand keine tippbare (Nicht-Vor-Hauptrunde-)Runde → Tippen erst ab der Hauptrunde. Nicht in den
        // Fallback laufen (der über fetchCurrentRound sonst eine Vorrunde zurückschmuggeln würde) → leer.
        let isGated = Self.uefaQualiLeagueIDs.contains(leagueID) || Self.cupTopLeague[leagueID] != nil
        if isGated, !seasonFixtures.isEmpty {
            let tippable = seasonFixtures.filter {
                let r = $0.league.round ?? ""
                return !isUefaQualifierRound(r, leagueID: leagueID) && !preMain.contains(r)
            }
            if tippable.isEmpty { return ("", 0, []) }
        }

        // ── Fallback (Rate-Limit / keine Saisondaten): bisherige Runden-Logik ──
        let result: (round: String, matchday: Int, matches: [MatchData])

        guard let currentRound = await fetchCurrentRound(for: leagueID) else {
            // Letzter Ausweg: letzte reguläre Runden prüfen (Playoff/Relegation überspringen)
            let allRounds = await fetchAllRounds(for: leagueID)
            let (regularRounds, _) = classifyRounds(allRounds, maxMatchday: maxMatchday)
            for round in regularRounds.suffix(5).reversed() {
                if let matches = try? await fetchMatches(for: leagueID, round: round), !matches.isEmpty {
                    let md = extractMatchday(from: round)
                    result = (round, md, matches)
                    Self.roundCache[leagueID] = (result.round, result.matchday, result.matches, Date())
                    UserDefaults.standard.set(["r": result.round, "md": result.matchday], forKey: "lmd_\(leagueID)_\(season(for: leagueID))")
                    return result
                }
            }
            if let d = UserDefaults.standard.dictionary(forKey: "lmd_\(leagueID)_\(season(for: leagueID))"),
               let r = d["r"] as? String, let md = d["md"] as? Int {
                return (r, md, [])
            }
            return ("Regular Season - 1", 1, [])
        }

        let matches = (try? await fetchMatches(for: leagueID, round: currentRound)) ?? []
        let currentMatchday = extractMatchday(from: currentRound)

        // Sicherheitsnetz: reguläre Liga mit nur 1 Spiel → wahrscheinlich Playoff-Runde
        // die durch den Keyword-Filter durchgerutscht ist.
        // Statt 5+ sequentielle Calls: einen Batch-Call über die letzten 90 Tage,
        // dann die Runde mit den meisten regulären Spielen nehmen (1 API-Call statt 6+)
        if maxMatchday > 0 && matches.count == 1 {
            let iso = ISO8601DateFormatter()
            let batchFrom = String(iso.string(from: Date().addingTimeInterval(-90 * 86400)).prefix(10))
            let batchTo   = String(iso.string(from: Date().addingTimeInterval( 14 * 86400)).prefix(10))
            var batchComp = URLComponents(string: "\(baseURL)/fixtures")!
            batchComp.queryItems = [
                URLQueryItem(name: "league", value: "\(leagueID)"),
                URLQueryItem(name: "season", value: "\(season(for: leagueID))"),
                URLQueryItem(name: "from",   value: batchFrom),
                URLQueryItem(name: "to",     value: batchTo)
            ]
            if let url = batchComp.url,
               let data = try? await performRequest(url: url),
               let resp = AppLog.decode(APIFixturesResponse.self, from: data) {
                let regular = resp.response.filter { !isPlayoffRound($0.league.round ?? "", leagueID: leagueID) }
                let byRound = Dictionary(grouping: regular) { $0.league.round ?? "" }
                if let best = byRound.max(by: { $0.value.count < $1.value.count }),
                   best.value.count > 1 {
                    let md = extractMatchday(from: best.key)
                    result = (best.key, md, best.value)
                    Self.roundCache[leagueID] = (result.round, result.matchday, result.matches, Date())
                    UserDefaults.standard.set(["r": result.round, "md": result.matchday], forKey: "lmd_\(leagueID)_\(season(for: leagueID))")
                    return result
                }
            }
        }

        let finishedStatuses = ["FT", "AET", "PEN", "AWD", "WO"]
        let allFinished = !matches.isEmpty && matches.allSatisfy { finishedStatuses.contains($0.fixture.status.short) }

        if allFinished && currentMatchday < maxMatchday {
            let iso = ISO8601DateFormatter()
            if let lastDate = matches.compactMap({ iso.date(from: $0.fixture.date) }).max(),
               Date() > lastDate.addingTimeInterval(3 * 3600) {
                let next = currentMatchday + 1
                let nextRound = currentRound.replacingOccurrences(of: "- \(currentMatchday)", with: "- \(next)")
                let nextMatches = (try? await fetchMatches(for: leagueID, round: nextRound)) ?? []
                result = (nextRound, next, nextMatches)
                Self.roundCache[leagueID] = (result.round, result.matchday, result.matches, Date())
                UserDefaults.standard.set(["r": result.round, "md": result.matchday], forKey: "lmd_\(leagueID)_\(season(for: leagueID))")
                return result
            }
        }

        result = (currentRound, currentMatchday, matches)
        Self.roundCache[leagueID] = (result.round, result.matchday, result.matches, Date())
        UserDefaults.standard.set(["r": result.round, "md": result.matchday], forKey: "lmd_\(leagueID)_\(season(for: leagueID))")
        return result
    }

    func fetchMatches(for leagueID: Int, round: String) async throws -> [MatchData] {
        var components = URLComponents(string: "\(baseURL)/fixtures")!
        components.queryItems = [
            URLQueryItem(name: "league", value: "\(leagueID)"),
            URLQueryItem(name: "season", value: "\(season(for: leagueID))"),
            URLQueryItem(name: "round", value: round)
        ]
        guard let url = components.url else { return [] }
        let data = try await performRequest(url: url)
        return try JSONDecoder().decode(APIFixturesResponse.self, from: data).response
    }

    // Lädt Matches für eine bestimmte Runde mit In-Memory (6h) + Disk-Cache (24h für abgeschlossene Runden).
    // Wiederverwendet die bestehende dateRangeCache-Infrastruktur.
    func fetchMatchesForRoundCached(_ leagueID: Int, round: String) async -> [MatchData] {
        let cacheKey = "\(leagueID)|round|\(round)"
        // Enthält die gecachte Runde ein Live-Spiel → als stale behandeln und neu laden
        // (sonst friert der Score/die Minute bis zu 6 h ein; betrifft v. a. KO-Ligen wie WM/EM/CL).
        let live: Set<String> = ["1H", "2H", "HT", "ET", "P", "LIVE", "BT", "SUSP", "INT"]
        if let c = Self.dateRangeCache[cacheKey],
           Date().timeIntervalSince(c.date) < Self.dateRangeCacheTTL,
           !c.matches.contains(where: { live.contains($0.fixture.status.short) }) { return c.matches }
        if let cached = readDiskCache(key: cacheKey) {
            Self.dateRangeCache[cacheKey] = (cached, Date())
            return cached
        }
        var matches = (try? await fetchMatches(for: leagueID, round: round)) ?? []
        if !matches.isEmpty {
            Self.dateRangeCache[cacheKey] = (matches, Date())
            let finished: Set<String> = ["FT", "AET", "PEN", "AWD", "WO"]
            if matches.allSatisfy({ finished.contains($0.fixture.status.short) }) {
                writeDiskCache(key: cacheKey, matches: matches, ttl: 30 * 24 * 3600)
            }
        } else if let stale = readDiskCacheStale(key: cacheKey) {
            // API fehlgeschlagen (Rate-Limit) → abgelaufener Disk-Cache als Fallback
            matches = stale
        }
        return matches
    }

    // Alle Matches (alle Status) in einem Datums-Bereich – für historische Punkte-Berechnung.
    // Paginiert automatisch. Statischer Cache (15 min) verhindert Rate-Limiting bei Navigation.
    func fetchMatchesByDateRange(for leagueID: Int, from: String, to: String) async -> [MatchData] {
        let cacheKey = "\(leagueID)|\(from)|\(to)"

        // 1. In-Memory (schnellste Schicht). Enthält der Eintrag ein laufendes oder ein schon
        // angepfiffenes, aber noch als „NS" gespeichertes Spiel, ist er für Live-Punkte veraltet → neu laden.
        if let c = Self.dateRangeCache[cacheKey], Date().timeIntervalSince(c.date) < Self.dateRangeCacheTTL,
           !Self.hasInProgressMatch(c.matches) {
            return c.matches
        }

        // 2. Disk-Cache (überlebt App-Neustarts)
        if let cached = readDiskCache(key: cacheKey), !Self.hasInProgressMatch(cached) {
            Self.dateRangeCache[cacheKey] = (cached, Date())
            return cached
        }

        // 3. API-Call — `&page` lehnt api-sports auf /fixtures ab; alles kommt in EINER Antwort.
        var all: [MatchData] = []
        var paginationComplete = false
        var comp = URLComponents(string: "\(baseURL)/fixtures")!
        comp.queryItems = [
            URLQueryItem(name: "league",  value: "\(leagueID)"),
            URLQueryItem(name: "season",  value: "\(season(for: leagueID))"),
            URLQueryItem(name: "from",    value: from),
            URLQueryItem(name: "to",      value: to)
        ]
        if let url = comp.url,
           let data = try? await performRequest(url: url),
           let resp = AppLog.decode(APIFixturesResponse.self, from: data) {
            all = resp.response
            paginationComplete = true
        }
        if !all.isEmpty, paginationComplete {
            // Nur vollständige Ergebnisse cachen (In-Memory + Disk) – unvollständige Pagination
            // würde sonst den Cache für die TTL vergiften.
            Self.dateRangeCache[cacheKey] = (all, Date())
            let localFmt = DateFormatter(); localFmt.dateFormat = "yyyy-MM-dd"
            let todayStr = localFmt.string(from: Date())
            let diskTTL: TimeInterval = to < todayStr ? 30 * 24 * 3600 : 24 * 3600
            writeDiskCache(key: cacheKey, matches: all, ttl: diskTTL)
        } else if let stale = readDiskCacheStale(key: cacheKey) {
            // Pagination abgebrochen oder API fehlgeschlagen → vollständige Stale-Daten bevorzugen
            Self.dateRangeCache[cacheKey] = (stale, Date())
            return stale
        }
        // Unvollständig & kein Stale-Fallback: Teildaten zurückgeben, aber NICHT cachen → Retry beim nächsten Aufruf.
        return all
    }

    /// true, wenn ein Spiel läuft oder laut Anstoßzeit schon laufen müsste (Status noch NS/TBD).
    /// Solche Cache-Einträge sind für Live-Punkte/Live-Stände nicht verwendbar.
    static func hasInProgressMatch(_ matches: [MatchData]) -> Bool {
        let live: Set<String> = ["1H", "2H", "HT", "ET", "BT", "P", "LIVE", "SUSP", "INT"]
        let iso = ISO8601DateFormatter()
        let now = Date()
        return matches.contains { m in
            let s = m.fixture.status.short
            if live.contains(s) { return true }
            guard s == "NS" || s == "TBD", let kickoff = iso.date(from: m.fixture.date) else { return false }
            // Nach 3 h greift ohnehin die Stale-Erkennung in readDiskCache.
            return kickoff <= now && now.timeIntervalSince(kickoff) < 3 * 3600
        }
    }

    // MARK: - Disk-Cache Hilfsfunktionen

    private struct DiskCacheEntry: Codable {
        let savedAt: Date
        let matches: [MatchData]
        var ttl: TimeInterval = 24 * 3600  // default 24h; historische Daten: 30 Tage
    }

    private func diskCacheURL(key: String) -> URL {
        // Cache-Key zu sicherem Dateinamen umwandeln
        let safe = key.replacingOccurrences(of: "|", with: "_")
                      .replacingOccurrences(of: "/", with: "-")
        return Self.diskCacheDir.appendingPathComponent("\(safe).json")
    }

    private func readDiskCache(key: String) -> [MatchData]? {
        let url = diskCacheURL(key: key)
        guard let data = try? Data(contentsOf: url),
              let entry = AppLog.decode(DiskCacheEntry.self, from: data),
              Date().timeIntervalSince(entry.savedAt) < entry.ttl else { return nil }
        let iso = ISO8601DateFormatter()
        let threeHoursAgo = Date().addingTimeInterval(-3 * 3600)
        let hasStaleNS = entry.matches.contains { match in
            guard match.fixture.status.short == "NS" else { return false }
            guard let kickoff = iso.date(from: match.fixture.date) else { return false }
            return kickoff < threeHoursAgo
        }
        // Eingefrorene Live-Scores: Match war Live als gecacht, Anpfiff >3h vergangen → Endstand fehlt
        let liveStatuses: Set<String> = ["1H", "2H", "HT", "ET", "P", "LIVE"]
        let hasStaleLive = entry.matches.contains { match in
            guard liveStatuses.contains(match.fixture.status.short) else { return false }
            guard let kickoff = iso.date(from: match.fixture.date) else { return false }
            return kickoff < threeHoursAgo
        }
        if hasStaleNS || hasStaleLive { return nil }
        return entry.matches
    }

    private func readDiskCacheStale(key: String) -> [MatchData]? {
        let url = diskCacheURL(key: key)
        guard let data = try? Data(contentsOf: url),
              let entry = AppLog.decode(DiskCacheEntry.self, from: data)
        else { return nil }
        return entry.matches
    }

    private func writeDiskCache(key: String, matches: [MatchData], ttl: TimeInterval = 24 * 3600) {
        let url = diskCacheURL(key: key)
        let entry = DiskCacheEntry(savedAt: Date(), matches: matches, ttl: ttl)
        try? JSONEncoder().encode(entry).write(to: url, options: .atomic)
    }

    func fetchUpcomingMatches(for leagueID: Int) async -> [MatchData] {
        let iso = ISO8601DateFormatter()
        let now = Date()
        let from = String(iso.string(from: now).prefix(10))
        let to   = String(iso.string(from: now.addingTimeInterval(14 * 86400)).prefix(10))

        var comp = URLComponents(string: "\(baseURL)/fixtures")!
        comp.queryItems = [
            URLQueryItem(name: "league", value: "\(leagueID)"),
            URLQueryItem(name: "season", value: "\(season(for: leagueID))"),
            URLQueryItem(name: "from",   value: from),
            URLQueryItem(name: "to",     value: to)
        ]
        guard let url = comp.url,
              let data = try? await performRequest(url: url),
              let resp = AppLog.decode(APIFixturesResponse.self, from: data) else {
            return []
        }
        let upcomingFiltered = resp.response.filter { match in
            guard ["NS", "TBD"].contains(match.fixture.status.short) else { return false }
            return !isPlayoffRound(match.league.round ?? "")
        }
        let upcomingByRound = Dictionary(grouping: upcomingFiltered) { $0.league.round ?? "" }
        let upcomingMax = upcomingByRound.values.map(\.count).max() ?? 0
        if upcomingMax >= 5 {
            return upcomingFiltered.filter { (upcomingByRound[$0.league.round ?? ""]?.count ?? 0) > 1 }
        }
        return upcomingFiltered
    }

    // Gibt NS/TBD + aktuell Live-Spiele zurück (für Top-Spiele auf der Startseite).
    // @MainActor: thread-sicherer Cache-Zugriff; Network-Call läuft im Kind-Task off-MainActor.
    @MainActor
    func fetchCurrentAndUpcomingMatches(for leagueID: Int) async -> [MatchData] {
        let iso = ISO8601DateFormatter()
        if let c = Self.upcomingCache[leagueID], Date().timeIntervalSince(c.date) < Self.upcomingCacheTTL {
            let hasStarted = c.matches.contains { m in
                guard m.fixture.status.short == "NS" else { return false }
                guard let kickoff = iso.date(from: m.fixture.date) else { return false }
                return kickoff < Date()
            }
            // Enthält der Cache ein Live-Spiel → als stale behandeln (Score könnte sich geändert haben).
            let live: Set<String> = ["1H", "2H", "HT", "ET", "P", "LIVE"]
            let hasLive = c.matches.contains { live.contains($0.fixture.status.short) }
            if !hasStarted && !hasLive { return c.matches }
        }

        if let until = Self.upcomingEmptyUntil[leagueID], until > Date() {
            if let lg = Self.upcomingLastGood[leagueID],
               Date().timeIntervalSince(lg.date) < Self.upcomingLastGoodTTL {
                return lg.matches
            }
            return []
        }

        // Laufenden Request für diese Liga abwarten statt doppelten API-Call zu machen
        if let existing = Self.inFlightUpcoming[leagueID] {
            return await existing.value
        }

        let capturedSelf = self
        let task = Task<[MatchData], Never> {
            var r = await capturedSelf._networkFetchCurrentAndUpcoming(leagueID: leagueID)
            // Ein transienter Leerabruf (Timeout/429) darf eine Liga nicht ausblenden → EINMAL neu.
            if r.isEmpty {
                try? await Task.sleep(nanoseconds: 500_000_000)
                r = await capturedSelf._networkFetchCurrentAndUpcoming(leagueID: leagueID)
            }
            return r
        }
        Self.inFlightUpcoming[leagueID] = task
        let result = await task.value
        Self.inFlightUpcoming.removeValue(forKey: leagueID)

        if result.isEmpty {
            Self.upcomingEmptyUntil[leagueID] = Date().addingTimeInterval(Self.upcomingEmptyTTL)
            // Weiterhin leer: den guten 5-Min-Cache NICHT mit [] überschreiben. Frisches
            // Last-Good (<2h) zurückgeben, damit die Liga in allen Sektionen sichtbar bleibt.
            if let lg = Self.upcomingLastGood[leagueID],
               Date().timeIntervalSince(lg.date) < Self.upcomingLastGoodTTL {
                return lg.matches
            }
            return result
        }
        Self.upcomingCache[leagueID] = (result, Date())
        Self.upcomingLastGood[leagueID] = (result, Date())
        return result
    }

    private func _networkFetchCurrentAndUpcoming(leagueID: Int) async -> [MatchData] {
        let raw = await _networkFetchCurrentAndUpcomingRaw(leagueID: leagueID)
        // Gated Wettbewerbe (UEFA-Quali + nationale Pokale): Vor-Hauptrunde-Spiele sind nicht tippbar →
        // herausfiltern, damit sie nicht in „offene Tipps"/„Top Spiele"/Community-Zählung auftauchen.
        // Hauptrunde + K.-o. bleiben.
        guard Self.uefaQualiLeagueIDs.contains(leagueID) || Self.cupTopLeague[leagueID] != nil else { return raw }
        let pre = await preMainRounds(for: leagueID)
        return raw.filter {
            let r = $0.league.round ?? ""
            return !isUefaQualifierRound(r, leagueID: leagueID) && !pre.contains(r)
        }
    }

    private func _networkFetchCurrentAndUpcomingRaw(leagueID: Int) async -> [MatchData] {
        // KO-Ligen (WM, EM, CL etc.): Direkt zur aktuellen Runde springen statt alle Runden zu scannen.
        // Sequenzieller Scan von Runde 1 = bis zu 20+ uncachte Calls bei CL → Rate-Limit erschöpft.
        if LeagueMapper.getMaxMatchday(for: leagueID) == 0 {
            let valid: Set<String> = ["NS", "TBD", "1H", "2H", "HT", "ET", "P", "LIVE"]

            if let currentRound = await fetchCurrentRound(for: leagueID) {
                let matches = await fetchMatchesForRoundCached(leagueID, round: currentRound)
                let active = matches.filter { valid.contains($0.fixture.status.short) }
                if !active.isEmpty {
                    // Nächste Runde für Vorschau dazuladen (gecacht)
                    let allRounds = await fetchAllRounds(for: leagueID)
                    if let idx = allRounds.firstIndex(of: currentRound), idx + 1 < allRounds.count {
                        let next = await fetchMatchesForRoundCached(leagueID, round: allRounds[idx + 1])
                        return active + next.filter { valid.contains($0.fixture.status.short) }
                    }
                    return active
                }
            }

            // Fallback: sequenzieller Scan (nur wenn fetchCurrentRound fehlschlägt)
            let allRounds = await fetchAllRounds(for: leagueID)
            for (i, round) in allRounds.enumerated() {
                let matches = await fetchMatchesForRoundCached(leagueID, round: round)
                let active = matches.filter { valid.contains($0.fixture.status.short) }
                if !active.isEmpty {
                    var result = active
                    if i + 1 < allRounds.count {
                        let next = await fetchMatchesForRoundCached(leagueID, round: allRounds[i + 1])
                        result += next.filter { valid.contains($0.fixture.status.short) }
                    }
                    return result
                }
            }
            return []
        }

        let iso = ISO8601DateFormatter()
        let now = Date()
        let from = String(iso.string(from: now.addingTimeInterval(-86400)).prefix(10)) // -1 Tag fängt Live-Spiele
        let to   = String(iso.string(from: now.addingTimeInterval(21 * 86400)).prefix(10))

        var comp = URLComponents(string: "\(baseURL)/fixtures")!
        comp.queryItems = [
            URLQueryItem(name: "league", value: "\(leagueID)"),
            URLQueryItem(name: "season", value: "\(season(for: leagueID))"),
            URLQueryItem(name: "from",   value: from),
            URLQueryItem(name: "to",     value: to)
        ]
        guard let url = comp.url,
              let data = try? await performRequest(url: url),
              let resp = AppLog.decode(APIFixturesResponse.self, from: data) else {
            return []
        }
        let valid: Set<String> = ["NS", "TBD", "1H", "2H", "HT", "ET", "P", "LIVE"]
        let filtered = resp.response.filter { match in
            guard valid.contains(match.fixture.status.short) else { return false }
            guard LeagueMapper.hasRelegationPlayoff(leagueID: leagueID) else { return true }
            return !isPlayoffRound(match.league.round ?? "", leagueID: leagueID)
        }
        // Singleton-Runden-Filter: Runden mit nur 1 Spiel entfernen wenn andere Runden
        // ≥5 Spiele haben (reguläre Liga) → fängt Playoff-Matches mit normalem Rundennamen
        let byRound = Dictionary(grouping: filtered) { $0.league.round ?? "" }
        let maxCount = byRound.values.map(\.count).max() ?? 0
        var result: [MatchData]
        if maxCount >= 5 {
            result = filtered.filter { (byRound[$0.league.round ?? ""]?.count ?? 0) > 1 }
        } else {
            result = filtered
        }
        // Filter 3: RoundNum > maxMatchday → Playoff-Match mit unbekanntem Round-Namen herausfiltern
        let maxMd = LeagueMapper.getMaxMatchday(for: leagueID)
        if maxMd > 0 {
            result = result.filter { match in
                let r = match.league.round ?? ""
                let roundNum = r.components(separatedBy: CharacterSet.decimalDigits.inverted)
                    .compactMap { Int($0) }.last ?? 0
                return roundNum == 0 || roundNum <= maxMd
            }
        }
        return result
    }

    // MARK: - Standings

    func fetchStandings(for leagueID: Int) async -> [StandingEntry] {
        if let cached = standingsCache[leagueID],
           Date().timeIntervalSince(cached.date) < cacheExpiry {
            return cached.entries
        }
        let entries = await fetchStandingsRaw(leagueID: leagueID, season: season(for: leagueID))
        if !entries.isEmpty { standingsCache[leagueID] = (entries: entries, date: Date()) }
        return entries
    }

    /// Roher Standings-Abruf für eine bestimmte Saison (ohne den leagueID-Cache zu berühren) — dient
    /// dem Vorsaison-Fallback der Team-Picker, ohne den aktuellen Saison-Cache zu vergiften.
    private func fetchStandingsRaw(leagueID: Int, season: Int) async -> [StandingEntry] {
        var comp = URLComponents(string: "\(baseURL)/standings")!
        comp.queryItems = [
            URLQueryItem(name: "league", value: "\(leagueID)"),
            URLQueryItem(name: "season", value: "\(season)")
        ]
        guard let url = comp.url,
              let data = try? await performRequest(url: url),
              let resp = AppLog.decode(APIStandingsResponse.self, from: data),
              let wrapper = resp.response.first,
              !wrapper.league.standings.isEmpty else {
            return []
        }

        // Alle Gruppen flachen, Duplikate entfernen (WM/EM liefert Gruppen- + Gesamttabelle)
        var seen = Set<Int>()
        return wrapper.league.standings
            .flatMap { $0 }
            .filter { seen.insert($0.team.id).inserted }
            .sorted { $0.team.name < $1.team.name }
    }

    func fetchGroupStandings(for leagueID: Int) async -> [[StandingEntry]] {
        if let cached = groupStandingsCache[leagueID],
           Date().timeIntervalSince(cached.date) < cacheExpiry {
            return cached.groups
        }

        var comp = URLComponents(string: "\(baseURL)/standings")!
        comp.queryItems = [
            URLQueryItem(name: "league", value: "\(leagueID)"),
            URLQueryItem(name: "season", value: "\(season(for: leagueID))")
        ]
        guard let url = comp.url,
              let data = try? await performRequest(url: url),
              let resp = AppLog.decode(APIStandingsResponse.self, from: data),
              let wrapper = resp.response.first,
              !wrapper.league.standings.isEmpty else {
            return []
        }

        let groups = wrapper.league.standings.filter { !$0.isEmpty }
        groupStandingsCache[leagueID] = (groups: groups, date: Date())
        return groups
    }

    // MARK: - Wettquoten

    func fetchOdds(for fixtureId: Int) async -> MatchWinnerOdds? {
        if let cached = Self.oddsCache[fixtureId],
           Date().timeIntervalSince(cached.date) < cacheExpiry {
            return cached.odds
        }
        var comp = URLComponents(string: "\(baseURL)/odds")!
        comp.queryItems = [URLQueryItem(name: "fixture", value: "\(fixtureId)")]
        guard let url = comp.url,
              let data = try? await performRequest(url: url),
              let resp = AppLog.decode(APIOddsResponse.self, from: data),
              let wrapper = resp.response.first else { return nil }

        for bookmaker in wrapper.bookmakers {
            guard let bet = bookmaker.bets.first(where: { $0.id == 1 || $0.name == "Match Winner" })
            else { continue }
            guard let homeVal = bet.values.first(where: { $0.value == "Home" }),
                  let drawVal = bet.values.first(where: { $0.value == "Draw" }),
                  let awayVal = bet.values.first(where: { $0.value == "Away" }),
                  let h = Double(homeVal.odd), let d = Double(drawVal.odd), let a = Double(awayVal.odd),
                  h > 1, d > 1, a > 1
            else { continue }
            let result = MatchWinnerOdds(home: h, draw: d, away: a)
            Self.oddsCache[fixtureId] = (result, Date())
            return result
        }
        return nil
    }

    // MARK: - Injuries

    func fetchInjuries(for leagueID: Int) async -> [InjuryData] {
        if let cached = injuriesCache[leagueID],
           Date().timeIntervalSince(cached.date) < injuriesCacheExpiry {
            return cached.injuries
        }
        var comp = URLComponents(string: "\(baseURL)/injuries")!
        comp.queryItems = [
            URLQueryItem(name: "league", value: "\(leagueID)"),
            URLQueryItem(name: "season", value: "\(season(for: leagueID))")
        ]
        guard let url = comp.url,
              let data = try? await performRequest(url: url),
              let resp = AppLog.decode(APIInjuriesResponse.self, from: data) else {
            return []
        }
        injuriesCache[leagueID] = (injuries: resp.response, date: Date())
        return resp.response
    }

    // MARK: - Lineups

    func fetchLineups(for fixtureId: Int) async -> [TeamLineup] {
        if let cached = lineupsCache[fixtureId],
           Date().timeIntervalSince(cached.date) < lineupsCacheExpiry {
            return cached.lineups
        }

        var comp = URLComponents(string: "\(baseURL)/fixtures/lineups")!
        comp.queryItems = [URLQueryItem(name: "fixture", value: "\(fixtureId)")]
        guard let url = comp.url,
              let data = try? await performRequest(url: url),
              let resp = AppLog.decode(APILineupsResponse.self, from: data) else {
            return []
        }

        // Leere Antworten nicht cachen: API liefert Aufstellungen erst ~1 h vor Anpfiff –
        // sonst zeigt die View bis zu 5 Min lang nichts, obwohl sie inzwischen verfügbar sind.
        if !resp.response.isEmpty {
            lineupsCache[fixtureId] = (lineups: resp.response, date: Date())
        }
        return resp.response
    }

    // MARK: - Players

    func searchPlayers(in leagueID: Int, query: String) async -> [PlayerBasicInfo] {
        // Die neue Saison hat bei API-Football oft noch keine Spielerdaten (/players?season=2026 leer).
        // Bei leerem Ergebnis auf die Vorsaison zurückfallen, damit z. B. Musiala auffindbar bleibt.
        let s = season(for: leagueID)
        if let hits = await searchPlayers(in: leagueID, query: query, season: s), !hits.isEmpty {
            return hits
        }
        return await searchPlayers(in: leagueID, query: query, season: s - 1) ?? []
    }

    private func searchPlayers(in leagueID: Int, query: String, season: Int) async -> [PlayerBasicInfo]? {
        var comp = URLComponents(string: "\(baseURL)/players")!
        comp.queryItems = [
            URLQueryItem(name: "league",  value: "\(leagueID)"),
            URLQueryItem(name: "season",  value: "\(season)"),
            URLQueryItem(name: "search",  value: query)
        ]
        guard let url = comp.url,
              let data = try? await performRequest(url: url),
              let resp = AppLog.decode(APIPlayersResponse.self, from: data) else {
            return nil
        }
        return resp.response.map(\.player)
    }

    /// Aktueller Kader eines Teams für die Zwei-Schritt-Spielerauswahl (erst Team, dann Spieler) der
    /// Bonus-Tipps. `/players/squads?team=` (kein season-Param). **Disk-Cache max. 12 h** → solange die
    /// Bonustipps offen sind (nur dann öffnet der Picker), fließt der aktuelle Kader regelmäßig neu ein;
    /// ist der Bonus zu, wird der Picker nicht geöffnet → kein Nachladen.
    func fetchTeamSquad(teamID: Int) async -> [PlayerBasicInfo] {
        let diskURL = Self.diskCacheDir.appendingPathComponent("squad_v2_\(teamID).json")
        func readDisk() -> [PlayerBasicInfo]? {
            guard let data = try? Data(contentsOf: diskURL),
                  let cached = AppLog.decode([PlayerBasicInfo].self, from: data),
                  !cached.isEmpty else { return nil }
            return cached
        }
        // Frischer Cache (< 12 h) → direkt nutzen.
        if let attrs = try? FileManager.default.attributesOfItem(atPath: diskURL.path),
           let modified = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(modified) < 12 * 3600,
           let cached = readDisk() {
            return cached
        }
        var comp = URLComponents(string: "\(baseURL)/players/squads")!
        comp.queryItems = [URLQueryItem(name: "team", value: "\(teamID)")]
        guard let url = comp.url,
              let data = try? await performRequest(url: url),
              let resp = AppLog.decode(APISquadResponse.self, from: data),
              let squad = resp.response.first else {
            // Fetch fehlgeschlagen (z. B. Rate-Limit) → notfalls den (veralteten) Cache statt leer.
            return readDisk() ?? []
        }
        let players = squad.players
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if !players.isEmpty { try? JSONEncoder().encode(players).write(to: diskURL) }
        return players.isEmpty ? (readDisk() ?? []) : players
    }

    // Alle Saisonspiele einer Liga — mit Paginierung, dateRangeCache (6h Memory + 24h Disk)
    func fetchAllSeasonFixtures(for leagueID: Int) async -> [MatchData] {
        let cacheKey = "season_v2_\(leagueID)_\(season(for: leagueID))"
        let diskURL = Self.diskCacheDir.appendingPathComponent("\(cacheKey).json")

        let iso = ISO8601DateFormatter()
        let threeHoursAgo = Date().addingTimeInterval(-3 * 3600)
        func hasStaleNS(_ matches: [MatchData]) -> Bool {
            matches.contains { m in
                guard m.fixture.status.short == "NS" else { return false }
                guard let kickoff = iso.date(from: m.fixture.date) else { return false }
                return kickoff < threeHoursAgo
            }
        }
        // Eingefrorene Live-Scores: Match war Live als gecacht, Anpfiff >3h → Endstand fehlt
        func hasStaleLive(_ matches: [MatchData]) -> Bool {
            let live: Set<String> = ["1H", "2H", "HT", "ET", "P", "LIVE"]
            return matches.contains { m in
                guard live.contains(m.fixture.status.short) else { return false }
                guard let kickoff = iso.date(from: m.fixture.date) else { return false }
                return kickoff < threeHoursAgo
            }
        }
        // Hinweis: Das Setzen des Bonus-„gestartet"-Flags passiert NICHT mehr hier (setzte fälschlich schon
        // bei Pokal-/Quali-Vorrundenspielen). Den Sticky-Flag setzt ausschließlich `bonusStatus`
        // (hauptrunden-genau). `markStarted` bleibt als reiner Pass-Through (identisch), um die
        // Aufrufstellen unverändert zu lassen.
        func markStarted(_ matches: [MatchData]) -> [MatchData] { matches }

        if let entry = Self.dateRangeCache[cacheKey],
           Date().timeIntervalSince(entry.date) < Self.dateRangeCacheTTL,
           !hasStaleNS(entry.matches), !hasStaleLive(entry.matches) {
            return markStarted(entry.matches)
        }
        // Disk-Cache: wenn frisch genug → direkt nutzen; sonst als Stale-Fallback MERKEN (nicht löschen),
        // falls der frische Fetch scheitert (Rate-Limit) — sonst gäbe es „keine Spiele" beim 1. Öffnen.
        var staleFallback: [MatchData]? = nil
        if let data = try? Data(contentsOf: diskURL),
           let cached = AppLog.decode([MatchData].self, from: data) {
            // 24-h-Disk-TTL durchsetzen (die Datei speichert nur [MatchData], daher via modificationDate).
            // Ohne diesen Alterscheck wurde ein alter Snapshot (z. B. reine Gruppenphase, alles FT → weder
            // stale-NS noch stale-live) DAUERHAFT ausgeliefert → WM blieb ewig auf „Group Stage 2".
            let diskDate = (try? FileManager.default.attributesOfItem(atPath: diskURL.path))?[.modificationDate] as? Date
            let freshEnough = diskDate.map { Date().timeIntervalSince($0) < Self.diskCacheTTL } ?? false
            if freshEnough, !hasStaleNS(cached), !hasStaleLive(cached) {
                Self.dateRangeCache[cacheKey] = (cached, Date())
                return markStarted(cached)
            }
            staleFallback = cached
        }
        if staleFallback == nil { staleFallback = Self.dateRangeCache[cacheKey]?.matches }

        // api-sports lehnt `&page` auf /fixtures (league+season) ab (leere response + errors:{page}).
        // Alle Saison-Fixtures kommen in EINER Antwort (paging.total = 1) → ein einzelner Fetch.
        var all: [MatchData] = []
        var paginationComplete = false
        var comp = URLComponents(string: "\(baseURL)/fixtures")!
        comp.queryItems = [
            URLQueryItem(name: "league", value: "\(leagueID)"),
            URLQueryItem(name: "season", value: "\(season(for: leagueID))")
        ]
        if let url = comp.url,
           let data = try? await performRequest(url: url),
           let resp = AppLog.decode(APIFixturesResponse.self, from: data) {
            all = resp.response
            paginationComplete = true
        }
        // Nur vollständige Ergebnisse cachen (In-Memory + Disk) – sonst würde unvollständige
        // Pagination den Cache vergiften.
        if !all.isEmpty, paginationComplete {
            Self.dateRangeCache[cacheKey] = (all, Date())
            try? JSONEncoder().encode(all).write(to: diskURL)
            return markStarted(all)
        }
        // Fetch leer (z. B. Rate-Limit / 429): NICHT leer zurückgeben, wenn wir noch (evtl. veraltete)
        // Daten haben → verhindert „keine Spiele" beim ersten Öffnen. Sonst die (Teil-)Daten zurückgeben.
        if all.isEmpty, let stale = staleFallback { return markStarted(stale) }
        return markStarted(all)
    }

    // Alle Runden einer Liga (für KO-Wettbewerbe wie DFB-Pokal, CL etc.)
    func fetchAllRounds(for leagueID: Int) async -> [String] {
        if let c = Self.allRoundsCache[leagueID],
           Date().timeIntervalSince(c.date) < Self.allRoundsCacheTTL {
            return c.rounds
        }
        var comp = URLComponents(string: "\(baseURL)/fixtures/rounds")!
        comp.queryItems = [
            URLQueryItem(name: "league", value: "\(leagueID)"),
            URLQueryItem(name: "season", value: "\(season(for: leagueID))")
        ]
        guard let url = comp.url,
              let data = try? await performRequest(url: url),
              let resp = AppLog.decode(APIRoundsResponse.self, from: data) else {
            // Netzfehler: abgelaufenen Cache weiterverwenden statt leer → KO-Fallback bleibt nutzbar.
            return Self.allRoundsCache[leagueID]?.rounds ?? []
        }
        let rounds = resp.response
        if !rounds.isEmpty {
            Self.allRoundsCache[leagueID] = (rounds, Date())
            return rounds
        }
        // Frisch leer: falls vorhanden lieber die (abgelaufenen) bekannten Runden.
        return Self.allRoundsCache[leagueID]?.rounds ?? []
    }

    func fetchCurrentRoundsRaw(for leagueID: Int) async -> [String] {
        var comp = URLComponents(string: "\(baseURL)/fixtures/rounds")!
        comp.queryItems = [
            URLQueryItem(name: "league",  value: "\(leagueID)"),
            URLQueryItem(name: "season",  value: "\(season(for: leagueID))"),
            URLQueryItem(name: "current", value: "true")
        ]
        guard let url = comp.url,
              let data = try? await performRequest(url: url),
              let resp = AppLog.decode(APIRoundsResponse.self, from: data) else { return [] }
        return resp.response
    }

    // MARK: - Match Events & Statistics

    // Cache: 30 Sek für Live-Spiele, 1h für abgeschlossene
    private var eventsCache: [Int: (events: [MatchEvent], date: Date)] = [:]
    private var statsCache:  [Int: (stats: [TeamStatistics], date: Date)] = [:]

    func fetchMatchEvents(for fixtureId: Int, isLive: Bool) async -> [MatchEvent] {
        let ttl: TimeInterval = isLive ? 30 : 3600
        if let c = eventsCache[fixtureId], Date().timeIntervalSince(c.date) < ttl { return c.events }
        var comp = URLComponents(string: "\(baseURL)/fixtures/events")!
        comp.queryItems = [URLQueryItem(name: "fixture", value: "\(fixtureId)")]
        guard let url = comp.url,
              let data = try? await performRequest(url: url),
              let resp = AppLog.decode(APIEventsResponse.self, from: data) else { return [] }
        eventsCache[fixtureId] = (resp.response, Date())
        return resp.response
    }

    func fetchMatchStatistics(for fixtureId: Int, isLive: Bool) async -> [TeamStatistics] {
        let ttl: TimeInterval = isLive ? 30 : 3600
        if let c = statsCache[fixtureId], Date().timeIntervalSince(c.date) < ttl { return c.stats }
        var comp = URLComponents(string: "\(baseURL)/fixtures/statistics")!
        comp.queryItems = [URLQueryItem(name: "fixture", value: "\(fixtureId)")]
        guard let url = comp.url,
              let data = try? await performRequest(url: url),
              let resp = AppLog.decode(APIStatisticsResponse.self, from: data) else { return [] }
        statsCache[fixtureId] = (resp.response, Date())
        return resp.response
    }

    // Spielernoten/-statistiken je Spieler-ID (Note, Tore, Vorlagen, Karten). Live 30 s / sonst 1 h.
    private var playerStatsCache: [Int: (stats: [Int: PlayerMatchStat], date: Date)] = [:]

    func fetchPlayerStats(for fixtureId: Int, isLive: Bool) async -> [Int: PlayerMatchStat] {
        let ttl: TimeInterval = isLive ? 30 : 3600
        if let c = playerStatsCache[fixtureId], Date().timeIntervalSince(c.date) < ttl { return c.stats }
        var comp = URLComponents(string: "\(baseURL)/fixtures/players")!
        comp.queryItems = [URLQueryItem(name: "fixture", value: "\(fixtureId)")]
        guard let url = comp.url,
              let data = try? await performRequest(url: url),
              let resp = AppLog.decode(APIPlayersStatsResponse.self, from: data) else { return [:] }

        var dict: [Int: PlayerMatchStat] = [:]
        for team in resp.response {
            for pw in team.players {
                let s = pw.statistics.first
                dict[pw.player.id] = PlayerMatchStat(
                    rating:  s?.games?.rating.flatMap { Double($0) },
                    goals:   s?.goals?.total ?? 0,
                    assists: s?.goals?.assists ?? 0,
                    yellow:  s?.cards?.yellow ?? 0,
                    red:     s?.cards?.red ?? 0
                )
            }
        }
        playerStatsCache[fixtureId] = (dict, Date())
        return dict
    }

    // MARK: - Smart Top Matches
    //
    // Logik:
    //   Phase 1 – Live-Spiele, standings-basiert sortiert:
    //             Favoriten → Titelrennen (beide Top-8) → Abstiegskampf (Bottom-5) → nach kombiniertem Rang
    //   Phase 2 – Anstehende Spiele nach Anpfiff-Zeit, Favoriten zuerst
    //   Phase 3 – Fallback: Standard-Top-Ligen

    func fetchSmartTopMatches(
        favoriteTeamIds: [Int],
        favoriteLeagueIds: [Int],
        activeLeagueIds: [Int],
        preloaded: [Int: [MatchData]]
    ) async -> [MatchData] {
        let iso = ISO8601DateFormatter()
        let favTeamSet   = Set(favoriteTeamIds)
        let favLeagueSet = Set(favoriteLeagueIds)

        // Stabile Reihenfolge: InsertionOrder-Deduplizierung statt Set → verhindert wechselnde Spielreihenfolge
        var seenIds = Set<Int>()
        var allLeagueIds: [Int] = []
        for id in activeLeagueIds + favoriteLeagueIds {
            if seenIds.insert(id).inserted { allLeagueIds.append(id) }
        }

        // Fehlende Ligen nachladen
        var upcoming = preloaded
        for id in allLeagueIds where upcoming[id] == nil {
            upcoming[id] = await fetchCurrentAndUpcomingMatches(for: id)
        }

        var allMatches: [MatchData] = []
        for id in allLeagueIds { allMatches += upcoming[id] ?? [] }

        let liveStatuses: Set<String> = ["1H", "2H", "HT", "ET", "P", "LIVE"]
        let liveMatches  = allMatches.filter { liveStatuses.contains($0.fixture.status.short) }
        let upcomingOnly = allMatches.filter { ["NS", "TBD"].contains($0.fixture.status.short) }

        // Tabellen für Live-Ligen parallel laden (6h-Cache → meist sofort)
        var standingsMap: [Int: [StandingEntry]] = [:]
        let liveLeagueIds = Set(liveMatches.map { $0.league.id })
        if !liveLeagueIds.isEmpty {
            await withTaskGroup(of: (Int, [StandingEntry]).self) { group in
                for lid in liveLeagueIds {
                    group.addTask { (lid, await self.fetchStandings(for: lid)) }
                }
                for await (lid, entries) in group { standingsMap[lid] = entries }
            }
        }

        // Prioritäts-Score für Sortierung:
        //  -2 = Favoriten-Team, -1 = Favoriten-Liga
        //   0 = Titelrennen (beide Top-8)
        //   1 = Abstiegskampf (mind. ein Team in Bottom-5)
        //   2+ = kombinierter Tabellenrang
        func matchPriority(_ m: MatchData) -> Int {
            if favTeamSet.contains(m.teams.home.id) || favTeamSet.contains(m.teams.away.id) { return -2 }
            if favLeagueSet.contains(m.league.id) { return -1 }
            let entries  = standingsMap[m.league.id] ?? []
            let total    = entries.count
            guard total > 0 else { return 200 }
            let homeRank = entries.first(where: { $0.team.id == m.teams.home.id })?.rank ?? (total + 1)
            let awayRank = entries.first(where: { $0.team.id == m.teams.away.id })?.rank ?? (total + 1)
            if homeRank <= 8 && awayRank <= 8                                              { return 0 }
            if total >= 5 && (homeRank >= total - 4 || awayRank >= total - 4)              { return 1 }
            return homeRank + awayRank + 2
        }

        let sortedLive = liveMatches.sorted { matchPriority($0) < matchPriority($1) }

        var result  = [MatchData]()
        var usedIds = Set<Int>()

        func add(_ m: MatchData) {
            guard result.count < 5, usedIds.insert(m.fixture.id).inserted else { return }
            result.append(m)
        }

        // PHASE 1 – Live-Spiele (standings-basiert sortiert)
        sortedLive.forEach { add($0) }

        // PHASE 2 – Anstehende Spiele nach Anpfiff-Zeit, Favoriten zuerst
        let sortedUpcoming = upcomingOnly.sorted {
            (iso.date(from: $0.fixture.date) ?? .distantFuture) <
            (iso.date(from: $1.fixture.date) ?? .distantFuture)
        }

        var bucketOrder = [String]()
        var bucketMap   = [String: [MatchData]]()
        for match in sortedUpcoming {
            let key = String(match.fixture.date.prefix(16))
            if bucketMap[key] == nil { bucketOrder.append(key) }
            bucketMap[key, default: []].append(match)
        }

        for key in bucketOrder where result.count < 5 {
            let bucket = bucketMap[key] ?? []
            bucket.filter { favTeamSet.contains($0.teams.home.id) || favTeamSet.contains($0.teams.away.id) }.forEach { add($0) }
            bucket.filter { favLeagueSet.contains($0.league.id) }.forEach { add($0) }
            bucket.forEach { add($0) }
        }

        // PHASE 3 – Fallback: Standard-Top-Ligen (CL, BL, PL, La Liga, Serie A, MLS, Saudi)
        // fetchCurrentAndUpcomingMatches statt fetchUpcomingMatches → nutzt 5-min-Cache + In-Flight-Dedup
        if result.isEmpty {
            let defaultLeagues = [1, 2, 78, 39, 140, 135, 253, 307]
            for id in defaultLeagues where result.count < 5 {
                let matches: [MatchData]
                if let preloaded = upcoming[id] { matches = preloaded }
                else { matches = await fetchCurrentAndUpcomingMatches(for: id) }
                if let first = matches.first(where: { !usedIds.contains($0.fixture.id) }) { add(first) }
            }
        }

        // Kein Live-Spiel → das zeitlich nächste anstehende Spiel oben. Läuft ein Spiel, bleibt es
        // (via Phase 1) an der Spitze und wird NICHT von einem anstehenden Spiel verdrängt.
        if sortedLive.isEmpty, let nextUp = sortedUpcoming.first(where: {
            (iso.date(from: $0.fixture.date) ?? .distantPast) >= Date().addingTimeInterval(-3 * 3600)
        }) {
            result.removeAll { $0.fixture.id == nextUp.fixture.id }
            result.insert(nextUp, at: 0)
            result = Array(result.prefix(5))
        }

        return result
    }

    // MARK: - Private

    func fetchCurrentRound(for leagueID: Int) async -> String? {
        let iso = ISO8601DateFormatter()
        let now = Date()

        // 1. Live-Spiele prüfen (±1 Tag) → deren Runde hat absolute Priorität
        let liveFrom = String(iso.string(from: now.addingTimeInterval(-86400)).prefix(10))
        let liveTo   = String(iso.string(from: now.addingTimeInterval( 86400)).prefix(10))
        var liveComp = URLComponents(string: "\(baseURL)/fixtures")!
        liveComp.queryItems = [
            URLQueryItem(name: "league", value: "\(leagueID)"),
            URLQueryItem(name: "season", value: "\(season(for: leagueID))"),
            URLQueryItem(name: "from",   value: liveFrom),
            URLQueryItem(name: "to",     value: liveTo)
        ]
        if let url = liveComp.url,
           let data = try? await performRequest(url: url),
           let resp = AppLog.decode(APIFixturesResponse.self, from: data) {
            let liveStatuses: Set<String> = ["1H", "2H", "HT", "ET", "P", "LIVE"]
            if let live = resp.response.first(where: {
                liveStatuses.contains($0.fixture.status.short) &&
                !isPlayoffRound($0.league.round ?? "", leagueID: leagueID)
            }) {
                return live.league.round
            }
        }

        // 2. API-eigener "current round" Endpoint — zuverlässigste Quelle für aktuelle Runde
        // Playoff-/Relegations-Runden werden übersprungen
        var currentComp = URLComponents(string: "\(baseURL)/fixtures/rounds")!
        currentComp.queryItems = [
            URLQueryItem(name: "league",  value: "\(leagueID)"),
            URLQueryItem(name: "season",  value: "\(season(for: leagueID))"),
            URLQueryItem(name: "current", value: "true")
        ]
        if let url = currentComp.url,
           let data = try? await performRequest(url: url),
           let resp = AppLog.decode(APIRoundsResponse.self, from: data),
           let round = resp.response.first,
           !isPlayoffRound(round, leagueID: leagueID) {
            return round
        }

        // 3. Fallback: letzter FT-Match oder erster NS-Match im ±30-Tage-Fenster
        // Playoff-/Relegations-Spiele werden herausgefiltert
        let from = String(iso.string(from: now.addingTimeInterval(-30 * 86400)).prefix(10))
        let to   = String(iso.string(from: now.addingTimeInterval( 30 * 86400)).prefix(10))
        var comp = URLComponents(string: "\(baseURL)/fixtures")!
        comp.queryItems = [
            URLQueryItem(name: "league", value: "\(leagueID)"),
            URLQueryItem(name: "season", value: "\(season(for: leagueID))"),
            URLQueryItem(name: "from",   value: from),
            URLQueryItem(name: "to",     value: to)
        ]
        if let url = comp.url,
           let data = try? await performRequest(url: url),
           let resp = AppLog.decode(APIFixturesResponse.self, from: data) {
            let regular = resp.response.filter { !isPlayoffRound($0.league.round ?? "", leagueID: leagueID) }
            let sorted = regular.sorted { $0.fixture.date < $1.fixture.date }
            let finishedStatuses: Set<String> = ["FT", "AET", "PEN", "AWD", "WO"]
            if let last = sorted.last(where: { finishedStatuses.contains($0.fixture.status.short) }) {
                return last.league.round
            }
            if let next = sorted.first(where: { ["NS", "TBD"].contains($0.fixture.status.short) }) {
                return next.league.round
            }
            if let last = sorted.last { return last.league.round }
        }

        return nil
    }

    // Gecachtes ID-Token wiederverwenden; bei Ablauf holt getIDToken() intern automatisch neu.
    private func currentIDToken() async throws -> String {
        Self.idTokenLock.lock()
        let cached = Self.cachedIDToken
        Self.idTokenLock.unlock()
        if let c = cached, Date().timeIntervalSince(c.date) < Self.idTokenTTL {
            return c.token
        }
        guard let token = try? await Auth.auth().currentUser?.getIDToken() else {
            throw URLError(.userAuthenticationRequired)
        }
        Self.idTokenLock.lock()
        Self.cachedIDToken = (token, Date())
        Self.idTokenLock.unlock()
        return token
    }

    func performRequest(url: URL, attempt: Int = 1) async throws -> Data {
        let token = try await currentIDToken()
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let appCheck = await AppCheckSetup.token() {
            request.setValue(appCheck, forHTTPHeaderField: "X-Firebase-AppCheck")
        }
        // Nur den eigentlichen Netzwerk-Call durch das globale Gate schleusen. Der 429-Backoff-Sleep
        // unten läuft OHNE Slot, damit ein wartender Request die Drossel nicht blockiert.
        await Self.requestGate.acquire()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.httpSession.data(for: request)
            await Self.requestGate.release()
        } catch {
            await Self.requestGate.release()
            throw error
        }
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 429 && attempt < 3 {
                // Rate-Limit: kurz warten und nochmal versuchen
                try await Task.sleep(nanoseconds: UInt64(attempt) * 5_000_000_000)
                return try await performRequest(url: url, attempt: attempt + 1)
            }
            if http.statusCode == 401 && attempt < 2 {
                // Token evtl. abgelaufen → lokalen Cache leeren, einmal neu versuchen
                // (getIDToken() erneuert intern automatisch, falls nötig).
                Self.idTokenLock.lock(); Self.cachedIDToken = nil; Self.idTokenLock.unlock()
                return try await performRequest(url: url, attempt: attempt + 1)
            }
            if !(200...299).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
        }
        return data
    }

    private func extractMatchday(from round: String) -> Int {
        // Findet die letzte Ziffernfolge im String, unabhängig vom Format
        // "Regular Season - 34" → 34, "Ligue 1 - 34" → 34, "Round 34" → 34
        let sequences = round.components(separatedBy: CharacterSet.decimalDigits.inverted)
            .filter { !$0.isEmpty }
        if let last = sequences.last, let n = Int(last) { return n }
        return 1
    }
}
