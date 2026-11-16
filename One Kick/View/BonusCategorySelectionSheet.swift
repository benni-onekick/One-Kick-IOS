//
//  BonusCategorySelectionSheet.swift
//  One Kick
//
//  Analog zu LeagueSelectionSheet – wählt aktive Bonus-Kategorien für eine Community.
//

import SwiftUI

private struct BonusCategory {
    let name: String
    let categories: [String]
}

struct BonusCategorySelectionSheet: View {
    @Binding var selected: Set<String>
    @Environment(\.dismiss) var dismiss

    private var groups: [BonusCategory] { [
        BonusCategory(name: LanguageManager.shared.t("settings.general"), categories: [
            "Torschützenkönig", "Meiste Vorlagen",
            "Meiste Tore (Team)", "Meiste Gegentore", "Endtabelle"
        ]),
        BonusCategory(name: LanguageManager.shared.t("bonusCat.groupSpecials"), categories: [
            "Meiste Zu-Null-Spiele"
        ]),
        BonusCategory(name: LanguageManager.shared.t("bonusCat.groupKO"), categories: [
            "Sieger tippen", "Finalisten tippen", "Halbfinalisten tippen"
        ]),
        BonusCategory(name: LanguageManager.shared.t("bonusCat.groupWM"), categories: [groupStageCategory])
    ] }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.oneKickBlack.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(groups.enumerated()), id: \.element.name) { idx, group in
                            VStack(alignment: .leading, spacing: 12) {
                                Text(group.name.uppercased())
                                    .font(.caption).bold()
                                    .foregroundColor(.oneKickNeon)
                                    .padding(.leading, 5)
                                    .padding(.horizontal)

                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 150), spacing: 12)],
                                    spacing: 12
                                ) {
                                    ForEach(group.categories, id: \.self) { cat in
                                        LeagueSelectionChip(
                                            title: localizedBonusCategory(cat),
                                            isSelected: isOn(cat),
                                            onTap: { toggle(cat) }
                                        )
                                    }
                                }
                                .padding(.horizontal)
                            }
                            .padding(.vertical, 20)

                            if idx < groups.count - 1 {
                                Divider()
                                    .background(Color.white.opacity(0.08))
                                    .padding(.horizontal)
                            }
                        }
                    }
                    .padding(.vertical, 8)
                }
            }
            .navigationTitle(LanguageManager.shared.t("bonusCat.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(LanguageManager.shared.t("bonusCat.all")) {
                        HapticManager.instance.impact(style: .light)
                        selected = Set(allBonusCategories)
                    }
                    .foregroundColor(.gray)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(LanguageManager.shared.t("action.done")) {
                        HapticManager.instance.impact(style: .light)
                        dismiss()
                    }
                    .font(.headline).foregroundColor(.oneKickNeon)
                }
            }
        }
    }

    private func isOn(_ cat: String) -> Bool {
        if cat == groupStageCategory {
            return wmGroupCategories.allSatisfy { selected.contains($0) }
        }
        return selected.contains(cat)
    }

    private func toggle(_ cat: String) {
        HapticManager.instance.impact(style: .light)
        if cat == groupStageCategory {
            if wmGroupCategories.allSatisfy({ selected.contains($0) }) {
                wmGroupCategories.forEach { selected.remove($0) }
            } else {
                wmGroupCategories.forEach { selected.insert($0) }
            }
        } else if selected.contains(cat) {
            selected.remove(cat)
        } else {
            selected.insert(cat)
        }
    }
}
