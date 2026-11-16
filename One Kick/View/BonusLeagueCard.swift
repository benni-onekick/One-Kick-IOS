//
//  BonusLeagueCard.swift
//  One Kick
//
//  Aufklappbare Bonus-Karte pro Liga. Admin kann Kategorien ein-/ausschalten.
//

import SwiftUI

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
    "WM Gruppe A", "WM Gruppe B", "WM Gruppe C", "WM Gruppe D",
    "WM Gruppe E", "WM Gruppe F", "WM Gruppe G", "WM Gruppe H",
    "WM Gruppe I", "WM Gruppe J", "WM Gruppe K", "WM Gruppe L"
]

let koLeagueNames: Set<String> = [
    "Champions League", "Europa League", "Conference League",
    "DFB-Pokal", "FA Cup", "Copa del Rey", "Coppa Italia", "Coupe de France",
    "Weltmeisterschaft", "Europameisterschaft", "Nations League",
    "WM Qualifikation", "EM Qualifikation",
    "Frauen Champions League", "Frauen WM", "Frauen EM"
]

/// Echte Nationalmannschafts-Wettbewerbe. Nur deren Spieler-Bonus (Torschützenkönig/„Meiste Vorlagen")
/// nutzt die feste WM/EM-Namensliste (`wmAllPlayerNames`). Alle anderen (Klub-)Wettbewerbe — inkl.
/// Champions/Europa/Conference League, Pokale, Frauen CL — nutzen den Zwei-Schritt-Picker (Team → Kader).
let nationalTeamLeagueNames: Set<String> = [
    "Weltmeisterschaft", "Europameisterschaft", "Nations League",
    "WM Qualifikation", "EM Qualifikation", "Frauen WM", "Frauen EM"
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
            result.append(("crown.fill",            "Sieger tippen",          .yellow))
            result.append(("trophy.fill",           "Finalisten tippen",      .yellow))
            result.append(("medal.fill",            "Halbfinalisten tippen",  Color(white: 0.75)))
            result.append(("person.fill",           "Torschützenkönig",       .oneKickNeon))
            result.append(("figure.stand",          "Meiste Vorlagen",        .cyan))
            result.append(("arrow.up.right",        "Meiste Tore (Team)",     .orange))
            result.append(("arrow.down.right",      "Meiste Gegentore",       .red.opacity(0.8)))
        } else {
            result.append(("person.fill",           "Torschützenkönig",       .oneKickNeon))
            result.append(("figure.stand",          "Meiste Vorlagen",        .cyan))
            result.append(("arrow.up.right",        "Meiste Tore (Team)",     .orange))
            result.append(("arrow.down.right",      "Meiste Gegentore",       .red.opacity(0.8)))
            result.append(("tablecells",            "Endtabelle",     .blue.opacity(0.8)))
        }
        result.append(("shield.lefthalf.filled",    "Meiste Zu-Null-Spiele",    .teal))
        if leagueName == "Weltmeisterschaft" {
            for groupName in wmGroupNames {
                result.append(("square.grid.2x2.fill", "WM \(groupName)", .orange))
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

    @State private var isExpanded = false

    private var isKO: Bool { koLeagueNames.contains(leagueName) }

    private var categories: [String] {
        let enabled = enabledCategories ?? Set(allBonusCategories)
        return allBonusCategories.filter { enabled.contains($0) }
    }

    private struct AnswerItem {
        let name: String
        let answer: String
        let isEmpty: Bool
        let points: Int
    }

    private func answers(for category: String) -> [AnswerItem] {
        let key = "\(leagueName)|\(category)"
        let correct = correctAnswers[category] ?? ""
        return entries.map { e in
            let a = e.answers[key] ?? ""
            let pts = (a.isEmpty || correct.isEmpty) ? 0
                : BonusScoringEngine.score(userAnswer: a, correctAnswer: correct, category: category)
            return AnswerItem(name: e.displayName,
                              answer: a.isEmpty ? "–" : localizedAnswer(a),
                              isEmpty: a.isEmpty, points: pts)
        }.sorted { $0.name < $1.name }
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
                                }
                            }
                            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 4)

                            ForEach(items, id: \.name) { item in
                                HStack(spacing: 8) {
                                    Text(item.name)
                                        .font(.subheadline).foregroundColor(.white)
                                    Spacer()
                                    Text(item.answer)
                                        .font(.subheadline)
                                        .foregroundColor(item.isEmpty ? .gray.opacity(0.5) : .oneKickNeon)
                                        .lineLimit(1)
                                    Text("+\(item.points)")
                                        .font(.caption.bold())
                                        .foregroundColor(item.points > 0 ? .oneKickNeon : .gray.opacity(0.5))
                                        .frame(minWidth: 30, alignment: .trailing)
                                }
                                .padding(.horizontal, 16).padding(.vertical, 5)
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
