//
//  CreateCommunityForm.swift
//  One Kick
//
//  UI-KOMPONENTE:
//  - Das Design für das Erstellen-Formular.
//  - Enthält: Logo-Upload, Name, Wettbewerb-Auswahl, Einsatz.
//

import SwiftUI

struct CreateCommunityForm: View {
    // Bindings: Daten kommen von der Eltern-View (CreateCommunityView)
    @Binding var groupName: String
    @Binding var groupStake: String
    @Binding var selectedLeagues: Set<String>
    @Binding var selectedBonusCategories: Set<String>
    @Binding var teamFilter: [String: [Int]]
    @Binding var communityLogo: UIImage?
    @Binding var resetSetting: ScoringResetSetting

    // Aktionen: Was passiert beim Tippen?
    var onLogoTap: () -> Void
    var onLeaguesTap: () -> Void
    var onBonusCategoriesTap: () -> Void
    var onTeamFilterTap: (String) -> Void

    @ObservedObject private var lm = LanguageManager.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 25) {
                
                // 1. LOGO UPLOAD (Runder Kreis mit Kamera/Bild)
                Button(action: {
                    HapticManager.instance.impact(style: .light)
                    onLogoTap()
                }) {
                    ZStack {
                        if let image = communityLogo {
                            // Wenn Bild da ist: Anzeigen
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 100, height: 100)
                                .clipShape(Circle())
                                .overlay(Circle().stroke(Color.oneKickNeon, lineWidth: 2))
                        } else {
                            // Wenn kein Bild: Platzhalter
                            Circle()
                                .fill(Color.oneKickDarkGray)
                                .frame(width: 100, height: 100)
                                .overlay(
                                    Image(systemName: "camera.fill")
                                        .font(.title)
                                        .foregroundColor(.gray)
                                )
                                .overlay(Circle().stroke(Color.white.opacity(0.1), lineWidth: 1))
                        }
                        
                        // Kleines Plus Icon (unten rechts am Kreis)
                        Circle()
                            .fill(Color.oneKickNeon)
                            .frame(width: 30, height: 30)
                            .overlay(Image(systemName: "plus").font(.caption).bold().foregroundColor(.black))
                            .offset(x: 35, y: 35)
                    }
                }
                .padding(.top, 20)
                
                // 2. NAME EINGABE
                VStack(alignment: .leading, spacing: 8) {
                    Text(lm.t("createForm.nameLabel"))
                        .font(.caption).foregroundColor(.gray)
                        .padding(.leading, 4)

                    TextField(lm.t("createForm.namePlaceholder"), text: $groupName)
                        .padding()
                        .background(Color.oneKickDarkGray)
                        .cornerRadius(12)
                        .foregroundColor(.white)
                        .font(.headline)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1), lineWidth: 1))
                }
                
                // 3. WETTBEWERBE WÄHLEN
                VStack(alignment: .leading, spacing: 8) {
                    Text(lm.t("createForm.competitions"))
                        .font(.caption).foregroundColor(.gray)
                        .padding(.leading, 4)
                    
                    Button(action: {
                        HapticManager.instance.impact(style: .medium)
                        onLeaguesTap()
                    }) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(lm.t("createForm.selectCompetitions"))
                                    .font(.headline)
                                    .foregroundColor(.white)

                                // Zeigt an, wie viele gewählt wurden
                                Text(selectedLeagues.isEmpty ? lm.t("createForm.noneSelected") : "\(selectedLeagues.count) \(lm.t("createForm.selectedSuffix"))")
                                    .font(.caption)
                                    .foregroundColor(.oneKickNeon)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundColor(.gray)
                        }
                        .padding()
                        .background(Color.oneKickDarkGray)
                        .cornerRadius(12)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1), lineWidth: 1))
                    }
                }
                
                // 3b. SPIELE PRO WETTBEWERB (optional: nur bestimmte Mannschaften)
                let filterableLeagues = selectedLeagues
                    .filter { LeagueMapper.getID(for: $0) != 9999 }
                    .sorted { LeagueMapper.sortOrder(for: $0) < LeagueMapper.sortOrder(for: $1) }
                if !filterableLeagues.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(lm.t("teamFilter.createTitle"))
                            .font(.caption).foregroundColor(.gray)
                            .padding(.leading, 4)

                        VStack(spacing: 0) {
                            ForEach(filterableLeagues, id: \.self) { leagueName in
                                Button(action: {
                                    HapticManager.instance.impact(style: .light)
                                    onTeamFilterTap(leagueName)
                                }) {
                                    HStack {
                                        Text(leagueName).font(.subheadline).foregroundColor(.white).lineLimit(1)
                                        Spacer()
                                        Text(teamFilterSummary(teamFilter[leagueName]))
                                            .font(.caption).foregroundColor(.oneKickNeon)
                                        Image(systemName: "chevron.right").foregroundColor(.gray)
                                    }
                                    .padding()
                                    .contentShape(Rectangle())
                                }
                                if leagueName != filterableLeagues.last {
                                    Divider().background(Color.white.opacity(0.06)).padding(.leading, 16)
                                }
                            }
                        }
                        .background(Color.oneKickDarkGray)
                        .cornerRadius(12)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1), lineWidth: 1))

                        Text(lm.t("teamFilter.sectionDesc"))
                            .font(.caption2).foregroundColor(.gray)
                            .padding(.leading, 4)
                    }
                }

                // 4. BONUS-TIPPS WÄHLEN
                VStack(alignment: .leading, spacing: 8) {
                    Text(lm.t("createForm.bonusTips"))
                        .font(.caption).foregroundColor(.gray)
                        .padding(.leading, 4)

                    Button(action: {
                        HapticManager.instance.impact(style: .medium)
                        onBonusCategoriesTap()
                    }) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(lm.t("createForm.selectBonusCats"))
                                    .font(.headline)
                                    .foregroundColor(.white)
                                Text(selectedBonusCategories.isEmpty
                                     ? lm.t("createForm.noneActive")
                                     : "\(selectedBonusCategories.count) \(lm.t("createForm.activeSuffix"))")
                                    .font(.caption)
                                    .foregroundColor(.oneKickNeon)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundColor(.gray)
                        }
                        .padding()
                        .background(Color.oneKickDarkGray)
                        .cornerRadius(12)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1), lineWidth: 1))
                    }
                }

                // NEUE WERTUNG (Standard: jedes Jahr am 1.8.)
                VStack(alignment: .leading, spacing: 8) {
                    Text(lm.t("reset.title"))
                        .font(.caption).foregroundColor(.gray)
                        .padding(.leading, 4)
                    ScoringResetPicker(setting: $resetSetting)
                        .padding()
                        .background(Color.oneKickDarkGray)
                        .cornerRadius(12)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1), lineWidth: 1))
                }

                // 5. EINSATZ (Optionales Feld)
                VStack(alignment: .leading, spacing: 8) {
                    Text(lm.t("createForm.stakeLabel"))
                        .font(.caption).foregroundColor(.gray)
                        .padding(.leading, 4)

                    TextField(lm.t("createForm.stakePlaceholder"), text: $groupStake)
                        .padding()
                        .background(Color.oneKickDarkGray)
                        .cornerRadius(12)
                        .foregroundColor(.white)
                        .font(.subheadline)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1), lineWidth: 1))
                }
                
                Spacer(minLength: 100) // Platzhalter, damit man nicht hinter den Button scrollt
            }
            .padding(.horizontal)
        }
        .scrollDismissesKeyboard(.interactively)
    }
}
