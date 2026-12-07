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
