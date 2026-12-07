//
//  GlobalCommunityViewModel.swift
//  One Kick
//
//  Globale Community: Liga-übergreifendes Ranking aller App-Nutzer.
//  Ersetzt GlobalWmViewModel (entfernt: "WM 2026" IP-Branding).
//  Firestore: globalCommunityPoints/{leagueName}/{userId}
//             users/{userId}.globalCommunityLeagues: [String]
//

import SwiftUI
import FirebaseFirestore
import FirebaseAuth

// MARK: - Model

struct GlobalCommunityEntry: Identifiable {
    let id: String
    let displayName: String
    let points: Int
    let photoBase64: String?
}

// MARK: - ViewModel

@MainActor
class GlobalCommunityViewModel: ObservableObject {
    @Published var selectedLeagues: [String] = []
    @Published var pointsByLeague: [String: Int] = [:]
    @Published var rankByLeague: [String: Int] = [:]
    @Published var openTipsCountByLeague: [String: Int] = [:]
    @Published var isLoading = true
    @Published var selectedLeagueForLeaderboard: String? = nil

    var totalOpenTips: Int { openTipsCountByLeague.values.reduce(0, +) }

    private let db = Firestore.firestore()

    func load() async {
        guard let uid = Auth.auth().currentUser?.uid else { isLoading = false; return }
        isLoading = true

        // Gewählte Ligen aus users/{uid} laden
        if let userDoc = try? await db.collection("users").document(uid).getDocument(),
           let leagues = userDoc.data()?["globalCommunityLeagues"] as? [String] {
            selectedLeagues = leagues
        } else {
            selectedLeagues = []
        }

        // Punkte/Ränge aus den echten Tipps aller Nutzer ableiten (nicht aus dem
        // client-seitig gepflegten scores-Doc → zeigt alle Tipper) + offene Tipps.
        var pts: [String: Int] = [:]
        var rnk: [String: Int] = [:]
        var open: [String: Int] = [:]
        for league in selectedLeagues {
            // Eigenen Score frisch berechnen (eigene Tipps werden gefiltert gelesen → immer erlaubt),
            // damit die eigenen Punkte sicher erscheinen, auch falls der ungefilterte Bet-Read scheitert.
            await recomputeScore(for: league)
            let board = await loadLeaderboard(for: league)
            let myPoints = board.first(where: { $0.id == uid })?.points ?? 0
            pts[league] = myPoints
            rnk[league] = board.filter { $0.points > myPoints }.count + 1
            open[league] = await openTipsCount(for: league)
        }
        pointsByLeague = pts
        rankByLeague = rnk
        openTipsCountByLeague = open
        isLoading = false
    }

    /// Rangliste: ALLE Mitglieder der globalen Liga (auch ohne Tipp/0 Punkte),
    /// genau wie bei normalen Communities. Punkte aus den echten Tipps + Ergebnissen.
    func loadLeaderboard(for leagueName: String) async -> [GlobalCommunityEntry] {
        // 1) Mitglieder: alle Nutzer, die diese Liga in globalCommunityLeagues haben
        struct Member { var name: String; var photo: String? }
        var members: [String: Member] = [:]
        if let usersSnap = try? await db.collection("users")
            .whereField("globalCommunityLeagues", arrayContains: leagueName)
            .getDocuments() {
            for doc in usersSnap.documents {
                let d = doc.data()
                members[doc.documentID] = Member(
                    name: d["displayName"] as? String ?? String(doc.documentID.prefix(8)),
                    photo: d["photoBase64"] as? String)
            }
        }

        // 2) Tipps aller Nutzer dieser Liga
        let key = GlobalBetManager.leagueKey(leagueName)
        // Spicken-Schutz: eigene Tipps immer, fremde erst ab Anpfiff. Zwei UNABHÄNGIGE Queries —
        // schlägt eine fehl, trägt die andere weiterhin bei (Fallback bleibt: gespeicherte Scores).
        let betsRef = db.collection("globalCommunityBets").document(key).collection("bets")
        let myUid = Auth.auth().currentUser?.uid

        func docs(_ query: Query) async -> [QueryDocumentSnapshot] {
            do { return try await query.getDocuments().documents }
            catch { AppLog.info("🚨 global bets read (\(key)): \(error)"); return [] }
        }

        async let mineTask = docs(betsRef.whereField("userId", isEqualTo: myUid ?? "__none__"))
        async let startedTask = docs(betsRef.whereField(
            "kickoff", isLessThanOrEqualTo: Timestamp(date: BetManager.foreignBetsCutoff)))
        let (mineDocs, startedDocs) = await (mineTask, startedTask)

        var betDocsById: [String: QueryDocumentSnapshot] = [:]
        for doc in mineDocs + startedDocs { betDocsById[doc.documentID] = doc }
        let betDocs = Array(betDocsById.values)

        // 3) Ergebnisse (gleiche Quelle wie die Tipp-Ansicht – pro Runde bei KO/Turnieren)
        let results = await fetchResults(for: leagueName)

        // 4) Punkte je Nutzer aus Tipps; Tipper, die (noch) nicht als Mitglied geladen sind, ergänzen.
        //    Zahlen tolerant lesen (Int ODER Double ODER numerischer String); userId notfalls aus
        //    Doc-ID `{fixtureId}_{uid}` – robust gegen abweichende Schreibweisen älterer App-Versionen.
        var points: [String: Int] = [:]
        for doc in betDocs {
            let d = doc.data()
            guard let fid = fsInt(d["fixtureId"]),
                  let h   = fsInt(d["homeGoals"]),
                  let a   = fsInt(d["awayGoals"]) else { continue }
            let uidField = d["userId"] as? String
            let uid = (uidField?.isEmpty == false ? uidField : nil)
                ?? doc.documentID.split(separator: "_", maxSplits: 1).last.map(String.init)
                ?? ""
            guard !uid.isEmpty else { continue }
            if members[uid] == nil {
                members[uid] = Member(
                    name: d["displayName"] as? String ?? String(uid.prefix(8)),
                    photo: d["photoBase64"] as? String)
            }
            if let res = results[fid] {
                points[uid, default: 0] += Self.calcPoints(tip: (h, a), result: res)
            }
        }

        // 5) Gespeicherte Scores (read erlaubt) einlesen – Punkte = max(aus Tipps, Score).
        //    Greift, falls der ungefilterte Bet-Read (Regel) verweigert wird.
        if let scoresSnap = try? await db.collection("globalCommunityPoints")
            .document(key)
            .collection("scores")
            .getDocuments() {
            for doc in scoresSnap.documents {
                let d = doc.data()
                let uid = doc.documentID
                let score = d["points"] as? Int ?? 0
                if members[uid] == nil {
                    members[uid] = Member(
                        name: d["displayName"] as? String ?? String(uid.prefix(8)),
                        photo: d["photoBase64"] as? String)
                }
                points[uid] = max(points[uid] ?? 0, score)
            }
        }

        return members.map { uid, m in
            GlobalCommunityEntry(
                id: uid,
                displayName: m.name,
                points: points[uid] ?? 0,
                photoBase64: m.photo
            )
        }.sorted {
            $0.points != $1.points
                ? $0.points > $1.points
                : $0.displayName.localizedCompare($1.displayName) == .orderedAscending
        }
    }

    /// Spielergebnisse einer Liga – nutzt dieselbe Quelle wie die Tipp-Ansicht.
    /// KO/Turnier (maxMatchday == 0, z. B. WM): pro Runde laden (zuverlässige, gecachte Ergebnisse).
    /// Sonst: Saison-Fixtures. Verhindert das „0 Punkte trotz Tipps"-Problem bei der WM.
    private func fetchResults(for leagueName: String) async -> [Int: (home: Int, away: Int)] {
        let lid = LeagueMapper.getID(for: leagueName)
        let finished: Set<String> = ["FT", "AET", "PEN", "AWD", "WO"]
        var fixtures: [MatchData] = []
        if LeagueMapper.getMaxMatchday(for: leagueName) == 0 {
            for round in await api.fetchAllRounds(for: lid) {
                fixtures += await api.fetchMatchesForRoundCached(lid, round: round)
            }
        } else {
            fixtures = await api.fetchAllSeasonFixtures(for: lid)
        }
        var results: [Int: (home: Int, away: Int)] = [:]
        for m in fixtures where finished.contains(m.fixture.status.short) {
            results[m.fixture.id] = (m.goals.home ?? 0, m.goals.away ?? 0)
        }
        return results
    }

    /// Anzahl der noch ungetippten, nicht angepfiffenen Spiele des aktuellen Spieltags.
    private func openTipsCount(for leagueName: String) async -> Int {
        let lid = LeagueMapper.getID(for: leagueName)
        let max = LeagueMapper.getMaxMatchday(for: leagueName)
        let r = await api.determineDisplayRoundWithMatches(for: lid, maxMatchday: max == 0 ? 999 : max)
        let upcoming = r.matches.filter { ["NS", "TBD"].contains($0.fixture.status.short) }
        guard !upcoming.isEmpty else { return 0 }
        let myBets = await globalBets.loadGlobalBets(league: leagueName)
        return upcoming.filter { myBets[$0.fixture.id] == nil }.count
    }

    private let api = APIFootballService()
    private let globalBets = GlobalBetManager()

    /// Lädt die eigenen globalen Tipps einer Liga (für die Spieltage-Ansicht).
    func loadGlobalBets(for league: String) async -> [Int: (home: Int, away: Int)] {
        await globalBets.loadGlobalBets(league: league)
    }

    /// Lädt die globalen Tipps eines bestimmten Mitglieds (für die Fremd-Ansicht in der Rangliste).
    func loadGlobalBets(for league: String, userId: String) async -> [Int: (home: Int, away: Int)] {
        await globalBets.loadGlobalBets(league: league, userId: userId)
    }

    /// Berechnet den eigenen Score einer globalen Liga aus den globalen Tipps + Ergebnissen
    /// und schreibt ihn nach globalCommunityPoints/{leagueKey}/scores/{uid}.
    func recomputeScore(for league: String) async {
        guard let uid = Auth.auth().currentUser?.uid else { return }
        let bets = await globalBets.loadGlobalBets(league: league)
        guard !bets.isEmpty else { return }

        let results = await fetchResults(for: league)

        var total = 0
        for (fid, tip) in bets {
            guard let res = results[fid] else { continue }
            total += Self.calcPoints(tip: tip, result: res)
        }

        // Anzeigename/Bild für die Rangliste
        let userDoc = try? await db.collection("users").document(uid).getDocument()
        var data: [String: Any] = [
            "points":    total,
            "updatedAt": FieldValue.serverTimestamp()
        ]
        data["displayName"] = userDoc?.data()?["displayName"] as? String
            ?? Auth.auth().currentUser?.email?.components(separatedBy: "@").first
            ?? String(uid.prefix(8))
        if let photo = userDoc?.data()?["photoBase64"] as? String { data["photoBase64"] = photo }

        try? await db.collection("globalCommunityPoints")
            .document(league.toFirestoreKey())
            .collection("scores")
            .document(uid)
            .setData(data, merge: true)
    }

    /// Standard-Punkte: 1 Heim + 1 Auswärts + 2 Tordifferenz + 3 Tendenz.
    static func calcPoints(tip: (home: Int, away: Int), result: (home: Int, away: Int)) -> Int {
        var p = 0
        if tip.home == result.home { p += 1 }
        if tip.away == result.away { p += 1 }
        let td = tip.home - tip.away, rd = result.home - result.away
        if td == rd { p += 2 }
        let tr = td > 0 ? 1 : (td < 0 ? -1 : 0)
        let rr = rd > 0 ? 1 : (rd < 0 ? -1 : 0)
        if tr == rr { p += 3 }
        return p
    }

    func saveLeagues(_ leagues: [String]) async {
        guard let uid = Auth.auth().currentUser?.uid else { return }
        let current = Set(selectedLeagues)
        let new = Set(leagues)
        let removed = current.subtracting(new)

        // Entfernte Ligen: Score löschen
        for league in removed {
            try? await db.collection("globalCommunityPoints")
                .document(league.toFirestoreKey())
                .collection("scores")
                .document(uid)
                .delete()
        }

        try? await db.collection("users").document(uid).setData(
            ["globalCommunityLeagues": leagues], merge: true
        )
        selectedLeagues = leagues
        // Andere Instanzen (Community-/Tippen-Tab) sollen den neuen Stand sofort zeigen.
        NotificationCenter.default.post(name: .globalLeaguesChanged, object: nil)
        await load()
    }
}

// Firestore-Zahl robust als Int lesen: deckt Int64 UND Double (NSNumber) sowie numerischen String.
// Nötig, weil ältere App-Versionen Tipp-Zahlen teils als Double gespeichert haben.
func fsInt(_ v: Any?) -> Int? {
    if let n = v as? NSNumber { return n.intValue }
    if let s = v as? String   { return Int(s) }
    return nil
}

// Liga-Namen → Firestore-sichere Dokument-IDs
private extension String {
    func toFirestoreKey() -> String {
        self.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: " ", with: "_")
            .lowercased()
    }
}
