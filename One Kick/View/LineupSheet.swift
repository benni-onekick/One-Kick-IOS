//
//  LineupSheet.swift
//  One Kick
//

import SwiftUI

struct LineupSheet: View {
    let match: MatchData

    @Environment(\.dismiss) var dismiss
    @State private var lineups: [TeamLineup] = []
    @State private var stats: [Int: PlayerMatchStat] = [:]
    @State private var isLoading = true
    @State private var selectedTab = 0

    private let service = APIFootballService()
    private var isStarted: Bool { !["NS", "TBD"].contains(match.fixture.status.short) }
    private var isLive: Bool { ["1H","2H","HT","ET","P","LIVE"].contains(match.fixture.status.short) }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.oneKickBlack.ignoresSafeArea()

                if isLoading {
                    ProgressView().tint(.oneKickNeon)
                } else if lineups.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "person.3.fill")
                            .font(.system(size: 40)).foregroundColor(.gray)
                        Text(LanguageManager.shared.t("lineup.notAvailable"))
                            .font(.headline).foregroundColor(.white)
                        Text(LanguageManager.shared.t("lineup.notAvailableDesc"))
                            .font(.caption).foregroundColor(.gray)
                            .multilineTextAlignment(.center).padding(.horizontal, 32)
                    }
                } else {
                    VStack(spacing: 0) {
                        // Team-Tabs
                        HStack(spacing: 6) {
                            ForEach(lineups.indices, id: \.self) { i in
                                Button(action: {
                                    HapticManager.instance.impact(style: .light)
                                    withAnimation(.easeInOut(duration: 0.2)) { selectedTab = i }
                                }) {
                                    HStack(spacing: 6) {
                                        Text(localizedTeamName(lineups[i].team.name))
                                            .font(.system(size: 12, weight: .bold))
                                            .lineLimit(1)
                                            .foregroundColor(selectedTab == i ? .black : .gray)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(selectedTab == i ? Color.oneKickNeon : Color.oneKickDarkGray.opacity(0.6))
                                    .cornerRadius(22)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)

                        // Aufstellung des gewählten Teams
                        ScrollView {
                            VStack(spacing: 24) {
                                if selectedTab < lineups.count {
                                    LineupTeamSection(lineup: lineups[selectedTab], stats: stats)
                                }
                                Spacer(minLength: 40)
                            }
                            .padding(.top, 8)
                        }
                    }
                }
            }
            .navigationTitle(LanguageManager.shared.t("tipping.lineup"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(LanguageManager.shared.t("action.close")) { dismiss() }
                        .foregroundColor(.oneKickNeon)
                }
            }
        }
        .task {
            lineups = await service.fetchLineups(for: match.fixture.id)
            isLoading = false
            // Nach Anpfiff zusätzlich Spielernoten/-statistiken laden
            if isStarted {
                stats = await service.fetchPlayerStats(for: match.fixture.id, isLive: isLive)
            }
        }
    }
}

struct LineupTeamSection: View {
    let lineup: TeamLineup
    var stats: [Int: PlayerMatchStat] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(localizedTeamName(lineup.team.name))
                        .font(.system(size: 15, weight: .bold)).foregroundColor(.white)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    if let formation = lineup.formation {
                        Text(formation)
                            .font(.caption).foregroundColor(.oneKickNeon)
                    }
                }

                Spacer()

                if let coach = lineup.coach {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(LanguageManager.shared.t("lineup.coach"))
                            .font(.system(size: 10)).foregroundColor(.gray)
                        Text(coach.name)
                            .font(.system(size: 11, weight: .medium)).foregroundColor(.white)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 20)

            if !lineup.startXI.isEmpty {
                Text(LanguageManager.shared.t("lineup.startingXI"))
                    .font(.system(size: 10, weight: .bold)).foregroundColor(.gray)
                    .tracking(1)
                    .padding(.horizontal, 20).padding(.bottom, 2)

                if LineupPitchView.hasGrid(lineup) {
                    // Feld-Darstellung nach Formation
                    LineupPitchView(lineup: lineup, stats: stats)
                } else {
                    // Fallback: Liste, wenn keine Grid-Positionen vorliegen
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lineup.startXI.enumerated()), id: \.element.player.id) { i, wrapper in
                            LineupPlayerRow(player: wrapper.player, isSubstitute: false,
                                            stat: stats[wrapper.player.id])
                            if i < lineup.startXI.count - 1 {
                                Divider().background(Color.white.opacity(0.06)).padding(.leading, 20)
                            }
                        }
                    }
                    .background(Color.oneKickDarkGray.opacity(0.6))
                    .cornerRadius(14)
                    .padding(.horizontal, 16)
                }
            }

            if !lineup.substitutes.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text(LanguageManager.shared.t("lineup.substitutes"))
                        .font(.system(size: 10, weight: .bold)).foregroundColor(.gray)
                        .tracking(1)
                        .padding(.horizontal, 20).padding(.bottom, 6)

                    ForEach(Array(lineup.substitutes.enumerated()), id: \.element.player.id) { i, wrapper in
                        LineupPlayerRow(player: wrapper.player, isSubstitute: true,
                                        stat: stats[wrapper.player.id])
                        if i < lineup.substitutes.count - 1 {
                            Divider().background(Color.white.opacity(0.06)).padding(.leading, 20)
                        }
                    }
                }
                .background(Color.oneKickDarkGray.opacity(0.3))
                .cornerRadius(14)
                .padding(.horizontal, 16)
            }
        }
    }
}

// MARK: - Feld-Darstellung (Formation)

/// Farbcodierung der Spielernote.
func ratingColor(_ rating: Double) -> Color {
    switch rating {
    case ..<6:   return Color(red: 0.80, green: 0.25, blue: 0.25)
    case 6..<7:  return Color(red: 0.85, green: 0.55, blue: 0.20)
    case 7..<8:  return Color(red: 0.30, green: 0.65, blue: 0.35)
    default:     return Color(red: 0.15, green: 0.75, blue: 0.35)
    }
}

struct LineupPitchView: View {
    let lineup: TeamLineup
    var stats: [Int: PlayerMatchStat] = [:]   // Spieler-ID → Note/Tore/Vorlagen/Karten (nach Anpfiff)

    /// Startelf nach Reihe (grid "row:col") gruppiert; Reihe 1 = Torwart.
    private var rows: [[LineupPlayer]] {
        var byRow: [Int: [(col: Int, player: LineupPlayer)]] = [:]
        for w in lineup.startXI {
            guard let grid = w.player.grid,
                  let r = Int(grid.split(separator: ":").first.map(String.init) ?? ""),
                  let c = Int(grid.split(separator: ":").last.map(String.init) ?? "") else { continue }
            byRow[r, default: []].append((c, w.player))
        }
        return byRow.keys.sorted().map { r in
            byRow[r]!.sorted { $0.col < $1.col }.map { $0.player }
        }
    }

    /// true, wenn jeder Startelf-Spieler eine Grid-Position hat (sonst Fallback auf Liste).
    static func hasGrid(_ lineup: TeamLineup) -> Bool {
        !lineup.startXI.isEmpty && lineup.startXI.allSatisfy { ($0.player.grid?.isEmpty == false) }
    }

    var body: some View {
        ZStack {
            pitchBackground
            // Reihen von unten (Torwart) nach oben (Angriff)
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated().reversed()), id: \.offset) { _, line in
                    HStack(spacing: 0) {
                        ForEach(line) { player in
                            playerMarker(player)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 6)
        }
        .frame(height: 420)
        .cornerRadius(16)
        .padding(.horizontal, 16)
    }

    private var pitchBackground: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.15, green: 0.45, blue: 0.22),
                                    Color(red: 0.11, green: 0.37, blue: 0.18)],
                           startPoint: .top, endPoint: .bottom)
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                Path { p in
                    p.move(to: CGPoint(x: 0, y: h/2)); p.addLine(to: CGPoint(x: w, y: h/2))   // Mittellinie
                }.stroke(Color.white.opacity(0.18), lineWidth: 1)
                Circle()
                    .stroke(Color.white.opacity(0.18), lineWidth: 1)
                    .frame(width: w*0.28, height: w*0.28)
                    .position(x: w/2, y: h/2)
                // Strafräume oben/unten
                ForEach([0.0, 1.0], id: \.self) { top in
                    Rectangle()
                        .stroke(Color.white.opacity(0.18), lineWidth: 1)
                        .frame(width: w*0.5, height: h*0.12)
                        .position(x: w/2, y: top == 0 ? h*0.06 : h*0.94)
                }
            }
        }
    }

    @ViewBuilder
    private func playerMarker(_ player: LineupPlayer) -> some View {
        VStack(spacing: 3) {
            ZStack {
                Circle().fill(Color.black.opacity(0.35)).frame(width: 40, height: 40)
                if let url = URL(string: "https://media.api-sports.io/football/players/\(player.id).png") {
                    AsyncImage(url: url) { phase in
                        if let img = phase.image {
                            img.resizable().scaledToFill()
                                .frame(width: 40, height: 40).clipShape(Circle())
                        } else {
                            Text(player.number.map { "\($0)" } ?? "–")
                                .font(.system(size: 14, weight: .bold)).foregroundColor(.white)
                        }
                    }
                } else {
                    Text(player.number.map { "\($0)" } ?? "–")
                        .font(.system(size: 14, weight: .bold)).foregroundColor(.white)
                }
            }
            .overlay(Circle().stroke(Color.white.opacity(0.5), lineWidth: 1))
            .overlay(alignment: .bottomTrailing) {
                Text(player.number.map { "\($0)" } ?? "")
                    .font(.system(size: 9, weight: .black)).foregroundColor(.white)
                    .padding(3).background(Circle().fill(Color.black.opacity(0.7)))
                    .offset(x: 4, y: 4)
            }
            // Noten-Badge (oben links) nach Anpfiff
            .overlay(alignment: .topLeading) {
                if let r = stats[player.id]?.rating {
                    Text(String(format: "%.1f", r))
                        .font(.system(size: 9, weight: .black)).foregroundColor(.white)
                        .padding(.horizontal, 4).padding(.vertical, 2)
                        .background(Capsule().fill(ratingColor(r)))
                        .offset(x: -6, y: -4)
                }
            }
            // Tor/Vorlage/Karten (oben rechts)
            .overlay(alignment: .topTrailing) {
                playerEventIcons(stats[player.id])
                    .offset(x: 6, y: -4)
            }

            Text(shortPlayerName(player.name))
                .font(.system(size: 10, weight: .semibold)).foregroundColor(.white)
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 2)
                .background(Color.black.opacity(0.35))
                .cornerRadius(4)
        }
    }

    @ViewBuilder
    private func playerEventIcons(_ stat: PlayerMatchStat?) -> some View {
        if let s = stat {
            HStack(spacing: 2) {
                if s.red > 0 {
                    RoundedRectangle(cornerRadius: 1).fill(Color.red).frame(width: 7, height: 10)
                } else if s.yellow > 0 {
                    RoundedRectangle(cornerRadius: 1).fill(Color.yellow).frame(width: 7, height: 10)
                }
                if s.goals > 0 {
                    Image(systemName: "soccerball").font(.system(size: 9)).foregroundColor(.white)
                }
                if s.assists > 0 {
                    Image(systemName: "shoeprints.fill").font(.system(size: 8)).foregroundColor(.cyan)
                }
            }
        }
    }

    /// "Vinícius Júnior" → "V. Júnior"; einfache Kürzung für die Feldanzeige.
    private func shortPlayerName(_ name: String) -> String {
        let parts = name.split(separator: " ")
        guard parts.count > 1, let first = parts.first else { return name }
        return "\(first.prefix(1)). \(parts.dropFirst().joined(separator: " "))"
    }
}

struct LineupPlayerRow: View {
    let player: LineupPlayer
    let isSubstitute: Bool
    var stat: PlayerMatchStat? = nil

    private var positionColor: Color {
        guard !isSubstitute else { return .gray }
        switch player.pos {
        case "G": return .yellow
        case "D": return .blue
        case "M": return .green
        case "F": return .red
        default: return .gray
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(player.number.map { "\($0)" } ?? "–")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(positionColor)
                .frame(width: 24, alignment: .center)

            if let pos = player.pos {
                Text(pos)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(positionColor)
                    .frame(width: 18)
            }

            Text(player.name)
                .font(.system(size: 13, weight: isSubstitute ? .regular : .medium))
                .foregroundColor(isSubstitute ? .gray : .white)
                .lineLimit(1)

            Spacer()

            // Tor/Vorlage/Karten
            if let s = stat {
                HStack(spacing: 4) {
                    if s.red > 0 {
                        RoundedRectangle(cornerRadius: 1).fill(Color.red).frame(width: 8, height: 11)
                    } else if s.yellow > 0 {
                        RoundedRectangle(cornerRadius: 1).fill(Color.yellow).frame(width: 8, height: 11)
                    }
                    if s.goals > 0 {
                        HStack(spacing: 1) {
                            Image(systemName: "soccerball").font(.system(size: 10)).foregroundColor(.white)
                            if s.goals > 1 { Text("\(s.goals)").font(.system(size: 9, weight: .bold)).foregroundColor(.white) }
                        }
                    }
                    if s.assists > 0 {
                        HStack(spacing: 1) {
                            Image(systemName: "shoeprints.fill").font(.system(size: 9)).foregroundColor(.cyan)
                            if s.assists > 1 { Text("\(s.assists)").font(.system(size: 9, weight: .bold)).foregroundColor(.cyan) }
                        }
                    }
                }
            }

            // Note
            if let r = stat?.rating {
                Text(String(format: "%.1f", r))
                    .font(.system(size: 12, weight: .black)).foregroundColor(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(ratingColor(r)))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }
}
