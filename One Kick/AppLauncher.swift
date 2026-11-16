//
//  AppLauncher.swift
//  One Kick
//
//  Unter Unit-Tests startet eine leere Host-App statt der echten (Firebase, Login, Caches),
//  sonst läuft der Test-Runner beim Vorbereiten in den Timeout.
//

import SwiftUI

@main
enum AppLauncher {
    static func main() {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            TestHostApp.main()
        } else {
            One_KickApp.main()
        }
    }
}

private struct TestHostApp: App {
    var body: some Scene {
        WindowGroup { Text("Tests laufen") }
    }
}
