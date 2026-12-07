//
//  NewsService.swift
//  One Kick
//
//  News über NewsData.io (https://newsdata.io/api/1/latest).
//  Free-Tier erlaubt kommerzielle Nutzung; Key liegt in Secrets.xcconfig (NEWS_API_KEY).
//

import Foundation
import SwiftUI
import Combine
import FirebaseAuth

class NewsService: ObservableObject {
    @Published var articles: [NewsArticle] = []
    @Published var personalizedArticles: [NewsArticle] = []
    @Published var transferArticles: [NewsArticle] = []
    @Published var isLoading = false
    @Published var isLoadingPersonalized = false
    @Published var isLoadingTransfers = false
    @Published var errorMessage: String?

    // Anfragen laufen über den Backend-Proxy; der NewsData.io-Key liegt serverseitig.
    private let baseURL = "https://europe-west1-one-kick-ff24b.cloudfunctions.net/newsProxy"

    // MARK: - Public

    func fetchNews() async {
        let fetched = await fetchArticles(query: "Fußball", language: "de")
        await MainActor.run { articles = fetched }
    }

    func fetchPersonalizedNews(teamNames: [String], leagueNames: [String]) async {
        await MainActor.run { isLoadingPersonalized = true }
        let terms = buildTerms(teams: teamNames, leagues: leagueNames)
        let query = terms.isEmpty ? "Fußball" : terms
        let fetched = await fetchArticles(query: query, language: "de")
        await MainActor.run {
            personalizedArticles = fetched
            isLoadingPersonalized = false
        }
    }

    func fetchTransferNews(teamNames: [String], leagueNames: [String]) async {
        await MainActor.run { isLoadingTransfers = true }
        // NewsData.io Free mag keine langen Boolean-Queries → bewusst einfach gehalten.
        let fetched = await fetchArticles(query: "Fußball Transfer", language: "de")
        await MainActor.run {
            transferArticles = fetched
            isLoadingTransfers = false
        }
    }

    /// News zu genau EINEM Wettbewerb (für die Wettbewerbs-Detailseite). Berührt bewusst keine der
    /// @Published-Arrays des News-Tabs, damit sich die Ansichten nicht gegenseitig überschreiben —
    /// gibt die Artikel direkt zurück.
    func fetchLeagueNews(league: String) async -> [NewsArticle] {
        let q = league.contains(" ") ? "\"\(league)\"" : league
        return await fetchArticles(query: q, language: "de")
    }

    // MARK: - Private

    private func buildTerms(teams: [String], leagues: [String]) -> String {
        // Max 4 Begriffe, Mehrwort-Namen in Anführungszeichen → kurze, gültige q-Query.
        let allTerms = Array(Set(teams + leagues)).prefix(4)
        return allTerms.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " OR ")
    }

    private func fetchArticles(query: String, language: String) async -> [NewsArticle] {
        var comp = URLComponents(string: baseURL)
        comp?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "language", value: language),
            URLQueryItem(name: "category", value: "sports")
        ]
        guard let url = comp?.url,
              let token = try? await Auth.auth().currentUser?.getIDToken() else { return [] }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let appCheck = await AppCheckSetup.token() {
            request.setValue(appCheck, forHTTPHeaderField: "X-Firebase-AppCheck")
        }

        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let response = AppLog.decode(NewsResponse.self, from: data) else {
            return []
        }
        return response.results.filter { !$0.title.isEmpty }
    }
}
