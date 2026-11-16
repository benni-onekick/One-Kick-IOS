//
//  NewsModels.swift
//  One Kick
//
//  Modell für die API-Antwort von NewsData.io (https://newsdata.io/api/1/latest)
//

import Foundation
import Combine

// Die oberste Ebene der Antwort
struct NewsResponse: Decodable {
    let status: String
    let results: [NewsArticle]
    let totalResults: Int?
    let nextPage: String?
}

// Ein einzelner Artikel.
// Property-Namen bleiben wie zuvor (title, description, url, urlToImage,
// publishedAt, source) → Views müssen nicht angepasst werden. Das Decoding
// mappt die NewsData.io-Feldnamen über CodingKeys + custom init.
struct NewsArticle: Identifiable, Decodable {
    let id = UUID() // Erstellen wir selbst für SwiftUI
    let title: String
    let description: String?
    let url: String
    let urlToImage: String?
    let publishedAt: String
    let source: Source

    private enum CodingKeys: String, CodingKey {
        case title
        case description
        case url        = "link"
        case urlToImage = "image_url"
        case publishedAt = "pubDate"
        case sourceName = "source_name"
        case sourceId   = "source_id"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title       = (try? c.decode(String.self, forKey: .title)) ?? ""
        description = try? c.decode(String.self, forKey: .description)
        url         = (try? c.decode(String.self, forKey: .url)) ?? ""
        urlToImage  = try? c.decode(String.self, forKey: .urlToImage)
        publishedAt = (try? c.decode(String.self, forKey: .publishedAt)) ?? ""
        let name = (try? c.decode(String.self, forKey: .sourceName))
            ?? (try? c.decode(String.self, forKey: .sourceId))
            ?? ""
        source = Source(name: name)
    }
}

struct Source: Codable {
    let name: String
}
