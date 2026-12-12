//
//  CommunityLeaguesView.swift
//  One Kick
//

import SwiftUI
import Combine
import FirebaseAuth

// MARK: - LeagueMapper

struct LeagueMapper {

    static func getID(for name: String) -> Int {
        switch name {

        // DEUTSCHER FUSSBALL
        case "1. Bundesliga":       return 78
        case "2. Bundesliga":       return 79
        case "3. Liga":             return 80
        case "DFB-Pokal":           return 81

        // INTERNATIONAL (CLUB)
        case "Champions League":    return 2
        case "Europa League":       return 3
        case "Conference League":   return 848

        // EUROPÄISCHE TOP-LIGEN
        case "Premier League":      return 39
        case "La Liga":             return 140
        case "Serie A":             return 135
        case "Ligue 1":             return 61
        case "Eredivisie":          return 88
        case "Liga Portugal":       return 94
        case "Super League":        return 207
        case "Süper Lig":           return 203
        case "Österreich Liga":     return 218

        // EUROPÄISCHE POKALE
        case "FA Cup":              return 45
        case "Copa del Rey":        return 143
        case "Coppa Italia":        return 137
        case "Coupe de France":     return 66

        // INTERNATIONALE LIGEN
        case "MLS":                 return 253
        case "Saudi Pro League":    return 307

        // NATIONALMANNSCHAFTEN
        case "Weltmeisterschaft":   return 1
        case "Europameisterschaft": return 4
        case "Nations League":      return 5
        case "WM Qualifikation":    return 32
        case "EM Qualifikation":    return 960

        // FRAUENFUSSBALL
        case "1. Frauen-Bundesliga":        return 82
        case "Frauen Champions League":     return 525
        // API-Football: 8 = „World Cup - Women", 743 = „UEFA Championship - Women".
        // (Früher fälschlich 6 = Afrika-Cup der Männer und 1191 = UEFA Europa Cup der Frauen-Vereine.)
        case "Frauen WM":                   return 8
        case "Frauen EM":                   return 743

        // SONSTIGES
        case "Relegation":                  return 9999

        default: return 78
        }
    }

    static func getMaxMatchday(for name: String) -> Int {
        switch name {
        case "1. Bundesliga", "Bundesliga", "2. Bundesliga":  return 34
        case "3. Liga":                         return 38
        case "Premier League",
             "La Liga",
             "Serie A",
             "Süper Lig":                       return 38
        case "Österreich Liga":                 return 32
        case "MLS":                             return 35
        case "Saudi Pro League":                return 34
        case "Ligue 1",
             "Eredivisie",
             "Liga Portugal":                   return 34
        case "Super League":                    return 33
        case "1. Frauen-Bundesliga":            return 26
        case "Champions League",
             "Europa League",
             "Conference League",
             "Frauen Champions League":         return 0
        default:
            return 0
        }
    }

    static func getMaxMatchday(for leagueID: Int) -> Int {
        guard let name = getName(for: leagueID) else { return 0 }
        return getMaxMatchday(for: name)
    }

    static func getName(for id: Int) -> String? {
        switch id {
        case 78:   return "Bundesliga"
        case 79:   return "2. Bundesliga"
        case 80:   return "3. Liga"
        case 81:   return "DFB-Pokal"
        case 2:    return "Champions League"
        case 3:    return "Europa League"
        case 848:  return "Conference League"
        case 39:   return "Premier League"
        case 140:  return "La Liga"
        case 135:  return "Serie A"
        case 61:   return "Ligue 1"
        case 88:   return "Eredivisie"
        case 94:   return "Liga Portugal"
        case 207:  return "Super League"
        case 203:  return "Süper Lig"
        case 218:  return "Österreich Liga"
        case 45:   return "FA Cup"
        case 143:  return "Copa del Rey"
        case 137:  return "Coppa Italia"
        case 66:   return "Coupe de France"
        case 253:  return "MLS"
        case 307:  return "Saudi Pro League"
        case 1:    return "Weltmeisterschaft"
        case 4:    return "Europameisterschaft"
        case 5:    return "Nations League"
        case 32:   return "WM Qualifikation"
        case 960:  return "EM Qualifikation"
        case 82:   return "Frauen-Bundesliga"
        case 525:  return "Frauen Champions League"
        case 8:    return "Frauen WM"
        case 743:  return "Frauen EM"
        case 9999: return "Relegation"
        default:   return nil
        }
    }

    // MLS + Saudi laufen nach Kalenderjahr → season=2026, alle anderen nach Saison-Startjahr
    static func getSeason(for leagueID: Int) -> Int {
        switch leagueID {
        case 253: return 2026  // MLS (Kalenderjahr; ab Jan 2027 → 2027)
        case 1:   return 2026  // Weltmeisterschaft 2026
        case 4:   return 2028  // Männer-EM 2028 (API-Football führt sie noch nicht → bis dahin leer)
        case 8:   return 2027  // Frauen-WM 2027 (Brasilien)
        case 743: return 2025  // Frauen-EM 2025 (nächste 2029 – sobald API-Football sie führt, umstellen)
        default:  return APIConfig.currentSeason
        }
    }

    // Ligen mit echtem ligaübergreifendem Relegations-/Aufstiegs-Playoff
    static func hasRelegationPlayoff(leagueID: Int) -> Bool {
        let leagues: Set<Int> = [
            78,   // 1. Bundesliga
            79,   // 2. Bundesliga
            80,   // 3. Liga
            88,   // Eredivisie
            61,   // Ligue 1
            207,  // Super League (Schweiz)
            218,  // Österreich Liga
            94,   // Liga Portugal
            203,  // Süper Lig
            82    // 1. Frauen-Bundesliga
        ]
        return leagues.contains(leagueID)
    }

    // Qualifikationszone eines Ranges für eine bestimmte Liga
    static func qualificationZone(rank: Int, leagueID: Int) -> QualificationZone? {
        switch leagueID {
        case 78: // 1. Bundesliga
            switch rank {
            case 1...4:  return .championsLeague
            case 5...6:  return .europaLeague
            case 7:      return .conferenceLeague
            case 16:     return .relegationPlayoff
            case 17...18: return .relegation
            default:     return nil
            }
        case 79: // 2. Bundesliga
            switch rank {
            case 1...2:  return .promotion
            case 3:      return .promotionPlayoff
            case 16:     return .relegationPlayoff
            case 17...18: return .relegation
            default:     return nil
            }
        case 80: // 3. Liga
            switch rank {
            case 1...3:  return .promotion
            case 4:      return .promotionPlayoff
            case 17:     return .relegationPlayoff
            case 18...20: return .relegation
            default:     return nil
            }
        case 39: // Premier League
            switch rank {
            case 1...4:  return .championsLeague
            case 5:      return .europaLeague
            case 6:      return .conferenceLeague
            case 18...20: return .relegation
            default:     return nil
            }
        case 140: // La Liga
            switch rank {
            case 1...4:  return .championsLeague
            case 5...6:  return .europaLeague
            case 7:      return .conferenceLeague
            case 18...20: return .relegation
            default:     return nil
            }
        case 135: // Serie A
            switch rank {
            case 1...4:  return .championsLeague
            case 5...6:  return .europaLeague
            case 7:      return .conferenceLeague
            case 18...20: return .relegation
            default:     return nil
            }
        case 61: // Ligue 1
            switch rank {
            case 1...3:  return .championsLeague
            case 4...5:  return .europaLeague
            case 6:      return .conferenceLeague
            case 16:     return .relegationPlayoff
            case 17...18: return .relegation
            default:     return nil
            }
        case 203: // Süper Lig
            switch rank {
            case 1...2:  return .championsLeague
            case 3:      return .europaLeague
            case 4...5:  return .conferenceLeague
            case 16:     return .relegationPlayoff
            case 17...18: return .relegation
            default:     return nil
            }
        case 88: // Eredivisie
            switch rank {
            case 1:      return .championsLeague
            case 2...5:  return .europaLeague
            case 16...17: return .relegationPlayoff
            case 18:     return .relegation
            default:     return nil
            }
        case 94: // Liga Portugal
            switch rank {
            case 1...3:  return .championsLeague
            case 4...5:  return .europaLeague
            case 6:      return .conferenceLeague
            case 16:     return .relegationPlayoff
            case 17...18: return .relegation
            default:     return nil
            }
        case 207: // Super League (CH)
            switch rank {
            case 1:      return .championsLeague
            case 2...3:  return .europaLeague
            case 4:      return .conferenceLeague
            case 9:      return .relegationPlayoff
            case 10:     return .relegation
            default:     return nil
            }
        case 218: // Österreich Liga
            switch rank {
            case 1:      return .championsLeague
            case 2...3:  return .europaLeague
            case 4:      return .conferenceLeague
            case 10:     return .relegationPlayoff
            case 11...12: return .relegation
            default:     return nil
            }
        case 2, 3, 848: // Champions / Europa / Conference League — Ligaphase mit 36 Teams
            switch rank {
            case 1...8:   return .knockoutDirect     // direkt ins Achtelfinale
            case 9...24:  return .knockoutPlayoff    // Zwischenrunden-Playoffs
            case 25...36: return .eliminated
            default:      return nil
            }
        case 82: // 1. Frauen-Bundesliga
            switch rank {
            case 1...2:  return .championsLeague
            case 11...12: return .relegation
            default:     return nil
            }
        default:
            return nil
        }
    }

    // Gewünschte Anzeigereihenfolge: BL1/2/3 → Frauen-BL → DFB-Pokal → UCL/UEL/UECL →
    // Top-Ligen → weitere nationale → intl. Ligen → intl. Pokale → Nationalteams
    static func sortOrder(for name: String) -> Int {
        switch name {
        // Deutsche Ligen
        case "1. Bundesliga":            return 0
        case "2. Bundesliga":            return 1
        case "3. Liga":                  return 2
        case "1. Frauen-Bundesliga":     return 3
        case "DFB-Pokal":                return 4
        // Europäische Club-Wettbewerbe
        case "Champions League":         return 10
        case "Europa League":            return 11
        case "Conference League":        return 12
        // Internationale Ligen
        case "Premier League":           return 20
        case "La Liga":                  return 21
        case "Serie A":                  return 22
        case "Ligue 1":                  return 23
        case "Eredivisie":               return 24
        case "Liga Portugal":            return 25
        case "Super League":             return 26
        case "Süper Lig":                return 27
        case "Österreich Liga":          return 28
        case "MLS":                      return 30
        case "Saudi Pro League":         return 31
        // Internationale Pokale
        case "FA Cup":                   return 40
        case "Copa del Rey":             return 41
        case "Coppa Italia":             return 42
        case "Coupe de France":          return 43
        case "Frauen Champions League":  return 44
        // Nationalmannschaften
        case "Weltmeisterschaft":        return 50
        case "Europameisterschaft":      return 51
        // Rest
        case "Nations League":           return 60
        case "WM Qualifikation":         return 61
        case "EM Qualifikation":         return 62
        case "Frauen WM":                return 63
        case "Frauen EM":                return 64
        case "Relegation":               return 65
        default:                         return 99
        }
    }
}

// MARK: - Qualification Zones

enum QualificationZone: Hashable {
    case championsLeague
    case europaLeague
    case conferenceLeague
    case promotion
    case promotionPlayoff
    case relegationPlayoff
    case relegation
    // UEFA-Ligaphase (36 Teams): direkt weiter / Playoff-Runde / raus
    case knockoutDirect
    case knockoutPlayoff
    case eliminated

    var color: Color {
        switch self {
        case .championsLeague:   return Color(red: 0.1,  green: 0.46, blue: 0.9)
        case .europaLeague:      return Color(red: 1.0,  green: 0.47, blue: 0.0)
        case .conferenceLeague:  return Color(red: 0.0,  green: 0.70, blue: 0.48)
        case .promotion:         return Color(red: 0.0,  green: 0.70, blue: 0.48)
        case .promotionPlayoff:  return Color(red: 0.6,  green: 0.85, blue: 0.0)
        case .relegationPlayoff: return Color(red: 1.0,  green: 0.65, blue: 0.0)
        case .relegation:        return Color(red: 0.85, green: 0.20, blue: 0.2)
        case .knockoutDirect:    return Color(red: 0.0,  green: 0.70, blue: 0.48)
        case .knockoutPlayoff:   return Color(red: 1.0,  green: 0.65, blue: 0.0)
        case .eliminated:        return Color(red: 0.85, green: 0.20, blue: 0.2)
        }
    }

    var label: String {
        switch self {
        case .championsLeague:   return "Champions League"
        case .europaLeague:      return "Europa League"
        case .conferenceLeague:  return "Conference League"
        case .promotion:         return "Aufstieg"
        case .promotionPlayoff:  return "Aufstiegs-Playoff"
        case .relegationPlayoff: return "Relegations-Playoff"
        case .relegation:        return "Abstieg"
        case .knockoutDirect:    return "Achtelfinale"
        case .knockoutPlayoff:   return "Playoffs"
        case .eliminated:        return "Ausgeschieden"
        }
    }
}

// MARK: - ViewModel

@MainActor
class CommunityLeaguesViewModel: ObservableObject {
    @Published var openTipsPerLeague: [String: Int] = [:]
    @Published var liveLeagues: Set<String> = []
    @Published var openBonusTips: Int = 0

    private let api = APIFootballService()
    private let betManager = BetManager()

    func load(community: CommunityModel) async {
        guard let cid = community.id else { return }

        // Sofort den letzten bekannten Stand zeigen (kein Popping / kein Neuladen bei Rückkehr) —
        // die frischen Werte werden unten gebündelt EINMAL gesetzt.
        let cachedDetail = OpenTipsCache.shared.getDetail(for: cid)
        if let cachedDetail {
            openTipsPerLeague = cachedDetail.leagues
            openBonusTips = cachedDetail.bonus
        }
        // counts aus dem Cache vorbelegen → eine Liga, deren Fetch gerade leer/rate-limitiert ist,
        // behält ihren letzten bekannten Wert statt fälschlich auf 0/leer zu fallen.
        var counts: [String: Int] = cachedDetail?.leagues ?? [:]
        var live: Set<String> = []

        let bettedIds = await betManager.loadBets(communityId: cid)
        let liveStatuses: Set<String> = ["1H", "2H", "HT", "ET", "P", "LIVE"]
        let playoffKw = ["relegation", "playoff", "play-off", "barrage", "qualifying",
                         "promotion", "qualification", "playout", "maintien"]
        let intraLeaguePatterns = ["championship round", "relegation round",
                                   "championship group", "relegation group"]
        func isPlayoff(_ round: String, lid: Int = 0) -> Bool {
            // Nur Ligen mit echtem Relegations-Playoff filtern. UEFA-Quali/MLS/Saudi haben keine
            // auszuschließende Playoff-Runde → deren „Qualifying"/„Playoff"-Runden sind normale Tipprunden.
            guard lid != 0, LeagueMapper.hasRelegationPlayoff(leagueID: lid) else { return false }
            let lower = round.lowercased()
            if intraLeaguePatterns.contains(where: { lower.contains($0) }) { return false }
            return playoffKw.contains { lower.contains($0) }
        }
        func matchdayNum(_ round: String) -> Int {
            round.components(separatedBy: CharacterSet.decimalDigits.inverted)
                .compactMap { Int($0) }.last ?? 0
        }

        var playoffRoundsByLeagueId: [Int: Set<String>] = [:]
        var playoffMatchesByLeagueId: [Int: [MatchData]] = [:]

        for leagueName in community.activeLeagues {
            let lid = LeagueMapper.getID(for: leagueName)
            guard lid != 9999 else { continue }
            let max = LeagueMapper.getMaxMatchday(for: leagueName)
            let result = await api.determineDisplayRoundWithMatches(for: lid, maxMatchday: max)

            // Gegateter Wettbewerb (UEFA-Quali / Pokal-Vorrunde) ohne tippbare Hauptrunde → das Gate in
            // _computeDisplayRound liefert einen LEEREN Rundennamen. Autoritativ 0 setzen (NICHT den stale
            // Cache-Seed behalten). Nur der Gate-Pfad erzeugt ""; Fallbacks liefern immer einen echten Namen.
            if result.round.isEmpty {
                counts[leagueName] = 0
                openTipsPerLeague = counts   // progressiv
                continue
            }

            func isEffectivelyPlayoff(_ r: String) -> Bool {
                // Liga ohne echten Relegations-Playoff (UEFA-Quali/MLS/Saudi) → keine auszuschließende Runde.
                guard LeagueMapper.hasRelegationPlayoff(leagueID: lid) else { return false }
                let lower = r.lowercased()
                if intraLeaguePatterns.contains(where: { lower.contains($0) }) { return false }
                return isPlayoff(r, lid: lid) || (max > 0 && matchdayNum(r) > max)
            }
            var classifiedPlayoffRounds: Set<String> = []
            if max > 0 && LeagueMapper.hasRelegationPlayoff(leagueID: lid) {
                let allRounds = await api.fetchAllRounds(for: lid)
                let (_, rawPlayoff) = api.classifyRounds(allRounds, maxMatchday: max)
                let intra = ["championship round", "championship group", "relegation group"]
                for r in rawPlayoff where !intra.contains(where: { r.lowercased().contains($0) }) {
                    classifiedPlayoffRounds.insert(r)
                }
                if !classifiedPlayoffRounds.isEmpty {
                    playoffRoundsByLeagueId[lid] = classifiedPlayoffRounds
                }
            }
            func isRelegationOrPlayoff(_ r: String) -> Bool {
                classifiedPlayoffRounds.contains(r) || isEffectivelyPlayoff(r)
            }
            let allMatchesArePlayoff = !result.matches.isEmpty &&
                result.matches.allSatisfy { isRelegationOrPlayoff($0.league.round ?? result.round) }
            guard !isRelegationOrPlayoff(result.round) && !allMatchesArePlayoff else {
                counts[leagueName] = 0
                if LeagueMapper.hasRelegationPlayoff(leagueID: lid) {
                    playoffMatchesByLeagueId[lid] = result.matches
                }
                openTipsPerLeague = counts   // progressiv
                continue
            }

            // Veraltete NS-Fixtures (Status NS, aber Anpfiff > 3h her — alte Saison / nicht aktualisiert)
            // nicht als offen zählen, damit Detail-Zahl == Übersicht bleibt (keine Fluktuation).
            let staleCutoff = Date().addingTimeInterval(-3 * 3600)
            let isoFmt = ISO8601DateFormatter()
            let open = result.matches.filter { m in
                guard ["NS", "TBD"].contains(m.fixture.status.short),
                      !bettedIds.contains(m.fixture.id),
                      community.includes(m, leagueName: leagueName),
                      !isRelegationOrPlayoff(m.league.round ?? "") else { return false }
                if let ko = isoFmt.date(from: m.fixture.date), ko < staleCutoff { return false }
                return true
            }.count
            // Nur bei echten Fetch-Daten überschreiben — sonst (leerer/rate-limitierter Fetch) den
            // letzten bekannten Wert aus dem Cache-Seed behalten statt fälschlich auf 0 zu fallen.
            if !result.matches.isEmpty {
                counts[leagueName] = open
            }

            if result.matches.contains(where: { liveStatuses.contains($0.fixture.status.short) }) {
                live.insert(leagueName)
            }
            // Progressiv: Zähler + Live-Badge dieser Liga sofort sichtbar machen, statt alle erst
            // am Ende gebündelt (sonst „erst leer, dann nach 10–30 s alles auf einmal").
            openTipsPerLeague = counts
            liveLeagues = live
        }

        if community.activeLeagues.contains("Relegation") {
            var relegationOpen = 0
            for leagueName in community.activeLeagues {
                let rLid = LeagueMapper.getID(for: leagueName)
                guard rLid != 9999, LeagueMapper.hasRelegationPlayoff(leagueID: rLid) else { continue }
                let cached = playoffMatchesByLeagueId[rLid] ?? []
                if !cached.isEmpty {
                    relegationOpen += cached.filter {
                        ["NS", "TBD"].contains($0.fixture.status.short) && !bettedIds.contains($0.fixture.id)
                    }.count
                } else {
                    let dateFmt = DateFormatter(); dateFmt.dateFormat = "yyyy-MM-dd"
                    let fromStr = dateFmt.string(from: Date().addingTimeInterval(-21 * 86400))
                    let toStr   = dateFmt.string(from: Date().addingTimeInterval( 21 * 86400))
                    let fetched = await api.fetchMatchesByDateRange(for: rLid, from: fromStr, to: toStr)
                    let knownRounds = playoffRoundsByLeagueId[rLid]
                    let maxMd = LeagueMapper.getMaxMatchday(for: leagueName)
                    relegationOpen += fetched.filter { m in
                        guard ["NS", "TBD"].contains(m.fixture.status.short),
                              !bettedIds.contains(m.fixture.id) else { return false }
                        let round = m.league.round ?? ""
                        if let known = knownRounds, !known.isEmpty { return known.contains(round) }
                        if maxMd > 0 {
                            let num = round.components(separatedBy: CharacterSet.decimalDigits.inverted)
                                .compactMap { Int($0) }.last ?? 0
                            if num > maxMd { return true }
                        }
                        return playoffKw.contains { round.lowercased().contains($0) }
                    }.count
                }
            }
            counts["Relegation"] = relegationOpen
        }

        // Bonus-Tipps zählen (nur für Ligen mit offener Bonus-Freischaltung)
        var bonusCount = 0
        if let myId = Auth.auth().currentUser?.uid {
            let bonusManager = BonusBetManager()
            let answers = await bonusManager.loadBonusAnswers(communityId: cid, userId: myId)
            for leagueName in community.activeLeagues where LeagueMapper.getID(for: leagueName) != 9999 {
                let lid = LeagueMapper.getID(for: leagueName)
                let maxMd = LeagueMapper.getMaxMatchday(for: leagueName)
                // Bonus nur zählen, wenn die Bonus-Freischaltung offen ist — DIESELBE Quelle wie die
                // Bonus-Sperre (bonusLockedCached), sonst Zähler ≠ tatsächlich editierbare Ligen.
                let bonusUnlocked = !(await api.bonusLockedCached(leagueID: lid, maxMatchday: maxMd))
                guard bonusUnlocked else { continue }
                let activeCatSet = community.activeBonusCats(for: leagueName)
                let cats = bonusCategoriesForLeague(leagueName, activeCategorySet: activeCatSet)
                bonusCount += cats.filter { (answers["\(leagueName)|\($0)"] ?? "").isEmpty }.count
            }
        }

        // Frische Werte gebündelt EINMAL setzen (kein Popping) + für sofortiges Anzeigen beim nächsten
        // Öffnen cachen.
        openTipsPerLeague = counts
        liveLeagues = live
        openBonusTips = bonusCount
        OpenTipsCache.shared.storeDetail(OpenTipsDetail(leagues: counts, bonus: bonusCount), for: cid)
    }
}

// MARK: - View

struct CommunityLeaguesView: View {
    let community: CommunityModel
    @Environment(\.dismiss) var dismiss
    @StateObject private var vm = CommunityLeaguesViewModel()
    @State private var showBonusTipp = false

    var body: some View {
        ZStack {
            Color.oneKickBlack.ignoresSafeArea()

            VStack(spacing: 0) {
                // HEADER
                HStack {
                    Button(action: { dismiss() }) {
                        Image(systemName: "chevron.left")
                            .font(.title3.bold()).foregroundColor(.white)
                            .frame(width: 40, height: 40).background(Color.oneKickDarkGray).clipShape(Circle())
                    }
                    Spacer()
                    VStack(spacing: 2) {
                        Text(community.name).font(.headline).bold().foregroundColor(.white)
                        Text(LanguageManager.shared.t("commLeagues.chooseCompetition")).font(.caption).foregroundColor(.gray)
                    }
                    Spacer()
                    Color.clear.frame(width: 40, height: 40)
                }
                .padding(.horizontal).padding(.top, 10).padding(.bottom, 30)

                // LIGEN LISTE
                ScrollView {
                    VStack(spacing: 15) {
                        ForEach(community.activeLeagues.sorted { LeagueMapper.sortOrder(for: $0) < LeagueMapper.sortOrder(for: $1) }, id: \.self) { leagueName in
                            let leagueID    = LeagueMapper.getID(for: leagueName)
                            let maxMatchday = LeagueMapper.getMaxMatchday(for: leagueName)
                            let openCount   = vm.openTipsPerLeague[leagueName]
                            let isLive      = vm.liveLeagues.contains(leagueName)

                            NavigationLink(destination: LeagueBettingView(
                                community: community,
                                leagueID: leagueID,
                                leagueName: leagueName,
                                maxMatchday: maxMatchday
                            )) {
                                HStack(spacing: 10) {
                                    Text(leagueName)
                                        .font(.headline)
                                        .foregroundColor(.white)
                                        .lineLimit(1)

                                    Spacer()

                                    if isLive {
                                        LiveBadge()
                                    }

                                    if let count = openCount, count > 0 {
                                        OpenTipsBadge(count: count)
                                    }

                                    Image(systemName: "chevron.right")
                                        .foregroundColor(.gray)
                                        .font(.caption.bold())
                                }
                                .padding()
                                .background(Color.oneKickDarkGray)
                                .cornerRadius(16)
                            }
                            .buttonStyle(.plain)
                        }

                        // BONUS TIPPS
                        Button(action: {
                            HapticManager.instance.impact(style: .medium)
                            showBonusTipp = true
                        }) {
                            HStack(spacing: 12) {
                                Image(systemName: "star.circle.fill")
                                    .font(.system(size: 20))
                                    .foregroundColor(.oneKickNeon)
                                    .frame(width: 36, height: 36)
                                    .background(Color.oneKickNeon.opacity(0.1))
                                    .clipShape(Circle())

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(LanguageManager.shared.t("bonusTipp.title"))
                                        .font(.headline).foregroundColor(.white)
                                    Text(LanguageManager.shared.t("commLeagues.bonusSubtitle"))
                                        .font(.caption).foregroundColor(.gray)
                                }

                                Spacer()

                                if vm.openBonusTips > 0 {
                                    OpenTipsBadge(count: vm.openBonusTips)
                                }

                                Image(systemName: "chevron.right")
                                    .foregroundColor(.gray).font(.caption.bold())
                            }
                            .padding()
                            .background(Color.oneKickNeon.opacity(0.06))
                            .cornerRadius(16)
                            .overlay(
                                RoundedRectangle(cornerRadius: 16)
                                    .stroke(Color.oneKickNeon.opacity(0.25), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal)
                }
            }
        }
        .navigationBarHidden(true)
        .task { await vm.load(community: community) }
        .sheet(isPresented: $showBonusTipp) {
            BonusTippView(community: community)
        }
    }
}
