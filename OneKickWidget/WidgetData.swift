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
        var nextMatchday: String? = nil
        var languageCode: String? = nil
        var kickoffAt: String? = nil
        var asOf: String? = nil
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

    /// Das Widget zeigt nur Spiele, die in den nächsten 7 Tagen angepfiffen werden („Meine Tipps" zeigt alle).
    static let openWindow: TimeInterval = 7 * 86400

    private static func inWindow(_ kickoff: Date, at date: Date) -> Bool {
        kickoff > date && kickoff <= date.addingTimeInterval(openWindow)
    }

    /// Offene Spiele im 7-Tage-Fenster; schon angepfiffene fallen raus (Snapshot kann älter sein als die Timeline).
    func openTips(at date: Date) -> [OpenTip] {
        openTips.filter { Self.inWindow($0.kickoff, at: date) }
    }

    /// Anzahl offener Spiele im 7-Tage-Fenster zum Zeitpunkt `date`.
    func openTipsCount(at date: Date) -> Int {
        if let kickoffs = openTipKickoffs { return kickoffs.filter { Self.inWindow($0, at: date) }.count }
        return openTips(at: date).count
    }

    /// Nächstes offenes Spiel nach dem 7-Tage-Fenster – für den Hinweis „Nächster Spieltag: CL · Di 19.01.".
    func nextOpenLater(at date: Date) -> OpenTip? {
        openTips.filter { $0.kickoff > date.addingTimeInterval(Self.openWindow) }.min { $0.kickoff < $1.kickoff }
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
        // Neu zeichnen bei jedem Anpfiff, beim Eintritt ins 7-Tage-Fenster und beim Wechsel Datum → Countdown (48 h).
        let kickoffs = snap.openTipKickoffs ?? snap.openTips.map(\.kickoff)
        let moments = kickoffs.flatMap { [$0, $0.addingTimeInterval(-WidgetSnapshot.openWindow), $0.addingTimeInterval(-48 * 3600)] }
            .filter { $0 > now }
        dates += Array(Set(moments)).sorted().prefix(30)
        let entries = dates.map { SnapshotEntry(date: $0, snapshot: snap) }
        // Spätestens nach 2 h neu laden; die App stößt außerdem bei jeder Änderung ein Neuladen an.
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(2 * 3600))))
    }
}

// MARK: - Anstoß-Anzeige

/// Bis 48 h vorher Countdown („in 5 Std."), davor Datum („Fr 18.12.") in der App-Sprache.
struct KickoffText: View {
    let kickoff: Date
    let now: Date
    let languageCode: String?

    var body: some View {
        if kickoff.timeIntervalSince(now) < 48 * 3600 {
            Text(kickoff, style: .relative)
        } else {
            Text(Self.dateString(kickoff, languageCode: languageCode))
        }
    }

    static func dateString(_ date: Date, languageCode: String?) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: languageCode ?? "de")
        f.setLocalizedDateFormatFromTemplate("EEEddMM")
        return f.string(from: date)
    }
}

/// Hinweis, wenn im 7-Tage-Fenster nichts offen ist, aber später: „Nächster Spieltag: Champions League · Di 19.01.".
struct NextMatchdayHint: View {
    let snapshot: WidgetSnapshot
    let date: Date

    var body: some View {
        if let next = snapshot.nextOpenLater(at: date) {
            Text("\(snapshot.labels.nextMatchday ?? "Nächster Spieltag"): \(next.league) · "
                 + KickoffText.dateString(next.kickoff, languageCode: snapshot.labels.languageCode))
                .font(.system(size: 10)).foregroundColor(.gray)
                .multilineTextAlignment(.center).lineLimit(2)
        }
    }
}

// MARK: - Design (wie die App)

extension Color {
    static let okBlack = Color(red: 0.05, green: 0.05, blue: 0.05)
    static let okGray  = Color(red: 0.12, green: 0.12, blue: 0.12)
    static let okNeon  = Color(red: 0.85, green: 1.0, blue: 0.0)
}
