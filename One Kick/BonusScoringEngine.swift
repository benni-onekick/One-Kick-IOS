//
//  BonusScoringEngine.swift
//  One Kick
//
//  Berechnet Bonus-Punkte pro Kategorie anhand von Admin-Musterlösungen.
//  Punktwerte (festgelegt vom Community-Admin):
//    • Einzelwert-Kategorien:   10 Pkt bei Übereinstimmung. Bei Gleichstand an der Spitze enthält die
//                               Lösung mehrere Namen (kommagetrennt) → jeder davon zählt voll.
//    • Endtabelle:              je Mannschaft 20 Pkt bei richtigem Platz, 2 Pkt weniger pro Platz
//                               Abweichung (1 daneben = 18, 2 = 16 …), ab 10 Plätzen 0
//    • Finalisten tippen:       10 Pkt pro korrekt getipptem Team (max 20)
//    • Halbfinalisten tippen:   10 Pkt pro korrekt getipptem Team (max 40)
//

import Foundation

struct BonusScoringEngine {

    static func score(
        userAnswer: String,
        correctAnswer: String,
        category: String
    ) -> Int {
        let user    = userAnswer.trimmingCharacters(in: .whitespaces)
        let correct = correctAnswer.trimmingCharacters(in: .whitespaces)
        guard !user.isEmpty, !correct.isEmpty else { return 0 }

        switch category {
        case "Sieger tippen":
            return user.lowercased() == correct.lowercased() ? 20 : 0

        case "Torschützenkönig",
             "Meiste Vorlagen",
             "Meiste Tore (Team)",
             "Meiste Gegentore",
             "Meiste Zu-Null-Spiele":
            // Gleichstand: Lösung „A,B" → Tipp A oder B bekommt die volle Punktzahl.
            let winners = Set(correct.components(separatedBy: ",")
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
            return winners.contains(user.lowercased()) ? 10 : 0

        case "Endtabelle":
            return scoreEndtabelle(user: user, correct: correct)

        case "Finalisten tippen":
            return scoreMultiPick(user: user, correct: correct, ptsEach: 10)

        case "Halbfinalisten tippen":
            return scoreMultiPick(user: user, correct: correct, ptsEach: 10)

        default:
            if category.hasPrefix("WM Gruppe ") {
                return scoreWmGroup(user: user, correct: correct)
            }
            return 0
        }
    }

    /// WM-Gruppen: 2 Punkte pro korrekt platzierter Nation
    private static func scoreWmGroup(user: String, correct: String) -> Int {
        let u = user.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let c = correct.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        var pts = 0
        for (i, team) in c.enumerated() {
            if i < u.count && u[i] == team { pts += 2 }
        }
        return pts
    }

    /// Pro Mannschaft: 20 Punkte minus 2 je Platz Abstand zwischen getipptem und tatsächlichem Platz
    /// (nach oben wie unten), nie unter 0. Nicht getippte Mannschaften geben 0.
    static func endtabellePoints(tippedPosition: Int, actualPosition: Int) -> Int {
        max(0, 20 - 2 * abs(tippedPosition - actualPosition))
    }

    private static func scoreEndtabelle(user: String, correct: String) -> Int {
        let u = user.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let c = correct.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        var tipped: [String: Int] = [:]
        for (i, team) in u.enumerated() where tipped[team] == nil { tipped[team] = i }
        var pts = 0
        for (actual, team) in c.enumerated() {
            guard let t = tipped[team] else { continue }
            pts += endtabellePoints(tippedPosition: t, actualPosition: actual)
        }
        return pts
    }

    private static func scoreMultiPick(user: String, correct: String, ptsEach: Int) -> Int {
        let u = Set(user.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        let c = Set(correct.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        return u.intersection(c).count * ptsEach
    }
}
