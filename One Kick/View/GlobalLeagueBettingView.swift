//
//  GlobalLeagueBettingView.swift
//  One Kick
//
//  Eigenständiges Spieltage-Tippen für die Globale Community – ohne reguläre Community.
//  Tipps gehen in den globalen Tipp-Speicher (GlobalBetManager); Score wird neu berechnet.
//

import SwiftUI
import Combine
import FirebaseAuth

struct GlobalLeagueBettingView: View {
    let leagueName: String
    @ObservedObject var globalVM: GlobalCommunityViewModel
    /// Wenn gesetzt: read-only Ansicht der Tipps dieses Mitglieds (Fremd-Ansicht aus der Rangliste).
    var viewingUserId: String? = nil
    var viewingName: String? = nil
    private var isViewingOther: Bool { viewingUserId != nil }
    /// Beim Ansehen des eigenen Eintrags greift der Spicken-Filter nicht.
    private var isSelf: Bool { viewingUserId == Auth.auth().currentUser?.uid }

    private let api = APIFootballService()
    private var leagueID: Int { LeagueMapper.getID(for: leagueName) }
    private var maxMatchday: Int { LeagueMapper.getMaxMatchday(for: leagueName) }
    private var isKO: Bool { maxMatchday == 0 }

    @State private var matches: [MatchData] = []
    @State private var myBets: [Int: (home: Int, away: Int)] = [:]
    @State private var currentMatchday = 1
    @State private var roundTemplate = ""        // "Regular Season - {n}"
    @State private var allRounds: [String] = []  // KO
    @State private var currentRoundIndex = 0
    @State private var currentRoundName = ""
    @State private var currentRoundLabel = ""
    @State private var isLoading = true
    @State private var showPopup = false
    @State private var selectedMatch: MatchData?
    @State private var selectedMatchForLiveInfo: MatchData?

    // Tickt, damit der „Ändern"/„Tippen"-Button am Anpfiff verschwindet, auch wenn die Ansicht offen bleibt.
    @Environment(\.scenePhase) private var scenePhase
    @State private var now = Date()
    private let clock = Timer.publish(every: 20, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Color.oneKickBlack.ignoresSafeArea()

            ScrollView {
                VStack(spacing: 12) {
                    navHeader

                    if isLoading {
                        ProgressView().tint(.oneKickNeon)
                            .frame(maxWidth: .infinity).padding(.vertical, 40)
                    } else if matches.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "sportscourt").font(.system(size: 40)).foregroundColor(.gray)
                            Text(LanguageManager.shared.t("leagueBet.noGames")).font(.headline).bold().foregroundColor(.white)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 40)
                    } else {
                        ForEach(matches, id: \.fixture.id) { match in
                            let started = !["NS", "TBD"].contains(match.fixture.status.short)
                            ApiMatchRow(
                                match: match,
                                onTapTip: isViewingOther ? nil : {
                                    selectedMatch = match
                                    showPopup = true
                                },
                                // Fremd-Ansicht: Tipp erst ab Anpfiff sichtbar (Spicken-Schutz);
                                // eigener Eintrag bleibt immer sichtbar.
                                myTip: (isViewingOther && !isSelf)
                                    ? (started ? myBets[match.fixture.id] : nil)
                                    : myBets[match.fixture.id],
                                onLiveInfo: { selectedMatchForLiveInfo = match },
                                now: now
                            )
                            .padding(.horizontal, 16)
                        }
                    }
                    Spacer(minLength: 40)
                }
                .padding(.top, 12)
            }

            if showPopup, let match = selectedMatch {
                BettingPopupView(
                    isPresented: $showPopup,
                    match: match,
                    communityId: "",
                    globalLeague: leagueName,
                    onSaved: {
                        Task {
                            myBets = await globalVM.loadGlobalBets(for: leagueName)
                            await globalVM.recomputeScore(for: leagueName)
                        }
                    }
                )
            }
        }
        .task { await loadCurrent() }
        .onReceive(clock) { now = $0 }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            now = Date()
            Task { await loadCurrent() }
        }
        .sheet(item: $selectedMatchForLiveInfo) { LiveMatchView(match: $0) }
        .navigationTitle(isViewingOther ? (viewingName ?? "Tipps") : leagueName)
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Navigation Header

    @ViewBuilder
    private var navHeader: some View {
        if isKO {
            HStack(spacing: 20) {
                Button(action: { Task { await loadRound(currentRoundIndex - 1) } }) {
                    CircleButton(icon: "chevron.left", enabled: currentRoundIndex > 0)
                }.disabled(currentRoundIndex <= 0 || isLoading)

                Text(currentRoundLabel)
                    .font(.headline).bold().foregroundColor(.white)
                    .multilineTextAlignment(.center).frame(minWidth: 140)

                Button(action: { Task { await loadRound(currentRoundIndex + 1) } }) {
                    CircleButton(icon: "chevron.right", enabled: currentRoundIndex < allRounds.count - 1)
                }.disabled(currentRoundIndex >= allRounds.count - 1 || isLoading)
            }
            .padding(.vertical, 10)
        } else {
            VStack(spacing: 8) {
                Text(LanguageManager.shared.t("league.matchdayHeader")).font(.system(size: 10, weight: .bold))
                    .foregroundColor(.oneKickNeon).tracking(1)
                HStack(spacing: 20) {
                    Button(action: { Task { await loadMatchday(currentMatchday - 1) } }) {
                        CircleButton(icon: "chevron.left", enabled: currentMatchday > 1)
                    }.disabled(currentMatchday <= 1 || isLoading)

                    Text("\(LanguageManager.shared.t("tipping.matchday")) \(currentMatchday)")
                        .font(.headline).bold().foregroundColor(.white)
                        .frame(width: 120)

                    Button(action: { Task { await loadMatchday(currentMatchday + 1) } }) {
                        CircleButton(icon: "chevron.right", enabled: currentMatchday < maxMatchday)
                    }.disabled(currentMatchday >= maxMatchday || isLoading)
                }
            }
            .padding(.vertical, 10)
        }
    }

    // MARK: - Laden

    private func loadCurrent() async {
        isLoading = true
        myBets = isViewingOther
            ? await globalVM.loadGlobalBets(for: leagueName, userId: viewingUserId!)
            : await globalVM.loadGlobalBets(for: leagueName)
        if isKO {
            allRounds = await api.fetchAllRounds(for: leagueID)
            let (round, _) = await api.determineDisplayRound(for: leagueID, maxMatchday: 999)
            currentRoundIndex = allRounds.firstIndex(of: round) ?? max(0, allRounds.count - 1)
            currentRoundName = allRounds[safe: currentRoundIndex] ?? round
            matches = ((try? await api.fetchMatches(for: leagueID, round: currentRoundName)) ?? [])
                .sortedLiveFirst()
            await refreshRoundLabel()
        } else {
            let r = await api.determineDisplayRoundWithMatches(for: leagueID, maxMatchday: maxMatchday)
            currentMatchday = r.matchday
            roundTemplate = r.round.replacingOccurrences(of: "\(r.matchday)", with: "{n}")
            matches = r.matches.sortedLiveFirst()
        }
        isLoading = false
    }

    private func loadMatchday(_ md: Int) async {
        let clamped = max(1, min(md, maxMatchday))
        currentMatchday = clamped
        isLoading = true
        let round = roundTemplate.replacingOccurrences(of: "{n}", with: "\(clamped)")
        matches = ((try? await api.fetchMatches(for: leagueID, round: round)) ?? [])
            .sortedLiveFirst()
        isLoading = false
    }

    private func loadRound(_ idx: Int) async {
        let clamped = max(0, min(idx, allRounds.count - 1))
        currentRoundIndex = clamped
        guard let round = allRounds[safe: clamped] else { return }
        currentRoundName = round
        isLoading = true
        matches = ((try? await api.fetchMatches(for: leagueID, round: round)) ?? [])
            .sortedLiveFirst()
        await refreshRoundLabel()
        isLoading = false
    }

    /// Setzt `currentRoundLabel`: normaler localizedRoundName, bei laufender UEFA/UWCL-Quali „Qualifikation – Runde N".
    private func refreshRoundLabel() async {
        currentRoundLabel = localizedRoundName(currentRoundName)
        if let ql = await api.qualifyingRoundLabel(leagueID: leagueID, currentRound: currentRoundName) {
            currentRoundLabel = ql
        }
    }
}
