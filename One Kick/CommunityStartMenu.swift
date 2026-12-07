//
//  CommunityStartMenu.swift
//  One Kick
//

import SwiftUI

struct CommunityStartMenu: View {
    @Environment(\.dismiss) var dismiss
    
    // NEU: Hier holen wir uns den Manager rein, um mit Firebase zu sprechen
    @EnvironmentObject var manager: CommunityManager
    @ObservedObject private var lm = LanguageManager.shared
    
    @State private var showCreateCommunity = false
    @State private var showJoinCommunity = false
    @State private var showGlobalJoin = false
    @State private var didJoinGlobal = false
    
    var body: some View {
        NavigationStack {
            ZStack {
                Color.oneKickBlack.ignoresSafeArea()
                
                VStack(spacing: 20) {
                    Text(lm.t("communityMenu.title"))
                        .font(.title2)
                        .bold()
                        .foregroundColor(.white)
                        .padding(.top, 20)
                        .padding(.bottom, 10)
                    
                    // Button: Liga erstellen
                    Button(action: { showCreateCommunity = true }) {
                        HStack {
                            Image(systemName: "plus.circle.fill")
                                .font(.title)
                            VStack(alignment: .leading) {
                                Text(lm.t("communityMenu.create.title"))
                                    .font(.headline)
                                Text(lm.t("communityMenu.create.subtitle"))
                                    .font(.caption)
                                    .foregroundColor(.gray)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundColor(.gray)
                        }
                        .padding()
                        .background(Color(UIColor.systemGray6).opacity(0.12))
                        .cornerRadius(15)
                        .foregroundColor(.oneKickNeon)
                    }
                    
                    // Button: Liga beitreten
                    Button(action: { showJoinCommunity = true }) {
                        HStack {
                            Image(systemName: "person.3.fill")
                                .font(.title)
                            VStack(alignment: .leading) {
                                Text(lm.t("communityMenu.join.title"))
                                    .font(.headline)
                                Text(lm.t("communityMenu.join.subtitle"))
                                    .font(.caption)
                                    .foregroundColor(.gray)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundColor(.gray)
                        }
                        .padding()
                        .background(Color(UIColor.systemGray6).opacity(0.12))
                        .cornerRadius(15)
                        .foregroundColor(.white)
                    }

                    // Button: Globaler Community beitreten
                    Button(action: { showGlobalJoin = true }) {
                        HStack {
                            Image(systemName: "globe.europe.africa.fill")
                                .font(.title)
                            VStack(alignment: .leading) {
                                Text(lm.t("communityMenu.global.title"))
                                    .font(.headline)
                                Text(lm.t("communityMenu.global.subtitle"))
                                    .font(.caption)
                                    .foregroundColor(.gray)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundColor(.gray)
                        }
                        .padding()
                        .background(Color(UIColor.systemGray6).opacity(0.12))
                        .cornerRadius(15)
                        .foregroundColor(.oneKickNeon)
                    }

                    Spacer()
                }
                .padding()
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(lm.t("action.close")) { dismiss() }
                        .foregroundColor(.gray)
                }
            }
            
            // --- HIER PASSIERT DIE FIREBASE MAGIE ---
            .sheet(isPresented: $showCreateCommunity) {
                CreateCommunityView(
                    onDismiss: {
                        showCreateCommunity = false
                    },
                    onCreate: { newCommunity in
                        // 1. Speichert die Liga in Firebase!
                        manager.addCommunity(newCommunity)
                        
                        // 2. Schließt die Fenster
                        showCreateCommunity = false
                        dismiss()
                    }
                )
            }
            // ----------------------------------------
            
            .sheet(isPresented: $showJoinCommunity) {
                JoinCommunitySheet().environmentObject(manager)
            }
            .sheet(isPresented: $showGlobalJoin, onDismiss: {
                // Nach dem Speichern auch das Startmenü schließen, nicht nur die Liga-Auswahl.
                if didJoinGlobal { dismiss() }
            }) {
                GlobalCommunityLeagueSelectionView(onSaved: { didJoinGlobal = true })
            }
        }
    }
}
