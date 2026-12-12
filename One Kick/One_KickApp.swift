//
//  One_KickApp.swift
//  One Kick
//

import SwiftUI
import FirebaseCore
import FirebaseAuth

struct One_KickApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    @StateObject private var communityManager = CommunityManager()
    @StateObject private var newsService = NewsService()
    @StateObject private var authManager = AuthManager()
    @StateObject private var lm = LanguageManager.shared
    @StateObject private var updateChecker = AppUpdateChecker()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        AppCheckSetup.configure()   // muss VOR FirebaseApp.configure() laufen
        FirebaseApp.configure()
        AppCheckSetup.logDebugToken()
        KeyboardDoneAccessory.install()
        UIApplication.shared.registerForRemoteNotifications()
        Auth.auth().languageCode = "de"
        let cacheVersion = "v10"
        if UserDefaults.standard.string(forKey: "mpc_cache_version") != cacheVersion {
            MatchdayPointsCache.shared.clearAll()
            UserDefaults.standard.set(cacheVersion, forKey: "mpc_cache_version")
        }
        // Vollständiger Reset: In-Memory + Disk + MatchdayPoints für korrekte Punkte
        if UserDefaults.standard.string(forKey: "full_reset_v1") == nil {
            APIFootballService.clearSeasonMemoryCaches()
            MatchdayPointsCache.shared.clearAll()
            let fullResetDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("OneKickMatchCache")
            if let files = try? FileManager.default.contentsOfDirectory(atPath: fullResetDir.path) {
                for file in files where file.hasPrefix("season_v2_") {
                    try? FileManager.default.removeItem(at: fullResetDir.appendingPathComponent(file))
                }
            }
            UserDefaults.standard.set("done", forKey: "full_reset_v1")
            UserDefaults.standard.removeObject(forKey: "mpc_cache_version")
        }

        // Einmalig: ALLE season_v2_* Caches löschen — eingefrorene Live-Scores korrigieren
        if UserDefaults.standard.string(forKey: "season_staleLive_fix_v1") == nil {
            let cacheDir0 = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("OneKickMatchCache")
            if let files = try? FileManager.default.contentsOfDirectory(atPath: cacheDir0.path) {
                for file in files where file.hasPrefix("season_v2_") {
                    try? FileManager.default.removeItem(at: cacheDir0.appendingPathComponent(file))
                }
            }
            MatchdayPointsCache.shared.clearAll()
            UserDefaults.standard.set("done", forKey: "season_staleLive_fix_v1")
            // Versionierung zurücksetzen, damit mpc_cache_version wieder greift
            UserDefaults.standard.removeObject(forKey: "mpc_cache_version")
        }

        // Einmalig: Frauen Bundesliga (82) + Frauen CL (525) Saison-Caches löschen → Refetch 25/26
        if UserDefaults.standard.string(forKey: "frauenLeagues_cache_cleared_v2") == nil {
            let cacheDir2 = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("OneKickMatchCache")
            if let files = try? FileManager.default.contentsOfDirectory(atPath: cacheDir2.path) {
                for file in files where file.hasPrefix("season_v2_82_") || file.hasPrefix("season_v2_525_") {
                    try? FileManager.default.removeItem(at: cacheDir2.appendingPathComponent(file))
                }
            }
            MatchdayPointsCache.shared.clearForLeague(leagueId: 82)
            MatchdayPointsCache.shared.clearForLeague(leagueId: 525)
            UserDefaults.standard.set("done", forKey: "frauenLeagues_cache_cleared_v2")
        }

        // Einmalig: ALLE Ligue-1-Disk-Caches + mpc_ löschen (vergiftete Cache-Einträge aus alten Runs)
        if UserDefaults.standard.string(forKey: "sv_ligue1_fix") != "v4" {
            let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("OneKickMatchCache")
            if let files = try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path) {
                for file in files where file.hasPrefix("61_") || file.hasPrefix("season_v2_61_") {
                    try? FileManager.default.removeItem(at: cacheDir.appendingPathComponent(file))
                }
            }
            MatchdayPointsCache.shared.clearForLeague(leagueId: 61)
            UserDefaults.standard.set("v4", forKey: "sv_ligue1_fix")
        }

        // Einmalig: VOLLSTÄNDIGER Cache-Reset — löscht ALLE Round-Cache-Dateien + mpc_ + leaderboard
        // Behebt iOS vs. Android Punkte-Diskrepanz (iOS fehlte fetchFixturesByIds-Äquivalent)
        if UserDefaults.standard.string(forKey: "all_caches_v1") == nil {
            APIFootballService.clearAllDiskCaches()
            MatchdayPointsCache.shared.clearAll()
            LeaderboardCache.shared.clearAll()
            let defaults = UserDefaults.standard
            defaults.dictionaryRepresentation().keys
                .filter { $0.hasPrefix("lmd_") }
                .forEach { defaults.removeObject(forKey: $0) }
            UserDefaults.standard.set("done", forKey: "all_caches_v1")
            UserDefaults.standard.removeObject(forKey: "mpc_cache_version")
        }

        // Einmalig: Statistik-Cache leeren damit neue Punkte sofort erscheinen
        if UserDefaults.standard.string(forKey: "stats_cache_v1") == nil {
            UserDefaults.standard.dictionaryRepresentation().keys
                .filter { $0.hasPrefix("statsCache_v3_") }
                .forEach { UserDefaults.standard.removeObject(forKey: $0) }
            UserDefaults.standard.set("done", forKey: "stats_cache_v1")
        }

        // Einmalig: Community-Punkte werden jetzt server-autoritativ gelesen. Eingefrorene
        // lokale Match-Punkte-Caches löschen, damit divergente Geräte sofort den Server-Wert
        // übernehmen (behebt "Nutzer sieht sich selbst zu hoch").
        if UserDefaults.standard.string(forKey: "community_server_scores_v1") == nil {
            MatchdayPointsCache.shared.clearAll()
            LeaderboardCache.shared.clearAll()
            UserDefaults.standard.set("done", forKey: "community_server_scores_v1")
        }

        // Einmalig: Saisonwechsel 2026/27 — alle Saison-Disk-Caches (season_v2_*) + Punkte-/Leaderboard-
        // Caches leeren, damit die neue Saison frisch geladen wird und keine 2025er-Reste hängen.
        if UserDefaults.standard.string(forKey: "season_2026_reset_v1") == nil {
            APIFootballService.clearAllDiskCaches()
            MatchdayPointsCache.shared.clearAll()
            LeaderboardCache.shared.clearAll()
            // Alte "letzter Spieltag"-Merker (lmd_*) löschen — sonst landet man beim Öffnen einer Liga
            // auf dem alten Spieltag 33 (Fallback greift, solange die neue Saison noch keine Fixtures hat).
            let defaults = UserDefaults.standard
            defaults.dictionaryRepresentation().keys
                .filter { $0.hasPrefix("lmd_") }
                .forEach { defaults.removeObject(forKey: $0) }
            UserDefaults.standard.set("done", forKey: "season_2026_reset_v1")
        }

        // Einmalig: Alt-Flags der früheren Bonus-Sperre entfernen. Die Logik nutzt jetzt V3-Keys
        // (deadline-basiert); die V2-Flags wurden von der alten Blacklist-Logik teils fälschlich
        // gesetzt und werden nicht mehr gelesen — sie hier zu löschen hält UserDefaults sauber.
        if UserDefaults.standard.string(forKey: "bonus_flags_reset_v1") == nil {
            let defaults = UserDefaults.standard
            defaults.dictionaryRepresentation().keys
                .filter { $0.hasPrefix("bonusStarted_") || $0.hasPrefix("bonusStartedV2_") }
                .forEach { defaults.removeObject(forKey: $0) }
            defaults.set("done", forKey: "bonus_flags_reset_v1")
        }
    }
    
    var body: some Scene {
        WindowGroup {
            ZStack {
            Group {
                // DIE WEICHE: Bist du eingeloggt oder nicht?
                if authManager.isInitializing {
                    SplashView()
                        .preferredColorScheme(.dark)
                } else if authManager.isAuthenticated && authManager.needsOnboarding {
                    OnboardingFlowView()
                        .environmentObject(authManager)
                        .environmentObject(lm)
                        .preferredColorScheme(.dark)
                        .id(lm.currentLanguage)
                } else if authManager.isAuthenticated {
                    ContentView()
                        .environmentObject(communityManager)
                        .environmentObject(newsService)
                        .environmentObject(authManager)
                        .environmentObject(lm)
                        .preferredColorScheme(.dark)
                        .id(lm.currentLanguage)   // Erzwingt vollständigen Rebuild bei Sprachwechsel
                } else {
                    LoginView()
                        .environmentObject(authManager)
                        .environmentObject(lm)
                        .preferredColorScheme(.dark)
                        .id(lm.currentLanguage)
                }
            }
            .onOpenURL { url in
                guard url.scheme == "onekick" else { return }
                // Links aus den Widgets: onekick://tippen → Meine Tipps, onekick://community → Community.
                switch url.host {
                case "tippen":
                    communityManager.deepLinkResetTick += 1
                    communityManager.selectedTab = 1; return
                case "community":
                    communityManager.deepLinkResetTick += 1
                    communityManager.selectedTab = 4; return
                case "savetip":
                    WidgetTipSaver.save(url: url)
                    communityManager.deepLinkResetTick += 1
                    communityManager.selectedTab = 1; return
                default: break
                }
                guard url.host == "join",
                      let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                          .queryItems?.first(where: { $0.name == "code" })?.value
                else { return }
                communityManager.pendingJoinCode = code
            }

            // Update-Gate über ALLEM (auch Splash/Login): bei veralteter App blockierend.
            if updateChecker.state != .ok {
                UpdatePromptView(state: updateChecker.state,
                                 onDismiss: { updateChecker.state = .ok })
                    .environmentObject(lm)
                    .preferredColorScheme(.dark)
            }
            }
            .task { await updateChecker.check() }
            .onChange(of: scenePhase) { _, phase in
                // Beim Zurückkehren erneut prüfen → nach dem Update verschwindet das Gate.
                if phase == .active { Task { await updateChecker.check() } }
            }
        }
    }
}
