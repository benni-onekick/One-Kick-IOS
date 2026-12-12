//
//  NotificationViewController.swift
//  TipNotificationExtension
//
//  Tipp direkt aus der Erinnerung: Ergebnis per +/− setzen und wählen, für welche Tipprunden der Tipp
//  gilt („Alle" oder einzelne). Vorauswahl folgt der Einstellung „Übergreifend tippen".
//  Gespeichert wird über die App (App-Group „pendingTips", AppDelegate.processPendingTips).
//

import UIKit
import UserNotifications
import UserNotificationsUI

class NotificationViewController: UIViewController, UNNotificationContentExtension {

    @IBOutlet private var label: UILabel? // storyboard-Kompatibilität — wird ausgeblendet

    private var homeGoals = 0
    private var awayGoals = 0
    private var fixtureId = 0

    private var communityIds: [String] = []
    private var communityNames: [String] = []
    private var selected = Set<String>()
    private var txtAll = "Alle"

    private let leagueLabel    = UILabel()
    private let kickoffLabel   = UILabel()
    private let promptLabel    = UILabel()
    private let homeTeamLabel  = UILabel()
    private let awayTeamLabel  = UILabel()
    private let homeScoreLabel = UILabel()
    private let awayScoreLabel = UILabel()
    private let forLabel       = UILabel()
    private let chipsStack     = UIStackView()
    private let chipsScroll    = UIScrollView()

    private let neon     = UIColor(red: 216/255, green: 255/255, blue: 0, alpha: 1)   // App-Neon
    private let bg       = UIColor(red: 13/255, green: 13/255, blue: 13/255, alpha: 1) // oneKickBlack
    private let card     = UIColor(red: 31/255, green: 31/255, blue: 31/255, alpha: 1) // oneKickDarkGray

    override func viewDidLoad() {
        super.viewDidLoad()
        label?.isHidden = true
        view.backgroundColor = bg
        buildLayout()
        updateScoreLabels()
    }

    // MARK: - Notification Content Extension

    func didReceive(_ notification: UNNotification) {
        let info = notification.request.content.userInfo
        leagueLabel.text   = (info["leagueName"] as? String ?? "").uppercased()
        kickoffLabel.text  = info["kickoffText"] as? String
        homeTeamLabel.text = info["homeTeam"] as? String ?? "Heim"
        awayTeamLabel.text = info["awayTeam"] as? String ?? "Auswärts"
        fixtureId          = info["fixtureId"] as? Int ?? 0
        promptLabel.text   = info["txtPrompt"] as? String ?? "Dein Tipp"
        forLabel.text      = info["txtFor"] as? String ?? "Tipp gilt für"
        txtAll             = info["txtAll"] as? String ?? "Alle"

        communityIds   = info["communityIds"] as? [String] ?? []
        communityNames = info["communityNames"] as? [String] ?? []
        if communityNames.count != communityIds.count {
            communityNames = communityIds.enumerated().map { "Runde \($0.offset + 1)" }
        }
        // Übergreifend an → alle Runden vorausgewählt, sonst nur die erste.
        let cross = info["crossTipping"] as? Bool ?? true
        selected = cross ? Set(communityIds) : Set(communityIds.prefix(1))
        rebuildChips()
    }

    func didReceive(_ response: UNNotificationResponse,
                   completionHandler completion: @escaping (UNNotificationContentExtensionResponseOption) -> Void) {
        if response.actionIdentifier == "ACTION_TIPPEN" {
            savePendingTip(from: response.notification)
            // Action an die App weiterleiten → .foreground öffnet die App, AppDelegate speichert den Tipp.
            completion(.dismissAndForwardAction)
        } else {
            completion(.dismiss)
        }
    }

    // MARK: - Stepper

    @objc private func homeUp()   { tap(); homeGoals = min(homeGoals + 1, 20); updateScoreLabels() }
    @objc private func homeDown() { tap(); homeGoals = max(homeGoals - 1,  0); updateScoreLabels() }
    @objc private func awayUp()   { tap(); awayGoals = min(awayGoals + 1, 20); updateScoreLabels() }
    @objc private func awayDown() { tap(); awayGoals = max(awayGoals - 1,  0); updateScoreLabels() }

    private func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }

    private func updateScoreLabels() {
        homeScoreLabel.text = "\(homeGoals)"
        awayScoreLabel.text = "\(awayGoals)"
    }

    // MARK: - Runden-Auswahl

    private func rebuildChips() {
        chipsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let showSection = communityIds.count > 1
        forLabel.isHidden = communityIds.isEmpty
        chipsScroll.isHidden = communityIds.isEmpty
        guard !communityIds.isEmpty else { return }

        if showSection {
            let allOn = selected.count == communityIds.count
            chipsStack.addArrangedSubview(chip(title: "\(txtAll) (\(communityIds.count))", on: allOn, tag: -1))
        }
        for (i, name) in communityNames.enumerated() {
            let on = selected.contains(communityIds[i])
            chipsStack.addArrangedSubview(chip(title: name, on: on, tag: i))
        }
    }

    private func chip(title: String, on: Bool, tag: Int) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.cornerStyle = .capsule
        config.baseBackgroundColor = on ? neon : card
        config.baseForegroundColor = on ? .black : .white
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = .systemFont(ofSize: 13, weight: .semibold)
            return a
        }
        let btn = UIButton(configuration: config)
        btn.tag = tag
        btn.addTarget(self, action: #selector(chipTapped(_:)), for: .touchUpInside)
        return btn
    }

    @objc private func chipTapped(_ sender: UIButton) {
        tap()
        if sender.tag == -1 {
            selected = selected.count == communityIds.count ? Set(communityIds.prefix(1)) : Set(communityIds)
        } else {
            let id = communityIds[sender.tag]
            if selected.contains(id) {
                // Mindestens eine Runde bleibt ausgewählt.
                if selected.count > 1 { selected.remove(id) }
            } else {
                selected.insert(id)
            }
        }
        rebuildChips()
    }

    // MARK: - App Group Speicher

    private func savePendingTip(from notification: UNNotification) {
        let info = notification.request.content.userInfo
        // Reihenfolge der ursprünglichen Liste beibehalten; Fallback: alle.
        let ids = communityIds.filter { selected.contains($0) }
        guard let defaults = UserDefaults(suiteName: "group.com.Benni.One-Kick") else { return }
        var pending = defaults.array(forKey: "pendingTips") as? [[String: Any]] ?? []
        pending.append([
            "fixtureId":    fixtureId,
            "homeGoals":    homeGoals,
            "awayGoals":    awayGoals,
            "communityIds": ids.isEmpty ? communityIds : ids,
            "kickoff":      info["kickoff"] as? Double ?? Date().timeIntervalSince1970,
            "timestamp":    Date().timeIntervalSince1970
        ])
        defaults.set(pending, forKey: "pendingTips")
    }

    // MARK: - Layout

    private func buildLayout() {
        leagueLabel.font          = .systemFont(ofSize: 11, weight: .heavy)
        leagueLabel.textColor     = .systemGray
        leagueLabel.textAlignment = .center

        kickoffLabel.font          = .systemFont(ofSize: 12, weight: .medium)
        kickoffLabel.textColor     = .systemGray
        kickoffLabel.textAlignment = .center

        promptLabel.font          = .systemFont(ofSize: 15, weight: .bold)
        promptLabel.textColor     = neon
        promptLabel.textAlignment = .center

        for lbl in [homeTeamLabel, awayTeamLabel] {
            lbl.font          = .systemFont(ofSize: 15, weight: .bold)
            lbl.textColor     = .white
            lbl.textAlignment = .center
            lbl.numberOfLines = 2
            lbl.adjustsFontSizeToFitWidth = true
            lbl.minimumScaleFactor = 0.7
        }

        let homeColumn = teamColumn(team: homeTeamLabel, score: homeScoreLabel,
                                    minus: #selector(homeDown), plus: #selector(homeUp))
        let awayColumn = teamColumn(team: awayTeamLabel, score: awayScoreLabel,
                                    minus: #selector(awayDown), plus: #selector(awayUp))

        let colon = UILabel()
        colon.text = ":"
        colon.font = .systemFont(ofSize: 30, weight: .black)
        colon.textColor = .systemGray

        let matchRow = UIStackView(arrangedSubviews: [homeColumn, colon, awayColumn])
        matchRow.axis = .horizontal
        matchRow.alignment = .center
        matchRow.distribution = .equalCentering
        matchRow.spacing = 8

        let header = UIStackView(arrangedSubviews: [leagueLabel, kickoffLabel, promptLabel])
        header.axis = .vertical
        header.spacing = 2
        header.alignment = .center

        forLabel.font = .systemFont(ofSize: 11, weight: .heavy)
        forLabel.textColor = .systemGray

        chipsStack.axis = .horizontal
        chipsStack.spacing = 8
        chipsStack.translatesAutoresizingMaskIntoConstraints = false
        chipsScroll.showsHorizontalScrollIndicator = false
        chipsScroll.addSubview(chipsStack)
        chipsScroll.translatesAutoresizingMaskIntoConstraints = false

        for sub in [header, matchRow, forLabel, chipsScroll] as [UIView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(sub)
        }

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            header.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            matchRow.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            matchRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            matchRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            homeColumn.widthAnchor.constraint(equalTo: awayColumn.widthAnchor),
            homeColumn.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.4),

            forLabel.topAnchor.constraint(equalTo: matchRow.bottomAnchor, constant: 16),
            forLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),

            chipsScroll.topAnchor.constraint(equalTo: forLabel.bottomAnchor, constant: 6),
            chipsScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            chipsScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            chipsScroll.heightAnchor.constraint(equalToConstant: 34),
            chipsScroll.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -16),

            chipsStack.topAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.topAnchor),
            chipsStack.bottomAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.bottomAnchor),
            chipsStack.leadingAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.leadingAnchor),
            chipsStack.trailingAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.trailingAnchor,
                                                 constant: -16),
            chipsStack.heightAnchor.constraint(equalTo: chipsScroll.frameLayoutGuide.heightAnchor),
        ])
    }

    /// Teamname, darunter Ergebnis-Kästchen mit runden −/+ Knöpfen.
    private func teamColumn(team: UILabel, score: UILabel, minus: Selector, plus: Selector) -> UIView {
        score.font          = .systemFont(ofSize: 36, weight: .black)
        score.textColor     = .white
        score.textAlignment = .center

        let box = UIView()
        box.backgroundColor = card
        box.layer.cornerRadius = 14
        box.layer.borderWidth = 1
        box.layer.borderColor = UIColor.white.withAlphaComponent(0.1).cgColor
        score.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(score)
        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: 64),
            box.heightAnchor.constraint(equalToConstant: 58),
            score.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            score.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])

        let scoreRow = UIStackView(arrangedSubviews: [roundButton("minus", action: minus), box,
                                                      roundButton("plus", action: plus)])
        scoreRow.axis = .horizontal
        scoreRow.alignment = .center
        scoreRow.spacing = 8

        let column = UIStackView(arrangedSubviews: [team, scoreRow])
        column.axis = .vertical
        column.alignment = .center
        column.spacing = 8
        return column
    }

    private func roundButton(_ symbol: String, action: Selector) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.image = UIImage(systemName: symbol,
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .black))
        config.cornerStyle = .capsule
        config.baseBackgroundColor = neon.withAlphaComponent(0.15)
        config.baseForegroundColor = neon
        let btn = UIButton(configuration: config)
        btn.addTarget(self, action: action, for: .touchUpInside)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.widthAnchor.constraint(equalToConstant: 36).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 36).isActive = true
        return btn
    }
}
