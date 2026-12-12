//
//  BettingPopupView.swift
//  One Kick
//

import SwiftUI
import FirebaseAuth

struct BettingPopupView: View {
    @Binding var isPresented: Bool
    let match: MatchData
    let communityId: String
    var odds: MatchWinnerOdds? = nil
    /// Ist gesetzt → Tipp wird in der Globalen Community gespeichert (statt in Communities).
    var globalLeague: String? = nil
    var onSaved: (() -> Void)? = nil

    @EnvironmentObject var communityManager: CommunityManager

    @AppStorage("showOdds") private var showOdds = true
    @ObservedObject private var lm = LanguageManager.shared
    @State private var homeTip: String = ""
    @State private var awayTip: String = ""
    @State private var isSaving = false
    @State private var inputError = false
    @State private var kickoffPassed = false
    @State private var saveError = false
    @State private var onlyThisCommunity = false

    private let betManager = BetManager()

    private var affectedCommunities: [CommunityModel] {
        guard UserSettings.shared.crossCommunityTipping else { return [] }
        // Über die Liga-ID abgleichen, nicht über den Namen: LeagueMapper.getName(78) liefert „Bundesliga",
        // Communities speichern aber „1. Bundesliga" → übergreifendes Tippen griff bei der BL nie.
        return communityManager.communities.filter { community in
            let hasLeague = community.activeLeagues.contains { LeagueMapper.getID(for: $0) == match.league.id }
            // Ligen, deren Teamfilter dieses Spiel ausschließt, bekommen keinen übergreifenden Tipp.
            return hasLeague && community.includes(match)
        }
    }

    private var affectedCommunityIds: [String] {
        // Die Community, aus der getippt wird, ist immer dabei.
        var ids = affectedCommunities.compactMap { $0.id }
        if !communityId.isEmpty && !ids.contains(communityId) { ids.append(communityId) }
        return ids
    }

    private var showsCrossCommunityBanner: Bool {
        globalLeague == nil && UserSettings.shared.crossCommunityTipping
    }

    var matchDateTime: String {
        let iso = ISO8601DateFormatter()
        guard let date = iso.date(from: match.fixture.date) else { return "" }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: lm.currentLanguage)
        fmt.dateFormat = "EE. dd.MM. – HH:mm 'Uhr'"
        return fmt.string(from: date)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.6)
                .ignoresSafeArea()
                .onTapGesture { isPresented = false }

            ScrollView {
                VStack(spacing: 12) {
                    // HEADER
                    VStack(spacing: 4) {
                        Text(lm.t("tipping.place"))
                            .font(.title2).bold().foregroundColor(.white)
                        Text(matchDateTime)
                            .font(.caption).foregroundColor(.gray)
                    }

                    // WETTQUOTEN
                    if showOdds, let o = odds {
                        oddsView(o)
                    }

                    // TEAMS & EINGABE — Namen-Zeile (flexibel) + fixe, mittige Eingabe-Zeile,
                    // damit Felder und Doppelpunkt unabhängig von der Namenslänge zentriert bleiben.
                    VStack(spacing: 12) {
                        let isNational = nationalTeamLeagueIDs.contains(match.league.id)

                        HStack(spacing: 12) {
                            teamName(isNational ? teamNameWithFlag(match.teams.home.name) : match.teams.home.name)
                            teamName(isNational ? teamNameWithFlag(match.teams.away.name) : match.teams.away.name)
                        }

                        HStack(spacing: 12) {
                            scoreField($homeTip).frame(maxWidth: .infinity)
                            Text(":")
                                .font(.title).bold().foregroundColor(.gray)
                            scoreField($awayTip).frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.vertical, 6)

                    if inputError {
                        Text(lm.t("betting.invalidInput"))
                            .font(.caption).foregroundColor(.orange)
                    }

                    if kickoffPassed {
                        Text(lm.t("betting.kickoffPassed"))
                            .font(.caption).foregroundColor(.orange)
                            .multilineTextAlignment(.center)
                    }

                    if saveError {
                        Text(lm.t("betting.saveFailed"))
                            .font(.caption).foregroundColor(.red)
                            .multilineTextAlignment(.center)
                    }

                    // ÜBERGREIFENDES TIPPEN BANNER
                    if showsCrossCommunityBanner {
                        crossCommunityBanner
                    }

                    // BUTTONS
                    HStack(spacing: 10) {
                        Button(action: {
                            HapticManager.instance.impact(style: .light)
                            isPresented = false
                        }) {
                            Text(lm.t("action.cancel"))
                                .font(.subheadline).bold().foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.oneKickBlack).cornerRadius(12)
                        }

                        Button(action: saveBet) {
                            Group {
                                if isSaving {
                                    ProgressView().tint(.black)
                                } else {
                                    Text(lm.t("action.save")).font(.subheadline).bold().foregroundColor(.black)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.oneKickNeon).cornerRadius(12)
                        }
                        .disabled(isSaving)
                    }
                }
                .padding(18)
                .contentShape(Rectangle())
                .onTapGesture {
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.resignFirstResponder),
                        to: nil, from: nil, for: nil
                    )
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(Color.oneKickDarkGray)
            .cornerRadius(24)
            .shadow(color: .black.opacity(0.3), radius: 20)
            .padding(.horizontal, 20)
        }
        .task { await prefillExistingTip() }
    }

    /// Vorhandenen Tipp laden und die Felder vorbefüllen, damit beim Ändern der aktuelle
    /// Stand sichtbar ist (statt leerer Felder → kein Missverständnis „neuer Tipp wird addiert").
    private func prefillExistingTip() async {
        guard homeTip.isEmpty, awayTip.isEmpty else { return }
        let existing: (home: Int, away: Int)?
        if let league = globalLeague {
            existing = await GlobalBetManager().loadGlobalBets(league: league)[match.fixture.id]
        } else {
            existing = await betManager.loadMyBet(communityId: communityId, fixtureId: match.fixture.id)
        }
        guard let bet = existing else { return }
        homeTip = String(bet.home)
        awayTip = String(bet.away)
    }

    @ViewBuilder
    private var crossCommunityBanner: some View {
        HStack(spacing: 8) {
            communityTile(
                label: lm.t("betting.crossCommunity"),
                active: !onlyThisCommunity
            ) {
                onlyThisCommunity = false
            }

            communityTile(
                label: lm.t("betting.onlyThisCommunity"),
                active: onlyThisCommunity
            ) {
                onlyThisCommunity = true
            }
        }
    }

    private func communityTile(label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: {
            HapticManager.instance.impact(style: .light)
            action()
        }) {
            Text(label)
                .font(.system(size: 11, weight: .bold))
                .multilineTextAlignment(.center)
                .foregroundColor(active ? .black : .gray)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(active ? Color.oneKickNeon : Color.white.opacity(0.08))
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(active ? Color.clear : Color.white.opacity(0.1), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func oddsView(_ o: MatchWinnerOdds) -> some View {
        let rawH = 1 / o.home; let rawD = 1 / o.draw; let rawA = 1 / o.away
        let total = rawH + rawD + rawA
        let pH = rawH / total; let pD = rawD / total; let pA = rawA / total

        return VStack(spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "chart.bar.fill")
                    .font(.system(size: 10)).foregroundColor(.oneKickNeon)
                Text(lm.t("betting.odds"))
                    .font(.system(size: 11, weight: .bold)).foregroundColor(.gray)
                Spacer()
            }

            GeometryReader { geo in
                HStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.green)
                        .frame(width: max(0, geo.size.width * pH))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.gray.opacity(0.5))
                        .frame(width: max(0, geo.size.width * pD))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.red.opacity(0.7))
                        .frame(width: max(0, geo.size.width * pA))
                }
            }
            .frame(height: 7)

            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(String(format: "%.2f", o.home))
                        .font(.system(size: 13, weight: .bold)).foregroundColor(.gray)
                    Text(lm.t("betting.homeWin"))
                        .font(.system(size: 9)).foregroundColor(.gray.opacity(0.7))
                }
                Spacer()
                VStack(alignment: .center, spacing: 1) {
                    Text(String(format: "%.2f", o.draw))
                        .font(.system(size: 13, weight: .semibold)).foregroundColor(.gray)
                    Text(lm.t("stats.draw"))
                        .font(.system(size: 9)).foregroundColor(.gray.opacity(0.7))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(String(format: "%.2f", o.away))
                        .font(.system(size: 13, weight: .bold)).foregroundColor(.gray)
                    Text(lm.t("betting.awayWin"))
                        .font(.system(size: 9)).foregroundColor(.gray.opacity(0.7))
                }
            }
        }
        Text(lm.t("tipping.infoOnly"))
            .font(.system(size: 9)).foregroundColor(.gray.opacity(0.5))
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 2)
        .padding(12)
        .background(Color.black.opacity(0.25))
        .cornerRadius(12)
    }

    @ViewBuilder
    private func teamName(_ name: String) -> some View {
        Text(name)
            .font(.system(size: 18, weight: .bold)).foregroundColor(.white)
            .multilineTextAlignment(.center)
            .lineLimit(2).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func scoreField(_ tip: Binding<String>) -> some View {
        TextField("-", text: tip)
            .keyboardType(.numberPad)
            .multilineTextAlignment(.center)
            .font(.title.bold())
            .frame(width: 64, height: 50)
            .background(Color.oneKickBlack)
            .cornerRadius(12)
            .foregroundColor(.oneKickNeon)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(lm.t("action.done")) {
                        UIApplication.shared.sendAction(
                            #selector(UIResponder.resignFirstResponder),
                            to: nil, from: nil, for: nil
                        )
                    }
                    .foregroundColor(.oneKickNeon)
                    .fontWeight(.bold)
                }
            }
    }

    private func saveBet() {
        guard let home = Int(homeTip), let away = Int(awayTip) else {
            inputError = true
            HapticManager.instance.impact(style: .light)
            return
        }
        inputError = false

        // Spicken-Schutz: nach Anpfiff ist kein Tipp mehr erlaubt (Server-Regel lehnt es ohnehin ab).
        let kickoff = ISO8601DateFormatter().date(from: match.fixture.date) ?? Date()
        guard Date() < kickoff else {
            kickoffPassed = true
            HapticManager.instance.impact(style: .light)
            return
        }
        kickoffPassed = false
        saveError = false

        isSaving = true
        HapticManager.instance.impact(style: .medium)

        // Globaler Modus: Tipp nur in der Globalen Community speichern
        if let league = globalLeague {
            Task {
                do {
                    try await GlobalBetManager().saveGlobalBet(
                        league: league,
                        fixtureId: match.fixture.id,
                        homeGoals: home,
                        awayGoals: away,
                        kickoff: kickoff
                    )
                    isPresented = false
                    onSaved?()
                } catch {
                    AppLog.error("Globaler Tipp speichern fehlgeschlagen (\(league), Fixture \(match.fixture.id))", error)
                    isSaving = false
                    saveError = true
                    HapticManager.instance.notification(type: .error)
                }
            }
            return
        }

        let ids: [String] = (showsCrossCommunityBanner && !onlyThisCommunity)
            ? affectedCommunityIds
            : [communityId]

        Task {
            let failed = await betManager.saveBetToMultipleCommunities(
                fixtureId: match.fixture.id,
                communityIds: ids,
                homeGoals: home,
                awayGoals: away,
                kickoff: kickoff
            )
            guard failed.isEmpty else {
                isSaving = false
                saveError = true
                HapticManager.instance.notification(type: .error)
                return
            }
            isPresented = false
            onSaved?()
            for cid in ids {
                NotificationCenter.default.post(
                    name: .tipSaved,
                    object: nil,
                    userInfo: ["communityId": cid, "fixtureId": match.fixture.id]
                )
            }
            // Übergreifend in die Globale Community spiegeln, wenn die Liga dort aktiv ist.
            // Auch hier per Liga-ID: die globale Liste speichert ggf. „1. Bundesliga", nicht „Bundesliga".
            let globalManager = GlobalBetManager()
            if let leagueName = await globalManager.myGlobalLeagues()
                .first(where: { LeagueMapper.getID(for: $0) == match.league.id }) {
                do { try await globalManager.saveGlobalBet(
                    league: leagueName,
                    fixtureId: match.fixture.id,
                    homeGoals: home,
                    awayGoals: away,
                    kickoff: kickoff
                ) } catch {
                    AppLog.error("Spiegelung in Globale Community fehlgeschlagen (\(leagueName))", error)
                }
            }
        }
    }
}
