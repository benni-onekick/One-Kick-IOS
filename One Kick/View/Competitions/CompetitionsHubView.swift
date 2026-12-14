//
//  CompetitionsHubView.swift
//  One Kick
//
//  Bereich „Wettbewerbe" (Menü-Knopf auf der Startseite): pro Wettbewerb Spiele, Tabelle, Statistiken,
//  Elf des Spieltags und Historie – unabhängig von den eigenen Tipps, ähnlich wie bei Kicker.
//

import SwiftUI

/// Alle Wettbewerbe nach Bereichen (gleiche Auswahl wie beim Gründen einer Community).
let competitionCategories: [(titleKey: String, leagues: [String])] = [
    ("comp.cat.germany", ["1. Bundesliga", "2. Bundesliga", "3. Liga", "DFB-Pokal"]),
    ("comp.cat.clubs", ["Champions League", "Europa League", "Conference League"]),
    ("comp.cat.topLeagues", ["Premier League", "La Liga", "Serie A", "Ligue 1", "Eredivisie", "Liga Portugal",
                             "Super League", "Süper Lig", "Österreich Liga"]),
    // WM vorerst ausgeblendet (findet erst 2030 wieder statt).
    ("comp.cat.nations", ["Europameisterschaft", "Nations League", "WM Qualifikation", "EM Qualifikation"]),
    ("comp.cat.women", ["1. Frauen-Bundesliga", "Frauen Champions League", "Frauen WM", "Frauen EM"]),
    ("comp.cat.international", ["MLS", "Saudi Pro League"]),
    ("comp.cat.cups", ["FA Cup", "Copa del Rey", "Coppa Italia", "Coupe de France"]),
]

struct CompetitionsHubView: View {
    @EnvironmentObject var communityManager: CommunityManager
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var lm = LanguageManager.shared

    @AppStorage("competitionHubLeague") private var selected = "1. Bundesliga"
    @State private var tab: HubTab = .matches
    @State private var showAll = false

    enum HubTab: String, CaseIterable, Identifiable {
        case matches, table, stats, team, history
        var id: String { rawValue }
        var titleKey: String { "comp.tab.\(rawValue)" }
    }

    private var leagueId: Int { LeagueMapper.getID(for: selected) }
    private var hasMatchdays: Bool { LeagueMapper.getMaxMatchday(for: selected) > 0 }

    /// Feste Reihenfolge der Leiste oben (Bennis Wunsch); danach weitere Wettbewerbe aus deinen Communities.
    private static let fixedOrder = ["1. Bundesliga", "Premier League", "La Liga", "Serie A", "Ligue 1",
                                     "Champions League", "Europa League", "Conference League", "DFB-Pokal"]
    private static let hidden: Set<String> = ["Weltmeisterschaft"]

    private var quickLeagues: [String] {
        var out = Self.fixedOrder
        let mine = Set(communityManager.communities.flatMap(\.activeLeagues))
            .filter { LeagueMapper.getID(for: $0) != 9999 && !Self.hidden.contains($0) && !out.contains($0) }
        out += mine.sorted { LeagueMapper.sortOrder(for: $0) < LeagueMapper.sortOrder(for: $1) }
        if !out.contains(selected) { out.append(selected) }
        return out
    }

    private var tabs: [HubTab] { hasMatchdays ? HubTab.allCases : HubTab.allCases.filter { $0 != .team } }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                leagueBar
                tabBar
                Divider().background(Color.white.opacity(0.08))
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color.oneKickBlack.ignoresSafeArea())
            .navigationTitle(lm.t("comp.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(lm.t("action.close")) { dismiss() }.foregroundColor(.oneKickNeon)
                }
            }
            .onAppear { if Self.hidden.contains(selected) { selected = "1. Bundesliga" } }
            .sheet(isPresented: $showAll) {
                CompetitionPickerSheet(selected: $selected)
            }
            .onChange(of: selected) { _, _ in
                if !tabs.contains(tab) { tab = .matches }
            }
        }
    }

    private var leagueBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(quickLeagues, id: \.self) { name in
                        let isOn = name == selected
                        Button {
                            HapticManager.instance.impact(style: .light)
                            selected = name
                        } label: {
                            Text(name)
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(isOn ? .black : .white)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(Capsule().fill(isOn ? Color.oneKickNeon : Color.oneKickDarkGray))
                        }
                        .id(name)
                    }
                    Button {
                        HapticManager.instance.impact(style: .light)
                        showAll = true
                    } label: {
                        Label(lm.t("comp.all"), systemImage: "line.3.horizontal.decrease")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.oneKickNeon)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(Capsule().stroke(Color.oneKickNeon.opacity(0.6), lineWidth: 1))
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .onAppear { proxy.scrollTo(selected, anchor: .center) }
            .onChange(of: selected) { _, new in withAnimation { proxy.scrollTo(new, anchor: .center) } }
        }
    }

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 18) {
                ForEach(tabs) { t in
                    Button {
                        HapticManager.instance.impact(style: .light)
                        tab = t
                    } label: {
                        VStack(spacing: 6) {
                            Text(lm.t(t.titleKey))
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(tab == t ? .oneKickNeon : .gray)
                            Capsule().fill(tab == t ? Color.oneKickNeon : .clear).frame(height: 2)
                        }
                        .fixedSize()
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .matches:
            CompetitionMatchesView(leagueName: selected).id("m\(selected)")
        case .table:
            Group {
                if koLeagueNames.contains(selected) {
                    GroupStandingsSheet(leagueID: leagueId, leagueName: selected, embedded: true)
                } else {
                    StandingsSheet(leagueID: leagueId, leagueName: selected, embedded: true, showForm: true)
                }
            }
            .id("t\(selected)")
        case .stats:
            CompetitionStatsView(leagueId: leagueId).id("s\(selected)")
        case .team:
            TeamOfMatchdayView(leagueId: leagueId).id("e\(selected)")
        case .history:
            CompetitionHistoryView(leagueId: leagueId).id("h\(selected)")
        }
    }
}

// MARK: - Auswahl aller Wettbewerbe

struct CompetitionPickerSheet: View {
    @Binding var selected: String
    @Environment(\.dismiss) private var dismiss
    private let lm = LanguageManager.shared

    var body: some View {
        NavigationStack {
            List {
                ForEach(competitionCategories, id: \.titleKey) { cat in
                    Section(header: Text(lm.t(cat.titleKey)).font(.caption).bold().foregroundColor(.gray)) {
                        ForEach(cat.leagues, id: \.self) { name in
                            Button {
                                HapticManager.instance.impact(style: .light)
                                selected = name
                                dismiss()
                            } label: {
                                HStack {
                                    Text(name).foregroundColor(.white)
                                    Spacer()
                                    if name == selected {
                                        Image(systemName: "checkmark").foregroundColor(.oneKickNeon)
                                    }
                                }
                            }
                            .listRowBackground(Color.oneKickDarkGray)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.oneKickBlack.ignoresSafeArea())
            .navigationTitle(lm.t("comp.all"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(lm.t("action.close")) { dismiss() }.foregroundColor(.oneKickNeon)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Spiele

struct CompetitionMatchesView: View {
    let leagueName: String
    @EnvironmentObject var communityManager: CommunityManager
    @ObservedObject private var lm = LanguageManager.shared

    @State private var rounds: [String] = []
    @State private var index = 0
    @State private var matches: [MatchData] = []
    @State private var trends: [Int: TipTrend] = [:]
    @State private var myTips: [Int: (h: Int, a: Int)] = [:]
    @State private var isLoading = true
    @State private var liveInfo: MatchData?
    @State private var tipMatch: MatchData?
    @State private var showTip = false

    private let api = APIFootballService()
    private var leagueId: Int { LeagueMapper.getID(for: leagueName) }

    /// Community, in der du dieses Spiel tippen kannst (Wettbewerb aktiv, Teamfilter passt).
    private func tipCommunity(for match: MatchData) -> CommunityModel? {
        communityManager.communities.first { c in
            c.activeLeagues.contains { LeagueMapper.getID(for: $0) == match.league.id } && c.includes(match)
        }
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                roundHeader
                if isLoading && matches.isEmpty {
                    Spacer(); ProgressView().tint(.oneKickNeon); Spacer()
                } else if matches.isEmpty {
                    Spacer()
                    Text(lm.t("comp.noMatches")).font(.subheadline).foregroundColor(.gray)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(matches, id: \.fixture.id) { match in
                                matchCell(match)
                            }
                        }
                        .padding(.horizontal).padding(.bottom, 40)
                    }
                    .refreshable { await loadRound() }
                }
            }

            if showTip, let m = tipMatch, let c = tipCommunity(for: m) {
                BettingPopupView(isPresented: $showTip, match: m, communityId: c.id ?? "",
                                 onSaved: { Task { await loadMyTips() } })
                    .zIndex(2)
            }
        }
        .sheet(item: $liveInfo) { LiveMatchView(match: $0) }
        .task { await initialLoad() }
    }

    private var roundHeader: some View {
        HStack {
            CircleButton(icon: "chevron.left", enabled: index > 0)
                .onTapGesture { step(-1) }
            Spacer()
            Text(rounds.indices.contains(index) ? localizedRoundName(rounds[index]) : " ")
                .font(.system(size: 15, weight: .bold)).foregroundColor(.white)
                .lineLimit(1).minimumScaleFactor(0.7)
            Spacer()
            CircleButton(icon: "chevron.right", enabled: index < rounds.count - 1)
                .onTapGesture { step(1) }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    @ViewBuilder
    private func matchCell(_ match: MatchData) -> some View {
        let community = tipCommunity(for: match)
        VStack(spacing: 4) {
            ApiMatchRow(
                match: match,
                onTapTip: community == nil ? nil : {
                    HapticManager.instance.impact(style: .light)
                    tipMatch = match
                    showTip = true
                },
                myTip: myTips[match.fixture.id].map { (home: $0.h, away: $0.a) },
                onLiveInfo: { liveInfo = match },
                infoOnly: true
            )
            if let t = trends[match.fixture.id], t.total > 0 {
                trendBar(t)
            }
        }
    }

    /// „Deine Communities: 1 62 % · X 20 % · 2 18 %" – erst nach Anpfiff (Tipps vorher unsichtbar).
    private func trendBar(_ t: TipTrend) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "person.3.fill").font(.system(size: 9))
            Text(String(format: lm.t("comp.trend"), t.total))
            Spacer(minLength: 4)
            ForEach([("1", t.home), ("X", t.draw), ("2", t.away)], id: \.0) { label, n in
                let p = t.percent(n)
                Text("\(label) \(p) %")
                    .foregroundColor(p == max(t.percent(t.home), t.percent(t.draw), t.percent(t.away)) ? .oneKickNeon : .gray)
            }
        }
        .font(.system(size: 10, weight: .bold))
        .foregroundColor(.gray)
        .padding(.horizontal, 14)
    }

    private func step(_ d: Int) {
        let n = index + d
        guard rounds.indices.contains(n) else { return }
        HapticManager.instance.impact(style: .light)
        index = n
        Task { await loadRound() }
    }

    private func initialLoad() async {
        isLoading = true
        rounds = await api.fetchAllRounds(for: leagueId)
        let max = LeagueMapper.getMaxMatchday(for: leagueName)
        let (current, _) = await api.determineDisplayRound(for: leagueId, maxMatchday: max == 0 ? 999 : max)
        index = rounds.firstIndex(of: current) ?? Swift.max(0, rounds.count - 1)
        await loadRound()
    }

    private func loadRound() async {
        guard rounds.indices.contains(index) else { isLoading = false; return }
        isLoading = true
        let round = rounds[index]
        let loaded = await api.fetchMatchesForRoundCached(leagueId, round: round).sortedLiveFirst()
        guard rounds.indices.contains(index), rounds[index] == round else { return }
        matches = loaded
        isLoading = false
        await loadMyTips()
        trends = await CompetitionDataStore.shared.tipTrends(for: loaded, communities: communityManager.communities)
    }

    private func loadMyTips() async {
        var out: [Int: (h: Int, a: Int)] = [:]
        let byCommunity = Dictionary(grouping: matches.filter { ["NS", "TBD"].contains($0.fixture.status.short) }) {
            tipCommunity(for: $0)?.id ?? ""
        }
        for (cid, ms) in byCommunity where !cid.isEmpty {
            let tips = await BetManager().loadMyTips(communityId: cid)
            for m in ms { if let t = tips[m.fixture.id] { out[m.fixture.id] = t } }
        }
        myTips = out
    }
}
