//
//  CommunityPunkteView.swift
//  One Kick
//
//  Hauptview, Tabs und Leaderboard-Zeilen.
//  Models → CommunityPunkteModels.swift
//  ViewModel → CommunityPunkteViewModel.swift
//

import SwiftUI
import FirebaseAuth

// MARK: - Main View

struct CommunityPunkteView: View {
    @EnvironmentObject var lm: LanguageManager
    let community: CommunityModel
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject private var communityManager: CommunityManager
    @StateObject private var viewModel: CommunityPunkteViewModel
    @StateObject private var chatViewModel = CommunityChatViewModel()
    @StateObject private var pollViewModel = CommunityPollViewModel()
    @State private var selectedTab = 0
    /// Gewählte frühere Wertung (nil = aktuelle).
    @State private var archive: ArchivedPeriod?
    @State private var archiveEntries: [UserPointsEntry] = []
    @State private var archiveLoading = false
    @State private var weekOffset  = 0
    @State private var lastRefreshAt: Date = .distantPast
    @State private var showCompare = false
    @State private var showSettings = false

    private var hasLiveMatches: Bool {
        let live: Set<String> = ["1H", "2H", "HT", "ET", "P", "LIVE"]
        return viewModel.weekMatchesByLeague.values.flatMap { $0 }
            .contains { live.contains($0.fixture.status.short) }
    }

    private var myUid: String { Auth.auth().currentUser?.uid ?? "" }
    private var currentUserId: String? { Auth.auth().currentUser?.uid }

    private var chatReadKey: String { "chatRead_\(community.id ?? "")" }

    private var unreadCount: Int {
        let lastRead = UserDefaults.standard.double(forKey: chatReadKey)
        let lastReadDate = lastRead > 0 ? Date(timeIntervalSince1970: lastRead) : Date.distantPast
        return chatViewModel.messages.filter { msg in
            guard msg.type != "poll", msg.userId != myUid else { return false }
            guard let ts = msg.timestamp?.dateValue() else { return false }
            return ts > lastReadDate
        }.count
    }

    private func refreshIfStale() {
        guard Date().timeIntervalSince(lastRefreshAt) > 30 else { return }
        lastRefreshAt = .now
        Task { await viewModel.loadData() }
    }

    init(community: CommunityModel) {
        self.community = community
        _viewModel = StateObject(wrappedValue: CommunityPunkteViewModel(community: community))
    }

    var body: some View {
        ZStack {
            Color.oneKickBlack.ignoresSafeArea()
            VStack(spacing: 0) {
                headerView
                compareButton
                tabBar
                Divider().background(Color.white.opacity(0.08))
                contentView
            }
        }
        .navigationBarHidden(true)
        .sheet(isPresented: $showCompare) {
            CompareTipsView(community: community,
                            rankedUserIds: viewModel.totalLeaderboard.map { $0.id })
        }
        .sheet(isPresented: $showSettings) {
            CommunitySettingsView(community: community)
                .environmentObject(communityManager)
        }
        .task { await viewModel.loadData() }
        .onAppear {
            refreshIfStale()
            chatViewModel.startListening(communityId: community.id ?? "")
            pollViewModel.startListening(communityId: community.id ?? "")
        }
        .onDisappear {
            chatViewModel.stopListening()
            pollViewModel.stopListening()
        }
        .onChange(of: selectedTab) { _, newTab in
            if newTab == 3 {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: chatReadKey)
            }
        }
        .onChange(of: communityManager.appBecameActive) { _, _ in refreshIfStale() }
        .task(id: "live-refresh") {
            // 60-Sekunden-Auto-Refresh: läuft während laufender Spiele und noch 5 Min danach
            // (liveRefreshTick), damit frisch beendete Spiele ihre Endpunkte/Punkte ziehen.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { break }
                if viewModel.liveRefreshTick() {
                    await viewModel.loadData()
                    if selectedTab == 2 { await viewModel.loadBonusData() }
                }
            }
        }
    }

    // MARK: Tipp-Vergleich-Button

    private var compareButton: some View {
        Button(action: {
            HapticManager.instance.impact(style: .light)
            showCompare = true
        }) {
            HStack(spacing: 6) {
                if hasLiveMatches {
                    Circle().fill(Color.red).frame(width: 6, height: 6)
                }
                Image(systemName: "person.2.fill").font(.system(size: 11, weight: .bold))
                Text(lm.t("compare.cta")).font(.system(size: 13, weight: .bold))
            }
            .foregroundColor(.black)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color.oneKickNeon)
            .cornerRadius(12)
        }
        .padding(.horizontal).padding(.bottom, 8)
    }

    // MARK: Header

    private var headerView: some View {
        HStack {
            Button(action: { dismiss() }) {
                Image(systemName: "chevron.left")
                    .font(.title3.bold()).foregroundColor(.white)
                    .frame(width: 40, height: 40).background(Color.oneKickDarkGray).clipShape(Circle())
            }
            Spacer()
            VStack(spacing: 2) {
                Text(community.name).font(.headline).bold().foregroundColor(.white)
                Text(lm.t("punkteview.points")).font(.caption).foregroundColor(.gray)
            }
            Spacer()
            HStack(spacing: 8) {
                if let code = community.inviteCode {
                    let msg = "Komm in meine One Kick Tipprunde! ⚽\n\nCommunity beitreten:\nhttps://benni-onekick.github.io/join?code=\(code)\n\nOneKick herunterladen:\nhttps://apps.apple.com/de/app/one-kick/id6773107845"
                    ShareLink(item: msg) {
                        Image(systemName: "person.badge.plus")
                            .font(.title3.bold())
                            .foregroundColor(.oneKickNeon)
                            .frame(width: 40, height: 40)
                            .background(Color.oneKickDarkGray)
                            .clipShape(Circle())
                    }
                    .simultaneousGesture(TapGesture().onEnded {
                        AppEvent.inviteShared(context: "community_points")
                    })
                }
                Button(action: {
                    HapticManager.instance.impact(style: .light)
                    showSettings = true
                }) {
                    Image(systemName: "gearshape.fill")
                        .font(.title3.bold())
                        .foregroundColor(.oneKickNeon)
                        .frame(width: 40, height: 40)
                        .background(Color.oneKickDarkGray)
                        .clipShape(Circle())
                }
            }
        }
        .padding(.horizontal).padding(.top, 10).padding(.bottom, 10)
    }

    // MARK: Tab Bar

    private var tabTitles: [String] { [lm.t("punkteview.overall"), lm.t("punkteview.leagues"), "Bonus", "Chat"] }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(Array(tabTitles.enumerated()), id: \.offset) { idx, title in
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.2)) { selectedTab = idx }
                }) {
                    VStack(spacing: 6) {
                        ZStack(alignment: .topTrailing) {
                            Text(title)
                                .font(.system(size: 12, weight: selectedTab == idx ? .bold : .regular))
                                .foregroundColor(selectedTab == idx ? .oneKickNeon : .gray)
                            if title == "Chat" && unreadCount > 0 && selectedTab != idx {
                                Text(unreadCount > 99 ? "99+" : "\(unreadCount)")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(.black)
                                    .padding(.horizontal, 4).padding(.vertical, 2)
                                    .background(Color.red)
                                    .clipShape(Capsule())
                                    .offset(x: 14, y: -6)
                            }
                        }
                        Rectangle().frame(height: 2)
                            .foregroundColor(selectedTab == idx ? .oneKickNeon : .clear)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.horizontal).padding(.top, 8)
    }

    // MARK: Content

    @ViewBuilder
    private var contentView: some View {
        switch selectedTab {
        case 0:
            if !community.archivePeriods.isEmpty { archivePicker }
            if let archive {
                if archiveLoading {
                    loadingPlaceholder(lm.t("punkteview.loadingPoints"))
                } else {
                    leaderboardView(entries: archiveEntries, label: archiveLabel(archive))
                }
            } else if viewModel.isLoading || viewModel.isLoadingGesamt || viewModel.gesamtScoreUnavailable {
                loadingPlaceholder(lm.t("punkteview.loadingPoints"))
            } else {
                leaderboardView(entries: viewModel.totalLeaderboard, label: "Gesamte Saison")
            }
        case 1:
            if viewModel.isLoading || viewModel.isLoadingGesamt || viewModel.gesamtScoreUnavailable {
                loadingPlaceholder(lm.t("general.loadingLeagues"))
            } else {
                ligenTab
            }
        case 2:
            bonusTab
        default:
            CommunityChatView(communityId: community.id ?? "", community: community, viewModel: chatViewModel, pollViewModel: pollViewModel)
        }
    }

    // MARK: Frühere Wertungen

    private func archiveLabel(_ p: ArchivedPeriod) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: lm.currentLanguage)
        df.dateFormat = "dd.MM.yyyy"
        // `to` ist der erste Tag der neuen Wertung → letzter Tag der alten ist der Vortag.
        let last = df.string(from: p.to.addingTimeInterval(-1))
        if let from = p.from { return "\(df.string(from: from)) – \(last)" }
        return String(format: lm.t("archive.until"), last)
    }

    /// „Aktuelle Wertung ▾" – Auswahl früherer Wertungen, für alle Mitglieder.
    private var archivePicker: some View {
        HStack {
            Menu {
                Button {
                    archive = nil
                } label: {
                    if archive == nil {
                        Label(lm.t("archive.current"), systemImage: "checkmark")
                    } else {
                        Text(lm.t("archive.current"))
                    }
                }
                ForEach(community.archivePeriods) { p in
                    Button {
                        HapticManager.instance.impact(style: .light)
                        archive = p
                        archiveLoading = true
                        Task {
                            archiveEntries = await viewModel.loadArchive(p)
                            archiveLoading = false
                        }
                    } label: {
                        Label(archiveLabel(p), systemImage: archive == p ? "checkmark" : "clock.arrow.circlepath")
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: archive == nil ? "list.number" : "clock.arrow.circlepath")
                    Text(archive.map { archiveLabel($0) } ?? lm.t("archive.current"))
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                }
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(archive == nil ? .white : .black)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(archive == nil ? Color.oneKickDarkGray : Color.oneKickNeon))
            }
            Spacer()
        }
        .padding(.horizontal, 16).padding(.top, 10)
    }

    @ViewBuilder
    private func loadingPlaceholder(_ text: String) -> some View {
        Spacer()
        ProgressView().tint(.oneKickNeon)
        Text(text).font(.caption).foregroundColor(.gray).padding(.top, 8)
        Spacer()
    }

    // MARK: Leaderboard

    /// Berechnet Ränge mit Gleichstand: gleiche Punkte → gleicher Rang.
    private func tiedRanks(for entries: [UserPointsEntry]) -> [Int] {
        var ranks: [Int] = []
        for (i, entry) in entries.enumerated() {
            if i == 0 {
                ranks.append(1)
            } else if entry.totalPoints == entries[i - 1].totalPoints {
                ranks.append(ranks[i - 1])
            } else {
                ranks.append(i + 1)
            }
        }
        return ranks
    }

    private func leaderboardView(entries: [UserPointsEntry], label: String) -> some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                if entries.isEmpty {
                    emptyPlaceholder
                } else {
                    tableHeader(label: label)
                    let ranks = tiedRanks(for: entries)
                    ForEach(Array(entries.enumerated()), id: \.element.id) { i, entry in
                        LeaderboardRowView(rank: ranks[i], entry: entry,
                                           isCurrentUser: entry.id == currentUserId,
                                           community: community)
                    }
                    BadgeLegend(items: [("👑", "badges.leader"), ("⭐", "badges.weekWinner")])
                    if community.onlyFullyTipped == true {
                        Label(lm.t("fullyTipped.hint"), systemImage: "checkmark.seal")
                            .font(.system(size: 10)).foregroundColor(.gray)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 16)
                    }
                    ShareResultButton(community: community, entries: entries, ranks: ranks, myId: currentUserId)
                }
                Spacer(minLength: 80)
            }
            .padding(.top, 12)
        }
        .refreshable { await viewModel.loadData() }
    }

    private func tableHeader(label: String) -> some View {
        HStack {
            Text(lm.t("tipping.table"))
                .font(.system(size: 11, weight: .bold)).foregroundColor(.gray)
                .tracking(1).textCase(.uppercase)
            Spacer()
            Text(label).font(.system(size: 11)).foregroundColor(.gray.opacity(0.6))
        }
        .padding(.horizontal, 20).padding(.bottom, 4)
    }

    // MARK: Spielwoche-Tab

    private var spielwocheTab: some View {
        ScrollView {
            LazyVStack(spacing: 6) {

                // Wochen-Navigation
                HStack(spacing: 12) {
                    Button(action: {
                        weekOffset -= 1
                        viewModel.weekOffsetForRefresh = weekOffset
                        Task { await viewModel.loadSpielwoche(offset: weekOffset) }
                    }) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.oneKickNeon)
                            .frame(width: 32, height: 32)
                            .background(Color.oneKickNeon.opacity(0.1))
                            .clipShape(Circle())
                    }

                    Spacer()

                    HStack(spacing: 6) {
                        Image(systemName: "calendar.badge.clock")
                            .font(.system(size: 12)).foregroundColor(.oneKickNeon)
                        Text(viewModel.currentWeekLabel.isEmpty ? "Lädt…" : viewModel.currentWeekLabel)
                            .font(.system(size: 12, weight: .semibold)).foregroundColor(.oneKickNeon)
                        if !viewModel.liveLeagues.isEmpty { LiveBadge() }
                    }

                    Spacer()

                    Button(action: {
                        weekOffset += 1
                        viewModel.weekOffsetForRefresh = weekOffset
                        Task { await viewModel.loadSpielwoche(offset: weekOffset) }
                    }) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(weekOffset < 0 ? .oneKickNeon : .gray.opacity(0.3))
                            .frame(width: 32, height: 32)
                            .background(weekOffset < 0 ? Color.oneKickNeon.opacity(0.1) : Color.clear)
                            .clipShape(Circle())
                    }
                    .disabled(weekOffset >= 0)
                }
                .padding(.horizontal, 20).padding(.bottom, 4)

                if viewModel.isLoadingSpielwoche {
                    ProgressView().tint(.oneKickNeon).padding(.top, 40)
                } else if viewModel.spielwocheLeaderboard.isEmpty {
                    // Wirklich keine Spiele in dieser Woche
                    VStack(spacing: 12) {
                        Image(systemName: "calendar.badge.minus")
                            .font(.system(size: 40)).foregroundColor(.gray)
                        Text(lm.t("punkteview.noMatches"))
                            .font(.headline).foregroundColor(.white)
                        Text(lm.t("punkteview.noMatchesDesc"))
                            .font(.caption).foregroundColor(.gray).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(.top, 60).padding(.horizontal)
                } else {
                    let swRanks  = tiedRanks(for: viewModel.spielwocheLeaderboard)
                    let topPts   = viewModel.spielwocheLeaderboard.first?.points ?? 0
                    let winners  = topPts > 0
                        ? viewModel.spielwocheLeaderboard.filter { $0.points == topPts }
                        : []

                    // Sieger-Banner: alle Erstplatzierten mit >0 Punkten
                    if !winners.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text("🏆").font(.system(size: 16))
                                Text(lm.t("punkteview.weeklyWinner"))
                                    .font(.caption.bold()).foregroundColor(.oneKickNeon.opacity(0.8))
                                Spacer()
                                Text("\(topPts) \(lm.t("general.pts"))")
                                    .font(.caption.bold()).foregroundColor(.oneKickNeon)
                            }
                            ForEach(winners, id: \.id) { w in
                                Text(w.displayName)
                                    .font(.subheadline).bold().foregroundColor(.white)
                            }
                        }
                        .padding(14)
                        .background(Color.oneKickNeon.opacity(0.08))
                        .cornerRadius(16)
                        .overlay(RoundedRectangle(cornerRadius: 16)
                            .stroke(Color.oneKickNeon.opacity(0.3), lineWidth: 1))
                        .padding(.horizontal, 16).padding(.bottom, 4)
                    }

                    tableHeader(label: viewModel.currentWeekLabel)
                    ForEach(Array(viewModel.spielwocheLeaderboard.enumerated()), id: \.element.id) { i, entry in
                        SpielwocheLeaderboardRowView(
                            rank: swRanks[i], entry: entry,
                            isCurrentUser: entry.id == currentUserId,
                            weekMatchesByLeague: viewModel.weekMatchesByLeague
                        )
                    }
                }
                Spacer(minLength: 80)
            }
            .padding(.top, 12)
        }
        .refreshable {
            weekOffset = 0
            await viewModel.loadData()
        }
    }

    private var emptyPlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.3").font(.system(size: 40)).foregroundColor(.gray)
            Text(lm.t("punkteview.noTips")).font(.headline).foregroundColor(.white)
            Text(lm.t("punkteview.noLeaderboard"))
                .font(.caption).foregroundColor(.gray).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.top, 60).padding(.horizontal)
    }

    // MARK: Ligen-Tab

    private var ligenTab: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if viewModel.totalLeaderboard.isEmpty {
                    emptyPlaceholder
                } else {
                    HStack {
                        Text(lm.t("punkteview.leagues"))
                            .font(.system(size: 11, weight: .bold)).foregroundColor(.gray)
                            .tracking(1).textCase(.uppercase)
                        Spacer()
                        Text(lm.t("punkteview.currentLeader"))
                            .font(.system(size: 11)).foregroundColor(.gray.opacity(0.6))
                    }
                    .padding(.horizontal, 20).padding(.bottom, 4)

                    ForEach(community.activeLeagues.sorted { LeagueMapper.sortOrder(for: $0) < LeagueMapper.sortOrder(for: $1) }, id: \.self) { leagueName in
                        let leader = viewModel.leagueLeader(for: leagueName)
                        NavigationLink(destination: LeagueLeaderboardView(
                            leagueName: leagueName,
                            rankings: viewModel.leagueRanking(for: leagueName),
                            currentUserId: currentUserId,
                            community: community,
                            hasLive: viewModel.liveLeagues.contains(leagueName)
                        )) {
                            LigenOverviewCard(leagueName: leagueName,
                                              leaderName: leader?.name,
                                              leaderPoints: leader?.points,
                                              hasLive: viewModel.liveLeagues.contains(leagueName))
                            .padding(.horizontal, 16)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 80)
            }
            .padding(.top, 12)
        }
        .refreshable { await viewModel.loadData() }
    }

    // MARK: Bonus-Tab

    private var bonusTab: some View {
        ScrollView {
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "star.circle.fill")
                        .font(.system(size: 28)).foregroundColor(.oneKickNeon)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(lm.t("punkteview.bonusPoints")).font(.headline).bold().foregroundColor(.white)
                        Text(viewModel.bonusLockedLeagues.isEmpty
                             ? "Tippe vor Saisonstart und sammle Extra-Punkte."
                             : "Gestartete Ligen: Tipps aller Tipper sind sichtbar.")
                            .font(.caption).foregroundColor(.gray)
                    }
                    Spacer()
                }
                .padding(16)
                .background(Color.oneKickNeon.opacity(0.08)).cornerRadius(16)
                .overlay(RoundedRectangle(cornerRadius: 16)
                    .stroke(Color.oneKickNeon.opacity(0.25), lineWidth: 1))

                if viewModel.isLoadingBonus {
                    ProgressView().tint(.oneKickNeon).padding()
                } else {
                    ForEach(community.activeLeagues.sorted { LeagueMapper.sortOrder(for: $0) < LeagueMapper.sortOrder(for: $1) }, id: \.self) { leagueName in
                        let enabledCats = community.activeBonusCats(for: leagueName)
                        if viewModel.bonusLockedLeagues.contains(leagueName) {
                            BonusAnswerCard(
                                leagueName:        leagueName,
                                enabledCategories: enabledCats,
                                entries:           viewModel.bonusEntries,
                                correctAnswers:    viewModel.bonusCorrectAnswers[leagueName] ?? [:],
                                provisionalAnswers: viewModel.bonusProvisionalAnswers[leagueName] ?? [:],
                                correctPodium:     viewModel.bonusCorrectPodium[leagueName] ?? [:],
                                provisionalPodium: viewModel.bonusProvisionalPodium[leagueName] ?? [:],
                                legacyScoring:     viewModel.bonusLegacyLeagues.contains(leagueName)
                            )
                        } else {
                            BonusLeagueCard(
                                leagueName:        leagueName,
                                enabledCategories: enabledCats
                            )
                        }
                    }
                }
                // Platz für die schwebende Tab-Leiste – sonst verdeckt sie die letzten Zeilen.
                Spacer(minLength: 130)
            }
            .padding(.horizontal, 16).padding(.top, 16)
        }
        .task {
            if viewModel.bonusEntries.isEmpty && !viewModel.isLoadingBonus {
                await viewModel.loadBonusData()
            }
        }
        .refreshable { await viewModel.loadBonusData() }
    }
}

// MARK: - Leaderboard Row

struct LeaderboardRowView: View {
    let rank: Int
    let entry: UserPointsEntry
    let isCurrentUser: Bool
    let community: CommunityModel
    @ObservedObject private var badgeStore = CommunityBadgeStore.shared

    /// 👑 Tabellenführer (Platz 1, auch geteilt) · ⭐ Wochensieger.
    private var badgeIcons: [String] {
        var icons: [String] = []
        if rank == 1 && entry.totalPoints > 0 { icons.append("👑") }
        if badgeStore.data[community.id ?? ""]?.weekWinners.contains(entry.id) == true { icons.append("⭐") }
        return icons
    }

    var body: some View {
        NavigationLink(destination: PlayerDetailView(entry: entry, isCurrentUser: isCurrentUser, community: community)) {
            HStack(spacing: 12) {
                Text("\(rank)")
                    .font(.system(size: 16, weight: .black))
                    .foregroundColor(rankColor)
                    .frame(width: 28, alignment: .center)

                AvatarView(displayName: entry.displayName,
                           photoBase64: entry.photoBase64,
                           size: 34)

                Text(entry.displayName)
                    .font(.system(size: 15, weight: isCurrentUser ? .bold : .regular))
                    .foregroundColor(isCurrentUser ? .oneKickNeon : .white)
                    .lineLimit(1)
                BadgeIcons(icons: badgeIcons)

                Spacer()

                HStack(spacing: 3) {
                    Text("\(entry.totalPoints)")
                        .font(.system(size: 18, weight: .black))
                        .foregroundColor(isCurrentUser ? .oneKickNeon : .white)
                    Text(LanguageManager.shared.t("general.pts"))
                        .font(.system(size: 10, weight: .bold)).foregroundColor(.gray)
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold)).foregroundColor(.gray)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .background(isCurrentUser ? Color.oneKickNeon.opacity(0.06) : Color.oneKickDarkGray.opacity(0.6))
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16)
                .stroke(isCurrentUser ? Color.oneKickNeon.opacity(0.4) : Color.white.opacity(0.06),
                        lineWidth: isCurrentUser ? 1.5 : 1))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
    }

    private var rankColor: Color {
        Color.rankColor(rank)
    }
}

// MARK: - Ligen-Übersichts-Kachel

struct LigenOverviewCard: View {
    let leagueName: String
    let leaderName: String?
    let leaderPoints: Int?
    var hasLive: Bool = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "soccerball")
                .font(.system(size: 18)).foregroundColor(.gray)
                .frame(width: 38, height: 38)
                .background(Color.black.opacity(0.3)).clipShape(Circle())

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(leagueName).font(.headline).foregroundColor(.white).lineLimit(1)
                    if hasLive { LiveBadge() }
                }
                if let name = leaderName {
                    HStack(spacing: 4) {
                        Image(systemName: "crown.fill").font(.system(size: 9)).foregroundColor(.yellow)
                        Text(name).font(.caption).foregroundColor(.gray)
                    }
                } else {
                    Text(LanguageManager.shared.t("punkteview.noTips")).font(.caption).foregroundColor(.gray.opacity(0.6))
                }
            }

            Spacer()

            if let pts = leaderPoints {
                Text("\(pts) \(LanguageManager.shared.t("general.pts"))").font(.subheadline).bold().foregroundColor(.oneKickNeon)
            }

            Image(systemName: "chevron.right").font(.caption.bold()).foregroundColor(.gray)
        }
        .padding(16)
        .background(Color.oneKickDarkGray).cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.06), lineWidth: 1))
    }
}

// MARK: - Spielwoche-Leaderboard-Zeile

struct SpielwocheLeaderboardRowView: View {
    let rank: Int
    let entry: UserPointsEntry
    let isCurrentUser: Bool
    let weekMatchesByLeague: [String: [MatchData]]

    var body: some View {
        NavigationLink(destination: SpielwochePlayerDetailView(
            entry: entry,
            weekMatchesByLeague: weekMatchesByLeague,
            isCurrentUser: isCurrentUser
        )) {
            HStack(spacing: 12) {
                Text("\(rank)")
                    .font(.system(size: 16, weight: .black))
                    .foregroundColor(rankColor)
                    .frame(width: 28, alignment: .center)

                AvatarView(displayName: entry.displayName,
                           photoBase64: entry.photoBase64,
                           size: 34)

                Text(entry.displayName)
                    .font(.system(size: 15, weight: isCurrentUser ? .bold : .regular))
                    .foregroundColor(isCurrentUser ? .oneKickNeon : .white)
                    .lineLimit(1)

                Spacer()

                HStack(spacing: 3) {
                    Text("\(entry.totalPoints)")
                        .font(.system(size: 18, weight: .black))
                        .foregroundColor(isCurrentUser ? .oneKickNeon : .white)
                    Text(LanguageManager.shared.t("general.pts"))
                        .font(.system(size: 10, weight: .bold)).foregroundColor(.gray)
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold)).foregroundColor(.gray)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .background(isCurrentUser ? Color.oneKickNeon.opacity(0.06) : Color.oneKickDarkGray.opacity(0.6))
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16)
                .stroke(isCurrentUser ? Color.oneKickNeon.opacity(0.4) : Color.white.opacity(0.06),
                        lineWidth: isCurrentUser ? 1.5 : 1))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
    }

    private var rankColor: Color {
        Color.rankColor(rank)
    }
}
