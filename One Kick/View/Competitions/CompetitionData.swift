//
//  CompetitionData.swift
//  One Kick
//
//  Daten für den Bereich „Wettbewerbe": Bestenlisten direkt über den Proxy (Torjäger, Vorlagen, Karten),
//  vom Server vorberechnete Daten aus Firestore (Spielerstatistiken, Elf des Spieltags, Historie,
//  Job `publishLeagueInsights`) und der Tipp-Trend aus den Community-Tipps.
//

import FirebaseAuth
import FirebaseFirestore
import Foundation

// MARK: - Modelle

struct StatPlayer: Identifiable, Hashable {
    let id: Int
    let name: String
    let team: String
    let photo: String
    /// Hauptwert der Liste (Tore, Vorlagen, Bewertung, Einsätze …).
    let value: Double
    let games: Int
    /// Zusatzinfo, z. B. „12 Paraden · 8 Gegentore".
    var detail: String? = nil

    var valueText: String {
        value.rounded() == value ? "\(Int(value))" : String(format: "%.2f", value)
    }
}

struct TeamOfMatchday {
    struct Player: Identifiable {
        let id: Int
        let name: String
        let team: String
        let pos: String
        let rating: Double
    }
    let matchday: Int
    let players: [Player]
}

struct HistoryEntry: Identifiable {
    var id: Int { season }
    let season: Int
    let label: String
    let champion: String
    let runnerUp: String?
}

/// Verteilung der Community-Tipps auf ein Spiel (nur nach Anpfiff sichtbar).
struct TipTrend {
    let home: Int
    let draw: Int
    let away: Int
    var total: Int { home + draw + away }
    func percent(_ n: Int) -> Int { total == 0 ? 0 : Int((Double(n) / Double(total) * 100).rounded()) }
}

enum StatCategory: String, CaseIterable, Identifiable {
    case scorers, assists, points, rating, appearances, goalkeepers, cards, yellow, red
    var id: String { rawValue }

    var titleKey: String { "comp.stat.\(rawValue)" }
    var icon: String {
        switch self {
        case .scorers: return "soccerball"
        case .assists: return "arrow.turn.up.right"
        case .points: return "plus.circle"
        case .rating: return "star.fill"
        case .appearances: return "figure.run"
        case .goalkeepers: return "hand.raised.fill"
        case .cards: return "rectangle.stack.fill"
        case .yellow: return "rectangle.portrait.fill"
        case .red: return "rectangle.portrait.fill"
        }
    }
    /// Aus den Server-Daten (`leagueStats`) statt direkt über die API.
    var fromServer: Bool { [.rating, .appearances, .goalkeepers].contains(self) }
}

// MARK: - Laden

@MainActor
final class CompetitionDataStore: ObservableObject {
    static let shared = CompetitionDataStore()

    private let api = APIFootballService()
    private let db = Firestore.firestore()

    private var statCache: [String: (players: [StatPlayer], date: Date)] = [:]
    private var serverStats: [Int: (data: [String: Any], date: Date)] = [:]

    // MARK: Bestenlisten

    func players(for category: StatCategory, leagueId: Int) async -> [StatPlayer] {
        let key = "\(leagueId)|\(category.rawValue)"
        if let c = statCache[key], Date().timeIntervalSince(c.date) < 3600 { return c.players }
        let result: [StatPlayer]
        switch category {
        case .scorers: result = await topList("topscorers", leagueId: leagueId) { $0.goals }
        case .assists: result = await topList("topassists", leagueId: leagueId) { $0.assists }
        case .yellow: result = await topList("topyellowcards", leagueId: leagueId) { $0.yellow }
        case .red: result = await topList("topredcards", leagueId: leagueId) { $0.red }
        case .points:
            // Scorer = Tore + Vorlagen aus beiden Bestenlisten (deckt alle Spitzenspieler ab).
            let g = await rawTopList("topscorers", leagueId: leagueId)
            let a = await rawTopList("topassists", leagueId: leagueId)
            result = Self.combine(g + a) { $0.goals + $0.assists }
        case .cards:
            let y = await rawTopList("topyellowcards", leagueId: leagueId)
            let r = await rawTopList("topredcards", leagueId: leagueId)
            result = Self.combine(y + r) { $0.yellow + $0.red }
        case .rating, .appearances, .goalkeepers:
            result = await serverList(category, leagueId: leagueId)
        }
        if !result.isEmpty { statCache[key] = (result, Date()) }
        return result
    }

    private struct RawRow {
        let id: Int, name: String, team: String, photo: String
        let games: Int, goals: Int, assists: Int, yellow: Int, red: Int
    }

    private func rawTopList(_ endpoint: String, leagueId: Int) async -> [RawRow] {
        let season = LeagueMapper.getSeason(for: leagueId)
        guard let url = URL(string: "\(APIFootballService.proxyBaseURL)/players/\(endpoint)?league=\(leagueId)&season=\(season)"),
              let data = try? await api.performRequest(url: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = json["response"] as? [[String: Any]] else { return [] }
        return response.compactMap { row in
            guard let p = row["player"] as? [String: Any], let id = p["id"] as? Int else { return nil }
            let stats = (row["statistics"] as? [[String: Any]])?.first ?? [:]
            func num(_ group: String, _ key: String) -> Int {
                ((stats[group] as? [String: Any])?[key] as? Int) ?? 0
            }
            return RawRow(id: id, name: p["name"] as? String ?? "", team: localizedTeamName(
                            ((stats["team"] as? [String: Any])?["name"] as? String) ?? ""),
                          photo: p["photo"] as? String ?? "",
                          games: num("games", "appearences"), goals: num("goals", "total"),
                          assists: num("goals", "assists"), yellow: num("cards", "yellow"), red: num("cards", "red"))
        }
    }

    private func topList(_ endpoint: String, leagueId: Int, value: (RawRow) -> Int) async -> [StatPlayer] {
        Self.combine(await rawTopList(endpoint, leagueId: leagueId), value: value)
    }

    private static func combine(_ rows: [RawRow], value: (RawRow) -> Int) -> [StatPlayer] {
        var seen = Set<Int>()
        return rows.filter { seen.insert($0.id).inserted }
            .map { StatPlayer(id: $0.id, name: $0.name, team: $0.team, photo: $0.photo,
                              value: Double(value($0)), games: $0.games) }
            .filter { $0.value > 0 }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.games < $1.games }
            .prefix(20).map { $0 }
    }

    private func serverList(_ category: StatCategory, leagueId: Int) async -> [StatPlayer] {
        let doc: [String: Any]
        if let c = serverStats[leagueId], Date().timeIntervalSince(c.date) < 3600 {
            doc = c.data
        } else {
            guard let d = try? await db.collection("leagueStats").document("\(leagueId)").getDocument().data()
            else { return [] }
            serverStats[leagueId] = (d, Date())
            doc = d
        }
        let field: String
        switch category {
        case .rating: field = "topRated"
        case .appearances: field = "appearances"
        default: field = "goalkeepers"
        }
        let lm = LanguageManager.shared
        return (doc[field] as? [[String: Any]] ?? []).compactMap { p in
            guard let id = (p["id"] as? NSNumber)?.intValue else { return nil }
            var detail: String? = nil
            if category == .goalkeepers {
                let saves = (p["saves"] as? NSNumber)?.intValue ?? 0
                let conceded = (p["conceded"] as? NSNumber)?.intValue ?? 0
                detail = String(format: lm.t("comp.gkDetail"), saves, conceded)
            }
            return StatPlayer(id: id, name: p["name"] as? String ?? "",
                              team: localizedTeamName(p["team"] as? String ?? ""),
                              photo: p["photo"] as? String ?? "",
                              value: (p["value"] as? NSNumber)?.doubleValue ?? 0,
                              games: (p["games"] as? NSNumber)?.intValue ?? 0, detail: detail)
        }
    }

    // MARK: Elf des Spieltags / Historie

    func teamOfMatchday(leagueId: Int) async -> TeamOfMatchday? {
        guard let d = try? await db.collection("teamOfMatchday").document("\(leagueId)").getDocument().data(),
              let raw = d["players"] as? [[String: Any]], !raw.isEmpty else { return nil }
        let players = raw.compactMap { p -> TeamOfMatchday.Player? in
            guard let id = (p["id"] as? NSNumber)?.intValue else { return nil }
            return .init(id: id, name: p["name"] as? String ?? "",
                         team: localizedTeamName(p["team"] as? String ?? ""),
                         pos: p["pos"] as? String ?? "M",
                         rating: (p["rating"] as? NSNumber)?.doubleValue ?? 0)
        }
        return TeamOfMatchday(matchday: (d["matchday"] as? NSNumber)?.intValue ?? 0, players: players)
    }

    func history(leagueId: Int) async -> [HistoryEntry] {
        guard let d = try? await db.collection("leagueHistory").document("\(leagueId)").getDocument().data()
        else { return [] }
        return (d["entries"] as? [[String: Any]] ?? []).compactMap { e in
            guard let season = (e["season"] as? NSNumber)?.intValue,
                  let champ = e["champion"] as? String else { return nil }
            return HistoryEntry(season: season, label: e["label"] as? String ?? "\(season)",
                                champion: localizedTeamName(champ),
                                runnerUp: (e["runnerUp"] as? String).map(localizedTeamName))
        }
        .sorted { $0.season > $1.season }
    }

    // MARK: Tipp-Trend

    /// Tipps aller Mitglieder deiner Communities mit diesem Wettbewerb auf die bereits angepfiffenen Spiele.
    /// Je Nutzer und Spiel zählt ein Tipp (bei Tipps in mehreren Communities der erste).
    func tipTrends(for matches: [MatchData], communities: [CommunityModel]) async -> [Int: TipTrend] {
        let iso = ISO8601DateFormatter()
        let cutoff = BetManager.foreignBetsCutoff
        let started = matches.filter { (iso.date(from: $0.fixture.date) ?? .distantFuture) <= cutoff }
        guard let leagueId = started.first?.league.id,
              let from = started.compactMap({ iso.date(from: $0.fixture.date) }).min() else { return [:] }
        let ids = Set(started.map(\.fixture.id))
        let relevant = communities.filter { c in
            c.id != nil && c.activeLeagues.contains { LeagueMapper.getID(for: $0) == leagueId }
        }

        var tipByUserFixture: [String: (Int, Int)] = [:]
        for c in relevant {
            guard let cid = c.id else { continue }
            let snap = try? await db.collection("communities").document(cid).collection("bets")
                .whereField("kickoff", isGreaterThanOrEqualTo: Timestamp(date: from))
                .whereField("kickoff", isLessThanOrEqualTo: Timestamp(date: cutoff))
                .getDocuments()
            for doc in snap?.documents ?? [] {
                let d = doc.data()
                guard let uid = d["userId"] as? String,
                      let fid = (d["fixtureId"] as? NSNumber)?.intValue, ids.contains(fid),
                      let h = (d["homeGoals"] as? NSNumber)?.intValue,
                      let a = (d["awayGoals"] as? NSNumber)?.intValue else { continue }
                let key = "\(fid)_\(uid)"
                if tipByUserFixture[key] == nil { tipByUserFixture[key] = (h, a) }
            }
        }

        var out: [Int: (h: Int, d: Int, a: Int)] = [:]
        for (key, tip) in tipByUserFixture {
            guard let fid = Int(key.split(separator: "_").first ?? "") else { continue }
            var t = out[fid] ?? (0, 0, 0)
            if tip.0 > tip.1 { t.h += 1 } else if tip.0 == tip.1 { t.d += 1 } else { t.a += 1 }
            out[fid] = t
        }
        return out.mapValues { TipTrend(home: $0.h, draw: $0.d, away: $0.a) }
    }
}
