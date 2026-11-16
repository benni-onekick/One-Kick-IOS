//
//  AppUpdateGate.swift
//  One Kick
//
//  Prüft beim Start die eigene Build-Nummer gegen die in Firestore (config/app) gepflegte
//  Sollversion und zeigt bei veralteter App selbst einen Update-Hinweis. Nötig, weil der
//  App-Store bei deaktivierten Auto-Updates oft "Öffnen" statt "Aktualisieren" zeigt und
//  Nutzer dann glauben, sie hätten die neueste Version.
//

import SwiftUI
import FirebaseFirestore

enum UpdateState: Equatable {
    case ok
    case optional(version: String)   // neue Version verfügbar, aber nicht erzwungen
    case required                    // Build unter minBuild → blockierend
}

@MainActor
final class AppUpdateChecker: ObservableObject {
    @Published var state: UpdateState = .ok

    private let db = Firestore.firestore()

    private var currentBuild: Int {
        Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
    }

    func check() async {
        guard currentBuild > 0 else { return }
        do {
            let snap = try await db.collection("config").document("app").getDocument()
            guard let data = snap.data() else { return }
            func intVal(_ key: String) -> Int { (data[key] as? NSNumber)?.intValue ?? 0 }
            let minBuild      = intVal("minBuild")
            let latestBuild   = intVal("latestBuild")
            let latestVersion = (data["latestVersion"] as? String) ?? ""

            // Neuester Build kommt IMMER rein — unabhängig von minBuild. Verhindert, dass eine
            // versehentlich zu hoch gesetzte minBuild die aktuellste installierte Version aussperrt.
            if currentBuild >= latestBuild {
                state = .ok
            } else if currentBuild < minBuild {
                state = .required
            } else {
                state = .optional(version: latestVersion)
            }
        } catch {
            // Offline / Dokument fehlt / Fehler → niemals fälschlich blockieren.
            state = .ok
        }
    }
}

struct UpdatePromptView: View {
    let state: UpdateState
    var onDismiss: () -> Void
    @ObservedObject private var lm = LanguageManager.shared

    private let appStoreURL = URL(string: "https://apps.apple.com/de/app/one-kick/id6773107845")!

    private var isRequired: Bool { state == .required }

    private var titleText: String {
        isRequired ? lm.t("update.requiredTitle") : lm.t("update.optionalTitle")
    }

    private var bodyText: String {
        isRequired ? lm.t("update.requiredBody") : lm.t("update.optionalBody")
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.8).ignoresSafeArea()

            VStack(spacing: 16) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 52))
                    .foregroundColor(.oneKickNeon)

                Text(titleText)
                    .font(.title3).bold()
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)

                Text(bodyText)
                    .font(.subheadline)
                    .foregroundColor(.gray)
                    .multilineTextAlignment(.center)

                Button(action: { UIApplication.shared.open(appStoreURL) }) {
                    Text(lm.t("update.now"))
                        .font(.headline).bold()
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.oneKickNeon)
                        .cornerRadius(14)
                }

                if !isRequired {
                    Button(action: onDismiss) {
                        Text(lm.t("update.later"))
                            .font(.subheadline)
                            .foregroundColor(.gray)
                    }
                }
            }
            .padding(24)
            .background(Color.oneKickDarkGray)
            .cornerRadius(20)
            .padding(.horizontal, 32)
        }
    }
}
