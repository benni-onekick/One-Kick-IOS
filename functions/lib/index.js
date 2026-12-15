"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.runLeagueInsights = exports.publishLeagueInsights = exports.publishLiveScores = exports.updateLiveActivities = exports.backfillBonusCorrectAnswers = exports.recomputeBonusCorrectAnswers = exports.onCommunityScoringChanged = exports.applyScoringResets = exports.recomputeCommunityScore = exports.backfillCommunityScores = exports.recomputeCommunityScores = exports.recomputeGlobalScores = exports.onNewChatMessage = exports.newsProxy = exports.footballProxy = void 0;
const functions = require("firebase-functions/v1");
const admin = require("firebase-admin");
const https_1 = require("firebase-functions/v2/https");
const wmSquads_1 = require("./wmSquads");
admin.initializeApp();
const db = admin.firestore();
const REGION = "europe-west1";
// Prüft das Firebase-ID-Token aus dem Authorization-Header (Bearer).
// Nur eingeloggte App-Nutzer dürfen die Proxys verwenden.
async function isAuthorized(req) {
    const header = req.headers.authorization;
    const token = (header === null || header === void 0 ? void 0 : header.startsWith("Bearer ")) ? header.substring(7) : null;
    if (!token)
        return false;
    try {
        await admin.auth().verifyIdToken(token);
        return true;
    }
    catch (_a) {
        return false;
    }
}
// App Check: Nachweis, dass die Anfrage aus der echten App kommt (App Attest).
// Rollout in zwei Stufen: solange ENFORCE_APP_CHECK = false, werden fehlende/ungültige Tokens nur
// geloggt (ältere App-Builds senden noch keins). Erst wenn minBuild in config/app auf den ersten
// Build mit App Check steht und die Logs sauber sind, auf true stellen und neu deployen.
const ENFORCE_APP_CHECK = true;
async function passesAppCheck(req, fn) {
    const token = req.header("X-Firebase-AppCheck");
    let valid = false;
    if (token) {
        try {
            await admin.appCheck().verifyToken(token);
            valid = true;
        }
        catch (_a) {
            valid = false;
        }
    }
    if (!valid) {
        functions.logger.warn("app_check_failed", { fn, hasToken: !!token, enforced: ENFORCE_APP_CHECK });
    }
    return valid || !ENFORCE_APP_CHECK;
}
// Upstream-Abruf mit Retry: api-sports drosselt bei Bursts kurzzeitig pro IP (429) oder
// liefert vereinzelt 5xx. Ohne Retry würde der Client leere Daten sehen → Ligen fallen weg.
// GETs sind idempotent, daher unbedenklich. Timeout via AbortController, damit ein hängender
// Upstream die (Gen1) Instanz nicht bis zum Function-Timeout blockiert.
async function fetchUpstreamWithRetry(url) {
    var _a;
    let last = { status: 502, body: JSON.stringify({ error: "upstream_failed" }) };
    for (let attempt = 0; attempt < 3; attempt++) {
        const controller = new AbortController();
        const timer = setTimeout(() => controller.abort(), 12000);
        try {
            const upstream = await fetch(url, {
                headers: { "x-apisports-key": (_a = process.env.API_FOOTBALL_KEY) !== null && _a !== void 0 ? _a : "" },
                signal: controller.signal,
            });
            const body = await upstream.text();
            last = { status: upstream.status, body };
            // Nur bei transienten Fehlern erneut versuchen; alles andere sofort durchreichen.
            if (!(upstream.status === 429 || upstream.status >= 500))
                return last;
        }
        catch (_b) {
            last = { status: 502, body: JSON.stringify({ error: "upstream_failed" }) };
        }
        finally {
            clearTimeout(timer);
        }
        if (attempt < 2) {
            await new Promise((r) => setTimeout(r, attempt === 0 ? 400 : 1000));
        }
    }
    return last;
}
const proxyCache = new Map();
const inFlight = new Map();
const MAX_CACHE_CHARS = 150000000;
let cacheChars = 0;
function ttlSeconds(path, params) {
    if (params.has("live"))
        return 15;
    switch (path) {
        case "/fixtures/rounds": return 6 * 3600;
        case "/teams":
        case "/players/squads":
        case "/players": return 6 * 3600;
        case "/players/topscorers":
        case "/players/topassists":
        case "/players/topyellowcards":
        case "/players/topredcards": return 6 * 3600;
        case "/standings": return 10 * 60;
        case "/odds":
        case "/injuries": return 30 * 60;
        case "/fixtures/lineups": return 5 * 60;
        case "/fixtures/events":
        case "/fixtures/statistics":
        case "/fixtures/players": return 30;
        case "/fixtures": return params.has("id") || params.has("ids") ? 20 : 30;
        default: return 30;
    }
}
function isCacheable(status, body) {
    if (status !== 200)
        return false;
    try {
        const errors = JSON.parse(body).errors;
        if (Array.isArray(errors))
            return errors.length === 0;
        return !errors || Object.keys(errors).length === 0;
    }
    catch (_a) {
        return false;
    }
}
function storeInCache(key, entry) {
    const old = proxyCache.get(key);
    if (old)
        cacheChars -= old.body.length;
    proxyCache.set(key, entry);
    cacheChars += entry.body.length;
    // Älteste Einträge zuerst verwerfen (Map hält die Einfügereihenfolge).
    for (const [k, v] of proxyCache) {
        if (cacheChars <= MAX_CACHE_CHARS)
            break;
        proxyCache.delete(k);
        cacheChars -= v.body.length;
    }
}
// Proxy für API-Football (api-sports.io). Der API-Key liegt serverseitig als Secret,
// nie im App-Binary. Die App ruft …/footballProxy/<endpoint>?<query> mit Firebase-ID-Token.
// 2nd Gen mit concurrency: eine Instanz bedient alle parallelen Requests einer App gleichzeitig,
// statt pro Request eine eigene (Gen1-)Instanz kalt zu starten. Der Cache wird so auch geteilt.
exports.footballProxy = (0, https_1.onRequest)({
    region: REGION,
    secrets: ["API_FOOTBALL_KEY"],
    minInstances: 0,
    maxInstances: 10,
    concurrency: 80,
    cpu: 1,
    memory: "512MiB",
    timeoutSeconds: 60,
}, async (req, res) => {
    if (!(await isAuthorized(req)) || !(await passesAppCheck(req, "footballProxy"))) {
        res.status(401).json({ error: "unauthorized" });
        return;
    }
    // Je nach Aufruf-URL (cloudfunctions.net vs. run.app) steht der Funktionsname noch im Pfad.
    const path = req.path.replace(/^\/footballProxy(?=\/|$)/, "") || "/";
    const params = new URLSearchParams(req.query);
    params.sort();
    const query = params.toString();
    const key = `${path}?${query}`;
    const now = Date.now();
    const hit = proxyCache.get(key);
    if (hit && hit.expires > now) {
        res.status(hit.status).type("application/json").send(hit.body);
        return;
    }
    let pending = inFlight.get(key);
    if (!pending) {
        const url = `https://v3.football.api-sports.io${path}${query ? "?" + query : ""}`;
        pending = fetchUpstreamWithRetry(url).finally(() => inFlight.delete(key));
        inFlight.set(key, pending);
    }
    const { status, body } = await pending;
    if (isCacheable(status, body)) {
        storeInCache(key, { status, body, expires: Date.now() + ttlSeconds(path, params) * 1000 });
    }
    res.status(status).type("application/json").send(body);
});
// Proxy für NewsData.io. apikey wird serverseitig angehängt.
// App ruft …/newsProxy?<query> (z.B. q, language) mit Firebase-ID-Token.
exports.newsProxy = functions
    .region(REGION)
    // minInstances: 0 — News werden seltener geöffnet, ein Kaltstart ist hier vertretbar (spart ~15 €/Monat).
    .runWith({ secrets: ["NEWS_API_KEY"], minInstances: 0, maxInstances: 10, memory: "512MB" })
    .https.onRequest(async (req, res) => {
    var _a;
    if (!(await isAuthorized(req)) || !(await passesAppCheck(req, "newsProxy"))) {
        res.status(401).json({ error: "unauthorized" });
        return;
    }
    const params = new URLSearchParams(req.query);
    params.set("apikey", (_a = process.env.NEWS_API_KEY) !== null && _a !== void 0 ? _a : "");
    const url = `https://newsdata.io/api/1/latest?${params.toString()}`;
    try {
        const upstream = await fetch(url);
        const body = await upstream.text();
        res.status(upstream.status).type("application/json").send(body);
    }
    catch (_b) {
        res.status(502).json({ error: "upstream_failed" });
    }
});
// Wird ausgelöst wenn eine neue Chat-Nachricht geschrieben wird.
// Sendet eine FCM Push-Notification an alle anderen Community-Mitglieder.
exports.onNewChatMessage = functions
    .region("europe-west1")
    .firestore.document("communities/{communityId}/messages/{messageId}")
    .onCreate(async (snap, context) => {
    var _a, _b, _c, _d;
    const msg = snap.data();
    // Poll-Nachrichten überspringen (kein Text)
    if (msg.type === "poll")
        return null;
    const communityId = context.params.communityId;
    const senderId = msg.userId;
    const senderName = msg.displayName || "Unbekannt";
    const text = msg.text || "";
    // Community laden (Name + Mitgliederliste)
    const communityDoc = await db.collection("communities").doc(communityId).get();
    if (!communityDoc.exists)
        return null;
    const memberIds = (_b = (_a = communityDoc.data()) === null || _a === void 0 ? void 0 : _a.memberIds) !== null && _b !== void 0 ? _b : [];
    const communityName = (_d = (_c = communityDoc.data()) === null || _c === void 0 ? void 0 : _c.name) !== null && _d !== void 0 ? _d : "One Kick";
    // FCM-Tokens aller Mitglieder außer Absender laden — ohne Mitglieder, die den Absender blockiert haben
    const recipients = memberIds.filter((uid) => uid !== senderId);
    const tokenPromises = recipients.map(async (uid) => {
        var _a;
        const userRef = db.collection("users").doc(uid);
        const [userDoc, blocked] = await Promise.all([
            userRef.get(),
            userRef.collection("blockedUsers").doc(senderId).get(),
        ]);
        if (blocked.exists)
            return undefined;
        return (_a = userDoc.data()) === null || _a === void 0 ? void 0 : _a.fcmToken;
    });
    const rawTokens = await Promise.all(tokenPromises);
    const tokens = rawTokens.filter((t) => !!t);
    if (tokens.length === 0)
        return null;
    const body = text.length > 100 ? text.substring(0, 97) + "…" : text;
    // FCM Multicast senden
    const response = await admin.messaging().sendEachForMulticast({
        tokens,
        notification: {
            title: `${communityName} · ${senderName}`,
            body,
        },
        data: { communityId },
        apns: {
            payload: { aps: { sound: "default", badge: 1 } },
        },
        android: {
            notification: { sound: "default" },
        },
    });
    // Ungültige Tokens aufräumen
    const failedTokens = [];
    response.responses.forEach((resp, idx) => {
        var _a;
        if (!resp.success) {
            const code = (_a = resp.error) === null || _a === void 0 ? void 0 : _a.code;
            if (code === "messaging/invalid-registration-token" ||
                code === "messaging/registration-token-not-registered") {
                failedTokens.push(tokens[idx]);
            }
        }
    });
    if (failedTokens.length > 0) {
        // Ungültige Tokens aus Firestore löschen
        const cleanupPromises = recipients
            .filter((_, idx) => failedTokens.includes(tokens[idx]))
            .map((uid) => db.collection("users").doc(uid).update({ fcmToken: admin.firestore.FieldValue.delete() }));
        await Promise.all(cleanupPromises);
    }
    return null;
});
// ─────────────────────────────────────────────────────────────────────────────
// GLOBALE COMMUNITY – Server-seitiges Scoring
// Berechnet die Punkte aller Tipper jeder globalen Liga zentral aus ihren Tipps
// (globalCommunityBets) + Spielergebnissen (API-Football) und schreibt sie nach
// globalCommunityPoints/{leagueKey}/scores/{uid}. Dadurch ist die Rangliste für
// alle frisch & korrekt, unabhängig davon, ob ein Nutzer die App öffnet.
// ─────────────────────────────────────────────────────────────────────────────
const FINISHED_STATUSES = new Set(["FT", "AET", "PEN", "AWD", "WO"]);
const CURRENT_SEASON = 2026; // = Spielzeit 2026/27 (spiegelt APIConfig.currentSeason)
// Frische Saison: nur Tipps ab Saisonstart zählen (Stichtag 1. Juni des Saison-Jahres).
// Alte 2025/26-Klub-Tipps (kickoff davor) fallen aus der Rangliste → Reset auf 0, non-destruktiv.
// 1. Juni statt 1. Juli, damit die laufende WM 2026 (ab 11. Juni) KOMPLETT zählt (Gruppe + K.o.)
// und nicht mittendrin zerschnitten wird; die alte Klub-Saison endet ~Ende Mai und fällt sauber raus.
const SEASON_START_MS = Date.UTC(CURRENT_SEASON, 5, 1); // 2026-06-01T00:00:00Z
// kickoff (Firestore Timestamp / Zahl / ISO-String) → Millis; null wenn nicht bestimmbar.
function kickoffMs(v) {
    if (v && typeof v.toMillis === "function")
        return v.toMillis();
    if (v && typeof v._seconds === "number")
        return v._seconds * 1000;
    if (typeof v === "number")
        return v > 1e12 ? v : v * 1000; // ms bzw. Sekunden
    if (typeof v === "string") {
        const t = Date.parse(v);
        return Number.isFinite(t) ? t : null;
    }
    return null;
}
// True, wenn der Tipp zur aktuellen Saison gehört (kickoff ab Stichtag). Fehlt kickoff → nicht werten.
function isCurrentSeasonBet(kickoff) {
    const ms = kickoffMs(kickoff);
    return ms !== null && ms >= SEASON_START_MS;
}
// Liga-Name → Firestore-sicherer Schlüssel (identisch zu GlobalBetManager.leagueKey).
function leagueKeyFor(name) {
    return name.replace(/\//g, "_").replace(/ /g, "_").toLowerCase();
}
// Season je Liga-ID (spiegelt LeagueMapper.getSeason).
function seasonFor(leagueId) {
    switch (leagueId) {
        case 253: return 2026; // MLS (Kalenderjahr; ab Jan 2027 → 2027)
        case 1: return 2026; // Weltmeisterschaft 2026
        case 4: return 2028; // Männer-EM 2028
        case 8: return 2027; // Frauen-WM 2027
        case 743: return 2025; // Frauen-EM 2025 (nächste 2029)
        default: return CURRENT_SEASON;
    }
}
// In der globalen Community wählbare Ligen (Name → API-League-ID), gespiegelt aus LeagueMapper.
const GLOBAL_LEAGUES = [
    { name: "1. Bundesliga", id: 78 },
    { name: "2. Bundesliga", id: 79 },
    { name: "3. Liga", id: 80 },
    { name: "DFB-Pokal", id: 81 },
    { name: "Champions League", id: 2 },
    { name: "Europa League", id: 3 },
    { name: "Conference League", id: 848 },
    { name: "Premier League", id: 39 },
    { name: "La Liga", id: 140 },
    { name: "Serie A", id: 135 },
    { name: "Ligue 1", id: 61 },
    { name: "Eredivisie", id: 88 },
    { name: "Liga Portugal", id: 94 },
    { name: "Super League", id: 207 },
    { name: "Süper Lig", id: 203 },
    { name: "MLS", id: 253 },
    { name: "Saudi Pro League", id: 307 },
    { name: "Weltmeisterschaft", id: 1 },
    { name: "Europameisterschaft", id: 4 },
    { name: "Nations League", id: 5 },
    { name: "1. Frauen-Bundesliga", id: 82 },
    { name: "Frauen Champions League", id: 525 },
];
const LEAGUE_BY_KEY = {};
for (const l of GLOBAL_LEAGUES) {
    LEAGUE_BY_KEY[leagueKeyFor(l.name)] = { id: l.id, season: seasonFor(l.id) };
}
// Standard-Punkte: +1 Heim, +1 Auswärts, +2 Tordifferenz, +3 Tendenz (spiegelt calcPoints in Swift).
function calcPoints(tipH, tipA, resH, resA) {
    let p = 0;
    if (tipH === resH)
        p += 1;
    if (tipA === resA)
        p += 1;
    const td = tipH - tipA;
    const rd = resH - resA;
    if (td === rd)
        p += 2;
    const sign = (x) => (x > 0 ? 1 : x < 0 ? -1 : 0);
    if (sign(td) === sign(rd))
        p += 3;
    return p;
}
// Beendete Spiele einer Liga/Saison laden (paginiert) → fixtureId → (home, away).
// Spieltag-Infos je Liga (vom letzten fetchFinishedResults): Runde → Anzahl Spiele / beendet / letzter Anpfiff,
// und Fixture → Runde/Anpfiff. Grundlage für Spieltags- und Wochensieger.
const roundInfoByLeague = new Map();
const fixtureMetaByLeague = new Map();
async function fetchFinishedResults(leagueId, season, apiKey) {
    var _a, _b, _c, _d, _e, _f, _g, _h, _j, _k, _l, _m;
    const results = new Map();
    // KEIN &page: api-sports lehnt den page-Parameter auf /fixtures ab (HTTP 200 + errors + leere response).
    // league+season liefert ohnehin alle Spiele in EINER Antwort (paging.total = 1).
    const url = `https://v3.football.api-sports.io/fixtures?league=${leagueId}&season=${season}`;
    let data;
    try {
        const resp = await fetch(url, { headers: { "x-apisports-key": apiKey } });
        if (!resp.ok)
            return results;
        data = await resp.json();
    }
    catch (e) {
        console.error(`fetchFinishedResults league=${leagueId}: ${e}`);
        return results;
    }
    const rounds = new Map();
    const meta = new Map();
    for (const item of ((_a = data === null || data === void 0 ? void 0 : data.response) !== null && _a !== void 0 ? _a : [])) {
        const short = (_c = (_b = item === null || item === void 0 ? void 0 : item.fixture) === null || _b === void 0 ? void 0 : _b.status) === null || _c === void 0 ? void 0 : _c.short;
        const id = (_d = item === null || item === void 0 ? void 0 : item.fixture) === null || _d === void 0 ? void 0 : _d.id;
        const h = (_e = item === null || item === void 0 ? void 0 : item.goals) === null || _e === void 0 ? void 0 : _e.home;
        const a = (_f = item === null || item === void 0 ? void 0 : item.goals) === null || _f === void 0 ? void 0 : _f.away;
        const round = typeof ((_g = item === null || item === void 0 ? void 0 : item.league) === null || _g === void 0 ? void 0 : _g.round) === "string" ? item.league.round : "";
        const kickoff = ((_j = (_h = item === null || item === void 0 ? void 0 : item.fixture) === null || _h === void 0 ? void 0 : _h.timestamp) !== null && _j !== void 0 ? _j : 0) * 1000;
        if (round && typeof id === "number" && !["PST", "CANC", "ABD"].includes(short)) {
            const r = (_k = rounds.get(round)) !== null && _k !== void 0 ? _k : { total: 0, finished: 0, lastKickoff: 0 };
            r.total++;
            if (FINISHED_STATUSES.has(short))
                r.finished++;
            r.lastKickoff = Math.max(r.lastKickoff, kickoff);
            rounds.set(round, r);
            meta.set(id, { round, kickoff });
        }
        if (FINISHED_STATUSES.has(short) &&
            typeof id === "number" && typeof h === "number" && typeof a === "number") {
            results.set(id, { h, a });
        }
    }
    if (((_m = (_l = data === null || data === void 0 ? void 0 : data.paging) === null || _l === void 0 ? void 0 : _l.total) !== null && _m !== void 0 ? _m : 1) > 1) {
        console.warn(`fetchFinishedResults league=${leagueId}: paging.total=${data.paging.total} (>1) – ungepaginiert`);
    }
    if (rounds.size > 0) {
        roundInfoByLeague.set(leagueId, rounds);
        fixtureMetaByLeague.set(leagueId, meta);
    }
    return results;
}
function toInt(v) {
    if (typeof v === "number" && Number.isFinite(v))
        return Math.trunc(v);
    if (typeof v === "string") {
        const n = parseInt(v, 10);
        return Number.isFinite(n) ? n : null;
    }
    return null;
}
// Beendete Fixtures direkt per ID laden (/fixtures?ids=a-b-c, 20er-Batches) — spiegelt den
// Client-Supplement `fetchFixturesByIds`. Deckt getippte Fixtures ab, die die league/season-Abfrage
// nicht zurückgibt → verhindert zu niedrige Scores. Rückgabe nur für beendete Spiele (inkl. leagueId).
async function fetchFinishedByIds(ids, apiKey) {
    var _a, _b, _c, _d, _e, _f, _g;
    const out = new Map();
    for (let i = 0; i < ids.length; i += 20) {
        const slice = ids.slice(i, i + 20);
        const url = `https://v3.football.api-sports.io/fixtures?ids=${slice.join("-")}`;
        let data;
        try {
            const resp = await fetch(url, { headers: { "x-apisports-key": apiKey } });
            if (!resp.ok)
                continue;
            data = await resp.json();
        }
        catch (e) {
            console.error(`fetchFinishedByIds batch ${i}: ${e}`);
            continue;
        }
        for (const item of ((_a = data === null || data === void 0 ? void 0 : data.response) !== null && _a !== void 0 ? _a : [])) {
            const short = (_c = (_b = item === null || item === void 0 ? void 0 : item.fixture) === null || _b === void 0 ? void 0 : _b.status) === null || _c === void 0 ? void 0 : _c.short;
            const id = (_d = item === null || item === void 0 ? void 0 : item.fixture) === null || _d === void 0 ? void 0 : _d.id;
            const h = (_e = item === null || item === void 0 ? void 0 : item.goals) === null || _e === void 0 ? void 0 : _e.home;
            const a = (_f = item === null || item === void 0 ? void 0 : item.goals) === null || _f === void 0 ? void 0 : _f.away;
            const leagueId = (_g = item === null || item === void 0 ? void 0 : item.league) === null || _g === void 0 ? void 0 : _g.id;
            if (FINISHED_STATUSES.has(short) &&
                typeof id === "number" && typeof h === "number" &&
                typeof a === "number" && typeof leagueId === "number") {
                out.set(id, { h, a, leagueId });
            }
        }
    }
    return out;
}
exports.recomputeGlobalScores = functions
    .region(REGION)
    .runWith({ secrets: ["API_FOOTBALL_KEY"], timeoutSeconds: 540, memory: "512MB" })
    .pubsub.schedule("every 30 minutes")
    .timeZone("Europe/Berlin")
    .onRun(async () => {
    var _a, _b, _c;
    const apiKey = (_a = process.env.API_FOOTBALL_KEY) !== null && _a !== void 0 ? _a : "";
    const leagueDocs = await db.collection("globalCommunityBets").listDocuments();
    for (const leagueRef of leagueDocs) {
        const key = leagueRef.id;
        const map = LEAGUE_BY_KEY[key];
        if (!map) {
            console.warn(`recomputeGlobalScores: no league mapping for "${key}" – skipped`);
            continue;
        }
        const results = await fetchFinishedResults(map.id, map.season, apiKey);
        const betsSnap = await leagueRef.collection("bets").get();
        const totals = new Map();
        const meta = new Map();
        for (const doc of betsSnap.docs) {
            const d = doc.data();
            let uid = typeof d.userId === "string" && d.userId ? d.userId : "";
            if (!uid) {
                // Fallback: Doc-ID hat das Muster "{fixtureId}_{uid}"
                const parts = doc.id.split("_");
                uid = parts.length > 1 ? parts.slice(1).join("_") : "";
            }
            if (!uid)
                continue;
            const fid = toInt(d.fixtureId);
            const h = toInt(d.homeGoals);
            const a = toInt(d.awayGoals);
            if (fid === null || h === null || a === null)
                continue;
            if (!meta.has(uid)) {
                meta.set(uid, {
                    displayName: typeof d.displayName === "string" ? d.displayName : undefined,
                    photoBase64: typeof d.photoBase64 === "string" ? d.photoBase64 : undefined,
                });
            }
            const res = results.get(fid);
            if (res)
                totals.set(uid, ((_b = totals.get(uid)) !== null && _b !== void 0 ? _b : 0) + calcPoints(h, a, res.h, res.a));
        }
        // Scores für JEDEN Tipper schreiben (auch 0), gebatcht.
        const scoresCol = db.collection("globalCommunityPoints").doc(key).collection("scores");
        let batch = db.batch();
        let pending = 0;
        let written = 0;
        for (const [uid, m] of meta) {
            const data = {
                points: (_c = totals.get(uid)) !== null && _c !== void 0 ? _c : 0,
                updatedAt: admin.firestore.FieldValue.serverTimestamp(),
            };
            if (m.displayName)
                data.displayName = m.displayName;
            if (m.photoBase64)
                data.photoBase64 = m.photoBase64;
            batch.set(scoresCol.doc(uid), data, { merge: true });
            pending++;
            written++;
            if (pending >= 450) {
                await batch.commit();
                batch = db.batch();
                pending = 0;
            }
        }
        if (pending > 0)
            await batch.commit();
        console.log(`recomputeGlobalScores "${key}": tippers=${meta.size} results=${results.size} scoresWritten=${written}`);
    }
    return null;
});
// ─────────────────────────────────────────────────────────────────────────────
// COMMUNITY – Server-seitiges Match-Scoring
// Berechnet die Match-Punkte (OHNE Bonus) jedes Tippers einer Community zentral aus
// communities/{cid}/bets + Spielergebnissen (API-Football) und schreibt sie nach
// communities/{cid}/scores/{uid}.matchPoints. Der Client liest diese Werte autoritativ,
// sodass die Rangliste geräteübergreifend identisch ist (behebt eingefrorene
// MatchdayPointsCache-Werte, die einzelne Nutzer sich selbst zu hoch zeigten).
// Bonus-Punkte bleiben clientseitig (deterministisch, keine Divergenzquelle).
// ─────────────────────────────────────────────────────────────────────────────
// Liga-Name → API-League-ID (gespiegelt aus LeagueMapper.getID; vollständiger als GLOBAL_LEAGUES).
const COMMUNITY_LEAGUE_ID = {
    "1. Bundesliga": 78,
    "2. Bundesliga": 79,
    "3. Liga": 80,
    "DFB-Pokal": 81,
    "Champions League": 2,
    "Europa League": 3,
    "Conference League": 848,
    "Premier League": 39,
    "La Liga": 140,
    "Serie A": 135,
    "Ligue 1": 61,
    "Eredivisie": 88,
    "Liga Portugal": 94,
    "Super League": 207,
    "Süper Lig": 203,
    "Österreich Liga": 218,
    "FA Cup": 45,
    "Copa del Rey": 143,
    "Coppa Italia": 137,
    "Coupe de France": 66,
    "MLS": 253,
    "Saudi Pro League": 307,
    "Weltmeisterschaft": 1,
    "Europameisterschaft": 4,
    "Nations League": 5,
    "WM Qualifikation": 32,
    "EM Qualifikation": 960,
    "1. Frauen-Bundesliga": 82,
    "Frauen Champions League": 525,
    // API-Football: 8 = World Cup - Women, 743 = UEFA Championship - Women
    // (früher fälschlich 6 = Afrika-Cup der Männer, 1191 = UEFA Europa Cup der Frauen-Vereine).
    "Frauen WM": 8,
    "Frauen EM": 743,
    "Relegation": 9999, // virtuell – wird beim Scoring übersprungen
};
// Scored GENAU eine Community: matchPoints (Summe) + perLeague-Split, geschrieben nach
// communities/{cid}/scores/{uid}. Zählt exakt die getippten Fixtures mit beendetem Ergebnis
// (inkl. by-ID-Nachladung), damit das Total deckungsgleich mit der korrekten Client-Rechnung ist.
async function scoreOneCommunity(cRef, resultsFor, apiKey, allowLower = false) {
    var _a, _b, _c, _d, _e, _f, _g, _h, _j, _k, _l, _m, _o, _p;
    const cSnap = await cRef.get();
    if (!cSnap.exists)
        return;
    const cData = (_a = cSnap.data()) !== null && _a !== void 0 ? _a : {};
    const activeLeagues = Array.isArray(cData.activeLeagues) ? cData.activeLeagues : [];
    // „Wertung ab" (Admin): Tipps auf Spiele mit Anpfiff davor zählen für niemanden.
    const scoringStartMs = kickoffMs(cData.scoringStartAt);
    // Gültige aktive Ligen (virtuelle "Relegation" 9999 + Unbekannte auslassen).
    const validLeagues = activeLeagues.filter((name) => {
        const id = COMMUNITY_LEAGUE_ID[name];
        return !!id && id !== 9999;
    });
    if (validLeagues.length === 0)
        return;
    // Ergebnis-Maps aller aktiven Ligen vereinen + fixtureId→leagueName und leagueId→leagueName merken.
    const combined = new Map();
    const leagueByFixture = new Map();
    const nameByLeagueId = new Map();
    for (const name of validLeagues) {
        const lid = COMMUNITY_LEAGUE_ID[name];
        nameByLeagueId.set(lid, name);
        const r = await resultsFor(lid);
        for (const [fid, res] of r) {
            if (!combined.has(fid)) {
                combined.set(fid, res);
                leagueByFixture.set(fid, name);
            }
        }
    }
    const betsSnap = await cRef.collection("bets").get();
    // Supplement: getippte Fixtures, die die league/season-Abfrage NICHT liefert, per ID nachladen
    // (spiegelt Client fetchFixturesByIds) → behebt zu niedrige Scores (Coverage-Lücken).
    const betFids = new Set();
    for (const doc of betsSnap.docs) {
        const d = doc.data();
        if (!isCurrentSeasonBet(d.kickoff))
            continue; // frische Saison: alte Tipps ignorieren
        const fid = toInt(d.fixtureId);
        if (fid !== null)
            betFids.add(fid);
    }
    const missing = [...betFids].filter((fid) => !combined.has(fid));
    if (missing.length > 0) {
        const extra = await fetchFinishedByIds(missing, apiKey);
        for (const [fid, r] of extra) {
            if (combined.has(fid))
                continue;
            combined.set(fid, { h: r.h, a: r.a });
            const lName = nameByLeagueId.get(r.leagueId);
            if (lName)
                leagueByFixture.set(fid, lName);
        }
    }
    // „Nur Spiele werten, die alle getippt haben" (Admin): ein beendetes Spiel fällt für ALLE raus, wenn ein
    // Mitglied es nicht getippt hat, das beim Anpfiff schon Mitglied war UND in diesem Wettbewerb bis dahin
    // schon getippt hatte (erster Tipp ≤ Anpfiff). Inaktive und Spätstarter blockieren so nichts.
    // Variante „streng" (fullyTippedStrict): ALLE aktuellen Mitglieder müssen getippt haben, auch Neue/Inaktive.
    const onlyFully = cData.onlyFullyTipped === true;
    const strict = onlyFully && cData.fullyTippedStrict === true;
    const excluded = new Set();
    const firstTip = new Map(); // Wettbewerb → uid → erster Anpfiff
    if (onlyFully) {
        const members = Array.isArray(cData.memberIds) ? cData.memberIds : [];
        const joined = (_b = cData.memberJoinedAt) !== null && _b !== void 0 ? _b : {};
        const tippers = new Map();
        const koByFixture = new Map();
        for (const doc of betsSnap.docs) {
            const d = doc.data();
            const uid = typeof d.userId === "string" ? d.userId : "";
            const fid = toInt(d.fixtureId), ko = kickoffMs(d.kickoff);
            if (!uid || fid === null || ko === null || !combined.has(fid))
                continue;
            if (!isCurrentSeasonBet(d.kickoff))
                continue;
            if (scoringStartMs !== null && ko < scoringStartMs)
                continue;
            if (toInt(d.homeGoals) === null || toInt(d.awayGoals) === null)
                continue;
            const lName = leagueByFixture.get(fid);
            if (!lName)
                continue;
            ((_c = tippers.get(fid)) !== null && _c !== void 0 ? _c : tippers.set(fid, new Set()).get(fid)).add(uid);
            koByFixture.set(fid, ko);
            const fl = (_d = firstTip.get(lName)) !== null && _d !== void 0 ? _d : firstTip.set(lName, new Map()).get(lName);
            fl.set(uid, Math.min((_e = fl.get(uid)) !== null && _e !== void 0 ? _e : Infinity, ko));
        }
        for (const [fid, ko] of koByFixture) {
            const fl = firstTip.get(leagueByFixture.get(fid));
            const who = tippers.get(fid);
            const missingSomeone = members.some((m) => {
                if (strict)
                    return !who.has(m);
                const first = fl.get(m);
                if (first === undefined || first > ko)
                    return false;
                const j = kickoffMs(joined[m]);
                if (j !== null && j > ko)
                    return false;
                return !who.has(m);
            });
            if (missingSomeone)
                excluded.add(fid);
        }
    }
    const matchByUser = new Map();
    const perLeagueByUser = new Map();
    // Gewertete Tipps einzeln (für Spieltags- und Wochensieger).
    const scored = [];
    // Gewertete, zuletzt (~5 Tage) angepfiffene Fixtures → der Client überbrückt damit exakt die noch NICHT
    // gewerteten frisch-beendeten Spiele (kein Punkte-Dip, keine Doppelzählung im Gesamt-Score).
    const countedRecent = new Set();
    const RECENT_COUNTED_MS = 5 * 24 * 3600 * 1000;
    // Alle aktiven Ligen mit 0 vorbelegen, sobald ein User auftaucht → verhindert
    // merge-Reste entfernter Ligen und liefert dem Client einen vollständigen Split.
    const seedPerLeague = (uid) => {
        if (perLeagueByUser.has(uid))
            return;
        const m = new Map();
        for (const name of validLeagues)
            m.set(name, 0);
        perLeagueByUser.set(uid, m);
    };
    for (const doc of betsSnap.docs) {
        const d = doc.data();
        let uid = typeof d.userId === "string" && d.userId ? d.userId : "";
        if (!uid) {
            // Fallback: Doc-ID hat das Muster "{fixtureId}_{uid}"
            const parts = doc.id.split("_");
            uid = parts.length > 1 ? parts.slice(1).join("_") : "";
        }
        if (!uid)
            continue;
        if (!matchByUser.has(uid))
            matchByUser.set(uid, 0); // 0-Score auch schreiben (überschreibt Stale)
        seedPerLeague(uid);
        if (!isCurrentSeasonBet(d.kickoff))
            continue; // frische Saison: nur Tipps ab Saisonstart werten
        if (scoringStartMs !== null && ((_f = kickoffMs(d.kickoff)) !== null && _f !== void 0 ? _f : 0) < scoringStartMs)
            continue;
        const fid = toInt(d.fixtureId);
        const h = toInt(d.homeGoals);
        const a = toInt(d.awayGoals);
        if (fid === null || h === null || a === null)
            continue;
        const res = combined.get(fid);
        if (!res)
            continue;
        if (excluded.has(fid))
            continue;
        const koMs = kickoffMs(d.kickoff);
        if (koMs !== null && Date.now() - koMs <= RECENT_COUNTED_MS)
            countedRecent.add(fid);
        const p = calcPoints(h, a, res.h, res.a);
        matchByUser.set(uid, ((_g = matchByUser.get(uid)) !== null && _g !== void 0 ? _g : 0) + p);
        const lName = leagueByFixture.get(fid);
        if (lName)
            scored.push({ uid, league: lName, fid, p, kickoff: koMs !== null && koMs !== void 0 ? koMs : 0 });
        if (lName) {
            const pl = perLeagueByUser.get(uid);
            pl.set(lName, ((_h = pl.get(lName)) !== null && _h !== void 0 ? _h : 0) + p);
        }
    }
    // Scores gebatcht schreiben (450er Chunks): matchPoints (Summe) + perLeague-Split.
    const scoresCol = cRef.collection("scores");
    // NICHT-DESTRUKTIVER SCHUTZ: bestehende matchPoints lesen und einen User NUR schreiben, wenn der neu
    // berechnete Wert >= dem bestehenden ist. Ein rate-limitierter/unvollständiger API-Fetch
    // (fetchFinishedResults bricht bei 429 mit break ab → zu wenige Ergebnisse) kann die Punkte damit NIE
    // senken; mehrere (Teil-)Läufe heilen monoton nach oben bis zum korrekten Wert. `allowLower` nur für
    // bewusste Resets (Admin-Backfill).
    const existingMP = new Map();
    if (!allowLower) {
        const existingSnap = await scoresCol.get();
        for (const doc of existingSnap.docs) {
            const v = (_j = doc.data()) === null || _j === void 0 ? void 0 : _j.matchPoints;
            if (typeof v === "number")
                existingMP.set(doc.id, v);
        }
    }
    let batch = db.batch();
    let pending = 0;
    let written = 0;
    let skipped = 0;
    for (const [uid, pts] of matchByUser) {
        if (!allowLower && pts < ((_k = existingMP.get(uid)) !== null && _k !== void 0 ? _k : 0)) {
            skipped++;
            continue;
        } // nie senken
        const perLeague = {};
        for (const [name, lp] of ((_l = perLeagueByUser.get(uid)) !== null && _l !== void 0 ? _l : new Map()))
            perLeague[name] = lp;
        batch.set(scoresCol.doc(uid), {
            matchPoints: pts,
            perLeague,
            updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        }, { merge: true });
        pending++;
        written++;
        if (pending >= 450) {
            await batch.commit();
            batch = db.batch();
            pending = 0;
        }
    }
    if (pending > 0)
        await batch.commit();
    await writeBadges(cRef, scored, validLeagues, typeof cData.name === "string" ? cData.name : "One Kick");
    // „Du wurdest überholt": nur bei normalen Läufen (beim Reset sind die alten Werte bewusst falsch).
    if (!allowLower) {
        try {
            const adj = (_m = cData.pointAdjustments) !== null && _m !== void 0 ? _m : {};
            const members = Array.isArray(cData.memberIds) ? cData.memberIds : [];
            const before = new Map();
            const after = new Map();
            for (const uid of members) {
                const a = typeof adj[uid] === "number" ? adj[uid] : 0;
                const old = (_o = existingMP.get(uid)) !== null && _o !== void 0 ? _o : 0;
                before.set(uid, old + a);
                after.set(uid, Math.max(old, (_p = matchByUser.get(uid)) !== null && _p !== void 0 ? _p : 0) + a);
            }
            await notifyOvertaken(cRef, typeof cData.name === "string" ? cData.name : "One Kick", before, after);
        }
        catch (e) {
            console.error(`notifyOvertaken "${cRef.id}" failed`, e);
        }
    }
    // Meta-Doc: welche kürzlich angepfiffenen Spiele bereits gewertet wurden. Der Client zählt ein beendetes
    // Spiel nur dann per Live-Overlay dazu, wenn es NICHT hier drin steht → exakt, kein Dip/keine Doppelung.
    // Bei „nur von allen getippte Spiele" zusätzlich: ausgeschlossene Spiele (Anzeige) und erster Tipp je
    // Wettbewerb/Mitglied (damit die App die Regel für laufende Spiele genauso anwendet).
    const firstTipOut = {};
    for (const [l, m] of firstTip)
        firstTipOut[l] = Object.fromEntries(m);
    await scoresCol.doc("_meta").set(Object.assign({ countedFixtureIds: [...countedRecent], computedAt: Date.now() }, (onlyFully ? { excludedFixtureIds: [...excluded], firstTipMs: firstTipOut, strict } : {})));
    console.log(`scoreOneCommunity "${cRef.id}": excluded=${excluded.size} tippers=${matchByUser.size} leagues=${validLeagues.length} supplemented=${missing.length} scoresWritten=${written} skippedLower=${skipped} countedRecent=${countedRecent.size}`);
}
// Spieltags- und Wochensieger einer Community → communities/{cid}/badges/current.
// Spieltagssieger je Liga = meiste Punkte am zuletzt KOMPLETT beendeten Spieltag (bleibt also stehen, bis der
// nächste Spieltag abgeschlossen ist). „Doppelsieger" = auch am Spieltag davor gewonnen. Wochensieger = meiste
// Punkte Mo–So der letzten abgeschlossenen Woche (Europe/Berlin) über alle Ligen. Gleichstand → alle; 0 Punkte → keiner.
async function writeBadges(cRef, scored, leagues, communityName) {
    var _a, _b, _c, _d, _e;
    const finishedRounds = [];
    const winnersOf = (pts) => {
        const max = Math.max(0, ...pts.values());
        return max > 0 ? [...pts].filter(([, v]) => v === max).map(([u]) => u) : [];
    };
    const matchday = {};
    for (const league of leagues) {
        const lid = COMMUNITY_LEAGUE_ID[league];
        const rounds = roundInfoByLeague.get(lid);
        const meta = fixtureMetaByLeague.get(lid);
        if (!rounds || !meta)
            continue;
        const completed = [...rounds]
            .filter(([, r]) => r.total > 0 && r.finished === r.total)
            .sort((a, b) => a[1].lastKickoff - b[1].lastKickoff)
            .map(([name]) => name);
        if (completed.length === 0)
            continue;
        const pointsInRound = (round) => {
            var _a, _b;
            const m = new Map();
            for (const sc of scored) {
                if (sc.league === league && ((_a = meta.get(sc.fid)) === null || _a === void 0 ? void 0 : _a.round) === round)
                    m.set(sc.uid, ((_b = m.get(sc.uid)) !== null && _b !== void 0 ? _b : 0) + sc.p);
            }
            return m;
        };
        const last = completed[completed.length - 1];
        const lastPts = pointsInRound(last);
        const winners = winnersOf(lastPts);
        if (winners.length === 0)
            continue;
        finishedRounds.push({ league, round: last, lastKickoff: (_b = (_a = rounds.get(last)) === null || _a === void 0 ? void 0 : _a.lastKickoff) !== null && _b !== void 0 ? _b : 0, pts: lastPts, winners });
        const prev = completed.length > 1 ? winnersOf(pointsInRound(completed[completed.length - 2])) : [];
        matchday[league] = {
            round: last, winners,
            double: winners.filter((u) => prev.includes(u)),
            points: (_c = lastPts.get(winners[0])) !== null && _c !== void 0 ? _c : 0,
        };
    }
    // Letzte abgeschlossene Woche Mo 00:00 – So 24:00 (Europe/Berlin, vereinfacht über die Berliner Kalendertage).
    const berlinDay = (ms) => new Date(ms).toLocaleDateString("sv-SE", { timeZone: "Europe/Berlin" });
    const today = new Date(berlinDay(Date.now()) + "T00:00:00Z");
    const dow = (today.getUTCDay() + 6) % 7; // 0 = Montag
    const thisMonday = new Date(today.getTime() - dow * 86400000);
    const lastMonday = new Date(thisMonday.getTime() - 7 * 86400000);
    const from = lastMonday.toISOString().slice(0, 10);
    const to = new Date(thisMonday.getTime() - 86400000).toISOString().slice(0, 10);
    const weekPts = new Map();
    for (const sc of scored) {
        const d = berlinDay(sc.kickoff);
        if (d >= from && d <= to)
            weekPts.set(sc.uid, ((_d = weekPts.get(sc.uid)) !== null && _d !== void 0 ? _d : 0) + sc.p);
    }
    const weekWinners = winnersOf(weekPts);
    await cRef.collection("badges").doc("current").set({
        matchday,
        week: { from, to, winners: weekWinners, points: weekWinners.length ? (_e = weekPts.get(weekWinners[0])) !== null && _e !== void 0 ? _e : 0 : 0 },
        computedAt: admin.firestore.FieldValue.serverTimestamp(),
    });
    try {
        await notifyMatchdays(cRef, communityName, finishedRounds);
    }
    catch (e) {
        console.error(`notifyMatchdays "${cRef.id}" failed`, e);
    }
}
const PUSH_LANGS = ["de", "en", "fr", "it", "es", "da", "nl"];
const PUSH_TEXT = {
    de: {
        overtaken: (n, r) => `${n} hat dich überholt – du bist jetzt Platz ${r}.`,
        overtakenMany: (n, m, r) => `${n} und ${m} weitere haben dich überholt – du bist jetzt Platz ${r}.`,
        mdWinner: (rd, p) => `${rd} ist beendet: Du bist Spieltagssieger mit ${p} Punkten! 🏅`,
        mdResult: (rd, p, r, w, wp) => `${rd} ist beendet: ${p} Punkte, Platz ${r}. Sieger: ${w} (${wp} Pkt).`,
        round: "Spieltag",
    },
    en: {
        overtaken: (n, r) => `${n} overtook you – you're now in place ${r}.`,
        overtakenMany: (n, m, r) => `${n} and ${m} more overtook you – you're now in place ${r}.`,
        mdWinner: (rd, p) => `${rd} is over: you won the matchday with ${p} points! 🏅`,
        mdResult: (rd, p, r, w, wp) => `${rd} is over: ${p} points, place ${r}. Winner: ${w} (${wp} pts).`,
        round: "Matchday",
    },
    fr: {
        overtaken: (n, r) => `${n} t'a dépassé – tu es maintenant ${r}e.`,
        overtakenMany: (n, m, r) => `${n} et ${m} autres t'ont dépassé – tu es maintenant ${r}e.`,
        mdWinner: (rd, p) => `${rd} terminée : tu gagnes la journée avec ${p} points ! 🏅`,
        mdResult: (rd, p, r, w, wp) => `${rd} terminée : ${p} points, ${r}e place. Vainqueur : ${w} (${wp} pts).`,
        round: "Journée",
    },
    it: {
        overtaken: (n, r) => `${n} ti ha superato – ora sei ${r}°.`,
        overtakenMany: (n, m, r) => `${n} e altri ${m} ti hanno superato – ora sei ${r}°.`,
        mdWinner: (rd, p) => `${rd} conclusa: hai vinto la giornata con ${p} punti! 🏅`,
        mdResult: (rd, p, r, w, wp) => `${rd} conclusa: ${p} punti, ${r}° posto. Vincitore: ${w} (${wp} pt).`,
        round: "Giornata",
    },
    es: {
        overtaken: (n, r) => `${n} te ha adelantado – ahora eres ${r}º.`,
        overtakenMany: (n, m, r) => `${n} y ${m} más te han adelantado – ahora eres ${r}º.`,
        mdWinner: (rd, p) => `${rd} terminada: ¡ganas la jornada con ${p} puntos! 🏅`,
        mdResult: (rd, p, r, w, wp) => `${rd} terminada: ${p} puntos, puesto ${r}. Ganador: ${w} (${wp} pts).`,
        round: "Jornada",
    },
    da: {
        overtaken: (n, r) => `${n} har overhalet dig – du er nu nr. ${r}.`,
        overtakenMany: (n, m, r) => `${n} og ${m} andre har overhalet dig – du er nu nr. ${r}.`,
        mdWinner: (rd, p) => `${rd} er slut: Du vandt runden med ${p} point! 🏅`,
        mdResult: (rd, p, r, w, wp) => `${rd} er slut: ${p} point, nr. ${r}. Vinder: ${w} (${wp} p).`,
        round: "Spillerunde",
    },
    nl: {
        overtaken: (n, r) => `${n} heeft je ingehaald – je staat nu op plek ${r}.`,
        overtakenMany: (n, m, r) => `${n} en ${m} anderen hebben je ingehaald – je staat nu op plek ${r}.`,
        mdWinner: (rd, p) => `${rd} is afgelopen: jij wint de speelronde met ${p} punten! 🏅`,
        mdResult: (rd, p, r, w, wp) => `${rd} is afgelopen: ${p} punten, plek ${r}. Winnaar: ${w} (${wp} ptn).`,
        round: "Speelronde",
    },
};
async function loadPushUsers(uids) {
    var _a;
    const out = new Map();
    const unique = [...new Set(uids)];
    for (let i = 0; i < unique.length; i += 100) {
        const refs = unique.slice(i, i + 100).map((u) => db.collection("users").doc(u));
        const docs = refs.length ? await db.getAll(...refs) : [];
        for (const d of docs) {
            const data = (_a = d.data()) !== null && _a !== void 0 ? _a : {};
            const lang = PUSH_LANGS.includes(data.language) ? data.language : "de";
            out.set(d.id, {
                token: typeof data.fcmToken === "string" ? data.fcmToken : undefined,
                lang,
                name: typeof data.displayName === "string" && data.displayName ? data.displayName : "?",
            });
        }
    }
    return out;
}
async function sendPersonalPushes(communityId, msgs, users) {
    var _a;
    const messages = [];
    for (const m of msgs) {
        const token = (_a = users.get(m.uid)) === null || _a === void 0 ? void 0 : _a.token;
        if (!token)
            continue;
        messages.push({
            token,
            notification: { title: m.title, body: m.body },
            data: { communityId },
            apns: { payload: { aps: { sound: "default" } } },
        });
    }
    for (let i = 0; i < messages.length; i += 500) {
        const res = await admin.messaging().sendEach(messages.slice(i, i + 500));
        console.log(`push "${communityId}": sent=${res.successCount} failed=${res.failureCount}`);
    }
}
/** Wettkampf-Rang (gleiche Punkte → gleicher Platz). */
function competitionRanks(pts) {
    const sorted = [...pts.values()].sort((a, b) => b - a);
    const ranks = new Map();
    for (const [u, p] of pts)
        ranks.set(u, sorted.indexOf(p) + 1);
    return ranks;
}
function roundLabel(round, lang) {
    const m = round.match(/(?:Regular Season|League Stage|Group Stage|Matchday)\s*-\s*(\d+)/i);
    return m ? `${PUSH_TEXT[lang].round} ${m[1]}` : round;
}
const berlinDate = (ms) => new Date(ms).toLocaleDateString("sv-SE", { timeZone: "Europe/Berlin" });
/** „Du wurdest überholt": Vergleich Gesamtstand vor/nach dem Scoring-Lauf (Spielpunkte + Ausgleich). */
async function notifyOvertaken(cRef, communityName, before, after) {
    var _a, _b, _c, _d, _e, _f;
    if (after.size < 2 || before.size === 0)
        return;
    const rb = competitionRanks(before);
    const ra = competitionRanks(after);
    const victims = [];
    for (const [uid, aPts] of after) {
        const bPts = (_a = before.get(uid)) !== null && _a !== void 0 ? _a : 0;
        if (((_b = ra.get(uid)) !== null && _b !== void 0 ? _b : 0) <= ((_c = rb.get(uid)) !== null && _c !== void 0 ? _c : 0))
            continue;
        const passers = [...after.keys()].filter((o) => { var _a, _b; return o !== uid && ((_a = before.get(o)) !== null && _a !== void 0 ? _a : 0) <= bPts && ((_b = after.get(o)) !== null && _b !== void 0 ? _b : 0) > aPts; });
        if (passers.length)
            victims.push({ uid, passers, rank: (_d = ra.get(uid)) !== null && _d !== void 0 ? _d : 0 });
    }
    if (victims.length === 0)
        return;
    const stateRef = cRef.collection("badges").doc("notified");
    const state = (_e = (await stateRef.get()).data()) !== null && _e !== void 0 ? _e : {};
    const sentOn = (_f = state.overtaken) !== null && _f !== void 0 ? _f : {};
    const today = berlinDate(Date.now());
    const due = victims.filter((v) => sentOn[v.uid] !== today);
    if (due.length === 0)
        return;
    const users = await loadPushUsers(due.flatMap((v) => [v.uid, ...v.passers]));
    const msgs = due.map((v) => {
        var _a, _b, _c, _d;
        const lang = (_b = (_a = users.get(v.uid)) === null || _a === void 0 ? void 0 : _a.lang) !== null && _b !== void 0 ? _b : "de";
        // Der Überholer mit den meisten Punkten wird genannt.
        const top = [...v.passers].sort((a, b) => { var _a, _b; return ((_a = after.get(b)) !== null && _a !== void 0 ? _a : 0) - ((_b = after.get(a)) !== null && _b !== void 0 ? _b : 0); })[0];
        const name = (_d = (_c = users.get(top)) === null || _c === void 0 ? void 0 : _c.name) !== null && _d !== void 0 ? _d : "?";
        const t = PUSH_TEXT[lang];
        return {
            uid: v.uid, title: communityName,
            body: v.passers.length > 1 ? t.overtakenMany(name, v.passers.length - 1, v.rank) : t.overtaken(name, v.rank),
        };
    });
    await sendPersonalPushes(cRef.id, msgs, users);
    const update = {};
    for (const v of due)
        update[v.uid] = today;
    await stateRef.set({ overtaken: update }, { merge: true });
}
/** Spieltagszusammenfassung: einmal je Liga und frisch beendetem Spieltag an alle, die darauf getippt haben. */
async function notifyMatchdays(cRef, communityName, finished) {
    var _a, _b, _c, _d, _e, _f;
    const stateRef = cRef.collection("badges").doc("notified");
    const state = (_a = (await stateRef.get()).data()) !== null && _a !== void 0 ? _a : {};
    const sent = (_b = state.matchday) !== null && _b !== void 0 ? _b : {};
    // Nur Spieltage, deren letztes Spiel höchstens 36 h her ist (kein Nachholen alter Spieltage nach Deploy).
    const due = finished.filter((f) => sent[f.league] !== f.round && Date.now() - f.lastKickoff < 36 * 3600 * 1000);
    if (due.length === 0)
        return;
    const users = await loadPushUsers(due.flatMap((f) => [...f.pts.keys()]));
    const msgs = [];
    for (const f of due) {
        const ranks = competitionRanks(f.pts);
        const wpts = (_c = f.pts.get(f.winners[0])) !== null && _c !== void 0 ? _c : 0;
        for (const [uid, p] of f.pts) {
            const lang = (_e = (_d = users.get(uid)) === null || _d === void 0 ? void 0 : _d.lang) !== null && _e !== void 0 ? _e : "de";
            const t = PUSH_TEXT[lang];
            const rd = roundLabel(f.round, lang);
            const winnerNames = f.winners.map((w) => { var _a, _b; return (_b = (_a = users.get(w)) === null || _a === void 0 ? void 0 : _a.name) !== null && _b !== void 0 ? _b : "?"; }).join(", ");
            msgs.push({
                uid, title: `${communityName} · ${f.league}`,
                body: f.winners.includes(uid) ? t.mdWinner(rd, p) : t.mdResult(rd, p, (_f = ranks.get(uid)) !== null && _f !== void 0 ? _f : 0, winnerNames, wpts),
            });
        }
    }
    // Zustand zuerst schreiben → bei einem Fehler beim Senden lieber keine als doppelte Pushes.
    const update = {};
    for (const f of due)
        update[f.league] = f.round;
    await stateRef.set({ matchday: update }, { merge: true });
    await sendPersonalPushes(cRef.id, msgs, users);
}
async function runCommunityScoring(allowLower = false) {
    var _a;
    const apiKey = (_a = process.env.API_FOOTBALL_KEY) !== null && _a !== void 0 ? _a : "";
    // Ergebnis-Maps werden pro Liga nur EINMAL je Run geladen (unabhängig von der Community-Zahl).
    const resultsByLeague = new Map();
    const resultsFor = async (leagueId) => {
        let m = resultsByLeague.get(leagueId);
        if (!m) {
            m = await fetchFinishedResults(leagueId, seasonFor(leagueId), apiKey);
            resultsByLeague.set(leagueId, m);
        }
        return m;
    };
    const communityRefs = await db.collection("communities").listDocuments();
    for (const cRef of communityRefs) {
        await scoreOneCommunity(cRef, resultsFor, apiKey, allowLower);
    }
}
exports.recomputeCommunityScores = functions
    .region(REGION)
    .runWith({ secrets: ["API_FOOTBALL_KEY"], timeoutSeconds: 540, memory: "512MB" })
    .pubsub.schedule("every 30 minutes")
    .timeZone("Europe/Berlin")
    .onRun(async () => {
    await runCommunityScoring();
    return null;
});
// Manueller Trigger für den einmaligen Initial-Backfill / Reruns (nur Admin).
exports.backfillCommunityScores = functions
    .region(REGION)
    .runWith({ secrets: ["API_FOOTBALL_KEY"], timeoutSeconds: 540, memory: "512MB" })
    .https.onCall(async (_data, context) => {
    var _a, _b, _c, _d;
    if (((_b = (_a = context.auth) === null || _a === void 0 ? void 0 : _a.token) === null || _b === void 0 ? void 0 : _b.email) !== "benni.diedrich@gmail.com" || ((_d = (_c = context.auth) === null || _c === void 0 ? void 0 : _c.token) === null || _d === void 0 ? void 0 : _d.email_verified) !== true) {
        throw new functions.https.HttpsError("permission-denied", "admin only");
    }
    // Admin-Backfill darf Scores auch senken (bewusster Reset), Standard-Recomputes nie.
    await runCommunityScoring(true);
    return { ok: true };
});
// On-Demand: EINE Community frisch scoren (vom Client beim Öffnen/Refresh via HTTP + Firebase-ID-Token
// aufgerufen — gleiches Muster wie footballProxy, keine neue Client-SDK nötig). Nur Mitglieder;
// nutzt den Server-API-Key (belastet NICHT das Client-Rate-Limit).
exports.recomputeCommunityScore = functions
    .region(REGION)
    .runWith({ secrets: ["API_FOOTBALL_KEY"], timeoutSeconds: 120, memory: "512MB" })
    .https.onRequest(async (req, res) => {
    var _a, _b;
    const header = req.headers.authorization;
    const token = (header === null || header === void 0 ? void 0 : header.startsWith("Bearer ")) ? header.substring(7) : null;
    if (!token) {
        res.status(401).json({ error: "unauthorized" });
        return;
    }
    let uid;
    try {
        uid = (await admin.auth().verifyIdToken(token)).uid;
    }
    catch (_c) {
        res.status(401).json({ error: "unauthorized" });
        return;
    }
    const cid = typeof req.query.communityId === "string" ? req.query.communityId : "";
    if (!cid) {
        res.status(400).json({ error: "communityId required" });
        return;
    }
    const cRef = db.collection("communities").doc(cid);
    const cSnap = await cRef.get();
    if (!cSnap.exists) {
        res.status(404).json({ error: "not_found" });
        return;
    }
    const memberIds = Array.isArray((_a = cSnap.data()) === null || _a === void 0 ? void 0 : _a.memberIds) ? cSnap.data().memberIds : [];
    if (!memberIds.includes(uid)) {
        res.status(403).json({ error: "forbidden" });
        return;
    }
    const apiKey = (_b = process.env.API_FOOTBALL_KEY) !== null && _b !== void 0 ? _b : "";
    const resultsByLeague = new Map();
    const resultsFor = async (leagueId) => {
        let m = resultsByLeague.get(leagueId);
        if (!m) {
            m = await fetchFinishedResults(leagueId, seasonFor(leagueId), apiKey);
            resultsByLeague.set(leagueId, m);
        }
        return m;
    };
    try {
        await scoreOneCommunity(cRef, resultsFor, apiKey);
        res.status(200).json({ ok: true });
    }
    catch (e) {
        console.error(`recomputeCommunityScore ${cid}: ${e}`);
        res.status(500).json({ error: "failed" });
    }
});
// Admin ändert „Wertung ab" (scoringStartAt) oder „nur von allen getippte Spiele" → genau diese Community sofort neu scoren. allowLower,
// weil ein späterer Wertungsstart Punkte bewusst senkt (der normale „nie senken"-Schutz würde das blocken).
// Nur Admins dürfen das Community-Dokument ändern (Firestore-Regel), daher keine weitere Prüfung nötig.
// ─────────────────────────────────────────────────────────────────────────────
// AUTOMATISCHER WERTUNGS-NEUSTART
// Standard: jedes Jahr am 1.8. (danach beginnen Pokale und Ligen). Der Admin kann Tag/Monat ändern, einen
// einmaligen Termin planen (plannedResetAt) oder den Automatismus abschalten (autoResetEnabled = false).
// Ein Neustart setzt scoringStartAt und merkt den Zeitraum davor in archivedPeriods (frühere Wertung).
// lastAutoResetAt verhindert, dass ein vom Admin wieder zusammengeführter Neustart erneut ausgelöst wird.
// Bestehende Communities: erster automatischer Neustart frühestens nach AUTO_RESET_CUTOFF (also 1.8.2027).
// ─────────────────────────────────────────────────────────────────────────────
const AUTO_RESET_CUTOFF_MS = Date.UTC(2026, 11, 15);
/** Mitternacht Europe/Berlin des Tages y-m-d als Millisekunden. */
function berlinMidnight(y, m, d) {
    const guess = Date.UTC(y, m - 1, d, 0, 0);
    const berlin = new Date(new Date(guess).toLocaleString("en-US", { timeZone: "Europe/Berlin" })).getTime();
    const utc = new Date(new Date(guess).toLocaleString("en-US", { timeZone: "UTC" })).getTime();
    return guess - (berlin - utc);
}
async function applyScoringReset(ref, atMs, extra) {
    return db.runTransaction(async (tx) => {
        var _a;
        const data = (_a = (await tx.get(ref)).data()) !== null && _a !== void 0 ? _a : {};
        const start = kickoffMs(data.scoringStartAt);
        const update = Object.assign({}, extra);
        let applied = false;
        if (start === null || start < atMs) {
            const period = { to: admin.firestore.Timestamp.fromMillis(atMs) };
            if (start !== null)
                period.from = admin.firestore.Timestamp.fromMillis(start);
            update.scoringStartAt = admin.firestore.Timestamp.fromMillis(atMs);
            update.archivedPeriods = admin.firestore.FieldValue.arrayUnion(period);
            applied = true;
        }
        if (Object.keys(update).length > 0)
            tx.update(ref, update);
        return applied;
    });
}
exports.applyScoringResets = functions
    .region(REGION)
    .runWith({ timeoutSeconds: 120, memory: "256MB" })
    .pubsub.schedule("10 0 * * *")
    .timeZone("Europe/Berlin")
    .onRun(async () => {
    var _a, _b;
    const now = Date.now();
    const snap = await db.collection("communities")
        .select("scoringStartAt", "autoResetEnabled", "autoResetMonth", "autoResetDay", "plannedResetAt", "lastAutoResetAt", "createdAt")
        .get();
    let applied = 0;
    for (const doc of snap.docs) {
        const d = doc.data();
        try {
            // Einmalig geplanter Neustart.
            const planned = kickoffMs(d.plannedResetAt);
            if (planned !== null && planned <= now) {
                if (await applyScoringReset(doc.ref, planned, { plannedResetAt: admin.firestore.FieldValue.delete() }))
                    applied++;
            }
            // Jährlicher Neustart (Standard 1.8.).
            if (d.autoResetEnabled === false)
                continue;
            const m = Number.isInteger(d.autoResetMonth) ? d.autoResetMonth : 8;
            const day = Number.isInteger(d.autoResetDay) ? d.autoResetDay : 1;
            const y = Number(new Date(now).toLocaleString("en-US", { timeZone: "Europe/Berlin", year: "numeric" }));
            let reset = berlinMidnight(y, m, day);
            if (reset > now)
                reset = berlinMidnight(y - 1, m, day);
            const floor = Math.max(AUTO_RESET_CUTOFF_MS, (_a = kickoffMs(d.createdAt)) !== null && _a !== void 0 ? _a : 0, (_b = kickoffMs(d.lastAutoResetAt)) !== null && _b !== void 0 ? _b : 0);
            if (reset <= floor)
                continue;
            if (await applyScoringReset(doc.ref, reset, { lastAutoResetAt: admin.firestore.Timestamp.fromMillis(reset) }))
                applied++;
        }
        catch (e) {
            console.error(`applyScoringResets ${doc.id}: ${e}`);
        }
    }
    console.log(`applyScoringResets: communities=${snap.size} applied=${applied}`);
    return null;
});
exports.onCommunityScoringChanged = functions
    .region(REGION)
    .runWith({ secrets: ["API_FOOTBALL_KEY"], timeoutSeconds: 120, memory: "512MB" })
    .firestore.document("communities/{communityId}")
    .onUpdate(async (change) => {
    var _a;
    const b = change.before.data(), a = change.after.data();
    const startChanged = kickoffMs(b === null || b === void 0 ? void 0 : b.scoringStartAt) !== kickoffMs(a === null || a === void 0 ? void 0 : a.scoringStartAt);
    const fullyChanged = ((b === null || b === void 0 ? void 0 : b.onlyFullyTipped) === true) !== ((a === null || a === void 0 ? void 0 : a.onlyFullyTipped) === true)
        || ((b === null || b === void 0 ? void 0 : b.fullyTippedStrict) === true) !== ((a === null || a === void 0 ? void 0 : a.fullyTippedStrict) === true);
    if (!startChanged && !fullyChanged)
        return null;
    const apiKey = (_a = process.env.API_FOOTBALL_KEY) !== null && _a !== void 0 ? _a : "";
    const resultsByLeague = new Map();
    const resultsFor = async (leagueId) => {
        let m = resultsByLeague.get(leagueId);
        if (!m) {
            m = await fetchFinishedResults(leagueId, seasonFor(leagueId), apiKey);
            resultsByLeague.set(leagueId, m);
        }
        return m;
    };
    await scoreOneCommunity(change.after.ref, resultsFor, apiKey, true);
    return null;
});
// ─────────────────────────────────────────────────────────────────────────────
// BONUS – Automatische Ableitung der korrekten Bonus-Antworten
// Leitet die korrekten Saison-/Turnier-Ergebnisse aus API-Football ab und schreibt
// sie in communities/{cid}/bonusCorrectAnswers/{leagueName}.answers.{category}, sodass
// der Client (calcBonusPoints) die Bonus-Punkte ohne Admin-Zutun berechnet.
// Nur bei WETTBEWERB-ENDE (letzter Spieltag komplett bzw. Finale gespielt). Team-/Nationen-
// Namen werden als rohe API-team.name geschrieben (= identisch zu den gespeicherten Tipps).
// Es gibt keine manuellen Bonus-Kategorien mehr – alle werden automatisch abgeleitet.
// ─────────────────────────────────────────────────────────────────────────────
const BASE_URL = "https://v3.football.api-sports.io";
const WM_LEAGUE_ID = 1;
// Nur Männer-Turniere: Spielernamen werden gegen die feste Kaderliste (WM 2026) gemappt. Frauen-WM/-EM
// tippen über Team → Kader (native API-Namen) und brauchen kein Mapping.
const NATIONAL_TEAM_LEAGUE_IDS = new Set([1, 4, 5, 32, 960]);
const MANUAL_BONUS_CATEGORIES = new Set([]);
// Alle Bonus-Kategorien (Fallback, wenn eine Community keine Einschränkung gesetzt hat).
// Spiegelt allBonusCategories (BonusLeagueCard.swift).
const ALL_BONUS_CATEGORIES = [
    "Sieger tippen", "Finalisten tippen", "Halbfinalisten tippen", "Torschützenkönig",
    "Meiste Vorlagen", "Meiste Tore (Team)", "Meiste Gegentore", "Endtabelle",
    "Meiste Zu-Null-Spiele", "Ligaphase Top 8", "Ligaphase Tabelle",
    "WM Gruppe A", "WM Gruppe B", "WM Gruppe C", "WM Gruppe D", "WM Gruppe E", "WM Gruppe F",
    "WM Gruppe G", "WM Gruppe H", "WM Gruppe I", "WM Gruppe J", "WM Gruppe K", "WM Gruppe L",
];
// Max. Spieltag je Liga-Name (spiegelt LeagueMapper.getMaxMatchday). 0 = KO/Pokal/Turnier.
function getMaxMatchday(name) {
    switch (name) {
        case "1. Bundesliga":
        case "2. Bundesliga": return 34;
        case "3. Liga": return 38;
        case "Premier League":
        case "La Liga":
        case "Serie A":
        case "Süper Lig": return 38;
        case "Österreich Liga": return 32;
        case "MLS": return 35;
        case "Saudi Pro League": return 34;
        case "Ligue 1":
        case "Eredivisie":
        case "Liga Portugal": return 34;
        case "Super League": return 33;
        case "1. Frauen-Bundesliga": return 26;
        default: return 0;
    }
}
// Spieltagnummer aus Round-String "... - N" (spiegelt matchdayNumber in Swift).
function matchdayNo(round) {
    const idx = round.lastIndexOf("-");
    if (idx < 0)
        return 0;
    const n = parseInt(round.slice(idx + 1).trim(), 10);
    return Number.isFinite(n) ? n : 0;
}
// Namens-Normalisierung (Akzente entfernen, lowercase, Whitespace normalisieren).
function norm(s) {
    return s.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase().replace(/\s+/g, " ").trim();
}
// Normalisierungs-Index der WM-Kaderliste → für Nationalteam-Spielernamen-Match.
// LAZY aufgebaut (nicht beim Modul-Start): sonst kann die firebase-functions-Discovery beim Laden
// über den Import stolpern ("wmAllPlayerNames is not iterable") und der Deploy schlägt fehl.
let _wmPlayerByNorm = null;
function wmPlayerByNorm() {
    if (_wmPlayerByNorm)
        return _wmPlayerByNorm;
    const m = new Map();
    for (const p of (wmSquads_1.wmAllPlayerNames !== null && wmSquads_1.wmAllPlayerNames !== void 0 ? wmSquads_1.wmAllPlayerNames : [])) {
        const k = norm(p);
        if (!m.has(k))
            m.set(k, p);
    }
    _wmPlayerByNorm = m;
    return m;
}
// API-Spielername → gespeicherte Tipp-Schreibweise. Klub: nativer Namensraum (unverändert).
// Nationalteam: gegen Kaderliste matchen; kein Treffer → null (Kategorie überspringen).
function mapPlayer(leagueId, apiName) {
    var _a;
    if (!NATIONAL_TEAM_LEAGUE_IDS.has(leagueId))
        return apiName;
    return (_a = wmPlayerByNorm().get(norm(apiName))) !== null && _a !== void 0 ? _a : null;
}
async function apiGet(path, apiKey) {
    // Retry mit Backoff: api-sports drosselt bei Bursts (Bulk-Ableitung vieler Ligen) NICHT nur mit 429,
    // sondern oft mit HTTP 200 + gefülltem `errors`-Feld + leerer `response`. Das wurde bisher still als
    // „ok" durchgewunken → leere Fixtures → Wettbewerb fälschlich „nicht beendet".
    for (let attempt = 0; attempt < 4; attempt++) {
        try {
            const resp = await fetch(`${BASE_URL}${path}`, { headers: { "x-apisports-key": apiKey } });
            if (resp.ok) {
                const j = await resp.json();
                const errs = j === null || j === void 0 ? void 0 : j.errors;
                const hasErr = errs && (Array.isArray(errs) ? errs.length > 0 : Object.keys(errs).length > 0);
                if (!hasErr)
                    return j;
                console.warn(`apiGet ${path} soft-error (attempt ${attempt}): ${JSON.stringify(errs)}`);
            }
            else {
                console.warn(`apiGet ${path} HTTP ${resp.status} (attempt ${attempt})`);
            }
        }
        catch (e) {
            console.error(`apiGet ${path} (attempt ${attempt}): ${e}`);
        }
        if (attempt < 3)
            await new Promise((r) => setTimeout(r, 500 * (attempt + 1)));
    }
    return null;
}
async function fetchStandingsRows(leagueId, season, apiKey) {
    var _a, _b, _c, _d, _e, _f, _g, _h, _j, _k, _l, _m;
    const data = await apiGet(`/standings?league=${leagueId}&season=${season}`, apiKey);
    const groups = (_c = (_b = (_a = data === null || data === void 0 ? void 0 : data.response) === null || _a === void 0 ? void 0 : _a[0]) === null || _b === void 0 ? void 0 : _b.league) === null || _c === void 0 ? void 0 : _c.standings;
    if (!Array.isArray(groups))
        return [];
    const rows = [];
    const seen = new Set();
    for (const grp of groups) {
        if (!Array.isArray(grp))
            continue;
        for (const e of grp) {
            const id = (_d = e === null || e === void 0 ? void 0 : e.team) === null || _d === void 0 ? void 0 : _d.id;
            if (typeof id === "number") {
                if (seen.has(id))
                    continue;
                seen.add(id);
            }
            const teamName = typeof ((_e = e === null || e === void 0 ? void 0 : e.team) === null || _e === void 0 ? void 0 : _e.name) === "string" ? e.team.name : "";
            if (!teamName)
                continue;
            rows.push({
                rank: (_f = toInt(e === null || e === void 0 ? void 0 : e.rank)) !== null && _f !== void 0 ? _f : 0,
                teamName,
                group: typeof (e === null || e === void 0 ? void 0 : e.group) === "string" ? e.group : null,
                gf: (_j = toInt((_h = (_g = e === null || e === void 0 ? void 0 : e.all) === null || _g === void 0 ? void 0 : _g.goals) === null || _h === void 0 ? void 0 : _h.for)) !== null && _j !== void 0 ? _j : 0,
                ga: (_m = toInt((_l = (_k = e === null || e === void 0 ? void 0 : e.all) === null || _k === void 0 ? void 0 : _k.goals) === null || _l === void 0 ? void 0 : _l.against)) !== null && _m !== void 0 ? _m : 0,
            });
        }
    }
    return rows;
}
// Spieler → Wert (Tore bzw. Vorlagen), bereits auf die Tipp-Schreibweise gemappt.
async function fetchPlayerValues(kind, leagueId, season, apiKey) {
    var _a, _b, _c, _d, _e;
    const data = await apiGet(`/players/${kind}?league=${leagueId}&season=${season}`, apiKey);
    const rows = Array.isArray(data === null || data === void 0 ? void 0 : data.response) ? data.response : [];
    const out = new Map();
    for (const r of rows) {
        const g = (_c = (_b = (_a = r === null || r === void 0 ? void 0 : r.statistics) === null || _a === void 0 ? void 0 : _a[0]) === null || _b === void 0 ? void 0 : _b.goals) !== null && _c !== void 0 ? _c : {};
        const v = Number((_d = (kind === "topscorers" ? g.total : g.assists)) !== null && _d !== void 0 ? _d : 0);
        const name = typeof ((_e = r === null || r === void 0 ? void 0 : r.player) === null || _e === void 0 ? void 0 : _e.name) === "string" ? mapPlayer(leagueId, r.player.name) : null;
        if (name && !out.has(name))
            out.set(name, v);
    }
    return out;
}
async function fetchDetailedFixtures(leagueId, season, apiKey) {
    var _a, _b, _c, _d, _e, _f, _g, _h, _j, _k, _l, _m, _o, _p, _q, _r;
    const out = [];
    // KEIN &page: api-sports lehnt den page-Parameter auf /fixtures ab (200 + errors + leere response).
    // league+season liefert alle Spiele in EINER Antwort (paging.total = 1).
    const data = await apiGet(`/fixtures?league=${leagueId}&season=${season}`, apiKey);
    for (const item of ((_a = data === null || data === void 0 ? void 0 : data.response) !== null && _a !== void 0 ? _a : [])) {
        const s = (_c = (_b = item === null || item === void 0 ? void 0 : item.fixture) === null || _b === void 0 ? void 0 : _b.status) === null || _c === void 0 ? void 0 : _c.short;
        out.push({
            round: typeof ((_d = item === null || item === void 0 ? void 0 : item.league) === null || _d === void 0 ? void 0 : _d.round) === "string" ? item.league.round : "",
            homeName: typeof ((_f = (_e = item === null || item === void 0 ? void 0 : item.teams) === null || _e === void 0 ? void 0 : _e.home) === null || _f === void 0 ? void 0 : _f.name) === "string" ? item.teams.home.name : "",
            awayName: typeof ((_h = (_g = item === null || item === void 0 ? void 0 : item.teams) === null || _g === void 0 ? void 0 : _g.away) === null || _h === void 0 ? void 0 : _h.name) === "string" ? item.teams.away.name : "",
            hg: toInt((_j = item === null || item === void 0 ? void 0 : item.goals) === null || _j === void 0 ? void 0 : _j.home),
            ag: toInt((_k = item === null || item === void 0 ? void 0 : item.goals) === null || _k === void 0 ? void 0 : _k.away),
            hp: toInt((_m = (_l = item === null || item === void 0 ? void 0 : item.score) === null || _l === void 0 ? void 0 : _l.penalty) === null || _m === void 0 ? void 0 : _m.home),
            ap: toInt((_p = (_o = item === null || item === void 0 ? void 0 : item.score) === null || _o === void 0 ? void 0 : _o.penalty) === null || _p === void 0 ? void 0 : _p.away),
            finished: FINISHED_STATUSES.has(s),
        });
    }
    if (((_r = (_q = data === null || data === void 0 ? void 0 : data.paging) === null || _q === void 0 ? void 0 : _q.total) !== null && _r !== void 0 ? _r : 1) > 1) {
        console.warn(`fetchDetailedFixtures league=${leagueId}: paging.total=${data.paging.total} (>1) – ungepaginiert`);
    }
    return out;
}
function winnerOf(f) {
    if (f.hg === null || f.ag === null)
        return "";
    if (f.hg !== f.ag)
        return f.hg > f.ag ? f.homeName : f.awayName;
    if (f.hp !== null && f.ap !== null && f.hp !== f.ap)
        return f.hp > f.ap ? f.homeName : f.awayName;
    return "";
}
// Plätze 1–3 mit Wettkampf-Rangfolge (Gleichstand teilt den Platz, der Nächste rückt entsprechend nach
// hinten: 1,1,3). Format: "1:A;1:B;3:C" – der Client vergibt daraus 30/15/10 Punkte.
function podiumOf(m) {
    const vals = [...m.values()];
    const entries = [...m]
        .map(([name, v]) => ({ name, rank: 1 + vals.filter((x) => x > v).length }))
        .filter((e) => e.rank <= 3)
        .sort((a, b) => a.rank - b.rank || a.name.localeCompare(b.name));
    return entries.length > 0 ? entries.map((e) => `${e.rank}:${e.name}`).join(";") : null;
}
// Gleichstand an der Spitze → ALLE Führenden kommagetrennt. Wer einen davon getippt hat, bekommt
// die volle Punktzahl (BonusScoringEngine prüft „Tipp ∈ Liste").
function maxOf(m) {
    let bv = -1;
    for (const v of m.values())
        bv = Math.max(bv, v);
    if (bv < 0)
        return null;
    const top = [...m].filter(([, v]) => v === bv).map(([k]) => k);
    return top.length > 0 ? top.join(",") : null;
}
async function deriveForLeague(leagueName, leagueId, season, need, apiKey) {
    var _a, _b, _c, _d, _e, _f, _g, _h, _j;
    const out = new Map();
    const prov = new Map();
    const podFinal = new Map();
    const podProv = new Map();
    const result = { final: out, provisional: prov, podiumFinal: podFinal, podiumProvisional: podProv };
    const wants = (c) => need.has(c);
    const wantsGroup = [...need].some(c => c.startsWith("WM Gruppe "));
    const fixtures = await fetchDetailedFixtures(leagueId, season, apiKey);
    if (fixtures.length === 0)
        return result;
    const anyFinished = fixtures.some(f => f.finished);
    const maxMd = getMaxMatchday(leagueName);
    // Qualifikationsrunden heißen z. B. „1st Qualifying Round - Finals" → dürfen NICHT als Finale/Halbfinale
    // zählen (sonst Sieger/Finalisten aus der Quali, so geschehen bei der Frauen-CL).
    const isQualifyingRound = (r) => /qualif|preliminary|pre-round|^play-?offs?$/i.test(r.trim());
    const isFinalRound = (r) => /final/i.test(r) && !/(semi|quarter|3rd|third|round of|1\/)/i.test(r)
        && !isQualifyingRound(r);
    const isSemiRound = (r) => /semi[-\s]?final/i.test(r) && !isQualifyingRound(r);
    const finalsDone = fixtures.filter(f => isFinalRound(f.round) && f.finished);
    const semisDone = fixtures.filter(f => isSemiRound(f.round) && f.finished);
    const finalFinished = finalsDone.length > 0;
    let leagueFinished = false;
    if (maxMd > 0) {
        const lastMd = fixtures.filter(f => matchdayNo(f.round) === maxMd);
        leagueFinished = lastMd.length > 0 && lastMd.every(f => f.finished);
    }
    const competitionOver = maxMd > 0 ? leagueFinished : finalFinished;
    const wantsLeaguePhase = wants("Ligaphase Top 8") || wants("Ligaphase Tabelle");
    const needStandings = wants("Endtabelle") || wants("Meiste Tore (Team)")
        || wants("Meiste Gegentore") || wantsGroup || wantsLeaguePhase;
    let standings = [];
    if (needStandings && anyFinished)
        standings = await fetchStandingsRows(leagueId, season, apiKey);
    // Endtabelle (Liga). Zwischenstand = aktuelle Tabelle.
    if (wants("Endtabelle") && standings.length > 0) {
        const table = [...standings].sort((a, b) => a.rank - b.rank).map(r => r.teamName).join(",");
        prov.set("Endtabelle", table);
        if (leagueFinished)
            out.set("Endtabelle", table);
    }
    // Ligaphase (CL/EL/ECL, 36 Teams). Lösung für beide Kategorien = komplette Ligaphase-Tabelle;
    // „Top 8" wertet der Client nur für die Plätze 1–8. Endgültig, sobald alle Ligaphase-Spiele beendet sind.
    if (wantsLeaguePhase && standings.length > 0) {
        const phaseFixtures = fixtures.filter(f => /league stage/i.test(f.round));
        const phaseDone = phaseFixtures.length > 0 && phaseFixtures.every(f => f.finished);
        const table = [...standings].sort((a, b) => a.rank - b.rank).map(r => r.teamName).join(",");
        for (const cat of ["Ligaphase Top 8", "Ligaphase Tabelle"]) {
            if (!wants(cat))
                continue;
            prov.set(cat, table);
            if (phaseDone)
                out.set(cat, table);
        }
    }
    // WM-Gruppen. Zwischenstand = aktuelle Gruppentabellen.
    if (wantsGroup && leagueId === WM_LEAGUE_ID && standings.length > 0) {
        const byGroup = new Map();
        for (const r of standings) {
            const letter = (_b = ((_a = r.group) !== null && _a !== void 0 ? _a : "").trim().split(/\s+/).pop()) !== null && _b !== void 0 ? _b : "";
            if (/^[A-L]$/i.test(letter)) {
                const key = letter.toUpperCase();
                byGroup.set(key, [...((_c = byGroup.get(key)) !== null && _c !== void 0 ? _c : []), r]);
            }
        }
        for (const [L, rs] of byGroup) {
            const cat = `WM Gruppe ${L}`;
            if (!wants(cat))
                continue;
            const table = rs.sort((a, b) => a.rank - b.rank).map(r => r.teamName).join(",");
            prov.set(cat, table);
            if (finalFinished)
                out.set(cat, table);
        }
    }
    // Sieger / Finalisten (Finale gespielt) – endgültig, daher auch als Zwischenstand.
    if (finalFinished) {
        const f = finalsDone[finalsDone.length - 1];
        if (wants("Finalisten tippen") && f.homeName && f.awayName) {
            out.set("Finalisten tippen", `${f.homeName},${f.awayName}`);
        }
        if (wants("Sieger tippen")) {
            const w = winnerOf(f);
            if (w)
                out.set("Sieger tippen", w);
        }
    }
    // Halbfinalisten (Halbfinale gespielt).
    if (wants("Halbfinalisten tippen") && semisDone.length > 0) {
        const teams = new Set();
        for (const f of semisDone) {
            if (f.homeName)
                teams.add(f.homeName);
            if (f.awayName)
                teams.add(f.awayName);
        }
        if (teams.size > 0)
            out.set("Halbfinalisten tippen", [...teams].join(","));
    }
    for (const cat of ["Sieger tippen", "Finalisten tippen", "Halbfinalisten tippen"]) {
        const v = out.get(cat);
        if (v)
            prov.set(cat, v);
    }
    // Team-Aggregate aus beendeten Fixtures (Fallback für Pokale ohne Tabelle + Zu-Null).
    const gf = new Map();
    const ga = new Map();
    const cs = new Map();
    // Qualifikations-/Vorrunden zählen nicht (sonst landen z. B. bei der Frauen-CL Quali-Teams vorne).
    for (const f of fixtures) {
        if (!f.finished || f.hg === null || f.ag === null || isQualifyingRound(f.round))
            continue;
        if (f.homeName) {
            gf.set(f.homeName, ((_d = gf.get(f.homeName)) !== null && _d !== void 0 ? _d : 0) + f.hg);
            ga.set(f.homeName, ((_e = ga.get(f.homeName)) !== null && _e !== void 0 ? _e : 0) + f.ag);
            if (f.ag === 0)
                cs.set(f.homeName, ((_f = cs.get(f.homeName)) !== null && _f !== void 0 ? _f : 0) + 1);
        }
        if (f.awayName) {
            gf.set(f.awayName, ((_g = gf.get(f.awayName)) !== null && _g !== void 0 ? _g : 0) + f.ag);
            ga.set(f.awayName, ((_h = ga.get(f.awayName)) !== null && _h !== void 0 ? _h : 0) + f.hg);
            if (f.hg === 0)
                cs.set(f.awayName, ((_j = cs.get(f.awayName)) !== null && _j !== void 0 ? _j : 0) + 1);
        }
    }
    // Saison-Aggregate: Zwischenstand sobald gespielt wird, endgültig erst bei Wettbewerbsende.
    if (anyFinished) {
        // Werte je Team/Spieler → Sieger (alle Führenden) + Podium (Plätze 1–3).
        const setBoth = (cat, values) => {
            const v = maxOf(values);
            if (!v)
                return;
            const pod = podiumOf(values);
            prov.set(cat, v);
            if (pod)
                podProv.set(cat, pod);
            if (competitionOver) {
                out.set(cat, v);
                if (pod)
                    podFinal.set(cat, pod);
            }
        };
        const fromStandings = (sel) => {
            const m = new Map();
            for (const r of standings)
                m.set(r.teamName, sel(r));
            return m;
        };
        if (wants("Meiste Tore (Team)")) {
            setBoth("Meiste Tore (Team)", standings.length > 0 ? fromStandings(r => r.gf) : gf);
        }
        if (wants("Meiste Gegentore")) {
            setBoth("Meiste Gegentore", standings.length > 0 ? fromStandings(r => r.ga) : ga);
        }
        if (wants("Meiste Zu-Null-Spiele")) {
            setBoth("Meiste Zu-Null-Spiele", cs);
        }
        if (wants("Torschützenkönig")) {
            setBoth("Torschützenkönig", await fetchPlayerValues("topscorers", leagueId, season, apiKey));
        }
        if (wants("Meiste Vorlagen")) {
            setBoth("Meiste Vorlagen", await fetchPlayerValues("topassists", leagueId, season, apiKey));
        }
    }
    return result;
}
/// Liga-IDs, in denen seit dem letzten Lauf ein Spiel zu Ende gegangen ist. 2 API-Calls (heute + gestern,
/// alle Ligen in einer Antwort). null = alles neu rechnen (erster Lauf oder letzter Volllauf > 24 h her).
async function leaguesWithNewlyFinishedMatches(apiKey) {
    var _a, _b, _c, _d;
    const stateRef = db.collection("system").doc("bonusDerivation");
    const state = (_a = (await stateRef.get()).data()) !== null && _a !== void 0 ? _a : {};
    const seen = new Set(Array.isArray(state.seenFinished) ? state.seenFinished : []);
    const lastFull = typeof state.lastFullRunMs === "number" ? state.lastFullRunMs : 0;
    const day = (offsetDays) => new Date(Date.now() + offsetDays * 86400000).toLocaleDateString("sv-SE", { timeZone: "Europe/Berlin" });
    const finishedNow = new Map(); // fixtureId → leagueId
    for (const d of [day(-1), day(0)]) {
        const data = await apiGet(`/fixtures?date=${d}&timezone=Europe/Berlin`, apiKey);
        for (const f of (_b = data === null || data === void 0 ? void 0 : data.response) !== null && _b !== void 0 ? _b : []) {
            if (["FT", "AET", "PEN"].includes((_d = (_c = f === null || f === void 0 ? void 0 : f.fixture) === null || _c === void 0 ? void 0 : _c.status) === null || _d === void 0 ? void 0 : _d.short)) {
                finishedNow.set(f.fixture.id, f.league.id);
            }
        }
    }
    const fullRunDue = Date.now() - lastFull > 24 * 3600 * 1000;
    const changed = new Set();
    for (const [fid, lid] of finishedNow)
        if (!seen.has(fid))
            changed.add(lid);
    await stateRef.set(Object.assign(Object.assign({ seenFinished: [...finishedNow.keys()] }, (fullRunDue ? { lastFullRunMs: Date.now() } : {})), { lastRunMs: Date.now() }), { merge: true });
    return fullRunDue ? null : changed;
}
/// onlyLeagueIds: nur diese Ligen neu ableiten (null = alle).
async function runBonusDerivation(onlyLeagueIds = null) {
    var _a, _b, _c, _d, _e, _f, _g;
    const apiKey = (_a = process.env.API_FOOTBALL_KEY) !== null && _a !== void 0 ? _a : "";
    const comms = [];
    const neededByLeague = new Map();
    const communityRefs = await db.collection("communities").listDocuments();
    for (const cRef of communityRefs) {
        const c = (_b = (await cRef.get()).data()) !== null && _b !== void 0 ? _b : {};
        const activeLeagues = Array.isArray(c.activeLeagues) ? c.activeLeagues : [];
        const perLeague = ((_c = c.activeBonusCategoriesPerLeague) !== null && _c !== void 0 ? _c : {});
        // Leeres Array = „nicht konfiguriert" (NICHT „keine Kategorie aktiv") — spiegelt
        // CommunityModel.globalBonusCats im Client. Ohne das leiten Communities mit leerem Feld nie
        // korrekte Antworten ab und bekommen dauerhaft keine Bonus-Punkte.
        const globalCats = Array.isArray(c.activeBonusCategories) && c.activeBonusCategories.length > 0
            ? c.activeBonusCategories
            : null;
        const wanted = new Map();
        for (const leagueName of activeLeagues) {
            const lid = COMMUNITY_LEAGUE_ID[leagueName];
            if (!lid || lid === 9999)
                continue;
            const catsArr = (_e = (((_d = perLeague[leagueName]) === null || _d === void 0 ? void 0 : _d.length) ? perLeague[leagueName] : globalCats)) !== null && _e !== void 0 ? _e : ALL_BONUS_CATEGORIES;
            const derivable = catsArr.filter((cat) => !MANUAL_BONUS_CATEGORIES.has(cat));
            if (derivable.length === 0)
                continue;
            const set = new Set(derivable);
            wanted.set(leagueName, set);
            const need = (_f = neededByLeague.get(leagueName)) !== null && _f !== void 0 ? _f : new Set();
            for (const cat of set)
                need.add(cat);
            neededByLeague.set(leagueName, need);
        }
        if (wanted.size > 0)
            comms.push({ ref: cRef, wanted });
    }
    // Pass 2: je Liga EINMAL Daten laden + Antworten ableiten (Kosten = distinkte Ligen).
    // Kleine Drossel zwischen den Ligen, damit die vielen /fixtures + /standings + /players-Calls nicht in
    // das per-Minute-Rate-Limit laufen (sonst fehlen Kategorien wie Torschützenkönig/Vorlagen).
    const derivedByLeague = new Map();
    const podiumByLeague = new Map();
    let first = true;
    for (const [leagueName, need] of neededByLeague) {
        const lid = COMMUNITY_LEAGUE_ID[leagueName];
        if (onlyLeagueIds && !onlyLeagueIds.has(lid))
            continue;
        if (!first)
            await new Promise((r) => setTimeout(r, 300));
        first = false;
        const { final: derived, provisional, podiumFinal, podiumProvisional } = await deriveForLeague(leagueName, lid, seasonFor(lid), need, apiKey);
        if (derived.size > 0)
            derivedByLeague.set(leagueName, derived);
        if (podiumFinal.size > 0)
            podiumByLeague.set(leagueName, podiumFinal);
        // Zwischenstand global je Wettbewerb (gleich für alle Communities) – nur Vorschau im Bonus-Reiter.
        // Vollständig überschreiben (kein merge), damit veraltete Kategorien verschwinden.
        await db.collection("bonusProvisional").doc(leagueName).set({
            answers: Object.fromEntries(provisional),
            podium: Object.fromEntries(podiumProvisional),
            updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        });
        console.log(`recomputeBonusCorrectAnswers "${leagueName}": final=${[...derived.keys()].join(" | ") || "–"} provisional=${provisional.size}`);
    }
    // Pass 3: pro Community schreiben (nur gewünschte ∩ abgeleitete Kategorien).
    // WICHTIG: verschachtelte `answers`-Map schreiben (NICHT gepunktete Keys wie `answers.X` – die werden bei
    // .set({merge:true}) als WÖRTLICHE Feldnamen angelegt, statt in die Map, und der Client findet sie nicht).
    // {merge:true} führt für die `answers`-Map einen Deep-Merge durch → bestehende (z. B. manuelle) Antworten
    // bleiben erhalten.
    for (const { ref, wanted } of comms) {
        let batch = db.batch();
        let pending = 0;
        for (const [leagueName, wantSet] of wanted) {
            const derived = derivedByLeague.get(leagueName);
            if (!derived)
                continue;
            const answers = {};
            for (const [cat, val] of derived) {
                if (wantSet.has(cat))
                    answers[cat] = val;
            }
            if (Object.keys(answers).length === 0)
                continue;
            const podium = {};
            for (const [cat, val] of (_g = podiumByLeague.get(leagueName)) !== null && _g !== void 0 ? _g : new Map()) {
                if (wantSet.has(cat))
                    podium[cat] = val;
            }
            // `season` markiert die Wertung als „neue Regeln" (30/20/10 usw.). Auswertungen ohne `season`
            // (vor Dez. 2026) wertet der Client nach den alten Regeln – nicht rückwirkend. Solche Alt-Auswertungen
            // nicht anfassen, solange das Ergebnis gleich ist (sonst bekämen sie beim nächsten Lauf `season`).
            // Weicht das Ergebnis ab (= neue Saison desselben Wettbewerbs), wird normal neu geschrieben.
            // Alt-Auswertungen tragen `legacySeason` (die Saison, zu der sie gehören). Solange der Wettbewerb in
            // derselben Saison ist, bleiben sie eingefroren; erst ein neues Turnier/eine neue Saison wird neu
            // (mit `season` = neue Regeln) geschrieben.
            const docRef = ref.collection("bonusCorrectAnswers").doc(leagueName);
            const existing = (await docRef.get()).data();
            if (existing && existing.season === undefined
                && existing.legacySeason === seasonFor(COMMUNITY_LEAGUE_ID[leagueName])) {
                continue;
            }
            batch.set(docRef, { answers, podium, season: seasonFor(COMMUNITY_LEAGUE_ID[leagueName]), source: "auto",
                updatedAt: admin.firestore.FieldValue.serverTimestamp() }, { merge: true });
            pending++;
            if (pending >= 450) {
                await batch.commit();
                batch = db.batch();
                pending = 0;
            }
        }
        if (pending > 0)
            await batch.commit();
    }
}
exports.recomputeBonusCorrectAnswers = functions
    .region(REGION)
    .runWith({ secrets: ["API_FOOTBALL_KEY"], timeoutSeconds: 540, memory: "512MB" })
    // Stündlich, aber nur Wettbewerbe mit seit dem letzten Lauf beendeten Spielen (+ 1× täglich alles).
    // An spielfreien Tagen kostet ein Lauf nur 2 API-Calls.
    .pubsub.schedule("every 60 minutes")
    .timeZone("Europe/Berlin")
    .onRun(async () => {
    var _a;
    const apiKey = (_a = process.env.API_FOOTBALL_KEY) !== null && _a !== void 0 ? _a : "";
    const only = await leaguesWithNewlyFinishedMatches(apiKey);
    if (only && only.size === 0) {
        console.log("recomputeBonusCorrectAnswers: keine neu beendeten Spiele – nichts zu tun");
        return null;
    }
    await runBonusDerivation(only);
    return null;
});
// Manueller Trigger für einmaligen Backfill / Reruns (nur Admin).
exports.backfillBonusCorrectAnswers = functions
    .region(REGION)
    .runWith({ secrets: ["API_FOOTBALL_KEY"], timeoutSeconds: 540, memory: "512MB" })
    .https.onCall(async (_data, context) => {
    var _a, _b, _c, _d;
    if (((_b = (_a = context.auth) === null || _a === void 0 ? void 0 : _a.token) === null || _b === void 0 ? void 0 : _b.email) !== "benni.diedrich@gmail.com" || ((_d = (_c = context.auth) === null || _c === void 0 ? void 0 : _c.token) === null || _d === void 0 ? void 0 : _d.email_verified) !== true) {
        throw new functions.https.HttpsError("permission-denied", "admin only");
    }
    await runBonusDerivation();
    return { ok: true };
});
// ─────────────────────────────────────────────────────────────────────────────
// LIVE ACTIVITIES – Spielstand per Push an Sperrbildschirm/Dynamic Island
// Läuft jede Minute, tut aber nur etwas, wenn aktive Live Activities für Spiele rund um den Anpfiff
// existieren (sonst 1 Firestore-Abfrage, 0 API-Calls). Versand über FCM HTTP v1 mit `live_activity_token`.
// ─────────────────────────────────────────────────────────────────────────────
const LIVE_ACTIVITY_END_STATUSES = new Set(["FT", "AET", "PEN", "AWD", "WO", "CANC", "ABD", "PST"]);
async function sendLiveActivityPush(fcmToken, liveActivityToken, event, aps) {
    const nowSec = Math.floor(Date.now() / 1000);
    const fullAps = Object.assign({ timestamp: nowSec, event }, aps);
    if (event === "end")
        fullAps["dismissal-date"] = nowSec + 30 * 60; // Endstand noch 30 Min. sichtbar
    try {
        await admin.messaging().send({
            token: fcmToken,
            apns: {
                liveActivityToken,
                headers: { "apns-priority": "10" },
                payload: { aps: fullAps },
            },
        });
        return true;
    }
    catch (e) {
        functions.logger.warn("live_activity_push_failed", { event, error: String(e).slice(0, 300) });
        return false;
    }
}
// ── Automatischer Start beim Anpfiff (Push-to-Start, iOS 17.2+) ──
// Getippte Spiele mit Anpfiff im Fenster [−3 Min., +1 Min.] → Live Activity per Push starten, sofern der Nutzer
// einen Start-Token gemeldet und die Einstellung nicht ausgeschaltet hat. Je Spiel und Nutzer genau einmal
// (liveActivityStarts/{fid}_{uid}). Die App meldet danach selbst den Update-Token → normale Updates oben.
const LA_START_TEXT = {
    de: (h, a, th, ta) => `Anpfiff: ${h} – ${a} · Dein Tipp ${th}:${ta}`,
    en: (h, a, th, ta) => `Kick-off: ${h} – ${a} · Your tip ${th}:${ta}`,
    fr: (h, a, th, ta) => `Coup d'envoi : ${h} – ${a} · Ton prono ${th}:${ta}`,
    it: (h, a, th, ta) => `Calcio d'inizio: ${h} – ${a} · Il tuo pronostico ${th}:${ta}`,
    es: (h, a, th, ta) => `Saque inicial: ${h} – ${a} · Tu pronóstico ${th}:${ta}`,
    da: (h, a, th, ta) => `Kampstart: ${h} – ${a} · Dit tip ${th}:${ta}`,
    nl: (h, a, th, ta) => `Aftrap: ${h} – ${a} · Jouw voorspelling ${th}:${ta}`,
};
const APPLE_REFERENCE_EPOCH_SEC = 978307200; // Swift-Date (JSONDecoder-Standard) zählt ab 01.01.2001
async function autoStartLiveActivities(apiKey) {
    var _a, _b, _c, _d, _e, _f, _g, _h, _j, _k, _l, _m, _o, _p, _q, _r, _s, _t, _u, _v, _w, _x, _y, _z, _0, _1, _2;
    const now = Date.now();
    const betsSnap = await db.collectionGroup("bets")
        .where("kickoff", ">=", admin.firestore.Timestamp.fromMillis(now - 3 * 60 * 1000))
        .where("kickoff", "<=", admin.firestore.Timestamp.fromMillis(now + 60 * 1000))
        .get();
    if (betsSnap.empty)
        return;
    const byUser = new Map();
    for (const doc of betsSnap.docs) {
        if (((_a = doc.ref.parent.parent) === null || _a === void 0 ? void 0 : _a.parent.id) !== "communities")
            continue;
        const d = doc.data();
        const fid = toInt(d.fixtureId), th = toInt(d.homeGoals), ta = toInt(d.awayGoals), k = kickoffMs(d.kickoff);
        const uid = typeof d.userId === "string" ? d.userId : "";
        if (!uid || fid === null || th === null || ta === null || k === null)
            continue;
        const m = (_b = byUser.get(uid)) !== null && _b !== void 0 ? _b : new Map();
        const t = (_c = m.get(fid)) !== null && _c !== void 0 ? _c : { fid, th, ta, kickoff: k, communities: new Set() };
        t.communities.add(doc.ref.parent.parent.id);
        m.set(fid, t);
        byUser.set(uid, m);
    }
    if (byUser.size === 0)
        return;
    const users = await db.getAll(...[...byUser.keys()].map((u) => db.collection("users").doc(u)));
    const todo = [];
    for (const u of users) {
        const data = (_d = u.data()) !== null && _d !== void 0 ? _d : {};
        if (data.liveActivityAutoStart === false)
            continue;
        if (typeof data.liveActivityStartToken !== "string" || typeof data.fcmToken !== "string")
            continue;
        const lang = PUSH_LANGS.includes(data.language) ? data.language : "de";
        // Höchstens 4 gleichzeitig starten (iOS begrenzt Live Activities je App).
        const tips = [...((_f = (_e = byUser.get(u.id)) === null || _e === void 0 ? void 0 : _e.values()) !== null && _f !== void 0 ? _f : [])].sort((a, b) => a.kickoff - b.kickoff).slice(0, 4);
        for (const tip of tips) {
            try {
                await db.collection("liveActivityStarts").doc(`${tip.fid}_${u.id}`)
                    .create({ userId: u.id, fixtureId: tip.fid, at: admin.firestore.FieldValue.serverTimestamp() });
            }
            catch (_3) {
                continue; // schon gestartet
            }
            todo.push({ uid: u.id, fcm: data.fcmToken, startToken: data.liveActivityStartToken, lang, tip });
        }
    }
    if (todo.length === 0)
        return;
    // Manuell gestartete Live Activities nicht doppeln.
    const running = await db.collection("liveActivities").where("active", "==", true).get();
    const runningKeys = new Set(running.docs.map((d) => `${d.data().fixtureId}_${d.data().userId}`));
    const fids = [...new Set(todo.map((t) => t.tip.fid))];
    const info = new Map();
    const leagueNameById = new Map(Object.entries(COMMUNITY_LEAGUE_ID).map(([n, id]) => [id, n]));
    for (let i = 0; i < fids.length; i += 20) {
        const data = await apiGet(`/fixtures?ids=${fids.slice(i, i + 20).join("-")}`, apiKey);
        for (const f of (_g = data === null || data === void 0 ? void 0 : data.response) !== null && _g !== void 0 ? _g : []) {
            info.set(f.fixture.id, {
                home: (_k = (_j = (_h = f.teams) === null || _h === void 0 ? void 0 : _h.home) === null || _j === void 0 ? void 0 : _j.name) !== null && _k !== void 0 ? _k : "", away: (_o = (_m = (_l = f.teams) === null || _l === void 0 ? void 0 : _l.away) === null || _m === void 0 ? void 0 : _m.name) !== null && _o !== void 0 ? _o : "",
                league: (_s = (_q = leagueNameById.get((_p = f.league) === null || _p === void 0 ? void 0 : _p.id)) !== null && _q !== void 0 ? _q : (_r = f.league) === null || _r === void 0 ? void 0 : _r.name) !== null && _s !== void 0 ? _s : "",
                h: (_u = (_t = f.goals) === null || _t === void 0 ? void 0 : _t.home) !== null && _u !== void 0 ? _u : 0, a: (_w = (_v = f.goals) === null || _v === void 0 ? void 0 : _v.away) !== null && _w !== void 0 ? _w : 0,
                s: (_z = (_y = (_x = f.fixture) === null || _x === void 0 ? void 0 : _x.status) === null || _y === void 0 ? void 0 : _y.short) !== null && _z !== void 0 ? _z : "NS", e: (_2 = (_1 = (_0 = f.fixture) === null || _0 === void 0 ? void 0 : _0.status) === null || _1 === void 0 ? void 0 : _1.elapsed) !== null && _2 !== void 0 ? _2 : null,
            });
        }
    }
    let started = 0;
    for (const t of todo) {
        if (runningKeys.has(`${t.tip.fid}_${t.uid}`))
            continue;
        const f = info.get(t.tip.fid);
        if (!f || LIVE_ACTIVITY_END_STATUSES.has(f.s))
            continue;
        const ok = await sendLiveActivityPush(t.fcm, t.startToken, "start", {
            "content-state": { homeGoals: f.h, awayGoals: f.a, status: f.s, elapsed: f.e },
            "attributes-type": "LiveMatchAttributes",
            attributes: {
                fixtureId: t.tip.fid, league: f.league, homeTeam: f.home, awayTeam: f.away,
                kickoff: Math.floor(t.tip.kickoff / 1000) - APPLE_REFERENCE_EPOCH_SEC,
                tipHome: t.tip.th, tipAway: t.tip.ta, communityCount: t.tip.communities.size,
            },
            "stale-date": Math.floor(t.tip.kickoff / 1000) + 3 * 3600,
            // Ohne dieses Flag erzeugt iOS für vom Server gestartete Activities keinen Update-Token →
            // Spielstand und Punkte bleiben stehen (nur die Uhr läuft lokal weiter).
            "input-push-token": 1,
            alert: { title: "ONE Kick", body: LA_START_TEXT[t.lang](f.home, f.away, t.tip.th, t.tip.ta) },
        });
        if (ok)
            started++;
    }
    console.log(`autoStartLiveActivities: candidates=${todo.length} started=${started}`);
}
exports.updateLiveActivities = functions
    .region(REGION)
    .runWith({ secrets: ["API_FOOTBALL_KEY"], timeoutSeconds: 60, memory: "256MB" })
    .pubsub.schedule("every 1 minutes")
    .timeZone("Europe/Berlin")
    .onRun(async () => {
    var _a, _b, _c, _d, _e, _f, _g, _h, _j, _k, _l, _m, _o, _p, _q, _r;
    try {
        await autoStartLiveActivities((_a = process.env.API_FOOTBALL_KEY) !== null && _a !== void 0 ? _a : "");
    }
    catch (e) {
        console.error("autoStartLiveActivities failed", e);
    }
    const snap = await db.collection("liveActivities").where("active", "==", true).get();
    if (snap.empty)
        return null;
    const now = Date.now();
    const relevant = [];
    for (const doc of snap.docs) {
        const k = kickoffMs(doc.data().kickoff);
        if (k === null || now > k + 4 * 3600 * 1000) {
            await doc.ref.update({ active: false }); // längst vorbei → aufräumen
            continue;
        }
        if (now >= k - 15 * 60 * 1000)
            relevant.push(doc); // ab 15 Min. vor Anpfiff
    }
    if (relevant.length === 0)
        return null;
    // Aktuelle Stände: 1 API-Call je 20 Spiele.
    const apiKey = (_b = process.env.API_FOOTBALL_KEY) !== null && _b !== void 0 ? _b : "";
    const fixtureIds = [...new Set(relevant.map((d) => toInt(d.data().fixtureId)).filter((x) => x !== null))];
    const stateByFixture = new Map();
    for (let i = 0; i < fixtureIds.length; i += 20) {
        const chunk = fixtureIds.slice(i, i + 20);
        const data = await apiGet(`/fixtures?ids=${chunk.join("-")}`, apiKey);
        for (const f of (_c = data === null || data === void 0 ? void 0 : data.response) !== null && _c !== void 0 ? _c : []) {
            stateByFixture.set(f.fixture.id, {
                homeGoals: (_e = (_d = f.goals) === null || _d === void 0 ? void 0 : _d.home) !== null && _e !== void 0 ? _e : 0,
                awayGoals: (_g = (_f = f.goals) === null || _f === void 0 ? void 0 : _f.away) !== null && _g !== void 0 ? _g : 0,
                status: (_k = (_j = (_h = f.fixture) === null || _h === void 0 ? void 0 : _h.status) === null || _j === void 0 ? void 0 : _j.short) !== null && _k !== void 0 ? _k : "NS",
                elapsed: (_o = (_m = (_l = f.fixture) === null || _l === void 0 ? void 0 : _l.status) === null || _m === void 0 ? void 0 : _m.elapsed) !== null && _o !== void 0 ? _o : null,
            });
        }
    }
    const fcmByUser = new Map();
    for (const doc of relevant) {
        const d = doc.data();
        const fid = toInt(d.fixtureId);
        const state = fid !== null ? stateByFixture.get(fid) : undefined;
        if (!state || typeof d.pushToken !== "string")
            continue;
        // Nur senden, wenn sich etwas geändert hat (spart Pushes; Minute zählt mit).
        const signature = `${state.homeGoals}:${state.awayGoals}:${state.status}:${state.elapsed}`;
        const finished = LIVE_ACTIVITY_END_STATUSES.has(state.status);
        if (signature === d.lastSent && !finished)
            continue;
        if (!fcmByUser.has(d.userId)) {
            const u = await db.collection("users").doc(d.userId).get();
            fcmByUser.set(d.userId, (_p = u.data()) === null || _p === void 0 ? void 0 : _p.fcmToken);
        }
        const fcmToken = fcmByUser.get(d.userId);
        if (!fcmToken)
            continue;
        const ok = await sendLiveActivityPush(fcmToken, d.pushToken, finished ? "end" : "update", { "content-state": state });
        await doc.ref.update(Object.assign(Object.assign({ lastSent: signature }, (finished || (!ok && ((_q = d.failures) !== null && _q !== void 0 ? _q : 0) >= 4) ? { active: false } : {})), { failures: ok ? 0 : ((_r = d.failures) !== null && _r !== void 0 ? _r : 0) + 1 }));
    }
    return null;
});
// ─────────────────────────────────────────────────────────────────────────────
// LIVE-STÄNDE FÜR DAS WIDGET „Laufende Spiele"
// Alle 5 Min. die laufenden Spiele der App-Wettbewerbe in `liveScores/current` (öffentlich lesbar –
// reine Spielstände, keine Nutzerdaten). Gerade beendete Spiele bleiben 3 h mit Endstand drin.
// Kosten: 1 API-Call je Lauf (+1, wenn Spiele frisch beendet wurden).
// ─────────────────────────────────────────────────────────────────────────────
exports.publishLiveScores = functions
    .region(REGION)
    .runWith({ secrets: ["API_FOOTBALL_KEY"], timeoutSeconds: 60, memory: "256MB" })
    .pubsub.schedule("every 5 minutes")
    .timeZone("Europe/Berlin")
    .onRun(async () => {
    var _a, _b, _c, _d, _e, _f, _g, _h, _j, _k, _l, _m, _o, _p, _q, _r, _s, _t, _u, _v, _w, _x, _y, _z, _0, _1, _2, _3, _4, _5, _6;
    const apiKey = (_a = process.env.API_FOOTBALL_KEY) !== null && _a !== void 0 ? _a : "";
    const appLeagues = new Set(Object.values(COMMUNITY_LEAGUE_ID));
    const ref = db.collection("liveScores").doc("current");
    const prev = ((_c = (_b = (await ref.get()).data()) === null || _b === void 0 ? void 0 : _b.scores) !== null && _c !== void 0 ? _c : {});
    const scores = {};
    const now = Date.now();
    const data = await apiGet("/fixtures?live=all", apiKey);
    for (const f of (_d = data === null || data === void 0 ? void 0 : data.response) !== null && _d !== void 0 ? _d : []) {
        if (!appLeagues.has((_e = f.league) === null || _e === void 0 ? void 0 : _e.id))
            continue;
        scores[String(f.fixture.id)] = {
            h: (_g = (_f = f.goals) === null || _f === void 0 ? void 0 : _f.home) !== null && _g !== void 0 ? _g : 0, a: (_j = (_h = f.goals) === null || _h === void 0 ? void 0 : _h.away) !== null && _j !== void 0 ? _j : 0,
            s: (_m = (_l = (_k = f.fixture) === null || _k === void 0 ? void 0 : _k.status) === null || _l === void 0 ? void 0 : _l.short) !== null && _m !== void 0 ? _m : "LIVE", e: (_q = (_p = (_o = f.fixture) === null || _o === void 0 ? void 0 : _o.status) === null || _p === void 0 ? void 0 : _p.elapsed) !== null && _q !== void 0 ? _q : null,
            k: ((_s = (_r = f.fixture) === null || _r === void 0 ? void 0 : _r.timestamp) !== null && _s !== void 0 ? _s : 0) * 1000, t: now,
        };
    }
    // Nicht mehr live → Endstand einmal per ID holen und 3 h behalten.
    const gone = Object.keys(prev).filter((id) => !scores[id]);
    const needFinal = gone.filter((id) => { var _a; return !LIVE_ACTIVITY_END_STATUSES.has((_a = prev[id]) === null || _a === void 0 ? void 0 : _a.s); });
    if (needFinal.length > 0) {
        for (let i = 0; i < needFinal.length; i += 20) {
            const res = await apiGet(`/fixtures?ids=${needFinal.slice(i, i + 20).join("-")}`, apiKey);
            for (const f of (_t = res === null || res === void 0 ? void 0 : res.response) !== null && _t !== void 0 ? _t : []) {
                prev[String(f.fixture.id)] = {
                    h: (_v = (_u = f.goals) === null || _u === void 0 ? void 0 : _u.home) !== null && _v !== void 0 ? _v : 0, a: (_x = (_w = f.goals) === null || _w === void 0 ? void 0 : _w.away) !== null && _x !== void 0 ? _x : 0,
                    s: (_0 = (_z = (_y = f.fixture) === null || _y === void 0 ? void 0 : _y.status) === null || _z === void 0 ? void 0 : _z.short) !== null && _0 !== void 0 ? _0 : "FT", e: (_3 = (_2 = (_1 = f.fixture) === null || _1 === void 0 ? void 0 : _1.status) === null || _2 === void 0 ? void 0 : _2.elapsed) !== null && _3 !== void 0 ? _3 : null,
                    k: ((_5 = (_4 = f.fixture) === null || _4 === void 0 ? void 0 : _4.timestamp) !== null && _5 !== void 0 ? _5 : 0) * 1000, t: now,
                };
            }
        }
    }
    for (const id of gone) {
        const p = prev[id];
        if (p && now - ((_6 = p.t) !== null && _6 !== void 0 ? _6 : 0) < 3 * 3600 * 1000)
            scores[id] = p;
    }
    await ref.set({ scores, updatedAt: admin.firestore.FieldValue.serverTimestamp() });
    return null;
});
const INSIGHT_SKIP_STATUSES = new Set(["PST", "CANC"]);
const INSIGHTS_DEADLINE_MS = 480000;
// Gedrosselt auf höchstens 2 Abrufe pro Sekunde (120/Min.): Das Minutenlimit von API-Football (300/Min.) teilen
// sich Job, Proxy (App-Nutzer) und die anderen Jobs – ohne Bremse riss der erste Lauf das Limit (903 Abrufe in 3 Min.).
let lastInsightCall = 0;
async function countedGet(path, apiKey, counter) {
    const wait = lastInsightCall + 500 - Date.now();
    if (wait > 0)
        await new Promise((r) => setTimeout(r, wait));
    lastInsightCall = Date.now();
    counter.n++;
    return apiGet(path, apiKey);
}
async function communityLeagueIds() {
    const snap = await db.collection("communities").select("activeLeagues").get();
    const ids = new Set();
    for (const d of snap.docs) {
        const al = d.get("activeLeagues");
        if (!Array.isArray(al))
            continue;
        for (const name of al) {
            const id = typeof name === "string" ? COMMUNITY_LEAGUE_ID[name] : undefined;
            if (id && id !== 9999)
                ids.add(id);
        }
    }
    return [...ids].sort((a, b) => a - b);
}
function parseRating(v) {
    if (v === null || v === undefined)
        return null;
    const n = parseFloat(String(v));
    return Number.isFinite(n) && n > 0 ? n : null;
}
// 1) leagueStats/{leagueId}
async function buildLeagueStats(leagueId, season, finishedCount, apiKey, counter) {
    var _a, _b, _c, _d, _e, _f, _g, _h, _j, _k, _l, _m, _o, _p, _q, _r, _s, _t;
    const ref = db.collection("leagueStats").doc(String(leagueId));
    // Kein beendetes Spiel → keine Statistik möglich; seit dem letzten Lauf kein neues Spiel → unverändert.
    if (finishedCount === 0)
        return;
    if (finishedCount !== null) {
        const prev = (await ref.get()).data();
        if (prev && prev.season === season && prev.basedOnFinished === finishedCount)
            return;
    }
    const rows = new Map();
    let totalPages = 1;
    for (let page = 1; page <= Math.min(totalPages, 40); page++) {
        const data = await countedGet(`/players?league=${leagueId}&season=${season}&page=${page}`, apiKey, counter);
        if (!data) {
            if (page === 1)
                return;
            throw new Error(`players page ${page} fehlgeschlagen`);
        }
        if (page === 1) {
            if (!Array.isArray(data.response) || data.response.length === 0)
                return;
            totalPages = (_b = toInt((_a = data === null || data === void 0 ? void 0 : data.paging) === null || _a === void 0 ? void 0 : _a.total)) !== null && _b !== void 0 ? _b : 1;
        }
        for (const item of (_c = data.response) !== null && _c !== void 0 ? _c : []) {
            const pid = toInt((_d = item === null || item === void 0 ? void 0 : item.player) === null || _d === void 0 ? void 0 : _d.id);
            if (pid === null)
                continue;
            const stats = ((_e = item === null || item === void 0 ? void 0 : item.statistics) !== null && _e !== void 0 ? _e : []).filter((s) => { var _a; return ((_a = s === null || s === void 0 ? void 0 : s.league) === null || _a === void 0 ? void 0 : _a.id) === leagueId; });
            for (const s of stats) {
                const games = (_g = toInt((_f = s === null || s === void 0 ? void 0 : s.games) === null || _f === void 0 ? void 0 : _f.appearences)) !== null && _g !== void 0 ? _g : 0;
                const existing = rows.get(pid);
                if (existing && existing.games >= games)
                    continue;
                rows.set(pid, {
                    id: pid,
                    name: typeof ((_h = item === null || item === void 0 ? void 0 : item.player) === null || _h === void 0 ? void 0 : _h.name) === "string" ? item.player.name : "",
                    team: typeof ((_j = s === null || s === void 0 ? void 0 : s.team) === null || _j === void 0 ? void 0 : _j.name) === "string" ? s.team.name : "",
                    teamId: (_l = toInt((_k = s === null || s === void 0 ? void 0 : s.team) === null || _k === void 0 ? void 0 : _k.id)) !== null && _l !== void 0 ? _l : 0,
                    photo: typeof ((_m = item === null || item === void 0 ? void 0 : item.player) === null || _m === void 0 ? void 0 : _m.photo) === "string" ? item.player.photo : "",
                    games,
                    rating: parseRating((_o = s === null || s === void 0 ? void 0 : s.games) === null || _o === void 0 ? void 0 : _o.rating),
                    position: typeof ((_p = s === null || s === void 0 ? void 0 : s.games) === null || _p === void 0 ? void 0 : _p.position) === "string" ? s.games.position : "",
                    saves: (_r = toInt((_q = s === null || s === void 0 ? void 0 : s.goals) === null || _q === void 0 ? void 0 : _q.saves)) !== null && _r !== void 0 ? _r : 0,
                    conceded: (_t = toInt((_s = s === null || s === void 0 ? void 0 : s.goals) === null || _s === void 0 ? void 0 : _s.conceded)) !== null && _t !== void 0 ? _t : 0,
                });
            }
        }
    }
    if (totalPages > 40)
        console.warn(`leagueStats ${leagueId}: ${totalPages} Seiten, nur 40 gelesen`);
    const all = [...rows.values()].filter((r) => r.games > 0);
    if (all.length === 0)
        return;
    const maxApps = Math.max(...all.map((r) => r.games));
    const minGames = Math.max(3, Math.ceil(0.4 * maxApps));
    const round2 = (x) => Math.round(x * 100) / 100;
    const base = (r) => ({ id: r.id, name: r.name, team: r.team, teamId: r.teamId, photo: r.photo, games: r.games });
    const byRating = (a, b) => { var _a, _b; return ((_a = b.rating) !== null && _a !== void 0 ? _a : 0) - ((_b = a.rating) !== null && _b !== void 0 ? _b : 0) || b.games - a.games; };
    const rated = all.filter((r) => r.rating !== null && r.games >= minGames);
    const topRated = [...rated].sort(byRating).slice(0, 20)
        .map((r) => (Object.assign(Object.assign({}, base(r)), { value: round2(r.rating) })));
    const appearances = [...all].sort((a, b) => { var _a, _b; return b.games - a.games || ((_a = b.rating) !== null && _a !== void 0 ? _a : 0) - ((_b = a.rating) !== null && _b !== void 0 ? _b : 0); })
        .slice(0, 20).map((r) => (Object.assign(Object.assign({}, base(r)), { value: r.games })));
    const goalkeepers = rated.filter((r) => r.position === "Goalkeeper").sort(byRating).slice(0, 20)
        .map((r) => (Object.assign(Object.assign({}, base(r)), { value: round2(r.rating), saves: r.saves, conceded: r.conceded })));
    await ref.set({
        season, topRated, appearances, goalkeepers,
        basedOnFinished: finishedCount !== null && finishedCount !== void 0 ? finishedCount : null,
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
    });
}
// 2) teamOfMatchday/{leagueId}
async function buildTeamOfMatchday(leagueId, season, fixtures, apiKey, counter) {
    var _a, _b, _c, _d, _e, _f, _g, _h, _j, _k, _l, _m, _o, _p;
    const byRound = new Map();
    for (const f of fixtures) {
        const m = /^Regular Season - (\d+)$/.exec(typeof ((_a = f === null || f === void 0 ? void 0 : f.league) === null || _a === void 0 ? void 0 : _a.round) === "string" ? f.league.round : "");
        if (!m)
            continue;
        const n = Number(m[1]);
        if (!byRound.has(n))
            byRound.set(n, []);
        byRound.get(n).push(f);
    }
    if (byRound.size === 0)
        return;
    let matchday = null;
    let roundFixtures = [];
    for (const n of [...byRound.keys()].sort((a, b) => b - a)) {
        const relevant = byRound.get(n).filter((f) => { var _a, _b; return !INSIGHT_SKIP_STATUSES.has((_b = (_a = f === null || f === void 0 ? void 0 : f.fixture) === null || _a === void 0 ? void 0 : _a.status) === null || _b === void 0 ? void 0 : _b.short); });
        if (relevant.length > 0 && relevant.every((f) => { var _a, _b; return FINISHED_STATUSES.has((_b = (_a = f === null || f === void 0 ? void 0 : f.fixture) === null || _a === void 0 ? void 0 : _a.status) === null || _b === void 0 ? void 0 : _b.short); })) {
            matchday = n;
            roundFixtures = relevant;
            break;
        }
    }
    if (matchday === null)
        return;
    const round = `Regular Season - ${matchday}`;
    const ref = db.collection("teamOfMatchday").doc(String(leagueId));
    const prev = (await ref.get()).data();
    if (prev && prev.round === round && prev.season === season)
        return;
    const cands = [];
    for (const f of roundFixtures) {
        const fid = toInt((_b = f === null || f === void 0 ? void 0 : f.fixture) === null || _b === void 0 ? void 0 : _b.id);
        if (fid === null)
            continue;
        const data = await countedGet(`/fixtures/players?fixture=${fid}`, apiKey, counter);
        // Unvollständige Daten nicht schreiben → nächster Lauf versucht es erneut.
        if (!data)
            throw new Error(`fixtures/players ${fid} fehlgeschlagen`);
        for (const t of (_c = data.response) !== null && _c !== void 0 ? _c : []) {
            for (const p of (_d = t === null || t === void 0 ? void 0 : t.players) !== null && _d !== void 0 ? _d : []) {
                const g = (_g = (_f = (_e = p === null || p === void 0 ? void 0 : p.statistics) === null || _e === void 0 ? void 0 : _e[0]) === null || _f === void 0 ? void 0 : _f.games) !== null && _g !== void 0 ? _g : {};
                const rating = parseRating(g.rating);
                const pos = typeof g.position === "string" ? g.position : "";
                const pid = toInt((_h = p === null || p === void 0 ? void 0 : p.player) === null || _h === void 0 ? void 0 : _h.id);
                if (rating === null || pid === null || !["G", "D", "M", "F"].includes(pos) || ((_j = toInt(g.minutes)) !== null && _j !== void 0 ? _j : 0) < 45)
                    continue;
                cands.push({
                    id: pid,
                    name: typeof ((_k = p === null || p === void 0 ? void 0 : p.player) === null || _k === void 0 ? void 0 : _k.name) === "string" ? p.player.name : "",
                    team: typeof ((_l = t === null || t === void 0 ? void 0 : t.team) === null || _l === void 0 ? void 0 : _l.name) === "string" ? t.team.name : "",
                    teamId: (_o = toInt((_m = t === null || t === void 0 ? void 0 : t.team) === null || _m === void 0 ? void 0 : _m.id)) !== null && _o !== void 0 ? _o : 0,
                    photo: typeof ((_p = p === null || p === void 0 ? void 0 : p.player) === null || _p === void 0 ? void 0 : _p.photo) === "string" ? p.player.photo : "",
                    pos, rating,
                });
            }
        }
    }
    const pick = (pos, k) => cands.filter((c) => c.pos === pos).sort((a, b) => b.rating - a.rating).slice(0, k);
    const players = [...pick("G", 1), ...pick("D", 4), ...pick("M", 3), ...pick("F", 3)];
    if (players.length === 0)
        return;
    await ref.set({
        season, round, matchday, players,
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
    });
}
// 3) leagueHistory/{leagueId}
// Zusatzfelder für Sparsamkeit: forSeason/targets (welche Saisons erwartet werden) und
// noData (Saisons ohne auswertbares Ergebnis, damit sie nicht täglich neu abgefragt werden).
async function buildLeagueHistory(leagueId, apiKey, counter) {
    var _a, _b, _c, _d, _e, _f, _g, _h, _j, _k, _l, _m, _o, _p, _q, _r, _s;
    const current = seasonFor(leagueId);
    const ref = db.collection("leagueHistory").doc(String(leagueId));
    const prev = (_a = (await ref.get()).data()) !== null && _a !== void 0 ? _a : {};
    const entries = Array.isArray(prev.entries) ? prev.entries : [];
    const noData = Array.isArray(prev.noData) ? prev.noData : [];
    const done = new Set([...entries.map((e) => e.season), ...noData]);
    if (prev.forSeason === current && Array.isArray(prev.targets)
        && prev.targets.every((s) => done.has(s)))
        return;
    const meta = await countedGet(`/leagues?id=${leagueId}`, apiKey, counter);
    const lg = (_b = meta === null || meta === void 0 ? void 0 : meta.response) === null || _b === void 0 ? void 0 : _b[0];
    if (!lg)
        return;
    const isCup = ((_c = lg === null || lg === void 0 ? void 0 : lg.league) === null || _c === void 0 ? void 0 : _c.type) === "Cup";
    const seasons = ((_d = lg.seasons) !== null && _d !== void 0 ? _d : [])
        .map((s) => { var _a, _b, _c; return ({ year: (_a = toInt(s === null || s === void 0 ? void 0 : s.year)) !== null && _a !== void 0 ? _a : 0, start: String((_b = s === null || s === void 0 ? void 0 : s.start) !== null && _b !== void 0 ? _b : ""), end: String((_c = s === null || s === void 0 ? void 0 : s.end) !== null && _c !== void 0 ? _c : "") }); })
        .filter((s) => s.year > 0 && s.year < current)
        .sort((a, b) => b.year - a.year)
        .slice(0, 10);
    const targets = seasons.map((s) => s.year);
    for (const s of seasons) {
        if (done.has(s.year))
            continue;
        const startY = s.start.slice(0, 4);
        const endY = s.end.slice(0, 4);
        const label = startY && endY && startY !== endY ? `${s.year}/${String(s.year + 1).slice(-2)}` : String(s.year);
        if (isCup) {
            const data = await countedGet(`/fixtures?league=${leagueId}&season=${s.year}&round=Final`, apiKey, counter);
            if (!data)
                continue;
            let entry = null;
            for (const f of (_e = data.response) !== null && _e !== void 0 ? _e : []) {
                const home = (_f = f === null || f === void 0 ? void 0 : f.teams) === null || _f === void 0 ? void 0 : _f.home, away = (_g = f === null || f === void 0 ? void 0 : f.teams) === null || _g === void 0 ? void 0 : _g.away;
                const [w, l] = (home === null || home === void 0 ? void 0 : home.winner) === true ? [home, away] : (away === null || away === void 0 ? void 0 : away.winner) === true ? [away, home] : [null, null];
                if (!w)
                    continue;
                entry = { season: s.year, label, champion: String((_h = w.name) !== null && _h !== void 0 ? _h : ""), championId: (_j = toInt(w.id)) !== null && _j !== void 0 ? _j : 0, runnerUp: String((_k = l === null || l === void 0 ? void 0 : l.name) !== null && _k !== void 0 ? _k : "") };
            }
            if (entry)
                entries.push(entry);
            else
                noData.push(s.year);
        }
        else {
            const data = await countedGet(`/standings?league=${leagueId}&season=${s.year}`, apiKey, counter);
            if (!data)
                continue;
            const groups = ((_p = (_o = (_m = (_l = data === null || data === void 0 ? void 0 : data.response) === null || _l === void 0 ? void 0 : _l[0]) === null || _m === void 0 ? void 0 : _m.league) === null || _o === void 0 ? void 0 : _o.standings) !== null && _p !== void 0 ? _p : []).filter((g) => Array.isArray(g));
            const table = groups.length === 1 ? groups[0]
                : (_q = groups.find((g) => g.length >= 18)) !== null && _q !== void 0 ? _q : groups.find((g) => { var _a, _b; return /championship/i.test(String((_b = (_a = g === null || g === void 0 ? void 0 : g[0]) === null || _a === void 0 ? void 0 : _a.group) !== null && _b !== void 0 ? _b : "")); });
            const first = table === null || table === void 0 ? void 0 : table.find((r) => toInt(r === null || r === void 0 ? void 0 : r.rank) === 1);
            if ((_r = first === null || first === void 0 ? void 0 : first.team) === null || _r === void 0 ? void 0 : _r.name) {
                entries.push({ season: s.year, label, champion: String(first.team.name), championId: (_s = toInt(first.team.id)) !== null && _s !== void 0 ? _s : 0 });
            }
            else {
                noData.push(s.year);
            }
        }
    }
    const keep = new Set(targets);
    const finalEntries = entries.filter((e) => keep.has(e.season)).sort((a, b) => b.season - a.season);
    await ref.set({
        entries: finalEntries,
        noData: noData.filter((y) => keep.has(y)),
        targets, forSeason: current,
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
    });
}
async function runLeagueInsightsFor(leagueId, apiKey) {
    const counter = { n: 0 };
    const season = seasonFor(leagueId);
    // Ein /fixtures-Abruf dient beiden: Elf des Spieltags und „neue Spiele beendet?" für die Statistik.
    let fixtures = null;
    try {
        const data = await countedGet(`/fixtures?league=${leagueId}&season=${season}`, apiKey, counter);
        if (data)
            fixtures = Array.isArray(data.response) ? data.response : [];
    }
    catch (e) {
        console.error(`leagueInsights ${leagueId} fixtures: ${e}`);
    }
    const finishedCount = fixtures
        ? fixtures.filter((f) => { var _a, _b; return FINISHED_STATUSES.has((_b = (_a = f === null || f === void 0 ? void 0 : f.fixture) === null || _a === void 0 ? void 0 : _a.status) === null || _b === void 0 ? void 0 : _b.short); }).length
        : null;
    try {
        await buildLeagueStats(leagueId, season, finishedCount, apiKey, counter);
    }
    catch (e) {
        console.error(`leagueInsights ${leagueId} leagueStats: ${e}`);
    }
    if (fixtures) {
        try {
            await buildTeamOfMatchday(leagueId, season, fixtures, apiKey, counter);
        }
        catch (e) {
            console.error(`leagueInsights ${leagueId} teamOfMatchday: ${e}`);
        }
    }
    try {
        await buildLeagueHistory(leagueId, apiKey, counter);
    }
    catch (e) {
        console.error(`leagueInsights ${leagueId} leagueHistory: ${e}`);
    }
    return counter.n;
}
async function runAllLeagueInsights(onlyLeagueId) {
    var _a;
    const apiKey = (_a = process.env.API_FOOTBALL_KEY) !== null && _a !== void 0 ? _a : "";
    const started = Date.now();
    const all = onlyLeagueId ? [onlyLeagueId] : await communityLeagueIds();
    // Startliga täglich weiterschieben: Was wegen des Zeitlimits übrig bleibt, kommt am nächsten Tag zuerst dran.
    const offset = Math.floor(Date.now() / 86400000) % Math.max(1, all.length);
    const ids = [...all.slice(offset), ...all.slice(0, offset)];
    const calls = {};
    for (const id of ids) {
        if (Date.now() - started > INSIGHTS_DEADLINE_MS) {
            console.warn(`leagueInsights: Zeitlimit erreicht, übersprungen: ${ids.filter((x) => !(String(x) in calls)).join(",")}`);
            break;
        }
        try {
            calls[String(id)] = await runLeagueInsightsFor(id, apiKey);
        }
        catch (e) {
            console.error(`leagueInsights ${id}: ${e}`);
            calls[String(id)] = -1;
        }
    }
    const total = Object.values(calls).reduce((s, n) => s + Math.max(0, n), 0);
    console.log(`leagueInsights: ${total} API-Abrufe, je Liga ${JSON.stringify(calls)}`);
    return calls;
}
exports.publishLeagueInsights = functions
    .region(REGION)
    .runWith({ secrets: ["API_FOOTBALL_KEY"], timeoutSeconds: 540, memory: "512MB" })
    .pubsub.schedule("0 5 * * *")
    .timeZone("Europe/Berlin")
    .onRun(async () => {
    await runAllLeagueInsights();
    return null;
});
// Manueller Trigger (nur Admin), optional { leagueId }.
exports.runLeagueInsights = functions
    .region(REGION)
    .runWith({ secrets: ["API_FOOTBALL_KEY"], timeoutSeconds: 540, memory: "512MB" })
    .https.onCall(async (data, context) => {
    var _a, _b, _c, _d;
    if (((_b = (_a = context.auth) === null || _a === void 0 ? void 0 : _a.token) === null || _b === void 0 ? void 0 : _b.email) !== "benni.diedrich@gmail.com" || ((_d = (_c = context.auth) === null || _c === void 0 ? void 0 : _c.token) === null || _d === void 0 ? void 0 : _d.email_verified) !== true) {
        throw new functions.https.HttpsError("permission-denied", "admin only");
    }
    const lid = toInt(data === null || data === void 0 ? void 0 : data.leagueId);
    if (lid !== null && (lid === 9999 || !Object.values(COMMUNITY_LEAGUE_ID).includes(lid))) {
        throw new functions.https.HttpsError("invalid-argument", "unknown leagueId");
    }
    const calls = await runAllLeagueInsights(lid !== null && lid !== void 0 ? lid : undefined);
    return { ok: true, calls };
});
//# sourceMappingURL=index.js.map