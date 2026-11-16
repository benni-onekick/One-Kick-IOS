//
//  AppLog.swift
//  One Kick
//
//  Zentrales Logging: os.Logger für die Konsole, Crashlytics (falls eingebunden) für
//  nicht-fatale Fehler. Decoding-Fehler laufen über `decode`, damit Schema-Änderungen
//  der API nicht mehr als stille Leerzustände untergehen.
//

import Foundation
import os
#if canImport(FirebaseCrashlytics)
import FirebaseCrashlytics
#endif

enum AppLog {
    private static let logger = Logger(subsystem: "com.Benni.One-Kick", category: "app")

    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
    }

    static func error(_ message: String, _ error: Error? = nil, file: String = #fileID, line: Int = #line) {
        let detail = error.map { " – \($0)" } ?? ""
        logger.error("\(message, privacy: .public)\(detail, privacy: .public) [\(file):\(line)]")
        #if canImport(FirebaseCrashlytics)
        Crashlytics.crashlytics().log("\(message)\(detail) [\(file):\(line)]")
        if let error {
            Crashlytics.crashlytics().record(error: error, userInfo: ["context": message, "location": "\(file):\(line)"])
        }
        #endif
    }

    /// Dekodiert und meldet Fehler, statt sie zu verschlucken. Rückgabe nil bei Fehler.
    static func decode<T: Decodable>(_ type: T.Type, from data: Data, file: String = #fileID, line: Int = #line) -> T? {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            let preview = String(decoding: data.prefix(200), as: UTF8.self)
            AppLog.error("Decoding \(T.self) fehlgeschlagen: \(preview)", error, file: file, line: line)
            return nil
        }
    }
}
