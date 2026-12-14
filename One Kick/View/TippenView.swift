//
//  TippenView.swift
//  One Kick
//

import SwiftUI
import Combine
import FirebaseFirestore
import FirebaseAuth

// MARK: - ViewModel

struct CommunityRank {
    let rank: Int
    let total: Int
    let points: Int
}

@MainActor
class TippenViewModel: ObservableObject {
    @Published var openTipsPerCommunity: [String: Int] = [:]
    @Published var liveCommunitiesIds: Set<String> = []
    @Published var rankPerCommunity: [String: CommunityRank] = [:]
    @Published var isLoadingRanks = false

    private let api = APIFootballService()
    private let betManager = BetManager()
    private let liveStatuses: Set<String> = ["1H", "2H", "HT", "ET", "P", "LIVE"]

    // Rang-Cache: Ergebnisse 10 Minuten wiederverwenden, um teure API-Calls zu vermeiden
    private var rankCache: [String: (rank: CommunityRank, date: Date)] = [:]
    private let rankCacheTTL: TimeInterval = 10 * 60

    init() {
        // Letzten bekannten Stand sofort anzeigen – Update kommt im Hintergrund
        if let data = UserDefaults.standard.data(forKey: "openTipsCache"),
           let cached = try? JSONDecoder().decode([String: Int].self, from: data) {
            openTipsPerCommunity = cached
        }
    }

    // MARK: - Offene Tipps (nutzt roundCache → schnell, kein API-Limit-Problem)

    private var isLoadingOpenTips = false

    func loadOpenTips(communities: [CommunityModel]) async {
        guard !communities.isEmpty, !isLoadingOpenTips else { return }
        isLoadingOpenTips = true
        defer { isLoadingOpenTips = false }

        // Bets laden
        var betsPerCommunity: [String: Set<Int>] = [:]
        await withTaskGroup(of: (String, Set<Int>).self) { group in
            for community in communities {
                guard let cid = community.id else { continue }
                group.addTask { (cid, await self.betManager.loadBets(communityId: cid)) }
            }
            for await (cid, ids) in group { betsPerCommunity[cid] = ids }
        }

        // Bonus-Antworten des eingeloggten Users laden (parallel, schnelle Firestore-Reads)
        let bonusManager = BonusBetManager()
        var bonusAnswersPerCommunity: [String: [String: String]] = [:]
        if let myId = Auth.auth().currentUser?.uid {
            await withTaskGroup(of: (String, [String: String]).self) { group in
                for community in communities {
                    guard let cid = community.id else { continue }
                    group.addTask { (cid, await bonusManager.loadBonusAnswers(communityId: cid, userId: myId)) }
                }
                for await (cid, answers) in group { bonusAnswersPerCommunity[cid] = answers }
            }
        }

        let now = Date()
        let isoFmt = ISO8601DateFormatter()

        // Ligen gedrosselt parallel laden (max 4 gleichzeitig, wie StartseiteView Phase 2).
        // In-Flight-Dedup in fetchCurrentAndUpcomingMatches sorgt weiterhin dafür, dass bereits
        // laufende StartseiteView-Tasks gejoined werden (zero extra API-Calls); das Fenster von 4
        // hält das Rate-Limit ein, beschleunigt aber das Direkt-Öffnen des Tippen-Tabs deutlich.
        var leagueMatchCache: [Int: [MatchData]] = [:]
        var allLeagueIds = Set<Int>()
        for community in communities {
            for leagueName in community.activeLeagues {
                allLeagueIds.insert(LeagueMapper.getID(for: leagueName))
            }
        }
        let idsToLoad = allLeagueIds.filter { $0 != 9999 }
        await withTaskGroup(of: (Int, [MatchData]).self) { group in
            var iterator = idsToLoad.makeIterator()
            for _ in 0..<min(8, idsToLoad.count) {
                if let lid = iterator.next() {
                    group.addTask { (lid, await self.api.fetchCurrentAndUpcomingMatches(for: lid)) }
                }
            }
            for await (lid, matches) in group {
                leagueMatchCache[lid] = matches
                if let next = iterator.next() {
                    group.addTask { (next, await self.api.fetchCurrentAndUpcomingMatches(for: next)) }
                }
            }
        }

        typealias LResult = (cid: String, open: Int, live: Bool)
        var results: [LResult] = []
        for community in communities {
            guard let cid = community.id, let betIds = betsPerCommunity[cid] else { continue }
            var totalOpen = 0
            var isLive    = false
            for leagueName in community.activeLeagues {
                let lid        = LeagueMapper.getID(for: leagueName)
                let allMatches = leagueMatchCache[lid] ?? []
                let maxMd      = LeagueMapper.getMaxMatchday(for: leagueName)

                // Nur offene Matches des aktuellen Spieltags zählen. Veraltete NS-Fixtures (Status NS,
                // aber Anpfiff > 3h her — alte Saison / nicht aktualisiert) rausfiltern; sonst zählen sie
                // fälschlich als „offen" mit und lassen die Zahl springen (140→201).
                let staleCutoff = now.addingTimeInterval(-3 * 3600)
                let upcoming = allMatches.filter { m in
                    guard ["NS", "TBD"].contains(m.fixture.status.short),
                          community.includes(m, leagueName: leagueName) else { return false }
                    if let ko = isoFmt.date(from: m.fixture.date), ko < staleCutoff { return false }
                    return true
                }
                // Ersten (nicht-veralteten) NS/TBD-Match nehmen → dessen Runde = aktueller Spieltag.
                let currentRound = upcoming.first?.league.round
                let forCount: [MatchData]
                if let round = currentRound {
                    let filtered = upcoming.filter { $0.league.round == round }
                    // Fallback: wenn gefiltertes Ergebnis leer (z.B. Liga zwischen Runden),
                    // alle verfügbaren NS/TBD-Matches zählen
                    forCount = filtered.isEmpty ? upcoming : filtered
                } else {
                    forCount = upcoming
                }
                let matches = allMatches  // für Live-Prüfung + Bonus-Lock weiterhin alle verwenden
                totalOpen += forCount.filter { !betIds.contains($0.fixture.id) }.count
                if !isLive {
                    isLive = matches.contains { match in
                        let st = match.fixture.status.short
                        if liveStatuses.contains(st) { return true }
                        // „Gerade angepfiffen, Status noch NS" (Datenlag): NUR NS/TBD mit Anpfiff in den
                        // letzten 15 min — deckt nur die echte API-Verzögerung direkt nach Anpfiff ab.
                        // (Früher 120 min → ein seit Stunden fälschlich auf NS stehendes Spiel markierte
                        // die Community fälschlich als live.)
                        if ["NS", "TBD"].contains(st), let kickoff = isoFmt.date(from: match.fixture.date) {
                            let min = now.timeIntervalSince(kickoff) / 60
                            return min > 0 && min < 15
                        }
                        return false
                    }
                }
                // Offene Bonus-Tipps: DIESELBE Quelle wie die Bonus-Sperre (bonusLockedCached) →
                // Übersichts-Summe stimmt mit dem Detail überein, kein Phantom-„offen".
                if !(await api.bonusLockedCached(leagueID: lid, maxMatchday: maxMd)) {
                    let activeCats = community.activeBonusCats(for: leagueName)
                    let cats = bonusCategoriesForLeague(leagueName, activeCategorySet: activeCats)
                    let answers = bonusAnswersPerCommunity[cid] ?? [:]
                    totalOpen += cats.filter { (answers["\(leagueName)|\($0)"] ?? "").isEmpty }.count
                }
            }
            results.append((cid: cid, open: totalOpen, live: isLive))
        }

        var totalOpen: [String: Int] = [:]
        var liveIds   = Set<String>()
        for r in results {
            totalOpen[r.cid, default: 0] += r.open
            if r.live { liveIds.insert(r.cid) }
        }
        for (cid, total) in totalOpen { openTipsPerCommunity[cid] = total }
        for community in communities {
            guard let cid = community.id else { continue }
            if liveIds.contains(cid) { liveCommunitiesIds.insert(cid) } else { liveCommunitiesIds.remove(cid) }
        }
        if let data = try? JSONEncoder().encode(openTipsPerCommunity) {
            UserDefaults.standard.set(data, forKey: "openTipsCache")
        }

        // Erinnerungen planen — nur wenn Nutzer mindestens eine Zeit ausgewählt hat
        let selectedMinutes = ReminderInterval.load()
        if !selectedMinutes.isEmpty {
            var untippedMap: [Int: (match: MatchData, communityIds: [String])] = [:]
            for community in communities {
                guard let cid = community.id, let betIds = betsPerCommunity[cid] else { continue }
                for leagueName in community.activeLeagues {
                    let lid = LeagueMapper.getID(for: leagueName)
                    for match in leagueMatchCache[lid] ?? []
                    where ["NS", "TBD"].contains(match.fixture.status.short)
                       && !betIds.contains(match.fixture.id)
                       && community.includes(match, leagueName: leagueName) {
                        if var existing = untippedMap[match.fixture.id] {
                            existing.communityIds.append(cid)
                            untippedMap[match.fixture.id] = existing
                        } else {
                            untippedMap[match.fixture.id] = (match, [cid])
                        }
                    }
                }
            }
            let nameById = Dictionary(communities.compactMap { c in c.id.map { ($0, c.name) } }, uniquingKeysWith: { a, _ in a })
            let entries = untippedMap.values.map {
                UntippedMatchEntry(match: $0.match, communityIds: $0.communityIds,
                                   communityNames: $0.communityIds.map { nameById[$0] ?? "" })
            }
            NotificationManager.shared.scheduleReminders(
                untippedMatches: entries, selectedMinutes: selectedMinutes
            )
        }
    }

    func invalidateRank(for communityId: String) {
        rankCache.removeValue(forKey: communityId)
    }

    /// Sofortiges lokales Update nach Tipp-Abgabe — kein API-Call nötig
    func decrementOpenTip(communityId: String) {
        let current = openTipsPerCommunity[communityId] ?? 0
        openTipsPerCommunity[communityId] = max(0, current - 1)
        if let data = try? JSONEncoder().encode(openTipsPerCommunity) {
            UserDefaults.standard.set(data, forKey: "openTipsCache")
        }
    }

    // MARK: - Rang (gecacht, läuft im Hintergrund)

    func loadRanks(communities: [CommunityModel], forceRefresh: Bool = false) async {
        isLoadingRanks = true
        defer { isLoadingRanks = false }

        // Sequenziell: verhindert parallele API-Calls über alle Communities × alle Ligen
        for community in communities {
            guard let cid = community.id else { continue }
            if !forceRefresh,
               let cached = rankCache[cid],
               Date().timeIntervalSince(cached.date) < rankCacheTTL {
                rankPerCommunity[cid] = cached.rank
                continue
            }
            if let rank = await calculateRank(for: community) {
                rankPerCommunity[cid] = rank
                rankCache[cid] = (rank, Date())
            }
        }
    }

    /// „Meine Platzierung": liest die vollständige Gesamt-Berechnung aus dem `LeaderboardCache`
    /// (zentral beim App-Start via `LeaderboardWarmer` gefüllt) — inkl. **Bonus** (`totalPoints`). Fehlt der
    /// Cache noch, wird er per `.leaderboardUpdated` nachgereicht (loadRanks läuft dann erneut).
    private func calculateRank(for community: CommunityModel) async -> CommunityRank? {
        guard let myId = Auth.auth().currentUser?.uid,
              let cid  = community.id else { return nil }

        if let rankings = LeaderboardCache.shared.get(for: cid, staleOkay: true) {
            return rank(from: rankings, myId: myId)
        }
        return nil
    }

    /// Platzierung aus dem Leaderboard — inkl. Bonus (`totalPoints` = Match- + Bonus-Punkte).
    private func rank(from rankings: [UserPointsEntry], myId: String) -> CommunityRank {
        let myPoints = rankings.first(where: { $0.id == myId })?.totalPoints ?? 0
        let r = rankings.filter { $0.totalPoints > myPoints }.count + 1
        return CommunityRank(rank: r, total: max(rankings.count, 1), points: myPoints)
    }

}

// MARK: - Main View

struct TippenView: View {
    @EnvironmentObject var manager: CommunityManager
    @EnvironmentObject var lm: LanguageManager
    @StateObject private var vm = TippenViewModel()
    @StateObject private var globalVM = GlobalCommunityViewModel()
    @State private var showProfileSheet = false
    @State private var showJoinSheet = false
    @State private var showCommunityMenu = false
    @State private var selectedLeague: CommunityModel?
    @State private var showGlobalCommunityDetail = false
    @State private var lastRefreshAt: Date = .distantPast

    private func refreshOpenTips() {
        // Offene Tipps sofort aktualisieren wenn > 10 Sek seit letztem Refresh
        guard Date().timeIntervalSince(lastRefreshAt) > 10 else { return }
        lastRefreshAt = .now
        Task { await vm.loadOpenTips(communities: manager.communities) }
    }

    private func refreshAll() {
        lastRefreshAt = .now
        Task {
            await vm.loadOpenTips(communities: manager.communities)
            Task { await vm.loadRanks(communities: manager.communities) }
        }
    }

    private func handleTipSaved(_ notification: Notification) {
        if let cid = notification.userInfo?["communityId"] as? String {
            vm.decrementOpenTip(communityId: cid)
        }
        lastRefreshAt = .distantPast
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

                    if manager.communities.isEmpty && globalVM.selectedLeagues.isEmpty {
                        EmptyStateView(
                            onJoin: { showJoinSheet = true },
                            onStart: { showCommunityMenu = true }
                        )
                    } else {
                        CommunitySelectionView(
                            communities: manager.communities,
                            openTipsPerCommunity: vm.openTipsPerCommunity,
                            liveCommunitiesIds: vm.liveCommunitiesIds,
                            rankPerCommunity: vm.rankPerCommunity,
                            isLoadingRanks: vm.isLoadingRanks,
                            onJoin: { showJoinSheet = true },
                            onSelect: { self.selectedLeague = $0 },
                            globalLeagueCount: globalVM.selectedLeagues.count,
                            globalOpenTipsCount: globalVM.totalOpenTips,
                            onGlobalCommunity: { showGlobalCommunityDetail = true }
                        )
                    }
                }
            }
            .navigationDestination(item: $selectedLeague) { community in
                CommunityLeaguesView(community: community)
            }
            .sheet(isPresented: $showProfileSheet) {
                ProfileView()
            }
            .sheet(isPresented: $showJoinSheet) {
                JoinCommunitySheet().environmentObject(manager).environmentObject(lm)
            }
            .sheet(isPresented: $showCommunityMenu) {
                CommunityStartMenu().environmentObject(manager)
            }
            .sheet(isPresented: $showGlobalCommunityDetail) {
                GlobalCommunityTippenDetailView(vm: globalVM)
                    .environmentObject(manager)
            }
            .task {
                await vm.loadOpenTips(communities: manager.communities)
                Task { await vm.loadRanks(communities: manager.communities) }
                Task { await CommunityRankStore.shared.refresh(manager.communities) }
                await globalVM.load()
            }
            .onAppear { refreshOpenTips() }
            .onChange(of: manager.communities) { _, communities in
                // Communities werden async geladen – sobald sie bereit sind sofort laden
                guard !communities.isEmpty else { return }
                lastRefreshAt = .distantPast
                Task {
                    await vm.loadOpenTips(communities: communities)
                    Task { await vm.loadRanks(communities: communities) }
                }
            }
            .onChange(of: manager.appBecameActive) { _, _ in refreshAll() }
            .onReceive(NotificationCenter.default.publisher(for: .tipSaved)) { handleTipSaved($0) }
            .onReceive(NotificationCenter.default.publisher(for: .globalLeaguesChanged)) { _ in
                Task { await globalVM.load() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .leaderboardUpdated)) { notification in
                guard let cid = notification.userInfo?["communityId"] as? String else { return }
                vm.invalidateRank(for: cid)
                Task { await vm.loadRanks(communities: manager.communities, forceRefresh: false) }
            }
            .task(id: "live-rank-refresh") {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    guard !Task.isCancelled else { break }
                    guard !vm.liveCommunitiesIds.isEmpty else { continue }
                    await vm.loadRanks(communities: manager.communities, forceRefresh: true)
                }
            }
        }
    }
}

// MARK: - Notification Name

extension Notification.Name {
    static let tipSaved         = Notification.Name("tipSaved")
    static let openTippenTab    = Notification.Name("openTippenTab")
    static let leaderboardUpdated = Notification.Name("leaderboardUpdated")
    static let globalLeaguesChanged = Notification.Name("globalLeaguesChanged")
}

// MARK: - Globale Community (Karte für Tippen-Tab und Startseite)

struct GlobalCommunityTipCard: View {
    @EnvironmentObject var lm: LanguageManager
    let leagueCount: Int
    let openTipsCount: Int
    let onTap: () -> Void

    var body: some View {
        Button(action: {
            HapticManager.instance.impact(style: .light)
            onTap()
        }) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(Color.oneKickNeon.opacity(0.15)).frame(width: 44, height: 44)
                    Image(systemName: "globe.europe.africa.fill")
                        .foregroundColor(.oneKickNeon).font(.system(size: 18))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(lm.t("community.global"))
                        .font(.headline).foregroundColor(.white)
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Text("\(leagueCount) \(leagueCount == 1 ? lm.t("tippen.competition") : lm.t("tippen.competitions"))")
                        .font(.caption).foregroundColor(.gray)
                }
                Spacer()
                if openTipsCount > 0 {
                    OpenTipsBadge(count: openTipsCount)
                }
                Image(systemName: "chevron.right").foregroundColor(.gray)
            }
            .padding()
        }
        .frame(maxWidth: .infinity)
        .background(Color.oneKickDarkGray)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.oneKickNeon.opacity(0.25), lineWidth: 1))
        .padding(.horizontal)
    }
}

// MARK: - Community-Auswahl

struct CommunitySelectionView: View {
    @EnvironmentObject var lm: LanguageManager
    let communities: [CommunityModel]
    let openTipsPerCommunity: [String: Int]
    let liveCommunitiesIds: Set<String>
    let rankPerCommunity: [String: CommunityRank]
    let isLoadingRanks: Bool
    let onJoin: () -> Void
    let onSelect: (CommunityModel) -> Void
    var globalLeagueCount: Int = 0
    var globalOpenTipsCount: Int = 0
    var onGlobalCommunity: () -> Void = {}

    @State private var settingsCommunity: CommunityModel?
    @EnvironmentObject var communityManager: CommunityManager
    @ObservedObject private var rankStore = CommunityRankStore.shared
    /// Gleiche Sortierung wie im Community-Tab (dort umgestellt → hier automatisch mit).
    @AppStorage("communitySort") private var sortMode = CommunitySortMode.rank.rawValue

    private var sortedCommunities: [CommunityModel] {
        let ranks = rankStore.ranks.merging(rankPerCommunity) { _, shown in shown }
        return CommunitySort.sorted(communities, by: CommunitySortMode(rawValue: sortMode) ?? .rank, ranks: ranks)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 15) {
                ForEach(sortedCommunities) { community in
                    HStack(spacing: 0) {
                        Button(action: {
                            HapticManager.instance.impact(style: .light)
                            onSelect(community)
                        }) {
                            HStack {
                                AvatarView(displayName: community.name,
                                           photoBase64: community.photoBase64,
                                           size: 40)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(community.name)
                                        .font(.headline)
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.5)
                                    Text("\(community.members) \(lm.t("community.tipper"))")
                                        .font(.caption)
                                        .foregroundColor(.gray)
                                }

                                Spacer()

                                if let cid = community.id {
                                    if liveCommunitiesIds.contains(cid) {
                                        LiveBadge()
                                    }
                                    if let open = openTipsPerCommunity[cid], open > 0 {
                                        OpenTipsBadge(count: open)
                                    }
                                }

                                Image(systemName: "chevron.right")
                                    .foregroundColor(.gray)
                            }
                            .padding()
                        }
                        .frame(maxWidth: .infinity)

                        Divider()
                            .background(Color.white.opacity(0.08))
                            .padding(.vertical, 10)

                        Button(action: {
                            HapticManager.instance.impact(style: .light)
                            settingsCommunity = community
                        }) {
                            Image(systemName: "gearshape.fill")
                                .font(.system(size: 16))
                                .foregroundColor(.gray)
                                .padding(.horizontal, 16)
                                .frame(maxHeight: .infinity)
                        }
                    }
                    .background(Color.oneKickDarkGray)
                    .cornerRadius(12)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.white.opacity(0.05), lineWidth: 1)
                    )
                }
            }
            .padding(.horizontal)

            if globalLeagueCount > 0 {
                GlobalCommunityTipCard(leagueCount: globalLeagueCount,
                                       openTipsCount: globalOpenTipsCount,
                                       onTap: onGlobalCommunity)
            }

                // --- RANGLISTEN-ABSCHNITT ---
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(lm.t("community.myRankings"))
                            .font(.headline).bold().foregroundColor(.white)
                        if isLoadingRanks {
                            ProgressView().tint(.oneKickNeon).scaleEffect(0.7)
                        }
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(sortedCommunities.enumerated()), id: \.element.id) { idx, community in
                            if let cid = community.id {
                                let r = rankPerCommunity[cid] ?? rankStore.ranks[cid]
                                HStack(spacing: 12) {
                                    ZStack {
                                        Circle()
                                            .fill((r != nil ? rankColor(r!.rank) : Color.gray).opacity(0.15))
                                            .frame(width: 36, height: 36)
                                        if let r = r {
                                            Text(rankLabel(r.rank))
                                                .font(.system(size: 16))
                                        } else {
                                            Text("—")
                                                .font(.system(size: 16, weight: .bold))
                                                .foregroundColor(.gray)
                                        }
                                    }

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(community.name)
                                            .font(.subheadline).bold()
                                            .foregroundColor(.white)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.5)
                                        if let r = r {
                                            Text("\(lm.t("general.rank")) \(r.rank) \(lm.t("general.of")) \(community.members)")
                                                .font(.caption).foregroundColor(.gray)
                                        } else {
                                            Text(isLoadingRanks ? lm.t("general.loading") : lm.t("general.notAvailable"))
                                                .font(.caption).foregroundColor(.gray)
                                        }
                                    }

                                    Spacer()

                                    if let r = r {
                                        Text("\(r.points) \(lm.t("general.points"))")
                                            .font(.subheadline).bold()
                                            .foregroundColor(.oneKickNeon)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)

                                if idx < sortedCommunities.count - 1 {
                                    Divider()
                                        .background(Color.white.opacity(0.06))
                                        .padding(.leading, 64)
                                }
                            }
                        }
                    }
                    .background(Color.oneKickDarkGray)
                    .cornerRadius(14)
                }
                .padding(.horizontal)
                .padding(.top, 8)

                Button(action: {
                    HapticManager.instance.impact(style: .light)
                    onJoin()
                }) {
                    HStack {
                        Image(systemName: "person.badge.plus")
                        Text(lm.t("community.joinCode"))
                            .font(.subheadline).bold()
                    }
                    .foregroundColor(.oneKickNeon)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.oneKickNeon.opacity(0.1))
                    .cornerRadius(12)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.oneKickNeon.opacity(0.3), lineWidth: 1)
                    )
                }
                .padding(.horizontal)
                .padding(.top, 4)
                .padding(.bottom, 16)
        }
        .sheet(item: $settingsCommunity) { community in
            CommunitySettingsView(community: community)
                .environmentObject(communityManager)
        }
    }

    private func rankLabel(_ rank: Int) -> String {
        switch rank {
        case 1: return "🥇"
        case 2: return "🥈"
        case 3: return "🥉"
        default: return "\(rank)."
        }
    }

    private func rankColor(_ rank: Int) -> Color {
        Color.rankColor(rank)
    }
}

// MARK: - Empty State

struct EmptyStateView: View {
    @EnvironmentObject var lm: LanguageManager
    let onJoin: () -> Void
    let onStart: () -> Void
    @State private var showGlobalSelection = false

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "sportscourt")
                .font(.system(size: 70))
                .foregroundColor(.gray)
            Text(lm.t("community.noLeague"))
                .font(.headline)
                .foregroundColor(.white)
            Text(lm.t("home.joinLeague"))
                .font(.caption)
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Button(action: {
                HapticManager.instance.impact(style: .medium)
                onStart()
            }) {
                Text(lm.t("action.start"))
                    .font(.subheadline).bold().foregroundColor(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.oneKickNeon)
                    .cornerRadius(12)
            }
            .padding(.horizontal, 40)
            Button(action: {
                HapticManager.instance.impact(style: .medium)
                onJoin()
            }) {
                HStack {
                    Image(systemName: "person.badge.plus")
                    Text(lm.t("community.joinCode"))
                        .font(.subheadline).bold()
                }
                .foregroundColor(.oneKickNeon)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(Color.oneKickNeon.opacity(0.1))
                .cornerRadius(12)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.oneKickNeon.opacity(0.4), lineWidth: 1))
            }
            Button(action: {
                HapticManager.instance.impact(style: .medium)
                showGlobalSelection = true
            }) {
                HStack {
                    Image(systemName: "globe.europe.africa.fill")
                    Text(lm.t("communityMenu.global.title"))
                        .font(.subheadline).bold()
                }
                .foregroundColor(.white)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(Color.oneKickDarkGray)
                .cornerRadius(12)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1), lineWidth: 1))
            }
            .sheet(isPresented: $showGlobalSelection) {
                GlobalCommunityLeagueSelectionView()
            }
            Spacer()
        }
    }
}

// MARK: - Beitreten per Code

struct JoinCommunitySheet: View {
    var prefillCode: String = ""

    @EnvironmentObject var manager: CommunityManager
    @EnvironmentObject var lm: LanguageManager
    @Environment(\.dismiss) var dismiss

    @State private var code = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var success = false

    init(prefillCode: String = "") {
        self.prefillCode = prefillCode
        _code = State(initialValue: prefillCode)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.oneKickBlack.ignoresSafeArea()

                VStack(spacing: 24) {
                    Spacer()

                    Image(systemName: "person.badge.plus")
                        .font(.system(size: 60))
                        .foregroundColor(.oneKickNeon)

                    Text(lm.t("community.joinCode"))
                        .font(.title2).bold()
                        .foregroundColor(.white)

                    Text(lm.t("community.enterCode"))
                        .font(.subheadline)
                        .foregroundColor(.gray)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)

                    TextField(lm.t("tippen.codePlaceholder"), text: $code)
                        .font(.title3.monospaced())
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .padding()
                        .background(Color.oneKickDarkGray)
                        .cornerRadius(12)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(success ? Color.green : Color.white.opacity(0.1), lineWidth: 1)
                        )
                        .padding(.horizontal, 32)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)

                    if let err = errorMessage {
                        Text(err)
                            .font(.caption)
                            .foregroundColor(.red)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }

                    Button(action: join) {
                        Group {
                            if isLoading {
                                ProgressView().tint(.black)
                            } else if success {
                                Label(lm.t("community.entered"), systemImage: "checkmark")
                                    .font(.headline).bold()
                            } else {
                                Text(lm.t("action.join"))
                                    .font(.headline).bold()
                            }
                        }
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(success ? Color.green : Color.oneKickNeon)
                        .cornerRadius(14)
                    }
                    .padding(.horizontal, 32)
                    .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty || isLoading || success)

                    Spacer()
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(lm.t("action.cancel")) { dismiss() }
                        .foregroundColor(.white)
                }
            }
        }
    }

    private func join() {
        errorMessage = nil
        isLoading = true
        Task {
            do {
                try await manager.joinCommunity(code: code)
                isLoading = false
                success = true
                HapticManager.instance.notification(type: .success)
                try? await Task.sleep(for: .seconds(1.5))
                dismiss()
            } catch {
                isLoading = false
                errorMessage = error.localizedDescription
                HapticManager.instance.notification(type: .error)
            }
        }
    }
}
