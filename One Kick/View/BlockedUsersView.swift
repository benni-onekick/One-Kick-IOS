//
//  BlockedUsersView.swift
//  One Kick
//
//  Liste der im Chat blockierten Nutzer (users/{uid}/blockedUsers) mit Freigeben-Option.
//

import SwiftUI
import FirebaseAuth
import FirebaseFirestore

struct BlockedUsersView: View {
    @ObservedObject private var lm = LanguageManager.shared
    @State private var users: [(id: String, name: String)] = []
    @State private var isLoading = true

    private let db = Firestore.firestore()

    var body: some View {
        ZStack {
            Color.oneKickBlack.ignoresSafeArea()
            if isLoading {
                ProgressView().tint(.oneKickNeon)
            } else if users.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.badge.checkmark")
                        .font(.system(size: 40)).foregroundColor(.oneKickNeon)
                    Text(lm.t("blocked.empty"))
                        .font(.subheadline).foregroundColor(.gray)
                }
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(users, id: \.id) { user in
                            HStack {
                                AvatarView(displayName: user.name, photoBase64: nil, size: 36)
                                Text(user.name).font(.subheadline).foregroundColor(.white)
                                Spacer()
                                Button(lm.t("blocked.unblock")) {
                                    HapticManager.instance.impact(style: .light)
                                    Task { await unblock(user.id) }
                                }
                                .font(.subheadline.bold())
                                .foregroundColor(.oneKickNeon)
                            }
                            .padding(.horizontal, 16).padding(.vertical, 12)
                            if user.id != users.last?.id {
                                Divider().background(Color.white.opacity(0.06)).padding(.leading, 64)
                            }
                        }
                    }
                    .background(Color.oneKickDarkGray)
                    .cornerRadius(16)
                    .padding(.horizontal, 20).padding(.top, 16)

                    Text(lm.t("blocked.hint"))
                        .font(.caption).foregroundColor(.gray)
                        .padding(.horizontal, 24).padding(.top, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .navigationTitle(lm.t("profile.blockedUsers"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        guard let myUid = Auth.auth().currentUser?.uid else { isLoading = false; return }
        let ids = (try? await db.collection("users").document(myUid)
            .collection("blockedUsers").getDocuments())?.documents.map(\.documentID) ?? []
        var result: [(id: String, name: String)] = []
        for id in ids {
            let doc = try? await db.collection("users").document(id).getDocument()
            let name = doc?.data()?["displayName"] as? String ?? lm.t("blocked.unknownUser")
            result.append((id, name))
        }
        users = result.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        isLoading = false
    }

    private func unblock(_ id: String) async {
        guard let myUid = Auth.auth().currentUser?.uid else { return }
        try? await db.collection("users").document(myUid)
            .collection("blockedUsers").document(id).delete()
        users.removeAll { $0.id == id }
    }
}
