//
//  BetManager.swift
//  One Kick
//
//  Milestone B: Tipps in Firestore speichern und laden.
//  Pfad: communities/{communityId}/bets/{fixtureId}_{userId}
//

import Foundation
import FirebaseFirestore
import FirebaseAuth

class BetManager {
    private let db = Firestore.firestore()

    func saveBet(fixtureId: Int, communityId: String, homeGoals: Int, awayGoals: Int, kickoff: Date) async throws {
        guard let userId = Auth.auth().currentUser?.uid else { return }

        let data: [String: Any] = [
            "userId":      userId,
            // E-Mail wird nicht mehr gespeichert (Privacy); aus Altbeständen progressiv entfernen.
            "email":       FieldValue.delete(),
            "fixtureId":   fixtureId,
            "communityId": communityId,
            "homeGoals":   homeGoals,
            "awayGoals":   awayGoals,
            "kickoff":     Timestamp(date: kickoff),
            "createdAt":   Timestamp()
        ]

        try await db.collection("communities")
            .document(communityId)
            .collection("bets")
            .document("\(fixtureId)_\(userId)")
            .setData(data, merge: true)

        AppEvent.betPlaced()
        AppLog.info("Tipp gespeichert: Fixture \(fixtureId) in Community \(communityId)")
    }

    /// Speichert in allen Communities parallel. Rückgabe: IDs der Communities, in denen das Speichern
    /// fehlgeschlagen ist (leer = alles gespeichert). Fehler werden geloggt, nicht verschluckt.
    @discardableResult
    func saveBetToMultipleCommunities(fixtureId: Int, communityIds: [String], homeGoals: Int, awayGoals: Int, kickoff: Date) async -> [String] {
        await withTaskGroup(of: String?.self) { group in
            for cid in communityIds {
                group.addTask {
                    do {
                        try await self.saveBet(fixtureId: fixtureId, communityId: cid, homeGoals: homeGoals, awayGoals: awayGoals, kickoff: kickoff)
                        return nil
                    } catch {
                        AppLog.error("Tipp speichern fehlgeschlagen (Community \(cid), Fixture \(fixtureId))", error)
                        return cid
                    }
                }
            }
            var failed: [String] = []
            for await cid in group { if let cid { failed.append(cid) } }
            return failed
        }
    }

    /// Eigene Tipps einer Community: fixtureId → (Heim, Auswärts).
    func loadMyTips(communityId: String) async -> [Int: (h: Int, a: Int)] {
        guard let userId = Auth.auth().currentUser?.uid,
              let snap = try? await db.collection("communities").document(communityId)
                .collection("bets").whereField("userId", isEqualTo: userId).getDocuments() else { return [:] }
        var out: [Int: (h: Int, a: Int)] = [:]
        for doc in snap.documents {
            let d = doc.data()
            if let f = fsInt(d["fixtureId"]), let h = fsInt(d["homeGoals"]), let a = fsInt(d["awayGoals"]) {
                out[f] = (h, a)
            }
        }
        return out
    }

    /// Eigene Tipps auf Spiele, die seit `since` angepfiffen wurden (über alle Runden): Fixture → Anpfiff.
    func myRecentTipFixtureIds(communities: [CommunityModel], since: Date) async -> [Int: Date] {
        guard let userId = Auth.auth().currentUser?.uid else { return [:] }
        var out: [Int: Date] = [:]
        for c in communities {
            guard let cid = c.id,
                  let snap = try? await db.collection("communities").document(cid).collection("bets")
                    .whereField("userId", isEqualTo: userId)
                    .getDocuments() else { continue }
            for doc in snap.documents {
                if let k = (doc.data()["kickoff"] as? Timestamp)?.dateValue(), k >= since, k <= Date(),
                   let f = fsInt(doc.data()["fixtureId"]) { out[f] = k }
            }
        }
        return out
    }

    func loadBets(communityId: String) async -> Set<Int> {
        guard let userId = Auth.auth().currentUser?.uid else { return [] }

        do {
            let snapshot = try await db.collection("communities")
                .document(communityId)
                .collection("bets")
                .whereField("userId", isEqualTo: userId)
                .getDocuments()

            let ids = snapshot.documents.compactMap { fsInt($0.data()["fixtureId"]) }
            return Set(ids)
        } catch {
            AppLog.error("Fehler beim Laden der Bets", error)
            return []
        }
    }

    /// Stichzeit für „fremde Tipps sichtbar" — bewusst 5 Minuten in der Vergangenheit.
    /// Die Firestore-Rule prüft `kickoff <= request.time` (Serverzeit) pro Dokument. Geht die
    /// Geräteuhr vor, lieferte `kickoff <= Gerätezeit` Dokumente, die die Regel verletzen, und die
    /// GANZE Query würde abgelehnt. Der Puffer fängt realistische Uhr-Drift ab; fremde Tipps
    /// erscheinen dadurch erst kurz nach Anpfiff — das Spiel läuft dann bereits.
    static let foreignBetsClockBuffer: TimeInterval = 300
    static var foreignBetsCutoff: Date { Date().addingTimeInterval(-foreignBetsClockBuffer) }

    /// Alle sichtbaren Tipps der Community — für den Tipp-Vergleich.
    /// Spicken-Schutz: eigene Tipps immer, fremde nur ab Anpfiff. Beide Queries werden UNABHÄNGIG
    /// behandelt — schlägt eine fehl, darf das die andere nicht leeren.
    func loadAllCommunityBets(communityId: String) async -> [CommunityBet] {
        let betsRef = db.collection("communities").document(communityId).collection("bets")
        let myUid = Auth.auth().currentUser?.uid

        let mineQuery = betsRef.whereField("userId", isEqualTo: myUid ?? "__none__")
        let startedQuery = betsRef.whereField("kickoff",
                                              isLessThanOrEqualTo: Timestamp(date: Self.foreignBetsCutoff))

        func docs(_ query: Query) async -> [QueryDocumentSnapshot] {
            do { return try await query.getDocuments().documents }
            catch { AppLog.info("🚨 loadAllCommunityBets query: \(error)"); return [] }
        }

        async let mineTask = docs(mineQuery)
        async let startedTask = docs(startedQuery)
        let (mine, started) = await (mineTask, startedTask)

        var byId: [String: CommunityBet] = [:]
        for doc in mine + started {
            let d = doc.data()
            guard let userId    = d["userId"] as? String,
                  let fixtureId = fsInt(d["fixtureId"]),
                  let home      = fsInt(d["homeGoals"]),
                  let away      = fsInt(d["awayGoals"]) else { continue }
            // Anzeigename kommt aus users/{uid} (memberNames); hier nur uid als Fallback.
            byId[doc.documentID] = CommunityBet(id: doc.documentID, userId: userId, displayName: userId,
                                                fixtureId: fixtureId, homeGoals: home, awayGoals: away,
                                                kickoff: (d["kickoff"] as? Timestamp)?.dateValue())
        }
        return Array(byId.values)
    }

    /// Mein Tipp für ein Spiel über alle meine Communities (für den „Meine Tipps"-Reiter).
    /// Liefert je Community mit eigenem Tipp den Namen + Tipp.
    func loadMyTipsByCommunity(fixtureId: Int) async -> [(community: String, home: Int, away: Int)] {
        guard let uid = Auth.auth().currentUser?.uid else { return [] }
        guard let communities = try? await db.collection("communities")
            .whereField("memberIds", arrayContains: uid)
            .getDocuments() else { return [] }

        var result: [(community: String, home: Int, away: Int)] = []
        await withTaskGroup(of: (String, Int, Int)?.self) { group in
            for doc in communities.documents {
                let name = doc.data()["name"] as? String ?? "Community"
                let cid = doc.documentID
                group.addTask {
                    let betData = try? await self.db.collection("communities").document(cid)
                        .collection("bets").document("\(fixtureId)_\(uid)").getDocument().data()
                    guard let d = betData,
                          let h = fsInt(d["homeGoals"]),
                          let a = fsInt(d["awayGoals"]) else { return nil }
                    return (name, h, a)
                }
            }
            for await r in group {
                if let r { result.append((community: r.0, home: r.1, away: r.2)) }
            }
        }
        return result.sorted { $0.community.localizedCompare($1.community) == .orderedAscending }
    }

    /// Mein aktueller Tipp für ein Spiel in einer bestimmten Community (zum Vorbefüllen beim Ändern).
    func loadMyBet(communityId: String, fixtureId: Int) async -> (home: Int, away: Int)? {
        guard let uid = Auth.auth().currentUser?.uid else { return nil }
        let data = try? await db.collection("communities").document(communityId)
            .collection("bets").document("\(fixtureId)_\(uid)").getDocument().data()
        guard let d = data,
              let h = fsInt(d["homeGoals"]),
              let a = fsInt(d["awayGoals"]) else { return nil }
        return (home: h, away: a)
    }

    /// uid → Anzeigename für alle Mitglieder (displayName, sonst Email-Lokalteil, sonst uid-Prefix).
    func memberNames(memberIds: [String]) async -> [String: String] {
        var names: [String: String] = [:]
        await withTaskGroup(of: (String, String).self) { group in
            for uid in memberIds {
                group.addTask {
                    let data = try? await self.db.collection("users").document(uid).getDocument().data()
                    let name: String
                    if let displayName = data?["displayName"] as? String, !displayName.isEmpty {
                        name = displayName
                    } else if let email = data?["email"] as? String {
                        let local = email.components(separatedBy: "@").first ?? email
                        name = local.prefix(1).uppercased() + local.dropFirst()
                    } else {
                        name = String(uid.prefix(8))
                    }
                    return (uid, name)
                }
            }
            for await (uid, name) in group { names[uid] = name }
        }
        return names
    }

    func loadBetScores(communityId: String) async -> [Int: (home: Int, away: Int)] {
        guard let userId = Auth.auth().currentUser?.uid else { return [:] }

        do {
            let snapshot = try await db.collection("communities")
                .document(communityId)
                .collection("bets")
                .whereField("userId", isEqualTo: userId)
                .getDocuments()

            var result: [Int: (home: Int, away: Int)] = [:]
            for doc in snapshot.documents {
                let data = doc.data()
                if let fixtureId = fsInt(data["fixtureId"]),
                   let home = fsInt(data["homeGoals"]),
                   let away = fsInt(data["awayGoals"]) {
                    result[fixtureId] = (home: home, away: away)
                }
            }
            return result
        } catch {
            AppLog.error("Fehler beim Laden der Bet-Scores", error)
            return [:]
        }
    }
}
