//
//  OneKickWidgets.swift
//  OneKickWidget
//
//  1) Offene Tipps (Home: klein/mittel)  2) Meine Platzierungen (Home: mittel/groß)
//  3) Sperrbildschirm (rechteckig/rund/Zeile): offene Tipps + nächster Anpfiff.
//

import SwiftUI
import WidgetKit

@main
struct OneKickWidgetBundle: WidgetBundle {
    var body: some Widget {
        OpenTipsWidget()
        QuickTipWidget()
        LiveMatchesWidget()
        RankingsWidget()
        LockScreenWidget()
        LiveMatchLiveActivity()
    }
}

// MARK: - 1) Offene Tipps

struct OpenTipsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OpenTipsWidget", provider: SnapshotProvider()) { entry in
            OpenTipsView(entry: entry)
                .containerBackground(Color.okBlack, for: .widget)
                .widgetURL(URL(string: "onekick://tippen"))
        }
        .configurationDisplayName("Offene Tipps")
        .description("Deine nächsten ungetippten Spiele mit Countdown.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct OpenTipsView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    private var tips: [WidgetSnapshot.OpenTip] { entry.snapshot.openTips(at: entry.date) }
    private var labels: WidgetSnapshot.Labels { entry.snapshot.labels }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("ONE KICK").font(.system(size: 11, weight: .black)).foregroundColor(.okNeon)
                Spacer()
                if !tips.isEmpty {
                    Text("\(entry.snapshot.openTipsCount(at: entry.date)) \(labels.openShort)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.okNeon))
                }
            }

            if tips.isEmpty {
                Spacer()
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundColor(.okNeon)
                Text(labels.noOpenTips).font(.system(size: 13, weight: .bold)).foregroundColor(.white)
                NextMatchdayHint(snapshot: entry.snapshot, date: entry.date)
                Spacer()
            } else if family == .systemSmall {
                smallContent(tips[0])
            } else {
                ForEach(tips.prefix(3)) { tip in
                    row(tip)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func smallContent(_ tip: WidgetSnapshot.OpenTip) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(tip.league.uppercased())
                .font(.system(size: 9, weight: .bold)).foregroundColor(.gray).lineLimit(1)
            Text(tip.home).font(.system(size: 14, weight: .bold)).foregroundColor(.white).lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(tip.away).font(.system(size: 14, weight: .bold)).foregroundColor(.white).lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            KickoffText(kickoff: tip.kickoff, now: entry.date, languageCode: labels.languageCode)
                .font(.system(size: 18, weight: .black)).foregroundColor(.okNeon)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
    }

    private func row(_ tip: WidgetSnapshot.OpenTip) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(tip.home) – \(tip.away)")
                    .font(.system(size: 12, weight: .bold)).foregroundColor(.white).lineLimit(1)
                    .minimumScaleFactor(0.8)
                HStack(spacing: 4) {
                    Text(tip.league).lineLimit(1)
                    if tip.communityCount > 1 {
                        Text("·")
                        Text(String(format: labels.groupsX, tip.communityCount))
                    }
                }
                .font(.system(size: 10)).foregroundColor(.gray)
            }
            Spacer(minLength: 4)
            KickoffText(kickoff: tip.kickoff, now: entry.date, languageCode: labels.languageCode)
                .font(.system(size: 12, weight: .black)).foregroundColor(.okNeon)
                .multilineTextAlignment(.trailing)
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: 90, alignment: .trailing)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.okGray))
    }
}

// MARK: - 2) Meine Platzierungen

struct RankingsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "RankingsWidget", provider: SnapshotProvider()) { entry in
            RankingsView(entry: entry)
                .containerBackground(Color.okBlack, for: .widget)
                .widgetURL(URL(string: "onekick://community"))
        }
        .configurationDisplayName("Meine Platzierungen")
        .description("Dein Rang und deine Punkte in deinen Tipprunden.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct RankingsView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    private var labels: WidgetSnapshot.Labels { entry.snapshot.labels }
    private var maxRows: Int { family == .systemLarge ? 7 : 3 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("ONE KICK").font(.system(size: 11, weight: .black)).foregroundColor(.okNeon)
                Text(labels.rankings).font(.system(size: 11, weight: .bold)).foregroundColor(.gray)
                Spacer()
            }
            if entry.snapshot.rankings.isEmpty {
                Spacer()
                Text(labels.noRankings).font(.system(size: 13, weight: .bold)).foregroundColor(.white)
                Spacer()
            } else {
                ForEach(entry.snapshot.rankings.prefix(maxRows)) { r in
                    HStack(spacing: 10) {
                        ZStack {
                            Circle().fill(medalColor(r.rank).opacity(0.2)).frame(width: 26, height: 26)
                            Text("\(r.rank)").font(.system(size: 12, weight: .black)).foregroundColor(medalColor(r.rank))
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            Text(r.community).font(.system(size: 13, weight: .bold)).foregroundColor(.white)
                                .lineLimit(1)
                            Text("\(r.rank). / \(r.total)").font(.system(size: 10)).foregroundColor(.gray)
                        }
                        Spacer()
                        Text("\(r.points) \(labels.points)")
                            .font(.system(size: 13, weight: .black)).foregroundColor(.okNeon)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func medalColor(_ rank: Int) -> Color {
        switch rank {
        case 1:  return .yellow
        case 2:  return Color(white: 0.8)
        case 3:  return Color(red: 0.85, green: 0.55, blue: 0.25)
        default: return .gray
        }
    }
}

// MARK: - 3) Sperrbildschirm

struct LockScreenWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LockScreenWidget", provider: SnapshotProvider()) { entry in
            LockScreenView(entry: entry)
                .containerBackground(.clear, for: .widget)
                .widgetURL(URL(string: "onekick://tippen"))
        }
        .configurationDisplayName("ONE Kick")
        .description("Offene Tipps und nächster Anpfiff.")
        .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct LockScreenView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    private var tips: [WidgetSnapshot.OpenTip] { entry.snapshot.openTips(at: entry.date) }
    private var count: Int { entry.snapshot.openTipsCount(at: entry.date) }
    private var labels: WidgetSnapshot.Labels { entry.snapshot.labels }

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: "soccerball").font(.system(size: 12, weight: .bold))
                    Text("\(count)").font(.system(size: 18, weight: .black))
                }
            }
        case .accessoryInline:
            if let next = tips.first {
                Text("⚽ \(count) \(labels.openShort) · "
                     + (next.kickoff.timeIntervalSince(entry.date) < 86400
                        ? next.kickoff.formatted(date: .omitted, time: .shortened)
                        : KickoffText.dateString(next.kickoff, languageCode: labels.languageCode)))
            } else {
                Text("⚽ \(labels.noOpenTips)")
            }
        default:
            VStack(alignment: .leading, spacing: 1) {
                Text("ONE KICK · \(count) \(labels.openShort)")
                    .font(.system(size: 12, weight: .black))
                if let next = tips.first {
                    Text("\(next.home) – \(next.away)")
                        .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 4) {
                        Text(labels.nextKickoff)
                        KickoffText(kickoff: next.kickoff, now: entry.date, languageCode: labels.languageCode)
                    }
                    .font(.system(size: 11)).lineLimit(1)
                } else {
                    Text(labels.noOpenTips).font(.system(size: 12, weight: .semibold))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Vorschau in Xcode

#Preview(as: .systemMedium) {
    OpenTipsWidget()
} timeline: {
    SnapshotEntry(date: .now, snapshot: .preview)
}

#Preview(as: .systemMedium) {
    RankingsWidget()
} timeline: {
    SnapshotEntry(date: .now, snapshot: .preview)
}

#Preview(as: .accessoryRectangular) {
    LockScreenWidget()
} timeline: {
    SnapshotEntry(date: .now, snapshot: .preview)
}
