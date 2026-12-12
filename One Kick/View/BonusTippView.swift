//
//  BonusTippView.swift
//  One Kick
//
//  Bonus-Tipp-Eingabe für alle Mitglieder.
//  Picker-Sheets → BonusTippSheets.swift
//

import SwiftUI
import Combine
import FirebaseAuth
import FirebaseFirestore

// MARK: - Sheet-Identifikator

struct BonusSheet: Identifiable {
    let id = UUID()
    let leagueName: String
    let category: String
    let isKO: Bool
}

// MARK: - ViewModel

@MainActor
class BonusTippViewModel: ObservableObject {
    @Published var answers:             [String: String]          = [:]
    @Published var standingsPerLeague:  [String: [StandingEntry]] = [:]
    @Published var lockedLeagues:       Set<String>               = []
    /// Wettbewerbe, deren Hauptrunden-Daten vorliegen (Status ≠ notYetAvailable) → dürfen erscheinen.
    @Published var availableLeagues:    Set<String>               = []
    @Published var isLoading  = true
    @Published var isSaving   = false
    @Published var saveSuccess = false
    /// Wird gesetzt, wenn ein Speichern für eine zwischenzeitlich gestartete Liga verworfen wurde.
    @Published var leagueStartedBlocked = false

    let community: CommunityModel
    private let api          = APIFootballService()
    private let bonusManager = BonusBetManager()
    private var lastLockCheck = Date.distantPast
    // Ligen, für die der Server bereits korrekte Antworten abgeleitet hat → Wettbewerb beendet → gesperrt
    // (server-autoritativ; unabhängig vom client-lokalen Sticky-Flag / Cold-Start; über Neuinstallation hinweg).
    private var serverAnswered: Set<String> = []

    /// Liga-Name aus einem Antwort-Key "Liga|Kategorie".
    private func league(of key: String) -> String { String(key.split(separator: "|").first ?? "") }

    init(community: CommunityModel) {
        self.community = community
    }

    func load() async {
        guard let uid = Auth.auth().currentUser?.uid,
              let cid = community.id else { isLoading = false; return }

        async let existingAnswers = bonusManager.loadBonusAnswers(communityId: cid, userId: uid)
        async let serverAns       = loadServerAnsweredLeagues(cid: cid)

        typealias LResult = (name: String, entries: [StandingEntry], status: BonusStatus)
        var standings: [String: [StandingEntry]] = [:]
        var locked = Set<String>()
        var available = Set<String>()

        // LeagueMapper-Aufrufe vorab auf dem Main-Actor ausführen (nicht in addTask-Closure)
        let leagueParams: [(name: String, lid: Int, max: Int)] = community.activeLeagues.map { name in
            (name: name, lid: LeagueMapper.getID(for: name), max: LeagueMapper.getMaxMatchday(for: name))
        }

        // Gedrosselt (4er-Sliding-Window) statt „alle parallel" → kein Rate-Limit-Sturm.
        // Pro Liga: Vereins-/Teamauswahl + Bonus-Status (notYetAvailable / open / closed).
        await withTaskGroup(of: LResult.self) { group in
            var it = leagueParams.makeIterator()
            for _ in 0..<min(4, leagueParams.count) {
                if let p = it.next() {
                    group.addTask {
                        async let entries = self.api.fetchLeagueTeams(for: p.lid)
                        async let status  = self.api.bonusStatusCached(leagueID: p.lid)
                        return (name: p.name, entries: await entries, status: await status)
                    }
                }
            }
            for await r in group {
                if !r.entries.isEmpty { standings[r.name] = r.entries }
                if r.status == .closed { locked.insert(r.name) }
                if r.status != .notYetAvailable { available.insert(r.name) }
                if let p = it.next() {
                    group.addTask {
                        async let entries = self.api.fetchLeagueTeams(for: p.lid)
                        async let status  = self.api.bonusStatusCached(leagueID: p.lid)
                        return (name: p.name, entries: await entries, status: await status)
                    }
                }
            }
        }

        // Server-autoritativ: Wettbewerbe mit abgeleiteten Antworten sind beendet → verfügbar + gesperrt.
        serverAnswered = await serverAns
        locked.formUnion(serverAnswered)
        available.formUnion(serverAnswered)

        answers            = await existingAnswers
        standingsPerLeague = standings
        lockedLeagues      = locked
        availableLeagues   = available
        lastLockCheck      = Date()
        isLoading          = false
    }

    /// Ligen mit vom Server bereits abgeleiteten (nicht-leeren) Bonus-Antworten → beendeter Wettbewerb.
    private func loadServerAnsweredLeagues(cid: String) async -> Set<String> {
        guard let snap = try? await Firestore.firestore()
            .collection("communities").document(cid)
            .collection("bonusCorrectAnswers").getDocuments() else { return [] }
        var out = Set<String>()
        for doc in snap.documents {
            if let ans = doc.data()["answers"] as? [String: Any], !ans.isEmpty {
                out.insert(doc.documentID)   // documentID = Liganame
            }
        }
        return out
    }

    /// Eine Liga ist gesperrt, sobald ihr erstes relevantes Spiel angepfiffen wurde
    /// (Spieltag > 1, ein Match der Runde gestartet, oder bei KO ein kürzliches Spiel begonnen).
    private func isLeagueLocked(name: String, lid: Int, max: Int) async -> Bool {
        // Gecacht + dedup-sicher (30min-Memo) → kein Rate-Limit-Sturm, stabile Sperren.
        await api.bonusLockedCached(leagueID: lid, maxMatchday: max)
    }

    /// Frische Sperren für die angegebenen Ligen berechnen (für die Save-Guard).
    func computeLockedLeagues(_ leagueNames: [String]) async -> Set<String> {
        let params: [(name: String, lid: Int, max: Int)] = leagueNames.map { name in
            (name: name, lid: LeagueMapper.getID(for: name), max: LeagueMapper.getMaxMatchday(for: name))
        }
        var locked = Set<String>()
        await withTaskGroup(of: (String, Bool).self) { group in
            var it = params.makeIterator()
            for _ in 0..<min(4, params.count) {
                if let p = it.next() {
                    group.addTask { (p.name, await self.isLeagueLocked(name: p.name, lid: p.lid, max: p.max)) }
                }
            }
            for await (name, isLocked) in group {
                if isLocked { locked.insert(name) }
                if let p = it.next() {
                    group.addTask { (p.name, await self.isLeagueLocked(name: p.name, lid: p.lid, max: p.max)) }
                }
            }
        }
        // Server-autoritative Sperre (beendete Wettbewerbe) auch im Save-Guard berücksichtigen.
        if let cid = community.id { serverAnswered = await loadServerAnsweredLeagues(cid: cid) }
        locked.formUnion(serverAnswered)
        return locked
    }

    /// Setzt einen Tipp und persistiert sofort (für die „Speichern"-Buttons in den Sub-Sheets).
    func setAndSave(_ key: String, _ value: String) {
        answers[key] = value
        save()
    }

    func save() {
        guard let uid = Auth.auth().currentUser?.uid,
              let cid = community.id else { return }
        isSaving = true
        leagueStartedBlocked = false
        Task {
            // Spicken-Schutz: Sperren frisch prüfen (gedrosselt, da setAndSave je Auswahl feuert),
            // damit zwischenzeitlich gestartete Ligen nicht mehr geschrieben werden.
            // „locked" hier = nicht offen (geschlossen ODER noch nicht verfügbar) → wird beim Schreiben
            // übersprungen. Nur für den Save-Guard; die Anzeige-Sets bleiben unverändert.
            var guardLocked = lockedLeagues
            if Date().timeIntervalSince(lastLockCheck) > 20 {
                guardLocked = await computeLockedLeagues(Array(community.activeLeagues))
                lastLockCheck = Date()
            }
            let locked = guardLocked

            // Nur nicht-leere Antworten nicht gesperrter Ligen schreiben. setData(merge:true) erhält
            // ausgelassene (gesperrte) Keys → kein Datenverlust, geänderte Werte gesperrter Ligen
            // werden NICHT persistiert.
            let filtered = answers.filter {
                !$0.value.trimmingCharacters(in: .whitespaces).isEmpty && !locked.contains(league(of: $0.key))
            }
            let blocked = answers.contains { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty && locked.contains(league(of: $0.key)) }

            do {
                try await bonusManager.saveBonusAnswers(
                    communityId:  cid,
                    targetUserId: uid,
                    answers:      filtered,
                    adminId:      uid
                )
                isSaving = false
                if blocked {
                    leagueStartedBlocked = true
                    HapticManager.instance.notification(type: .warning)
                } else {
                    saveSuccess = true
                    HapticManager.instance.notification(type: .success)
                    try? await Task.sleep(for: .seconds(1.5))
                    saveSuccess = false
                }
            } catch {
                isSaving = false
            }
        }
    }

    func searchPlayers(in leagueName: String, query: String) async -> [PlayerBasicInfo] {
        let lid = LeagueMapper.getID(for: leagueName)
        return await api.searchPlayers(in: lid, query: query)
    }

    func teams(for leagueName: String) -> [StandingEntry] {
        standingsPerLeague[leagueName] ?? []
    }

    func answeredCount(for leagueName: String, categories: [String]) -> Int {
        categories.filter { !(answers["\(leagueName)|\($0)"] ?? "").isEmpty }.count
    }
}

// MARK: - Main View

struct BonusTippView: View {
    let community: CommunityModel
    @StateObject private var vm: BonusTippViewModel
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var activeSheet: BonusSheet?
    @State private var showingWmGroups = false

    // koLeagueNames ist in BonusLeagueCard.swift (modul-weit) definiert

    private func activeCategorySet(for leagueName: String) -> Set<String> {
        community.activeBonusCats(for: leagueName)
    }

    init(community: CommunityModel) {
        self.community = community
        _vm = StateObject(wrappedValue: BonusTippViewModel(community: community))
    }

    private var editableLeagues: [String] {
        community.activeLeagues.sorted().filter { vm.availableLeagues.contains($0) && !vm.lockedLeagues.contains($0) }
    }

    /// Wettbewerbe, deren Hauptrunde noch keine Daten hat → erscheinen (noch) nicht, werden aber im
    /// Hinweis genannt, damit Nutzer wissen, dass sie später aufgehen.
    private var notAvailableLeagues: [String] {
        community.activeLeagues.sorted().filter { !vm.availableLeagues.contains($0) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.oneKickBlack.ignoresSafeArea()

                if vm.isLoading {
                    ProgressView().tint(.oneKickNeon)
                } else {
                    ScrollView {
                        VStack(spacing: 16) {
                            // Info-Hinweis: wann Bonus-Tipps öffnen/schließen.
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "info.circle")
                                    .font(.system(size: 13)).foregroundColor(.oneKickNeon)
                                Text(LanguageManager.shared.t("bonusTipp.windowInfo"))
                                    .font(.caption).foregroundColor(.gray)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .background(Color.oneKickDarkGray.opacity(0.6))
                            .cornerRadius(12)

                            if !vm.lockedLeagues.isEmpty {
                                HStack(spacing: 10) {
                                    Image(systemName: "lock.fill")
                                        .font(.system(size: 12)).foregroundColor(.gray)
                                    Text(String(format: LanguageManager.shared.t("bonusTipp.lockedCount"), vm.lockedLeagues.count))
                                        .font(.caption).foregroundColor(.gray)
                                    Spacer()
                                }
                                .padding(12)
                                .background(Color.oneKickDarkGray.opacity(0.6))
                                .cornerRadius(12)
                            }

                            if !notAvailableLeagues.isEmpty {
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: "clock")
                                        .font(.system(size: 12)).foregroundColor(.gray)
                                    Text(String(format: LanguageManager.shared.t("bonusTipp.notAvailable"),
                                                notAvailableLeagues.joined(separator: ", ")))
                                        .font(.caption).foregroundColor(.gray)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                }
                                .padding(12)
                                .background(Color.oneKickDarkGray.opacity(0.6))
                                .cornerRadius(12)
                            }

                            if editableLeagues.isEmpty {
                                VStack(spacing: 12) {
                                    Image(systemName: "lock.circle.fill")
                                        .font(.system(size: 44)).foregroundColor(.gray)
                                    Text(LanguageManager.shared.t("bonusTipp.locked"))
                                        .font(.subheadline).foregroundColor(.white)
                                    Text(LanguageManager.shared.t("bonusTipp.lockedDesc"))
                                        .font(.caption).foregroundColor(.gray)
                                        .multilineTextAlignment(.center)
                                        .padding(.horizontal, 32)
                                }
                                .padding(.top, 24)
                            }

                            ForEach(editableLeagues, id: \.self) { leagueName in
                                let isKO = koLeagueNames.contains(leagueName)
                                let cats = categories(for: leagueName, isKO: isKO)
                                if !cats.isEmpty {
                                    BonusTippLeagueSection(
                                        leagueName: leagueName,
                                        categories:  cats,
                                        isKO:        isKO,
                                        answers:     vm.answers,
                                        wmGroupsAnsweredCount: (leagueName == "Weltmeisterschaft" && showWmGroups) ? wmGroupsAnsweredCount : nil,
                                        onTap: { category in
                                            activeSheet = BonusSheet(
                                                leagueName: leagueName,
                                                category:   category,
                                                isKO:       isKO
                                            )
                                        },
                                        onTapWmGroups: (leagueName == "Weltmeisterschaft" && showWmGroups) ? { showingWmGroups = true } : nil
                                    )
                                }
                            }
                            Spacer(minLength: 60)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 16)
                    }
                }
            }
            .navigationTitle(LanguageManager.shared.t("bonusTipp.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(LanguageManager.shared.t("action.close")) { dismiss() }.foregroundColor(.white)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: vm.save) {
                        if vm.isSaving {
                            ProgressView().tint(.oneKickNeon).scaleEffect(0.8)
                        } else {
                            Text(vm.saveSuccess ? "✓ Gespeichert" : "Speichern")
                                .font(.headline)
                                .foregroundColor(vm.saveSuccess ? .green : .oneKickNeon)
                        }
                    }
                    .disabled(vm.isSaving)
                }
            }
            .sheet(item: $activeSheet) { sheet in
                sheetView(for: sheet)
            }
            .sheet(isPresented: $showingWmGroups) {
                WmGroupsSheet(leagueName: "Weltmeisterschaft", answers: $vm.answers, onSaved: { vm.save() })
            }
        }
        .task { await vm.load() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await vm.load() } }
        }
        .alert(LanguageManager.shared.t("bonusTipp.leagueStarted"), isPresented: $vm.leagueStartedBlocked) {
            Button("OK", role: .cancel) { }
        }
    }

    private func categories(for leagueName: String, isKO: Bool) -> [String] {
        let all = bonusCategoriesForLeague(leagueName, activeCategorySet: activeCategorySet(for: leagueName))
        // WM-Gruppen werden als "Gruppen Platzierungen" gebündelt — nicht einzeln anzeigen
        return leagueName == "Weltmeisterschaft"
            ? all.filter { !$0.hasPrefix("WM Gruppe ") }
            : all
    }

    private var wmGroupsAnsweredCount: Int {
        wmGroupNames.filter { groupName in
            !(vm.answers["Weltmeisterschaft|WM \(groupName)"] ?? "").isEmpty
        }.count
    }

    // Gruppenphase-Zeile nur zeigen, wenn der Admin die Gruppen-Kategorie aktiviert hat.
    private var showWmGroups: Bool {
        bonusCategoriesForLeague("Weltmeisterschaft",
                                 activeCategorySet: activeCategorySet(for: "Weltmeisterschaft"))
            .contains { $0.hasPrefix("WM Gruppe ") }
    }

    @ViewBuilder
    private func sheetView(for sheet: BonusSheet) -> some View {
        let key   = "\(sheet.leagueName)|\(sheet.category)"
        let teams = vm.teams(for: sheet.leagueName)

        // WM-Gruppen separat prüfen, da TableRankingSheet<String> vs. <StandingEntry> kollidiert
        if sheet.category.hasPrefix("WM Gruppe ") {
            let groupKey = String(sheet.category.dropFirst(3)) // "WM Gruppe A" → "Gruppe A"
            TableRankingSheet(
                leagueName:    sheet.leagueName,
                teamNames:     wmGroups[groupKey] ?? [],
                currentAnswer: vm.answers[key] ?? "",
                onSave:        { vm.setAndSave(key, $0.joined(separator: ",")) }
            )
        } else {
            switch sheet.category {
            case "Sieger tippen":
                LeagueTeamsLoader(leagueName: sheet.leagueName, initialTeams: teams) { t in
                    FinalistPickerSheet(
                        leagueName:    sheet.leagueName,
                        category:      sheet.category,
                        count:         1,
                        teams:         t,
                        currentAnswer: vm.answers[key] ?? "",
                        onSave:        { vm.setAndSave(key, $0.joined(separator: ",")) }
                    )
                }
            case "Torschützenkönig", "Meiste Vorlagen":
                if nationalTeamLeagueNames.contains(sheet.leagueName) {
                    // Nationalmannschaften (WM/EM …): feste Kaderliste (wmAllPlayerNames).
                    PlayerSearchSheet(
                        leagueName:           sheet.leagueName,
                        category:             sheet.category,
                        currentAnswer:        vm.answers[key] ?? "",
                        onSelect:             { vm.setAndSave(key, $0) },
                        searchPlayers:        { await vm.searchPlayers(in: sheet.leagueName, query: $0) },
                        isNationalTeamLeague: true
                    )
                } else {
                    // Klub-Wettbewerbe (Liga/Pokal/CL/EL/Conference): erst Team, dann Spieler aus dem Kader.
                    LeagueTeamsLoader(leagueName: sheet.leagueName, initialTeams: teams) { t in
                        PlayerByTeamPickerSheet(
                            leagueName:    sheet.leagueName,
                            category:      sheet.category,
                            teams:         t,
                            currentAnswer: vm.answers[key] ?? "",
                            onSelect:      { vm.setAndSave(key, $0) }
                        )
                    }
                }
            case leaguePhaseTop8Category:
                LeagueTeamsLoader(leagueName: sheet.leagueName, initialTeams: teams) { t in
                    FinalistPickerSheet(
                        leagueName:    sheet.leagueName,
                        category:      sheet.category,
                        count:         8,
                        teams:         t,
                        currentAnswer: vm.answers[key] ?? "",
                        onSave:        { vm.setAndSave(key, $0.joined(separator: ",")) }
                    )
                }
            case "Endtabelle", leaguePhaseTableCategory:
                LeagueTeamsLoader(leagueName: sheet.leagueName, initialTeams: teams) { t in
                    TableRankingSheet(
                        leagueName:    sheet.leagueName,
                        teams:         t,
                        currentAnswer: vm.answers[key] ?? "",
                        onSave:        { vm.setAndSave(key, $0.joined(separator: ",")) }
                    )
                }
            case "Finalisten tippen":
                LeagueTeamsLoader(leagueName: sheet.leagueName, initialTeams: teams) { t in
                    FinalistPickerSheet(
                        leagueName:    sheet.leagueName,
                        category:      sheet.category,
                        count:         2,
                        teams:         t,
                        currentAnswer: vm.answers[key] ?? "",
                        onSave:        { vm.setAndSave(key, $0.joined(separator: ",")) }
                    )
                }
            case "Halbfinalisten tippen":
                LeagueTeamsLoader(leagueName: sheet.leagueName, initialTeams: teams) { t in
                    FinalistPickerSheet(
                        leagueName:    sheet.leagueName,
                        category:      sheet.category,
                        count:         4,
                        teams:         t,
                        currentAnswer: vm.answers[key] ?? "",
                        onSave:        { vm.setAndSave(key, $0.joined(separator: ",")) }
                    )
                }
            default:
                LeagueTeamsLoader(leagueName: sheet.leagueName, initialTeams: teams) { t in
                    TeamPickerSheet(
                        leagueName:    sheet.leagueName,
                        category:      sheet.category,
                        teams:         t,
                        currentAnswer: vm.answers[key] ?? "",
                        onSelect:      { vm.setAndSave(key, $0) }
                    )
                }
            }
        }
    }
}

// MARK: - Liga-Abschnitt

struct BonusTippLeagueSection: View {
    let leagueName: String
    let categories: [String]
    let isKO:       Bool
    let answers:    [String: String]
    var wmGroupsAnsweredCount: Int? = nil   // nil = keine WM-Gruppen-Sektion zeigen
    let onTap:      (String) -> Void
    var onTapWmGroups: (() -> Void)? = nil

    @State private var isExpanded = true

    private var answeredCount: Int {
        var count = categories.filter { !(answers["\(leagueName)|\($0)"] ?? "").isEmpty }.count
        if let wm = wmGroupsAnsweredCount { count += wm }
        return count
    }

    private var totalCount: Int {
        categories.count + (wmGroupsAnsweredCount != nil ? wmGroupNames.count : 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: {
                withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
            }) {
                HStack(spacing: 12) {
                    Image(systemName: isKO ? "trophy.circle.fill" : "soccerball")
                        .font(.system(size: 18))
                        .foregroundColor(isKO ? .yellow : .oneKickNeon)

                    Text(leagueName)
                        .font(.headline).bold().foregroundColor(.white)
                        .lineLimit(1)

                    Spacer()

                    Text("\(answeredCount)/\(totalCount)")
                        .font(.caption.bold())
                        .foregroundColor(answeredCount == totalCount ? .oneKickNeon : .gray)

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.bold()).foregroundColor(.gray)
                }
                .padding(16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider().background(Color.white.opacity(0.08)).padding(.horizontal, 16)

                VStack(spacing: 0) {
                    ForEach(Array(categories.enumerated()), id: \.offset) { idx, category in
                        let key    = "\(leagueName)|\(category)"
                        let answer = answers[key] ?? ""

                        Button(action: { onTap(category) }) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(localizedBonusCategory(category))
                                        .font(.subheadline).foregroundColor(.white)
                                    if answer.isEmpty {
                                        Text(LanguageManager.shared.t("bonusTipp.notTipped"))
                                            .font(.caption).foregroundColor(.gray.opacity(0.6))
                                    } else {
                                        let displayAnswer = answer.components(separatedBy: ",")
                                            .map { localizedTeamName($0.trimmingCharacters(in: .whitespaces)) }
                                            .joined(separator: ", ")
                                        Text(displayAnswer)
                                            .font(.caption).foregroundColor(.oneKickNeon)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.gray.opacity(0.5))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if idx < categories.count - 1 {
                            Divider().background(Color.white.opacity(0.06)).padding(.leading, 16)
                        }
                    }

                    // WM-Gruppen-Platzierungen als gebündelte Zeile (öffnet WmGroupsSheet)
                    if let wmCount = wmGroupsAnsweredCount, let onWm = onTapWmGroups {
                        if !categories.isEmpty {
                            Divider().background(Color.white.opacity(0.06)).padding(.leading, 16)
                        }
                        Button(action: onWm) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(LanguageManager.shared.t("bonusTipp.groupPlacements"))
                                        .font(.subheadline).foregroundColor(.white)
                                    Text(wmCount == wmGroupNames.count
                                         ? "Alle Gruppen getippt"
                                         : "\(wmCount)/\(wmGroupNames.count) Gruppen getippt")
                                        .font(.caption)
                                        .foregroundColor(wmCount == 0 ? .gray.opacity(0.6) : .oneKickNeon)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.gray.opacity(0.5))
                            }
                            .padding(.horizontal, 16).padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 8)
            }
        }
        .background(Color.oneKickDarkGray)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.06), lineWidth: 1))
    }
}
