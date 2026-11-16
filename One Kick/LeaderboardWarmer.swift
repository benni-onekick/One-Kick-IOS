//
//  LeaderboardWarmer.swift
//  One Kick
//
//  Stößt die vollständige Gesamt-Berechnung (CommunityPunkteViewModel.loadGesamtData) für ALLE
//  Communities zentral beim App-Start an — damit „Meine Platzierungen" (TippenView) die korrekten
//  Punkte zeigt, ohne dass man erst eine Community öffnen muss.
//
//  Pro Community wird der LeaderboardCache gefüllt und `.leaderboardUpdated` gepostet; TippenView
//  reagiert darauf und aktualisiert die Anzeige.
//

import Foundation

@MainActor
final class LeaderboardWarmer {
    static let shared = LeaderboardWarmer()
    private init() {}

    private var inFlight = false
    private var lastRun: Date = .distantPast
    private let throttle: TimeInterval = 5 * 60

    /// Warmt sequenziell den LeaderboardCache aller Communities. Sequenziell = rate-limit-schonend
    /// (nutzt Disk-Caches). Throttle verhindert wiederholtes Warmen bei jedem Resume.
    func warmAll(_ communities: [CommunityModel]) async {
        guard !inFlight, !communities.isEmpty else { return }
        guard Date().timeIntervalSince(lastRun) > throttle || lastRun == .distantPast else { return }
        inFlight = true
        lastRun = Date()
        defer { inFlight = false }

        // Der nutzer-sichtbaren Startseiten-Ladung Vorrang geben (Proxy-Cold-Start nicht verdrängen).
        try? await Task.sleep(nanoseconds: 3_000_000_000)

        for community in communities {
            // warmLeaderboard füllt den LeaderboardCache + postet .leaderboardUpdated.
            // Schlägt es fehl (kein Cache), wird die Community beim nächsten warmAll erneut versucht.
            await CommunityPunkteViewModel(community: community).warmLeaderboard()
        }
    }
}
