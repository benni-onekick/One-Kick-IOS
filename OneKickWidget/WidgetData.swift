//
//  WidgetData.swift
//  OneKickWidget
//
//  Liest den Snapshot, den die App in die App Group schreibt (siehe App: WidgetSnapshot.swift).
//  Die Strukturen müssen zur App-Version identisch bleiben (gleiches JSON).
//

import Foundation
import SwiftUI
import WidgetKit

struct WidgetSnapshot: Codable {
    struct OpenTip: Codable, Identifiable {
        let fixtureId: Int
        let league: String
        let home: String
        let away: String
        let kickoff: Date
        let communityCount: Int
        var communityIds: [String] = []
        var communityNames: [String] = []
        var id: Int { fixtureId }
    }

    struct Ranking: Codable, Identifiable {
        let community: String
        let rank: Int
        let total: Int
        let points: Int
        var id: String { community }
    }

    /// Getipptes Spiel des Tages (für „Laufende Spiele"). Stand kommt live aus `liveScores/current`.
    struct LiveTip: Codable, Identifiable {
        let fixtureId: Int
        let league: String
        let home: String
        let away: String
        let kickoff: Date
        let tipHome: Int
        let tipAway: Int
        /// Stand beim letzten App-Öffnen (Fallback, falls der Live-Abruf scheitert).
        var homeGoals: Int
        var awayGoals: Int
        var status: String
        var elapsed: Int?
        var id: Int { fixtureId }
    }

    struct Labels: Codable {
        var openTips = "Offene Tipps"
        var noOpenTips = "Alles getippt"
        var nextKickoff = "Nächster Anpfiff"
        var rankings = "Meine Platzierungen"
        var noRankings = "Noch keine Platzierung"
        var points = "Pkt"
        var groupsX = "%d Runden"
        var openShort = "offen"
        var save = "Speichern"
        var tipNow = "Jetzt tippen"
        var forX = "für %@"
        var liveMatches = "Laufende Spiele"
        var noLiveMatches = "Heute keine getippten Spiele"
        var yourTip = "Tipp"
        var halfTime: String? = nil
        var fullTime: String? = nil
        var recentMatches: String? = nil
        var upcomingMatches: String? = nil
    }

    var openTips: [OpenTip] = []
    var openTipsTotal = 0
    /// Anpfiff aller offenen Spiele, damit das Widget die Zahl beim Anpfiff selbst verringert (optional für alte Snapshots).
    var openTipKickoffs: [Date]? = nil
    var rankings: [Ranking] = []
    var labels = Labels()
    var crossTipping = true
    var liveTips: [LiveTip] = []
    /// Öffentlicher Firebase-Web-API-Key (aus GoogleService-Info) für den Live-Stand-Abruf per REST.
    var firestoreApiKey = ""
    var updatedAt = Date()

    static let appGroup = "group.com.Benni.One-Kick"
    static let key = "widgetSnapshot_v1"

    static func load() -> WidgetSnapshot {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: key),
              let snap = try? JSONDecoder().decode(WidgetSnapshot.self, from: data) else {
            return WidgetSnapshot()
        }
        return snap
    }

    /// Schon angepfiffene Spiele ausblenden (Snapshot kann älter sein als die Timeline).
    func openTips(at date: Date) -> [OpenTip] {
        openTips.filter { $0.kickoff > date }
    }

    /// Noch offene Spiele zum Zeitpunkt `date` (angepfiffene zählen nicht mehr).
    func openTipsCount(at date: Date) -> Int {
        if let kickoffs = openTipKickoffs { return kickoffs.filter { $0 > date }.count }
        return openTips(at: date).isEmpty ? 0 : max(openTipsTotal, openTips(at: date).count)
    }

    static let preview = WidgetSnapshot(
        openTips: [
            OpenTip(fixtureId: 1, league: "1. Bundesliga", home: "Hamburger SV", away: "FC Schalke 04",
                    kickoff: Date().addingTimeInterval(3 * 3600), communityCount: 3),
            OpenTip(fixtureId: 2, league: "1. Bundesliga", home: "Werder Bremen", away: "Bayer Leverkusen",
                    kickoff: Date().addingTimeInterval(26 * 3600), communityCount: 2),
            OpenTip(fixtureId: 3, league: "Champions League", home: "FC Barcelona", away: "Bayern München",
                    kickoff: Date().addingTimeInterval(50 * 3600), communityCount: 1),
        ],
        openTipsTotal: 5,
        rankings: [
            Ranking(community: "Friends", rank: 1, total: 14, points: 348),
            Ranking(community: "78fache Bros", rank: 1, total: 2, points: 22),
            Ranking(community: "FCB/HSV WM 2026", rank: 3, total: 8, points: 348),
        ])
}

// MARK: - Timeline

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: Date(), snapshot: .preview)
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        let snap = context.isPreview ? WidgetSnapshot.preview : WidgetSnapshot.load()
        completion(SnapshotEntry(date: Date(), snapshot: snap))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let snap = WidgetSnapshot.load()
        let now = Date()
        // Ein Eintrag jetzt + je einer nach jedem Anpfiff (dann fällt das Spiel aus der Liste).
        var dates = [now]
        let kickoffs = (snap.openTipKickoffs ?? snap.openTips.map(\.kickoff)).filter { $0 > now }
        dates += Array(Set(kickoffs)).sorted().prefix(20)
        let entries = dates.map { SnapshotEntry(date: $0, snapshot: snap) }
        // Spätestens nach 2 h neu laden; die App stößt außerdem bei jeder Änderung ein Neuladen an.
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(2 * 3600))))
    }
}

// MARK: - Design (wie die App)

extension Color {
    static let okBlack = Color(red: 0.05, green: 0.05, blue: 0.05)
    static let okGray  = Color(red: 0.12, green: 0.12, blue: 0.12)
    static let okNeon  = Color(red: 0.85, green: 1.0, blue: 0.0)
}
