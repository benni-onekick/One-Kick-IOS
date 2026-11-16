//
//  SplashView.swift
//  One Kick
//
//  Ladescreen beim Start, solange der Login-Status noch geklärt wird —
//  verhindert, dass für eingeloggte Nutzer kurz der LoginView aufblitzt.
//

import SwiftUI

struct SplashView: View {
    var body: some View {
        ZStack {
            Color.oneKickBlack.ignoresSafeArea()

            VStack(spacing: 26) {
                Text("ONE KICK")
                    .font(.system(size: 44, weight: .black))
                    .foregroundColor(.oneKickNeon)

                ProgressView()
                    .tint(.oneKickNeon)
            }
        }
        .preferredColorScheme(.dark)
    }
}
