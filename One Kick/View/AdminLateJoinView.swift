//
//  AdminLateJoinView.swift
//  One Kick
//
//  Admin-Werkzeuge für Mitglieder, die nach Saisonstart beitreten:
//  - Ausgleich: Mitglied bekommt Punkte für verpasste Spiele (Vorschlag = Schnitt der anderen).
//  - Wertung neu starten: Tipps auf Spiele vor einem Datum zählen für niemanden mehr.
//

import SwiftUI

struct AdminLateJoinView: View {
    let community: CommunityModel

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var communityManager: CommunityManager

    @State private var members: [(userId: String, displayName: String)] = []
    @State private var editingMember: LateJoinMember? = nil
    @State private var scoringStartEnabled: Bool
    @State private var scoringStartDate: Date
    @State private var showScoringConfirm = false
    @State private var isSavingScoring = false
    @State private var errorText: String? = nil
    @State private var resetSetting: ScoringResetSetting
    @State private var showMergeConfirm = false

    private var liveCommunity: CommunityModel {
        communityManager.communities.first(where: { $0.id == community.id }) ?? community
    }

    init(community: CommunityModel) {
        self.community = community
        _scoringStartEnabled = State(initialValue: community.scoringStartAt != nil)
        _scoringStartDate = State(initialValue: community.scoringStartAt ?? Date())
        _resetSetting = State(initialValue: ScoringResetSetting(community))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.oneKickBlack.ignoresSafeArea()
                List {
                    adjustmentSection
                    scoringStartSection
                    autoResetSection
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle(LanguageManager.shared.t("latejoin.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(LanguageManager.shared.t("action.done")) { dismiss() }
                        .font(.headline).foregroundColor(.oneKickNeon)
                }
            }
            .task {
                members = await BonusBetManager().loadMembers(memberIds: community.memberIds)
            }
            .sheet(item: $editingMember) { member in
                LateJoinAdjustmentSheet(community: liveCommunity, member: member)
                    .environmentObject(communityManager)
            }
            // Alert statt confirmationDialog: der Dialog erschien unter iOS 26 als Sprechblase über der Liste.
            .alert(LanguageManager.shared.t("latejoin.scoringConfirmTitle"), isPresented: $showScoringConfirm) {
                Button(LanguageManager.shared.t("action.cancel"), role: .cancel) {}
                Button(LanguageManager.shared.t("latejoin.scoringApply"), role: .destructive) {
                    Task { await saveScoringStart(scoringStartDate) }
                }
            } message: {
                Text(String(format: LanguageManager.shared.t("latejoin.scoringConfirmMsg"),
                            scoringStartDate.formatted(date: .long, time: .omitted))
                     + "\n\n" + LanguageManager.shared.t("reset.archiveNote"))
            }
            .alert(LanguageManager.shared.t("reset.mergeTitle"), isPresented: $showMergeConfirm) {
                Button(LanguageManager.shared.t("action.cancel"), role: .cancel) {}
                Button(LanguageManager.shared.t("reset.merge")) {
                    Task {
                        do {
                            try await communityManager.mergeLastPeriod(for: liveCommunity)
                        } catch { errorText = error.localizedDescription }
                    }
                }
            } message: {
                Text(LanguageManager.shared.t("reset.mergeMsg"))
            }
            .onChange(of: liveCommunity.scoringStartAt) { _, new in
                scoringStartEnabled = new != nil
                if let new { scoringStartDate = new }
            }
        }
    }

    // MARK: Ausgleich

    private var adjustmentSection: some View {
        Section {
            if members.isEmpty {
                ProgressView().tint(.oneKickNeon)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.oneKickDarkGray)
            }
            ForEach(members, id: \.userId) { member in
                Button(action: {
                    HapticManager.instance.impact(style: .light)
                    editingMember = LateJoinMember(userId: member.userId, displayName: member.displayName)
                }) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(member.displayName).font(.headline).foregroundColor(.white)
                            if let joined = liveCommunity.memberJoinedAt?[member.userId] {
                                Text(String(format: LanguageManager.shared.t("latejoin.joinedOn"),
                                            joined.formatted(date: .abbreviated, time: .omitted)))
                                    .font(.caption).foregroundColor(.gray)
                            }
                        }
                        Spacer()
                        if let adj = liveCommunity.pointAdjustments?[member.userId], adj != 0 {
                            Text("+\(adj) \(LanguageManager.shared.t("general.pts"))")
                                .font(.subheadline).bold().foregroundColor(.oneKickNeon)
                        }
                        Image(systemName: "chevron.right").foregroundColor(.gray)
                    }
                    .contentShape(Rectangle())
                }
                .listRowBackground(Color.oneKickDarkGray)
            }
        } header: {
            Text(LanguageManager.shared.t("latejoin.adjustmentTitle"))
                .font(.caption).bold().foregroundColor(.gray)
        } footer: {
            Text(LanguageManager.shared.t("latejoin.adjustmentDesc"))
                .font(.caption).foregroundColor(.gray)
        }
    }

    // MARK: Wertung neu starten

    private var scoringStartSection: some View {
        Section {
            Toggle(isOn: $scoringStartEnabled) {
                Text(LanguageManager.shared.t("latejoin.scoringToggle"))
                    .font(.headline).foregroundColor(.white)
            }
            .tint(.oneKickNeon)
            .listRowBackground(Color.oneKickDarkGray)
            .onChange(of: scoringStartEnabled) { _, enabled in
                // Ausschalten = Wertung wieder ab Saisonbeginn → sofort speichern.
                if !enabled && liveCommunity.scoringStartAt != nil {
                    Task { await saveScoringStart(nil) }
                }
            }

            if scoringStartEnabled {
                DatePicker(LanguageManager.shared.t("latejoin.scoringFrom"),
                           selection: $scoringStartDate,
                           in: ...Date(),
                           displayedComponents: .date)
                    .foregroundColor(.white)
                    .tint(.oneKickNeon)
                    .listRowBackground(Color.oneKickDarkGray)

                Button(action: {
                    HapticManager.instance.impact(style: .medium)
                    showScoringConfirm = true
                }) {
                    HStack {
                        Text(LanguageManager.shared.t("latejoin.scoringApply"))
                            .font(.headline).foregroundColor(.oneKickNeon)
                        Spacer()
                        if isSavingScoring { ProgressView().tint(.oneKickNeon) }
                    }
                }
                .disabled(isSavingScoring || isUnchanged)
                .listRowBackground(Color.oneKickDarkGray)
            }

            if let start = liveCommunity.scoringStartAt {
                Text(String(format: LanguageManager.shared.t("latejoin.scoringActive"),
                            start.formatted(date: .long, time: .omitted)))
                    .font(.caption).foregroundColor(.orange)
                    .listRowBackground(Color.oneKickDarkGray)
            }
            if let errorText {
                Text(errorText).font(.caption).foregroundColor(.red)
                    .listRowBackground(Color.oneKickDarkGray)
            }
        } header: {
            Text(LanguageManager.shared.t("latejoin.scoringTitle"))
                .font(.caption).bold().foregroundColor(.gray)
        } footer: {
            Text(LanguageManager.shared.t("latejoin.scoringDesc"))
                .font(.caption).foregroundColor(.gray)
        }
    }

    // MARK: Automatischer Neustart / Zusammenführen

    private var autoResetSection: some View {
        Section {
            ScoringResetPicker(setting: $resetSetting)
                .listRowBackground(Color.oneKickDarkGray)
                .onChange(of: resetSetting) { _, new in
                    Task {
                        do { try await communityManager.setResetSetting(for: liveCommunity, new) }
                        catch { errorText = error.localizedDescription }
                    }
                }

            if liveCommunity.scoringStartAt != nil {
                Button(action: {
                    HapticManager.instance.impact(style: .medium)
                    showMergeConfirm = true
                }) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(LanguageManager.shared.t("reset.merge"))
                            .font(.headline).foregroundColor(.oneKickNeon)
                        Text(LanguageManager.shared.t("reset.mergeDesc"))
                            .font(.caption).foregroundColor(.gray)
                    }
                }
                .listRowBackground(Color.oneKickDarkGray)
            }
        } header: {
            Text(LanguageManager.shared.t("reset.title"))
                .font(.caption).bold().foregroundColor(.gray)
        }
    }

    private var isUnchanged: Bool {
        guard let current = liveCommunity.scoringStartAt else { return false }
        return Calendar.current.isDate(current, inSameDayAs: scoringStartDate)
    }

    private func saveScoringStart(_ date: Date?) async {
        isSavingScoring = true
        defer { isSavingScoring = false }
        do {
            // Wertung ab Tagesbeginn: alle Spiele des gewählten Tages zählen.
            let start = date.map { Calendar.current.startOfDay(for: $0) }
            try await communityManager.setScoringStart(for: liveCommunity, date: start)
            errorText = nil
        } catch {
            errorText = error.localizedDescription
        }
    }
}

struct LateJoinMember: Identifiable {
    let userId: String
    let displayName: String
    var id: String { userId }
}

// MARK: - Ausgleich für ein Mitglied

struct LateJoinAdjustmentSheet: View {
    let community: CommunityModel
    let member: LateJoinMember

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var communityManager: CommunityManager

    @State private var joinedAt: Date
    @State private var points: Int
    @State private var suggestion: Int? = nil
    @State private var missedMatches = 0
    @State private var isCalculating = false
    @State private var isSaving = false
    @State private var errorText: String? = nil

    init(community: CommunityModel, member: LateJoinMember) {
        self.community = community
        self.member = member
        _joinedAt = State(initialValue: community.memberJoinedAt?[member.userId] ?? Date())
        _points = State(initialValue: community.pointAdjustments?[member.userId] ?? 0)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.oneKickBlack.ignoresSafeArea()
                List {
                    Section {
                        DatePicker(LanguageManager.shared.t("latejoin.joinedSince"),
                                   selection: $joinedAt, in: ...Date(), displayedComponents: .date)
                            .foregroundColor(.white).tint(.oneKickNeon)
                            .listRowBackground(Color.oneKickDarkGray)

                        Button(action: { Task { await calculateSuggestion() } }) {
                            HStack {
                                Text(LanguageManager.shared.t("latejoin.calculate"))
                                    .font(.headline).foregroundColor(.oneKickNeon)
                                Spacer()
                                if isCalculating { ProgressView().tint(.oneKickNeon) }
                            }
                        }
                        .disabled(isCalculating)
                        .listRowBackground(Color.oneKickDarkGray)

                        if let suggestion {
                            Text(String(format: LanguageManager.shared.t("latejoin.suggestion"),
                                        suggestion, missedMatches))
                                .font(.caption).foregroundColor(.gray)
                                .listRowBackground(Color.oneKickDarkGray)
                        }
                    } footer: {
                        Text(LanguageManager.shared.t("latejoin.calculateDesc"))
                            .font(.caption).foregroundColor(.gray)
                    }

                    Section {
                        Stepper(value: $points, in: 0...999) {
                            HStack {
                                Text(LanguageManager.shared.t("latejoin.adjustment"))
                                    .foregroundColor(.white)
                                Spacer()
                                Text("+\(points) \(LanguageManager.shared.t("general.pts"))")
                                    .font(.headline).foregroundColor(.oneKickNeon)
                            }
                        }
                        .listRowBackground(Color.oneKickDarkGray)

                        if let errorText {
                            Text(errorText).font(.caption).foregroundColor(.red)
                                .listRowBackground(Color.oneKickDarkGray)
                        }
                    } footer: {
                        Text(LanguageManager.shared.t("latejoin.zeroRemoves"))
                            .font(.caption).foregroundColor(.gray)
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle(member.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(LanguageManager.shared.t("action.cancel")) { dismiss() }
                        .foregroundColor(.white)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(LanguageManager.shared.t("action.save")) { Task { await save() } }
                        .font(.headline).foregroundColor(.oneKickNeon)
                        .disabled(isSaving)
                }
            }
        }
    }

    /// Schnitt der Punkte aller ANDEREN Mitglieder auf beendete Spiele mit Anpfiff vor dem
    /// Beitrittsdatum (ab Saisonstart bzw. „Wertung ab"). Mitglieder ohne Tipp zählen mit 0.
    private func calculateSuggestion() async {
        guard let cid = community.id else { return }
        isCalculating = true
        defer { isCalculating = false }

        let seasonStart = Calendar.current.date(
            from: DateComponents(year: APIConfig.currentSeason, month: 6, day: 1)) ?? .distantPast
        let cutoff = Calendar.current.startOfDay(for: joinedAt)
        let others = community.memberIds.filter { $0 != member.userId }
        guard !others.isEmpty else { suggestion = 0; return }

        let bets = await BetManager().loadAllCommunityBets(communityId: cid).filter { bet in
            guard let kickoff = bet.kickoff, bet.userId != member.userId else { return false }
            return kickoff >= seasonStart && kickoff < cutoff && community.countsForScoring(kickoff: kickoff)
        }
        let fixtureIds = Array(Set(bets.map(\.fixtureId)))
        let finished: Set<String> = ["FT", "AET", "PEN", "AWD", "WO"]
        var results: [Int: (home: Int, away: Int)] = [:]
        for m in await APIFootballService().fetchFixturesByIds(fixtureIds)
        where finished.contains(m.fixture.status.short) {
            if let h = m.goals.home, let a = m.goals.away { results[m.fixture.id] = (h, a) }
        }

        var total = 0
        for bet in bets where others.contains(bet.userId) {
            guard let r = results[bet.fixtureId] else { continue }
            total += Self.points(tip: (bet.homeGoals, bet.awayGoals), result: r)
        }
        missedMatches = results.count
        let avg = Int((Double(total) / Double(others.count)).rounded())
        suggestion = avg
        points = avg
    }

    /// Standard-Punkte (wie Server-Wertung): 1 Heim + 1 Auswärts + 2 Tordifferenz + 3 Tendenz.
    private static func points(tip: (home: Int, away: Int), result: (home: Int, away: Int)) -> Int {
        var p = 0
        if tip.home == result.home { p += 1 }
        if tip.away == result.away { p += 1 }
        let td = tip.home - tip.away, rd = result.home - result.away
        if td == rd { p += 2 }
        if td.signum() == rd.signum() { p += 3 }
        return p
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            try await communityManager.setPointAdjustment(for: community, userId: member.userId, points: points)
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
