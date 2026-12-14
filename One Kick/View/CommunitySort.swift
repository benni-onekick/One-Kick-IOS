//
//  CommunitySort.swift
//  One Kick
//
//  Sortierung der eigenen Communities: nach Platzierung, nach Punkten oder alphabetisch
//  (erst Zahlen, dann A–Z, dann alles andere). Auswahl wird gemerkt.
//

import SwiftUI

enum CommunitySortMode: String, CaseIterable, Identifiable {
    case rank, points, alphabetical
    var id: String { rawValue }
    var titleKey: String { "communitySort.\(rawValue)" }
    var icon: String {
        switch self {
        case .rank: return "medal"
        case .points: return "number"
        case .alphabetical: return "textformat.abc"
        }
    }
}

enum CommunitySort {
    static func sorted(_ list: [CommunityModel], by mode: CommunitySortMode,
                       ranks: [String: CommunityRank]) -> [CommunityModel] {
        list.sorted { a, b in
            let ra = ranks[a.id ?? ""], rb = ranks[b.id ?? ""]
            switch mode {
            case .rank:
                if let x = ra?.rank, let y = rb?.rank, x != y { return x < y }
                if (ra == nil) != (rb == nil) { return ra != nil }
                if let x = ra?.points, let y = rb?.points, x != y { return x > y }
            case .points:
                if let x = ra?.points, let y = rb?.points, x != y { return x > y }
                if (ra == nil) != (rb == nil) { return ra != nil }
            case .alphabetical:
                break
            }
            return alphabetical(a.name, b.name)
        }
    }

    /// Zahlen zuerst, dann Buchstaben A–Z (Umlaute wie ihr Grundbuchstabe), dann alles andere (Emojis, Zeichen).
    static func alphabetical(_ a: String, _ b: String) -> Bool {
        let ga = group(a), gb = group(b)
        if ga != gb { return ga < gb }
        return a.localizedStandardCompare(b) == .orderedAscending
    }

    private static func group(_ s: String) -> Int {
        guard let c = s.trimmingCharacters(in: .whitespaces).first else { return 2 }
        if c.isNumber { return 0 }
        let base = String(c).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        if let u = base.unicodeScalars.first, (97...122).contains(u.value) { return 1 }
        return 2
    }
}

/// Kleines Menü „Sortieren" über der Community-Liste.
struct CommunitySortMenu: View {
    @Binding var mode: String

    var body: some View {
        Menu {
            ForEach(CommunitySortMode.allCases) { m in
                Button {
                    HapticManager.instance.impact(style: .light)
                    mode = m.rawValue
                } label: {
                    if m.rawValue == mode {
                        Label(LanguageManager.shared.t(m.titleKey), systemImage: "checkmark")
                    } else {
                        Label(LanguageManager.shared.t(m.titleKey), systemImage: m.icon)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.arrow.down")
                Text(LanguageManager.shared.t((CommunitySortMode(rawValue: mode) ?? .rank).titleKey))
            }
            .font(.caption.bold()).foregroundColor(.oneKickNeon)
        }
    }
}
