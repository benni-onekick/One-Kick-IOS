//
//  APIConfig.swift
//  One Kick
//
//  Keine API-Keys mehr im Client: Anfragen laufen über die Backend-Proxys
//  (Firebase Cloud Functions footballProxy/newsProxy), die die Keys serverseitig
//  als Secrets halten. Siehe SECRETS-SETUP.md.
//

import Foundation

enum APIConfig {
    /// Aktuelle Saison: 2026 = Spielzeit 2026/2027.
    /// Ab August 2027 auf 2027 hochsetzen. MUSS synchron mit CURRENT_SEASON in functions/index.ts sein.
    static let currentSeason: Int = 2026
}
