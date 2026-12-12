//
//  CreateBonusPerLeagueSheet.swift
//  One Kick
//
//  Bonus-Kategorien beim Gründen PRO WETTBEWERB wählen. Jeder Wettbewerb zeigt nur seine passenden
//  Kategorien (Liga: Endtabelle, Torschützenkönig …; Pokal/KO: Sieger, Finalisten …). Vorher galt eine
//  gemeinsame Auswahl für alle – die Bundesliga bekam dann z. B. „Sieger"/„Finalisten".
//

import SwiftUI

struct CreateBonusPerLeagueSheet: View {
    let leagues: Set<String>
    @Binding var bonusPerLeague: [String: Set<String>]

    @Environment(\.dismiss) private var dismiss

    /// Standard: alle passenden Kategorien außer WM-Gruppen (die aktiviert man bewusst).
    static func defaultCategories(for league: String) -> Set<String> {
        Set(bonusCategoriesForLeague(league, activeCategorySet: Set(allBonusCategories)))
            .subtracting(wmGroupCategories)
            .subtracting([leaguePhaseTableCategory])
    }

    private var sortedLeagues: [String] {
        leagues.filter { LeagueMapper.getID(for: $0) != 9999 }
            .sorted { LeagueMapper.sortOrder(for: $0) < LeagueMapper.sortOrder(for: $1) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.oneKickBlack.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 12) {
                        Text(LanguageManager.shared.t("createBonus.desc"))
                            .font(.caption).foregroundColor(.gray)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)

                        if sortedLeagues.isEmpty {
                            Text(LanguageManager.shared.t("createBonus.selectLeaguesFirst"))
                                .font(.subheadline).foregroundColor(.gray)
                                .multilineTextAlignment(.center)
                                .padding(.top, 40)
                        }

                        ForEach(sortedLeagues, id: \.self) { league in
                            NavigationLink(destination: LeagueBonusEditView(
                                leagueName: league,
                                isLocked: false,
                                bonusCatsPerLeague: $bonusPerLeague
                            )) {
                                HStack(spacing: 12) {
                                    Image(systemName: koLeagueNames.contains(league) ? "trophy.fill" : "soccerball")
                                        .font(.system(size: 16))
                                        .foregroundColor(koLeagueNames.contains(league) ? .yellow : .oneKickNeon)
                                        .frame(width: 30)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(league).font(.headline).foregroundColor(.white).lineLimit(1)
                                        Text(summary(for: league))
                                            .font(.caption).foregroundColor(.oneKickNeon).lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 12, weight: .bold)).foregroundColor(.gray)
                                }
                                .padding(16)
                                .background(Color.oneKickDarkGray)
                                .cornerRadius(14)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(LanguageManager.shared.t("bonusCat.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(LanguageManager.shared.t("action.done")) {
                        HapticManager.instance.impact(style: .light)
                        dismiss()
                    }
                    .font(.headline).foregroundColor(.oneKickNeon)
                }
            }
            .onAppear {
                // Vorbelegen, damit der Editor den Standard zeigt (er würde sonst „alle" annehmen).
                for league in sortedLeagues where bonusPerLeague[league] == nil {
                    bonusPerLeague[league] = Self.defaultCategories(for: league)
                }
            }
        }
    }

    private func summary(for league: String) -> String {
        let active = bonusCategoriesForLeague(league, activeCategorySet: bonusPerLeague[league] ?? [])
            .filter { !$0.hasPrefix("WM Gruppe") }
        let hasGroups = (bonusPerLeague[league] ?? []).contains { $0.hasPrefix("WM Gruppe") }
        var names = active.map { localizedBonusCategory($0) }
        if hasGroups { names.append(localizedBonusCategory(groupStageCategory)) }
        return names.isEmpty ? LanguageManager.shared.t("createForm.noneActive") : names.joined(separator: ", ")
    }
}
