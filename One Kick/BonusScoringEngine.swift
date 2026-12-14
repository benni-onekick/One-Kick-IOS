//
//  BonusScoringEngine.swift
//  One Kick
//
//  Berechnet Bonus-Punkte pro Kategorie.
//
//  Aktuelle Regeln (ab Dez. 2026):
//    • Sieger:                    50 Pkt
//    • Finalisten/Halbfinalisten: 20 Pkt pro richtigem Team
//    • Einzelkategorien (Torschützenkönig, Vorlagen, Tore, Gegentore, Zu-Null):
//        Platz 1 = 30, Platz 2 = 20, Platz 3 = 10 (Wettkampf-Rangfolge, Gleichstand teilt den Platz).
//        Ohne Platzierungsdaten: 30 Pkt, wenn der Tipp unter den Führenden ist.
//    • Endtabelle / Ligaphase Tabelle: je Team 20 Pkt, −2 je Platz Abweichung (ab 10 Plätzen 0)
//    • Ligaphase Top 8:           wie Endtabelle, nur Teams, die wirklich Top 8 wurden
//    • Gruppen (WM/EM/Frauen):    10 Pkt richtiger Platz, 5 Pkt ein Platz daneben
//
//  Alte Regeln (`legacy`) für Wettbewerbe, die vor der Umstellung ausgewertet wurden (nicht rückwirkend):
//    Sieger 20 · Finalisten/Halbfinalisten 10 je Team · Einzelkategorien 10 · Endtabelle 5 je exakter
//    Position (+25 bei komplett richtig) · Gruppen 2 je exakter Position.
//

import Foundation

struct BonusScoringEngine {

    private static let singleCategories: Set<String> = [
        "Torschützenkönig", "Meiste Vorlagen", "Meiste Tore (Team)", "Meiste Gegentore", "Meiste Zu-Null-Spiele"
    ]

    /// - podium: Plätze 1–3 der Kategorie im Format „1:A;1:B;3:C" (vom Server), für die Staffelung.
    /// - legacy: alte Punktwerte (Auswertung vor der Regeländerung).
    static func score(
        userAnswer: String,
        correctAnswer: String,
        category: String,
        podium: String? = nil,
        legacy: Bool = false
    ) -> Int {
        let user    = userAnswer.trimmingCharacters(in: .whitespaces)
        let correct = correctAnswer.trimmingCharacters(in: .whitespaces)
        guard !user.isEmpty, !correct.isEmpty else { return 0 }

        if singleCategories.contains(category) {
            return scoreSingle(user: user, correct: correct, podium: podium, legacy: legacy)
        }

        switch category {
        case "Sieger tippen":
            return norm(user) == norm(correct) ? (legacy ? 20 : 50) : 0

        case "Finalisten tippen", "Halbfinalisten tippen":
            return scoreMultiPick(user: user, correct: correct, ptsEach: legacy ? 10 : 20)

        case "Endtabelle", "Ligaphase Tabelle":
            return legacy ? scoreTableLegacy(user: user, correct: correct)
                          : scoreTable(user: user, correct: correct)

        case "Ligaphase Top 8":
            return scoreTable(user: user, correct: correct, onlyTop: 8)

        default:
            if category.hasPrefix("WM Gruppe ") || category.hasPrefix("Gruppe ") {
                return legacy ? scoreGroupLegacy(user: user, correct: correct)
                              : scoreGroup(user: user, correct: correct)
            }
            return 0
        }
    }

    // MARK: Einzelkategorien

    private static func scoreSingle(user: String, correct: String, podium: String?, legacy: Bool) -> Int {
        let tip = norm(user)
        if legacy {
            return winners(correct).contains(tip) ? 10 : 0
        }
        if let podium, !podium.isEmpty {
            for entry in podium.components(separatedBy: ";") {
                let parts = entry.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2, let rank = Int(parts[0]), norm(parts[1]) == tip else { continue }
                switch rank {
                case 1:  return 30
                case 2:  return 20
                case 3:  return 10
                default: return 0
                }
            }
            return 0
        }
        // Keine Platzierungsdaten (ältere Server-Daten): nur Platz 1 erkennbar.
        return winners(correct).contains(tip) ? 30 : 0
    }

    /// Gleichstand an der Spitze: Lösung „A,B" → jeder davon zählt als Platz 1.
    private static func winners(_ correct: String) -> Set<String> {
        Set(correct.components(separatedBy: ",").map(norm))
    }

    // MARK: Tabellen

    /// Pro Mannschaft: 20 Punkte minus 2 je Platz Abstand zwischen getipptem und tatsächlichem Platz
    /// (nach oben wie unten), nie unter 0. Nicht getippte Mannschaften geben 0.
    static func endtabellePoints(tippedPosition: Int, actualPosition: Int) -> Int {
        max(0, 20 - 2 * abs(tippedPosition - actualPosition))
    }

    private static func scoreTable(user: String, correct: String, onlyTop: Int? = nil) -> Int {
        let u = list(user), c = list(correct)
        var tipped: [String: Int] = [:]
        for (i, team) in u.enumerated() where tipped[team] == nil { tipped[team] = i }
        var pts = 0
        for (actual, team) in c.enumerated() {
            if let onlyTop, actual >= onlyTop { break }
            guard let t = tipped[team] else { continue }
            pts += endtabellePoints(tippedPosition: t, actualPosition: actual)
        }
        return pts
    }

    private static func scoreTableLegacy(user: String, correct: String) -> Int {
        let u = list(user), c = list(correct)
        var pts = 0
        for (i, team) in c.enumerated() where i < u.count && u[i] == team { pts += 5 }
        if u == c { pts += 25 }
        return pts
    }

    /// Gruppen (4 Teams): 10 Punkte richtiger Platz, 5 Punkte ein Platz daneben.
    private static func scoreGroup(user: String, correct: String) -> Int {
        let u = list(user), c = list(correct)
        var tipped: [String: Int] = [:]
        for (i, team) in u.enumerated() where tipped[team] == nil { tipped[team] = i }
        var pts = 0
        for (actual, team) in c.enumerated() {
            guard let t = tipped[team] else { continue }
            switch abs(t - actual) {
            case 0:  pts += 10
            case 1:  pts += 5
            default: break
            }
        }
        return pts
    }

    private static func scoreGroupLegacy(user: String, correct: String) -> Int {
        let u = list(user), c = list(correct)
        var pts = 0
        for (i, team) in c.enumerated() where i < u.count && u[i] == team { pts += 2 }
        return pts
    }

    private static func scoreMultiPick(user: String, correct: String, ptsEach: Int) -> Int {
        Set(list(user)).intersection(Set(list(correct))).count * ptsEach
    }

    // MARK: Helfer

    private static func norm(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespaces).lowercased()
    }

    // MARK: Aufschlüsselung je Teil (Anzeige)

    /// Punkte je getipptem Eintrag (in Tipp-Reihenfolge) plus tatsächlicher Platz (0-basiert, nil = nicht in
    /// der Lösung bzw. ohne Platzbezug). Gleiche Regeln wie `score`; leer bei Einzelkategorien.
    static func partBreakdown(userAnswer: String, correctAnswer: String, category: String,
                              legacy: Bool = false) -> [(points: Int, actual: Int?)] {
        let u = list(userAnswer), c = list(correctAnswer)
        guard !userAnswer.trimmingCharacters(in: .whitespaces).isEmpty, !c.isEmpty else { return [] }
        var actualOf: [String: Int] = [:]
        for (i, team) in c.enumerated() where actualOf[team] == nil { actualOf[team] = i }
        let isGroup = category.hasPrefix("WM Gruppe ") || category.hasPrefix("Gruppe ")

        return u.enumerated().map { i, team in
            let actual = actualOf[team]
            switch category {
            case "Endtabelle", "Ligaphase Tabelle":
                guard let a = actual else { return (0, nil) }
                if legacy { return (a == i ? 5 : 0, a) }
                return (endtabellePoints(tippedPosition: i, actualPosition: a), a)
            case "Ligaphase Top 8":
                guard let a = actual else { return (0, nil) }
                return (a < 8 ? endtabellePoints(tippedPosition: i, actualPosition: a) : 0, a)
            case "Finalisten tippen", "Halbfinalisten tippen":
                return (actual != nil ? (legacy ? 10 : 20) : 0, nil)
            default:
                guard isGroup, let a = actual else { return (0, nil) }
                if legacy { return (a == i ? 2 : 0, a) }
                switch abs(i - a) {
                case 0:  return (10, a)
                case 1:  return (5, a)
                default: return (0, a)
                }
            }
        }
    }

    private static func list(_ s: String) -> [String] {
        s.components(separatedBy: ",").map(norm)
    }
}
