//
//  WidgetSnapshot.swift
//  One Kick
//
//  Daten für die Home-/Sperrbildschirm-Widgets. Die App schreibt einen kleinen JSON-Snapshot in die
//  App Group; die Widgets lesen nur diesen (keine eigenen API-/Firestore-Abrufe → keine Kosten).
//  Das Widget-Target enthält eine identische Kopie der Datenstrukturen (`WidgetSnapshot`).
//

import Foundation
import WidgetKit

struct WidgetSnapshot: Codable {
    struct OpenTip: Codable {
        let fixtureId: Int
        let league: String
        let home: String
        let away: String
        let kickoff: Date
        let communityCount: Int
        /// Runden, in denen das Spiel offen ist (für „direkt im Widget tippen").
        var communityIds: [String] = []
        var communityNames: [String] = []
    }

    struct Ranking: Codable {
        let community: String
        let rank: Int
        let total: Int
        let points: Int
    }

    /// Getipptes Spiel des Tages (für „Laufende Spiele"). Stand kommt live aus `liveScores/current`.
    struct LiveTip: Codable, Identifiable {
        let fixtureId: Int
        let league: String
        let home: String
        let away: String
        let kickoff: Date
        let tipHome: Int
        let tipAway: Int
        /// Stand beim letzten App-Öffnen (Fallback, falls der Live-Abruf scheitert).
        var homeGoals: Int
        var awayGoals: Int
        var status: String
        var elapsed: Int?
        var id: Int { fixtureId }
    }

    /// Lokalisierte Texte (das Widget hat keine eigenen Sprachdateien).
    struct Labels: Codable {
        var openTips = "Offene Tipps"
        var noOpenTips = "Alles getippt"
        var nextKickoff = "Nächster Anpfiff"
        var rankings = "Meine Platzierungen"
        var noRankings = "Noch keine Platzierung"
        var points = "Pkt"
        var groupsX = "%d Runden"
        var openShort = "offen"
        var save = "Speichern"
        var tipNow = "Jetzt tippen"
        var forX = "für %@"
        var liveMatches = "Laufende Spiele"
        var noLiveMatches = "Heute keine getippten Spiele"
        var yourTip = "Tipp"
        var halfTime: String? = nil
        var fullTime: String? = nil
        var recentMatches: String? = nil
        var upcomingMatches: String? = nil
        var nextMatchday: String? = nil
        var languageCode: String? = nil
        var kickoffAt: String? = nil
        var asOf: String? = nil
    }

    var openTips: [OpenTip] = []
    var openTipsTotal = 0
    /// Anpfiff aller offenen Spiele, damit das Widget die Zahl beim Anpfiff selbst verringert (optional für alte Snapshots).
    var openTipKickoffs: [Date]? = nil
    var rankings: [Ranking] = []
    var labels = Labels()
    /// Einstellung „Übergreifend tippen" → Widget speichert in allen Runden oder nur in der ersten.
    var crossTipping = true
    var liveTips: [LiveTip] = []
    /// Öffentlicher Firebase-Web-API-Key (aus GoogleService-Info) für den Live-Stand-Abruf per REST.
    var firestoreApiKey = ""
    var updatedAt = Date()
}

/// Speichert einen Tipp aus dem Schnell-tippen-Widget (Link onekick://savetip?fixture=…&home=…&away=…
/// &kickoff=…&communities=a,b). Gleicher Weg wie normales Tippen (BetManager), danach .tipSaved je Runde.
enum WidgetTipSaver {
    @MainActor
    static func save(url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first(where: { $0.name == name })?.value }
        guard let fixtureId = value("fixture").flatMap(Int.init),
              let home = value("home").flatMap(Int.init),
              let away = value("away").flatMap(Int.init),
              let kickoffTs = value("kickoff").flatMap(Double.init) else { return }
        let communityIds = (value("communities") ?? "").split(separator: ",").map(String.init)
        let kickoff = Date(timeIntervalSince1970: kickoffTs)
        guard !communityIds.isEmpty, kickoff > Date() else { return }

        Task {
            let failed = await BetManager().saveBetToMultipleCommunities(
                fixtureId: fixtureId, communityIds: communityIds,
                homeGoals: home, awayGoals: away, kickoff: kickoff)
            await MainActor.run {
                HapticManager.instance.notification(type: failed.isEmpty ? .success : .error)
                for cid in communityIds where !failed.contains(cid) {
                    NotificationCenter.default.post(name: .tipSaved, object: nil,
                                                    userInfo: ["communityId": cid, "fixtureId": fixtureId])
                }
            }
        }
    }
}

/// Schreibt den Snapshot in die App Group und stößt das Neuladen der Widgets an.
@MainActor
final class WidgetSnapshotWriter {
    static let shared = WidgetSnapshotWriter()
    static let appGroup = "group.com.Benni.One-Kick"
    static let key = "widgetSnapshot_v1"

    private var snapshot = WidgetSnapshot()

    private init() {
        if let data = UserDefaults(suiteName: Self.appGroup)?.data(forKey: Self.key),
           let s = try? JSONDecoder().decode(WidgetSnapshot.self, from: data) {
            snapshot = s
        }
    }

    /// Offene Tipps aus der Startseite: je Spiel ein Eintrag (über alle Runden zusammengefasst).
    func updateOpenTips(_ allTips: [OpenTipItem], currentRounds: [Int: String] = [:]) {
        let iso = ISO8601DateFormatter()
        // Nur der aktuelle Spieltag je Wettbewerb, wie in „Meine Tipps": die Runde des nächsten anstehenden Spiels
        // (getippt oder nicht, aus `currentRounds`). Ist der laufende Spieltag komplett getippt, zählt der nächste
        // also noch nicht mit. Fallback ohne diese Info: Runde des nächsten offenen Spiels.
        var currentRound: [Int: (round: String, kickoff: Date)] = [:]
        for (lid, round) in currentRounds { currentRound[lid] = (round, .distantPast) }
        for t in allTips where currentRounds[t.match.league.id] == nil {
            guard let k = iso.date(from: t.match.fixture.date), k > Date() else { continue }
            let lid = t.match.league.id
            if currentRound[lid] == nil || k < currentRound[lid]!.kickoff {
                currentRound[lid] = (t.match.league.round ?? "", k)
            }
        }
        let tips = allTips.filter { t in
            guard let cur = currentRound[t.match.league.id] else { return false }
            return (t.match.league.round ?? "") == cur.round
        }
        var byFixture: [Int: (tip: OpenTipItem, count: Int)] = [:]
        var idsByFixture: [Int: [String]] = [:]
        var namesByFixture: [Int: [String]] = [:]
        for t in tips {
            let id = t.match.fixture.id
            byFixture[id] = (byFixture[id]?.tip ?? t, (byFixture[id]?.count ?? 0) + 1)
            if let cid = t.community.id, !(idsByFixture[id] ?? []).contains(cid) {
                idsByFixture[id, default: []].append(cid)
                namesByFixture[id, default: []].append(t.community.name)
            }
        }
        var items: [WidgetSnapshot.OpenTip] = []
        let now = Date()
        for entry in byFixture.values {
            let m = entry.tip.match
            guard let kickoff = iso.date(from: m.fixture.date), kickoff > now else { continue }
            items.append(WidgetSnapshot.OpenTip(
                fixtureId: m.fixture.id,
                league: entry.tip.leagueName,
                home: localizedTeamName(m.teams.home.name),
                away: localizedTeamName(m.teams.away.name),
                kickoff: kickoff,
                communityCount: entry.count,
                communityIds: idsByFixture[m.fixture.id] ?? [],
                communityNames: namesByFixture[m.fixture.id] ?? []))
        }
        items.sort { a, b in a.kickoff < b.kickoff }
        snapshot.openTipsTotal = items.count
        snapshot.openTipKickoffs = items.map(\.kickoff)
        snapshot.openTips = Array(items.prefix(6))
        save()
    }

    /// Getippte Spiele für „Laufende Spiele": laufende/heute anstehende (−3 h bis +12 h) und die zuletzt beendeten.
    func updateLiveTips(communities: [CommunityModel], matches: [MatchData]) async {
        let iso = ISO8601DateFormatter()
        let now = Date()
        var byId: [Int: MatchData] = [:]
        for m in matches {
            guard let k = iso.date(from: m.fixture.date),
                  k > now.addingTimeInterval(-3 * 3600), k < now.addingTimeInterval(12 * 3600) else { continue }
            byId[m.fixture.id] = m
        }
        // Eigene Tipps (erste Runde, in der das Spiel getippt ist).
        var allTips: [Int: (h: Int, a: Int)] = [:]
        for c in communities {
            guard let cid = c.id else { continue }
            for (fid, tip) in await BetManager().loadMyTips(communityId: cid) where allTips[fid] == nil {
                allTips[fid] = tip
            }
        }
        // Beendete getippte Spiele fehlen in `matches` (dort nur anstehend/live) → die zuletzt beendeten per ID
        // nachladen. Sie bleiben mit Endstand und Punkten im Widget, bis wieder Spiele laufen (max. 7 Tage, 8 Spiele).
        let recent = await BetManager().myRecentTipFixtureIds(communities: communities,
                                                               since: now.addingTimeInterval(-7 * 86400))
        let missing = recent.filter { byId[$0.key] == nil && allTips[$0.key] != nil }
            .sorted { $0.value > $1.value }.prefix(8).map(\.key)
        if !missing.isEmpty {
            for m in await APIFootballService().fetchFixturesByIds(Array(missing)) {
                byId[m.fixture.id] = m
            }
        }
        guard !byId.isEmpty else {
            snapshot.liveTips = []
            save()
            return
        }
        var tipByFixture: [Int: (h: Int, a: Int)] = [:]
        for (fid, tip) in allTips where byId[fid] != nil { tipByFixture[fid] = tip }
        var list: [WidgetSnapshot.LiveTip] = []
        for (fid, tip) in tipByFixture {
            guard let m = byId[fid], let k = iso.date(from: m.fixture.date) else { continue }
            list.append(WidgetSnapshot.LiveTip(
                fixtureId: fid,
                league: LeagueMapper.getName(for: m.league.id) ?? m.league.name,
                home: localizedTeamName(m.teams.home.name),
                away: localizedTeamName(m.teams.away.name),
                kickoff: k, tipHome: tip.h, tipAway: tip.a,
                homeGoals: m.goals.home ?? 0, awayGoals: m.goals.away ?? 0,
                status: m.fixture.status.short, elapsed: m.fixture.status.elapsed))
        }
        list.sort { a, b in a.kickoff < b.kickoff }
        snapshot.liveTips = Array(list.suffix(16))
        save()
    }

    /// Platzierungen je Community (aus CommunityRankStore).
    func updateRankings(_ ranks: [String: CommunityRank], communities: [CommunityModel]) {
        var list: [WidgetSnapshot.Ranking] = []
        for c in communities {
            guard let id = c.id, let r = ranks[id] else { continue }
            list.append(WidgetSnapshot.Ranking(community: c.name, rank: r.rank, total: r.total, points: r.points))
        }
        list.sort { a, b in a.rank != b.rank ? a.rank < b.rank : a.points > b.points }
        snapshot.rankings = list
        save()
    }

    /// Beim Abmelden: keine fremden Daten auf dem Homescreen stehen lassen.
    func clear() {
        snapshot = WidgetSnapshot()
        save()
    }

    private func save() {
        let lm = LanguageManager.shared
        snapshot.labels = WidgetSnapshot.Labels(
            openTips: lm.t("widget.openTips"),
            noOpenTips: lm.t("widget.noOpenTips"),
            nextKickoff: lm.t("widget.nextKickoff"),
            rankings: lm.t("widget.rankings"),
            noRankings: lm.t("widget.noRankings"),
            points: lm.t("general.pts"),
            groupsX: lm.t("widget.groupsX"),
            openShort: lm.t("widget.openShort"),
            save: lm.t("widget.save"),
            tipNow: lm.t("widget.tipNow"),
            forX: lm.t("widget.forX"),
            liveMatches: lm.t("widget.liveMatches"),
            noLiveMatches: lm.t("widget.noLiveMatches"),
            yourTip: lm.t("widget.yourTip"),
            halfTime: lm.t("widget.halfTime"),
            fullTime: lm.t("widget.fullTime"),
            recentMatches: lm.t("widget.recentMatches"),
            upcomingMatches: lm.t("widget.upcomingMatches"),
            nextMatchday: lm.t("widget.nextMatchday"),
            languageCode: lm.currentLanguage,
            kickoffAt: lm.t("widget.kickoffAt"),
            asOf: lm.t("widget.asOf"))
        if snapshot.firestoreApiKey.isEmpty,
           let path = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist"),
           let dict = NSDictionary(contentsOfFile: path),
           let key = dict["API_KEY"] as? String {
            snapshot.firestoreApiKey = key
        }
        snapshot.crossTipping = UserSettings.shared.crossCommunityTipping
        snapshot.updatedAt = Date()
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults(suiteName: Self.appGroup)?.set(data, forKey: Self.key)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
