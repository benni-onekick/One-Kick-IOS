//
//  TeamFilterSheet.swift
//  One Kick
//
//  Teamfilter pro Wettbewerb: nur Spiele der ausgewählten Mannschaften werden in der Community
//  getippt und angezeigt (ein Spiel zählt, sobald Heim- ODER Auswärtsteam ausgewählt ist).
//  Keine Auswahl = alle Spiele.
//

import SwiftUI

struct TeamFilterSheet: View {
    let leagueName: String
    let onSave: ([Int]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<Int>

    init(leagueName: String, selectedTeamIds: [Int], onSave: @escaping ([Int]) -> Void) {
        self.leagueName = leagueName
        self.onSave = onSave
        _selected = State(initialValue: Set(selectedTeamIds))
    }

    var body: some View {
        NavigationStack {
            LeagueTeamsLoader(leagueName: leagueName, initialTeams: []) { teams in
                content(teams: teams.sorted {
                    $0.team.name.localizedCompare($1.team.name) == .orderedAscending
                })
            }
            .navigationTitle(leagueName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(LanguageManager.shared.t("action.cancel")) { dismiss() }
                        .foregroundColor(.white)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(LanguageManager.shared.t("action.save")) {
                        HapticManager.instance.impact(style: .medium)
                        onSave(selected.sorted())
                        dismiss()
                    }
                    .font(.headline).foregroundColor(.oneKickNeon)
                }
            }
        }
    }

    @ViewBuilder
    private func content(teams: [StandingEntry]) -> some View {
        ZStack {
            Color.oneKickBlack.ignoresSafeArea()
            List {
                Section {
                    Button(action: {
                        HapticManager.instance.impact(style: .light)
                        selected.removeAll()
                    }) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(LanguageManager.shared.t("teamFilter.allGames"))
                                    .font(.headline).foregroundColor(.white)
                                Text(LanguageManager.shared.t("teamFilter.allGamesDesc"))
                                    .font(.caption).foregroundColor(.gray)
                            }
                            Spacer()
                            if selected.isEmpty {
                                Image(systemName: "checkmark.circle.fill").foregroundColor(.oneKickNeon)
                            }
                        }
                    }
                    .listRowBackground(Color.oneKickDarkGray)
                } footer: {
                    Text(LanguageManager.shared.t("teamFilter.hint"))
                        .font(.caption).foregroundColor(.gray)
                }

                Section {
                    if teams.isEmpty {
                        Text(LanguageManager.shared.t("bonus.noTableData"))
                            .font(.subheadline).foregroundColor(.gray)
                            .listRowBackground(Color.oneKickDarkGray)
                    }
                    ForEach(teams, id: \.team.id) { entry in
                        Button(action: { toggle(entry.team.id) }) {
                            HStack(spacing: 12) {
                                // Bewusst ohne Vereinslogos (Lizenzrechte).
                                Text(teamNameWithFlag(entry.team.name))
                                    .foregroundColor(.white).lineLimit(1)
                                Spacer()
                                Image(systemName: selected.contains(entry.team.id)
                                      ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(selected.contains(entry.team.id) ? .oneKickNeon : .gray)
                            }
                        }
                        .listRowBackground(Color.oneKickDarkGray)
                    }
                } header: {
                    Text(LanguageManager.shared.t("teamFilter.onlyTeams"))
                        .font(.caption).bold().foregroundColor(.gray)
                }
            }
            .scrollContentBackground(.hidden)
        }
    }

    private func toggle(_ id: Int) {
        HapticManager.instance.impact(style: .light)
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }
}

/// Kurzbeschreibung des Teamfilters für Einstellungs-Zeilen: „Alle Spiele" bzw. „3 Mannschaften".
func teamFilterSummary(_ ids: [Int]?) -> String {
    let count = ids?.count ?? 0
    guard count > 0 else { return LanguageManager.shared.t("teamFilter.allGames") }
    return String(format: LanguageManager.shared.t("teamFilter.teamCount"), count)
}
