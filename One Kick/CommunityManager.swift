//
//  CommunityManager.swift
//  One Kick
//
//  REFACTOR (Milestone A):
//  - CommunityModel ist jetzt vollständig Firestore-kompatibel (@DocumentID, Codable).
//  - 'members: Int' und 'isCreatedByUser: Bool' sind keine Storage-Felder mehr,
//    sondern werden aus 'memberIds' bzw. 'adminId' abgeleitet.
//  - Echter Snapshot-Listener: Communities kommen LIVE aus Firestore.
//  - CRUD-Methoden mit Admin-Checks und Error-Handling.
//  - Reagiert auf Login/Logout und räumt den Zustand sauber auf.
//
//  HOTFIX: 'deinit' entfernt, weil der Manager als @StateObject in One_KickApp
//          die App-Lebenszeit lebt — Cleanup-Code im deinit würde nie laufen.
//

import SwiftUI
import Combine
import FirebaseFirestore
import FirebaseAuth

// ============================================================
// MARK: - Model
// ============================================================

struct CommunityModel: Identifiable, Codable, Equatable, Hashable {

    /// Firestore Document ID. Wird automatisch beim Decoden befüllt.
    @DocumentID var id: String?

    /// User-ID des Erstellers/Admins.
    var adminId: String?

    /// Anzeigename der Liga.
    var name: String

    /// Alle Mitglieder dieser Liga (User-IDs).
    var memberIds: [String]

    /// Welche Wettbewerbe sind in dieser Liga aktiv?
    var activeLeagues: Set<String>

    /// Welche Bonus-Kategorien sind aktiv? nil = alle aktiv. (globaler Fallback)
    var activeBonusCategories: [String]?

    /// Pro-Liga-Bonus-Kategorien: leagueName → [Kategorie]. Überschreibt activeBonusCategories für diese Liga.
    var activeBonusCategoriesPerLeague: [String: [String]]?

    /// Zusätzliche Admins neben dem Ersteller (adminId). Co-Admins: alle Rechte außer Löschen/Admin-Verwaltung.
    var coAdminIds: [String]?

    /// Einladungscode zum Beitreten.
    var inviteCode: String?

    /// Erstellzeitpunkt (für Sortierung).
    var createdAt: Date

    /// Ausgewählte Spiele pro Liga (leagueName → [fixtureIds]). nil/leer = alle Spiele tippbar.
    var selectedMatchIds: [String: [Int]]?

    /// Community-Profilbild als base64-kodiertes JPEG. nil = kein Bild gesetzt.
    var photoBase64: String?

    /// Nur Spiele dieser Mannschaften tippen: Wettbewerbsname → Team-IDs. Fehlt/leer = alle Spiele.
    var teamFilter: [String: [Int]]?

    /// Beitrittszeitpunkt pro Mitglied (uid → Datum). Erst seit 1.20 erfasst.
    var memberJoinedAt: [String: Date]?

    /// Vom Admin vergebene Ausgleichspunkte für Spätstarter (uid → Punkte).
    var pointAdjustments: [String: Int]?

    /// „Wertung ab": Tipps auf Spiele mit Anpfiff davor zählen für niemanden. nil = ganze Saison.
    var scoringStartAt: Date?

    /// Frühere Wertungszeiträume (beim Verschieben von „Wertung ab" angelegt) – für alle Mitglieder abrufbar.
    var archivedPeriods: [ArchivedPeriod]?

    /// Automatischer Neustart jedes Jahr (nil = an, Standard 1.8.). Server-Job `applyScoringResets`.
    var autoResetEnabled: Bool?
    var autoResetMonth: Int?
    var autoResetDay: Int?
    /// Einmalig geplanter Neustart (Server setzt ihn zum Termin um).
    var plannedResetAt: Date?
    /// Vom Server: zuletzt ausgeführter automatischer Neustart.
    var lastAutoResetAt: Date?

    /// Nur Spiele werten, die alle (aktiven, beim Anpfiff beigetretenen) Mitglieder getippt haben. nil = aus.
    var onlyFullyTipped: Bool?

    /// Zu `onlyFullyTipped`: streng = ALLE aktuellen Mitglieder müssen getippt haben (auch Neue/Inaktive).
    var fullyTippedStrict: Bool?

    init(
        id: String? = nil,
        adminId: String? = nil,
        name: String,
        memberIds: [String] = [],
        activeLeagues: Set<String> = [],
        activeBonusCategories: [String]? = nil,
        activeBonusCategoriesPerLeague: [String: [String]]? = nil,
        coAdminIds: [String]? = nil,
        inviteCode: String? = nil,
        createdAt: Date = Date(),
        selectedMatchIds: [String: [Int]]? = nil,
        photoBase64: String? = nil,
        teamFilter: [String: [Int]]? = nil
    ) {
        self.id = id
        self.adminId = adminId
        self.name = name
        self.memberIds = memberIds
        self.activeLeagues = activeLeagues
        self.activeBonusCategories = activeBonusCategories
        self.activeBonusCategoriesPerLeague = activeBonusCategoriesPerLeague
        self.coAdminIds = coAdminIds
        self.inviteCode = inviteCode
        self.createdAt = createdAt
        self.selectedMatchIds = selectedMatchIds
        self.photoBase64 = photoBase64
        self.teamFilter = teamFilter
    }

    // MARK: Computed Properties (Drop-in-Ersatz für die alten Felder)

    /// Anzahl Mitglieder – ersetzt das alte hartcodierte `members: Int`.
    var members: Int { memberIds.count }

    /// Aktive Bonus-Kategorien für eine spezifische Liga.
    /// Prüft zuerst per-Liga-Einstellungen, fällt dann auf globale zurück.
    /// Ein LEERES Set zählt auf beiden Ebenen als „nicht konfiguriert" (→ alle Kategorien), nicht als
    /// „keine Kategorie aktiv". Sonst bleibt jede Liga, die nach der Community-Erstellung dazukam,
    /// dauerhaft ohne Kategorien — die Bonus-Sektion wird dann gar nicht gerendert und wirkt gesperrt.
    func activeBonusCats(for leagueName: String) -> Set<String> {
        if let cats = activeBonusCategoriesPerLeague?[leagueName], !cats.isEmpty {
            return Set(cats)
        }
        return globalBonusCats
    }

    /// Globaler Kategorien-Fallback (ohne Pro-Liga-Override). Leer oder nicht gesetzt → alle Kategorien.
    var globalBonusCats: Set<String> {
        if let global = activeBonusCategories, !global.isEmpty { return Set(global) }
        return Set(allBonusCategories)
    }

    /// Alle Admin-User-IDs (Ersteller + Co-Admins).
    var allAdminIds: [String] {
        [adminId].compactMap { $0 } + (coAdminIds ?? [])
    }

    /// Ist der aktuelle User der Ersteller/Owner? Darf löschen + Admins verwalten.
    var isOwner: Bool {
        guard let me = Auth.auth().currentUser?.uid, let adminId else { return false }
        return adminId == me
    }

    /// Darf der aktuelle User Admin-Aktionen (Name, Foto, Ligen, Bonus) ausführen?
    /// True für Owner UND Co-Admins.
    var isAdmin: Bool {
        guard let me = Auth.auth().currentUser?.uid else { return false }
        return adminId == me || (coAdminIds?.contains(me) ?? false)
    }

    /// Permission-Check für eine konkrete User-ID (für Manager-Guards).
    func isAdmin(_ uid: String) -> Bool {
        adminId == uid || (coAdminIds?.contains(uid) ?? false)
    }

    /// Rückwärtskompatibler Alias – bedeutet jetzt "Owner".
    var isCreatedByUser: Bool { isOwner }

    // MARK: Teamfilter & Wertung

    /// Ausgewählte Team-IDs eines Wettbewerbs; leer = alle Spiele.
    func filteredTeamIds(for leagueName: String) -> Set<Int> {
        Set(teamFilter?[leagueName] ?? [])
    }

    /// Soll dieses Spiel in der Community getippt/angezeigt werden? Ohne Filter immer; mit Filter,
    /// sobald Heim- ODER Auswärtsteam ausgewählt ist.
    func includes(_ match: MatchData, leagueName: String) -> Bool {
        let ids = filteredTeamIds(for: leagueName)
        guard !ids.isEmpty else { return true }
        return ids.contains(match.teams.home.id) || ids.contains(match.teams.away.id)
    }

    /// Wie `includes(_:leagueName:)`, Wettbewerb über die Liga-ID des Spiels bestimmt.
    func includes(_ match: MatchData) -> Bool {
        guard let teamFilter, !teamFilter.isEmpty else { return true }
        guard let name = activeLeagues.first(where: { LeagueMapper.getID(for: $0) == match.league.id }) else {
            return true
        }
        return includes(match, leagueName: name)
    }

    /// Alle früheren Wertungen, neueste zuerst. Ist „Wertung ab" gesetzt, ohne dass dafür ein Zeitraum gespeichert
    /// wurde (vor 1.23 gesetzt), gilt alles davor als frühere Wertung.
    var archivePeriods: [ArchivedPeriod] {
        var list = archivedPeriods ?? []
        if let start = scoringStartAt, !list.contains(where: { $0.to == start }) {
            list.append(ArchivedPeriod(from: list.map(\.to).filter { $0 < start }.max(), to: start))
        }
        return list.sorted { $0.to > $1.to }
    }

    /// Besondere Wertungsregeln, die nur Server und Rangliste korrekt abbilden.
    var usesScoringRules: Bool { scoringStartAt != nil || onlyFullyTipped == true }

    /// Ändert sich das, sind gecachte Ranglisten/Platzierungen (auch im Widget) veraltet.
    var scoringSignature: String {
        let adj = (pointAdjustments ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
        return "\(onlyFullyTipped == true)|\(fullyTippedStrict == true)|\(scoringStartAt?.timeIntervalSince1970 ?? 0)|\(adj)"
    }

    /// Zählt ein Tipp auf ein Spiel mit diesem Anpfiff für die Wertung? (siehe `scoringStartAt`)
    func countsForScoring(kickoff: Date?) -> Bool {
        guard let start = scoringStartAt, let kickoff else { return true }
        return kickoff >= start
    }
}

/// Wann die Wertung automatisch neu startet: jedes Jahr (Standard 1.8.), einmalig an einem Datum oder nie.
struct ScoringResetSetting: Equatable {
    enum Mode: String, CaseIterable { case yearly, date, never }
    var mode: Mode = .yearly
    var month = 8
    var day = 1
    var date = Date()

    init() {}

    init(_ c: CommunityModel) {
        if let planned = c.plannedResetAt {
            mode = .date; date = planned
        } else if c.autoResetEnabled == false {
            mode = .never
        }
        month = c.autoResetMonth ?? 8
        day = c.autoResetDay ?? 1
    }

    func apply(to c: inout CommunityModel) {
        c.autoResetEnabled = mode == .yearly ? nil : false
        c.autoResetMonth = mode == .yearly && (month, day) != (8, 1) ? month : nil
        c.autoResetDay = mode == .yearly && (month, day) != (8, 1) ? day : nil
        c.plannedResetAt = mode == .date ? Calendar.current.startOfDay(for: date) : nil
    }
}

struct ArchivedPeriod: Codable, Hashable, Identifiable {
    var from: Date?
    var to: Date
    var id: Date { to }
}

// ============================================================
// MARK: - Errors
// ============================================================

enum CommunityError: LocalizedError {
    case notAuthenticated
    case notAdmin
    case missingId
    case emptyName
    case unknown

    var errorDescription: String? {
        switch self {
        case .notAuthenticated:
            return "Du musst eingeloggt sein, um diese Aktion auszuführen."
        case .notAdmin:
            return "Nur der Admin dieser Liga darf das ändern."
        case .missingId:
            return "Diese Liga hat keine gültige Firestore-ID."
        case .emptyName:
            return "Der Name der Liga darf nicht leer sein."
        case .unknown:
            return "Es ist ein unbekannter Fehler aufgetreten."
        }
    }
}

// ============================================================
// MARK: - Manager
// ============================================================

class CommunityManager: ObservableObject {

    // MARK: Published State

    @Published var communities: [CommunityModel] = []
    @Published var selectedCommunity: CommunityModel? = nil
    @Published var selectedTab: Int = 0
    @Published var isLoading: Bool = false
    /// true, sobald der Community-Listener einmal geantwortet hat (auch mit 0 Ligen).
    @Published var didLoadCommunities = false
    @Published var errorMessage: String? = nil
    /// Wird aktualisiert sobald die App in den Vordergrund kommt → Views reagieren mit Refresh
    @Published var appBecameActive: Date = .now
    /// Wird bei jedem Tab-Wechsel hochgezählt → sichtbare View kann einen (gedrosselten) Refresh auslösen
    @Published var tabRefreshTick: Int = 0
    /// Widget-Link → Ziel-Tab neu aufbauen (zurück zur Startansicht statt der zuletzt offenen Unterseite).
    @Published var deepLinkResetTick: Int = 0
    /// Deep-Link-Code der über onekick://join?code=... empfangen wurde
    @Published var pendingJoinCode: String? = nil

    // MARK: Private

    private let db = Firestore.firestore()
    private var listener: ListenerRegistration?

    // MARK: Init

    init() {
        NotificationCenter.default.addObserver(
            forName: .openTippenTab,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.selectedTab = 1
        }

        // Reagiere auf Login/Logout.
        _ = Auth.auth().addStateDidChangeListener { [weak self] _, user in
            guard let self = self else { return }
            if let user = user {
                self.startListening(for: user.uid)
                Task { await LiveActivityManager.shared.syncUserFields() }
            } else {
                self.stopListening()
                DispatchQueue.main.async {
                    self.communities = []
                    self.selectedCommunity = nil
                    self.didLoadCommunities = false
                }
            }
        }
    }

    // MARK: - Firestore Listener

    private func startListening(for userId: String) {
        listener?.remove()

        DispatchQueue.main.async { self.isLoading = true }

        listener = db.collection("communities")
            .whereField("memberIds", arrayContains: userId)
            .addSnapshotListener { [weak self] snapshot, error in
                guard let self = self else { return }

                DispatchQueue.main.async {
                    self.isLoading = false
                    self.didLoadCommunities = true
                }

                if let error = error {
                    AppLog.info("🚨 Firestore Listener Fehler: \(error.localizedDescription)")
                    DispatchQueue.main.async {
                        self.errorMessage = "Konnte Ligen nicht laden: \(error.localizedDescription)"
                    }
                    return
                }

                guard let documents = snapshot?.documents else {
                    DispatchQueue.main.async { self.communities = [] }
                    return
                }

                let parsed: [CommunityModel] = documents.compactMap { doc in
                    do {
                        return try doc.data(as: CommunityModel.self)
                    } catch {
                        AppLog.info("⚠️ Konnte Community \(doc.documentID) nicht decoden: \(error)")
                        return nil
                    }
                }

                let sorted = parsed.sorted { $0.createdAt > $1.createdAt }

                self.migrateLeagueNamesIfNeeded(communities: sorted)

                DispatchQueue.main.async {
                    // Wertungsregeln geändert (auch zwischen zwei App-Starts) → Rangliste/Platzierung dieser
                    // Community neu berechnen, sonst zeigen Rangliste-Cache und Widget noch die alten Punkte.
                    for c in sorted {
                        guard let cid = c.id else { continue }
                        let key = "scoringSignature_\(cid)"
                        let old = UserDefaults.standard.string(forKey: key)
                        UserDefaults.standard.set(c.scoringSignature, forKey: key)
                        guard old != c.scoringSignature, old != nil || c.usesScoringRules else { continue }
                        LeaderboardCache.shared.remove(for: cid)
                        Task(priority: .utility) {
                            await LeaderboardWarmer.shared.rewarmAfterScoringChange(c, all: sorted)
                        }
                    }
                    self.communities = sorted
                    self.syncSelectedCommunity()
                    // Gesamt-Punkte aller Communities im Hintergrund vorberechnen (füllt LeaderboardCache),
                    // damit „Meine Platzierungen" ohne Community-Besuch korrekt ist.
                    Task(priority: .utility) { await LeaderboardWarmer.shared.warmAll(sorted) }
                }
            }
    }

    private func stopListening() {
        listener?.remove()
        listener = nil
    }

    /// Hält selectedCommunity mit den Live-Daten aus communities synchron.
    private func syncSelectedCommunity() {
        guard let id = selectedCommunity?.id,
              let live = communities.first(where: { $0.id == id }) else { return }
        selectedCommunity = live
    }

    // MARK: - CRUD

    /// Erstellt eine neue Liga in Firestore.
    /// Der aktuelle User wird automatisch Admin und erstes Mitglied.
    func createCommunity(
        name: String,
        activeLeagues: Set<String>,
        activeBonusCategories: [String]? = nil,
        activeBonusCategoriesPerLeague: [String: [String]]? = nil,
        teamFilter: [String: [Int]]? = nil,
        reset: ScoringResetSetting = ScoringResetSetting(),
        completion: ((Result<CommunityModel, Error>) -> Void)? = nil
    ) {
        guard let userId = Auth.auth().currentUser?.uid else {
            completion?(.failure(CommunityError.notAuthenticated))
            return
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            completion?(.failure(CommunityError.emptyName))
            return
        }

        var newCommunity = CommunityModel(
            adminId: userId,
            name: trimmedName,
            memberIds: [userId],
            activeLeagues: activeLeagues,
            activeBonusCategories: activeBonusCategories,
            activeBonusCategoriesPerLeague: activeBonusCategoriesPerLeague,
            inviteCode: Self.generateInviteCode(),
            createdAt: Date(),
            teamFilter: teamFilter
        )
        reset.apply(to: &newCommunity)

        do {
            let ref = try db.collection("communities").addDocument(from: newCommunity)

            ref.getDocument { snapshot, error in
                if let error = error {
                    completion?(.failure(error))
                    return
                }
                if let snapshot = snapshot,
                   let created = try? snapshot.data(as: CommunityModel.self) {
                    AppLog.info("✅ Liga \"\(created.name)\" in Firestore angelegt (ID: \(created.id ?? "?")).")
                    AppEvent.communityCreate()
                    completion?(.success(created))
                } else {
                    completion?(.failure(CommunityError.unknown))
                }
            }
        } catch {
            AppLog.info("🚨 Encoding-Fehler beim Anlegen: \(error.localizedDescription)")
            completion?(.failure(error))
        }
    }

    /// Legacy-API für bestehende Views (z.B. CreateCommunityView, AddCommunitySheet).
    func addCommunity(_ community: CommunityModel) {
        createCommunity(
            name: community.name,
            activeLeagues: community.activeLeagues,
            activeBonusCategories: community.activeBonusCategories,
            activeBonusCategoriesPerLeague: community.activeBonusCategoriesPerLeague,
            teamFilter: community.teamFilter,
            reset: ScoringResetSetting(community)
        ) { [weak self] result in
            DispatchQueue.main.async {
                switch result {
                case .success:
                    self?.errorMessage = nil
                case .failure(let error):
                    self?.errorMessage = error.localizedDescription
                }
            }
        }
    }

    /// Aktive Wettbewerbe einer Liga ändern. Nur Admins dürfen das.
    // MARK: - Teamfilter, Ausgleich & Wertungsstart (nur Admin)

    private func adminDocument(_ community: CommunityModel) throws -> DocumentReference {
        guard let userId = Auth.auth().currentUser?.uid else { throw CommunityError.notAuthenticated }
        guard community.isAdmin(userId) else { throw CommunityError.notAdmin }
        guard let id = community.id else { throw CommunityError.missingId }
        return db.collection("communities").document(id)
    }

    /// Leere Auswahl entfernt den Filter → wieder alle Spiele.
    func updateTeamFilter(for community: CommunityModel, leagueName: String, teamIds: [Int]) async throws {
        // FieldPath statt "teamFilter.<Name>": Wettbewerbsnamen enthalten Punkte („1. Bundesliga").
        try await adminDocument(community).updateData([
            FieldPath(["teamFilter", leagueName]): teamIds.isEmpty ? FieldValue.delete() : teamIds
        ])
    }

    /// 0 entfernt den Ausgleich.
    func setPointAdjustment(for community: CommunityModel, userId: String, points: Int) async throws {
        try await adminDocument(community).updateData([
            FieldPath(["pointAdjustments", userId]): points == 0 ? FieldValue.delete() : points
        ])
    }

    /// nil = Wertung wieder ab Saisonbeginn. Der Server wertet die Community danach automatisch neu.
    /// Wird der Start nach vorn verschoben, bleibt der Zeitraum davor als frühere Wertung abrufbar.
    func setScoringStart(for community: CommunityModel, date: Date?) async throws {
        var data: [String: Any] = ["scoringStartAt": date.map { Timestamp(date: $0) } ?? FieldValue.delete()]
        if let date, community.scoringStartAt.map({ date > $0 }) ?? true {
            var period: [String: Any] = ["to": Timestamp(date: date)]
            if let from = community.scoringStartAt { period["from"] = Timestamp(date: from) }
            data["archivedPeriods"] = FieldValue.arrayUnion([period])
        }
        try await adminDocument(community).updateData(data)
    }

    /// Neustart-Einstellung ändern (jährlich / einmalig geplant / nie).
    func setResetSetting(for community: CommunityModel, _ r: ScoringResetSetting) async throws {
        var data: [String: Any] = [:]
        data["autoResetEnabled"] = r.mode == .yearly ? FieldValue.delete() : false
        data["autoResetMonth"] = r.mode == .yearly ? r.month : FieldValue.delete()
        data["autoResetDay"] = r.mode == .yearly ? r.day : FieldValue.delete()
        data["plannedResetAt"] = r.mode == .date ? Timestamp(date: Calendar.current.startOfDay(for: r.date))
                                                 : FieldValue.delete()
        try await adminDocument(community).updateData(data)
    }

    /// Letzten Neustart rückgängig machen: aktuelle Wertung mit der davor zusammenführen.
    func mergeLastPeriod(for community: CommunityModel) async throws {
        guard let current = community.scoringStartAt else { return }
        let previous = community.archivePeriods.first { $0.to == current }
        let remaining = (community.archivedPeriods ?? []).filter { $0.to != current }
        var data: [String: Any] = [
            "scoringStartAt": previous?.from.map { Timestamp(date: $0) } ?? FieldValue.delete(),
            "archivedPeriods": remaining.map { p -> [String: Any] in
                var d: [String: Any] = ["to": Timestamp(date: p.to)]
                if let f = p.from { d["from"] = Timestamp(date: f) }
                return d
            }
        ]
        if remaining.isEmpty { data["archivedPeriods"] = FieldValue.delete() }
        try await adminDocument(community).updateData(data)
    }

    /// Der Server wertet die Community danach automatisch neu (onCommunityScoringChanged).
    func setOnlyFullyTipped(for community: CommunityModel, enabled: Bool, strict: Bool) async throws {
        try await adminDocument(community).updateData([
            "onlyFullyTipped": enabled ? true : FieldValue.delete(),
            "fullyTippedStrict": enabled && strict ? true : FieldValue.delete()
        ])
    }

    func updateActiveLeagues(
        for community: CommunityModel,
        newLeagues: Set<String>,
        completion: ((Error?) -> Void)? = nil
    ) {
        guard let userId = Auth.auth().currentUser?.uid else {
            completion?(CommunityError.notAuthenticated); return
        }
        guard community.isAdmin(userId) else {
            completion?(CommunityError.notAdmin); return
        }
        guard let id = community.id else {
            completion?(CommunityError.missingId); return
        }

        db.collection("communities").document(id).updateData([
            "activeLeagues": Array(newLeagues)
        ]) { [weak self] error in
            if let error = error {
                AppLog.info("🚨 Update fehlgeschlagen: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self?.errorMessage = error.localizedDescription
                }
            }
            completion?(error)
        }
    }

    /// Pro-Liga-Bonus-Kategorien setzen. Nur Admins.
    func updateBonusCategoriesPerLeague(
        for community: CommunityModel,
        categoriesPerLeague: [String: [String]],
        completion: ((Error?) -> Void)? = nil
    ) {
        guard let userId = Auth.auth().currentUser?.uid else {
            completion?(CommunityError.notAuthenticated); return
        }
        guard community.isAdmin(userId) else {
            completion?(CommunityError.notAdmin); return
        }
        guard let id = community.id else {
            completion?(CommunityError.missingId); return
        }
        db.collection("communities").document(id).updateData([
            "activeBonusCategoriesPerLeague": categoriesPerLeague
        ]) { [weak self] error in
            if let error = error {
                DispatchQueue.main.async { self?.errorMessage = error.localizedDescription }
            }
            completion?(error)
        }
    }

    /// Bonus-Kategorien einer Community setzen. Nur Admins.
    func updateBonusCategories(
        for community: CommunityModel,
        categories: [String],
        completion: ((Error?) -> Void)? = nil
    ) {
        guard let userId = Auth.auth().currentUser?.uid else {
            completion?(CommunityError.notAuthenticated); return
        }
        guard community.isAdmin(userId) else {
            completion?(CommunityError.notAdmin); return
        }
        guard let id = community.id else {
            completion?(CommunityError.missingId); return
        }
        db.collection("communities").document(id).updateData([
            "activeBonusCategories": categories
        ]) { [weak self] error in
            if let error = error {
                DispatchQueue.main.async { self?.errorMessage = error.localizedDescription }
            }
            completion?(error)
        }
    }

    /// Community-Profilbild setzen. Nur Admins.
    func updateCommunityPhoto(_ base64: String, for community: CommunityModel) async throws {
        guard let userId = Auth.auth().currentUser?.uid else { throw CommunityError.notAuthenticated }
        guard community.isAdmin(userId) else { throw CommunityError.notAdmin }
        guard let id = community.id else { throw CommunityError.missingId }
        try await db.collection("communities").document(id).updateData(["photoBase64": base64])
        if let idx = communities.firstIndex(where: { $0.id == id }) {
            communities[idx].photoBase64 = base64
        }
    }

    /// Admin-Rolle an ein anderes Mitglied übertragen. Nur aktueller Admin.
    func transferAdmin(community: CommunityModel, to newAdminId: String) async throws {
        guard let userId = Auth.auth().currentUser?.uid else { throw CommunityError.notAuthenticated }
        guard community.adminId == userId else { throw CommunityError.notAdmin }
        guard let id = community.id else { throw CommunityError.missingId }
        try await db.collection("communities").document(id).updateData(["adminId": newAdminId])
        if let idx = communities.firstIndex(where: { $0.id == id }) {
            communities[idx].adminId = newAdminId
        }
    }

    /// Co-Admin hinzufügen. Nur der Owner (Ersteller).
    func addCoAdmin(community: CommunityModel, newAdminId: String) async throws {
        guard let uid = Auth.auth().currentUser?.uid else { throw CommunityError.notAuthenticated }
        guard community.adminId == uid else { throw CommunityError.notAdmin }
        guard let id = community.id else { throw CommunityError.missingId }
        try await db.collection("communities").document(id)
            .updateData(["coAdminIds": FieldValue.arrayUnion([newAdminId])])
        if let idx = communities.firstIndex(where: { $0.id == id }) {
            var list = communities[idx].coAdminIds ?? []
            if !list.contains(newAdminId) { list.append(newAdminId) }
            communities[idx].coAdminIds = list
        }
    }

    /// Co-Admin entfernen. Nur der Owner (Ersteller).
    func removeCoAdmin(community: CommunityModel, removeId: String) async throws {
        guard let uid = Auth.auth().currentUser?.uid else { throw CommunityError.notAuthenticated }
        guard community.adminId == uid else { throw CommunityError.notAdmin }
        guard let id = community.id else { throw CommunityError.missingId }
        try await db.collection("communities").document(id)
            .updateData(["coAdminIds": FieldValue.arrayRemove([removeId])])
        if let idx = communities.firstIndex(where: { $0.id == id }) {
            communities[idx].coAdminIds = (communities[idx].coAdminIds ?? []).filter { $0 != removeId }
        }
    }

    /// Liga komplett löschen. Nur Admins.
    func deleteCommunity(
        _ community: CommunityModel,
        completion: ((Error?) -> Void)? = nil
    ) {
        guard let userId = Auth.auth().currentUser?.uid else {
            completion?(CommunityError.notAuthenticated); return
        }
        guard community.adminId == userId else {
            completion?(CommunityError.notAdmin); return
        }
        guard let id = community.id else {
            completion?(CommunityError.missingId); return
        }

        db.collection("communities").document(id).delete { [weak self] error in
            if let error = error {
                AppLog.info("🚨 Löschen fehlgeschlagen: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self?.errorMessage = error.localizedDescription
                }
            } else {
                DispatchQueue.main.async {
                    if self?.selectedCommunity?.id == id {
                        self?.selectedCommunity = nil
                    }
                }
            }
            completion?(error)
        }
    }

    // MARK: - Invite Code

    static func generateInviteCode() -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        let part = { String((0..<4).map { _ in chars.randomElement()! }) }
        return "\(part())-\(part())"
    }

    @discardableResult
    func generateAndSaveInviteCode(for community: CommunityModel) async throws -> String {
        guard let id = community.id else { throw CommunityError.missingId }
        let code = Self.generateInviteCode()
        try await db.collection("communities").document(id).updateData(["inviteCode": code])
        return code
    }

    func joinCommunity(code: String) async throws {
        guard let userId = Auth.auth().currentUser?.uid else { throw CommunityError.notAuthenticated }
        let normalized = code.uppercased().trimmingCharacters(in: .whitespaces)
        let snapshot = try await db.collection("communities")
            .whereField("inviteCode", isEqualTo: normalized).getDocuments()
        guard let doc = snapshot.documents.first else {
            throw NSError(domain: "OneKick", code: 404,
                userInfo: [NSLocalizedDescriptionKey: "Code nicht gefunden. Prüfe die Eingabe."])
        }
        let community = try doc.data(as: CommunityModel.self)
        guard !community.memberIds.contains(userId) else {
            throw NSError(domain: "OneKick", code: 409,
                userInfo: [NSLocalizedDescriptionKey: "Du bist bereits Mitglied dieser Tipprunde."])
        }
        try await db.collection("communities").document(doc.documentID).updateData([
            "memberIds": FieldValue.arrayUnion([userId]),
            "memberJoinedAt.\(userId)": FieldValue.serverTimestamp()
        ])
        AppEvent.communityJoin()
    }

    func leaveCommunity(_ community: CommunityModel) async {
        guard let userId = Auth.auth().currentUser?.uid,
              let id = community.id else { return }
        do {
            try await db.collection("communities").document(id).updateData([
                "memberIds": FieldValue.arrayRemove([userId])
            ])
            await MainActor.run {
                if selectedCommunity?.id == id { selectedCommunity = nil }
            }
        } catch {
            await MainActor.run { errorMessage = error.localizedDescription }
        }
    }

    // MARK: - League Name Migration

    private static let migrationKey = "leagueNamesMigrated_v1"

    private static let leagueNameMap: [String: String] = [
        "Premier League (ENG)":   "Premier League",
        "Primera Division (ESP)": "La Liga",
        "Serie A (IT)":           "Serie A",
        "Ligue 1 (FRA)":          "Ligue 1",
        "Süper Lig (TR)":         "Süper Lig",
        "Bundesliga (AT)":        "Österreich Liga",
        "FA Cup (ENG)":           "FA Cup",
        "Copa Del Rey (ESP)":     "Copa del Rey",
        "Coppa Italia (ITA)":     "Coppa Italia"
    ]

    /// Läuft einmalig beim ersten App-Start nach der Umbenennung.
    /// Aktualisiert activeLeagues aller Communities (auch als Mitglied — jeder darf seinen eigenen Namen-Stand lesen).
    func migrateLeagueNamesIfNeeded(communities: [CommunityModel]) {
        guard !UserDefaults.standard.bool(forKey: Self.migrationKey) else { return }

        let map = Self.leagueNameMap
        var didMigrate = false

        for community in communities {
            guard let id = community.id else { continue }
            let migrated = Set(community.activeLeagues.map { map[$0] ?? $0 })
            guard migrated != community.activeLeagues else { continue }
            didMigrate = true
            db.collection("communities").document(id).updateData([
                "activeLeagues": Array(migrated)
            ]) { error in
                if let error = error {
                    AppLog.info("🚨 Migration fehlgeschlagen für \(id): \(error.localizedDescription)")
                } else {
                    AppLog.info("✅ Liga-Namen migriert für Community \(id)")
                }
            }
        }

        if didMigrate || !communities.isEmpty {
            UserDefaults.standard.set(true, forKey: Self.migrationKey)
        }
    }

    /// Hilfsmethode: Liga erstellen und direkt auswählen (für Quick-Flow).
    func createAndOpen(name: String, activeLeagues: Set<String> = ["1. Bundesliga"]) {
        createCommunity(name: name, activeLeagues: activeLeagues) { [weak self] result in
            DispatchQueue.main.async {
                switch result {
                case .success(let created):
                    self?.selectedCommunity = created
                case .failure(let error):
                    self?.errorMessage = error.localizedDescription
                }
            }
        }
    }
}
