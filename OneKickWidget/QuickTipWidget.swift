//
//  QuickTipWidget.swift
//  OneKickWidget
//
//  Widget 2: Direkt im Widget tippen (iOS 17, interaktiv). −/+ ändern einen Entwurf in der App Group
//  (läuft im Widget, ohne App). „Speichern" öffnet die App über onekick://savetip?…; die App speichert
//  den Tipp in den gewählten Runden (Einstellung „Übergreifend tippen") und aktualisiert die Widgets.
//

import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Entwurf (App Group)

enum TipDraft {
    private static var defaults: UserDefaults? { UserDefaults(suiteName: WidgetSnapshot.appGroup) }

    static func get(_ fixtureId: Int) -> (home: Int, away: Int) {
        let arr = defaults?.array(forKey: "widgetDraft_\(fixtureId)") as? [Int] ?? [0, 0]
        return arr.count == 2 ? (arr[0], arr[1]) : (0, 0)
    }

    static func set(_ fixtureId: Int, home: Int, away: Int) {
        defaults?.set([home, away], forKey: "widgetDraft_\(fixtureId)")
    }
}

// MARK: - Intent: Tore ändern (läuft im Widget-Prozess)

struct AdjustTipIntent: AppIntent {
    static var title: LocalizedStringResource = "Tipp ändern"
    static var isDiscoverable = false

    @Parameter(title: "Spiel") var fixtureId: Int
    @Parameter(title: "Heim") var isHome: Bool
    @Parameter(title: "Änderung") var delta: Int

    init() {}

    init(fixtureId: Int, isHome: Bool, delta: Int) {
        self.fixtureId = fixtureId
        self.isHome = isHome
        self.delta = delta
    }

    func perform() async throws -> some IntentResult {
        var (h, a) = TipDraft.get(fixtureId)
        if isHome { h = min(20, max(0, h + delta)) } else { a = min(20, max(0, a + delta)) }
        TipDraft.set(fixtureId, home: h, away: a)
        return .result()
    }
}

// MARK: - Widget

struct QuickTipWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "QuickTipWidget", provider: SnapshotProvider()) { entry in
            QuickTipView(entry: entry)
                .containerBackground(Color.okBlack, for: .widget)
        }
        .configurationDisplayName("Schnell tippen")
        .description("Das nächste offene Spiel direkt im Widget tippen.")
        .supportedFamilies([.systemMedium])
    }
}

struct QuickTipView: View {
    let entry: SnapshotEntry

    private var labels: WidgetSnapshot.Labels { entry.snapshot.labels }
    private var tip: WidgetSnapshot.OpenTip? { entry.snapshot.openTips(at: entry.date).first }

    var body: some View {
        if let tip {
            content(tip)
        } else {
            VStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").font(.title).foregroundColor(.okNeon)
                Text(labels.noOpenTips).font(.system(size: 14, weight: .bold)).foregroundColor(.white)
                NextMatchdayHint(snapshot: entry.snapshot, date: entry.date)
            }
            .widgetURL(URL(string: "onekick://tippen"))
        }
    }

    private func content(_ tip: WidgetSnapshot.OpenTip) -> some View {
        let draft = TipDraft.get(tip.fixtureId)
        let ids = entry.snapshot.crossTipping ? tip.communityIds : Array(tip.communityIds.prefix(1))
        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                Text("ONE KICK").font(.system(size: 10, weight: .black)).foregroundColor(.okNeon)
                Text(tip.league).font(.system(size: 10, weight: .bold)).foregroundColor(.gray).lineLimit(1)
                Spacer()
                KickoffText(kickoff: tip.kickoff, now: entry.date, languageCode: labels.languageCode)
                    .font(.system(size: 10, weight: .bold)).foregroundColor(.okNeon).lineLimit(1)
            }

            HStack(spacing: 8) {
                side(name: tip.home, goals: draft.home, fixtureId: tip.fixtureId, isHome: true)
                Text(":").font(.system(size: 22, weight: .black)).foregroundColor(.gray)
                side(name: tip.away, goals: draft.away, fixtureId: tip.fixtureId, isHome: false)
            }

            HStack {
                // Zeigt klar, wo gespeichert wird: eine Runde mit Namen, mehrere als „für 3 Runden".
                Text(ids.count > 1 ? String(format: labels.forX, String(format: labels.groupsX, ids.count))
                                   : String(format: labels.forX, tip.communityNames.first ?? ""))
                    .font(.system(size: 10)).foregroundColor(.gray).lineLimit(1)
                Spacer()
                if let url = saveURL(tip, draft: draft, communityIds: ids) {
                    Link(destination: url) {
                        Text(labels.save)
                            .font(.system(size: 12, weight: .bold)).foregroundColor(.black)
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(Capsule().fill(Color.okNeon))
                    }
                }
            }
        }
    }

    private func side(name: String, goals: Int, fixtureId: Int, isHome: Bool) -> some View {
        VStack(spacing: 4) {
            Text(name).font(.system(size: 11, weight: .bold)).foregroundColor(.white)
                .lineLimit(1).minimumScaleFactor(0.7)
            HStack(spacing: 6) {
                Button(intent: AdjustTipIntent(fixtureId: fixtureId, isHome: isHome, delta: -1)) {
                    Image(systemName: "minus").font(.system(size: 11, weight: .black))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.okNeon.opacity(0.15)))
                }
                .buttonStyle(.plain).foregroundColor(.okNeon)

                Text("\(goals)").font(.system(size: 24, weight: .black)).foregroundColor(.white)
                    .frame(width: 36, height: 34)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.okGray))
                    .contentTransition(.numericText())

                Button(intent: AdjustTipIntent(fixtureId: fixtureId, isHome: isHome, delta: 1)) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .black))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.okNeon.opacity(0.15)))
                }
                .buttonStyle(.plain).foregroundColor(.okNeon)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func saveURL(_ tip: WidgetSnapshot.OpenTip, draft: (home: Int, away: Int),
                         communityIds: [String]) -> URL? {
        var c = URLComponents()
        c.scheme = "onekick"
        c.host = "savetip"
        c.queryItems = [
            URLQueryItem(name: "fixture", value: "\(tip.fixtureId)"),
            URLQueryItem(name: "home", value: "\(draft.home)"),
            URLQueryItem(name: "away", value: "\(draft.away)"),
            URLQueryItem(name: "kickoff", value: "\(Int(tip.kickoff.timeIntervalSince1970))"),
            URLQueryItem(name: "communities", value: communityIds.joined(separator: ",")),
        ]
        return c.url
    }
}

#Preview(as: .systemMedium) {
    QuickTipWidget()
} timeline: {
    SnapshotEntry(date: .now, snapshot: .preview)
}
