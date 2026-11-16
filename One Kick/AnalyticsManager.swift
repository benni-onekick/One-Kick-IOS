//
//  AnalyticsManager.swift
//  One Kick
//
//  Funnel-Tracking: App-Open → Sign-Up → Onboarding → Community → erster Tipp.
//  app_open / first_open / session_start werden von Firebase automatisch geloggt.
//

import Foundation
import FirebaseAnalytics
import FirebaseAuth

enum AppEvent {

    static func signUp(method: String) {
        Analytics.logEvent(AnalyticsEventSignUp, parameters: [
            AnalyticsParameterMethod: method
        ])
    }

    static func onboardingComplete() {
        Analytics.logEvent("onboarding_complete", parameters: nil)
    }

    static func communityCreate() {
        Analytics.logEvent("community_create", parameters: nil)
    }

    /// Jeder Beitritt läuft über einen Invite-Code → zentrale Größe für den viralen Koeffizienten.
    static func communityJoin() {
        Analytics.logEvent("community_join", parameters: nil)
    }

    static func inviteShared(context: String) {
        Analytics.logEvent("invite_shared", parameters: [
            "context": context
        ])
    }

    /// Loggt jeden Tipp; `first_bet` einmalig pro Nutzer als Aktivierungs-Marke.
    static func betPlaced() {
        Analytics.logEvent("bet_placed", parameters: nil)

        let uid = Auth.auth().currentUser?.uid ?? "anon"
        let key = "analytics_firstBet_\(uid)"
        if !UserDefaults.standard.bool(forKey: key) {
            UserDefaults.standard.set(true, forKey: key)
            Analytics.logEvent("first_bet", parameters: nil)
        }
    }
}
