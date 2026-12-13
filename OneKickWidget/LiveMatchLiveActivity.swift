//
//  LiveMatchLiveActivity.swift
//  OneKickWidget
//
//  Widget 5: Live Activity für ein getipptes Spiel – Sperrbildschirm + Dynamic Island.
//  Daten: LiveMatchAttributes (App + Widget gemeinsam, siehe App: LiveMatchActivity.swift).
//

import ActivityKit
import SwiftUI
import WidgetKit

/// Texte in der App-Sprache (die App legt sie im Snapshot ab).
private var laLabels: WidgetSnapshot.Labels { WidgetSnapshot.load().labels }

private extension LiveMatchAttributes.ContentState {
    var localizedStatus: String {
        let l = laLabels
        return statusText(halfTime: l.halfTime ?? "HZ", fullTime: l.fullTime ?? "Ende")
    }
}

struct LiveMatchLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LiveMatchAttributes.self) { context in
            LiveMatchLockScreenView(attributes: context.attributes, state: context.state)
                .activityBackgroundTint(Color.okBlack)
                .activitySystemActionForegroundColor(.okNeon)
                .widgetURL(URL(string: "onekick://tippen"))
        } dynamicIsland: { context in
            let a = context.attributes
            let s = context.state
            let pts = s.points(tipHome: a.tipHome, tipAway: a.tipAway)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    teamColumn(a.homeTeam)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    teamColumn(a.awayTeam)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 0) {
                        Text("\(s.homeGoals) : \(s.awayGoals)")
                            .font(.system(size: 26, weight: .black)).foregroundColor(.white)
                        Text(s.localizedStatus).font(.system(size: 11, weight: .bold)).foregroundColor(.okNeon)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text("\(laLabels.yourTip) \(a.tipHome):\(a.tipAway)")
                            .font(.system(size: 12, weight: .semibold)).foregroundColor(.gray)
                        Spacer()
                        Text("+\(pts) \(laLabels.points)").font(.system(size: 14, weight: .black))
                            .foregroundColor(pts > 0 ? .okNeon : .gray)
                    }
                    .padding(.horizontal, 6)
                }
            } compactLeading: {
                Text("\(s.homeGoals):\(s.awayGoals)")
                    .font(.system(size: 14, weight: .black)).foregroundColor(.white)
            } compactTrailing: {
                Text("+\(pts)").font(.system(size: 14, weight: .black))
                    .foregroundColor(pts > 0 ? .okNeon : .gray)
            } minimal: {
                Text("\(s.homeGoals):\(s.awayGoals)")
                    .font(.system(size: 12, weight: .black)).foregroundColor(.okNeon)
            }
            .widgetURL(URL(string: "onekick://tippen"))
            .keylineTint(.okNeon)
        }
    }

    private func teamColumn(_ name: String) -> some View {
        Text(name)
            .font(.system(size: 12, weight: .bold)).foregroundColor(.white)
            .lineLimit(2).multilineTextAlignment(.center)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: 80)
    }
}

struct LiveMatchLockScreenView: View {
    let attributes: LiveMatchAttributes
    let state: LiveMatchAttributes.ContentState

    var body: some View {
        let pts = state.points(tipHome: attributes.tipHome, tipAway: attributes.tipAway)
        let labels = laLabels
        VStack(spacing: 8) {
            HStack {
                Text("ONE KICK").font(.system(size: 11, weight: .black)).foregroundColor(.okNeon)
                Text(attributes.league.uppercased())
                    .font(.system(size: 10, weight: .bold)).foregroundColor(.gray).lineLimit(1)
                Spacer()
                if state.isLive {
                    HStack(spacing: 4) {
                        Circle().fill(Color.red).frame(width: 6, height: 6)
                        Text(state.localizedStatus).font(.system(size: 12, weight: .black)).foregroundColor(.white)
                    }
                } else if state.isFinished {
                    Text(state.localizedStatus).font(.system(size: 12, weight: .black)).foregroundColor(.gray)
                } else {
                    // Uhrzeit statt Countdown: der Countdown sah wie eine Spielzeit aus und lief nach dem
                    // Anpfiff weiter, bis der erste Spielstand ankam.
                    Text("\(labels.kickoffAt ?? "Anpfiff") \(attributes.kickoff, style: .time)")
                        .font(.system(size: 12, weight: .bold)).foregroundColor(.okNeon)
                }
            }

            HStack(spacing: 10) {
                Text(attributes.homeTeam)
                    .font(.system(size: 15, weight: .bold)).foregroundColor(.white)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                Text("\(state.homeGoals) : \(state.awayGoals)")
                    .font(.system(size: 30, weight: .black)).foregroundColor(.white)
                    .contentTransition(.numericText())
                    .fixedSize()
                Text(attributes.awayTeam)
                    .font(.system(size: 15, weight: .bold)).foregroundColor(.white)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Text("\(labels.yourTip) \(attributes.tipHome):\(attributes.tipAway)")
                    .font(.system(size: 12, weight: .semibold)).foregroundColor(.gray)
                if attributes.communityCount > 1 {
                    Text("· " + String(format: labels.groupsX, attributes.communityCount))
                        .font(.system(size: 12)).foregroundColor(.gray)
                }
                Spacer()
                Text("+\(pts) \(labels.points)")
                    .font(.system(size: 15, weight: .black))
                    .foregroundColor(pts > 0 ? .black : .gray)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(pts > 0 ? Color.okNeon : Color.okGray))
            }
        }
        .padding(16)
    }
}
