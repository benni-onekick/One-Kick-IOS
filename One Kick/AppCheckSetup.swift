//
//  AppCheckSetup.swift
//  One Kick
//
//  Firebase App Check: weist gegenüber footballProxy/newsProxy nach, dass Anfragen aus der echten,
//  unveränderten App kommen (App Attest). Schützt API-Kontingent und Cloud-Budget vor Fremdnutzung.
//  Debug-Builds nutzen den Debug-Provider (Token steht beim Start in der Xcode-Konsole und muss
//  in der Firebase-Konsole unter App Check → „Debug-Tokens verwalten" eingetragen werden).
//

import FirebaseAppCheck
import FirebaseCore

enum AppCheckSetup {
    static func configure() {
        #if DEBUG
        AppCheck.setAppCheckProviderFactory(AppCheckDebugProviderFactory())
        #else
        AppCheck.setAppCheckProviderFactory(AppAttestProviderFactory())
        #endif
    }

    /// Debug-Builds: lokales Debug-Token gut auffindbar in die Xcode-Konsole schreiben
    /// (Filter „ONEKICK“), damit es in der Firebase-Konsole eingetragen werden kann.
    static func logDebugToken() {
        #if DEBUG
        guard let app = FirebaseApp.app(), let provider = AppCheckDebugProvider(app: app) else { return }
        print("ONEKICK App Check debug token: \(provider.localDebugToken())")
        #endif
    }

    /// Aktuelles App-Check-Token (vom SDK gecacht). nil, wenn keins erzeugt werden kann —
    /// die Anfrage geht dann ohne Token raus und der Server entscheidet.
    static func token() async -> String? {
        try? await AppCheck.appCheck().token(forcingRefresh: false).token
    }
}

private final class AppAttestProviderFactory: NSObject, AppCheckProviderFactory {
    func createProvider(with app: FirebaseApp) -> AppCheckProvider? {
        AppAttestProvider(app: app)
    }
}
