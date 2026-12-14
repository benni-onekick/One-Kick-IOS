//
//  AllCommunitiesView.swift
//  One Kick
//
//  NEU: Die Gesamtübersicht aller beigetretenen Ligen.
//  FIX: Leitet jetzt korrekt zur CommunityLeaguesView weiter.
//

import SwiftUI

struct AllCommunitiesView: View {
    @AppStorage("communitySort") private var sortMode = CommunitySortMode.rank.rawValue
    @ObservedObject private var rankStore = CommunityRankStore.shared
    @EnvironmentObject var manager: CommunityManager
    
    var body: some View {
        ZStack {
            Color.oneKickBlack.ignoresSafeArea()
            
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    
                    Text(String(format: LanguageManager.shared.t("allComm.titleX"), manager.communities.count))
                        .font(.headline)
                        .foregroundColor(.gray)
                        .padding(.top, 20)
                    
                    LazyVStack(spacing: 15) {
                        ForEach(CommunitySort.sorted(manager.communities,
                                                     by: CommunitySortMode(rawValue: sortMode) ?? .rank,
                                                     ranks: rankStore.ranks)) { community in
                            // Ziel ist die Leaderboard-Ansicht (Gesamt/Ligen/Bonus/Chat),
                            // identisch zur Hauptliste in CommunityView.
                            NavigationLink(destination: CommunityPunkteView(community: community)) {
                                CommunityRowCard(community: community)
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                    }
                    .padding(.horizontal)
                }
            }
            .navigationTitle(LanguageManager.shared.t("allComm.overview"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .task { await CommunityRankStore.shared.refresh(manager.communities) }
    }
}
