//
//  LeagueBrowserView.swift
//  One Kick
//
//  „Wettbewerbe entdecken": Einstieg von der Startseite. Reiner Browse-Modus — ein Tap NAVIGIERT in
//  die Wettbewerbs-Detailseite (Spielplan / Tabelle / Liga-News), im Gegensatz zur reinen An-/Abwahl
//  in GlobalCommunityLeagueSelectionView.
//

import SwiftUI

struct LeagueBrowserView: View {
    @Environment(\.dismiss) var dismiss

    // Katalog bewusst identisch zu GlobalCommunityLeagueSelectionView (Präsentationsdaten).
    private let categories: [(name: String, leagues: [String])] = [
        ("Deutscher Fußball", ["1. Bundesliga", "2. Bundesliga", "3. Liga", "DFB-Pokal"]),
        ("Europäische Club-Wettbewerbe", ["Champions League", "Europa League", "Conference League"]),
        ("Europäische Top-Ligen", ["Premier League", "La Liga", "Serie A", "Ligue 1", "Eredivisie", "Liga Portugal", "Super League", "Süper Lig"]),
        ("Internationale Ligen", ["MLS", "Saudi Pro League"]),
        ("Nationalmannschaften", ["Weltmeisterschaft", "Europameisterschaft", "Nations League"]),
        ("Frauenfußball", ["1. Frauen-Bundesliga", "Frauen Champions League"]),
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                Color.oneKickBlack.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(categories.enumerated()), id: \.element.name) { idx, cat in
                            VStack(alignment: .leading, spacing: 10) {
                                Text(cat.name.uppercased())
                                    .font(.caption).bold()
                                    .foregroundColor(.oneKickNeon)
                                    .padding(.horizontal)

                                ForEach(cat.leagues, id: \.self) { league in
                                    NavigationLink(destination: LeagueOverviewView(leagueName: league)) {
                                        HStack {
                                            Text(league)
                                                .font(.subheadline)
                                                .foregroundColor(.white)
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .foregroundColor(.gray.opacity(0.5))
                                                .font(.caption)
                                        }
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 12)
                                        .background(Color.oneKickDarkGray)
                                        .cornerRadius(12)
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.horizontal)
                                }
                            }
                            .padding(.vertical, 14)

                            if idx < categories.count - 1 {
                                Divider().background(Color.white.opacity(0.08)).padding(.horizontal)
                            }
                        }
                        Spacer(minLength: 80)
                    }
                    .padding(.top, 12)
                }
            }
            .navigationTitle("Wettbewerbe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(LanguageManager.shared.t("action.close")) { dismiss() }.foregroundColor(.white)
                }
            }
        }
    }
}

/// Eigenständige Wettbewerbs-Detailseite (unabhängig von Community-/Global-Kontext): Spielplan, Tabelle
/// und Liga-News. Bewusst OHNE „Rangliste"-Reiter (die braucht Global-Community-Kontext). Reuse:
/// GlobalLeagueBettingView (lädt Spiele selbst), StandingsSheet/GroupStandingsSheet, NewsService.
struct LeagueOverviewView: View {
    let leagueName: String

    // Fresh VM nur als Tipp-Speicher-Kontext für GlobalLeagueBettingView; KEIN globalVM.load()
    // → keine unnötige Global-Community-Last.
    @StateObject private var globalVM = GlobalCommunityViewModel()
    @State private var selectedTab = 0

    @State private var articles: [NewsArticle] = []
    @State private var isLoadingNews = false
    @State private var hasLoadedNews = false
    @State private var selectedArticle: IdentifiableURL?

    private let news = NewsService()
    private var leagueID: Int { LeagueMapper.getID(for: leagueName) }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $selectedTab) {
                Text(LanguageManager.shared.t("globalLeague.matchdays")).tag(0)
                Text(LanguageManager.shared.t("tipping.table")).tag(1)
                Text(LanguageManager.shared.t("tab.news")).tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.oneKickBlack)

            Divider().background(Color.white.opacity(0.08))

            Group {
                switch selectedTab {
                case 0:
                    GlobalLeagueBettingView(leagueName: leagueName, globalVM: globalVM)
                case 1:
                    tableTab
                default:
                    newsTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.oneKickBlack.ignoresSafeArea())
        .navigationTitle(leagueName)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $selectedArticle) { item in
            SafariView(url: item.url).ignoresSafeArea()
        }
    }

    @ViewBuilder
    private var tableTab: some View {
        if koLeagueNames.contains(leagueName) {
            GroupStandingsSheet(leagueID: leagueID, leagueName: leagueName, embedded: true)
        } else {
            StandingsSheet(leagueID: leagueID, leagueName: leagueName, embedded: true)
        }
    }

    @ViewBuilder
    private var newsTab: some View {
        ScrollView {
            VStack(spacing: 16) {
                if isLoadingNews {
                    ProgressView().tint(.oneKickNeon).padding(.top, 50)
                } else if articles.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "newspaper").font(.system(size: 40)).foregroundColor(.gray)
                        Text(LanguageManager.shared.t("news.noArticles"))
                            .foregroundColor(.gray).font(.subheadline)
                    }
                    .padding(.top, 50)
                } else {
                    ForEach(articles) { article in
                        if let url = URL(string: article.url),
                           url.scheme == "http" || url.scheme == "https" {
                            Button {
                                HapticManager.instance.impact(style: .light)
                                selectedArticle = IdentifiableURL(url: url)
                            } label: {
                                NewsCard(article: article)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Spacer(minLength: 40)
            }
            .padding(.horizontal)
            .padding(.top, 12)
        }
        .task {
            guard !hasLoadedNews else { return }
            hasLoadedNews = true
            isLoadingNews = true
            articles = await news.fetchLeagueNews(league: leagueName)
            isLoadingNews = false
        }
    }
}
