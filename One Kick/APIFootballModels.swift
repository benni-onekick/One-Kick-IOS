//
//  APIFootballModels.swift
//  One Kick
//

import Foundation

struct APIFixturesResponse: Codable {
    let response: [MatchData]
    let paging: APIPaging?
}

struct APIPaging: Codable {
    let current: Int
    let total: Int
}

struct APIRoundsResponse: Codable {
    let response: [String]
}

struct MatchData: Codable, Identifiable {
    var id: Int { fixture.id }
    let fixture: FixtureDetails
    let league: MatchLeague
    let teams: MatchTeams
    let goals: MatchGoals
}

struct MatchLeague: Codable {
    let id: Int
    let name: String
    let round: String?
}

/// Punkte für einen Tipp gegen den aktuellen Spielstand (`match.goals`, live oder final).
/// Identisch zur Wertung in `ApiMatchRow.calculatePoints`: +1 je richtige Toranzahl,
/// +2 gleiche Tordifferenz, +3 gleiche Tendenz (Sieg/Unentschieden/Niederlage).
func tipPoints(tip: (home: Int, away: Int), match: MatchData) -> Int {
    guard let aH = match.goals.home, let aA = match.goals.away else { return 0 }
    var pts = 0
    if tip.home == aH { pts += 1 }
    if tip.away == aA { pts += 1 }
    let td = tip.home - tip.away, ad = aH - aA
    if td == ad { pts += 2 }
    if td.signum() == ad.signum() { pts += 3 }
    return pts
}

extension Array where Element == MatchData {
    /// Sortiert: Live-Spiele zuerst, dann kommende (NS/TBD), dann bereits gespielte;
    /// innerhalb jeder Gruppe chronologisch nach Anstoßzeit.
    func sortedLiveFirst() -> [MatchData] {
        let live: Set<String> = ["1H", "2H", "HT", "ET", "P", "LIVE", "BT", "SUSP", "INT"]
        let upcoming: Set<String> = ["NS", "TBD", "PST"]
        func rank(_ s: String) -> Int { live.contains(s) ? 0 : (upcoming.contains(s) ? 1 : 2) }
        return sorted {
            let ra = rank($0.fixture.status.short), rb = rank($1.fixture.status.short)
            return ra != rb ? ra < rb : $0.fixture.date < $1.fixture.date
        }
    }
}

struct FixtureDetails: Codable {
    let id: Int
    let date: String
    let status: FixtureStatus
    let venue: FixtureVenue?
    let referee: String?
}

struct FixtureVenue: Codable {
    let name: String?
    let city: String?
}

struct FixtureStatus: Codable {
    let short: String
    let elapsed: Int?
}

struct MatchTeams: Codable {
    let home: Team
    let away: Team
}

struct Team: Codable {
    let id: Int
    let name: String
    let logo: String
}

struct MatchGoals: Codable {
    let home: Int?
    let away: Int?
}

// MARK: - Standings

struct APIStandingsResponse: Codable {
    let response: [StandingsWrapper]
}

struct StandingsWrapper: Codable {
    let league: StandingsLeagueData
}

struct StandingsLeagueData: Codable {
    let standings: [[StandingEntry]]
}

struct StandingEntry: Codable {
    let rank: Int
    let team: StandingTeam
    let points: Int
    let goalsDiff: Int
    let form: String?
    let all: StandingStats
    let group: String?
}

struct StandingTeam: Codable {
    let id: Int
    let name: String
    let logo: String
}

struct StandingStats: Codable {
    let played: Int
    let win: Int
    let draw: Int
    let lose: Int
    let goals: StandingGoals
}

struct StandingGoals: Codable {
    let `for`: Int
    let against: Int
}

// MARK: - Wettquoten

struct MatchWinnerOdds: Codable {
    let home: Double   // Dezimalquote, z.B. 1.85
    let draw: Double
    let away: Double
}

struct APIOddsResponse: Codable {
    let response: [OddsFixtureWrapper]
}

struct OddsFixtureWrapper: Codable {
    let bookmakers: [OddsBookmaker]

    private enum CodingKeys: String, CodingKey { case bookmakers }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookmakers = (try? c.decode([OddsBookmaker].self, forKey: .bookmakers)) ?? []
    }
}

struct OddsBookmaker: Codable {
    let id: Int
    let name: String
    let bets: [OddsBet]

    private enum CodingKeys: String, CodingKey { case id, name, bets }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id   = try c.decode(Int.self,    forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        bets = (try? c.decode([OddsBet].self, forKey: .bets)) ?? []
    }
}

struct OddsBet: Codable {
    let id: Int
    let name: String
    let values: [OddsValue]

    private enum CodingKeys: String, CodingKey { case id, name, values }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id     = try c.decode(Int.self,       forKey: .id)
        name   = try c.decode(String.self,    forKey: .name)
        values = (try? c.decode([OddsValue].self, forKey: .values)) ?? []
    }
}

struct OddsValue: Codable {
    let value: String
    let odd: String
}

// MARK: - Injuries

struct APIInjuriesResponse: Codable {
    let response: [InjuryData]
}

struct InjuryData: Codable, Identifiable {
    var id: UUID { UUID() }
    let player: InjuredPlayer
    let team: InjuryTeam
    let fixture: InjuryFixtureInfo?

    private enum CodingKeys: String, CodingKey {
        case player, team, fixture
    }
}

struct InjuredPlayer: Codable {
    let id: Int
    let name: String
    let photo: String?
    let type: String?     // "Injury" | "Suspension"
    let reason: String?
}

struct InjuryTeam: Codable {
    let id: Int
    let name: String
    let logo: String
}

struct InjuryFixtureInfo: Codable {
    let timestamp: Int?
    let date: String?
}

// MARK: - Lineups

struct APILineupsResponse: Codable {
    let response: [TeamLineup]
}

struct TeamLineup: Codable, Identifiable {
    var id: Int { team.id }
    let team: LineupTeam
    let formation: String?
    let startXI: [LineupPlayerWrapper]
    let substitutes: [LineupPlayerWrapper]
    let coach: LineupCoach?
}

struct LineupTeam: Codable {
    let id: Int
    let name: String
    let logo: String
}

struct LineupPlayerWrapper: Codable {
    let player: LineupPlayer
}

struct LineupPlayer: Codable, Identifiable {
    let id: Int
    let name: String
    let number: Int?
    let pos: String?
    let grid: String?
}

struct LineupCoach: Codable {
    let name: String
}

// MARK: - Players

struct APIPlayersResponse: Codable {
    let response: [PlayerData]
}

struct PlayerData: Codable {
    let player: PlayerBasicInfo
}

struct PlayerBasicInfo: Codable, Identifiable {
    let id: Int
    let name: String
}

// /players/squads?team= → aktueller Kader (für die Zwei-Schritt-Spielerauswahl der Bonus-Tipps).
struct APISquadResponse: Codable {
    let response: [SquadTeamData]
}

struct SquadTeamData: Codable {
    let players: [PlayerBasicInfo]
}

// /teams?league=&season= → alle Teams eines Wettbewerbs (zuverlässig auch für Pokale ohne Tabelle).
struct APITeamsResponse: Codable {
    let response: [TeamWrapper]
}

struct TeamWrapper: Codable {
    let team: StandingTeam
}

// MARK: - Match Events

struct APIEventsResponse: Codable {
    let response: [MatchEvent]
}

struct MatchEvent: Codable, Identifiable {
    var id: String { "\(time.elapsed ?? 0)-\(type)-\(player?.name ?? "")-\(assist?.name ?? "")" }
    let time: EventTime
    let team: EventTeam
    let player: EventNameRef?
    let assist: EventNameRef?
    let type: String
    let detail: String
    let comments: String?
}

struct EventTime: Codable {
    let elapsed: Int?
    let extra: Int?
}

struct EventTeam: Codable {
    let id: Int
    let name: String
    let logo: String
}

struct EventNameRef: Codable {
    let id: Int?
    let name: String?
}

// MARK: - Match Statistics

struct APIStatisticsResponse: Codable {
    let response: [TeamStatistics]
}

struct TeamStatistics: Codable, Identifiable {
    var id: Int { team.id }
    let team: EventTeam
    let statistics: [StatEntry]

    func value(for type: String) -> String {
        statistics.first(where: { $0.type == type })?.displayValue ?? "-"
    }
}

struct StatEntry: Codable {
    let type: String
    private let value: AnyStat?

    var displayValue: String { value?.description ?? "-" }

    enum CodingKeys: String, CodingKey { case type, value }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        if let i = try? c.decode(Int.self, forKey: .value) {
            value = AnyStat(i)
        } else if let s = try? c.decode(String.self, forKey: .value) {
            value = AnyStat(s)
        } else {
            value = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encodeIfPresent(value?.description, forKey: .value)
    }
}

private struct AnyStat {
    let description: String
    init(_ i: Int)    { description = "\(i)" }
    init(_ s: String) { description = s }
}

// MARK: - Spielerstatistiken (fixtures/players) – Noten, Tore, Vorlagen, Karten

struct APIPlayersStatsResponse: Codable {
    let response: [TeamPlayersStats]
}

struct TeamPlayersStats: Codable {
    let team: LineupTeam
    let players: [PlayerStatsWrapper]
}

struct PlayerStatsWrapper: Codable {
    let player: StatPlayerRef
    let statistics: [PlayerStatLine]
}

struct StatPlayerRef: Codable {
    let id: Int
    let name: String
}

struct PlayerStatLine: Codable {
    let games: StatGames?
    let goals: StatGoals?
    let cards: StatCards?
}

struct StatGames: Codable {
    let rating: String?
    let minutes: Int?
}

struct StatGoals: Codable {
    let total: Int?
    let assists: Int?
}

struct StatCards: Codable {
    let yellow: Int?
    let red: Int?
}

/// Schlanke, pro Spieler aggregierte Statistik für die UI.
struct PlayerMatchStat {
    let rating: Double?
    let goals: Int
    let assists: Int
    let yellow: Int
    let red: Int
}
