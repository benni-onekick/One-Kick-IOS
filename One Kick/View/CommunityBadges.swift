//
//  CommunityBadges.swift
//  One Kick
//
//  Abzeichen in den Ranglisten einer Community:
//  👑 Tabellenführer (Platz 1 Gesamt, aus der angezeigten Wertung) · ⭐ Wochensieger (Mo–So) in der Gesamtwertung;
//  🏅 Spieltagssieger · 🔥 Doppelsieger (zweimal in Folge) in der jeweiligen Liga-Rangliste.
//  Spieltags-/Wochensieger berechnet der Server (communities/{cid}/badges/current), Gleichstand → alle.
//

import FirebaseFirestore
import SwiftUI

struct CommunityBadgeData {
    var matchdayWinners: [String: Set<String>] = [:]   // Liga → uids
    var doubleWinners: [String: Set<String>] = [:]     // Liga → uids
    var weekWinners: Set<String> = []
}

@MainActor
final class CommunityBadgeStore: ObservableObject {
    static let shared = CommunityBadgeStore()
    @Published private(set) var data: [String: CommunityBadgeData] = [:]

    private init() {}

    func load(communityId: String) async {
        guard let snap = try? await Firestore.firestore().collection("communities").document(communityId)
            .collection("badges").document("current").getDocument(),
              let d = snap.data() else { return }
        var out = CommunityBadgeData()
        for (league, value) in d["matchday"] as? [String: Any] ?? [:] {
            guard let m = value as? [String: Any] else { continue }
            out.matchdayWinners[league] = Set(m["winners"] as? [String] ?? [])
            out.doubleWinners[league] = Set(m["double"] as? [String] ?? [])
        }
        out.weekWinners = Set((d["week"] as? [String: Any])?["winners"] as? [String] ?? [])
        data[communityId] = out
    }
}

/// Kleine Abzeichen-Reihe neben dem Namen.
struct BadgeIcons: View {
    let icons: [String]

    var body: some View {
        if !icons.isEmpty {
            HStack(spacing: 2) {
                ForEach(icons, id: \.self) { Text($0).font(.system(size: 13)) }
            }
            .accessibilityHidden(true)
        }
    }
}

/// Erklärung unter der Rangliste (nur wenn Abzeichen vergeben sind).
struct BadgeLegend: View {
    let items: [(icon: String, textKey: String)]

    var body: some View {
        if !items.isEmpty {
            HStack(spacing: 12) {
                ForEach(items, id: \.icon) { item in
                    HStack(spacing: 4) {
                        Text(item.icon).font(.system(size: 11))
                        Text(LanguageManager.shared.t(item.textKey)).font(.system(size: 10)).foregroundColor(.gray)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 6)
        }
    }
}
