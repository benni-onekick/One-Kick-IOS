import Foundation

/// Persistenter Cache für die „offene Tipps"-Zähler der Community-Detailansicht. Sorgt dafür, dass die
/// Zahlen beim Öffnen einer Community SOFORT (aus dem letzten bekannten Stand) erscheinen, statt pro Liga
/// nacheinander aufzupoppen oder bei Rückkehr komplett neu berechnet zu werden. Ein Hintergrund-Refresh
/// aktualisiert die Werte danach still und gebündelt.
/// (Die Tippen-Übersicht cached ihre Community-Summen separat über den Key „openTipsCache".)
struct OpenTipsDetail: Codable {
    var leagues: [String: Int]   // Anzeigename der Liga → offene Match-Tipps
    var bonus: Int               // offene Bonus-Tipps der Community
}

final class OpenTipsCache {
    static let shared = OpenTipsCache()
    private let defaults = UserDefaults.standard

    private func detailKey(_ cid: String) -> String { "openTipsDetail_v1_\(cid)" }

    func getDetail(for cid: String) -> OpenTipsDetail? {
        guard let data = defaults.data(forKey: detailKey(cid)),
              let detail = try? JSONDecoder().decode(OpenTipsDetail.self, from: data) else { return nil }
        return detail
    }

    func storeDetail(_ detail: OpenTipsDetail, for cid: String) {
        if let data = try? JSONEncoder().encode(detail) {
            defaults.set(data, forKey: detailKey(cid))
        }
    }
}
