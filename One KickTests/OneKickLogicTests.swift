//
//  OneKickLogicTests.swift
//  One KickTests
//

import Testing
import Foundation
@testable import One_Kick

@MainActor
private func match(home: Int?, away: Int?) throws -> MatchData {
    let h = home.map(String.init) ?? "null"
    let a = away.map(String.init) ?? "null"
    let json = """
    {"fixture":{"id":1,"date":"2026-11-14T15:30:00+00:00","status":{"short":"FT","elapsed":90}},
     "league":{"id":78,"name":"Bundesliga","round":"Regular Season - 11"},
     "teams":{"home":{"id":1,"name":"A","logo":""},"away":{"id":2,"name":"B","logo":""}},
     "goals":{"home":\(h),"away":\(a)}}
    """
    return try JSONDecoder().decode(MatchData.self, from: Data(json.utf8))
}

@MainActor
struct TipPointsTests {
    @Test func exaktesErgebnisGibtSieben() throws {
        #expect(tipPoints(tip: (2, 1), match: try match(home: 2, away: 1)) == 7)
    }

    @Test func richtigeTordifferenzUndTendenz() throws {
        // 3:2 statt 2:1 → Differenz +2, Tendenz +3, keine Tore richtig
        #expect(tipPoints(tip: (3, 2), match: try match(home: 2, away: 1)) == 5)
    }

    @Test func nurTendenzUndEinTor() throws {
        // 2:0 statt 2:1 → Heimtore +1, Tendenz +3
        #expect(tipPoints(tip: (2, 0), match: try match(home: 2, away: 1)) == 4)
    }

    @Test func unentschiedenFalschesErgebnis() throws {
        // 1:1 statt 0:0 → Differenz +2, Tendenz +3
        #expect(tipPoints(tip: (1, 1), match: try match(home: 0, away: 0)) == 5)
    }

    @Test func falscheTendenzEinTorRichtig() throws {
        #expect(tipPoints(tip: (0, 1), match: try match(home: 2, away: 1)) == 1)
    }

    @Test func keinSpielstandGibtNull() throws {
        #expect(tipPoints(tip: (1, 0), match: try match(home: nil, away: nil)) == 0)
    }
}

@MainActor
struct BonusScoringTests {
    @Test func siegerZwanzigPunkteCaseInsensitive() {
        #expect(BonusScoringEngine.score(userAnswer: " bayern ", correctAnswer: "Bayern", category: "Sieger tippen") == 20)
    }

    @Test func einzelwertZehnPunkte() {
        #expect(BonusScoringEngine.score(userAnswer: "Kane", correctAnswer: "Kane", category: "Torschützenkönig") == 10)
        #expect(BonusScoringEngine.score(userAnswer: "Musiala", correctAnswer: "Kane", category: "Torschützenkönig") == 0)
    }

    @Test func endtabelleKomplettRichtigMitBonus() {
        #expect(BonusScoringEngine.score(userAnswer: "A, B, C", correctAnswer: "A,B,C", category: "Endtabelle") == 3 * 5 + 25)
    }

    @Test func endtabelleTeilweise() {
        #expect(BonusScoringEngine.score(userAnswer: "A, C, B", correctAnswer: "A, B, C", category: "Endtabelle") == 5)
    }

    @Test func finalistenReihenfolgeEgal() {
        #expect(BonusScoringEngine.score(userAnswer: "B, A", correctAnswer: "A, B", category: "Finalisten tippen") == 20)
        #expect(BonusScoringEngine.score(userAnswer: "A, X", correctAnswer: "A, B", category: "Finalisten tippen") == 10)
    }

    @Test func wmGruppeZweiProPosition() {
        #expect(BonusScoringEngine.score(userAnswer: "DE, FR, JP, CR", correctAnswer: "DE, JP, FR, CR", category: "WM Gruppe E") == 4)
    }

    @Test func leereAntwortUndUnbekannteKategorie() {
        #expect(BonusScoringEngine.score(userAnswer: "", correctAnswer: "A", category: "Sieger tippen") == 0)
        #expect(BonusScoringEngine.score(userAnswer: "A", correctAnswer: "A", category: "Gibt es nicht") == 0)
    }
}

@MainActor
struct LeagueKeyTests {
    @Test func normalisiertNamen() {
        #expect(GlobalBetManager.leagueKey("Premier League") == "premier_league")
        #expect(GlobalBetManager.leagueKey("LaLiga 2025/26") == "laliga_2025_26")
    }
}
