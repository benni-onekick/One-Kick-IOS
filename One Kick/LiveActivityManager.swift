//
//  LiveActivityManager.swift
//  One Kick
//
//  Startet die Live Activity für ein getipptes Spiel und meldet ihren Push-Token an Firestore
//  (`liveActivities/{activityId}`). Die Cloud Function `updateLiveActivities` schickt dann jede Minute
//  den aktuellen Spielstand per FCM/APNs – auch wenn die App geschlossen ist.
//

import ActivityKit
import FirebaseAuth
import FirebaseFirestore
import Foundation

@MainActor
final class LiveActivityManager: ObservableObject {
    static let shared = LiveActivityManager()

    @Published private(set) var runningFixtureIds: Set<Int> = []

    private let db = Firestore.firestore()

    private init() { refreshRunning() }

    var isAvailable: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    func isRunning(_ fixtureId: Int) -> Bool { runningFixtureIds.contains(fixtureId) }

    func refreshRunning() {
        runningFixtureIds = Set(Activity<LiveMatchAttributes>.activities
            .filter { $0.activityState == .active }
            .map(\.attributes.fixtureId))
    }

    /// Startet die Live Activity (nur aus der geöffneten App möglich).
    func start(match: MatchData, leagueName: String, tipHome: Int, tipAway: Int, communityCount: Int) {
        guard isAvailable, !isRunning(match.fixture.id),
              let uid = Auth.auth().currentUser?.uid else { return }
        let kickoff = ISO8601DateFormatter().date(from: match.fixture.date) ?? Date()
        let attributes = LiveMatchAttributes(
            fixtureId: match.fixture.id,
            league: leagueName,
            homeTeam: localizedTeamName(match.teams.home.name),
            awayTeam: localizedTeamName(match.teams.away.name),
            kickoff: kickoff,
            tipHome: tipHome,
            tipAway: tipAway,
            communityCount: communityCount)
        let state = LiveMatchAttributes.ContentState(
            homeGoals: match.goals.home ?? 0,
            awayGoals: match.goals.away ?? 0,
            status: match.fixture.status.short,
            elapsed: match.fixture.status.elapsed)

        do {
            // Veraltet, wenn 3 h nach Anpfiff kein Update mehr kam.
            let stale = kickoff.addingTimeInterval(3 * 3600)
            let activity = try Activity.request(
                attributes: attributes,
                content: ActivityContent(state: state, staleDate: stale),
                pushType: .token)
            runningFixtureIds.insert(match.fixture.id)
            AppLog.info("Live Activity gestartet: \(activity.id) für Fixture \(match.fixture.id)")

            Task {
                for await tokenData in activity.pushTokenUpdates {
                    let token = tokenData.map { String(format: "%02x", $0) }.joined()
                    try? await db.collection("liveActivities").document(activity.id).setData([
                        "userId": uid,
                        "fixtureId": match.fixture.id,
                        "pushToken": token,
                        "kickoff": Timestamp(date: kickoff),
                        "active": true,
                        "createdAt": FieldValue.serverTimestamp(),
                    ], merge: true)
                }
            }
            Task {
                for await stateUpdate in activity.activityStateUpdates where stateUpdate != .active {
                    // Vom Nutzer beendet oder abgelaufen → Server soll nichts mehr senden.
                    try? await db.collection("liveActivities").document(activity.id)
                        .setData(["active": false], merge: true)
                    refreshRunning()
                }
            }
        } catch {
            AppLog.error("Live Activity konnte nicht gestartet werden", error)
        }
    }

    func stop(fixtureId: Int) {
        for activity in Activity<LiveMatchAttributes>.activities where activity.attributes.fixtureId == fixtureId {
            Task {
                await activity.end(nil, dismissalPolicy: .immediate)
                try? await db.collection("liveActivities").document(activity.id)
                    .setData(["active": false], merge: true)
                refreshRunning()
            }
        }
    }
}
