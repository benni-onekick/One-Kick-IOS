//
//  CommunityPunkteModels.swift
//  One Kick
//
//  Datenmodelle für Leaderboard und Tipp-Einträge.
//

import Foundation

// MARK: - Data Models

struct CommunityBet: Identifiable {
    let id: String
    let userId: String
    let displayName: String
    let fixtureId: Int
    let homeGoals: Int
    let awayGoals: Int
    var kickoff: Date? = nil
}

struct UserPointsEntry: Identifiable {
    let id: String
    let displayName: String
    var points: Int
    var bonusPoints: Int = 0
    /// Spiele, die wegen „nur von allen getippte Spiele" nicht zählen – in Detailansichten ausblenden.
    var scoringExcluded: Set<Int> = []
    var totalPoints: Int { points + bonusPoints }
    var leagueBreakdown: [LeaguePointsEntry]
    var photoBase64: String? = nil
}

struct LeaguePointsEntry: Identifiable {
    let id: String          // leagueName (community-seitig)
    let leagueName: String
    var points: Int
    var matchTips: [MatchTipEntry]
}

struct MatchTipEntry: Identifiable {
    let id: Int             // fixtureId
    let match: MatchData
    let tipHome: Int
    let tipAway: Int
    let points: Int
    let isStarted: Bool     // false = NS/TBD → Tipp verdeckt für andere
}
