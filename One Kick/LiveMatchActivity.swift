//
//  LiveMatchActivity.swift
//  One Kick  (gehört zu App UND Widget-Target – Mitgliedschaft per Ausnahme im Xcode-Projekt)
//
//  Live Activity (Sperrbildschirm + Dynamic Island) für ein getipptes Spiel: Spielstand, Minute,
//  dein Tipp und die Punkte, die du gerade hättest. Updates schickt der Server per Push
//  (Cloud Function `updateLiveActivities`), damit sie auch bei geschlossener App ankommen.
//

import ActivityKit
import Foundation

struct LiveMatchAttributes: ActivityAttributes {
    /// Ändert sich während des Spiels (kommt per Push vom Server; Feldnamen = JSON-Schlüssel).
    struct ContentState: Codable, Hashable {
        var homeGoals: Int
        var awayGoals: Int
        /// API-Status, z. B. "NS", "1H", "HT", "2H", "FT".
        var status: String
        /// Spielminute (nil vor Anpfiff).
        var elapsed: Int?
    }

    let fixtureId: Int
    let league: String
    let homeTeam: String
    let awayTeam: String
    let kickoff: Date
    let tipHome: Int
    let tipAway: Int
    /// Für die Anzeige „in 3 Runden getippt".
    let communityCount: Int
}

extension LiveMatchAttributes.ContentState {
    var isLive: Bool { ["1H", "HT", "2H", "ET", "BT", "P", "LIVE", "INT"].contains(status) }
    var isFinished: Bool { ["FT", "AET", "PEN", "AWD", "WO"].contains(status) }

    /// Punkte für den Tipp beim aktuellen Stand (gleiche Formel wie die Wertung).
    func points(tipHome: Int, tipAway: Int) -> Int {
        guard isLive || isFinished else { return 0 }
        var p = 0
        if tipHome == homeGoals { p += 1 }
        if tipAway == awayGoals { p += 1 }
        let td = tipHome - tipAway, ad = homeGoals - awayGoals
        if td == ad { p += 2 }
        if td.signum() == ad.signum() { p += 3 }
        return p
    }

    /// Kurzer Status: „67'", „HZ", „Ende", „Anpfiff".
    var statusText: String { statusText(halfTime: "HZ", fullTime: "Ende") }

    func statusText(halfTime: String, fullTime: String) -> String {
        switch status {
        case "HT": return halfTime
        case "FT", "AET", "PEN", "AWD", "WO": return fullTime
        case "NS", "TBD": return "–"
        default: return elapsed.map { "\($0)'" } ?? "Live"
        }
    }
}
