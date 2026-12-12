//
//  ShareResultCard.swift
//  One Kick
//
//  „Rangliste teilen": rendert die Gesamtwertung einer Community als Bild (Widget-Look) und teilt es
//  zusammen mit dem Beitrittslink über das iOS-Teilen-Menü.
//

import SwiftUI
import UIKit

struct ShareResultCard: View {
    let communityName: String
    let entries: [UserPointsEntry]
    let ranks: [Int]
    let myId: String?
    let inviteCode: String?
    let weekWinners: Set<String>

    private let lm = LanguageManager.shared

    /// Top 5 und – falls weiter hinten – die eigene Zeile.
    private var rows: [(rank: Int, entry: UserPointsEntry, gapBefore: Bool)] {
        var out: [(Int, UserPointsEntry, Bool)] = []
        for (i, e) in entries.enumerated() where i < 5 { out.append((ranks[i], e, false)) }
        if let myId, let idx = entries.firstIndex(where: { $0.id == myId }), idx >= 5 {
            out.append((ranks[idx], entries[idx], true))
        }
        return out.map { (rank: $0.0, entry: $0.1, gapBefore: $0.2) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("ONE KICK").font(.system(size: 13, weight: .black)).foregroundColor(.oneKickNeon)
                Text(lm.t("punkteview.overall")).font(.system(size: 13, weight: .bold)).foregroundColor(.gray)
                Spacer()
            }
            Text(communityName)
                .font(.system(size: 22, weight: .black)).foregroundColor(.white)
                .lineLimit(1).minimumScaleFactor(0.6)

            VStack(spacing: 6) {
                ForEach(rows, id: \.entry.id) { row in
                    if row.gapBefore {
                        Text("···").font(.system(size: 12, weight: .bold)).foregroundColor(.gray)
                    }
                    rowView(row.rank, row.entry)
                }
            }

            if let code = inviteCode {
                HStack(spacing: 6) {
                    Image(systemName: "person.badge.plus").font(.system(size: 11, weight: .bold))
                    Text(String(format: lm.t("share.joinWithCode"), code))
                        .font(.system(size: 12, weight: .bold))
                }
                .foregroundColor(.black)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Capsule().fill(Color.oneKickNeon))
                .padding(.top, 4)
            }
        }
        .padding(18)
        .frame(width: 360)
        .background(Color.oneKickBlack)
    }

    private func rowView(_ rank: Int, _ entry: UserPointsEntry) -> some View {
        let isMe = entry.id == myId
        var icons = ""
        if rank == 1 && entry.totalPoints > 0 { icons += "👑" }
        if weekWinners.contains(entry.id) { icons += "⭐" }
        return HStack(spacing: 10) {
            ZStack {
                Circle().fill(Color.rankColor(rank).opacity(0.2)).frame(width: 28, height: 28)
                Text("\(rank)").font(.system(size: 13, weight: .black)).foregroundColor(Color.rankColor(rank))
            }
            Text(entry.displayName)
                .font(.system(size: 14, weight: .bold)).foregroundColor(.white).lineLimit(1)
            if !icons.isEmpty { Text(icons).font(.system(size: 12)) }
            Spacer(minLength: 4)
            Text("\(entry.totalPoints) \(lm.t("general.pts"))")
                .font(.system(size: 14, weight: .black)).foregroundColor(.oneKickNeon)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.oneKickDarkGray))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(isMe ? Color.oneKickNeon : .clear, lineWidth: 1.5))
    }
}

/// Knopf unter der Gesamtwertung: Bild rendern und teilen.
struct ShareResultButton: View {
    let community: CommunityModel
    let entries: [UserPointsEntry]
    let ranks: [Int]
    let myId: String?

    @ObservedObject private var badgeStore = CommunityBadgeStore.shared
    @State private var shareItems: ShareItems?

    private let lm = LanguageManager.shared

    var body: some View {
        Button(action: {
            HapticManager.instance.impact(style: .light)
            shareItems = makeItems()
        }) {
            HStack(spacing: 6) {
                Image(systemName: "square.and.arrow.up").font(.system(size: 12, weight: .bold))
                Text(lm.t("share.result")).font(.system(size: 13, weight: .bold))
            }
            .foregroundColor(.oneKickNeon)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color.oneKickDarkGray)
            .cornerRadius(12)
        }
        .padding(.horizontal, 16).padding(.top, 8)
        .sheet(item: $shareItems) { items in
            ActivityView(items: items.items).presentationDetents([.medium, .large])
        }
    }

    private func makeItems() -> ShareItems {
        let card = ShareResultCard(
            communityName: community.name, entries: entries, ranks: ranks, myId: myId,
            inviteCode: community.inviteCode,
            weekWinners: badgeStore.data[community.id ?? ""]?.weekWinners ?? [])
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        var items: [Any] = []
        if let image = renderer.uiImage { items.append(image) }

        var text = ""
        if let myId, let idx = entries.firstIndex(where: { $0.id == myId }) {
            text = String(format: lm.t("share.myStanding"), community.name, ranks[idx], entries[idx].totalPoints)
        }
        if let code = community.inviteCode {
            text += (text.isEmpty ? "" : "\n\n") + "https://benni-onekick.github.io/join?code=\(code)"
        }
        text += "\n\nhttps://apps.apple.com/de/app/one-kick/id6773107845"
        items.append(text)
        AppEvent.inviteShared(context: "result_image")
        return ShareItems(items: items)
    }
}

struct ShareItems: Identifiable {
    let id = UUID()
    let items: [Any]
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
