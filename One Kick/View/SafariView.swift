//
//  SafariView.swift
//  One Kick
//
//  In-App-Browser (SFSafariViewController) für News-Artikel: öffnet Links INNERHALB der App
//  statt die App zu verlassen und extern Safari zu starten.
//

import SwiftUI
import SafariServices

/// Identifizierbarer URL-Wrapper für `.sheet(item:)` — `URL` ist nicht von sich aus `Identifiable`.
struct IdentifiableURL: Identifiable {
    let id = UUID()
    let url: URL
}

/// SwiftUI-Wrapper um `SFSafariViewController`. SFSafariViewController akzeptiert ausschließlich
/// `http`/`https` — die Aufrufstelle muss das sicherstellen (sonst Crash).
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let config = SFSafariViewController.Configuration()
        config.entersReaderIfAvailable = false
        let vc = SFSafariViewController(url: url, configuration: config)
        vc.preferredControlTintColor = UIColor(Color.oneKickNeon)
        return vc
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
