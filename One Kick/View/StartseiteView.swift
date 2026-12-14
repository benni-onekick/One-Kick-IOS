//
//  StartseiteView.swift
//  One Kick
//
//  UPDATE:
//  - Upcoming-Matches werden einmalig geladen und für offene Tipps UND Top-Spiele geteilt.
//  - Top Spiele nutzen Smart-Algorithmus (Lieblingsteams → Lieblingsligen → aktive Ligen).
//

import SwiftUI
import Combine
import FirebaseAuth

@MainActor
class StartseiteViewModel: ObservableObject {
    @Published var openTips: [OpenTipItem] = []
    @Published var allOpenTips: [OpenTipItem] = []
    /// Aktueller Spieltag je Liga = Runde des nächsten anstehenden Spiels (getippt oder nicht), wie in „Meine Tipps“.
    private var currentRoundByLeague: [Int: String] = [:]
    @Published var liveMatches: [MatchData] = []
    @Published var topMatches: [MatchData] = []
    @Published var odds: [Int: MatchWinnerOdds] = [:]
    @Published var isLoadingTips = false
    @Published var isLoadingTop = false

    private let api = APIFootballService()
    private let betManager = BetManager()
    private static let iso = ISO8601DateFormatter()

    /// Veraltetes NS/TBD-Spiel? API-Football liefert gelegentlich alte Fixtures, die nie beendet
    /// wurden, weiter mit Status „NS" — die erscheinen sonst als „offene Tipps" für Spiele, die längst
    /// hätten stattfinden müssen. Anpfiff > 3 h in der Vergangenheit ⇒ nicht mehr anzeigen.
    /// Beendetes Spiel, dessen Anpfiff mehr als 6 h zurückliegt → nicht mehr als „Top Spiel" anzeigen.
    private func isOldFinished(_ match: MatchData) -> Bool {
        guard let d = Self.iso.date(from: match.fixture.date) else { return false }
        return d < Date().addingTimeInterval(-6 * 3600)
    }

    private func isStaleUpcoming(_ match: MatchData) -> Bool {
        guard ["NS", "TBD"].contains(match.fixture.status.short) else { return false }
        guard let d = Self.iso.date(from: match.fixture.date) else { return false }
        return d < Date().addingTimeInterval(-3 * 3600)
    }

    private var tipSavedObserver: AnyCancellable?

    init() {
        // Letzten Stand sofort anzeigen (stale-while-revalidate über App-Neustarts) →
        // Top-Spiele/offene Tipps erscheinen instant, statt auf das (ggf. kalte) Netz zu warten.
        loadSnapshot()
        // Jeder gespeicherte Tipp (auch übergreifend in mehrere Ligen, auch aus der Community heraus)
        // entfernt den passenden offenen Tipp sofort – nicht erst nach dem nächsten Ladelauf.
        tipSavedObserver = NotificationCenter.default.publisher(for: .tipSaved)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let cid = note.userInfo?["communityId"] as? String,
                      let fid = note.userInfo?["fixtureId"] as? Int else { return }
                self?.removeOpenTip(fixtureId: fid, communityId: cid)
            }
    }

    // MARK: - Disk-Snapshot (überlebt App-Neustarts)

    private struct Snapshot: Codable {
        var topMatches: [MatchData]
        var allOpenTips: [OpenTipItem]
        var liveMatches: [MatchData]
        var odds: [Int: MatchWinnerOdds]
    }

    // Application Support statt Caches: iOS leert Caches bei Updates/Speicherdruck → der Snapshot
    // (Sofortanzeige beim Start) würde sonst verloren gehen. Application Support persistiert.
    private static let snapshotURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent("OneKickStartseite", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Regenerierbare Snapshot-Daten nicht ins iCloud-Backup aufnehmen
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir.appendingPathComponent("startseite_snapshot_v1.json")
    }()

    private func loadSnapshot() {
        guard let data = try? Data(contentsOf: Self.snapshotURL),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        // Gespeicherte Top-Spiele ohne längst vergangene Partien (Snapshot kann von gestern sein).
        topMatches  = snap.topMatches.filter { !isStaleUpcoming($0) && !isOldFinished($0) }
        // Snapshot ist evtl. Stunden alt: veraltete „NS"-Spiele rausfiltern und chronologisch sortieren,
        // damit der sofort sichtbare Cache nie vergangene/falsch sortierte Tipps zeigt.
        let tips = snap.allOpenTips
            .filter { !isStaleUpcoming($0.match) }
            .sorted {
                (Self.iso.date(from: $0.match.fixture.date) ?? .distantFuture) <
                (Self.iso.date(from: $1.match.fixture.date) ?? .distantFuture)
            }
        allOpenTips = tips
        openTips    = Array(tips.prefix(2))
        liveMatches = snap.liveMatches
        odds        = snap.odds
    }

    private func persistSnapshot() {
        let snap = Snapshot(topMatches: topMatches, allOpenTips: allOpenTips,
                            liveMatches: liveMatches, odds: odds)
        if let data = try? JSONEncoder().encode(snap) {
            try? data.write(to: Self.snapshotURL)
        }
        // Gleicher Stand für die Widgets (offene Tipps).
        WidgetSnapshotWriter.shared.updateOpenTips(allOpenTips, currentRounds: currentRoundByLeague)
    }

    /// `extraLeagueNames`: Ligen der globalen Community — damit Nutzer ohne eigene Liga Top-Spiele sehen.
    private var isLoadingData = false
    private var pendingReload: (communities: [CommunityModel], extraLeagueNames: [String])?

    /// Beim Start feuern .task, onAppear, Community-Listener und App-Aktivierung fast gleichzeitig.
    /// Statt mehrerer paralleler Ladeläufe (jeweils dutzende Proxy-Requests) läuft immer nur einer;
    /// Anfragen währenddessen werden zu genau einem Nachlauf mit den neuesten Parametern zusammengefasst.
    func loadData(communities: [CommunityModel], extraLeagueNames: [String] = []) async {
        if isLoadingData {
            pendingReload = (communities, extraLeagueNames)
            return
        }
        isLoadingData = true
        defer { isLoadingData = false }
        var next: (communities: [CommunityModel], extraLeagueNames: [String])? = (communities, extraLeagueNames)
        while let args = next {
            pendingReload = nil
            await performLoad(communities: args.communities, extraLeagueNames: args.extraLeagueNames)
            next = pendingReload
        }
    }

    private func performLoad(communities: [CommunityModel], extraLeagueNames: [String]) async {
        guard !communities.isEmpty || !extraLeagueNames.isEmpty else { return }
        // Ladeindikator ab Start anzeigen (nicht erst in Phase 4) — sonst zeigt die leere Liste während
        // des ~10 s Fetches fälschlich „alle getippt" ohne Spinner.
        isLoadingTips = true
        isLoadingTop = true
        var seen = Set<Int>()
        var activeLeagueIds: [Int] = []
        for leagueName in communities.flatMap({ Array($0.activeLeagues) }) + extraLeagueNames {
            let id = LeagueMapper.getID(for: leagueName)
            if seen.insert(id).inserted { activeLeagueIds.append(id) }
        }
        let settings = UserSettings.shared
        let allNeededIds = Array(Set(activeLeagueIds + settings.favoriteLeagueIds))
        let playoffKw = ["relegation", "playoff", "play-off", "barrage", "qualifying",
                         "promotion", "qualification", "playout", "maintien"]

        // Phase 1: Playoff-Runden klassifizieren (parallel, fetchAllRounds hat 24h-Cache)
        var playoffRoundsByLeagueId: [Int: Set<String>] = [:]
        let leaguesToClassify = allNeededIds.filter {
            $0 != 9999 && LeagueMapper.hasRelegationPlayoff(leagueID: $0) && LeagueMapper.getMaxMatchday(for: $0) > 0
        }
        await withTaskGroup(of: (Int, Set<String>).self) { group in
            for id in leaguesToClassify {
                let maxMd = LeagueMapper.getMaxMatchday(for: id)
                group.addTask {
                    let allRounds = await self.api.fetchAllRounds(for: id)
                    let (_, rawPlayoff) = self.api.classifyRounds(allRounds, maxMatchday: maxMd)
                    let intraExclude = ["championship round", "championship group", "relegation group"]
                    let playoff = Set(rawPlayoff.filter { r in
                        !intraExclude.contains(where: { r.lowercased().contains($0) })
                    })
                    return (id, playoff)
                }
            }
            for await (id, rounds) in group {
                if !rounds.isEmpty { playoffRoundsByLeagueId[id] = rounds }
            }
        }

        // Phase 2: Current Matches laden — parallel, aber gedrosselt (max 4 gleichzeitig),
        // damit es schnell ist ohne Rate-Limit-Pile-up.
        var fullPreloaded: [Int: [MatchData]] = [:]
        var tipsPreloaded: [Int: [MatchData]] = [:]
        let idsToLoad = allNeededIds.filter { $0 != 9999 }
        await withTaskGroup(of: (Int, [MatchData]).self) { group in
            var iterator = idsToLoad.makeIterator()
            for _ in 0..<min(8, idsToLoad.count) {
                if let id = iterator.next() {
                    group.addTask { (id, await self.api.fetchCurrentAndUpcomingMatches(for: id)) }
                }
            }
            for await (id, matches) in group {
                fullPreloaded[id] = matches
                tipsPreloaded[id] = matches.filter { ["NS", "TBD"].contains($0.fixture.status.short) }
                if let next = iterator.next() {
                    group.addTask { (next, await self.api.fetchCurrentAndUpcomingMatches(for: next)) }
                }
            }
        }

        // Phase 3: Playoff-Matches aus tipsPreloaded herausfiltern → relegation pool
        var relegationPool: [MatchData] = []
        var seenInPool = Set<Int>()
        for id in leaguesToClassify {
            let playoffRounds = playoffRoundsByLeagueId[id] ?? []
            guard !playoffRounds.isEmpty, let matches = tipsPreloaded[id] else { continue }
            var regular: [MatchData] = []
            let maxMd = LeagueMapper.getMaxMatchday(for: id)
            for m in matches {
                let round = m.league.round ?? ""
                let lower = round.lowercased()
                let roundNum = lower.components(separatedBy: CharacterSet.decimalDigits.inverted)
                    .compactMap { Int($0) }.last ?? 0
                let isPlayoff = playoffRounds.contains(round)
                    || playoffKw.contains(where: { lower.contains($0) })
                    || (maxMd > 0 && roundNum > 0 && roundNum > maxMd)
                if isPlayoff {
                    if seenInPool.insert(m.fixture.id).inserted { relegationPool.append(m) }
                } else {
                    regular.append(m)
                }
            }
            tipsPreloaded[id] = regular
        }

        // UI sofort nach Phase 3 aktualisieren (ohne auf Phase 4 zu warten)
        tipsPreloaded[9999] = relegationPool.filter { ["NS", "TBD"].contains($0.fixture.status.short) }
        loadLiveMatches(preloaded: fullPreloaded)
        // Widget „Laufende Spiele": deine Tipps für die Spiele des Tages bereitlegen.
        let widgetMatches = fullPreloaded.values.flatMap { $0 }
        Task { await WidgetSnapshotWriter.shared.updateLiveTips(communities: communities, matches: widgetMatches) }
        // Offene Tipps und Top-Spiele nebenläufig laden (unabhängige Datenquellen) → beide erscheinen
        // früher. Beide Fetches sind durch das globale RequestGate gedeckelt, kein Rate-Limit-Risiko.
        async let openTipsTask: Void = loadOpenTips(communities: communities, preloaded: tipsPreloaded)
        async let topTask: Void = loadTopMatches(preloaded: fullPreloaded, activeLeagueIds: activeLeagueIds)
        _ = await openTipsTask
        _ = await topTask
        persistSnapshot()
        // Odds NICHT im kritischen Pfad: die Liste steht bereits, die kosmetischen 1/X/2-Quoten
        // füllen sich danach nach (spart 2–3,5 s Wartezeit vor der Anzeige).
        Task { await loadPredictions() }

        // Phase 4: DateRange-Fallback im Hintergrund (erweitert Relegations-Pool)
        let relDateFmt = DateFormatter(); relDateFmt.dateFormat = "yyyy-MM-dd"
        let relFrom = relDateFmt.string(from: Date().addingTimeInterval(-21 * 86400))
        let relTo   = relDateFmt.string(from: Date().addingTimeInterval(21 * 86400))
        for id in allNeededIds where id != 9999 && LeagueMapper.hasRelegationPlayoff(leagueID: id) {
            let all = await api.fetchMatchesByDateRange(for: id, from: relFrom, to: relTo)
            let maxMd = LeagueMapper.getMaxMatchday(for: id)
            let playoffRounds = playoffRoundsByLeagueId[id]
            for m in all {
                guard seenInPool.insert(m.fixture.id).inserted else { continue }
                let round = m.league.round ?? ""
                let lower = round.lowercased()
                let roundNum = lower.components(separatedBy: CharacterSet.decimalDigits.inverted)
                    .compactMap { Int($0) }.last ?? 0
                var isP = playoffRounds?.contains(round) ?? false
                if !isP { isP = playoffKw.contains(where: { lower.contains($0) }) }
                if !isP, maxMd > 0, roundNum > 0 { isP = roundNum > maxMd }
                if isP { relegationPool.append(m) }
            }
        }
        // Stilles Update: Relegations-Daten nach Phase 4 einarbeiten (falls vorhanden)
        let updatedPool = relegationPool.filter { ["NS", "TBD"].contains($0.fixture.status.short) }
        if updatedPool.count != (tipsPreloaded[9999]?.count ?? 0) {
            tipsPreloaded[9999] = updatedPool
            await loadOpenTips(communities: communities, preloaded: tipsPreloaded)
            persistSnapshot()
        }
    }

    func removeTip(_ tip: OpenTipItem) {
        removeOpenTip(fixtureId: tip.match.fixture.id, communityId: tip.community.id ?? "")
    }

    private func removeOpenTip(fixtureId: Int, communityId: String) {
        let before = allOpenTips.count
        allOpenTips.removeAll { $0.match.fixture.id == fixtureId && $0.community.id == communityId }
        openTips.removeAll { $0.match.fixture.id == fixtureId && $0.community.id == communityId }
        guard allOpenTips.count != before else { return }
        openTips = Array(allOpenTips.prefix(2))
        persistSnapshot()
    }

    private func loadOpenTips(communities: [CommunityModel], preloaded: [Int: [MatchData]]) async {
        isLoadingTips = true
        defer { isLoadingTips = false }

        var communityBets: [String: Set<Int>] = [:]
        await withTaskGroup(of: (String, Set<Int>).self) { group in
            for community in communities {
                guard let cid = community.id else { continue }
                group.addTask { (cid, await self.betManager.loadBets(communityId: cid)) }
            }
            for await (cid, bets) in group { communityBets[cid] = bets }
        }

        let playoffKw = ["relegation", "playoff", "play-off", "barrage", "qualifying",
                         "promotion", "qualification", "playout", "maintien"]

        let relegationIds = Set((preloaded[9999] ?? []).map { $0.fixture.id })

        var rounds: [Int: String] = [:]
        let now = Date()
        for (leagueID, matches) in preloaded where leagueID != 9999 {
            let next = matches
                .filter { ["NS", "TBD"].contains($0.fixture.status.short) }
                .compactMap { m -> (Date, String)? in
                    guard let k = Self.iso.date(from: m.fixture.date), k > now else { return nil }
                    return (k, m.league.round ?? "")
                }
                .min { $0.0 < $1.0 }
            if let next { rounds[leagueID] = next.1 }
        }
        currentRoundByLeague = rounds

        var tips: [OpenTipItem] = []
        var seen = Set<String>()
        for community in communities {
            guard let cid = community.id else { continue }
            let tipped = communityBets[cid] ?? []
            let hasRelegation = community.activeLeagues.contains("Relegation")
            for leagueName in community.activeLeagues {
                let leagueID = LeagueMapper.getID(for: leagueName)
                guard let matches = preloaded[leagueID] else { continue }
                for match in matches where !tipped.contains(match.fixture.id) {
                    if isStaleUpcoming(match) { continue }   // vergangene „NS"-Reste nicht als offenen Tipp zeigen
                    guard community.includes(match, leagueName: leagueName) else { continue }   // Teamfilter
                    let key = "\(match.fixture.id)_\(cid)"
                    guard seen.insert(key).inserted else { continue }
                    var displayName = leagueName
                    if leagueID != 9999 && LeagueMapper.hasRelegationPlayoff(leagueID: leagueID) {
                        let round = match.league.round ?? ""
                        let lower = round.lowercased()
                        // Check 1: Match ist im Relegations-Pool (zuverlässigste Methode)
                        var isPlayoff = relegationIds.contains(match.fixture.id)
                        // Check 2: Keyword-basiert
                        if !isPlayoff { isPlayoff = lower.isEmpty || playoffKw.contains(where: { lower.contains($0) }) }
                        // Check 3: RoundNum > maxMatchday
                        if !isPlayoff {
                            let maxMd = LeagueMapper.getMaxMatchday(for: leagueName)
                            if maxMd > 0 {
                                let roundNum = round.components(separatedBy: CharacterSet.decimalDigits.inverted)
                                    .compactMap { Int($0) }.last ?? 0
                                if roundNum > maxMd { isPlayoff = true }
                            }
                        }
                        if isPlayoff {
                            if hasRelegation {
                                displayName = "Relegation"
                            } else {
                                continue
                            }
                        }
                    }
                    tips.append(OpenTipItem(id: key, match: match, community: community, leagueName: displayName))
                }
            }
        }

        tips.sort {
            (Self.iso.date(from: $0.match.fixture.date) ?? .distantFuture) <
            (Self.iso.date(from: $1.match.fixture.date) ?? .distantFuture)
        }
        allOpenTips = tips
        openTips = Array(tips.prefix(2))
    }

    private func loadPredictions() async {
        var ids = Set(openTips.map { $0.match.fixture.id })
        for m in topMatches where ["NS", "TBD"].contains(m.fixture.status.short) {
            ids.insert(m.fixture.id)
        }
        // Parallel laden — das globale RequestGate deckelt die Gesamtlast, daher entfällt der Grund
        // für das frühere sequenzielle Laden (Rate-Limit). ~7 Calls laufen jetzt gebündelt statt
        // nacheinander.
        let fetched = await withTaskGroup(of: (Int, MatchWinnerOdds?).self) { group -> [Int: MatchWinnerOdds] in
            for id in ids { group.addTask { (id, await self.api.fetchOdds(for: id)) } }
            var acc: [Int: MatchWinnerOdds] = [:]
            for await (id, o) in group { if let o { acc[id] = o } }
            return acc
        }
        var result = odds  // bestehende Odds behalten
        for (id, o) in fetched { result[id] = o }
        odds = result
        persistSnapshot()  // Snapshot mit frischen Quoten aktualisieren (nächster Kaltstart zeigt sie sofort)
    }

    // Alle aktuell laufenden Spiele aus den geladenen Wettbewerben (dedupliziert) für den Live-Reiter.
    private func loadLiveMatches(preloaded: [Int: [MatchData]]) {
        let live: Set<String> = ["1H", "2H", "HT", "ET", "P", "LIVE", "BT", "SUSP", "INT"]
        var seen = Set<Int>()
        var result: [MatchData] = []
        for matches in preloaded.values {
            for m in matches where live.contains(m.fixture.status.short) {
                if seen.insert(m.fixture.id).inserted { result.append(m) }
            }
        }
        liveMatches = result.sortedLiveFirst()
    }

    private func loadTopMatches(preloaded: [Int: [MatchData]], activeLeagueIds: [Int]) async {
        isLoadingTop = true
        defer { isLoadingTop = false }
        let settings = UserSettings.shared
        topMatches = await api.fetchSmartTopMatches(
            favoriteTeamIds: settings.favoriteTeamIds,
            favoriteLeagueIds: settings.favoriteLeagueIds,
            activeLeagueIds: activeLeagueIds,
            preloaded: preloaded
        )
    }
}

struct StartseiteView: View {
    @StateObject private var viewModel = StartseiteViewModel()
    @EnvironmentObject var communityManager: CommunityManager
    @EnvironmentObject var lm: LanguageManager
    @EnvironmentObject var authManager: AuthManager

    @State private var showBettingPopup = false
    @State private var selectedTip: OpenTipItem?
    @State private var showProfileSheet = false
    @State private var showCompetitions = false
    @State private var showCommunityMenu = false
    @State private var liveMatchForInfo: MatchData?
    @State private var showAllOpenTips = false
    @State private var lastRefreshAt: Date = .distantPast
    @StateObject private var globalVM = GlobalCommunityViewModel()
    @State private var showGlobalCommunity = false

    private func reload() async {
        // Erst laden, wenn der Community-Listener geantwortet hat. Sonst läuft ein Durchgang mit
        // leerer Community-Liste, leert die gespeicherten offenen Tipps und überschreibt den Snapshot.
        guard communityManager.didLoadCommunities else { return }
        await viewModel.loadData(communities: communityManager.communities,
                                 extraLeagueNames: globalVM.selectedLeagues)
    }

    private func refreshIfStale() {
        guard Date().timeIntervalSince(lastRefreshAt) > 30 else { return }
        lastRefreshAt = .now
        Task { await reload() }
    }

    private var hasCommunities: Bool { !communityManager.communities.isEmpty }
    private var isGlobalOnly: Bool { !hasCommunities && !globalVM.selectedLeagues.isEmpty }

    private var greetingName: String {
        if let name = authManager.displayName, !name.isEmpty { return ", \(name)" }
        return ""
    }

    var body: some View {
        ZStack {
            Color.oneKickBlack.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {

                    OneKickHeader(onProfile: { showProfileSheet = true },
                                  onCompetitions: { showCompetitions = true })

                    Text(authManager.isFirstLogin
                         ? "Willkommen bei OneKick\(greetingName)!"
                         : "Willkommen zurück\(greetingName)!")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal)
                        .padding(.top, -8)

                    if isGlobalOnly {
                        GlobalCommunityTipCard(leagueCount: globalVM.selectedLeagues.count,
                                               openTipsCount: globalVM.totalOpenTips,
                                               onTap: { showGlobalCommunity = true })
                    }

                    if hasCommunities || isGlobalOnly {
                      if hasCommunities {
                        sectionHeader(lm.t("home.openTips"))

                        if viewModel.isLoadingTips && viewModel.openTips.isEmpty {
                            loadingRow()
                        } else if viewModel.openTips.isEmpty {
                            emptyState(icon: "checkmark.circle.fill",
                                       text: "Du hast alle Spiele für den aktuellen Spieltag getippt.")
                        } else {
                            VStack(spacing: 12) {
                                ForEach(viewModel.openTips) { tip in
                                    OpenGameCard(
                                        tip: tip,
                                        odds: viewModel.odds[tip.match.fixture.id],
                                        onTap: {
                                            HapticManager.instance.impact(style: .light)
                                            selectedTip = tip
                                            showBettingPopup = true
                                        },
                                        onInfo: { liveMatchForInfo = tip.match }
                                    )
                                }
                            }
                            .padding(.horizontal)
                        }

                        Button(action: {
                            HapticManager.instance.impact(style: .light)
                            showAllOpenTips = true
                        }) {
                            HStack(spacing: 6) {
                                Text(lm.t("home.allOpenTips"))
                                    .font(.system(size: 14, weight: .bold))
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 12, weight: .bold))
                            }
                            .foregroundColor(.oneKickNeon)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.oneKickDarkGray)
                            .cornerRadius(12)
                        }
                        .padding(.horizontal)
                      }

                        sectionHeader(lm.t("home.topMatches"))

                        if viewModel.isLoadingTop && viewModel.topMatches.isEmpty {
                            loadingRow()
                        } else if viewModel.topMatches.isEmpty {
                            emptyState(icon: "sportscourt", text: "Keine Top-Spiele verfügbar.")
                        } else {
                            VStack(spacing: 12) {
                                ForEach(viewModel.topMatches, id: \.fixture.id) { match in
                                    let isFuture = ["NS", "TBD"].contains(match.fixture.status.short)
                                    ApiMatchRow(
                                        match: match,
                                        showLeague: true,
                                        odds: isFuture ? viewModel.odds[match.fixture.id] : nil,
                                        onLiveInfo: { liveMatchForInfo = match },
                                        infoOnly: true
                                    )
                                    .padding(.horizontal)
                                }
                            }
                        }
                    } else {
                        VStack(spacing: 20) {
                            Spacer(minLength: 40)
                            Image(systemName: "person.3.sequence.fill")
                                .font(.system(size: 70))
                                .foregroundColor(.oneKickNeon)
                            Text(lm.t("home.joinLeague"))
                                .font(.subheadline)
                                .foregroundColor(.gray)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 40)
                            Button(action: {
                                HapticManager.instance.impact(style: .medium)
                                showCommunityMenu = true
                            }) {
                                Text(lm.t("action.start"))
                                    .font(.headline).bold().foregroundColor(.black)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(Color.oneKickNeon)
                                    .cornerRadius(14)
                            }
                            .padding(.horizontal, 40)
                            Spacer(minLength: 40)
                        }
                        .frame(maxWidth: .infinity)
                    }

                    Spacer(minLength: 50)
                }
            }

            if showBettingPopup, let tip = selectedTip {
                BettingPopupView(
                    isPresented: $showBettingPopup,
                    match: tip.match,
                    communityId: tip.community.id ?? "",
                    odds: viewModel.odds[tip.match.fixture.id],
                    onSaved: {
                        viewModel.removeTip(tip)
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            await reload()
                        }
                    }
                )
                .zIndex(2)
            }
        }
        .fullScreenCover(isPresented: $showCompetitions) {
            CompetitionsHubView().environmentObject(communityManager)
        }
        .sheet(isPresented: $showProfileSheet) {
            ProfileView()
        }
        .sheet(isPresented: $showGlobalCommunity, onDismiss: {
            Task { await globalVM.load() }
        }) {
            GlobalCommunityTippenDetailView(vm: globalVM)
                .environmentObject(communityManager)
        }
        .onReceive(NotificationCenter.default.publisher(for: .globalLeaguesChanged)) { _ in
            Task { await globalVM.load() }
        }
        .onChange(of: globalVM.selectedLeagues) { _, _ in
            guard !hasCommunities else { return }
            Task { await reload() }
        }
        .sheet(isPresented: $showCommunityMenu) {
            CommunityStartMenu()
                .environmentObject(communityManager)
        }
        .sheet(item: $liveMatchForInfo) { match in
            LiveMatchView(match: match)
        }
        .sheet(isPresented: $showAllOpenTips) {
            AllOpenTipsView(viewModel: viewModel, onTipSaved: {
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    await reload()
                }
            })
        }
        .task {
            Task { await globalVM.load() }
            await reload()
        }
        .onChange(of: communityManager.communities) { _, _ in
            Task { await reload() }
        }
        .onChange(of: communityManager.didLoadCommunities) { _, _ in
            Task { await reload() }
        }
        .onAppear { refreshIfStale() }
        .onChange(of: communityManager.appBecameActive) { _, _ in
            Task { await reload() }
        }
        .onChange(of: communityManager.tabRefreshTick) { _, _ in
            refreshIfStale()
        }
    }

    @ViewBuilder private func sectionHeader(_ title: String) -> some View {
        Text(title).font(.headline).bold().foregroundColor(.white).padding(.horizontal)
    }

    @ViewBuilder private func loadingRow() -> some View {
        ProgressView().tint(.oneKickNeon).frame(maxWidth: .infinity).padding(.vertical, 20)
    }

    @ViewBuilder private func emptyState(icon: String, text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 30)).foregroundColor(.gray)
            Text(text).font(.caption).foregroundColor(.gray).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 20).padding(.horizontal)
    }
}
