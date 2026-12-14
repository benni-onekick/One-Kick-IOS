//
//  BonusLeagueCard.swift
//  One Kick
//
//  Aufklappbare Bonus-Karte pro Liga. Admin kann Kategorien ein-/ausschalten.
//

import SwiftUI
import FirebaseAuth

// MARK: - Bonus-Antwort-Modell (geteilt zwischen Punkte- und BonusTipp-View)

struct UserBonusEntry: Identifiable {
    let id: String           // userId / Firestore-Dokument-ID
    let displayName: String
    let answers: [String: String]   // "Liga|Kategorie": "Antwort"
}

// Alle möglichen Bonus-Kategorien (modul-weit, auch für CommunitySettingsView)
let allBonusCategories: [String] = [
    "Sieger tippen",
    "Finalisten tippen",
    "Halbfinalisten tippen",
    "Torschützenkönig",
    "Meiste Vorlagen",
    "Meiste Tore (Team)",
    "Meiste Gegentore",
    "Endtabelle",
    "Meiste Zu-Null-Spiele",
    "Ligaphase Top 8",
    "Ligaphase Tabelle",
    "WM Gruppe A", "WM Gruppe B", "WM Gruppe C", "WM Gruppe D",
    "WM Gruppe E", "WM Gruppe F", "WM Gruppe G", "WM Gruppe H",
    "WM Gruppe I", "WM Gruppe J", "WM Gruppe K", "WM Gruppe L"
]

/// Platzhalter in `activeBonusCategoriesPerLeague`, wenn für einen Wettbewerb bewusst KEINE Kategorie aktiv
/// ist (ein leeres Array bedeutet „nicht konfiguriert" → globaler Fallback).
let noBonusCategoriesMarker = "__none__"

/// Wettbewerbe mit 36er-Ligaphase vor der K.-o.-Runde → zusätzliche Kategorien „Ligaphase Top 8/Tabelle".
let leaguePhaseLeagueNames: Set<String> = ["Champions League", "Europa League", "Conference League"]
let leaguePhaseTop8Category = "Ligaphase Top 8"
let leaguePhaseTableCategory = "Ligaphase Tabelle"

/// Kategorien, deren Antwort eine geordnete Tabelle ist (nummeriert anzeigen, Abstandswertung).
func isRankingCategory(_ category: String) -> Bool {
    category == "Endtabelle" || category == leaguePhaseTop8Category
        || category == leaguePhaseTableCategory || category.hasPrefix("WM Gruppe")
}

let koLeagueNames: Set<String> = [
    "Champions League", "Europa League", "Conference League",
    "DFB-Pokal", "FA Cup", "Copa del Rey", "Coppa Italia", "Coupe de France",
    "Weltmeisterschaft", "Europameisterschaft", "Nations League",
    "WM Qualifikation", "EM Qualifikation",
    "Frauen Champions League", "Frauen WM", "Frauen EM"
]

/// Männer-Nationalmannschafts-Wettbewerbe, deren Spieler-Bonus (Torschützenkönig/„Meiste Vorlagen") die
/// feste Kaderliste der Männer-WM (`wmAllPlayerNames`) nutzt. Alle anderen — inkl. Frauen-WM/-EM (deren
/// Kader stehen nicht in dieser Liste) und Klub-Wettbewerbe — nutzen den Zwei-Schritt-Picker (Team → Kader).
let nationalTeamLeagueNames: Set<String> = [
    "Weltmeisterschaft", "Europameisterschaft", "Nations League",
    "WM Qualifikation", "EM Qualifikation"
]

/// Konsolidierte Anzeige-Kategorie für die 12 WM-Gruppen im Admin-Editor.
let groupStageCategory = "Gruppenphase Tabelle"

/// Lokalisierter Anzeigename einer Bonus-Kategorie. Die übergebene ID bleibt der
/// unveränderte Logik-/Firestore-Schlüssel (Scoring); nur die Anzeige wird übersetzt.
func localizedBonusCategory(_ id: String) -> String {
    let lm = LanguageManager.shared
    if id.hasPrefix("WM Gruppe ") {
        let letter = String(id.dropFirst("WM Gruppe ".count))
        return String(format: lm.t("bonus.cat.wmGroup"), letter)
    }
    if id == groupStageCategory { return lm.t("bonus.cat.groupStage") }
    switch id {
    case "Sieger tippen":            return lm.t("bonus.cat.winner")
    case "Finalisten tippen":        return lm.t("bonus.cat.finalists")
    case "Halbfinalisten tippen":    return lm.t("bonus.cat.semifinalists")
    case "Torschützenkönig":         return lm.t("bonus.cat.topScorer")
    case "Meiste Vorlagen":          return lm.t("bonus.cat.mostAssists")
    case "Meiste Tore (Team)":       return lm.t("bonus.cat.mostGoalsTeam")
    case "Meiste Gegentore":         return lm.t("bonus.cat.mostConceded")
    case "Endtabelle":               return lm.t("bonus.cat.finalTable")
    case "Meiste Zu-Null-Spiele":    return lm.t("bonus.cat.mostCleanSheets")
    case "Ligaphase Top 8":          return lm.t("bonus.cat.leaguePhaseTop8")
    case "Ligaphase Tabelle":        return lm.t("bonus.cat.leaguePhaseTable")
    default:                         return id
    }
}
/// Die 12 internen Gruppen-Schlüssel ("WM Gruppe A" … "WM Gruppe L").
let wmGroupCategories: [String] = wmGroupNames.map { "WM \($0)" }

/// Alle WÄHLBAREN Kategorien für eine Liga (Admin-Editor, unabhängig vom aktiven Set).
/// Liga-Typ entscheidet: Pokal/KO → Finalisten/Halbfinalisten; Liga → Endtabelle;
/// WM → zusätzlich "Gruppenphase Tabelle" (eine Zeile statt 12 Einzel-Gruppen).
func allBonusCategoriesForLeague(_ leagueName: String) -> [String] {
    let isKO = koLeagueNames.contains(leagueName)
    var cats: [String] = isKO
        ? ["Sieger tippen", "Finalisten tippen", "Halbfinalisten tippen", "Torschützenkönig",
           "Meiste Vorlagen", "Meiste Tore (Team)", "Meiste Gegentore"]
        : ["Torschützenkönig", "Meiste Vorlagen", "Meiste Tore (Team)",
           "Meiste Gegentore", "Endtabelle"]
    cats += ["Meiste Zu-Null-Spiele"]
    if leaguePhaseLeagueNames.contains(leagueName) { cats += [leaguePhaseTop8Category, leaguePhaseTableCategory] }
    if leagueName == "Weltmeisterschaft" { cats += [groupStageCategory] }
    return cats
}

/// Gibt die aktiven Bonus-Kategorien für eine Liga zurück (gefiltert nach activeCategorySet).
func bonusCategoriesForLeague(_ leagueName: String, activeCategorySet: Set<String>) -> [String] {
    let isKO = koLeagueNames.contains(leagueName)
    var cats: [String] = isKO
        ? ["Sieger tippen", "Finalisten tippen", "Halbfinalisten tippen", "Torschützenkönig", "Meiste Vorlagen",
           "Meiste Tore (Team)", "Meiste Gegentore"]
        : ["Torschützenkönig", "Meiste Vorlagen", "Meiste Tore (Team)", "Meiste Gegentore", "Endtabelle"]
    cats += ["Meiste Zu-Null-Spiele"]
    if leaguePhaseLeagueNames.contains(leagueName) { cats += [leaguePhaseTop8Category, leaguePhaseTableCategory] }
    if leagueName == "Weltmeisterschaft" {
        cats += wmGroupNames.map { "WM \($0)" }
    }
    return cats.filter { activeCategorySet.contains($0) }
}

struct BonusLeagueCard: View {
    let leagueName: String
    // nil = alle Kategorien aktiv; Set = nur diese aktiv
    var enabledCategories: Set<String>? = nil

    @State private var isExpanded = false

    private var isKO: Bool { koLeagueNames.contains(leagueName) }

    private var allCategoriesForLeague: [(icon: String, title: String, color: Color)] {
        var result: [(String, String, Color)] = []
        if isKO {
            result.append(("crown.fill",            "Sieger tippen",          .oneKickNeon))
            result.append(("trophy.fill",           "Finalisten tippen",      .oneKickNeon))
            result.append(("medal.fill",            "Halbfinalisten tippen",  Color(white: 0.75)))
            result.append(("person.fill",           "Torschützenkönig",       .oneKickNeon))
            result.append(("figure.stand",          "Meiste Vorlagen",        .oneKickNeon))
            result.append(("arrow.up.right",        "Meiste Tore (Team)",     .oneKickNeon))
            result.append(("arrow.down.right",      "Meiste Gegentore",       .red.opacity(0.8)))
        } else {
            result.append(("person.fill",           "Torschützenkönig",       .oneKickNeon))
            result.append(("figure.stand",          "Meiste Vorlagen",        .oneKickNeon))
            result.append(("arrow.up.right",        "Meiste Tore (Team)",     .oneKickNeon))
            result.append(("arrow.down.right",      "Meiste Gegentore",       .red.opacity(0.8)))
            result.append(("tablecells",            "Endtabelle",     .oneKickNeon))
        }
        result.append(("shield.lefthalf.filled",    "Meiste Zu-Null-Spiele",    .oneKickNeon))
        if leaguePhaseLeagueNames.contains(leagueName) {
            result.append(("list.number",           leaguePhaseTop8Category,  .oneKickNeon))
            result.append(("tablecells",            leaguePhaseTableCategory, .oneKickNeon))
        }
        if leagueName == "Weltmeisterschaft" {
            for groupName in wmGroupNames {
                result.append(("square.grid.2x2.fill", "WM \(groupName)", .oneKickNeon))
            }
        }
        return result
    }

    private var categories: [(icon: String, title: String, color: Color)] {
        guard let enabled = enabledCategories else { return allCategoriesForLeague }
        return allCategoriesForLeague.filter { enabled.contains($0.1) }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            Button(action: { withAnimation(.easeInOut(duration: 0.22)) { isExpanded.toggle() } }) {
                HStack(spacing: 12) {
                    Image(systemName: isKO ? "trophy.circle.fill" : "soccerball")
                        .font(.system(size: 20))
                        .foregroundColor(isKO ? .yellow : .oneKickNeon)
                        .frame(width: 36, height: 36)
                        .background((isKO ? Color.yellow : Color.oneKickNeon).opacity(0.1))
                        .clipShape(Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text(leagueName).font(.subheadline).bold().foregroundColor(.white).lineLimit(1)
                        Text(isKO ? "KO-Liga" : "Reguläre Saison").font(.caption2).foregroundColor(.gray)
                    }

                    Spacer()

                    if categories.isEmpty {
                        Text(LanguageManager.shared.t("bonusCard.noCategories")).font(.caption).foregroundColor(.gray.opacity(0.5))
                    } else {
                        Text("\(categories.count) Kategorien").font(.caption).foregroundColor(.gray)
                    }

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.bold()).foregroundColor(.gray)
                }
                .padding(16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded && !categories.isEmpty {
                Divider().background(Color.white.opacity(0.07)).padding(.horizontal, 16)

                VStack(spacing: 2) {
                    ForEach(Array(categories.enumerated()), id: \.offset) { _, cat in
                        HStack(spacing: 12) {
                            Image(systemName: cat.icon)
                                .font(.system(size: 13)).foregroundColor(cat.color)
                                .frame(width: 28, height: 28)
                                .background(cat.color.opacity(0.12)).clipShape(Circle())
                            Text(cat.title).font(.subheadline).foregroundColor(.white.opacity(0.9))
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold)).foregroundColor(.gray.opacity(0.5))
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                    }
                }
                .padding(.bottom, 8)
            }
        }
        .background(Color.oneKickDarkGray)
        .cornerRadius(18)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.06), lineWidth: 1))
    }
}

// MARK: - BonusAnswerCard (Punkteübersicht: zeigt alle Tipps nach Ligastart)

struct BonusAnswerCard: View {
    let leagueName: String
    var enabledCategories: Set<String>? = nil
    let entries: [UserBonusEntry]
    /// Server-abgeleitete korrekte Antworten dieser Liga (category → answer) → Punkte je Mitglied.
    var correctAnswers: [String: String] = [:]
    /// Zwischenstand „wenn jetzt Schluss wäre" (category → answer). Nur Vorschau, zählt nicht.
    var provisionalAnswers: [String: String] = [:]
    /// Plätze 1–3 (category → „1:A;2:B;3:C") – endgültig bzw. Zwischenstand.
    var correctPodium: [String: String] = [:]
    var provisionalPodium: [String: String] = [:]
    /// true = vor der Regeländerung ausgewertet → alte Punktwerte.
    var legacyScoring: Bool = false

    @State private var isExpanded = false

    private var isKO: Bool { koLeagueNames.contains(leagueName) }

    @State private var expandedRows: Set<String> = []

    /// Nur Kategorien, die es für diesen Wettbewerb gibt UND die aktiv sind (Bundesliga zeigt also nie
    /// Sieger/Finalisten/Halbfinalisten, abgewählte Kategorien fehlen ganz).
    private var categories: [String] {
        bonusCategoriesForLeague(leagueName, activeCategorySet: enabledCategories ?? Set(allBonusCategories))
    }

    private struct AnswerItem {
        let userId: String
        let name: String
        let answer: String
        let parts: [String]
        let isEmpty: Bool
        let points: Int
        /// true = Punkte sind nur eine Vorschau auf Basis des Zwischenstands.
        let isPreview: Bool
        let isMe: Bool
        /// Je Teil: Punkte + tatsächlicher Platz (leer, solange es weder Lösung noch Zwischenstand gibt).
        let breakdown: [(points: Int, actual: Int?)]
    }

    private func answers(for category: String) -> [AnswerItem] {
        let key = "\(leagueName)|\(category)"
        let final = correctAnswers[category] ?? ""
        let preview = final.isEmpty ? (provisionalAnswers[category] ?? "") : ""
        let reference = final.isEmpty ? preview : final
        let me = Auth.auth().currentUser?.uid
        return entries.map { e in
            let a = e.answers[key] ?? ""
            let pts = (a.isEmpty || reference.isEmpty) ? 0
                : BonusScoringEngine.score(userAnswer: a, correctAnswer: reference, category: category,
                                           podium: final.isEmpty ? provisionalPodium[category] : correctPodium[category],
                                           legacy: !final.isEmpty && legacyScoring)
            let parts = a.split(separator: ",")
                .map { localizedTeamName($0.trimmingCharacters(in: .whitespaces)) }
                .filter { !$0.isEmpty }
            let breakdown = (a.isEmpty || reference.isEmpty) ? []
                : BonusScoringEngine.partBreakdown(userAnswer: a, correctAnswer: reference, category: category,
                                                   legacy: !final.isEmpty && legacyScoring)
            return AnswerItem(userId: e.id, name: e.displayName,
                              answer: a.isEmpty ? "–" : parts.joined(separator: ", "),
                              parts: parts, isEmpty: a.isEmpty, points: pts,
                              isPreview: final.isEmpty && !preview.isEmpty, isMe: e.id == me,
                              breakdown: breakdown.count == parts.count ? breakdown : [])
        }
        // Eigene Tipps immer zuerst, danach alphabetisch.
        .sorted { $0.isMe != $1.isMe ? $0.isMe : $0.name < $1.name }
    }

    /// Eine Antwortzeile. Mehrteilige Antworten (Endtabelle, Finalisten …) sind eingeklappt einzeilig;
    /// Antippen zeigt die komplette Antwort – Endtabelle/Gruppen nummeriert.
    @ViewBuilder
    private func answerRow(_ item: AnswerItem, rowKey: String, numbered: Bool) -> some View {
        let expandable = item.parts.count > 1
        let expanded = expandedRows.contains(rowKey)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(item.isMe ? "\(item.name) (\(LanguageManager.shared.t("bonusCard.you")))" : item.name)
                    .font(.subheadline.weight(item.isMe ? .bold : .regular))
                    .foregroundColor(item.isMe ? .oneKickNeon : .white)
                    .lineLimit(1)
                Spacer()
                if !expanded {
                    Text(item.answer)
                        .font(.subheadline)
                        .foregroundColor(item.isEmpty ? .gray.opacity(0.5) : .oneKickNeon)
                        .lineLimit(1)
                }
                if expandable {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.bold()).foregroundColor(.gray)
                }
                HStack(spacing: 2) {
                    if item.isPreview {
                        Image(systemName: "clock").font(.system(size: 9))
                    }
                    Text("+\(item.points)")
                }
                .font(.caption.bold())
                .foregroundColor(item.points > 0
                                 ? (item.isPreview ? .oneKickNeon.opacity(0.6) : .oneKickNeon)
                                 : .gray.opacity(0.5))
                .frame(minWidth: 40, alignment: .trailing)
            }
            if expanded {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(item.parts.enumerated()), id: \.offset) { idx, part in
                        HStack(spacing: 8) {
                            Text(numbered ? "\(idx + 1). \(part)" : part)
                                .font(.subheadline).foregroundColor(.oneKickNeon)
                                .lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 4)
                            if idx < item.breakdown.count {
                                let b = item.breakdown[idx]
                                // Tatsächlicher Platz (bzw. Zwischenstand) – nur bei Tabellen/Gruppen.
                                if numbered, let actual = b.actual {
                                    Text(String(format: LanguageManager.shared.t("bonusCard.nowPlace"), actual + 1))
                                        .font(.caption)
                                        .foregroundColor(actual == idx ? .oneKickNeon : .gray)
                                }
                                Text("+\(b.points)")
                                    .font(.caption.bold())
                                    .foregroundColor(b.points > 0
                                                     ? (item.isPreview ? .oneKickNeon.opacity(0.6) : .oneKickNeon)
                                                     : .gray.opacity(0.5))
                                    .frame(minWidth: 32, alignment: .trailing)
                            }
                        }
                    }
                }
                .padding(.leading, 8)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 5)
        .background(item.isMe ? Color.oneKickNeon.opacity(0.05) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            guard expandable else { return }
            HapticManager.instance.impact(style: .light)
            withAnimation(.easeInOut(duration: 0.2)) {
                if expanded { expandedRows.remove(rowKey) } else { expandedRows.insert(rowKey) }
            }
        }
    }

    /// Übersetzt Team-/Nationen-Antworten (ggf. kommagetrennte Mehrfachauswahl) in die App-Sprache.
    /// Unbekannte Werte (z. B. Spielernamen) bleiben über `localizedTeamName` unverändert.
    private func localizedAnswer(_ raw: String) -> String {
        raw.split(separator: ",")
            .map { localizedTeamName($0.trimmingCharacters(in: .whitespaces)) }
            .joined(separator: ", ")
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: { withAnimation(.easeInOut(duration: 0.22)) { isExpanded.toggle() } }) {
                HStack(spacing: 12) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 14)).foregroundColor(.gray)
                        .frame(width: 36, height: 36)
                        .background(Color.gray.opacity(0.12)).clipShape(Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text(leagueName).font(.subheadline).bold().foregroundColor(.white).lineLimit(1)
                        Text(LanguageManager.shared.t("bonusCard.started")).font(.caption2).foregroundColor(.gray)
                    }

                    Spacer()
                    Text("\(entries.count) Tipper").font(.caption).foregroundColor(.gray)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.bold()).foregroundColor(.gray)
                }
                .padding(16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider().background(Color.white.opacity(0.07)).padding(.horizontal, 16)

                if categories.contains(where: { (correctAnswers[$0] ?? "").isEmpty && !(provisionalAnswers[$0] ?? "").isEmpty }) {
                    HStack(spacing: 6) {
                        Image(systemName: "clock").font(.caption2)
                        Text(LanguageManager.shared.t("bonusCard.previewHint"))
                            .font(.caption2)
                    }
                    .foregroundColor(.gray)
                    .padding(.horizontal, 16).padding(.top, 10)
                }

                VStack(alignment: .leading, spacing: 12) {
                    ForEach(categories, id: \.self) { category in
                        let items = answers(for: category)
                        VStack(alignment: .leading, spacing: 0) {
                            HStack {
                                Text(localizedBonusCategory(category))
                                    .font(.caption.bold()).foregroundColor(.gray)
                                Spacer()
                                if let c = correctAnswers[category], !c.isEmpty {
                                    Text("✓ \(localizedAnswer(c))")
                                        .font(.caption2.bold()).foregroundColor(.oneKickNeon)
                                        .lineLimit(1)
                                } else if let p = provisionalAnswers[category], !p.isEmpty {
                                    // Bei Tabellen nur die Spitze zeigen, die ganze Liste wäre zu lang.
                                    let shown = isRankingCategory(category)
                                        ? String(format: LanguageManager.shared.t("bonusCard.leaderX"),
                                                 localizedAnswer(p.components(separatedBy: ",").first ?? ""))
                                        : localizedAnswer(p)
                                    Text(String(format: LanguageManager.shared.t("bonusCard.currentlyX"), shown))
                                        .font(.caption2).foregroundColor(.gray)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 4)

                            ForEach(items, id: \.userId) { item in
                                answerRow(item, rowKey: "\(category)|\(item.userId)",
                                          numbered: isRankingCategory(category))
                            }
                            Divider().background(Color.white.opacity(0.06)).padding(.horizontal, 16)
                        }
                    }
                }
                .padding(.bottom, 8)
            }
        }
        .background(Color.oneKickDarkGray)
        .cornerRadius(18)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.06), lineWidth: 1))
    }
}
