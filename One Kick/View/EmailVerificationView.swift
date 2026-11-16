//
//  EmailVerificationView.swift
//  One Kick
//
//  Erscheint nach der Registrierung, bis die E-Mail verifiziert wurde.
//

import SwiftUI

struct EmailVerificationView: View {
    @EnvironmentObject var authManager: AuthManager
    @ObservedObject private var lm = LanguageManager.shared

    @State private var isChecking     = false
    @State private var resendMessage: String?
    @State private var resendSuccess  = false

    var body: some View {
        ZStack {
            Color.oneKickBlack.ignoresSafeArea()

            VStack(spacing: 28) {
                Spacer()

                Image(systemName: "envelope.badge.fill")
                    .font(.system(size: 64))
                    .foregroundColor(.oneKickNeon)

                VStack(spacing: 8) {
                    Text(lm.t("emailVerify.title"))
                        .font(.title2.bold()).foregroundColor(.white)
                    Text(lm.t("emailVerify.sentTo"))
                        .font(.subheadline).foregroundColor(.gray)
                    Text(authManager.userEmail ?? "")
                        .font(.subheadline.bold()).foregroundColor(.white)
                    Text(lm.t("emailVerify.instruction"))
                        .font(.caption).foregroundColor(.gray)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 30)
                }

                // Bereits verifiziert? App freischalten
                Button(action: {
                    isChecking = true
                    Task {
                        await authManager.reloadVerificationStatus()
                        isChecking = false
                        if !authManager.isEmailVerified {
                            resendMessage = lm.t("emailVerify.notYet")
                            resendSuccess = false
                        }
                    }
                }) {
                    if isChecking {
                        ProgressView().tint(.black)
                    } else {
                        Text(lm.t("emailVerify.confirmed"))
                            .font(.headline.bold())
                    }
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(Color.oneKickNeon)
                .foregroundColor(.black)
                .cornerRadius(15)
                .padding(.horizontal, 30)
                .disabled(isChecking)

                // Mail erneut senden
                Button(action: {
                    authManager.resendVerificationEmail { err in
                        if err == nil {
                            resendMessage = lm.t("emailVerify.resent")
                            resendSuccess = true
                        } else {
                            resendMessage = err
                            resendSuccess = false
                        }
                    }
                }) {
                    Text(lm.t("emailVerify.resend"))
                        .font(.subheadline).foregroundColor(.gray)
                }

                if let msg = resendMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(resendSuccess ? .oneKickNeon : .red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                Spacer()

                Button(action: { authManager.signOut() }) {
                    Text(lm.t("profile.logout"))
                        .font(.caption).foregroundColor(.gray.opacity(0.6))
                }
                .padding(.bottom, 30)
            }
        }
    }
}
