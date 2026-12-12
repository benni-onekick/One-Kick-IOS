//
//  AdminBonusFillView.swift
//  One Kick
//
//  Admin kann für Mitglieder, die später beigetreten sind, Bonus-Tipps nachtragen.
//  Pfad: communities/{communityId}/bonusBets/{userId}
//  Felder: { userId, answers: {"Liga|Kategorie": "Antwort"}, updatedAt, updatedBy }
//

import SwiftUI
import FirebaseFirestore
import FirebaseAuth

// MARK: - BonusBetManager

class BonusBetManager {
    private let db = Firestore.firestore()

    func saveBonusAnswers(
        communityId: String,
        targetUserId: String,
        answers: [String: String],
        adminId: String
    ) async throws {
        try await db.collection("communities")
            .document(communityId)
            .collection("bonusBets")
            .document(targetUserId)
            .setData([
                "userId":    targetUserId,
                "answers":   answers,
                "updatedAt": Timestamp(),
                "updatedBy": adminId
            ], merge: true)
    }

    func loadBonusAnswers(communityId: String, userId: String) async -> [String: String] {
        guard let doc = try? await db.collection("communities")
            .document(communityId)
            .collection("bonusBets")
            .document(userId)
            .getDocument()
        else { return [:] }
        return (doc.data()?["answers"] as? [String: String]) ?? [:]
    }

    /// Gibt alle Mitglieder zurück (userId + Anzeigename), alphabetisch sortiert.
    /// Quelle ist `communities/{cid}.memberIds` — NICHT die Bets: die sind serverseitig
    /// spicken-gefiltert (fremde Tipps erst ab Anpfiff), und Mitglieder ohne Tipp würden fehlen.
    func loadMembers(memberIds: [String]) async -> [(userId: String, displayName: String)] {
        let names = await betManager.memberNames(memberIds: memberIds)
        return memberIds
            .map { (userId: $0, displayName: names[$0] ?? String($0.prefix(8))) }
            .sorted { $0.displayName.localizedCompare($1.displayName) == .orderedAscending }
    }

    private let betManager = BetManager()
}

// MARK: - AdminBonusFillView

struct AdminBonusFillView: View {
    let community: CommunityModel
    @Environment(\.dismiss) var dismiss

    @State private var members: [(userId: String, displayName: String)] = []
    @State private var isLoading = true
    /// 0 = erst Mitglied wählen, 1 = erst Wettbewerb wählen.
    @State private var mode = 0

    private let bonusManager = BonusBetManager()

    private var activeLeagues: [String] {
        community.activeLeagues.filter { LeagueMapper.getID(for: $0) != 9999 }
            .sorted { LeagueMapper.sortOrder(for: $0) < LeagueMapper.sortOrder(for: $1) }
    }
    private var activeCategorySet: Set<String> {
        // Admin-View: globaler Fallback (alle Kategorien sichtbar)
        community.globalBonusCats
    }
    private func activeCategorySetForLeague(_ leagueName: String) -> Set<String> {
        community.activeBonusCats(for: leagueName)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.oneKickBlack.ignoresSafeArea()

                if isLoading {
                    ProgressView().tint(.oneKickNeon)
                } else if members.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "person.slash")
                            .font(.system(size: 40)).foregroundColor(.gray)
                        Text(LanguageManager.shared.t("adminBonus.noMembers"))
                            .font(.subheadline).foregroundColor(.gray)
                            .multilineTextAlignment(.center).padding(.horizontal)
                    }
                } else {
                    List {
                        Picker("", selection: $mode) {
                            Text(LanguageManager.shared.t("adminBonus.byMember")).tag(0)
                            Text(LanguageManager.shared.t("adminBonus.byCompetition")).tag(1)
                        }
                        .pickerStyle(.segmented)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())

                        if mode == 0 {
                            Section(header: Text(LanguageManager.shared.t("adminBonus.selectMember"))
                                .foregroundColor(.gray).font(.caption).bold()) {
                                ForEach(members, id: \.userId) { member in
                                    memberLink(member, leagues: activeLeagues,
                                               subtitle: LanguageManager.shared.t("adminBonus.fillTitle"))
                                }
                            }
                        } else {
                            ForEach(activeLeagues, id: \.self) { league in
                                Section(header: Text(league).foregroundColor(.gray).font(.caption).bold()) {
                                    let cats = bonusCategoriesForLeague(league,
                                                                        activeCategorySet: community.activeBonusCats(for: league))
                                        .filter { !$0.hasPrefix("WM Gruppe") }
                                    if cats.isEmpty {
                                        Text(LanguageManager.shared.t("bonusCard.noCategories"))
                                            .font(.caption).foregroundColor(.gray)
                                            .listRowBackground(Color.oneKickDarkGray)
                                    } else {
                                        ForEach(members, id: \.userId) { member in
                                            memberLink(member, leagues: [league],
                                                       subtitle: cats.map { localizedBonusCategory($0) }.joined(separator: ", "))
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .navigationTitle(LanguageManager.shared.t("adminBonus.navTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(LanguageManager.shared.t("action.close")) { dismiss() }.foregroundColor(.white)
                }
            }
        }
        .task { await loadMembers() }
    }

    private func memberLink(_ member: (userId: String, displayName: String),
                            leagues: [String], subtitle: String) -> some View {
        NavigationLink(destination: MemberBonusEditView(
            community:         community,
            memberId:          member.userId,
            memberDisplayName: member.displayName,
            activeLeagues:     leagues,
            activeCategorySet: activeCategorySet
        )) {
            VStack(alignment: .leading, spacing: 3) {
                Text(member.displayName)
                    .font(.subheadline).foregroundColor(.white)
                Text(subtitle)
                    .font(.caption).foregroundColor(.oneKickNeon).lineLimit(1)
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(Color.oneKickDarkGray)
    }

    private func loadMembers() async {
        members    = await bonusManager.loadMembers(memberIds: community.memberIds)
        isLoading  = false
    }
}

// MARK: - MemberBonusEditView

struct MemberBonusEditView: View {
    let community: CommunityModel
    let memberId: String
    let memberDisplayName: String
    let activeLeagues: [String]
    let activeCategorySet: Set<String>

    // Bestehende Antworten (read-only Referenz) + editierbare Slots je "Liga|Kategorie".
    @State private var originalAnswers: [String: String] = [:]
    @State private var slots:           [String: [String]] = [:]
    @State private var isLoading    = true
    @State private var isSaving     = false
    @State private var saveSuccess  = false
    @State private var pickerSheet:  BonusSheet?

    // Datenquelle für die Auswahl-Picker (Teams/Spieler), wie beim normalen Bonustippen.
    @StateObject private var dataVM: BonusTippViewModel

    private let bonusManager = BonusBetManager()

    init(community: CommunityModel, memberId: String, memberDisplayName: String,
         activeLeagues: [String], activeCategorySet: Set<String>) {
        self.community         = community
        self.memberId          = memberId
        self.memberDisplayName = memberDisplayName
        self.activeLeagues     = activeLeagues
        self.activeCategorySet = activeCategorySet
        _dataVM = StateObject(wrappedValue: BonusTippViewModel(community: community))
    }

    /// Anzahl der erwarteten Werte je Kategorie (Mehrwerte komma-getrennt).
    private func slotCount(_ category: String) -> Int {
        switch category {
        case "Finalisten tippen":     return 2
        case "Halbfinalisten tippen": return 4
        case leaguePhaseTop8Category: return 8
        default:                       return 1
        }
    }

    /// Nachtragbare Kategorien je Liga: nur die zum Liga-Typ passenden (KO vs. Liga) UND beim Gründen
    /// bzw. in den Einstellungen aktivierten. WM-Gruppen-Tabellen werden hier nicht nachgetragen.
    private func categories(for league: String) -> [String] {
        let enabled = community.activeBonusCats(for: league)
        return allBonusCategoriesForLeague(league).filter {
            enabled.contains($0) && $0 != groupStageCategory
        }
    }

    private func isFullRanking(_ category: String) -> Bool {
        category == "Endtabelle" || category == leaguePhaseTableCategory
    }

    private func existingParts(_ key: String) -> [String] {
        (originalAnswers[key] ?? "")
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Slot-Label für Mehrwert-Kategorien.
    private func slotLabel(_ category: String, _ index: Int, count: Int) -> String {
        switch category {
        case "Finalisten tippen":     return "Finalist \(index + 1)"
        case "Halbfinalisten tippen": return "Halbfinalist \(index + 1)"
        case leaguePhaseTop8Category: return String(format: LanguageManager.shared.t("bonus.placeX"), index + 1)
        default:                       return category
        }
    }

    private var shortName: String { memberDisplayName }

    /// Bereits vollständig getippte Kategorie: Antwort anzeigen, nicht editierbar.
    private func completedRow(league: String, category: String) -> some View {
        let parts = existingParts("\(league)|\(category)").map { localizedTeamName($0) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(localizedBonusCategory(category))
                    .font(.subheadline).bold().foregroundColor(.white)
                Spacer()
                Image(systemName: "checkmark.seal.fill").foregroundColor(.oneKickNeon)
                Text(LanguageManager.shared.t("adminBonus.alreadyTipped"))
                    .font(.caption2).foregroundColor(.gray)
            }
            Text(isFullRanking(category)
                 ? parts.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
                 : parts.joined(separator: ", "))
                .font(.caption).foregroundColor(.oneKickNeon)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(Color.oneKickDarkGray.opacity(0.3))
        .cornerRadius(14)
        .padding(.horizontal)
    }

    /// Kategorien einer Liga, die noch unvollständig (oder leer) sind.
    private func incompleteCategories(for league: String) -> [String] {
        categories(for: league).filter { existingParts("\(league)|\($0)").count < slotCount($0) }
    }

    private func slotBinding(_ key: String, _ i: Int, count: Int) -> Binding<String> {
        Binding(
            get: { slots[key]?[safe: i] ?? "" },
            set: { newVal in
                var arr = slots[key] ?? Array(repeating: "", count: count)
                if arr.count < count { arr += Array(repeating: "", count: count - arr.count) }
                arr[i] = newVal
                slots[key] = arr
            }
        )
    }

    var body: some View {
        ZStack {
            Color.oneKickBlack.ignoresSafeArea()

            if isLoading {
                ProgressView().tint(.oneKickNeon)
            } else {
                ScrollView {
                    VStack(spacing: 20) {

                        // Mitglieds-Info-Banner
                        HStack(spacing: 12) {
                            Image(systemName: "person.circle.fill")
                                .font(.system(size: 34)).foregroundColor(.oneKickNeon)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(memberDisplayName)
                                    .font(.subheadline).bold().foregroundColor(.white).lineLimit(1)
                                Text(LanguageManager.shared.t("adminBonus.proxyHint"))
                                    .font(.caption).foregroundColor(.gray)
                            }
                            Spacer()
                        }
                        .padding(14)
                        .background(Color.oneKickDarkGray)
                        .cornerRadius(14)
                        .padding(.horizontal)

                        // Alle aktiven Kategorien je Wettbewerb. Offene sind antippbar, bereits getippte
                        // werden mit Antwort angezeigt, aber nicht überschrieben (Tipp des Mitglieds bleibt).
                        let leaguesWithCategories = activeLeagues.filter { !categories(for: $0).isEmpty }

                        if leaguesWithCategories.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "star.slash")
                                    .font(.system(size: 40)).foregroundColor(.gray)
                                Text(LanguageManager.shared.t("bonusCard.noCategories"))
                                    .font(.headline).foregroundColor(.white)
                                Text(LanguageManager.shared.t("adminBonus.enableInSettings"))
                                    .font(.caption).foregroundColor(.gray)
                                    .multilineTextAlignment(.center).padding(.horizontal, 32)
                            }
                            .padding(.top, 30)
                        } else {
                            ForEach(leaguesWithCategories, id: \.self) { league in
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(league)
                                        .font(.headline).bold().foregroundColor(.white)
                                        .padding(.horizontal)

                                    ForEach(categories(for: league).filter {
                                        !incompleteCategories(for: league).contains($0)
                                    }, id: \.self) { category in
                                        completedRow(league: league, category: category)
                                    }

                                    ForEach(incompleteCategories(for: league), id: \.self) { category in
                                        let key   = "\(league)|\(category)"
                                        let picks = (slots[key] ?? [])
                                            .flatMap { $0.components(separatedBy: ",") }
                                            .map { $0.trimmingCharacters(in: .whitespaces) }
                                            .filter { !$0.isEmpty }
                                        let count = slotCount(category)

                                        Button(action: {
                                            HapticManager.instance.impact(style: .light)
                                            pickerSheet = BonusSheet(leagueName: league, category: category,
                                                                     isKO: koLeagueNames.contains(league))
                                        }) {
                                            VStack(alignment: .leading, spacing: 6) {
                                                HStack {
                                                    Text(localizedBonusCategory(category))
                                                        .font(.subheadline).bold().foregroundColor(.oneKickNeon)
                                                    if count > 1 && !isFullRanking(category) {
                                                        Text("\(picks.count)/\(count)")
                                                            .font(.caption2).foregroundColor(.gray)
                                                    }
                                                    Spacer()
                                                    Image(systemName: "chevron.right")
                                                        .font(.caption.bold()).foregroundColor(.gray)
                                                }
                                                Text(picks.isEmpty
                                                     ? "Antippen zum Auswählen"
                                                     : picks.map { localizedTeamName($0) }.joined(separator: ", "))
                                                    .font(.caption)
                                                    .foregroundColor(picks.isEmpty ? .gray.opacity(0.7) : .white)
                                                    .lineLimit(2)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                            }
                                            .padding(12)
                                            .background(Color.oneKickDarkGray.opacity(0.5))
                                            .cornerRadius(14)
                                            .padding(.horizontal)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }

                        Spacer(minLength: 50)
                    }
                    .padding(.top, 16)
                }
            }
        }
        .navigationTitle(String(format: LanguageManager.shared.t("adminBonus.forMemberX"), shortName))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: saveAnswers) {
                    if isSaving {
                        ProgressView().tint(.oneKickNeon).scaleEffect(0.8)
                    } else {
                        Text(saveSuccess ? "✓ Gespeichert" : "Speichern")
                            .font(.headline)
                            .foregroundColor(saveSuccess ? .green : .oneKickNeon)
                    }
                }
                .disabled(isSaving)
            }
        }
        .task {
            await loadExisting()
            await dataVM.load()   // Teams/Standings für die Auswahl-Picker laden
        }
        .sheet(item: $pickerSheet) { sheet in
            sheetView(for: sheet)
        }
    }

    // Picker-Auswahl übernehmen: bestehende (gespeicherte) Tipps bleiben erhalten,
    // neue werden bis slotCount ergänzt.
    private func applyPick(key: String, category: String, values: [String]) {
        if isFullRanking(category) {
            let ranking = values.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            slots[key] = [ranking.joined(separator: ",")]
            return
        }
        let count = slotCount(category)
        let existing = existingParts(key)
        var merged = existing
        for v in values.map({ $0.trimmingCharacters(in: .whitespaces) })
        where !v.isEmpty && !merged.contains(v) && merged.count < count {
            merged.append(v)
        }
        var arr = merged
        if arr.count < count { arr += Array(repeating: "", count: count - arr.count) }
        slots[key] = arr
    }

    // Dieselbe Kategorie→Picker-Zuordnung wie beim normalen Bonustippen (BonusTippView.sheetView).
    @ViewBuilder
    private func sheetView(for sheet: BonusSheet) -> some View {
        let key     = "\(sheet.leagueName)|\(sheet.category)"
        let teams   = dataVM.teams(for: sheet.leagueName)
        let current = (slots[key] ?? []).filter { !$0.isEmpty }.joined(separator: ",")
        switch sheet.category {
        case "Sieger tippen":
            FinalistPickerSheet(leagueName: sheet.leagueName, category: sheet.category, count: 1,
                                teams: teams, currentAnswer: current,
                                onSave: { applyPick(key: key, category: sheet.category, values: $0) })
        case "Finalisten tippen":
            FinalistPickerSheet(leagueName: sheet.leagueName, category: sheet.category, count: 2,
                                teams: teams, currentAnswer: current,
                                onSave: { applyPick(key: key, category: sheet.category, values: $0) })
        case "Halbfinalisten tippen":
            FinalistPickerSheet(leagueName: sheet.leagueName, category: sheet.category, count: 4,
                                teams: teams, currentAnswer: current,
                                onSave: { applyPick(key: key, category: sheet.category, values: $0) })
        case leaguePhaseTop8Category:
            LeagueTeamsLoader(leagueName: sheet.leagueName, initialTeams: teams) { t in
                FinalistPickerSheet(leagueName: sheet.leagueName, category: sheet.category, count: 8,
                                    teams: t, currentAnswer: current,
                                    onSave: { applyPick(key: key, category: sheet.category, values: $0) })
            }
        case "Torschützenkönig", "Meiste Vorlagen":
            if nationalTeamLeagueNames.contains(sheet.leagueName) {
                PlayerSearchSheet(leagueName: sheet.leagueName, category: sheet.category, currentAnswer: current,
                                  onSelect: { applyPick(key: key, category: sheet.category, values: [$0]) },
                                  searchPlayers: { await dataVM.searchPlayers(in: sheet.leagueName, query: $0) },
                                  isNationalTeamLeague: true)
            } else {
                LeagueTeamsLoader(leagueName: sheet.leagueName, initialTeams: teams) { t in
                    PlayerByTeamPickerSheet(leagueName: sheet.leagueName, category: sheet.category, teams: t,
                                            currentAnswer: current,
                                            onSelect: { applyPick(key: key, category: sheet.category, values: [$0]) })
                }
            }
        case "Endtabelle", leaguePhaseTableCategory:
            LeagueTeamsLoader(leagueName: sheet.leagueName, initialTeams: teams) { t in
                TableRankingSheet(leagueName: sheet.leagueName, teams: t, currentAnswer: current,
                                  onSave: { applyPick(key: key, category: sheet.category, values: $0) })
            }
        default:
            TeamPickerSheet(leagueName: sheet.leagueName, category: sheet.category, teams: teams,
                            currentAnswer: current,
                            onSelect: { applyPick(key: key, category: sheet.category, values: [$0]) })
        }
    }

    private func loadExisting() async {
        let loaded = await bonusManager.loadBonusAnswers(communityId: community.id ?? "", userId: memberId)
        originalAnswers = loaded

        // Slots je Kategorie vorbefüllen (vorhandene Werte in den ersten Slots).
        var initial: [String: [String]] = [:]
        for league in activeLeagues {
            for category in categories(for: league) {
                let key   = "\(league)|\(category)"
                let count = slotCount(category)
                if isFullRanking(category) {
                    initial[key] = [loaded[key] ?? ""]
                    continue
                }
                let parts = (loaded[key] ?? "")
                    .components(separatedBy: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                var arr = Array(repeating: "", count: count)
                for (i, p) in parts.enumerated() where i < count { arr[i] = p }
                initial[key] = arr
            }
        }
        slots     = initial
        isLoading = false
    }

    private func saveAnswers() {
        guard let adminId     = Auth.auth().currentUser?.uid,
              let communityId = community.id else { return }
        isSaving = true

        // Pro Kategorie aus den Slots rekonstruieren; nur speichern, wenn der Admin
        // über das Bestehende hinaus etwas befüllt hat. Gesperrte Slots bleiben unverändert.
        var toSave: [String: String] = [:]
        for (key, arr) in slots {
            let values = arr.flatMap { $0.components(separatedBy: ",") }
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if values.count > existingParts(key).count {
                toSave[key] = values.joined(separator: ",")
            }
        }

        guard !toSave.isEmpty else {
            isSaving = false
            saveSuccess = true
            Task { try? await Task.sleep(for: .seconds(1.2)); saveSuccess = false }
            return
        }

        Task {
            do {
                try await bonusManager.saveBonusAnswers(
                    communityId:    communityId,
                    targetUserId:   memberId,
                    answers:        toSave,
                    adminId:        adminId
                )
                // lokale Referenz aktualisieren, damit gespeicherte Slots danach gesperrt sind
                for (k, v) in toSave { originalAnswers[k] = v }
                isSaving     = false
                saveSuccess  = true
                HapticManager.instance.notification(type: .success)
                try? await Task.sleep(for: .seconds(1.5))
                saveSuccess = false
            } catch {
                isSaving = false
            }
        }
    }
}
