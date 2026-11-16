//
//  CompareTipsView.swift
//  One Kick
//
//  Spiel-zentrierter Tipp-Vergleich: für ein Spiel der Community sieht man auf einen Blick,
//  wie alle Mitglieder getippt haben + ihre (Live-)Punkte. Mit ◄ ► durch alle getippten
//  Spiele springen (aktuellstes zuerst: Live, dann gespielte neueste zuerst).
//

import SwiftUI
import FirebaseAuth

struct CompareRow: Identifiable {
    let id: String          // uid
    let rank: Int           // Platz in der Community-Rangliste (1-basiert); 0 = ohne Rang
    let name: String
    let tip: (home: Int, away: Int)?
    let points: Int
    var isMe: Bool = false
}

@MainActor
final class CompareTipsViewModel: ObservableObject {
    @Published var games: [MatchData] = []
    @Published var isLoading = true

    private let community: CommunityModel
    private let rankedUserIds: [String]
    private var betsByFixture: [Int: [CommunityBet]] = [:]
    private var names: [String: String] = [:]

    private let betManager = BetManager()
    private let api = APIFootballService()
    private let liveStatuses: Set<String> = ["1H", "2H", "HT", "ET", "P", "LIVE", "BT", "SUSP", "INT"]
    private let notStarted: Set<String> = ["NS", "TBD", "PST"]

    init(community: CommunityModel, rankedUserIds: [String]) {
        self.community = community
        self.rankedUserIds = rankedUserIds
    }

    func isLive(_ match: MatchData) -> Bool { liveStatuses.contains(match.fixture.status.short) }

    func load() async {
        guard let cid = community.id else { isLoading = false; return }
        async let namesTask = betManager.memberNames(memberIds: community.memberIds)
        let bets = await betManager.loadAllCommunityBets(communityId: cid)

        var byFixture: [Int: [CommunityBet]] = [:]
        for b in bets { byFixture[b.fixtureId, default: []].append(b) }
        betsByFixture = byFixture

        let fixtureIds = Array(Set(bets.map { $0.fixtureId }))
        let matches = await api.fetchFixturesByIds(fixtureIds)

        // Nur angepfiffene Spiele (Live + gespielt); kommende raus = Spicken-Schutz.
        let started = matches.filter { !notStarted.contains($0.fixture.status.short) }
        games = sortCurrentFirst(started)
        names = await namesTask
        isLoading = false
    }

    /// Aktuellstes zuerst: Live (chronologisch), dann gespielte nach Datum absteigend (neuestes zuerst).
    private func sortCurrentFirst(_ matches: [MatchData]) -> [MatchData] {
        matches.sorted { a, b in
            let aLive = isLive(a), bLive = isLive(b)
            if aLive != bLive { return aLive }
            return aLive ? a.fixture.date < b.fixture.date : a.fixture.date > b.fixture.date
        }
    }

    /// Tabelle für ein Spiel: alle Mitglieder **in Reihenfolge der Community-Rangliste**
    /// (Mitglieder ohne Rang ans Ende), mit Tipp + (Live-)Punkten; eigener Eintrag markiert.
    func rows(for match: MatchData) -> [CompareRow] {
        let myUid = Auth.auth().currentUser?.uid
        let betByUid = Dictionary(
            (betsByFixture[match.fixture.id] ?? []).map { ($0.userId, $0) },
            uniquingKeysWith: { a, _ in a }
        )
        let rankIndex = Dictionary(uniqueKeysWithValues: rankedUserIds.enumerated().map { ($0.element, $0.offset) })

        let ordered = community.memberIds.sorted { a, b in
            switch (rankIndex[a], rankIndex[b]) {
            case let (x?, y?): return x < y
            case (_?, nil):    return true
            case (nil, _?):    return false
            default:           return (names[a] ?? a).localizedCompare(names[b] ?? b) == .orderedAscending
            }
        }

        return ordered.map { uid -> CompareRow in
            let rank = rankIndex[uid].map { $0 + 1 } ?? 0
            let name = names[uid] ?? String(uid.prefix(8))
            if let b = betByUid[uid] {
                let tip = (home: b.homeGoals, away: b.awayGoals)
                return CompareRow(id: uid, rank: rank, name: name, tip: tip,
                                  points: tipPoints(tip: tip, match: match), isMe: uid == myUid)
            }
            return CompareRow(id: uid, rank: rank, name: name, tip: nil, points: 0, isMe: uid == myUid)
        }
    }
}

struct CompareTipsView: View {
    let community: CommunityModel
    var focusFixtureId: Int? = nil

    @Environment(\.dismiss) var dismiss
    @ObservedObject private var lm = LanguageManager.shared
    @StateObject private var viewModel: CompareTipsViewModel
    @State private var index = 0

    init(community: CommunityModel, rankedUserIds: [String], focusFixtureId: Int? = nil) {
        self.community = community
        self.focusFixtureId = focusFixtureId
        _viewModel = StateObject(wrappedValue: CompareTipsViewModel(community: community, rankedUserIds: rankedUserIds))
    }

    private var currentMatch: MatchData? {
        guard viewModel.games.indices.contains(index) else { return nil }
        return viewModel.games[index]
    }

    var body: some View {
        ZStack {
            Color.oneKickBlack.ignoresSafeArea()

            VStack(spacing: 0) {
                header

                if viewModel.isLoading {
                    Spacer()
                    ProgressView().tint(.oneKickNeon)
                    Spacer()
                } else if viewModel.games.isEmpty {
                    emptyState
                } else if let match = currentMatch {
                    navigator(match: match)
                    ScrollView {
                        matchHeader(match)
                        tipsTable(match)
                        Spacer(minLength: 40)
                    }
                }
            }
        }
        .task {
            await viewModel.load()
            if let fid = focusFixtureId,
               let i = viewModel.games.firstIndex(where: { $0.fixture.id == fid }) {
                index = i
            }
        }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in
            guard let m = currentMatch, viewModel.isLive(m) else { return }
            Task { await viewModel.load() }
        }
    }

    // MARK: - Header

    private var header: some View {
        ZStack {
            HStack {
                Button(lm.t("action.close")) { dismiss() }.foregroundColor(.oneKickNeon)
                Spacer()
            }
            Text(lm.t("compare.title")).font(.headline).bold().foregroundColor(.white)
        }
        .padding(.horizontal).padding(.top, 14).padding(.bottom, 12)
    }

    private func navigator(match: MatchData) -> some View {
        HStack(spacing: 16) {
            Button(action: { if index > 0 { index -= 1 } }) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(index > 0 ? .oneKickNeon : .gray.opacity(0.4))
                    .frame(width: 38, height: 38)
                    .background(Color.oneKickDarkGray).clipShape(Circle())
            }
            .disabled(index <= 0)

            Spacer()
            Text("\(index + 1) / \(viewModel.games.count)")
                .font(.system(size: 12, weight: .bold)).foregroundColor(.gray)
            Spacer()

            Button(action: { if index < viewModel.games.count - 1 { index += 1 } }) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(index < viewModel.games.count - 1 ? .oneKickNeon : .gray.opacity(0.4))
                    .frame(width: 38, height: 38)
                    .background(Color.oneKickDarkGray).clipShape(Circle())
            }
            .disabled(index >= viewModel.games.count - 1)
        }
        .padding(.horizontal, 16).padding(.bottom, 10)
    }

    private func matchHeader(_ match: MatchData) -> some View {
        let live = viewModel.isLive(match)
        let h = match.goals.home.map(String.init) ?? "-"
        let a = match.goals.away.map(String.init) ?? "-"
        return VStack(spacing: 8) {
            Text(match.league.name)
                .font(.system(size: 10, weight: .semibold)).foregroundColor(.gray)
            HStack {
                Text(teamLabel(match.teams.home.name, leagueId: match.league.id))
                    .font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                    .frame(maxWidth: .infinity).lineLimit(2).minimumScaleFactor(0.6).multilineTextAlignment(.center)
                VStack(spacing: 2) {
                    if live {
                        HStack(spacing: 4) {
                            Circle().fill(Color.red).frame(width: 6, height: 6)
                            Text("LIVE").font(.system(size: 9, weight: .black)).foregroundColor(.red)
                        }
                    }
                    Text("\(h) : \(a)").font(.system(size: 24, weight: .black)).foregroundColor(.white)
                    if match.fixture.status.short == "HT" {
                        Text(lm.t("live.ht")).font(.system(size: 10, weight: .bold)).foregroundColor(.gray)
                    } else if live, let e = match.fixture.status.elapsed {
                        Text("\(e)'").font(.system(size: 10, weight: .bold)).foregroundColor(.gray)
                    }
                }
                .frame(width: 80)
                Text(teamLabel(match.teams.away.name, leagueId: match.league.id))
                    .font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                    .frame(maxWidth: .infinity).lineLimit(2).minimumScaleFactor(0.6).multilineTextAlignment(.center)
            }
        }
        .padding(14)
        .background(Color.oneKickDarkGray)
        .cornerRadius(14)
        .padding(.horizontal, 16)
    }

    private func tipsTable(_ match: MatchData) -> some View {
        let rows = viewModel.rows(for: match)
        return VStack(spacing: 0) {
            // Spaltenüberschriften
            HStack(spacing: 10) {
                Text(lm.t("compare.colRank")).frame(width: 30, alignment: .leading)
                Text(lm.t("compare.colUser")).frame(maxWidth: .infinity, alignment: .leading)
                Text(lm.t("compare.colTip")).frame(width: 48)
                Text(lm.t("compare.colPoints")).frame(width: 40, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .bold))
            .foregroundColor(.gray)
            .padding(.horizontal, 16).padding(.vertical, 9)

            Divider().background(Color.white.opacity(0.08))

            ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                HStack(spacing: 10) {
                    Text(row.rank > 0 ? "\(row.rank)" : "–")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.gray)
                        .frame(width: 30, alignment: .leading)
                    Text(row.name)
                        .font(.system(size: 14, weight: row.isMe ? .bold : .medium))
                        .foregroundColor(row.isMe ? .oneKickNeon : .white)
                        .lineLimit(1)
                    Spacer()
                    Text(row.tip.map { "\($0.home):\($0.away)" } ?? lm.t("compare.noTip"))
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(row.tip == nil ? .gray.opacity(0.5) : .white)
                        .frame(width: 48)
                    Text(row.tip == nil ? "–" : "\(row.points)")
                        .font(.system(size: 14, weight: .black))
                        .foregroundColor(row.tip == nil ? .gray.opacity(0.5) : .oneKickNeon)
                        .frame(width: 40, alignment: .trailing)
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
                if idx < rows.count - 1 {
                    Divider().background(Color.white.opacity(0.06)).padding(.leading, 16)
                }
            }
        }
        .background(Color.oneKickDarkGray.opacity(0.6))
        .cornerRadius(14)
        .padding(.horizontal, 16).padding(.top, 12)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "list.bullet.rectangle").font(.system(size: 40)).foregroundColor(.gray)
            Text(lm.t("compare.noGames"))
                .font(.subheadline).foregroundColor(.gray).multilineTextAlignment(.center)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 32)
    }

    private func teamLabel(_ name: String, leagueId: Int) -> String {
        nationalTeamLeagueIDs.contains(leagueId) ? teamNameWithFlag(name) : localizedTeamName(name)
    }
}
