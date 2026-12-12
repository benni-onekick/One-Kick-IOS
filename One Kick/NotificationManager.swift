//
//  NotificationManager.swift
//  One Kick
//

import UserNotifications
import Foundation

struct UntippedMatchEntry {
    let match: MatchData
    let communityIds: [String]
    /// Anzeigenamen parallel zu `communityIds` (für die Gruppen-Auswahl in der Benachrichtigung).
    var communityNames: [String] = []
}

// MARK: - Erinnerungszeiten

enum ReminderInterval: Int, CaseIterable, Identifiable {
    case h24 = 1440
    case h12 = 720
    case h3  = 180
    case h2  = 120
    case h1  = 60
    case m45 = 45
    case m30 = 30
    case m15 = 15
    case m10 = 10
    case m5  = 5

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .h24: return LanguageManager.shared.t("reminder.label.h24")
        case .h12: return LanguageManager.shared.t("reminder.label.h12")
        case .h3:  return LanguageManager.shared.t("reminder.label.h3")
        case .h2:  return LanguageManager.shared.t("reminder.label.h2")
        case .h1:  return LanguageManager.shared.t("reminder.label.h1")
        case .m45: return LanguageManager.shared.t("reminder.label.m45")
        case .m30: return LanguageManager.shared.t("reminder.label.m30")
        case .m15: return LanguageManager.shared.t("reminder.label.m15")
        case .m10: return LanguageManager.shared.t("reminder.label.m10")
        case .m5:  return LanguageManager.shared.t("reminder.label.m5")
        }
    }

    var notificationTitle: String {
        switch self {
        case .h24, .h12: return LanguageManager.shared.t("reminder.title.submit")
        case .h3:  return LanguageManager.shared.t("reminder.title.h3")
        case .h2:  return LanguageManager.shared.t("reminder.title.h2")
        case .h1:  return LanguageManager.shared.t("reminder.title.h1")
        case .m45: return LanguageManager.shared.t("reminder.title.m45")
        case .m30: return LanguageManager.shared.t("reminder.title.m30")
        case .m15: return LanguageManager.shared.t("reminder.title.m15")
        case .m10: return LanguageManager.shared.t("reminder.title.m10")
        case .m5:  return LanguageManager.shared.t("reminder.title.m5")
        }
    }

    var timeInterval: TimeInterval { TimeInterval(rawValue) * 60 }
    var idSuffix: String { "\(rawValue)m" }

    // Serialisierung: kommaseparierter String aus rawValues
    static let storageKey = "selectedReminderMinutes"

    static func load() -> Set<Int> {
        let raw = UserDefaults.standard.string(forKey: storageKey) ?? ""
        return Set(raw.split(separator: ",").compactMap { Int($0) })
    }

    static func save(_ selected: Set<Int>) {
        UserDefaults.standard.set(selected.sorted().map { "\($0)" }.joined(separator: ","),
                                  forKey: storageKey)
    }

    // Standard nach erstmaligem Erlauben: „1 Stunde vorher" – nur wenn noch keine Auswahl existiert.
    static func seedDefaultIfNeeded() {
        if load().isEmpty { save([ReminderInterval.h1.rawValue]) }
    }
}

class NotificationManager {
    static let shared = NotificationManager()
    private init() {}

    func requestPermission() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .badge])
        } catch {
            return false
        }
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    // Alle Erinnerungen neu planen — bestehende werden vorher gelöscht.
    // selectedMinutes: Set der gewählten Vorlaufzeiten in Minuten (z.B. {1440, 60, 5})
    func scheduleReminders(untippedMatches: [UntippedMatchEntry], selectedMinutes: Set<Int>) {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        guard !selectedMinutes.isEmpty else { return }

        let intervals = ReminderInterval.allCases.filter { selectedMinutes.contains($0.rawValue) }
        let isoFmt = ISO8601DateFormatter()
        var scheduled = 0

        let sorted = untippedMatches
            .compactMap { entry -> (UntippedMatchEntry, Date)? in
                guard let d = isoFmt.date(from: entry.match.fixture.date) else { return nil }
                return (entry, d)
            }
            .filter { $0.1 > Date() }
            .sorted { $0.1 < $1.1 }

        for (entry, kickoff) in sorted {
            guard scheduled < 60 else { break }
            let match  = entry.match
            let home   = localizedTeamName(match.teams.home.name)
            let away   = localizedTeamName(match.teams.away.name)
            let kickoffFmt = DateFormatter()
            kickoffFmt.locale = Locale(identifier: LanguageManager.shared.currentLanguage)
            kickoffFmt.setLocalizedDateFormatFromTemplate("EEE d.M. HH:mm")
            let lm = LanguageManager.shared
            let info: [String: Any] = [
                "fixtureId":      match.fixture.id,
                "homeTeam":       home,
                "awayTeam":       away,
                "leagueName":     LeagueMapper.getName(for: match.league.id) ?? match.league.name,
                "communityIds":   entry.communityIds,
                "communityNames": entry.communityNames,
                "kickoff":        kickoff.timeIntervalSince1970,
                "kickoffText":    kickoffFmt.string(from: kickoff),
                // Übergreifend-Einstellung → Vorauswahl der Gruppen in der Benachrichtigung.
                "crossTipping":   UserSettings.shared.crossCommunityTipping,
                // Texte lokalisiert mitgeben (die Extension hat keine eigenen Sprachdateien).
                "txtPrompt":      lm.t("notif.tip.prompt"),
                "txtAll":         lm.t("notif.tip.all"),
                "txtFor":         lm.t("notif.tip.for"),
            ]

            for interval in intervals {
                guard scheduled < 60 else { break }
                let fire = kickoff.addingTimeInterval(-interval.timeInterval)
                guard fire > Date() else { continue }
                add(id: "tip_\(interval.idSuffix)_\(match.fixture.id)",
                    title: interval.notificationTitle,
                    body: "\(home) – \(away)",
                    userInfo: info,
                    at: fire)
                scheduled += 1
            }
        }
    }

    private func add(id: String, title: String, body: String,
                     userInfo: [String: Any] = [:], at date: Date) {
        let content = UNMutableNotificationContent()
        content.title              = title
        content.body               = body
        content.sound              = .none
        content.categoryIdentifier = "TIP_MATCH"
        content.userInfo           = userInfo

        let comps   = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        )
    }
}
