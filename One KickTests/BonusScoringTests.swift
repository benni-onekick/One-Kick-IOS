//
//  BonusScoringTests.swift
//  One KickTests
//
//  Absicherung der Bonus-Wertung (Stand Dez. 2026). Ausführen in Xcode mit ⌘U.
//

import Testing
@testable import One_Kick

@MainActor
struct BonusScoringTests {

    // MARK: Einzelkategorien – Platz 1/2/3 = 30/20/10

    @Test func torschuetzenkoenigPlatzEinsZweiDrei() {
        let podium = "1:P. Schick;2:N. Füllkrug;3:P. Tietz"
        #expect(BonusScoringEngine.score(userAnswer: "P. Schick", correctAnswer: "P. Schick",
                                         category: "Torschützenkönig", podium: podium) == 30)
        #expect(BonusScoringEngine.score(userAnswer: "N. Füllkrug", correctAnswer: "P. Schick",
                                         category: "Torschützenkönig", podium: podium) == 20)
        #expect(BonusScoringEngine.score(userAnswer: "P. Tietz", correctAnswer: "P. Schick",
                                         category: "Torschützenkönig", podium: podium) == 10)
        #expect(BonusScoringEngine.score(userAnswer: "H. Kane", correctAnswer: "P. Schick",
                                         category: "Torschützenkönig", podium: podium) == 0)
    }

    @Test func geteilterPlatzZaehltFuerAlle() {
        // Zwei auf Platz 1 → nächster ist Platz 3.
        let podium = "1:A;1:B;3:C"
        #expect(BonusScoringEngine.score(userAnswer: "B", correctAnswer: "A,B",
                                         category: "Meiste Vorlagen", podium: podium) == 30)
        #expect(BonusScoringEngine.score(userAnswer: "C", correctAnswer: "A,B",
                                         category: "Meiste Vorlagen", podium: podium) == 10)
    }

    @Test func ohnePodiumZaehltNurDerSieger() {
        #expect(BonusScoringEngine.score(userAnswer: "RB Leipzig", correctAnswer: "RB Leipzig",
                                         category: "Meiste Tore (Team)") == 30)
        #expect(BonusScoringEngine.score(userAnswer: "rb leipzig ", correctAnswer: "RB Leipzig",
                                         category: "Meiste Tore (Team)") == 30)
        #expect(BonusScoringEngine.score(userAnswer: "Bayern München", correctAnswer: "RB Leipzig",
                                         category: "Meiste Tore (Team)") == 0)
    }

    // MARK: Sieger / Finalisten / Halbfinalisten

    @Test func siegerFuenfzig() {
        #expect(BonusScoringEngine.score(userAnswer: "Real Madrid", correctAnswer: "Real Madrid",
                                         category: "Sieger tippen") == 50)
        #expect(BonusScoringEngine.score(userAnswer: "Barcelona", correctAnswer: "Real Madrid",
                                         category: "Sieger tippen") == 0)
    }

    @Test func finalistenZwanzigProTeam() {
        #expect(BonusScoringEngine.score(userAnswer: "Barcelona,Real Madrid", correctAnswer: "Real Madrid,PSG",
                                         category: "Finalisten tippen") == 20)
        #expect(BonusScoringEngine.score(userAnswer: "A,B,C,D", correctAnswer: "A,B,C,D",
                                         category: "Halbfinalisten tippen") == 80)
    }

    // MARK: Endtabelle – 20 Punkte, −2 je Platz Abweichung

    @Test func endtabellenFormel() {
        #expect(BonusScoringEngine.endtabellePoints(tippedPosition: 16, actualPosition: 16) == 20)
        #expect(BonusScoringEngine.endtabellePoints(tippedPosition: 16, actualPosition: 17) == 18)
        #expect(BonusScoringEngine.endtabellePoints(tippedPosition: 2, actualPosition: 0) == 16)
        #expect(BonusScoringEngine.endtabellePoints(tippedPosition: 0, actualPosition: 9) == 2)
        #expect(BonusScoringEngine.endtabellePoints(tippedPosition: 0, actualPosition: 10) == 0)
        #expect(BonusScoringEngine.endtabellePoints(tippedPosition: 0, actualPosition: 17) == 0)
    }

    @Test func endtabelleKomplett() {
        // Richtig: A,B,C. Tipp: B,A,C → A und B je 1 daneben (18+18), C richtig (20).
        #expect(BonusScoringEngine.score(userAnswer: "B,A,C", correctAnswer: "A,B,C",
                                         category: "Endtabelle") == 56)
    }

    @Test func ligaphaseTopAchtZaehltNurEchteTopAcht() {
        let table = (1...36).map { "T\($0)" }.joined(separator: ",")
        // T9 auf Platz 8 getippt → wurde nicht Top 8 → 0. T1 richtig → 20.
        let tip = "T1,T2,T3,T4,T5,T6,T7,T9"
        #expect(BonusScoringEngine.score(userAnswer: tip, correctAnswer: table,
                                         category: "Ligaphase Top 8") == 7 * 20)
    }

    // MARK: Gruppen – 10 richtig, 5 einen daneben

    @Test func gruppenWertung() {
        #expect(BonusScoringEngine.score(userAnswer: "A,B,C,D", correctAnswer: "A,B,C,D",
                                         category: "WM Gruppe A") == 40)
        #expect(BonusScoringEngine.score(userAnswer: "B,A,D,C", correctAnswer: "A,B,C,D",
                                         category: "WM Gruppe A") == 20)
    }

    // MARK: Alte Regeln (nicht rückwirkend)

    @Test func alteRegelnFuerFruehereAuswertungen() {
        #expect(BonusScoringEngine.score(userAnswer: "Real Madrid", correctAnswer: "Real Madrid",
                                         category: "Sieger tippen", legacy: true) == 20)
        #expect(BonusScoringEngine.score(userAnswer: "P. Schick", correctAnswer: "P. Schick",
                                         category: "Torschützenkönig", podium: "1:P. Schick", legacy: true) == 10)
        #expect(BonusScoringEngine.score(userAnswer: "A,B,C,D", correctAnswer: "A,B,C,D",
                                         category: "WM Gruppe A", legacy: true) == 8)
        #expect(BonusScoringEngine.score(userAnswer: "A,B,C", correctAnswer: "A,B,C",
                                         category: "Endtabelle", legacy: true) == 3 * 5 + 25)
    }

    // MARK: Aufschlüsselung je Platz = Gesamtpunkte

    @Test func aufschluesselungErgibtGesamtpunkte() {
        let cases: [(String, String, String)] = [
            ("B,A,C", "A,B,C", "Endtabelle"),
            ("T1,T2,T3,T4,T5,T6,T7,T9", (1...36).map { "T\($0)" }.joined(separator: ","), "Ligaphase Top 8"),
            ("B,A,D,C", "A,B,C,D", "WM Gruppe A"),
            ("Barcelona,Real Madrid", "Real Madrid,PSG", "Finalisten tippen"),
        ]
        for (tip, correct, category) in cases {
            let parts = BonusScoringEngine.partBreakdown(userAnswer: tip, correctAnswer: correct, category: category)
            #expect(parts.map(\.points).reduce(0, +)
                    == BonusScoringEngine.score(userAnswer: tip, correctAnswer: correct, category: category))
        }
        let table = BonusScoringEngine.partBreakdown(userAnswer: "B,A,C", correctAnswer: "A,B,C", category: "Endtabelle")
        #expect(table.map(\.actual) == [1, 0, 2])
        #expect(table.map(\.points) == [18, 18, 20])
    }

    // MARK: Live-Punkte (Live Activity / Widgets)

    @Test func livePunkteWieWertung() {
        let state = LiveMatchAttributes.ContentState(homeGoals: 2, awayGoals: 1, status: "2H", elapsed: 67)
        #expect(state.points(tipHome: 2, tipAway: 1) == 7)
        #expect(state.points(tipHome: 3, tipAway: 2) == 5)
        #expect(state.points(tipHome: 0, tipAway: 2) == 0)
        let notStarted = LiveMatchAttributes.ContentState(homeGoals: 0, awayGoals: 0, status: "NS", elapsed: nil)
        #expect(notStarted.points(tipHome: 0, tipAway: 0) == 0)
    }
}
