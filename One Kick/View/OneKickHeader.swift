//
//  OneKickHeader.swift
//  One Kick
//

import SwiftUI

struct OneKickHeader: View {
    var onProfile: (() -> Void)?
    /// Menü-Knopf (drei Striche) → Bereich „Wettbewerbe" (nur auf der Startseite gesetzt).
    var onCompetitions: (() -> Void)? = nil
    @ObservedObject private var userSettings = UserSettings.shared
    @ObservedObject private var badgeSystem = BadgeSystem.shared

    var body: some View {
        HStack {
            Text("ONE KICK")
                .font(.system(size: 26, weight: .black))
                .foregroundColor(.oneKickNeon)
            Spacer()
            if let onCompetitions {
                Button(action: {
                    HapticManager.instance.impact(style: .light)
                    onCompetitions()
                }) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.oneKickNeon)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.oneKickDarkGray))
                }
                .padding(.trailing, 6)
            }
            if let onProfile {
                Button(action: onProfile) {
                    if let b64 = userSettings.photoBase64,
                       let data = Data(base64Encoded: b64),
                       let uiImg = UIImage(data: data) {
                        Image(uiImage: uiImg)
                            .resizable().scaledToFill()
                            .frame(width: 32, height: 32)
                            .clipShape(Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.2), lineWidth: 1))
                    } else {
                        Image(systemName: "person.crop.circle")
                            .font(.system(size: 28))
                            .foregroundColor(.white)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if badgeSystem.unseenCount > 0 {
                        UnseenCountBadge(count: badgeSystem.unseenCount)
                            .offset(x: 6, y: -6)
                    }
                }
                .task { await badgeSystem.loadIfNeeded() }
            }
        }
        .padding(.horizontal)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }
}

/// Rote Zahl für neue, noch nicht angesehene Badges.
struct UnseenCountBadge: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.system(size: 11, weight: .bold))
            .foregroundColor(.white)
            .padding(.horizontal, count > 9 ? 5 : 0)
            .frame(minWidth: 18, minHeight: 18)
            .background(Capsule().fill(Color.red))
            .overlay(Capsule().stroke(Color.oneKickBlack, lineWidth: 2))
    }
}
