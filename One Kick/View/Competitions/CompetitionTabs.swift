//
//  CompetitionTabs.swift
//  One Kick
//
//  Reiter Statistiken, Elf des Spieltags und Historie im Bereich „Wettbewerbe".
//

import SwiftUI

// MARK: - Statistiken

struct CompetitionStatsView: View {
    let leagueId: Int
    @ObservedObject private var lm = LanguageManager.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(StatCategory.allCases) { cat in
                    NavigationLink(destination: StatListView(leagueId: leagueId, category: cat)) {
                        HStack(spacing: 12) {
                            Image(systemName: cat.icon)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(iconColor(cat))
                                .frame(width: 28)
                            Text(lm.t(cat.titleKey))
                                .font(.system(size: 15, weight: .bold)).foregroundColor(.white)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.bold()).foregroundColor(.gray)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 13)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.oneKickDarkGray))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.06), lineWidth: 1))
                    }
                }
            }
            .padding(16)
        }
    }

    private func iconColor(_ c: StatCategory) -> Color {
        switch c {
        case .yellow: return .yellow
        case .red: return .red
        default: return .oneKickNeon
        }
    }
}

struct StatListView: View {
    let leagueId: Int
    let category: StatCategory
    @ObservedObject private var lm = LanguageManager.shared
    @State private var players: [StatPlayer] = []
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView().tint(.oneKickNeon)
            } else if players.isEmpty {
                Text(lm.t(category.fromServer ? "comp.noDataYet" : "comp.noData"))
                    .font(.subheadline).foregroundColor(.gray)
                    .multilineTextAlignment(.center).padding(32)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(players.enumerated()), id: \.element.id) { i, p in
                            row(rank: rank(at: i), p)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.oneKickBlack.ignoresSafeArea())
        .navigationTitle(lm.t(category.titleKey))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            players = await CompetitionDataStore.shared.players(for: category, leagueId: leagueId)
            isLoading = false
        }
    }

    /// Gleicher Wert → gleicher Platz.
    private func rank(at i: Int) -> Int {
        var r = i
        while r > 0 && players[r - 1].value == players[i].value { r -= 1 }
        return r + 1
    }

    private func row(rank: Int, _ p: StatPlayer) -> some View {
        HStack(spacing: 12) {
            Text("\(rank)")
                .font(.system(size: 14, weight: .black))
                .foregroundColor(Color.rankColor(rank))
                .frame(width: 26)
            AsyncImage(url: URL(string: p.photo)) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                Color.oneKickBlack
            }
            .frame(width: 34, height: 34)
            .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.system(size: 14, weight: .bold)).foregroundColor(.white).lineLimit(1)
                Text(p.detail.map { "\(p.team) · \($0)" } ?? "\(p.team) · \(String(format: lm.t("comp.games"), p.games))")
                    .font(.system(size: 11)).foregroundColor(.gray).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(p.valueText)
                .font(.system(size: 17, weight: .black)).foregroundColor(.oneKickNeon)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.oneKickDarkGray))
    }
}

// MARK: - Elf des Spieltags

struct TeamOfMatchdayView: View {
    let leagueId: Int
    @ObservedObject private var lm = LanguageManager.shared
    @State private var team: TeamOfMatchday?
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView().tint(.oneKickNeon)
            } else if let team, !team.players.isEmpty {
                ScrollView {
                    VStack(spacing: 12) {
                        Text(String(format: lm.t("comp.teamOfMatchday"), team.matchday))
                            .font(.system(size: 15, weight: .bold)).foregroundColor(.white)
                        pitch(team)
                        Text(lm.t("comp.teamHint")).font(.caption2).foregroundColor(.gray)
                    }
                    .padding(16)
                }
            } else {
                Text(lm.t("comp.noDataYet"))
                    .font(.subheadline).foregroundColor(.gray)
                    .multilineTextAlignment(.center).padding(32)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            team = await CompetitionDataStore.shared.teamOfMatchday(leagueId: leagueId)
            isLoading = false
        }
    }

    /// 4-3-3 auf einem Spielfeld: Sturm oben, Tor unten.
    private func pitch(_ team: TeamOfMatchday) -> some View {
        let lines = ["F", "M", "D", "G"].map { pos in team.players.filter { $0.pos == pos } }
        return VStack(spacing: 18) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(spacing: 6) {
                    ForEach(line) { player in
                        playerChip(player).frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .padding(.vertical, 22).padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 18)
                .fill(LinearGradient(colors: [Color(red: 0.06, green: 0.22, blue: 0.1), Color(red: 0.04, green: 0.15, blue: 0.07)],
                                     startPoint: .top, endPoint: .bottom))
        )
        .overlay(
            ZStack {
                RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.15), lineWidth: 1)
                Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1)
                Circle().stroke(Color.white.opacity(0.12), lineWidth: 1).frame(width: 70, height: 70)
            }
        )
    }

    private func playerChip(_ p: TeamOfMatchday.Player) -> some View {
        VStack(spacing: 3) {
            Text(String(format: "%.1f", p.rating))
                .font(.system(size: 12, weight: .black)).foregroundColor(.black)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Capsule().fill(Color.oneKickNeon))
            Text(p.name.split(separator: " ").last.map(String.init) ?? p.name)
                .font(.system(size: 11, weight: .bold)).foregroundColor(.white)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(p.team)
                .font(.system(size: 9)).foregroundColor(.white.opacity(0.6))
                .lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

// MARK: - Historie

struct CompetitionHistoryView: View {
    let leagueId: Int
    @ObservedObject private var lm = LanguageManager.shared
    @State private var entries: [HistoryEntry] = []
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView().tint(.oneKickNeon)
            } else if entries.isEmpty {
                Text(lm.t("comp.noDataYet"))
                    .font(.subheadline).foregroundColor(.gray)
                    .multilineTextAlignment(.center).padding(32)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(entries) { e in
                            HStack(spacing: 12) {
                                Text(e.label)
                                    .font(.system(size: 13, weight: .bold)).foregroundColor(.gray)
                                    .frame(width: 64, alignment: .leading)
                                Image(systemName: "trophy.fill").font(.system(size: 13)).foregroundColor(.yellow)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(e.champion)
                                        .font(.system(size: 15, weight: .bold)).foregroundColor(.white).lineLimit(1)
                                    if let r = e.runnerUp {
                                        Text(String(format: lm.t("comp.finalVs"), r))
                                            .font(.system(size: 11)).foregroundColor(.gray).lineLimit(1)
                                    }
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.oneKickDarkGray))
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            entries = await CompetitionDataStore.shared.history(leagueId: leagueId)
            isLoading = false
        }
    }
}
