//
//  OnboardingFlowView.swift
//  One Kick
//
//  Geführtes Onboarding nach der Erst-Registrierung:
//  Schritt 1 – Lieblingsligen & -teams (FavoriteSettingsView), Schritt 2 – Tipp-Erinnerungszeiten,
//  Schritt 3 – So funktioniert ONE Kick (Communities, Globale Community, Bonustipps, übergreifendes
//  Tippen inkl. Schalter, Fairness, Live, Punkte, Feedback). Danach completeOnboarding() → „Loslegen".
//

import SwiftUI

struct OnboardingFlowView: View {
    @EnvironmentObject var authManager: AuthManager
    @ObservedObject private var lm = LanguageManager.shared

    @AppStorage("didAskNotificationPermission") private var didAskNotif = false

    @State private var step = 0
    @State private var selectedMinutes: Set<Int> = ReminderInterval.load()
    @State private var isFinishing = false
    @ObservedObject private var userSettings = UserSettings.shared
    /// Für neue Nutzer standardmäßig an – wer in mehreren Runden ist, muss so nicht mehrfach tippen.
    @State private var didPresetCrossTipping = false

    var body: some View {
        ZStack {
            Color.oneKickBlack.ignoresSafeArea()

            VStack(spacing: 0) {
                header

                switch step {
                case 0:  favoritesStep
                case 1:  remindersStep
                default: howtoStep
                }
            }
        }
    }

    // MARK: - Kopf (Fortschritt + Titel)

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(step + 1) / 3")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(.oneKickNeon)

            Text(headerTitle)
                .font(.system(size: 24, weight: .black))
                .foregroundColor(.white)

            Text(headerSubtitle)
                .font(.subheadline)
                .foregroundColor(.gray)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 8)
    }

    private var headerTitle: String {
        switch step {
        case 0:  return lm.t("welcome.favorites.title")
        case 1:  return lm.t("welcome.reminders.title")
        default: return lm.t("welcome.howto.title")
        }
    }

    private var headerSubtitle: String {
        switch step {
        case 0:  return lm.t("welcome.favorites.subtitle")
        case 1:  return lm.t("welcome.reminders.subtitle")
        default: return lm.t("welcome.howto.subtitle")
        }
    }

    // MARK: - Schritt 1: Favoriten

    private var favoritesStep: some View {
        VStack(spacing: 0) {
            // FavoriteSettingsView schreibt direkt in UserSettings.shared (persistiert automatisch)
            FavoriteSettingsView()

            primaryButton(title: lm.t("welcome.next")) {
                HapticManager.instance.impact(style: .light)
                withAnimation { step = 1 }
            }
        }
    }

    // MARK: - Schritt 2: Erinnerungen

    private var remindersStep: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(ReminderInterval.allCases.enumerated()), id: \.element.id) { i, interval in
                        let isSelected = selectedMinutes.contains(interval.rawValue)
                        Button(action: { toggle(interval) }) {
                            HStack(spacing: 14) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 20))
                                    .foregroundColor(isSelected ? .oneKickNeon : .gray)
                                Text(interval.label)
                                    .font(.subheadline)
                                    .foregroundColor(.white)
                                Spacer()
                            }
                            .padding(.horizontal, 16).padding(.vertical, 14)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if i < ReminderInterval.allCases.count - 1 {
                            Divider().background(Color.white.opacity(0.06)).padding(.leading, 16)
                        }
                    }
                }
                .background(Color.oneKickDarkGray).cornerRadius(16)
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.06), lineWidth: 1))
                .padding(.horizontal, 20)
                .padding(.top, 8)

                Text(lm.t("profile.reminderHint"))
                    .font(.caption).foregroundColor(.gray)
                    .padding(.horizontal, 24).padding(.top, 8)

                Spacer(minLength: 30)
            }

            HStack(spacing: 10) {
                Button(action: {
                    HapticManager.instance.impact(style: .light)
                    withAnimation { step = 0 }
                }) {
                    Text(lm.t("welcome.back"))
                        .font(.subheadline).bold().foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Color.oneKickDarkGray).cornerRadius(14)
                }
                .disabled(isFinishing)

                Button(action: advanceFromReminders) {
                    Group {
                        if isFinishing {
                            ProgressView().tint(.black)
                        } else {
                            Text(lm.t("welcome.next"))
                                .font(.subheadline).bold().foregroundColor(.black)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(Color.oneKickNeon).cornerRadius(14)
                }
                .disabled(isFinishing)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    // MARK: - Schritt 3: So funktioniert ONE Kick

    private var howtoStep: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 12) {
                    featureCard(icon: "person.3.fill",
                                title: lm.t("welcome.howto.communities.title"),
                                text: lm.t("welcome.howto.communities.text"))
                    featureCard(icon: "globe.europe.africa.fill",
                                title: lm.t("welcome.howto.global.title"),
                                text: lm.t("welcome.howto.global.text"))
                    featureCard(icon: "star.fill",
                                title: lm.t("welcome.howto.bonus.title"),
                                text: lm.t("welcome.howto.bonus.text"))
                    crossTippingCard
                    featureCard(icon: "lock.fill",
                                title: lm.t("welcome.howto.fair.title"),
                                text: lm.t("welcome.howto.fair.text"))
                    featureCard(icon: "dot.radiowaves.left.and.right",
                                title: lm.t("welcome.howto.live.title"),
                                text: lm.t("welcome.howto.live.text"))
                    pointsCard
                    featureCard(icon: "bubble.left.and.bubble.right.fill",
                                title: lm.t("welcome.howto.feedback.title"),
                                text: lm.t("welcome.howto.feedback.text"))
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }

            HStack(spacing: 10) {
                Button(action: {
                    HapticManager.instance.impact(style: .light)
                    withAnimation { step = 1 }
                }) {
                    Text(lm.t("welcome.back"))
                        .font(.subheadline).bold().foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Color.oneKickDarkGray).cornerRadius(14)
                }

                Button(action: {
                    HapticManager.instance.impact(style: .medium)
                    authManager.completeOnboarding()
                }) {
                    Text(lm.t("welcome.start"))
                        .font(.subheadline).bold().foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Color.oneKickNeon).cornerRadius(14)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    /// Übergreifendes Tippen direkt im Einstieg einstellbar (für neue Nutzer vorausgewählt).
    private var crossTippingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    Circle().fill(Color.oneKickNeon.opacity(0.15)).frame(width: 44, height: 44)
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 18)).foregroundColor(.oneKickNeon)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(lm.t("welcome.howto.cross.title"))
                        .font(.headline).foregroundColor(.white)
                    Text(lm.t("welcome.howto.cross.text"))
                        .font(.subheadline).foregroundColor(.gray)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            Toggle(isOn: $userSettings.crossCommunityTipping) {
                Text(lm.t("welcome.howto.cross.toggle"))
                    .font(.subheadline.bold()).foregroundColor(.white)
            }
            .tint(.oneKickNeon)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.oneKickDarkGray).cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.oneKickNeon.opacity(0.25), lineWidth: 1))
        .onAppear {
            guard !didPresetCrossTipping else { return }
            didPresetCrossTipping = true
            userSettings.crossCommunityTipping = true
        }
    }

    private func featureCard(icon: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle().fill(Color.oneKickNeon.opacity(0.15)).frame(width: 44, height: 44)
                Image(systemName: icon)
                    .font(.system(size: 20)).foregroundColor(.oneKickNeon)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline).foregroundColor(.white)
                Text(text)
                    .font(.subheadline).foregroundColor(.gray)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.oneKickDarkGray).cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.06), lineWidth: 1))
    }

    private var pointsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "star.circle.fill")
                    .font(.system(size: 22)).foregroundColor(.oneKickNeon)
                Text(lm.t("welcome.points.title"))
                    .font(.headline).foregroundColor(.white)
            }

            pointsRow(label: lm.t("welcome.points.exact"),    value: "7")
            Divider().background(Color.white.opacity(0.06))
            pointsRow(label: lm.t("welcome.points.tendency"), value: "+3")
            Divider().background(Color.white.opacity(0.06))
            pointsRow(label: lm.t("welcome.points.diff"),     value: "+2")
            Divider().background(Color.white.opacity(0.06))
            pointsRow(label: lm.t("welcome.points.goals"),    value: "+1")

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "flag.checkered").font(.system(size: 12)).foregroundColor(.oneKickNeon).padding(.top, 2)
                Text(lm.t("welcome.points.ko"))
                    .font(.caption).foregroundColor(.gray)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 4)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.oneKickDarkGray).cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.oneKickNeon.opacity(0.25), lineWidth: 1))
    }

    private func pointsRow(label: String, value: String) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.subheadline).foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 17, weight: .black)).foregroundColor(.oneKickNeon)
        }
    }

    // MARK: - Bausteine

    private func primaryButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline).bold().foregroundColor(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(Color.oneKickNeon).cornerRadius(14)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: - Aktionen

    private func toggle(_ interval: ReminderInterval) {
        HapticManager.instance.impact(style: .light)
        if selectedMinutes.contains(interval.rawValue) {
            selectedMinutes.remove(interval.rawValue)
        } else {
            selectedMinutes.insert(interval.rawValue)
        }
        ReminderInterval.save(selectedMinutes)
    }

    /// Von Schritt 2 (Erinnerungen) zu Schritt 3 (Erklärung): Auswahl speichern + Permission abfragen.
    private func advanceFromReminders() {
        guard !isFinishing else { return }
        isFinishing = true
        HapticManager.instance.impact(style: .light)
        Task {
            ReminderInterval.save(selectedMinutes)
            // OS-Benachrichtigungsrecht direkt hier abfragen (nur sinnvoll bei gewählten Erinnerungen),
            // damit der Standard-Prompt in ContentView nicht erneut erscheint.
            if !selectedMinutes.isEmpty {
                _ = await NotificationManager.shared.requestPermission()
            }
            didAskNotif = true
            isFinishing = false
            withAnimation { step = 2 }
        }
    }
}
