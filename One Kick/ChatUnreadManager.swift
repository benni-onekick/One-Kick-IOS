//
//  ChatUnreadManager.swift
//  One Kick
//
//  Zählt ungelesene Chat-Nachrichten pro Community für das rote Badge auf der
//  Community-Kachel. „Gelesen" wird lokal (UserDefaults) pro Community gemerkt.
//

import Foundation
import FirebaseFirestore
import FirebaseAuth

@MainActor
final class ChatUnreadManager: ObservableObject {
    static let shared = ChatUnreadManager()
    private init() {}

    /// communityId → Anzahl ungelesener (fremder) Nachrichten
    @Published var unread: [String: Int] = [:]

    private let db = Firestore.firestore()
    private func key(_ cid: String) -> String { "chatLastRead_\(cid)" }

    private func lastReadRaw(_ cid: String) -> Double? {
        let t = UserDefaults.standard.double(forKey: key(cid))
        return t > 0 ? t : nil
    }

    /// Markiert den Chat einer Community als gelesen (Badge verschwindet).
    func markRead(_ cid: String) {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key(cid))
        unread[cid] = 0
    }

    /// Aktualisiert die Ungelesen-Zähler für alle übergebenen Communities.
    func refresh(_ communities: [CommunityModel]) {
        let myUid = Auth.auth().currentUser?.uid
        for community in communities {
            guard let cid = community.id else { continue }

            // Erstkontakt: bestehende Historie NICHT als ungelesen werten → ab jetzt zählen.
            guard let lastReadTs = lastReadRaw(cid) else {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key(cid))
                unread[cid] = 0
                continue
            }

            let since = Timestamp(date: Date(timeIntervalSince1970: lastReadTs))
            let q = db.collection("communities").document(cid).collection("messages")
                .whereField("timestamp", isGreaterThan: since)
                .limit(to: 100)

            Task {
                guard let snap = try? await q.getDocuments() else { return }
                let count = snap.documents.filter {
                    let uid = $0.data()["userId"] as? String
                    let type = $0.data()["type"] as? String
                    return uid != myUid && type != "poll"
                }.count
                self.unread[cid] = count
            }
        }
    }
}
