//
//  AuthManager.swift
//  One Kick
//

import Foundation
import FirebaseAuth
import FirebaseCore
import FirebaseFirestore
import SwiftUI
import Combine
import AuthenticationServices
import CryptoKit
#if canImport(GoogleSignIn)
import GoogleSignIn
#endif

class AuthManager: ObservableObject {
    @Published var isInitializing    = true
    @Published var isAuthenticated   = false
    @Published var isEmailVerified   = false
    @Published var userEmail: String?      = nil
    @Published var displayName: String?    = nil
    @Published var isFirstLogin: Bool      = false
    @Published var needsOnboarding: Bool   = false
    /// Fehler beim Apple-/Google-Login, wird in LoginView angezeigt.
    @Published var socialLoginError: String? = nil

    private let db = Firestore.firestore()

    init() {
        _ = Auth.auth().addStateDidChangeListener { _, user in
            if let user = user {
                let uid = user.uid
                let welcomed = UserDefaults.standard.bool(forKey: "welcomed_\(uid)")
                self.isFirstLogin = !welcomed
                if !welcomed {
                    UserDefaults.standard.set(true, forKey: "welcomed_\(uid)")
                }
                // Onboarding wird nur bei Neu-Registrierungen gesetzt (signUp) → bestehende Nutzer = false.
                self.needsOnboarding = UserDefaults.standard.bool(forKey: "needsOnboarding_\(uid)")
                self.isAuthenticated = true
                self.isEmailVerified = user.isEmailVerified
                self.userEmail = user.email
                Task { await self.loadDisplayName(uid: uid) }
                UserSettings.shared.loadFromFirebase(uid: uid)
            } else {
                self.isAuthenticated   = false
                self.isEmailVerified   = false
                self.userEmail         = nil
                self.displayName       = nil
                UserSettings.shared.clearPhoto()
            }
            // Auth-Status ist geklärt → Splash beenden
            self.isInitializing = false
        }

        // Sicherheitsnetz: Splash nie „hängen" lassen, falls der Listener ausbleibt
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.isInitializing == true { self?.isInitializing = false }
        }
    }

    // MARK: - Einloggen
    func signIn(email: String, pass: String, completion: @escaping (Error?) -> Void) {
        Auth.auth().signIn(withEmail: email, password: pass) { _, error in
            completion(error)
        }
    }

    // MARK: - Registrieren (mit Anzeigename)
    func signUp(email: String, pass: String, displayName: String,
                completion: @escaping (String?) -> Void) {
        Task {
            // 1. Anzeigename auf Verfügbarkeit prüfen
            let available = await checkDisplayNameAvailable(displayName)
            guard available else {
                await MainActor.run {
                    completion("Der Name ist bereits vergeben. Bitte wähle einen anderen.")
                }
                return
            }

            // 2. Firebase Auth Nutzer anlegen
            do {
                let result = try await Auth.auth().createUser(withEmail: email, password: pass)
                let uid    = result.user.uid

                // Onboarding (Favoriten + Erinnerungen) nach der Registrierung anzeigen.
                // Persistenter Flag überlebt den E-Mail-Verifizierungs-Schritt.
                UserDefaults.standard.set(true, forKey: "needsOnboarding_\(uid)")
                await MainActor.run { self.needsOnboarding = true }

                // 3. Anzeigename in Firestore sichern
                try await db.collection("users").document(uid).setData([
                    "displayName": displayName
                ])
                // Reservierungs-Dokument für Eindeutigkeit (lowercase key)
                try await db.collection("usernames")
                    .document(displayName.lowercased()).setData(["uid": uid])

                // 4. Firebase Auth Profil aktualisieren
                let req = result.user.createProfileChangeRequest()
                req.displayName = displayName
                try await req.commitChanges()

                // 5. Verifizierungsmail senden (Deutsch → landet seltener im Spam)
                Auth.auth().languageCode = "de"
                do { try await result.user.sendEmailVerification() }
                catch { AppLog.error("Verifizierungs-Mail fehlgeschlagen", error) }

                AppEvent.signUp(method: "email")

                await MainActor.run {
                    self.displayName     = displayName
                    self.isEmailVerified = false
                    completion(nil)
                }
            } catch {
                await MainActor.run { completion(error.localizedDescription) }
            }
        }
    }

    // MARK: - Onboarding abschließen
    func completeOnboarding() {
        if let uid = Auth.auth().currentUser?.uid {
            UserDefaults.standard.set(false, forKey: "needsOnboarding_\(uid)")
        }
        needsOnboarding = false
        AppEvent.onboardingComplete()
    }

    // MARK: - E-Mail-Verifizierung erneut senden
    func sendEmailVerificationEmail(completion: @escaping (Error?) -> Void) {
        Auth.auth().currentUser?.sendEmailVerification(completion: completion)
    }

    // MARK: - Verifizierungsstatus neu laden
    func reloadUser(completion: @escaping () -> Void) {
        Auth.auth().currentUser?.reload { _ in
            if let user = Auth.auth().currentUser {
                DispatchQueue.main.async {
                    self.isEmailVerified = user.isEmailVerified
                    if user.isEmailVerified { self.isAuthenticated = true }
                    completion()
                }
            }
        }
    }

    // MARK: - Abmelden
    func signOut() {
        try? Auth.auth().signOut()
        Task { @MainActor in WidgetSnapshotWriter.shared.clear() }
    }

    // MARK: - Account löschen
    func deleteAccount() async throws {
        guard let user = Auth.auth().currentUser else {
            throw NSError(domain: "AuthManager", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "Nicht eingeloggt."])
        }
        let uid = user.uid

        // Frische Anmeldung nötig? Vorab prüfen, BEVOR Daten gelöscht werden – sonst bleiben
        // halb gelöschte Accounts zurück, wenn user.delete() an requiresRecentLogin scheitert.
        if let lastSignIn = user.metadata.lastSignInDate,
           Date().timeIntervalSince(lastSignIn) > 5 * 60 {
            throw AccountDeletionError.requiresRecentLogin
        }

        // User-Doc vorab lesen: globale Ligen (für die Löschung der globalen Daten) VOR jeder Löschung holen.
        let globalLeagues = (try? await db.collection("users").document(uid).getDocument())?
            .data()?["globalCommunityLeagues"] as? [String] ?? []

        // 1. Alle Communities des Users laden
        let communitiesSnapshot = try await db.collection("communities")
            .whereField("memberIds", arrayContains: uid)
            .getDocuments()

        for doc in communitiesSnapshot.documents {
            let communityId = doc.documentID
            let communityRef = db.collection("communities").document(communityId)

            // Bets löschen (query by userId)
            if let betsSnapshot = try? await communityRef
                .collection("bets")
                .whereField("userId", isEqualTo: uid)
                .getDocuments() {
                for bet in betsSnapshot.documents {
                    try? await bet.reference.delete()
                }
            }

            // BonusBet löschen
            try? await communityRef.collection("bonusBets").document(uid).delete()

            // Eigene Chat-Nachrichten löschen — VOR dem Austragen (Lesen braucht Mitgliedschaft).
            // Anonymisieren geht clientseitig nicht (Message-Update-Rule erlaubt nur `reported`).
            if let msgs = try? await communityRef
                .collection("messages")
                .whereField("userId", isEqualTo: uid)
                .getDocuments() {
                for m in msgs.documents {
                    try? await m.reference.delete()
                }
            }

            // User aus memberIds entfernen
            try? await communityRef.updateData([
                "memberIds": FieldValue.arrayRemove([uid])
            ])
        }

        // 1b. Globale Community-Daten löschen (Punkte + Tipps je Liga, WM-Score, blockierte Nutzer).
        for league in globalLeagues {
            try? await db.collection("globalCommunityPoints")
                .document(GlobalBetManager.leagueKey(league))
                .collection("scores").document(uid).delete()
            if let gbets = try? await db.collection("globalCommunityBets")
                .document(GlobalBetManager.leagueKey(league))
                .collection("bets")
                .whereField("userId", isEqualTo: uid)
                .getDocuments() {
                for b in gbets.documents {
                    try? await b.reference.delete()
                }
            }
        }
        try? await db.collection("globalWmScores").document(uid).delete()

        if let blocked = try? await db.collection("users").document(uid)
            .collection("blockedUsers").getDocuments() {
            for b in blocked.documents {
                try? await b.reference.delete()
            }
        }

        // 2. User-Dokument löschen (entfernt auch fcmToken)
        try? await db.collection("users").document(uid).delete()

        // 3. Username-Reservierung löschen
        if let name = displayName {
            try? await db.collection("usernames").document(name.lowercased()).delete()
        }

        // 4. Firebase Auth User löschen (muss zuletzt passieren)
        do {
            try await user.delete()
        } catch let error as NSError where error.code == AuthErrorCode.requiresRecentLogin.rawValue {
            throw AccountDeletionError.requiresRecentLogin
        }
    }

    // MARK: - Verifizierungsstatus neu laden
    func reloadVerificationStatus() async {
        try? await Auth.auth().currentUser?.reload()
        await MainActor.run {
            self.isEmailVerified = Auth.auth().currentUser?.isEmailVerified ?? false
        }
    }

    // MARK: - Verifizierungsmail erneut senden
    func resendVerificationEmail(completion: @escaping (String?) -> Void) {
        guard let user = Auth.auth().currentUser else { return }
        user.sendEmailVerification { error in
            completion(error?.localizedDescription)
        }
    }

    // MARK: - Passwort zurücksetzen
    func sendPasswordReset(email: String, completion: @escaping (String?) -> Void) {
        // Reset-Mail in der App-Sprache zustellen (wie bei der Verifizierungs-Mail).
        Auth.auth().languageCode = LanguageManager.shared.currentLanguage
        Auth.auth().sendPasswordReset(withEmail: email) { error in
            completion(error?.localizedDescription)
        }
    }

    // MARK: - Anzeigename ändern
    func updateDisplayName(_ newName: String) async throws {
        guard let user = Auth.auth().currentUser else {
            throw NSError(domain: "AuthManager", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "Nicht eingeloggt."])
        }
        // Eigenen aktuellen Namen nicht als "vergeben" werten
        let available = await checkDisplayNameAvailable(newName, excludingUid: user.uid)
        guard available else {
            throw NSError(domain: "AuthManager", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "Dieser Name ist bereits vergeben."])
        }

        // Alte Reservierung löschen
        if let old = displayName {
            try? await db.collection("usernames").document(old.lowercased()).delete()
        }

        // setData(merge: true) statt updateData – erstellt Dokument falls noch keins existiert
        try await db.collection("users").document(user.uid)
            .setData(["displayName": newName], merge: true)
        try await db.collection("usernames")
            .document(newName.lowercased()).setData(["uid": user.uid])

        // Firebase Auth Profil
        let req = user.createProfileChangeRequest()
        req.displayName = newName
        try await req.commitChanges()

        await MainActor.run { self.displayName = newName }
    }

    // MARK: - Anzeigename prüfen (true = verfügbar)
    // excludingUid: eigener Name zählt nicht als "vergeben"
    func checkDisplayNameAvailable(_ name: String, excludingUid: String? = nil) async -> Bool {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        guard let doc = try? await db.collection("usernames")
            .document(name.lowercased()).getDocument(), doc.exists else {
            return true
        }
        if let uid = excludingUid,
           let existingUid = doc.data()?["uid"] as? String,
           existingUid == uid {
            return true
        }
        return false
    }

    // MARK: - Anzeigename aus Firestore laden
    private func loadDisplayName(uid: String) async {
        let doc  = try? await db.collection("users").document(uid).getDocument()
        let name = doc?.data()?["displayName"] as? String
        await MainActor.run { self.displayName = name }
    }

    // MARK: - Nonce-Hilfsfunktionen (Apple Sign-In)

    func generateNonce() -> String {
        let charset = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var result = ""
        var remaining = 32
        while remaining > 0 {
            (0..<16).map { _ -> UInt8 in
                var r: UInt8 = 0
                SecRandomCopyBytes(kSecRandomDefault, 1, &r)
                return r
            }.forEach { r in
                guard remaining > 0 else { return }
                if r < charset.count { result.append(charset[Int(r)]); remaining -= 1 }
            }
        }
        return result
    }

    func sha256Nonce(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).compactMap { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Apple Sign-In

    @MainActor
    func handleAppleSignIn(result: Result<ASAuthorization, Error>, nonce: String) async {
        guard case .success(let auth) = result,
              let cred   = auth.credential as? ASAuthorizationAppleIDCredential,
              let idData = cred.identityToken,
              let idToken = String(data: idData, encoding: .utf8) else { return }

        let firebaseCred = OAuthProvider.appleCredential(
            withIDToken: idToken, rawNonce: nonce, fullName: cred.fullName)

        do {
            let authResult = try await Auth.auth().signIn(with: firebaseCred)
            let given  = cred.fullName?.givenName  ?? ""
            let family = cred.fullName?.familyName ?? ""
            let name   = [given, family].filter { !$0.isEmpty }.joined(separator: " ")
            let email  = cred.email ?? authResult.user.email ?? ""
            await ensureUserInFirestore(uid: authResult.user.uid,
                                        displayName: name.isEmpty ? "Nutzer" : name,
                                        email: email, method: "apple")
        } catch {
            AppLog.error("Apple-Login fehlgeschlagen", error)
            socialLoginError = LanguageManager.shared.t("login.socialFailed")
        }
    }

    // MARK: - Google Sign-In

    #if canImport(GoogleSignIn)
    @MainActor
    func signInWithGoogle() async {
        guard let clientID = FirebaseApp.app()?.options.clientID,
              let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let rootVC = windowScene.windows.first?.rootViewController else { return }

        let config = GIDConfiguration(clientID: clientID)
        GIDSignIn.sharedInstance.configuration = config

        do {
            let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: rootVC)
            guard let idToken = result.user.idToken?.tokenString else { return }
            let cred = GoogleAuthProvider.credential(
                withIDToken: idToken,
                accessToken: result.user.accessToken.tokenString)
            let authResult = try await Auth.auth().signIn(with: cred)
            let name  = result.user.profile?.name  ?? "Nutzer"
            let email = result.user.profile?.email ?? authResult.user.email ?? ""
            await ensureUserInFirestore(uid: authResult.user.uid,
                                        displayName: name, email: email, method: "google")
        } catch {
            // Abbruch durch den Nutzer ist kein Fehler.
            if (error as NSError).code != GIDSignInError.canceled.rawValue {
                AppLog.error("Google-Login fehlgeschlagen", error)
                socialLoginError = LanguageManager.shared.t("login.socialFailed")
            }
        }
    }
    #endif

    // MARK: - Neuen Social-Login-Nutzer in Firestore anlegen (nur beim ersten Mal)

    private func ensureUserInFirestore(uid: String, displayName proposedName: String, email: String, method: String) async {
        let doc = try? await db.collection("users").document(uid).getDocument()
        guard doc?.exists == false else { return }   // bestehender Nutzer → nichts tun

        // Neuer Social-Login-Nutzer: Onboarding anzeigen (analog zur E-Mail-Registrierung).
        UserDefaults.standard.set(true, forKey: "needsOnboarding_\(uid)")
        await MainActor.run { self.needsOnboarding = true }

        // Einzigartigen Anzeigenamen sicherstellen
        var name = proposedName
        var counter = 1
        while !(await checkDisplayNameAvailable(name)) {
            name = "\(proposedName)\(counter)"
            counter += 1
        }
        try? await db.collection("users").document(uid).setData(["displayName": name])
        try? await db.collection("usernames").document(name.lowercased()).setData(["uid": uid])

        AppEvent.signUp(method: method)

        await MainActor.run { self.displayName = name }
    }
}

enum AccountDeletionError: LocalizedError {
    case requiresRecentLogin

    var errorDescription: String? {
        switch self {
        case .requiresRecentLogin:
            // errorDescription ist nonisolated, LanguageManager aber @MainActor – daher Bundle direkt laden.
            let lang = UserDefaults.standard.string(forKey: "appLanguage") ?? "de"
            let bundle = Bundle.main.path(forResource: lang, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
            return bundle.localizedString(forKey: "profile.deleteAccount.reauth", value: nil, table: "Localizable")
        }
    }
}
