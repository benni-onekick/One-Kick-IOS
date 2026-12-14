//
//  CommunityView.swift
//  One Kick
//
//  FINAL VERSION:
//  - Profil Icon oben rechts (konsistent mit Start & Tippen).
//  - "Hinzufügen" Button darunter.
//  - Onboarding Logik integriert.
//  - FIX: Leitet jetzt korrekt zur CommunityLeaguesView (Ligen-Übersicht) weiter!
//

import SwiftUI
import FirebaseAuth
import FirebaseFirestore

struct CommunityView: View {
    @EnvironmentObject var manager: CommunityManager
    @EnvironmentObject var lm: LanguageManager

    @State private var showMenu = false
    @State private var showProfileSheet = false
    @State private var showGlobalLeaderboard = false
    @State private var navigationCommunity: CommunityModel?
    @StateObject private var globalCommunityVM = GlobalCommunityViewModel()
    @State private var showGlobalLeagueSelection = false

    @AppStorage("communitySort") private var sortMode = CommunitySortMode.rank.rawValue
    @ObservedObject private var rankStore = CommunityRankStore.shared
    var myCommunities: [CommunityModel] {
        CommunitySort.sorted(manager.communities, by: CommunitySortMode(rawValue: sortMode) ?? .rank,
                             ranks: rankStore.ranks)
    }
    var isUserNew: Bool { manager.communities.isEmpty && globalCommunityVM.selectedLeagues.isEmpty }
    
    init() {
        UINavigationBar.appearance().largeTitleTextAttributes = [.foregroundColor: UIColor.white]
        UINavigationBar.appearance().titleTextAttributes = [.foregroundColor: UIColor.white]
    }
    
    var body: some View {
        NavigationStack {
            ZStack {
                Color.oneKickBlack.ignoresSafeArea()
                
                if isUserNew {
                    // Verwenden wir die umbenannte View, um Fehler zu vermeiden
                    CommunityEmptyStateView(
                        onAction: { showMenu = true },
                        onProfile: { showProfileSheet = true }
                    )
                } else {
                    mainContentView
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            // HIER IST DER FIX: Ziel auf CommunityLeaguesView geändert
            .navigationDestination(item: $navigationCommunity) { community in
                CommunityPunkteView(community: community)
            }
            .sheet(isPresented: $showMenu) {
                CommunityStartMenu()
                    .presentationDetents([.height(560)])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showProfileSheet) { ProfileView() }
            .sheet(isPresented: $showGlobalLeaderboard) {
                GlobalCommunityTippenDetailView(vm: globalCommunityVM)
                    .environmentObject(manager)
            }
            .sheet(isPresented: $showGlobalLeagueSelection, onDismiss: {
                Task { await globalCommunityVM.load() }
            }) {
                GlobalCommunityLeagueSelectionView()
            }
            .onChange(of: manager.selectedCommunity) { _, newComm in
                if let comm = newComm { self.navigationCommunity = comm }
            }
            .onChange(of: manager.communities) { _, comms in
                ChatUnreadManager.shared.refresh(comms)
                Task { await CommunityRankStore.shared.refresh(comms) }
            }
            .onChange(of: manager.appBecameActive) { _, _ in
                ChatUnreadManager.shared.refresh(manager.communities)
            }
            .onReceive(NotificationCenter.default.publisher(for: .globalLeaguesChanged)) { _ in
                Task { await globalCommunityVM.load() }
            }
            .task {
                await globalCommunityVM.load()
                ChatUnreadManager.shared.refresh(manager.communities)
                await CommunityRankStore.shared.refresh(manager.communities)
            }
        }
    }
    
    var mainContentView: some View {
        VStack(spacing: 0) {
            
            // --- HEADER ---
            OneKickHeader(onProfile: { showProfileSheet = true })
            HStack(alignment: .center) {
                Text(lm.t("community.overview")).font(.subheadline).fontWeight(.bold).foregroundColor(.gray)
                Spacer()
                Button(action: { showMenu = true }) {
                    HStack(spacing: 4) { Image(systemName: "plus"); Text(lm.t("action.add")) }
                        .font(.caption.bold()).foregroundColor(.oneKickBlack).padding(.vertical, 8).padding(.horizontal, 14).background(Color.oneKickNeon).clipShape(Capsule())
                }
            }
            .padding(.horizontal).padding(.bottom, 4)
            HStack {
                Spacer()
                NavigationLink(destination: PointsExplanationView()) {
                    HStack(spacing: 4) { Image(systemName: "info.circle"); Text(lm.t("community.pointsInfo")) }
                        .font(.caption.bold()).foregroundColor(.oneKickNeon)
                }
            }
            .padding(.horizontal).padding(.bottom, 10)
            
            // LISTE
            ScrollView {
                LazyVStack(spacing: 25) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            CommunitySectionHeader(title: "\(lm.t("community.my")) (\(myCommunities.count))")
                            Spacer()
                            if myCommunities.count > 1 { CommunitySortMenu(mode: $sortMode) }
                        }
                        if myCommunities.count > 5 {
                            ForEach(myCommunities.prefix(3)) { c in Button(action: { navigationCommunity = c }) { CommunityRowCard(community: c) }.buttonStyle(PlainButtonStyle()) }
                            NavigationLink(destination: AllCommunitiesView()) { HStack { Text(lm.t("community.showAll")).font(.subheadline).bold(); Image(systemName: "arrow.right").font(.caption).bold() }.foregroundColor(.oneKickNeon).padding(.top, 5).frame(maxWidth: .infinity, alignment: .center) }
                        } else {
                            ForEach(myCommunities) { c in Button(action: { navigationCommunity = c }) { CommunityRowCard(community: c) }.buttonStyle(PlainButtonStyle()) }
                        }
                    }.padding(.horizontal)
                    
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: "globe.europe.africa.fill").foregroundColor(.oneKickNeon)
                            Text(lm.t("community.global")).font(.headline).bold().foregroundColor(.white)
                            Spacer()
                            Button(action: { showGlobalLeagueSelection = true }) {
                                Image(systemName: "gearshape.fill")
                                    .font(.system(size: 15))
                                    .foregroundColor(.gray)
                            }
                        }
                        if globalCommunityVM.selectedLeagues.isEmpty {
                            GlobalCommunityEmptyCard(onJoin: { showGlobalLeagueSelection = true })
                        } else {
                            Button(action: { showGlobalLeaderboard = true }) {
                                HStack(spacing: 14) {
                                    ZStack {
                                        Circle()
                                            .fill(Color.oneKickNeon.opacity(0.15))
                                            .frame(width: 44, height: 44)
                                        Image(systemName: "globe.europe.africa.fill")
                                            .foregroundColor(.oneKickNeon)
                                            .font(.system(size: 18))
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(lm.t("community.global"))
                                            .font(.headline).bold().foregroundColor(.white)
                                        Text("\(globalCommunityVM.selectedLeagues.count) \(lm.t("punkteview.leagues"))")
                                            .font(.caption).foregroundColor(.gray)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundColor(.gray)
                                }
                                .padding()
                                .background(Color.oneKickDarkGray)
                                .cornerRadius(16)
                                .overlay(RoundedRectangle(cornerRadius: 16)
                                    .stroke(Color.oneKickNeon.opacity(0.25), lineWidth: 1))
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                    }.padding(.horizontal).padding(.top, 10)
                    
                    Spacer(minLength: 50)
                }
            }
        }
    }
}

// Hilfs-Strukturen (identisch wie vorher)
struct CommunityEmptyStateView: View {
    var onAction: () -> Void; var onProfile: () -> Void
    var body: some View {
        VStack {
            OneKickHeader(onProfile: onProfile)
            Spacer()
            Image(systemName: "person.3.sequence.fill").font(.system(size: 80)).foregroundColor(.oneKickNeon).padding(.bottom, 20)
            Text(LanguageManager.shared.t("home.welcome")).font(.largeTitle).bold().foregroundColor(.white)
            Text(LanguageManager.shared.t("community.createPrompt")).foregroundColor(.gray).padding(.top, 10)
            Spacer()
            Button(action: onAction) { Text(LanguageManager.shared.t("action.start")).bold().foregroundColor(.black).frame(maxWidth: .infinity).padding().background(Color.oneKickNeon).cornerRadius(15) }.padding(40)
        }
    }
}
struct CommunitySectionHeader: View { let title: String; var body: some View { Text(title.uppercased()).font(.caption).bold().foregroundColor(.gray) } }
struct CommunityRowCard: View {
    let community: CommunityModel
    @ObservedObject private var unreadMgr = ChatUnreadManager.shared
    @ObservedObject private var rankStore = CommunityRankStore.shared
    private var unread: Int { unreadMgr.unread[community.id ?? ""] ?? 0 }
    private var rank: Int? { rankStore.ranks[community.id ?? ""]?.rank }
    var body: some View {
        // Gleicher Kachel-Stil wie „Meine Tipps" (CommunitySelectionView): oneKickDarkGray + feiner Rand.
        HStack {
            AvatarView(displayName: community.name, photoBase64: community.photoBase64, size: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text(community.name)
                    .font(.headline).foregroundColor(.white)
                    .lineLimit(1).minimumScaleFactor(0.5)
                Text("\(community.members) \(LanguageManager.shared.t("community.tipper"))")
                    .font(.caption).foregroundColor(.gray)
            }
            Spacer()
            Text(rank.map { "\($0)." } ?? "–").font(.title3).fontWeight(.black).foregroundColor(.white)
            Image(systemName: "chevron.right").foregroundColor(.gray)
        }
        .padding()
        .background(Color.oneKickDarkGray)
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.05), lineWidth: 1))
        .overlay(alignment: .topLeading) {
            if unread > 0 {
                ChatUnreadBadge(count: unread).offset(x: -7, y: -7)
            }
        }
    }
}
struct ChallengeRowCard: View { let title: String; let tippers: String; let rank: String; var body: some View { HStack { ZStack { Circle().fill(Color.orange.opacity(0.2)).frame(width: 45, height: 45); Image(systemName: "trophy.fill").font(.subheadline).foregroundColor(.orange) }; VStack(alignment: .leading) { Text(title).bold().foregroundColor(.white); Text(tippers).font(.caption).foregroundColor(.gray) }; Spacer(); Text(rank).font(.title3).fontWeight(.black).foregroundColor(.white) }.padding(16).background(Color(UIColor.systemGray6).opacity(0.12)).cornerRadius(18) } }
// MARK: - Globale Community Cards

struct GlobalCommunityEmptyCard: View {
    let onJoin: () -> Void
    var body: some View {
        Button(action: onJoin) {
            HStack {
                Image(systemName: "globe.europe.africa.fill")
                    .font(.title2).foregroundColor(.oneKickNeon)
                VStack(alignment: .leading, spacing: 2) {
                    Text(LanguageManager.shared.t("communityMenu.global.title"))
                        .font(.subheadline).bold().foregroundColor(.white)
                    Text(LanguageManager.shared.t("communityMenu.global.subtitle"))
                        .font(.caption).foregroundColor(.gray)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundColor(.gray)
            }
            .padding(16)
            .background(Color.oneKickDarkGray)
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.oneKickNeon.opacity(0.3), lineWidth: 1))
        }
        .buttonStyle(PlainButtonStyle())
    }
}

struct GlobalCommunityLeagueCard: View {
    let leagueName: String
    let points: Int
    let rank: Int?
    let isLoading: Bool

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.oneKickNeon.opacity(0.2))
                    .frame(width: 40, height: 40)
                Image(systemName: "globe")
                    .font(.system(size: 16)).foregroundColor(.oneKickNeon)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(leagueName)
                    .font(.subheadline).fontWeight(.semibold).foregroundColor(.white)
                    .lineLimit(1)
                Text("\(points) \(LanguageManager.shared.t("general.pts"))")
                    .font(.caption2).foregroundColor(.gray)
            }
            Spacer()
            if isLoading {
                ProgressView().tint(.white).scaleEffect(0.7)
            } else if let rank {
                VStack(spacing: 1) {
                    Text(LanguageManager.shared.t("general.rank"))
                        .font(.caption2).foregroundColor(.gray)
                    Text("\(rank).")
                        .font(.headline).fontWeight(.black).foregroundColor(.white)
                }
            } else {
                Image(systemName: "chevron.right").foregroundColor(.gray)
            }
        }
        .padding(14)
        .background(Color.oneKickDarkGray)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.06), lineWidth: 1))
    }
}

// MARK: - Globale Community Leaderboard

struct GlobalCommunityLeaderboardView: View {
    @ObservedObject var vm: GlobalCommunityViewModel
    var embedded: Bool = false
    @Environment(\.dismiss) var dismiss
    @State private var entries: [GlobalCommunityEntry] = []
    @State private var isLoadingEntries = true
    private let currentUserId = Auth.auth().currentUser?.uid ?? ""

    var leagueName: String { vm.selectedLeagueForLeaderboard ?? "" }

    var body: some View {
        Group {
            if embedded {
                content
            } else {
                NavigationStack {
                    content
                        .navigationTitle(leagueName)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbarColorScheme(.dark, for: .navigationBar)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button(LanguageManager.shared.t("action.close")) { dismiss() }.foregroundColor(.oneKickNeon)
                            }
                        }
                }
            }
        }
        .task(id: leagueName) {
            guard !leagueName.isEmpty else { isLoadingEntries = false; return }
            isLoadingEntries = true
            entries = await vm.loadLeaderboard(for: leagueName)
            isLoadingEntries = false
        }
    }

    // Gleiche Platzierung wie das normale Leaderboard: gleicher Punktestand → gleicher Rang.
    private var tiedRanks: [Int] {
        var ranks: [Int] = []
        for (i, entry) in entries.enumerated() {
            if i == 0 { ranks.append(1) }
            else if entry.points == entries[i - 1].points { ranks.append(ranks[i - 1]) }
            else { ranks.append(i + 1) }
        }
        return ranks
    }

    private func rankColor(_ rank: Int) -> Color {
        Color.rankColor(rank)
    }

    @ViewBuilder
    private var content: some View {
        ZStack {
            Color.oneKickBlack.ignoresSafeArea()
            if isLoadingEntries {
                    ProgressView().tint(.oneKickNeon)
                } else if entries.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "globe").font(.system(size: 40)).foregroundColor(.gray)
                        Text(LanguageManager.shared.t("community.noEntries")).font(.headline).foregroundColor(.white)
                        Text(String(format: LanguageManager.shared.t("community.globalRankHint"), leagueName))
                            .font(.caption).foregroundColor(.gray)
                            .multilineTextAlignment(.center).padding(.horizontal)
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(Array(entries.enumerated()), id: \.element.id) { i, entry in
                                let isMe = entry.id == currentUserId
                                let rank = tiedRanks[i]
                                NavigationLink(destination: GlobalLeagueBettingView(
                                    leagueName: leagueName,
                                    globalVM: vm,
                                    viewingUserId: entry.id,
                                    viewingName: entry.displayName
                                )) {
                                    HStack(spacing: 12) {
                                        Text("\(rank)")
                                            .font(.system(size: 16, weight: .black))
                                            .foregroundColor(rankColor(rank))
                                            .frame(width: 28, alignment: .center)

                                        AvatarView(displayName: entry.displayName,
                                                   photoBase64: entry.photoBase64,
                                                   size: 34)

                                        Text(entry.displayName)
                                            .font(.system(size: 15, weight: isMe ? .bold : .regular))
                                            .foregroundColor(isMe ? .oneKickNeon : .white)
                                            .lineLimit(1)

                                        Spacer()

                                        HStack(spacing: 3) {
                                            Text("\(entry.points)")
                                                .font(.system(size: 18, weight: .black))
                                                .foregroundColor(isMe ? .oneKickNeon : .white)
                                            Text(LanguageManager.shared.t("general.pts"))
                                                .font(.system(size: 10, weight: .bold)).foregroundColor(.gray)
                                        }

                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 11, weight: .bold)).foregroundColor(.gray)
                                    }
                                    .padding(.horizontal, 16).padding(.vertical, 14)
                                    .background(isMe ? Color.oneKickNeon.opacity(0.06) : Color.oneKickDarkGray.opacity(0.6))
                                    .cornerRadius(16)
                                    .overlay(RoundedRectangle(cornerRadius: 16)
                                        .stroke(isMe ? Color.oneKickNeon.opacity(0.4) : Color.white.opacity(0.06),
                                                lineWidth: isMe ? 1.5 : 1))
                                    .padding(.horizontal, 16)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 8)
                        .padding(.bottom, 40)
                    }
                }
            }
        }
    }

// MARK: - Rang-Store (geteilt, sequenziell, persistiert)

@MainActor
final class CommunityRankStore: ObservableObject {
    static let shared = CommunityRankStore()
    @Published private(set) var ranks: [String: CommunityRank] = [:]

    private var inFlight = false
    private let key = "communityRankStore_v1"

    private init() { load() }

    /// Batch: Fixtures je eindeutiger Liga nur EINMAL laden (statt pro Community×Liga) →
    /// rate-limit-schonend, lädt eager ohne dass man eine Community öffnen muss.
    func refresh(_ communities: [CommunityModel]) async {
        guard !inFlight, !communities.isEmpty else { return }
        inFlight = true
        defer { inFlight = false }
        let computed = await CommunityRankHelper.batchRanks(for: communities)
        guard !computed.isEmpty else { return }
        for (cid, r) in computed { ranks[cid] = r }
        persist()
        WidgetSnapshotWriter.shared.updateRankings(ranks, communities: communities)
    }

    private func persist() {
        let dict = ranks.mapValues { [$0.rank, $0.total, $0.points] }
        UserDefaults.standard.set(dict, forKey: key)
    }

    private func load() {
        guard let dict = UserDefaults.standard.dictionary(forKey: key) as? [String: [Int]] else { return }
        ranks = dict.compactMapValues { arr in
            arr.count == 3 ? CommunityRank(rank: arr[0], total: arr[1], points: arr[2]) : nil
        }
    }
}

// MARK: - Rang-Berechnung (geteilt: Community-Übersicht)

enum CommunityRankHelper {
    private static let api = APIFootballService()
    private static let db  = Firestore.firestore()

    /// Eigene Platzierung in der Community, oder nil wenn nicht ermittelbar.
    /// Quelle 1: LeaderboardCache (kein API-Call). Quelle 2: Bets + Saison-Fixtures (disk-gecacht).
    static func rank(for community: CommunityModel) async -> CommunityRank? {
        guard let myId = Auth.auth().currentUser?.uid,
              let cid  = community.id else { return nil }

        if let rankings = LeaderboardCache.shared.get(for: cid, staleOkay: true) {
            let myPoints = rankings.first(where: { $0.id == myId })?.totalPoints ?? 0
            let rank = rankings.filter { $0.totalPoints > myPoints }.count + 1
            return CommunityRank(rank: rank, total: max(rankings.count, 1), points: myPoints)
        }

        // Server-autoritative Scores (1 Firestore-Read, kein API-Call).
        if let r = await serverRank(cid: cid, myId: myId) { return r }
        // Die lokale Rechnung kennt „Wertung ab" / „nur von allen getippte Spiele" nicht → lieber nichts zeigen.
        if community.usesScoringRules { return nil }

        let allBets = await loadAllCommunityBets(communityId: cid)
        guard !allBets.isEmpty else { return nil }

        let matchDict = await loadFixtures(
            leagues: Array(community.activeLeagues),
            betFixtureIds: Set(allBets.map { $0.fixtureId }))
        guard !matchDict.isEmpty else { return nil }

        var pointsPerUser: [String: Int] = [:]
        for bet in allBets {
            guard let match = matchDict[bet.fixtureId] else { continue }
            pointsPerUser[bet.userId, default: 0] += calcPoints(
                tip: (bet.homeGoals, bet.awayGoals), match: match)
        }
        let myPoints = pointsPerUser[myId] ?? 0
        let rank = pointsPerUser.values.filter { $0 > myPoints }.count + 1
        return CommunityRank(rank: rank, total: max(pointsPerUser.count, 1), points: myPoints)
    }

    /// Ränge für mehrere Communities auf einmal. `fetchAllSeasonFixtures` wird nur EINMAL
    /// pro eindeutiger Liga aufgerufen (nicht pro Community×Liga) → wenige API-Calls.
    static func batchRanks(for communities: [CommunityModel]) async -> [String: CommunityRank] {
        guard let myId = Auth.auth().currentUser?.uid else { return [:] }
        var result: [String: CommunityRank] = [:]

        // 1) Communities mit frischem Cache sofort lösen; sonst server-autoritative Scores lesen
        //    (1 günstiger Firestore-Read, KEINE API-Calls). Nur wenn beides fehlt → lokaler Fallback.
        var uncached: [CommunityModel] = []
        var neededLeagues = Set<String>()
        for c in communities {
            guard let cid = c.id else { continue }
            if let rankings = LeaderboardCache.shared.get(for: cid) {
                let myPoints = rankings.first(where: { $0.id == myId })?.totalPoints ?? 0
                result[cid] = CommunityRank(
                    rank: rankings.filter { $0.totalPoints > myPoints }.count + 1,
                    total: max(rankings.count, 1), points: myPoints)
            } else if let r = await serverRank(cid: cid, myId: myId) {
                result[cid] = r
            } else {
                uncached.append(c)
                for l in c.activeLeagues where LeagueMapper.getID(for: l) != 9999 {
                    neededLeagues.insert(l)
                }
            }
        }

        // 2) Bets aller uncached Communities laden (sequenziell) → Bet-FixtureIDs sammeln.
        var betsByCommunity: [String: [CommunityBet]] = [:]
        var allBetFixtureIds = Set<Int>()
        for c in uncached {
            guard let cid = c.id else { continue }
            let bets = await loadAllCommunityBets(communityId: cid)
            betsByCommunity[cid] = bets
            for b in bets { allBetFixtureIds.insert(b.fixtureId) }
        }

        // 3) Fixtures EINMAL laden (richtige Quelle je Liga + Supplement der getippten Fixtures).
        let matchDict = await loadFixtures(leagues: Array(neededLeagues), betFixtureIds: allBetFixtureIds)
        guard !matchDict.isEmpty else { return result }

        // 4) Restliche Communities aus dem geteilten matchDict berechnen.
        for c in uncached where !c.usesScoringRules {
            guard let cid = c.id, let bets = betsByCommunity[cid], !bets.isEmpty else { continue }
            var pointsPerUser: [String: Int] = [:]
            for bet in bets {
                guard let match = matchDict[bet.fixtureId] else { continue }
                pointsPerUser[bet.userId, default: 0] += calcPoints(
                    tip: (bet.homeGoals, bet.awayGoals), match: match)
            }
            let myPoints = pointsPerUser[myId] ?? 0
            result[cid] = CommunityRank(
                rank: pointsPerUser.values.filter { $0 > myPoints }.count + 1,
                total: max(pointsPerUser.count, 1), points: myPoints)
        }
        return result
    }

    /// Lädt Spielergebnisse für mehrere Ligen mit der jeweils zuverlässigen Quelle
    /// (identisch zu CommunityPunkteViewModel): Liga → Saison-Fixtures; KO/Turnier (WM) → date-range +
    /// current/upcoming; plus Supplement aller getippten Fixtures per ID (deckt WM-Endstände sicher ab).
    static func loadFixtures(leagues: [String], betFixtureIds: Set<Int>) async -> [Int: MatchData] {
        // 1. Juni = Frische-Saison-Stichtag (spiegelt Server SEASON_START): kein Mitzählen alter
        // 2025/26-Cup/KO-Spiele im Fallback; WM 2026 (ab 11. Juni) bleibt vollständig.
        let from = "\(APIConfig.currentSeason)-06-01"
        let to   = "\(APIConfig.currentSeason + 1)-06-30"
        var dict: [Int: MatchData] = [:]
        for league in Set(leagues) {
            let lid = LeagueMapper.getID(for: league)
            guard lid != 9999 else { continue }
            if LeagueMapper.getMaxMatchday(for: league) > 0 {
                for m in await api.fetchAllSeasonFixtures(for: lid) { dict[m.fixture.id] = m }
            } else {
                for m in await api.fetchMatchesByDateRange(for: lid, from: from, to: to) { dict[m.fixture.id] = m }
                for m in await api.fetchCurrentAndUpcomingMatches(for: lid) { dict[m.fixture.id] = m }
            }
        }
        // Supplement: getippte Fixtures, die FEHLEN oder im Cache noch nicht „finished" (stale NS) sind,
        // frisch per ID nachladen → überschreibt stale Werte (z. B. WM aus date-range). Beendete Fixtures
        // werden NICHT erneut geladen → wenige ID-Calls.
        let finished: Set<String> = ["FT", "AET", "PEN", "AWD", "WO"]
        let needFresh = betFixtureIds.filter { id in
            guard let m = dict[id] else { return true }
            return !finished.contains(m.fixture.status.short)
        }
        if !needFresh.isEmpty {
            for m in await api.fetchFixturesByIds(Array(needFresh)) { dict[m.fixture.id] = m }
        }
        return dict
    }

    /// Rang aus den server-autoritativen Match-Punkten (`communities/{cid}/scores`) — 1 Firestore-Read,
    /// keine API-Calls. nil, wenn die Cloud Function für diese Community noch nichts geschrieben hat.
    private static func serverRank(cid: String, myId: String) async -> CommunityRank? {
        guard let snap = try? await db.collection("communities").document(cid)
            .collection("scores").getDocuments(), !snap.documents.isEmpty else { return nil }
        var points: [String: Int] = [:]
        for doc in snap.documents where doc.documentID != "_meta" {
            let raw = doc.data()["matchPoints"]
            points[doc.documentID] = (raw as? Int) ?? Int((raw as? Double) ?? 0)
        }
        let myPoints = points[myId] ?? 0
        let rank = points.values.filter { $0 > myPoints }.count + 1
        return CommunityRank(rank: rank, total: max(points.count, 1), points: myPoints)
    }

    /// Eine Implementierung für alle: `BetManager` liest spicken-konform (eigene Tipps + fremde
    /// ab Anpfiff) statt die Collection ungefiltert zu ziehen.
    private static let betManager = BetManager()

    private static func loadAllCommunityBets(communityId: String) async -> [CommunityBet] {
        await betManager.loadAllCommunityBets(communityId: communityId)
    }

    private static func calcPoints(tip: (home: Int, away: Int), match: MatchData) -> Int {
        let live: Set<String> = ["1H","2H","HT","ET","P","LIVE"]
        let done: Set<String> = ["FT","AET","PEN","AWD","WO"]
        let s = match.fixture.status.short
        guard live.contains(s) || done.contains(s) else { return 0 }
        let aH = match.goals.home ?? -1
        let aA = match.goals.away ?? -1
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
}
