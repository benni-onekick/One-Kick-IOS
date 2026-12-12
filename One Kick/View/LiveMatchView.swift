//
//  LiveMatchView.swift
//  One Kick
//

import SwiftUI
import Combine

struct LiveMatchView: View {
    let match: MatchData

    @Environment(\.dismiss) var dismiss
    @State private var events: [MatchEvent] = []
    @State private var statistics: [TeamStatistics] = []
    @State private var lineups: [TeamLineup] = []
    @State private var playerStats: [Int: PlayerMatchStat] = [:]
    @State private var isLoadingEvents = true
    @State private var isLoadingStats = true
    @State private var isLoadingLineup = true
    @State private var selectedTab = 0
    @State private var ratingTeam = 0   // 0 = Heim, 1 = Auswärts
    @State private var myTips: [(community: String, home: Int, away: Int)] = []
    @State private var isLoadingMyTips = true
    @State private var liveMatch: MatchData?
    @ObservedObject private var lm = LanguageManager.shared
    @ObservedObject private var liveActivities = LiveActivityManager.shared

    private let betManager = BetManager()

    // Reiter-Reihenfolge (Index 0–4): Meine Tipps · Aufstellung · Ereignisse · Statistiken · Tabelle
    private let tabKeys = ["live.tab.myTips", "tipping.lineup", "live.tab.events", "live.tab.stats", "tipping.table"]

    init(match: MatchData) {
        self.match = match
        // Immer mit „Meine Tipps" starten – egal ob live oder nicht.
        _selectedTab = State(initialValue: 0)
    }

    private let service = APIFootballService()
    private var isLive: Bool { ["1H","2H","HT","ET","P","LIVE"].contains(match.fixture.status.short) }
    private var isStarted: Bool { !["NS", "TBD"].contains(match.fixture.status.short) }

    // Offizieller API-Score (live aktualisiert via fetchFixturesByIds). Eigentore sind hier bereits
    // korrekt dem begünstigten Team zugeordnet – keine eigene Event-Neuberechnung nötig.
    private var displayMatch: MatchData { liveMatch ?? match }
    private var displayScore: (home: Int, away: Int) {
        (home: displayMatch.goals.home ?? 0, away: displayMatch.goals.away ?? 0)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.oneKickBlack.ignoresSafeArea()

                VStack(spacing: 0) {
                    matchHeader
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 12)

                    tabBar
                        .padding(.bottom, 12)

                    switch selectedTab {
                    case 0:  myTipsTab
                    case 1:  lineupTab
                    case 2:  eventsTab
                    case 3:  statsTab
                    default: tabelleTab
                    }
                }
            }
            .navigationTitle(isLive ? lm.t("match.liveInfo") : lm.t("match.info"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(lm.t("action.close")) { dismiss() }
                        .foregroundColor(.oneKickNeon)
                }
                if isLive {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: { Task { await loadData(invalidateCache: true) } }) {
                            Image(systemName: "arrow.clockwise")
                                .foregroundColor(.oneKickNeon)
                        }
                    }
                }
            }
        }
        .task { await loadData(invalidateCache: false) }
        .task {
            myTips = await betManager.loadMyTipsByCommunity(fixtureId: match.fixture.id)
            isLoadingMyTips = false
        }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in
            guard isLive else { return }
            Task { await loadData(invalidateCache: false) }
        }
    }

    // Lokalisierter Teamname; bei Nationalmannschaften zusätzlich die Flagge.
    private func teamLabel(_ name: String) -> String {
        nationalTeamLeagueIDs.contains(match.league.id)
            ? teamNameWithFlag(name)
            : localizedTeamName(name)
    }

    // MARK: - Reiter-Leiste (horizontal scrollbar, volle Labels)

    private var tabBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 22) {
                    ForEach(Array(tabKeys.enumerated()), id: \.offset) { idx, key in
                        Button {
                            HapticManager.instance.impact(style: .light)
                            withAnimation(.easeInOut(duration: 0.2)) { selectedTab = idx }
                        } label: {
                            VStack(spacing: 6) {
                                Text(lm.t(key))
                                    .font(.system(size: 14, weight: selectedTab == idx ? .bold : .medium))
                                    .foregroundColor(selectedTab == idx ? .oneKickNeon : .gray)
                                    .fixedSize()
                                Rectangle()
                                    .fill(selectedTab == idx ? Color.oneKickNeon : .clear)
                                    .frame(height: 2)
                            }
                        }
                        .id(idx)
                    }
                }
                .padding(.horizontal, 16)
            }
            .onChange(of: selectedTab) { _, new in
                withAnimation { proxy.scrollTo(new, anchor: .center) }
            }
        }
    }

    // MARK: - Header

    private var matchHeader: some View {
        VStack(spacing: 12) {
            HStack {
                VStack(spacing: 6) {
                    Text(teamLabel(match.teams.home.name))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)

                VStack(spacing: 4) {
                    if isStarted {
                        if isLive {
                            HStack(spacing: 4) {
                                Circle().fill(Color.red).frame(width: 6, height: 6)
                                Text("LIVE").font(.system(size: 10, weight: .black)).foregroundColor(.red)
                            }
                        }
                        Text("\(displayScore.home) : \(displayScore.away)")
                            .font(.system(size: 28, weight: .black))
                            .foregroundColor(.white)
                        if match.fixture.status.short == "HT" {
                            Text(lm.t("live.ht")).font(.system(size: 12, weight: .bold)).foregroundColor(.gray)
                        } else if let elapsed = displayMatch.fixture.status.elapsed {
                            Text("\(elapsed)'").font(.system(size: 12, weight: .bold)).foregroundColor(.gray)
                        }
                    } else {
                        Text(kickoffText)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.oneKickNeon)
                            .multilineTextAlignment(.center)
                    }
                }

                VStack(spacing: 6) {
                    Text(teamLabel(match.teams.away.name))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
            }

            if hasVenueInfo {
                Divider().background(Color.white.opacity(0.08))
                venueInfoRow
            }
        }
        .padding(14)
        .background(Color.oneKickDarkGray)
        .cornerRadius(14)
    }

    // MARK: - Spielinfos (Stadion · Stadt · Schiedsrichter)

    private var hasVenueInfo: Bool {
        (match.fixture.venue?.name?.isEmpty == false)
            || (match.fixture.venue?.city?.isEmpty == false)
            || (match.fixture.referee?.isEmpty == false)
    }

    private var venueInfoRow: some View {
        let stadium = [match.fixture.venue?.name, match.fixture.venue?.city]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        return VStack(spacing: 6) {
            if !stadium.isEmpty {
                infoLine(icon: "sportscourt", text: stadium)
            }
            if let ref = match.fixture.referee, !ref.isEmpty {
                infoLine(icon: "flag.fill", text: ref)
            }
        }
    }

    private func infoLine(icon: String, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundColor(.gray)
                .frame(width: 16)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white.opacity(0.85))
                .lineLimit(1)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var kickoffText: String {
        let iso = ISO8601DateFormatter()
        guard let date = iso.date(from: match.fixture.date) else { return "" }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: lm.currentLanguage)
        fmt.dateFormat = "d.M.\nHH:mm"
        return fmt.string(from: date)
    }

    // MARK: - Events Tab

    @ViewBuilder
    private var eventsTab: some View {
        if isLoadingEvents {
            ProgressView().tint(.oneKickNeon).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if events.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "clock").font(.system(size: 40)).foregroundColor(.gray)
                Text(lm.t("live.noEvents"))
                    .font(.headline).foregroundColor(.white)
                Text(lm.t("live.noEventsDesc"))
                    .font(.caption).foregroundColor(.gray).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 32)
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(events.enumerated()), id: \.element.id) { idx, event in
                        LiveEventRow(event: event, homeTeamId: match.teams.home.id)
                        if idx < events.count - 1 {
                            Divider().background(Color.white.opacity(0.06)).padding(.leading, 56)
                        }
                    }
                }
                .background(Color.oneKickDarkGray.opacity(0.6))
                .cornerRadius(14)
                .padding(.horizontal, 16)
                Spacer(minLength: 40)
            }
        }
    }

    // MARK: - Stats Tab

    @ViewBuilder
    private var statsTab: some View {
        if isLoadingStats {
            ProgressView().tint(.oneKickNeon).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if statistics.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "chart.bar").font(.system(size: 40)).foregroundColor(.gray)
                Text(lm.t("live.noStats"))
                    .font(.headline).foregroundColor(.white)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let homeStats = statistics.first(where: { $0.team.id == match.teams.home.id })
            let awayStats = statistics.first(where: { $0.team.id == match.teams.away.id })

            ScrollView {
                if let home = homeStats, let away = awayStats {
                    VStack(spacing: 0) {
                        HStack {
                            HStack(spacing: 6) {
                                Text(teamLabel(match.teams.home.name))
                                    .font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            HStack(spacing: 6) {
                                Text(teamLabel(match.teams.away.name))
                                    .font(.system(size: 12, weight: .bold)).foregroundColor(.white)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)

                        Divider().background(Color.white.opacity(0.08))

                        ForEach(Array(buildStatRows(home: home, away: away).enumerated()), id: \.offset) { idx, row in
                            LiveStatRow(homeValue: row.home, label: row.label, awayValue: row.away)
                            if idx < buildStatRows(home: home, away: away).count - 1 {
                                Divider().background(Color.white.opacity(0.06)).padding(.horizontal, 16)
                            }
                        }
                    }
                    .background(Color.oneKickDarkGray.opacity(0.6))
                    .cornerRadius(14)
                    .padding(.horizontal, 16)
                }
                Spacer(minLength: 40)
            }
        }
    }

    // MARK: - Aufstellung Tab (vor Anpfiff voraussichtlich; ab Anpfiff inkl. Noten)

    @ViewBuilder
    private var lineupTab: some View {
        if isLoadingLineup {
            ProgressView().tint(.oneKickNeon).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if lineups.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "person.3.fill").font(.system(size: 40)).foregroundColor(.gray)
                Text(lm.t("lineup.notAvailable"))
                    .font(.headline).foregroundColor(.white)
                Text(lm.t("lineup.notAvailableDesc"))
                    .font(.caption).foregroundColor(.gray).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 32)
        } else {
            let teamId = ratingTeam == 0 ? match.teams.home.id : match.teams.away.id
            let teamLineup = lineups.first(where: { $0.team.id == teamId })

            VStack(spacing: 10) {
                Picker("", selection: $ratingTeam) {
                    Text(teamLabel(match.teams.home.name)).tag(0)
                    Text(teamLabel(match.teams.away.name)).tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)

                ScrollView {
                    if let lineup = teamLineup {
                        // playerStats ist vor Anpfiff leer → reine Aufstellung,
                        // ab Anpfiff verschmelzen Noten/Events in dieselbe Ansicht.
                        LineupTeamSection(lineup: lineup, stats: playerStats)
                    } else {
                        Text(lm.t("live.noLineup"))
                            .font(.caption).foregroundColor(.gray)
                            .padding(.top, 40)
                    }
                    Spacer(minLength: 40)
                }
            }
        }
    }

    // MARK: - Tabelle Tab (vor Anpfiff aktuelle Tabelle; live mit laufenden Veränderungen)

    @ViewBuilder
    private var tabelleTab: some View {
        let leagueName = LeagueMapper.getName(for: match.league.id) ?? match.league.name
        if [1, 4, 5].contains(match.league.id) {
            GroupStandingsSheet(leagueID: match.league.id, leagueName: leagueName, embedded: true)
        } else {
            StandingsSheet(leagueID: match.league.id, leagueName: leagueName, embedded: true)
        }
    }

    // MARK: - Meine Tipps Tab (mein Tipp + Punkte je Community, in der ich dieses Spiel getippt habe)

    @ViewBuilder
    private var myTipsTab: some View {
        if isLoadingMyTips {
            ProgressView().tint(.oneKickNeon).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if myTips.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "pencil.slash").font(.system(size: 40)).foregroundColor(.gray)
                Text(lm.t("myTips.none"))
                    .font(.subheadline).foregroundColor(.gray).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 32)
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Spacer()
                        Text(lm.t("compare.colTip")).frame(width: 48)
                        Text(lm.t("compare.colPoints")).frame(width: 40, alignment: .trailing)
                    }
                    .font(.system(size: 10, weight: .bold)).foregroundColor(.gray)
                    .padding(.horizontal, 16).padding(.vertical, 9)

                    Divider().background(Color.white.opacity(0.08))

                    ForEach(Array(myTips.enumerated()), id: \.offset) { idx, t in
                        HStack(spacing: 10) {
                            Text(t.community)
                                .font(.system(size: 14, weight: .medium)).foregroundColor(.white).lineLimit(1)
                            Spacer()
                            Text("\(t.home):\(t.away)")
                                .font(.system(size: 14, weight: .bold)).foregroundColor(.white).frame(width: 48)
                            Text("\(tipPoints(tip: (home: t.home, away: t.away), match: match))")
                                .font(.system(size: 14, weight: .black)).foregroundColor(.oneKickNeon)
                                .frame(width: 40, alignment: .trailing)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 11)
                        if idx < myTips.count - 1 {
                            Divider().background(Color.white.opacity(0.06)).padding(.leading, 16)
                        }
                    }
                }
                .background(Color.oneKickDarkGray.opacity(0.6))
                .cornerRadius(14)
                .padding(.horizontal, 16).padding(.top, 4)

                liveActivityButton
                Spacer(minLength: 40)
            }
        }
    }

    /// Live Activity (Sperrbildschirm/Dynamic Island) für dieses Spiel starten/beenden – nur bis Abpfiff.
    @ViewBuilder
    private var liveActivityButton: some View {
        let current = liveMatch ?? match
        let finished = ["FT", "AET", "PEN", "AWD", "WO", "PST", "CANC", "ABD"].contains(current.fixture.status.short)
        if liveActivities.isAvailable, !finished, let first = myTips.first {
            let running = liveActivities.isRunning(match.fixture.id)
            Button(action: {
                HapticManager.instance.impact(style: .medium)
                if running {
                    liveActivities.stop(fixtureId: match.fixture.id)
                } else {
                    liveActivities.start(match: current,
                                         leagueName: LeagueMapper.getName(for: match.league.id) ?? match.league.name,
                                         tipHome: first.home, tipAway: first.away,
                                         communityCount: myTips.count)
                }
            }) {
                HStack(spacing: 8) {
                    Image(systemName: running ? "stop.circle.fill" : "iphone.badge.play")
                    Text(lm.t(running ? "liveActivity.stop" : "liveActivity.start"))
                        .font(.subheadline.bold())
                }
                .foregroundColor(running ? .white : .black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(running ? Color.oneKickDarkGray : Color.oneKickNeon)
                .cornerRadius(14)
            }
            .padding(.horizontal, 16).padding(.top, 12)

            Text(lm.t("liveActivity.hint"))
                .font(.caption2).foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24).padding(.top, 4)
        }
    }

    // MARK: - Data

    private func loadData(invalidateCache: Bool) async {
        if invalidateCache {
            isLoadingEvents = true
            isLoadingStats = true
            isLoadingLineup = true
        }
        async let e = service.fetchMatchEvents(for: match.fixture.id, isLive: isLive)
        async let s = service.fetchMatchStatistics(for: match.fixture.id, isLive: isLive)
        let (evts, stats) = await (e, s)
        events = evts
        isLoadingEvents = false
        statistics = stats
        isLoadingStats = false

        // Frischer offizieller Score/Minute für den Header (Snapshot `match` ist eingefroren)
        if isLive, let fresh = (await service.fetchFixturesByIds([match.fixture.id])).first {
            liveMatch = fresh
        }

        // Aufstellung immer laden (vor Anpfiff voraussichtlich, wenn von der API geliefert)
        if lineups.isEmpty { lineups = await service.fetchLineups(for: match.fixture.id) }
        isLoadingLineup = false

        // Spielernoten/-events nur nach Anpfiff
        if isStarted {
            playerStats = await service.fetchPlayerStats(for: match.fixture.id, isLive: isLive)
        }
    }

    private struct StatRow {
        let home: String
        let label: String
        let away: String
    }

    private func buildStatRows(home: TeamStatistics, away: TeamStatistics) -> [StatRow] {
        let keys: [(api: String, label: String)] = [
            ("Ball Possession",  "Ballbesitz"),
            ("Shots on Goal",    "Torschüsse"),
            ("Total Shots",      "Schüsse gesamt"),
            ("Blocked Shots",    "Geblockte Schüsse"),
            ("Shots insidebox",  "Schüsse im Strafraum"),
            ("Shots outsidebox", "Schüsse außerhalb"),
            ("Corner Kicks",     "Ecken"),
            ("Fouls",            "Fouls"),
            ("Offsides",         "Abseits"),
            ("Yellow Cards",     "Gelbe Karten"),
            ("Red Cards",        "Rote Karten"),
            ("Goalkeeper Saves", "Paraden"),
            ("Total passes",     "Pässe gesamt"),
            ("Passes accurate",  "Genaue Pässe"),
            ("Passes %",         "Passquote"),
        ]
        return keys.compactMap { key in
            let h = home.value(for: key.api)
            let a = away.value(for: key.api)
            guard h != "-" || a != "-" else { return nil }
            return StatRow(home: h, label: key.label, away: a)
        }
    }
}

// MARK: - Event Row

struct LiveEventRow: View {
    let event: MatchEvent
    let homeTeamId: Int

    // API-Football ordnet `event.team` bereits dem begünstigten Team zu (auch beim Eigentor) →
    // direkt verwenden, keine Invertierung.
    private var isHome: Bool { event.team.id == homeTeamId }

    private var iconName: String {
        switch event.type {
        case "Goal":   return "soccerball"
        case "Card":   return "rectangle.fill"
        case "subst":  return "arrow.left.arrow.right"
        case "Var":    return "tv"
        default:       return "circle.fill"
        }
    }

    private var iconColor: Color {
        switch event.type {
        case "Goal": return .oneKickNeon
        case "Card":
            if event.detail.contains("Red") { return .red }
            return .yellow
        default: return .gray
        }
    }

    private var subtitle: String? {
        switch event.type {
        case "Goal":
            if let assist = event.assist?.name { return "Vorlage: \(assist)" }
            if event.detail.contains("Own Goal") { return "Eigentor" }
            if event.detail.contains("Penalty")  { return "Elfmeter" }
            return nil
        case "subst":
            let incoming = event.player?.name ?? ""
            let outgoing = event.assist?.name ?? ""
            if !incoming.isEmpty && !outgoing.isEmpty { return "▲ \(incoming)  ▼ \(outgoing)" }
            if !outgoing.isEmpty { return "▼ \(outgoing)" }
            return nil
        default:
            return nil
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            // Home side
            if isHome {
                eventContent(alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                minuteAndIcon
            } else {
                Color.clear.frame(maxWidth: .infinity)
                minuteAndIcon
                eventContent(alignment: .trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var minuteAndIcon: some View {
        VStack(spacing: 3) {
            Text("\(event.time.elapsed ?? 0)'")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.gray)
            Image(systemName: iconName)
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(iconColor)
                .frame(width: 22, height: 22)
        }
        .frame(width: 40)
    }

    private func eventContent(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            // Auswechslungen: Subtitle enthält bereits beide Spieler (▲/▼), kein Haupttext nötig
            if event.type != "subst" {
                Text(event.player?.name ?? "")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .multilineTextAlignment(alignment == .leading ? .leading : .trailing)
            }
            if let sub = subtitle {
                Text(sub)
                    .font(.system(size: event.type == "subst" ? 11 : 10))
                    .foregroundColor(event.type == "subst" ? .white.opacity(0.85) : .gray)
                    .lineLimit(2)
                    .multilineTextAlignment(alignment == .leading ? .leading : .trailing)
            }
        }
        .padding(.horizontal, 8)
    }
}

// MARK: - Stat Row

struct LiveStatRow: View {
    let homeValue: String
    let label: String
    let awayValue: String

    var body: some View {
        HStack {
            Text(homeValue)
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .frame(width: 140)

            Text(awayValue)
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }
}
