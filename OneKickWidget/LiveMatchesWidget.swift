//
//  LiveMatchesWidget.swift
//  OneKickWidget
//
//  Widget „Laufende Spiele": deine getippten Spiele des Tages mit Tipp, aktuellem Stand und Punkten.
//  Stände kommen aus `liveScores/current` (Server legt sie alle 5 Min. ab, öffentlich lesbar) per
//  Firestore-REST; deine Tipps aus dem Snapshot der App. iOS lädt Widgets etwa alle 15 Min. neu.
//

import SwiftUI
import WidgetKit

struct LiveScore {
    let homeGoals: Int
    let awayGoals: Int
    let status: String
    let elapsed: Int?
    /// Wann der Server diesen Stand abgelegt hat (für die hochgerechnete Minute und „Stand HH:mm").
    var publishedAt: Date? = nil

    var isLive: Bool { ["1H", "HT", "2H", "ET", "BT", "P", "LIVE", "INT"].contains(status) }
    var isFinished: Bool { ["FT", "AET", "PEN", "AWD", "WO"].contains(status) }

    var statusText: String { statusText(halfTime: "HZ", fullTime: "Ende") }

    func statusText(halfTime: String, fullTime: String) -> String {
        switch status {
        case "HT": return halfTime
        case "FT", "AET", "PEN", "AWD", "WO": return fullTime
        case "NS", "TBD": return ""
        default: return elapsed.map { "\($0)'" } ?? "Live"
        }
    }

    /// Minute zum Zeitpunkt `date` hochgerechnet (iOS lädt Widgets nur etwa alle 15 Min. neu). Gedeckelt auf
    /// 45/90/120, Halbzeit bleibt stehen; der Spielstand selbst bleibt der zuletzt geladene.
    func extrapolated(to date: Date) -> LiveScore {
        guard let e = elapsed, let t = publishedAt, date > t else { return self }
        let cap: Int
        switch status {
        case "1H": cap = 45
        case "2H": cap = 90
        case "ET": cap = 120
        default: return self
        }
        let add = Int(date.timeIntervalSince(t) / 60)
        return LiveScore(homeGoals: homeGoals, awayGoals: awayGoals, status: status,
                         elapsed: max(e, min(cap, e + add)), publishedAt: publishedAt)
    }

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
}

struct LiveMatchesEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let scores: [Int: LiveScore]
}

struct LiveMatchesProvider: TimelineProvider {
    func placeholder(in context: Context) -> LiveMatchesEntry {
        LiveMatchesEntry(date: Date(), snapshot: Self.preview, scores: Self.previewScores)
    }

    func getSnapshot(in context: Context, completion: @escaping (LiveMatchesEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
            return
        }
        Task {
            let snap = WidgetSnapshot.load()
            completion(LiveMatchesEntry(date: Date(), snapshot: snap, scores: await Self.fetchScores(apiKey: snap.firestoreApiKey)))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LiveMatchesEntry>) -> Void) {
        Task {
            let snap = WidgetSnapshot.load()
            let scores = await Self.fetchScores(apiKey: snap.firestoreApiKey)
            let now = Date()
            let anyLive = snap.liveTips.contains { tip in
                scores[tip.fixtureId]?.isLive ?? (tip.kickoff <= now && tip.kickoff > now.addingTimeInterval(-2.5 * 3600))
            }
            // Während Spielen so oft wie iOS erlaubt (Wunsch: 5 Min.), sonst zum nächsten Anpfiff.
            let nextKickoff = snap.liveTips.map(\.kickoff).filter { $0 > now }.min()
            let next = anyLive ? now.addingTimeInterval(5 * 60)
                               : (nextKickoff ?? now.addingTimeInterval(2 * 3600))
            // Live: ein Eintrag je Minute, damit die Minute weiterzählt, bis iOS das Widget neu lädt.
            let entries = (0..<(anyLive ? 20 : 1)).map {
                LiveMatchesEntry(date: now.addingTimeInterval(Double($0) * 60), snapshot: snap, scores: scores)
            }
            completion(Timeline(entries: entries, policy: .after(next)))
        }
    }

    /// Liest `liveScores/current` per Firestore-REST (öffentlich lesbar).
    static func fetchScores(apiKey: String) async -> [Int: LiveScore] {
        var comps = URLComponents(string:
            "https://firestore.googleapis.com/v1/projects/one-kick-ff24b/databases/(default)/documents/liveScores/current")
        if !apiKey.isEmpty { comps?.queryItems = [URLQueryItem(name: "key", value: apiKey)] }
        guard let url = comps?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fields = json["fields"] as? [String: Any],
              let scores = ((fields["scores"] as? [String: Any])?["mapValue"] as? [String: Any])?["fields"] as? [String: Any]
        else { return [:] }

        func int(_ v: Any?) -> Int? {
            guard let d = v as? [String: Any] else { return nil }
            if let s = d["integerValue"] as? String { return Int(s) }
            if let n = d["doubleValue"] as? Double { return Int(n) }
            return nil
        }
        var out: [Int: LiveScore] = [:]
        for (key, value) in scores {
            guard let id = Int(key),
                  let f = ((value as? [String: Any])?["mapValue"] as? [String: Any])?["fields"] as? [String: Any]
            else { continue }
            out[id] = LiveScore(homeGoals: int(f["h"]) ?? 0, awayGoals: int(f["a"]) ?? 0,
                                status: (f["s"] as? [String: Any])?["stringValue"] as? String ?? "LIVE",
                                elapsed: int(f["e"]),
                                publishedAt: int(f["t"]).map { Date(timeIntervalSince1970: Double($0) / 1000) })
        }
        return out
    }

    static let preview: WidgetSnapshot = {
        var s = WidgetSnapshot.preview
        s.liveTips = [
            .init(fixtureId: 1, league: "1. Bundesliga", home: "1. FC Köln", away: "RB Leipzig",
                  kickoff: Date().addingTimeInterval(-50 * 60), tipHome: 2, tipAway: 1,
                  homeGoals: 2, awayGoals: 1, status: "2H", elapsed: 67),
            .init(fixtureId: 2, league: "1. Bundesliga", home: "Borussia Dortmund", away: "FC Augsburg",
                  kickoff: Date().addingTimeInterval(-50 * 60), tipHome: 2, tipAway: 0,
                  homeGoals: 4, awayGoals: 0, status: "2H", elapsed: 67),
            .init(fixtureId: 3, league: "Premier League", home: "Fulham", away: "Brentford",
                  kickoff: Date().addingTimeInterval(-20 * 60), tipHome: 1, tipAway: 1,
                  homeGoals: 0, awayGoals: 2, status: "1H", elapsed: 24),
        ]
        return s
    }()

    static let previewScores: [Int: LiveScore] = [:]
}

struct LiveMatchesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LiveMatchesWidget", provider: LiveMatchesProvider()) { entry in
            LiveMatchesView(entry: entry)
                .containerBackground(Color.okBlack, for: .widget)
                .widgetURL(URL(string: "onekick://tippen"))
        }
        .configurationDisplayName("Live & Ergebnisse")
        .description("Deine getippten Spiele: live mit Stand und Punkten, sonst die letzten Ergebnisse.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct LiveMatchesView: View {
    let entry: LiveMatchesEntry
    @Environment(\.widgetFamily) private var family

    private var labels: WidgetSnapshot.Labels { entry.snapshot.labels }

    /// Laufende zuerst, dann die zuletzt beendeten (neueste oben, bleiben bis neue Spiele laufen), dann anstehende.
    private var rows: [(tip: WidgetSnapshot.LiveTip, score: LiveScore)] {
        let all = entry.snapshot.liveTips.map { tip -> (WidgetSnapshot.LiveTip, LiveScore) in
            let score = entry.scores[tip.fixtureId]?.extrapolated(to: entry.date)
                ?? LiveScore(homeGoals: tip.homeGoals, awayGoals: tip.awayGoals, status: tip.status, elapsed: tip.elapsed)
            return (tip, score)
        }
        func order(_ s: LiveScore) -> Int { s.isLive ? 0 : (s.isFinished ? 1 : 2) }
        return all.sorted { a, b in
            if order(a.1) != order(b.1) { return order(a.1) < order(b.1) }
            return order(a.1) == 1 ? a.0.kickoff > b.0.kickoff : a.0.kickoff < b.0.kickoff
        }
        .map { (tip: $0.0, score: $0.1) }
    }

    var body: some View {
        let shown = Array(rows.prefix(family == .systemLarge ? 6 : 3))
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("ONE KICK").font(.system(size: 11, weight: .black)).foregroundColor(.okNeon)
                Text(title(shown)).font(.system(size: 11, weight: .bold)).foregroundColor(.gray)
                    .lineLimit(1)
                // „Stand 19:42": wann der gezeigte Spielstand vom Server kam (iOS lädt nur etwa alle 15 Min.).
                if let asOf = shown.filter({ $0.score.isLive }).compactMap(\.score.publishedAt).min() {
                    Text("· \(labels.asOf ?? "Stand") \(asOf, style: .time)")
                        .font(.system(size: 10)).foregroundColor(.gray).lineLimit(1)
                }
                Spacer()
                let total = shown.reduce(0) { $0 + $1.score.points(tipHome: $1.tip.tipHome, tipAway: $1.tip.tipAway) }
                if shown.contains(where: { $0.score.isLive || $0.score.isFinished }) {
                    Text("+\(total) \(labels.points)")
                        .font(.system(size: 10, weight: .bold)).foregroundColor(.black)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.okNeon))
                }
            }
            if shown.isEmpty {
                Spacer()
                Text(labels.noLiveMatches).font(.system(size: 13, weight: .bold)).foregroundColor(.white)
                Spacer()
            } else {
                ForEach(shown, id: \.tip.fixtureId) { row in
                    matchRow(row.tip, row.score)
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// Überschrift passend zum Inhalt: live → „Laufende Spiele", sonst beendete → „Letzte Spiele", nur anstehende → „Nächste Spiele".
    private func title(_ shown: [(tip: WidgetSnapshot.LiveTip, score: LiveScore)]) -> String {
        if shown.isEmpty || shown.contains(where: { $0.score.isLive }) { return labels.liveMatches }
        if shown.contains(where: { $0.score.isFinished }) { return labels.recentMatches ?? "Letzte Spiele" }
        return labels.upcomingMatches ?? "Nächste Spiele"
    }

    private func matchRow(_ tip: WidgetSnapshot.LiveTip, _ score: LiveScore) -> some View {
        let started = score.isLive || score.isFinished
        let pts = score.points(tipHome: tip.tipHome, tipAway: tip.tipAway)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(tip.home) – \(tip.away)")
                    .font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                    .lineLimit(1).minimumScaleFactor(0.75)
                HStack(spacing: 4) {
                    if score.isLive { Circle().fill(Color.red).frame(width: 5, height: 5) }
                    if started {
                        Text(score.statusText(halfTime: labels.halfTime ?? "HZ", fullTime: labels.fullTime ?? "Ende"))
                            .foregroundColor(score.isLive ? .white : .gray)
                    } else {
                        Text(tip.kickoff, style: .time)
                    }
                    Text("· \(labels.yourTip) \(tip.tipHome):\(tip.tipAway)")
                }
                .font(.system(size: 10)).foregroundColor(.gray)
            }
            Spacer(minLength: 4)
            Text(started ? "\(score.homeGoals):\(score.awayGoals)" : "–:–")
                .font(.system(size: 18, weight: .black)).foregroundColor(.white)
            Text("+\(pts)")
                .font(.system(size: 12, weight: .black))
                .foregroundColor(pts > 0 ? .black : .gray)
                .frame(minWidth: 30)
                .padding(.vertical, 3)
                .background(Capsule().fill(pts > 0 ? Color.okNeon : Color.okGray))
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.okGray))
    }
}

#Preview(as: .systemMedium) {
    LiveMatchesWidget()
} timeline: {
    LiveMatchesEntry(date: .now, snapshot: LiveMatchesProvider.preview, scores: [:])
}
