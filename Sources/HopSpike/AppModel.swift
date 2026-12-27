@preconcurrency import CoreSpotlight
import SwiftUI
import WidgetKit
import os

// One shared model: server URL, auth state, cookie-carrying URLSession used by
// BOTH the REST calls and the terminal WebSocket (login's Set-Cookie rides
// URLSession's cookie storage into wss:// automatically).
@MainActor
final class AppModel: ObservableObject {
    /// One instance: the background-refresh handler runs outside the view
    /// tree and must talk to the same model the UI uses.
    static let shared = AppModel()

    @AppStorage("serverURL") var serverURL = "https://hop.zhoulab.io"
    @Published var authenticated = false
    @Published var checkingAuth = true
    @Published var sessions: [HopSession] = []
    /// Servers pinned with `hop pin` on the Mac (the lab wiki), in pin
    /// order. Not sessions: no bell, no preview, no counts — just a page.
    @Published var apps: [PinnedApp] = []
    /// The pinned app on screen, presented over everything from the root.
    @Published var openApp: PinnedApp?
    @Published var lastError: String?
    /// A failure of something the user just DID — rename, kill, reply, allow
    /// agent access — as opposed to a connectivity problem.
    ///
    /// Separate from `lastError` because the two clear on opposite signals. A
    /// successful refresh proves connectivity is back, so it clears
    /// `lastError`; it proves nothing about a rename the daemon rejected as a
    /// duplicate. Sharing one field meant every action failure was wiped by
    /// the next poll — under five seconds on wifi — so the user saw a dialog
    /// close and, quite often, nothing else at all.
    @Published var actionError: String?
    /// The agents' accounts on the host ("claude"/"codex" → roots); the
    /// session menu offers a switch only where there is a choice.
    @Published var agentHomes: [String: [AgentHome]] = [:]
    /// Set when a cookie we HAD was rejected — i.e. the 7-day session ran out,
    /// as opposed to never having signed in. The difference is the difference
    /// between "did something break?" and "ah, it's been a week".
    @Published var sessionExpired = false
    /// Set by the terminal's title menu to jump straight to another session
    /// without popping back to the list.
    @Published var requestedSession: String?
    /// The host agent's briefing, if one has been written since we last looked.
    @Published var digest: HopDigest?
    /// mybot's morning pulse (ideas + overlooked items), served beside the
    /// digest by the same daemon directory. Absent unless mybot runs.
    @Published var mybotPulse: MybotPulseFeed?

    /// Same contract as refreshDigest: a static file behind the cookie we
    /// already send, and the last good copy survives a wiped web dist.
    func refreshMybotPulse() async {
        guard let url = baseURL?.appendingPathComponent("assets/pulse.json") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let token = accessToken { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let (data, resp) = try? await urlSession.data(for: req),
           (resp as? HTTPURLResponse)?.statusCode == 200,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let feed = MybotPulseFeed(json: obj) {
            if mybotPulse != feed { mybotPulse = feed }
            UserDefaults.standard.set(data, forKey: "lastMybotPulse")
            return
        }
        if mybotPulse == nil,
           let data = UserDefaults.standard.data(forKey: "lastMybotPulse"),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let feed = MybotPulseFeed(json: obj) {
            mybotPulse = feed
        }
    }

    /// One-tap pulse follow-up, in order of preference:
    /// 1. the live session that already owns the item gets a one-line
    ///    message (typed as the owner, so hop never refuses it);
    /// 2. an earlier follow-up session for the item is reopened;
    /// 3. only then a new session runs the launch command mybot prepared.
    func startPulseFollowUp(_ action: MybotPulseAction) async -> String? {
        if let owner = action.targetInternalName, let message = action.message,
           sessions.contains(where: { $0.internalName == owner }) {
            return await QuickReply.send(message, to: owner, model: self) ? owner : nil
        }
        if let s = sessions.first(where: { $0.name == action.sessionName }) { return s.internalName }
        guard await createSession(name: action.sessionName,
                                  cwd: action.cwd.isEmpty ? nil : action.cwd) else { return nil }
        await refreshSessions(silent: true)
        let room = sessions.first(where: { $0.name == action.sessionName })?.internalName ?? action.sessionName
        // Give the new shell a moment to print its prompt; input typed before
        // that is buffered by the pty anyway, this just keeps the echo tidy.
        try? await Task.sleep(for: .milliseconds(600))
        guard await QuickReply.send(action.command, to: room, model: self) else { return nil }
        return room
    }
    /// The daemon's cross-device read union for the briefing: "edition|session"
    /// → strongest level any device witnessed (glimpsed / read / acted). A story
    /// read at the desk is not "unread" on the phone.
    @Published var digestReads: [String: String] = [:]
    /// Earlier editions, newest first, EXCLUDING the current one — the
    /// desktop's timeline. Served beside digest.json as digest-archive.json.
    @Published var digestArchive: [HopDigest] = []

    func refreshDigestArchive() async {
        guard let url = baseURL?.appendingPathComponent("assets/digest-archive.json") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let token = accessToken { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        guard let (data, resp) = try? await urlSession.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let eds = obj["editions"] as? [[String: Any]] else { return }
        let current = digest?.generatedAt
        // A day of hourly editions is what a phone can usefully scroll.
        let next = eds.compactMap(HopDigest.init(json:))
            .filter { $0.generatedAt != current }
            .prefix(24)
        if Array(next) != digestArchive { digestArchive = Array(next) }
    }

    func refreshDigestReads() async {
        guard let url = baseURL?.appendingPathComponent("api/digest/reads") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let token = accessToken { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        guard let (data, resp) = try? await urlSession.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reads = obj["reads"] as? [String: [String: Any]] else { return }
        var next: [String: String] = [:]
        for (k, r) in reads { if let level = r["level"] as? String { next[k] = level } }
        if next != digestReads { digestReads = next }
    }

    /// Fetched from the directory the daemon already serves under /assets/,
    /// with the cookie the app already holds — so this costs no new endpoint
    /// and nothing on the phone. Absent is the normal state, not an error:
    /// the file only exists once the scheduled job has run.
    func refreshDigest() async {
        #if DEBUG
        // Tests: a briefing from a file, so a decision can point at a scratch
        // session instead of a live agent.
        if let path = ProcessInfo.processInfo.environment["HOP_DEV_DIGEST"],
           let data = FileManager.default.contents(atPath: path),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let d = HopDigest(json: obj) {
            if digest != d { digest = d }
            return
        }
        #endif
        await refreshDigestReads()
        guard let url = baseURL?.appendingPathComponent("assets/digest.json") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let token = accessToken { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let (data, resp) = try? await urlSession.data(for: req),
           (resp as? HTTPURLResponse)?.statusCode == 200,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let d = HopDigest(json: obj) {
            if digest != d { digest = d }
            UserDefaults.standard.set(data, forKey: "lastDigest")
            await refreshDigestArchive()
            return
        }
        // The served file is a casualty of every web rebuild (the dist is
        // wiped and rebuilt; the 17:06 briefing was simply GONE by evening).
        // The generator now writes to both roots, and this keeps the last
        // fetched copy so a wiped file can never blank the morning page.
        if digest == nil,
           let data = UserDefaults.standard.data(forKey: "lastDigest"),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let d = HopDigest(json: obj) {
            digest = d
        }
    }
    /// internalName -> last rendered screen text (the daemon renders these on
    /// demand, so only ask for what's actually on screen).
    @Published var previews: [String: String] = [:]
    /// Server-owned folders, in the daemon's order. User-authored structure
    /// — the wall's "By folder" grouping renders exactly this.
    @Published var folders: [HopFolder] = []
    /// Whole screens for tile mode: rendered text plus the grid's true column
    /// count, so a tile can scale type to the session's real geometry — the
    /// same shape the web switcher renders. Fetched from /api/sessions/screen,
    /// the endpoint the fast paint already uses (~2 KB a screen).
    @Published var screens: [String: ScreenPreview] = [:]
    // Optional access token (the daemon accepts it as Bearer / ?token=).
    // Dev/simulator runs can inject it via the HOP_DEV_TOKEN env var so the
    // real UI can be exercised without an authenticator code.
    var accessToken: String? {
        ProcessInfo.processInfo.environment["HOP_DEV_TOKEN"] ?? UserDefaults.standard.string(forKey: "accessToken")
    }

    let urlSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.httpCookieStorage = HTTPCookieStorage.shared // persists across launches
        cfg.httpCookieAcceptPolicy = .always
        // waitsForConnectivity parks a request indefinitely when the server is
        // unreachable — the app sat on its launch spinner forever with no way
        // out. Fail fast instead and let the UI say what happened.
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 25
        return URLSession(configuration: cfg)
    }()

    private var seenBells: [String: Int] {
        get { (UserDefaults.standard.dictionary(forKey: "seenBells") as? [String: Int]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "seenBells") }
    }

    /// What the user typed, made usable: default to https when they omit the
    /// scheme, drop trailing slashes and stray whitespace. Without this,
    /// "hop.zhoulab.io" or a pasted URL with a trailing "/" failed to log in
    /// with no explanation.
    var normalizedServerURL: String {
        var s = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        guard !s.isEmpty else { return s }
        if !s.contains("://") { s = "https://" + s }
        return s
    }

    var baseURL: URL? { URL(string: normalizedServerURL) }
    var wsBase: String {
        normalizedServerURL
            .replacingOccurrences(of: "https://", with: "wss://")
            .replacingOccurrences(of: "http://", with: "ws://")
    }

    // ── Following the server when it moves ────────────────────────────────
    // A hop instance can change hostname — most often because the bare domain
    // became a public landing page and the admin's own hop moved to a
    // subdomain. The daemon advertises where home is at /api/instance; if we
    // are not there, we trade our live session for a one-time handoff token
    // and arrive already signed in. Without this a move costs the user the
    // address, the password and a TOTP code on every device.
    //
    // Only ever follows the server's OWN answer, so pointing the app at some
    // other hop instance can never be redirected somewhere unexpected.
    @Published var didFollowMove: String?
    /// Guards the one retry a moved instance is allowed, so a server that
    /// keeps answering non-JSON cannot spin refresh against itself.
    private var followingMove = false

    /// Read /api/instance and decide whether to move, and where. Pure, so the
    /// decision is testable without a network: the server must both name a
    /// destination AND say we are not already at it.
    nonisolated static func canonicalDestination(from obj: [String: Any]) -> String? {
        guard let canonical = obj["canonicalUrl"] as? String, !canonical.isEmpty,
              (obj["isCanonical"] as? Bool) == false else { return nil }
        return canonical
    }

    /// A handoff may only be redeemed at the destination the server named.
    /// The token grants a session, so a redeem URL pointing anywhere else —
    /// or at a lookalike prefix like "https://evil.com" for a destination of
    /// "https://ev" — must be refused.
    nonisolated static func acceptableRedeemURL(_ redeem: String, destination: String) -> URL? {
        guard redeem.hasPrefix(destination + "/"), let url = URL(string: redeem),
              let destURL = URL(string: destination),
              url.scheme == "https", url.host == destURL.host else { return nil }
        return url
    }

    /// Ask the current server where it lives. Nil when it doesn't say.
    private func canonicalHostURL() async -> String? {
        guard let url = baseURL?.appendingPathComponent("api/instance") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, resp) = try? await urlSession.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return AppModel.canonicalDestination(from: obj)
    }

    /// Carry the current session to `destination`. The daemon serving both
    /// names is one process, so the token it mints here is redeemable there;
    /// URLSession stores the new host's cookie as it follows the redirect.
    private func handOffSession(to destination: String) async -> Bool {
        guard let mintURL = baseURL?.appendingPathComponent("api/handoff") else { return false }
        var mint = URLRequest(url: mintURL)
        mint.httpMethod = "POST"
        mint.timeoutInterval = 10
        guard let (data, resp) = try? await urlSession.data(for: mint),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let redeem = obj["url"] as? String,
              // Only redeem where we were told to go, and only over TLS.
              let redeemURL = AppModel.acceptableRedeemURL(redeem, destination: destination)
        else { return false }

        var claim = URLRequest(url: redeemURL)
        claim.timeoutInterval = 10
        guard let (_, claimResp) = try? await urlSession.data(for: claim),
              let http = claimResp as? HTTPURLResponse, http.statusCode == 200 || http.statusCode == 302
        else { return false }
        // The redirect target is the app root; what matters is the cookie.
        guard let destURL = URL(string: destination) else { return false }
        return HTTPCookieStorage.shared.cookies(for: destURL)?
            .contains(where: { $0.name == "tunnel_session" }) == true
    }

    /// Never adopt an address we cannot actually reach. A canonical host can
    /// be named before it works — DNS routed but no certificate for a
    /// second-level subdomain is the easy way to get there — and moving to it
    /// anyway would strand the app on a dead hostname having forgotten the
    /// live one. Verified against the destination's own /api/instance.
    private func destinationAnswers(_ destination: String) async -> Bool {
        guard let url = URL(string: destination + "/api/instance") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (_, resp) = try? await urlSession.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    /// One hop, at most. Returns true if the app now points somewhere new.
    @discardableResult
    func followServerMoveIfNeeded() async -> Bool {
        guard let destination = await canonicalHostURL() else { return false }
        guard await destinationAnswers(destination) else {
            Logger(subsystem: "io.zhoulab.hop.spike", category: "model")
                .info("canonical host is unreachable; staying put")
            return false
        }
        let previous = normalizedServerURL

        // Best effort: an unauthenticated app still wants the right address,
        // it just has to sign in when it gets there.
        let carried = await handOffSession(to: destination)

        // The saved password is filed under the server string, so without
        // this it is orphaned and the user retypes a password they never
        // changed. Copy before switching, delete the old entry after.
        if let saved = Keychain.read(account: previous) {
            Keychain.save(saved, account: destination)
            Keychain.delete(account: previous)
        }

        serverURL = destination
        didFollowMove = destination
        if carried {
            sessionExpired = false
            authenticated = true
        }
        return true
    }

    func bootstrap() async {
        // Dev/simulator: seed the session cookie so the cookie auth path (what
        // the device uses after login) can be exercised without a TOTP code.
        // #if DEBUG so a shipping build carries no path that injects a session
        // from the environment — inert on iOS either way, but a TestFlight
        // build has no business containing it.
#if DEBUG
        // normalizedServerURL, NOT the raw stored value: a schemeless
        // "hop.zhoulab.io" parses with a nil host, and the seed silently
        // no-ops — which wiped out an entire UI suite (every test bounced to
        // login) the first time a schemeless value landed in the container.
        // Requests always normalized; the seed must too.
        // HOP_DEV_SERVER points a debug build at another daemon — the
        // capture rig's isolated, tunnel-less one on 127.0.0.1, so a
        // recording never shows the real fleet. Set before the cookie is
        // seeded: the cookie's domain comes from this URL.
        if let devServer = ProcessInfo.processInfo.environment["HOP_DEV_SERVER"], !devServer.isEmpty {
            serverURL = devServer
        }
        if let devCookie = ProcessInfo.processInfo.environment["HOP_DEV_COOKIE"],
           let url = URL(string: normalizedServerURL), let host = url.host {
            // A Secure cookie is never sent over plain http; the local
            // rig daemon is http://127.0.0.1, so mark it secure only for https.
            var props: [HTTPCookiePropertyKey: Any] = [
                .name: "tunnel_session", .value: devCookie, .domain: host, .path: "/"
            ]
            if url.scheme == "https" { props[.secure] = "TRUE" }
            if let cookie = HTTPCookie(properties: props) {
                HTTPCookieStorage.shared.setCookie(cookie)
            }
        }
#endif
        // Instant launch: paint the last known wall before the network
        // answers. Only when some credential exists — a cache render over a
        // signed-out state would flash session content on a login screen.
        if sessions.isEmpty, let cached = FleetCache.load(),
           hasAnyCredential, !cached.sessions.isEmpty {
            lastRawSessions = cached.sessions
            previews = cached.previews
            screensRaw = cached.screens
            lastRawFolders = cached.folders
            folders = cached.folders.compactMap(HopFolder.init(json:))
            sessions = cached.sessions.compactMap { HopSession(json: $0, seenBellSeq: seenBells, seenTurns: seenTurns) }
                .sorted { ($0.attention ? 1 : 0, $0.lastActivityAt) > ($1.attention ? 1 : 0, $1.lastActivityAt) }
            for s in sessions { lastKnown[s.internalName] = s }
            screens = screensRaw.compactMapValues { d in
                guard let text = d["text"] as? String else { return nil }
                return ScreenPreview(text: text,
                                     cols: jsonInt(d["cols"]) ?? 80,
                                     rows: jsonInt(d["rows"]) ?? 24,
                                     colorRows: TileInk.decode(d["color"]))
            }
            paintedFromCache = true
            liveListSeen = false       // rows are HEARSAY until a refresh lands
            authenticated = true       // optimistic; a real 401 flips it back
            checkingAuth = false
        } else {
            checkingAuth = true
        }
        // Before the first refresh: if the instance has moved, land on the new
        // address already signed in rather than showing a login screen (or,
        // once the old host is a public landing page, a signup form).
        if await followServerMoveIfNeeded() {
            Logger(subsystem: "io.zhoulab.hop.spike", category: "model")
                .info("followed server move to \(self.normalizedServerURL, privacy: .public)")
        }
        await refreshSessions(silent: true)
        checkingAuth = false
    }

    /// Whether anything could plausibly authenticate a refresh: the session
    /// cookie or a saved password. Gates the optimistic cache paint.
    private var hasAnyCredential: Bool {
        if let url = baseURL,
           HTTPCookieStorage.shared.cookies(for: url)?
               .contains(where: { $0.name == "tunnel_session" }) == true { return true }
        return Keychain.read(account: normalizedServerURL) != nil
    }

    /// Sign out for real: the cookie is what keeps you in, so dropping only
    /// the flag would let the next launch walk straight back in. Also drops
    /// the saved password, and the badge and quick actions — both leak session
    /// names to anyone holding the phone, which is precisely who you signed
    /// out for.
    /// Persist the wall's stores. Throttled: refreshes tick every few
    /// seconds, and rewriting an unchanged 50 KB file that often is churn.
    /// The first save after a cache paint goes immediately — it's the one
    /// replacing stale data.
    private func maybeSaveCache() {
        let force = paintedFromCache
        paintedFromCache = false
        guard force || Date().timeIntervalSince(lastCacheSaveAt) > 20 else { return }
        lastCacheSaveAt = Date()
        FleetCache.save(.init(sessions: lastRawSessions,
                              previews: previews,
                              screens: screensRaw,
                              folders: lastRawFolders))
    }

    func signOut() {
        FleetCache.delete()
        lastRawSessions = []
        lastRawFolders = []
        folders = []
        screensRaw = [:]
        if let url = baseURL {
            for cookie in HTTPCookieStorage.shared.cookies(for: url) ?? [] {
                HTTPCookieStorage.shared.deleteCookie(cookie)
            }
        }
        Keychain.delete(account: normalizedServerURL)
        seenBells = [:]          // stale baselines would silence a new account's first bell
        sessions = []
        previews = [:]
        // Everything below belongs to the account being left. lastKnown in
        // particular is not just clutter: it holds names, taglines and working
        // directories, and it is what renders a session that ended while you
        // were reading it — so a stale entry could show one server's session
        // details after signing into another.
        lastKnown = [:]
        openSession = nil
        requestedSession = nil
        lastError = nil
        actionError = nil
        authenticated = false
        authEpoch += 1
        HopNotifier.shared.reset()
        QuickActions.clear()
        clearSpotlight()
    }

    func login(password: String, totp: String) async {
        lastError = nil
        guard let url = baseURL?.appendingPathComponent("api/login") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["password": password, "totp": totp])
        do {
            let (data, resp) = try await urlSession.data(for: req)
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            if ok {
                sessionExpired = false
                authenticated = true
                await refreshSessions(silent: true)
            } else {
                let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                lastError = (obj?["error"] as? String) ?? "Login failed"
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Bumped on sign-out so a request already in flight can't report success
    /// afterwards and walk the user straight back in.
    private var authEpoch = 0

    func refreshSessions(silent: Bool = false) async {
#if DEBUG
        // The cache probes' tourniquet: with this set, NO refresh runs — not
        // bootstrap's, not the periodic tick's. Gating only the bootstrap
        // call was a bug the gone-probe caught: the 5s tick refreshed the
        // wall live and OVERWROTE the cache mid-test.
        if ProcessInfo.processInfo.environment["HOP_DEV_CACHE_ONLY"] == "1" {
            checkingAuth = false
            return
        }
#endif
        guard let url = baseURL?.appendingPathComponent("api/sessions") else { return }
        let epoch = authEpoch
        // Whether we're presenting a session cookie must be read BEFORE the
        // request: a rejected one comes back with a Set-Cookie that clears it,
        // so by the time we handle the failure the jar is already empty and
        // "expired" is indistinguishable from "never signed in".
        let hadSessionCookie = baseURL
            .flatMap { HTTPCookieStorage.shared.cookies(for: $0) }?
            .contains { $0.name == "tunnel_session" } ?? false
        var listReq = URLRequest(url: url)
        listReq.timeoutInterval = 12
        if let token = accessToken { listReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        do {
            let (data, resp) = try await urlSession.data(for: listReq)
            guard epoch == authEpoch else { return }   // signed out mid-flight
            guard let http = resp as? HTTPURLResponse else { return }
            // Only a definitive rejection logs the user out. A transient blip
            // (timeout, tunnel hiccup, 5xx) must NOT bounce them to the login
            // screen — that made a momentary network glitch look like a lost
            // session and hid the real error.
            let isJSON = (http.value(forHTTPHeaderField: "Content-Type") ?? "").contains("json")
#if DEBUG
            HopSceneDelegate.mark("refresh status=\(http.statusCode) json=\(isJSON) hadCookie=\(hadSessionCookie)")
#endif
            if http.statusCode == 401 || http.statusCode == 403 || (!isJSON && http.statusCode == 200) {
                // A refusal here is also exactly what a MOVED instance looks
                // like: once the old hostname becomes a public landing page,
                // /api/sessions there answers with HTML, not JSON. Ask whether
                // home has changed before concluding the session is dead —
                // otherwise the app parks on a login screen belonging to a
                // server that is no longer ours.
                if !followingMove {
                    followingMove = true
                    let moved = await followServerMoveIfNeeded()
                    followingMove = false
                    if moved {
                        await refreshSessions(silent: silent)
                        return
                    }
                }
                // Distinguish "expired" from "never signed in" by whether we
                // actually presented a cookie, and drop the dead one so it
                // can't keep failing quietly in the jar.
                if hadSessionCookie {
                    sessionExpired = true
                    if let url = baseURL, let stale = HTTPCookieStorage.shared.cookies(for: url)?
                        .first(where: { $0.name == "tunnel_session" }) {
                        HTTPCookieStorage.shared.deleteCookie(stale)   // dead, don't keep presenting it
                    }
                }
                authenticated = false
                return
            }
            guard http.statusCode == 200, isJSON,
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let raw = obj["sessions"] as? [[String: Any]] else {
                if !silent { lastError = "Server returned \(http.statusCode)" }
                return
            }
            var seen = seenBells
            // Seed a silent baseline for sessions this device has never seen:
            // without a stored marker, `attention` fell back to the CURRENT
            // bellSeq and could never become true — so a session you had not
            // opened yet never rang, on the list or in notifications.
            var seeded = false
            for s in raw {
                guard let key = (s["internalName"] as? String) ?? (s["name"] as? String) else { continue }
                if let fresh = rebaselinedMarker(existing: seen[key],
                                                 bellSeq: jsonInt(s["bellSeq"]) ?? 0) {
                    seen[key] = fresh
                    seeded = true
                }
            }
            // Drop markers for sessions that no longer exist. hop encourages
            // killing and recreating sessions, so without this the store grows
            // for the life of the install — and a name that comes back gets a
            // silent baseline from rebaselinedMarker anyway, which is what a
            // session this device has never seen should get.
            let live = Set(raw.compactMap { ($0["internalName"] as? String) ?? ($0["name"] as? String) })
            let pruned = seen.filter { live.contains($0.key) }
            if seeded || pruned.count != seen.count { seenBells = pruned }
            // HOP_DEV_ATTENTION=1 forces the first session into the attention
            // state: otherwise the design of the thing the app is FOR can only
            // be reviewed by waiting for an agent to ring. DEBUG-only — it
            // fakes app state, which has no place in a shipping build.
#if DEBUG
            // The first ALERTABLE session, not raw.first: the fleet reorders by
            // activity, and when a port or parked session drifts to the top,
            // forcing "attention" onto it counts for nothing (wanting excludes
            // both) — which made a test that relies on this flag flake with
            // the fleet's mood.
            if ProcessInfo.processInfo.environment["HOP_DEV_ATTENTION"] == "1",
               let first = raw.first(where: {
                   ($0["type"] as? String) != "port" && (($0["parked"] as? Bool) ?? false) == false
               }),
               let key = (first["internalName"] as? String) ?? (first["name"] as? String) {
                seen[key] = (jsonInt(first["bellSeq"]) ?? 0) - 1   // -1 is fine: any bellSeq beats it
            }
#endif
            let pinned = PinnedApp.list(obj["apps"])
            if pinned != apps { apps = pinned }
            sessions = raw.compactMap { HopSession(json: $0, seenBellSeq: seen, seenTurns: seenTurns) }
                .sorted { ($0.attention ? 1 : 0, $0.lastActivityAt) > ($1.attention ? 1 : 0, $1.lastActivityAt) }
            // Keep the swipe ring's frozen order current WITHOUT reshuffling it:
            // gone sessions drop, newcomers append. A full recency re-sort only
            // happens at a browse boundary (the list appearing), not on every
            // poll — so neighbours stay put under a swipe (Jian).
            reconcileSwipeOrder(fullResort: false)
            let rawFolders = (obj["folders"] as? [[String: Any]]) ?? []
            let parsedFolders = rawFolders.compactMap(HopFolder.init(json:))
            if folders != parsedFolders { folders = parsedFolders }
            lastRawFolders = rawFolders
            lastRawSessions = raw
            liveListSeen = true
            maybeSaveCache()
            publishFleetSnapshot()
            publishSpotlight()
            authenticated = true
            // A refresh that worked is proof the last failure is over. Without
            // this, one tunnel blip pinned a red banner to the top of the list
            // for the rest of the session, through every successful refresh
            // after it.
            lastError = nil
            // Drop previews for sessions that are gone: otherwise a killed
            // session's last screen sits in memory, and a name reused later
            // would show it as if it were live.
            for s in sessions { lastKnown[s.internalName] = s }
            let alive = Set(sessions.map(\.internalName))
            previews = previews.filter { alive.contains($0.key) }
            screens = screens.filter { alive.contains($0.key) }
            screensRaw = screensRaw.filter { alive.contains($0.key) }
            // Watching a session counts as seeing its bells: keep the marker
            // current so backing out doesn't leave a stale attention dot, and
            // never banner the terminal that's on screen.
            if let open = watching, let shown = sessions.first(where: { $0.internalName == open }),
               seenBells[open] != shown.bellSeq {
                markSeen(shown)
            }
            await HopNotifier.shared.report(attention: alertable(sessions, openSession: watching),
                                            known: alive) {
                [weak self] session in await self?.notificationSnippet(for: session)
            }
            QuickActions.publish(sessions)
            Logger(subsystem: "io.zhoulab.hop.spike", category: "model")
                .info("refresh: \(self.sessions.count) sessions, wanting \(self.sessions.filter { $0.attention && !$0.isPort && !$0.parked }.count)")
        } catch {
            // Network failure: keep the user where they are, surface the reason.
            // Offline is worth naming — otherwise the phone having no signal
            // reads as "the daemon is broken", which sends you to the wrong
            // place entirely.
            lastError = NetworkConditions.shared.isOnline
                ? error.localizedDescription
                : "No internet connection"
        }
    }

    // ── Session management (parity with the web session manager) ──
    /// Upload raw bytes to the host for one session — the same
    /// POST /api/sessions/upload the web's drag-and-drop uses. A phone has no
    /// path Claude can read; the host does, so bytes go up and the landed
    /// path comes back (to paste). Returns the path, or the server's reason.
    func uploadFile(_ data: Data, filename: String,
                    session internalName: String) async -> (path: String?, error: String?) {
        guard let base = baseURL,
              var comps = URLComponents(url: base.appendingPathComponent("api/sessions/upload"),
                                        resolvingAgainstBaseURL: false) else {
            return (nil, "No server")
        }
        comps.queryItems = [URLQueryItem(name: "name", value: internalName),
                            URLQueryItem(name: "filename", value: filename)]
        guard let url = comps.url else { return (nil, "Bad upload URL") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue("user", forHTTPHeaderField: "x-hop-actor")
        if let token = accessToken { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        do {
            let (body, resp) = try await urlSession.upload(for: req, from: data)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 500
            let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            if (200..<300).contains(code), let path = json?["path"] as? String { return (path, nil) }
            return (nil, (json?["error"] as? String) ?? "Upload failed (\(code))")
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    /// The briefing's read witness: what this device saw, at what strength
    /// (glimpsed / read / acted), to the daemon's union across devices.
    /// Fire-and-forget; a lost batch is re-earned by the next look.
    func reportDigestReads(_ reads: [[String: Any]]) async {
        #if targetEnvironment(simulator)
        // A simulator is never the human reading: UI tests and `make sim`
        // would tell the generator stories were read that nobody saw, and it
        // would shorten them to deltas. Debug sink instead, for tests.
        if let m = ProcessInfo.processInfo.environment["HOP_DIGEST_WITNESS_MARKER"],
           let data = try? JSONSerialization.data(withJSONObject: reads),
           let line = String(data: data, encoding: .utf8) {
            let prev = (try? String(contentsOfFile: m, encoding: .utf8)) ?? ""
            try? (prev + line + "\n").write(toFile: m, atomically: true, encoding: .utf8)
        }
        return
        #else
        guard !reads.isEmpty, let url = baseURL?.appendingPathComponent("api/digest/reads") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("user", forHTTPHeaderField: "x-hop-actor")
        if let token = accessToken { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["reads": reads])
        _ = try? await urlSession.data(for: req)
        #endif
    }

    /// Take a pinned app off the list (the Mac's `hop unpin`).
    func unpinApp(_ app: PinnedApp) async -> Bool {
        let ok = await post("api/apps/unpin", ["name": app.name])
        if ok { apps.removeAll { $0.name == app.name } }
        return ok
    }

    /// A POST whose answer matters: (status code, body).
    func postJSON(_ path: String, _ body: [String: Any]) async -> (Int, [String: Any]) {
        guard let url = baseURL?.appendingPathComponent(path) else { return (0, [:]) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("user", forHTTPHeaderField: "x-hop-actor")
        if let token = accessToken { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await urlSession.data(for: req) else { return (0, [:]) }
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, obj)
    }

    /// The queue card's buttons (hop web's queueOp). Returns what to tell
    /// the person, or nil when there is nothing to say.
    func queueOp(_ op: String, id: String, text: String? = nil) async -> String? {
        var body: [String: Any] = ["id": id]
        if let text { body["text"] = text }
        let (code, obj) = await postJSON(op == "cancel" ? "api/checkbacks/cancel" : "api/queue/\(op)", body)
        await refreshSessions(silent: true)
        if code == 0 { return "Couldn't reach the host" }
        if !(200..<300).contains(code) { return (obj["error"] as? String) ?? "That didn't work" }
        if op == "now", obj["status"] as? String == "queued", let r = obj["reason"] as? String { return "Not sent yet: \(r)" }
        return nil
    }

    /// Send what is typed in the agent's box when its turn ends (Tab while it
    /// works; hop web's queueTypedInput). Returns the notice to show.
    func queueTypedInput(room: String, viaTab: Bool) async -> String? {
        var body: [String: Any] = ["name": room]
        if viaTab { body["key"] = "tab" }
        let (code, obj) = await postJSON("api/sessions/queue-input", body)
        if code == 0 { return "Couldn't queue it" }
        if !(200..<300).contains(code) { return (obj["error"] as? String) ?? "Couldn't queue it" }
        await refreshSessions(silent: true)
        switch obj["status"] as? String {
        case "empty": return "Nothing typed to send later"
        case "queued-in-agent": return "Queued in Codex: it goes when this turn ends"
        case "queued":
            if let w = obj["warning"] as? String { return "Queued. \(w)" }
            return "Queued: it goes when this turn ends"
        default: return nil   // "sent" or "passed": it went as Enter or Tab would
        }
    }

    private func post(_ path: String, _ body: [String: Any]) async -> Bool {
        guard let url = baseURL?.appendingPathComponent(path) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Origin is DECLARED, not inferred (hop2 18f86ce): undeclared
        // Bearer-token callers default to agent now. Everything this app
        // does is a human's act — say so, on every write.
        req.setValue("user", forHTTPHeaderField: "x-hop-actor")
        if let token = accessToken { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        actionError = nil        // this attempt replaces the last one's verdict
        do {
            let (data, resp) = try await urlSession.data(for: req)
            let ok = (200..<300).contains((resp as? HTTPURLResponse)?.statusCode ?? 500)
            if ok {
                await refreshSessions(silent: true)
            } else {
                // hop says WHY ("invalid session name", "already exists").
                // "Request failed" threw that away and left the user guessing
                // at a dialog that just closed and did nothing.
                let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                actionError = (obj?["error"] as? String) ?? "Request failed"
            }
            return ok
        } catch {
            actionError = error.localizedDescription
            return false
        }
    }

    /// cwd is optional and verified live: the daemon honours it (probed with
    /// a scratch session that landed in the requested directory), and omitting
    /// it keeps the daemon's default — the two cases the sheet offers.
    /// `startup` boots it straight into an agent ("claude" / "codex"; nil =
    /// a plain shell) and `agentHome` picks that agent's account — the web
    /// create form's type and account pickers, same API fields.
    func createSession(name: String, cwd: String? = nil, startup: String? = nil, agentHome: String? = nil) async -> Bool {
        var body: [String: Any] = ["name": name, "type": "terminal"]
        if let cwd { body["cwd"] = cwd }
        if let startup { body["startup"] = startup }
        if let agentHome { body["agentHome"] = agentHome }
        return await post("api/sessions", body)
    }
    func renameSession(_ s: HopSession, to newName: String) async -> Bool {
        await post("api/sessions/rename", ["oldName": s.name, "newName": newName])
    }
    /// The tagline is "what this session is FOR" — shown under every name,
    /// in tile footers and on the widget. Agents set it via the API; now the
    /// phone can too. Empty clears it. Refresh so it propagates immediately.
    func setTagline(_ s: HopSession, to tagline: String) async -> Bool {
        let ok = await post("api/sessions/tagline",
                            ["internalName": s.internalName, "tagline": tagline])
        if ok { await refreshSessions(silent: true) }
        return ok
    }
    func setAgentAccess(_ s: HopSession, allowed: Bool) async -> Bool {
        await post("api/sessions/agent-permission", ["internalName": s.internalName, "allowed": allowed])
    }
    /// The widget's copy of the fleet. Reload only when the glanceable facts
    /// changed — WidgetKit budgets timeline reloads, and burning the budget
    /// on every 2-second poll would leave none for the changes that matter.
    private var lastSnapshotRows: [FleetSnapshot.Row] = []
    /// Raw JSON mirrors of what the wall renders, kept only to feed
    /// FleetCache — persisting the daemon's own JSON means the load path
    /// re-runs the exact live parsers and can never drift from them.
    private var lastRawSessions: [[String: Any]] = []
    private var lastRawFolders: [[String: Any]] = []
    private var screensRaw: [String: [String: Any]] = [:]
    private var lastCacheSaveAt = Date.distantPast
    /// True once this launch painted from cache — the first live refresh
    /// is the one that replaces it, so it always saves.
    private var paintedFromCache = false
    /// False while the visible list is cache hearsay; true once a live
    /// refresh has confirmed it. Attaching trusts a confirmed list but
    /// VERIFIES against a cached one — a cached row may be dead, and
    /// attaching to a dead-but-remembered name resurrects it daemon-side.
    private(set) var liveListSeen = true
    private func publishFleetSnapshot() {
        let browsable = sessions.filter { !$0.isPort && !$0.parked }
        let rows = browsable.prefix(4).map {
            FleetSnapshot.Row(internalName: $0.internalName,
                              name: $0.name, attention: $0.attention,
                              live: $0.live,
                              tagline: $0.tagline.isEmpty ? $0.shortCwd : $0.tagline)
        }
        let snap = FleetSnapshot(updatedAt: Date(),
                                 wanting: browsable.filter(\.attention).count,
                                 total: browsable.count,
                                 rows: Array(rows))
        snap.save()
        if rows != lastSnapshotRows {
            lastSnapshotRows = Array(rows)
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// The fleet in the system Spotlight index: search a session's name from
    /// the Home Screen and land in it. Re-donated only when names/taglines
    /// change — the index outlives the process, so idle polls need not touch
    /// it. Sign-out must clear it: session names on a signed-out phone are
    /// exactly what signOut() promises to remove.
    private var lastSpotlightKey = 0
    private func publishSpotlight() {
        let entries = spotlightEntries(sessions)
        var hasher = Hasher()
        for e in entries { hasher.combine(e.id); hasher.combine(e.title); hasher.combine(e.description) }
        let key = hasher.finalize()
        guard key != lastSpotlightKey else { return }
        lastSpotlightKey = key
        // The CS types are not Sendable; the String tuples are. Build the
        // items INSIDE the detached task so nothing non-Sendable crosses the
        // boundary — this was three strict-mode warnings, all mine.
        Task.detached(priority: .utility) {
            let items = entries.map { e in
                let attrs = CSSearchableItemAttributeSet(contentType: .item)
                attrs.title = e.title
                attrs.contentDescription = e.description
                attrs.keywords = ["hop", "terminal", e.title]
                return CSSearchableItem(uniqueIdentifier: e.id,
                                        domainIdentifier: "io.zhoulab.hop.sessions",
                                        attributeSet: attrs)
            }
            let index = CSSearchableIndex.default()
            try? await index.deleteSearchableItems(withDomainIdentifiers: ["io.zhoulab.hop.sessions"])
            try? await index.indexSearchableItems(items)
        }
    }

    func clearSpotlight() {
        lastSpotlightKey = 0
        CSSearchableIndex.default()
            .deleteSearchableItems(withDomainIdentifiers: ["io.zhoulab.hop.sessions"])
    }

    /// Parking is "not part of my working set right now", not "gone" — the
    /// session keeps running, it just leaves the browse list (and stays
    /// searchable). The refresh makes the change visible immediately instead
    /// of on the next poll.
    func setParked(_ s: HopSession, parked: Bool) async -> Bool {
        await setParked(internalName: s.internalName, parked: parked)
    }

    /// By name, for callers that never held a session object — the
    /// notification action parks from the lock screen.
    func setParked(internalName: String, parked: Bool) async -> Bool {
        let ok = await post("api/sessions/park",
                            ["internalName": internalName, "parked": parked])
        if ok { await refreshSessions(silent: true) }
        return ok
    }

    /// Stop & park (desktop's "Stop & park (resumable)"): the daemon stops
    /// the process, parks the session, and pre-writes the resume command, so
    /// opening it later picks the conversation back up. Surfaces the daemon's
    /// error (e.g. a port session) through actionError.
    func archiveSession(_ s: HopSession) async -> Bool {
        let ok = await post("api/sessions/archive", ["internalName": s.internalName])
        if ok { await refreshSessions(silent: true) }
        return ok
    }

    /// Frozen order for the swipe ring — recency, but held steady so the
    /// filmstrip's neighbours don't reshuffle under a swipe every time a
    /// session prints a line (Jian). Re-sorted by recency only at a browse
    /// boundary (`reconcileSwipeOrder(fullResort: true)`, from the sessions
    /// list appearing); every poll just reconciles membership (below). Plain,
    /// not @Published: the filmstrip reads it fresh mid-swipe, and a poll-time
    /// membership tweak must not churn the whole view tree.
    var swipeOrder: [String] = []
    /// The origin scope the swipe ring stays inside — set by SessionsView from
    /// its "You / Agents / All" picker, so a swipe from a terminal never lands
    /// on a session the browse list is currently hiding (Jian).
    var swipeScope: SessionScope = .user

    private func recencyOrderedNames(_ live: [HopSession]) -> [String] {
        live.sorted { a, b in
            a.lastActivityAt != b.lastActivityAt ? a.lastActivityAt > b.lastActivityAt : a.name < b.name
        }.map(\.internalName)
    }

    /// `fullResort` (browse boundary): take a fresh recency snapshot — this is
    /// the ONLY time neighbours are allowed to move. Otherwise: keep the frozen
    /// order, drop sessions that are gone, append newcomers by recency at the
    /// end. Empty order always takes a full snapshot (first run). Always scoped
    /// to `swipeScope`, so the frozen order only ever holds in-scope sessions.
    func reconcileSwipeOrder(fullResort: Bool) {
        let live = sessions.filter { $0.live && !$0.isPort && !$0.parked
                                     && matchesScope($0.createdBy, swipeScope) }
        if fullResort || swipeOrder.isEmpty {
            swipeOrder = recencyOrderedNames(live)
            return
        }
        let liveNames = Set(live.map(\.internalName))
        var next = swipeOrder.filter { liveNames.contains($0) }
        let known = Set(next)
        for name in recencyOrderedNames(live) where !known.contains(name) { next.append(name) }
        swipeOrder = next
    }

    /// Arm/disarm "alert me when the agent finishes a turn" for one session.
    /// Server-owned (like park), so the choice holds on every client; the
    /// finish arrives as a bellSeq bump the existing notifier turns into an
    /// alert. Best-effort refresh so the toggle reflects the new state at once.
    @discardableResult
    // MARK: check-backs — hop types a message into a session later
    // (`hop checkback`). The phone lists, schedules and cancels them.
    func fetchCheckbacks() async -> [Checkback]? {
        guard let url = baseURL?.appendingPathComponent("api/checkbacks") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let token = accessToken { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        guard let (data, resp) = try? await urlSession.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = obj["items"] as? [[String: Any]] else { return nil }
        return items.compactMap(Checkback.init(json:))
    }
    /// `trigger` is the API's own shape: ["in": "30m"] / ["at": "15:00"] / ["idle": true].
    func scheduleCheckback(session: String, message: String, trigger: [String: Any]) async -> Bool {
        var body: [String: Any] = ["internalName": session, "session": session, "message": message]
        for (k, v) in trigger { body[k] = v }
        let ok = await post("api/checkbacks", body)
        if ok { await refreshSessions(silent: true) }
        return ok
    }
    func cancelCheckback(id: String) async -> Bool {
        let ok = await post("api/checkbacks/cancel", ["id": id])
        if ok { await refreshSessions(silent: true) }
        return ok
    }

    // MARK: Codex desktop app ⇄ hop — the app's threads on the Mac hop runs
    // on, continued here (resume, or a fork while the app holds the thread),
    // and a hop codex session handed back to the app.
    func fetchCodexAppThreads() async -> [CodexAppThread]? {
        guard let url = baseURL?.appendingPathComponent("api/codex/desktop") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let token = accessToken { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        guard let (data, resp) = try? await urlSession.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = obj["threads"] as? [[String: Any]] else { return nil }
        return items.compactMap(CodexAppThread.init(json:))
    }

    /// The hop session now carrying the thread (new, or the one that already
    /// ran it), or nil with actionError set.
    func continueCodexThread(_ id: String) async -> String? {
        let obj = await postReturning("api/codex/continue", ["id": id])
        guard let name = obj?["internalName"] as? String else { return nil }
        await refreshSessions(silent: true)
        return name
    }

    /// Opens the session's thread in the Codex app on the Mac. `handOff`
    /// stops & parks the session first so the app can continue it.
    func openInCodexApp(internalName: String, handOff: Bool) async -> Bool {
        await openInDesktopApp("codex", internalName: internalName, handOff: handOff)
    }

    /// Same for the Claude desktop app, which adopts the CLI conversation in
    /// place (the daemon stops claude here and copies the transcript into
    /// the app's store when it lives in another config dir).
    func openInDesktopApp(_ app: String, internalName: String, handOff: Bool) async -> Bool {
        let obj = await postReturning("api/\(app)/open-in-app",
                                      ["internalName": internalName, "handOff": handOff])
        if obj != nil { await refreshSessions(silent: true) }
        return obj != nil
    }

    func postReturning(_ path: String, _ body: [String: Any]) async -> [String: Any]? {
        guard let url = baseURL?.appendingPathComponent(path) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("user", forHTTPHeaderField: "x-hop-actor")   // same declaration as post()
        if let token = accessToken { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        actionError = nil
        do {
            let (data, resp) = try await urlSession.data(for: req)
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard (200..<300).contains((resp as? HTTPURLResponse)?.statusCode ?? 500) else {
                actionError = (obj?["error"] as? String) ?? "Request failed"
                return nil
            }
            return obj ?? [:]
        } catch {
            actionError = error.localizedDescription
            return nil
        }
    }

    func setNotifyOnFinish(_ s: HopSession, on: Bool) async -> Bool {
        let ok = await post("api/sessions/notify",
                            ["internalName": s.internalName, "notifyOnFinish": on])
        if ok { await refreshSessions(silent: true) }
        return ok
    }

    /// Opening a parked session IS unparking it — the same rule hop's own
    /// switcher follows. You went looking for it and opened it, so it is back
    /// in the working set, on every client rather than just this one.
    /// Best-effort: a failure leaves it parked, which is what it already was.
    func unpark(_ s: HopSession) async {
        guard s.parked else { return }
        _ = await setParked(s, parked: false)
    }

    /// Fork: a NEW session in the source's cwd; a recorded claude source
    /// resumes its history under a fresh conversation id (hop2 f6e6852).
    /// Returns the fork's internalName so the caller can open it.
    /// Fork (same tool) or, with `target` naming the OTHER tool, hand the
    /// conversation off: the daemon extracts it to a document the new agent
    /// reads first — a context handoff, not a resume (hop2 b81b17a). One
    /// call either way; the daemon knows what a session really runs better
    /// than the process name here does. Returns the new session's name.
    func forkSession(_ internalName: String, target: String? = nil) async -> String? {
        guard let url = baseURL?.appendingPathComponent("api/sessions/fork") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("user", forHTTPHeaderField: "x-hop-actor")   // same declaration as post()
        if let token = accessToken { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        var body: [String: Any] = ["internalName": internalName]
        // A target is always the trajectory handoff (`condense`): a new
        // session that reads the condensed conversation first. Into the
        // other tool that is the only way across; into the SAME tool it is
        // "continue in fresh Claude/Codex" — without condense the daemon
        // treated claude→claude as a plain fork (the web always sent it).
        if let target { body["target"] = target; body["condense"] = true }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        actionError = nil
        do {
            let (data, resp) = try await urlSession.data(for: req)
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard (200..<300).contains((resp as? HTTPURLResponse)?.statusCode ?? 500),
                  let fork = obj?["internalName"] as? String else {
                actionError = (obj?["error"] as? String) ?? "Fork failed"
                return nil
            }
            await refreshSessions(silent: true)
            return fork
        } catch {
            actionError = error.localizedDescription
            return nil
        }
    }

    /// File a session into a folder (nil = unfiled). The daemon owns the
    /// structure; this is the same POST the web's drag performs.
    func moveSession(_ internalName: String, toFolder folderId: String?) async -> Bool {
        var body: [String: Any] = ["internalName": internalName]
        if let folderId { body["folderId"] = folderId }
        return await post("api/sessions/move", body)
    }

    func createFolder(named name: String) async -> Bool {
        await post("api/folders", ["name": name])
    }

    /// Teardown-only today (probes clean up after themselves); the UI
    /// deliberately doesn't expose deletion — folders are shared structure.
    func deleteFolder(id: String) async -> Bool {
        await post("api/folders/delete", ["id": id])
    }

    /// Refile a session between You and Agents (the web sheet's "Move to
    /// user/agent sessions"). Origin is a filing decision, not a fact about
    /// the creator — hop lets you correct it.
    func setOrigin(_ internalName: String, createdBy: String) async -> Bool {
        await post("api/sessions/origin",
                   ["internalName": internalName, "createdBy": createdBy])
    }

    func killSession(_ s: HopSession) async -> Bool {
        await post("api/sessions/delete", ["internalName": s.internalName])
    }

    /// Fetch screen previews for the sessions the user can actually see.
    /// Mirrors the web switcher: bounded set, only while the list is open.
    func refreshPreviews(for names: [String]) async {
        // Same guard the session refresh carries, and it matters more here: a
        // preview IS terminal output. Without it, a fetch still in flight when
        // someone signs out lands afterwards and puts the previous account's
        // screen contents back into the store.
        let epoch = authEpoch
        await withTaskGroup(of: (String, String?).self) { group in
            // Sixteen, and the caller CAPS the visible head's share of it:
            // every budget below the wall's live-cell count has produced the
            // same starvation twice (marker logs showed a ~16-cell head
            // eating all twelve slots, so off-screen names never fetched).
            // The daemon renders a preview in ~1ms, so sixteen is cheap and
            // warms a 21-session fleet in two or three polls.
            for name in names.prefix(16) {
                group.addTask { [weak self] in
                    guard let self else { return (name, nil) }
                    return (name, await self.fetchPreview(name))
                }
            }
            for await (name, text) in group {
                guard epoch == authEpoch else { return }   // signed out mid-flight
                if let text, !text.isEmpty, previews[name] != text { previews[name] = text }
            }
        }
    }

    /// hop can search the scrollback of every session at once. The local
    /// filter only matches names, cwds and taglines — but the question you
    /// actually have on a phone is "which session mentioned that error", and
    /// you can't answer it by opening thirty terminals.
    func searchContent(_ query: String) async -> [ContentMatch] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return [] }
        let epoch = authEpoch
        guard var comps = baseURL.map({ $0.appendingPathComponent("api/sessions/search") })
            .flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }) else { return [] }
        comps.queryItems = [.init(name: "q", value: q)]
        guard let url = comps.url else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        if let token = accessToken { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        guard let (data, resp) = try? await urlSession.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["matches"] as? [[String: Any]] else { return [] }
        // Search snippets are session output too, and this request outlives a
        // sign-out easily — it has a ten-second timeout.
        guard epoch == authEpoch else { return [] }
        return raw.compactMap { m in
            guard let internalName = m["internalName"] as? String else { return nil }
            return ContentMatch(internalName: internalName,
                                name: (m["name"] as? String) ?? internalName,
                                snippet: (m["snippet"] as? String) ?? "")
        }
    }

    /// The last meaningful line of a session's screen, for a notification body.
    /// Prefers the cached preview; fetches one otherwise, since a session that
    /// just rang is often NOT among the handful whose previews are polled.
    private func notificationSnippet(for session: HopSession) async -> String? {
        // ?? can't wrap an async call in its autoclosure — take the cached
        // preview if there is one, otherwise go and get one.
        let text: String?
        if let cached = previews[session.internalName] {
            text = cached
        } else {
            text = await fetchPreview(session.internalName)
        }
        guard let text else { return nil }
        return notificationLine(from: text)
    }

    /// One fetch feeds both stores: /preview returns the WHOLE screen as plain
    /// text plus its grid dimensions — the rows take their three meaningful
    /// lines from it, the tiles take all of it. No second endpoint, no ANSI
    /// stripping (the first tile attempt used /screen, whose output is escape
    /// sequences meant for a terminal, and rendered them as literal "[38;2m"
    /// confetti).
    private func fetchPreview(_ internalName: String) async -> String? {
        guard var comps = baseURL.map({ $0.appendingPathComponent("api/sessions/preview") })
            .flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }) else { return nil }
        comps.queryItems = [.init(name: "name", value: internalName)]
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        if let token = accessToken { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        guard let (data, resp) = try? await urlSession.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = obj["text"] as? String else { return nil }
        let sp = ScreenPreview(text: text,
                               cols: jsonInt(obj["cols"]) ?? 80,
                               rows: jsonInt(obj["rows"]) ?? 24,
                               colorRows: TileInk.decode(obj["color"]))
        // Same screen → no write → no re-render. The text comparison
        // short-circuits the colour-rows one for the common idle case.
        if screens[internalName] != sp {
            screens[internalName] = sp
            var rawScreen: [String: Any] = ["text": text,
                                            "cols": jsonInt(obj["cols"]) ?? 80,
                                            "rows": jsonInt(obj["rows"]) ?? 24]
            if let color = obj["color"] { rawScreen["color"] = color }
            screensRaw[internalName] = rawScreen
        }
        return Self.meaningfulTail(of: text, lines: 3)
    }

    /// The last few lines that actually say something. A TUI's final lines are
    /// its own chrome — Claude's composer box, rule lines, the "bypass
    /// permissions" hint — so a naive tail shows every session as identical
    /// box-drawing. Skip chrome and keep real content.
    nonisolated static func meaningfulTail(of screen: String, lines wanted: Int) -> String {
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false)
        return meaningfulTailIndices(of: screen, lines: wanted)
            .map { String(lines[$0]).trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
    }

    /// Index-based twin of meaningfulTail, so the COLOURED render can style
    /// exactly the rows the plain one would pick — the row indices are the
    /// contract between the text screen and its colour report.
    nonisolated static func meaningfulTailIndices(of screen: String, lines wanted: Int) -> [Int] {
        let boxChars = CharacterSet(charactersIn: "─│╭╮╰╯┌┐└┘├┤┬┴┼━┃▏▕▁▔█▀▄· ")
        let noise = ["bypass permissions", "esc to interrupt", "shift+tab to cycle",
                     "? for shortcuts", "ctrl+c to"]
        let kept = screen.split(separator: "\n", omittingEmptySubsequences: false)
            .enumerated()
            .filter { _, raw in
                let line = String(raw).trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { return false }
                let lower = line.lowercased()
                if noise.contains(where: { lower.contains($0) }) { return false }
                // Prompt-only lines ("❯", "> ") carry no information.
                if line.count <= 2 { return false }
                // Mostly box-drawing => chrome.
                let boxCount = line.unicodeScalars.filter { boxChars.contains($0) }.count
                return Double(boxCount) / Double(line.unicodeScalars.count) < 0.6
            }
            .map(\.offset)
        return Array(kept.suffix(wanted))
    }

    /// Every session seen this launch. A session that ends while you're
    /// reading it drops out of `sessions` on the next refresh, and the
    /// navigation destination then had nothing to render — the screen went
    /// blank and took the final output with it. Falling back to the last known
    /// value keeps the terminal (and its "[session ended]" line) on screen.
    private(set) var lastKnown: [String: HopSession] = [:]

    /// What the app means by "a session" everywhere the user can see: port
    /// forwards are rows in hop's model but not terminals you open.
    var terminalSessions: [HopSession] { sessions.filter { !$0.isPort } }

    /// The session currently on screen, if any. A bell from the terminal
    /// you're staring at is not news.
    var openSession: String?

    /// Whether the app is actually in front. Without this, locking the phone
    /// with a terminal open would keep suppressing that session's
    /// notifications — silencing the exact session you were waiting on, which
    /// is the app's whole reason to exist.
    var foreground = true

    /// The session being watched RIGHT NOW: only counts while in front.
    private var watching: String? { foreground ? openSession : nil }

    /// Mark by name+seq, for paths that never hold a HopSession — notably the
    /// background notification handler, which has only what the notification
    /// carried.
    /// The reader opened this session: its finished turn is read NOW, on
    /// this device, ahead of the daemon's verdict (which follows within a
    /// poll). Keyed by the turn's stamp so a newer turn is unread again.
    @Published var seenTurns: [String: Double] = [:]
    func markTurnSeen(_ session: HopSession) {
        guard let at = session.turnAt, session.turnSeen == false else { return }
        seenTurns[session.internalName] = at
        if let i = sessions.firstIndex(where: { $0.internalName == session.internalName }) {
            sessions[i].turnSeen = true   // phase is derived from it
        }
    }

    func markSeen(internalName: String, bellSeq: Int) {
        var seen = seenBells
        seen[internalName] = max(seen[internalName] ?? 0, bellSeq)
        seenBells = seen
        HopNotifier.shared.clear(internalName)
    }

    func markSeen(_ session: HopSession) {
        var seen = seenBells
        seen[session.internalName] = session.bellSeq
        seenBells = seen
        HopNotifier.shared.clear(session.internalName)
    }
}

/// Shared with HayClient: the same coercion applies to every JSON number the
/// app reads, over HTTP or over the socket.
///
/// JSON numbers arrive as Int or Double depending on the encoder, and a
/// straight `as? Double` / `as? Int` silently yields nil for the other form —
/// which would zero out lastActivityAt (breaking ordering) or bellSeq
/// (breaking attention) with no error anywhere. Coerce instead.
func jsonDouble(_ any: Any?) -> Double? {
    if let d = any as? Double { return d }
    if let i = any as? Int { return Double(i) }
    if let n = any as? NSNumber { return n.doubleValue }
    return nil
}

func jsonInt(_ any: Any?) -> Int? {
    if let i = any as? Int { return i }
    if let d = any as? Double { return Int(d) }
    if let n = any as? NSNumber { return n.intValue }
    return nil
}

/// A hit from hop's cross-session scrollback search.
struct ContentMatch: Identifiable {
    let internalName: String
    let name: String
    let snippet: String
    var id: String { internalName }
}

struct HopFolder: Identifiable, Equatable {
    let id: String
    let name: String
    init?(json: [String: Any]) {
        guard let id = json["id"] as? String,
              let name = json["name"] as? String, !name.isEmpty else { return nil }
        self.id = id
        self.name = name
    }
}

/// A session's published results, as the sessions list reports them.
/// A message hop holds until the agent's turn ends (the session list's
/// `queued`; hop web's QueueCard.tsx).
struct QueuedMessage: Identifiable, Equatable {
    let id: String
    let from: String?
    let message: String
    let note: String?
    /// "mixed": typing joined it in the box, so it was left unsent; "held".
    let paused: String?
    let failed: Bool
    let sending: Bool

    init?(json o: [String: Any]) {
        guard let id = o["id"] as? String, let message = o["message"] as? String else { return nil }
        self.id = id; self.message = message
        from = o["from"] as? String
        note = o["note"] as? String
        paused = o["paused"] as? String
        failed = (o["failed"] as? Bool) ?? false
        sending = (o["sending"] as? Bool) ?? false
    }

    /// Why it has not gone yet (QueueCard.tsx stateLine).
    func state(agent: String) -> String {
        if sending { return "typing it now…" }
        if failed { return note ?? "it would not send" }
        if paused == "mixed" { return "typing joined it in the input box, so it was not sent. Check the box (hop drops it after a day)." }
        if paused == "held" { return "on hold — it will not send by itself; Send now, or Cancel (hop drops it after a day)" }
        return note ?? "sends when \(agent)'s turn ends"
    }
}

struct ViewSummary {
    let count: Int
    /// Epoch seconds of the newest publish — the only number "new" needs.
    let latestAt: Double
    let latestTitle: String
    let latestName: String
    let latestPath: String

    /// What to CALL the newest result. An agent that passed `--title` said
    /// what it was handing over; without one, the filename is all there is.
    var latestLabel: String { latestTitle.isEmpty ? latestName : latestTitle }

    init?(json: [String: Any]?) {
        guard let j = json, let c = jsonInt(j["count"]), c > 0 else { return nil }
        count = c
        latestAt = jsonDouble(j["latestAt"]) ?? 0
        latestTitle = (j["latestTitle"] as? String) ?? ""
        latestName = (j["latestName"] as? String) ?? ""
        latestPath = (j["latestPath"] as? String) ?? ""
    }
}

/// Which published results THIS device has already been shown.
///
/// Deliberately client-side, mirroring how `seenBellSeq` handles attention:
/// the desk opening a plot must not clear the badge in your pocket. Stored
/// as session → newest-publish timestamp already seen.
enum ViewSeen {
    private static let key = "seenViewAt"
    private static var map: [String: Double] {
        get { (UserDefaults.standard.dictionary(forKey: key) as? [String: Double]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    static func isNew(_ s: HopSession) -> Bool {
        guard let v = s.views else { return false }
        return v.latestAt > (map[s.internalName] ?? 0)
    }
    /// Called when the human has actually been shown the list — opening a
    /// view or its panel, never a background refresh.
    static func markSeen(_ s: HopSession) {
        guard let v = s.views else { return }
        var m = map
        m[s.internalName] = v.latestAt
        map = m
    }

    // Per-ITEM seen, keyed session/name → the newest mtime this device has
    // opened. The session marks above light the CHIP; these light individual
    // ROWS in the list, and — because they compare mtime — also catch an
    // UPDATED view (same name, republished newer) you have not reopened.
    private static let itemKey = "seenViewItemAt"
    private static var itemMap: [String: Double] {
        get { (UserDefaults.standard.dictionary(forKey: itemKey) as? [String: Double]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: itemKey) }
    }
    enum ItemState { case seen, unseen, updated }
    static func itemState(_ item: ArtifactItem) -> ItemState {
        guard let seen = itemMap[item.session + "/" + item.name] else { return .unseen }
        return item.mtime > seen ? .updated : .seen
    }
    /// The chip's truth: any NON-server item not yet seen at its current
    /// version (server-managed pages never count). Orange until this is
    /// false — not until the strip was merely opened.
    static func anyUnseen(_ items: [ArtifactItem]) -> Bool {
        items.contains { !$0.isServer && itemState($0) != .seen }
    }
    static func unseenCount(_ items: [ArtifactItem]) -> Int {
        items.filter { !$0.isServer && itemState($0) != .seen }.count
    }
    static func markAllSeen(_ items: [ArtifactItem]) {
        var m = itemMap
        for item in items where !item.session.isEmpty && !item.name.isEmpty {
            let k = item.session + "/" + item.name
            m[k] = max(m[k] ?? 0, item.mtime)
        }
        itemMap = m
    }
    static func markItemSeen(_ item: ArtifactItem) {
        // Server rows have no meaningful mtime; only file views version.
        guard !item.session.isEmpty, !item.name.isEmpty else { return }
        let k = item.session + "/" + item.name
        var m = itemMap
        m[k] = max(m[k] ?? 0, item.mtime)
        itemMap = m
    }
}

struct HopSession: Identifiable {
    /// Messages hop holds for this agent until its turn ends.
    var queued: [QueuedMessage] = []
    let name: String
    let internalName: String
    let cwd: String
    let foregroundProcess: String
    let lastActivityAt: Double

    /// The web wall's "producing output right now" signal, natively: the
    /// dot gets a sonar pulse while this is true.
    var busy: Bool {
        sessionBusy(lastActivityAt: lastActivityAt,
                    now: Date().timeIntervalSince1970)
    }
    let bellSeq: Int
    let live: Bool
    let isPort: Bool
    let attention: Bool
    let createdBy: String
    let tagline: String
    let agentPermitted: Bool
    /// A client is on this session's PTY right now — the desk's browser, the
    /// CLI, another phone. Presence at wall distance.
    let attached: Bool
    /// Jian's own filing (server-owned folders); nil = unfiled.
    let folderId: String?
    /// Hidden from the browsing list while still running. hop's word for "not
    /// part of my working set right now", and the phone honouring it is the
    /// whole point — a session parked from the desk that keeps appearing in
    /// your pocket has not been parked.
    let parked: Bool
    /// Parked AND stopped, but the daemon pre-wrote a restore plan, so opening
    /// it resumes the conversation rather than starting a new one.
    let archived: Bool
    /// What this session has PUBLISHED — `hop view` results the terminal
    /// cannot draw. The server states facts (how many, how recent, what the
    /// newest is called) and never an unread count: "new" is per-device, and
    /// a phone that has not looked is behind whether or not the desk has.
    /// `ViewSeen` turns these facts into this device's own answer.
    let views: ViewSummary?
    /// Armed to alert this device when the agent finishes a turn (opt-in, set
    /// from the terminal's ⋯ menu). Server-owned so it's the same on every
    /// client; the finish itself arrives as a bellSeq bump.
    let notifyOnFinish: Bool
    /// Pending check-backs hop will type into this session (`hop checkback`).
    let checkbacks: Int
    /// How much the human uses it (daemon's decayed score; "Most used").
    let interactionScore: Double
    /// What the agent is asking the human right now, if anything (permission,
    /// a question, a plan to approve) — the daemon passes the Claude/Codex
    /// hook's message through so the notification can say it. `askAt` is the
    /// server's ms timestamp; a stale ask (long answered) is not re-shown.
    let askMessage: String?
    let askAt: Double?
    /// Why it wants you, from the daemon: "ask" / "finished" / "view" / "bell".
    let attentionReason: String
    let attentionNote: String
    /// The daemon's verdict on an agent session: "working" (a turn in
    /// flight) or "done" (the last turn finished); nil for plain shells.
    /// `turnSeen` says whether a human has opened the session since the
    /// turn ended — the daemon's own seen witness, so the phone and the desk
    /// agree on what has been read.
    let agentPhase: String?
    /// The agent the daemon knows this session runs ("claude" / "codex"),
    /// from the hooks' records — the process name often says only "zsh".
    let agent: String?
    /// The model the agent runs, from its transcript ("claude-opus-5-5").
    let agentModel: String?
    /// The agent's login root on the host (~/.claude, ~/.claude_fable…) and
    /// its short label — which account the conversation runs as.
    let agentHomeDir: String?
    let agentHomeLabel: String?
    /// ms stamp of the last turn end (null when none) — the key the local
    /// read override is checked against, so it never outlives the turn.
    let turnAt: Double?
    var turnSeen: Bool
    /// The wall's three agent colours. Attention (a question) is drawn on top
    /// of these by the views; it is not folded in here.
    enum Phase { case working, doneUnread, doneRead }
    var phase: Phase? {
        switch agentPhase {
        case "working": return .working
        case "done": return turnSeen ? .doneRead : .doneUnread
        default: return nil
        }
    }
    /// The one line the list shows next to the amber dot.
    var attentionLabel: String? {
        guard attention else { return nil }
        switch attentionReason {
        case "ask": return attentionNote.isEmpty ? "asking" : "asking: \(attentionNote)"
        case "finished": return "finished"
        case "view": return attentionNote.isEmpty ? "published a view" : "published: \(attentionNote)"
        case "working": return "still working — pinged"
        default: return "rang the bell"
        }
    }
    var freshAsk: String? {
        guard let m = askMessage, !m.isEmpty, let at = askAt,
              Date().timeIntervalSince1970 - at / 1000 < 900 else { return nil }
        return m
    }
    var id: String { internalName }

    init?(json: [String: Any], seenBellSeq: [String: Int], seenTurns: [String: Double] = [:]) {
        guard let n = (json["displayName"] as? String) ?? (json["name"] as? String) else { return nil }
        name = n
        internalName = (json["internalName"] as? String) ?? n
        cwd = (json["cwd"] as? String) ?? ""
        foregroundProcess = (json["foregroundProcess"] as? String) ?? ""
        lastActivityAt = jsonDouble(json["lastActivityAt"]) ?? 0
        bellSeq = jsonInt(json["bellSeq"]) ?? 0
        live = (json["live"] as? Bool) ?? false
        isPort = (json["type"] as? String) == "port"
        attention = bellSeq > (seenBellSeq[internalName] ?? bellSeq)
        agentPermitted = (json["agentPermitted"] as? Bool) ?? false
        attached = (json["attached"] as? Bool) ?? false
        // Both are `true` or absent — the daemon omits them rather than
        // sending false, so a missing key means "no".
        parked = (json["parked"] as? Bool) ?? false
        archived = (json["archived"] as? Bool) ?? false
        notifyOnFinish = (json["notifyOnFinish"] as? Bool) ?? false
        checkbacks = (json["checkbacks"] as? Int) ?? 0
        interactionScore = (json["interactionScore"] as? Double) ?? Double((json["interactionScore"] as? Int) ?? 0)
        askMessage = json["askMessage"] as? String
        askAt = (json["askAt"] as? NSNumber)?.doubleValue
        attentionReason = (json["attentionReason"] as? String) ?? ""
        attentionNote = (json["attentionNote"] as? String) ?? ""
        agentPhase = json["agentPhase"] as? String
        agent = json["agent"] as? String
        agentModel = json["agentModel"] as? String
        let home = json["agentHome"] as? [String: Any]
        agentHomeDir = home?["dir"] as? String
        agentHomeLabel = home?["label"] as? String
        turnAt = (json["turnAt"] as? NSNumber)?.doubleValue
        // Opening a session IS reading it: the daemon's witness agrees on
        // its next answer, but the tile should not wait for the poll. A
        // local mark counts only for the very turn it was made against.
        let localSeen = turnAt != nil && seenTurns[(json["internalName"] as? String) ?? ""] == turnAt
        turnSeen = ((json["turnSeen"] as? Bool) ?? true) || localSeen
        createdBy = (json["createdBy"] as? String) ?? "user"
        tagline = (json["tagline"] as? String) ?? ""
        folderId = json["folderId"] as? String
        views = ViewSummary(json: json["views"] as? [String: Any])
        queued = ((json["queued"] as? [[String: Any]]) ?? []).compactMap(QueuedMessage.init(json:))
    }

    var shortCwd: String {
        guard !cwd.isEmpty else { return "" }
        var display = cwd
        if let r = cwd.range(of: #"^/(Users|home)/[^/]+"#, options: .regularExpression) {
            display = "~" + cwd[r.upperBound...]
        }
        return display
    }

    /// What the session runs, as far as anyone knows: the daemon's agent
    /// record first, the foreground process second.
    var agentApp: String { agent ?? runningApp }

    /// The chip on the row and tile: the MODEL when the transcript names one
    /// ("opus", "astra", "sol" — what actually tells sessions apart, as on
    /// the web wall), else the app. Shown even while the agent's own process
    /// is not in front.
    var appChip: String { shortModelName(agentModel) ?? runningApp }

    var runningApp: String {
        let p = foregroundProcess.trimmingCharacters(in: .whitespaces)
        let shells: Set<String> = ["zsh", "bash", "sh", "fish", "-zsh", "login", "node"]
        if p.isEmpty || shells.contains(p) { return "" }
        // claude retitles its process to its VERSION ("2.1.220") — a bare
        // version tells the user nothing, so name the app instead.
        if p.range(of: #"^v?\d+(\.\d+)+$"#, options: .regularExpression) != nil { return "claude" }
        return p
    }

    var relativeTime: String {
        guard lastActivityAt > 0 else { return "" }
        let s = Int(Date().timeIntervalSince1970 - lastActivityAt / 1000)
        if s < 10 { return "now" }
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h" }
        return "\(s / 86400)d"
    }
}

/// One session's whole rendered screen, for a switcher tile. Equatable so
/// the fetch can SKIP the store write when nothing changed — a @Published
/// dict mutation re-renders every visible tile, and an idle fleet was
/// rebuilding a dozen AttributedStrings every two seconds to draw the same
/// pixels.
struct ScreenPreview: Equatable {
    let text: String
    let cols: Int
    let rows: Int
    /// Styled runs per row (TileInk). Empty when the daemon has no colour
    /// for this session — the tile falls back to plain text.
    let colorRows: [[ColorRun]]
}


/// One scheduled check-back. `line` is the daemon's own description of the
/// trigger ("at 3:00 PM (in 2h)", "when the agent is next idle").
struct Checkback: Identifiable, Equatable {
    let id: String
    let session: String
    let message: String
    let status: String          // pending / delivered / cancelled
    let line: String
    let createdBy: String
    let fired: Bool
    let doneAt: Double          // delivered or cancelled, ms
    let sortKey: Double         // next fire time (ms) for ordering pending ones
    /// The trigger's timing, for the calendar: "at" / "every" / "idle" /
    /// "file" / "cmd", and its ms stamps (0 = absent).
    let triggerKind: String
    let at: Double
    let next: Double
    let everyMs: Double
    let until: Double

    init?(json o: [String: Any]) {
        guard let id = o["id"] as? String, let session = o["session"] as? String,
              let message = o["message"] as? String else { return nil }
        self.id = id
        self.session = session
        self.message = message
        status = (o["status"] as? String) ?? "pending"
        line = (o["line"] as? String) ?? ""
        createdBy = (o["createdBy"] as? String) ?? "user"
        fired = (o["firedAt"] as? NSNumber) != nil
        doneAt = ((o["deliveredAt"] as? NSNumber) ?? (o["cancelledAt"] as? NSNumber) ?? (o["createdAt"] as? NSNumber))?.doubleValue ?? 0
        let t = (o["trigger"] as? [String: Any]) ?? [:]
        sortKey = ((t["at"] as? NSNumber) ?? (t["next"] as? NSNumber))?.doubleValue ?? .greatestFiniteMagnitude
        triggerKind = (t["kind"] as? String) ?? ""
        at = (t["at"] as? NSNumber)?.doubleValue ?? 0
        next = (t["next"] as? NSNumber)?.doubleValue ?? 0
        everyMs = (t["everyMs"] as? NSNumber)?.doubleValue ?? 0
        until = (t["until"] as? NSNumber)?.doubleValue ?? 0
        whenText = Checkback.describe(trigger: t, now: Date().timeIntervalSince1970 * 1000)
    }

    /// The trigger in words — mirrors the web's describeTrigger.
    let whenText: String

    static func describe(trigger t: [String: Any], now: Double) -> String {
        let num = { (k: String) in (t[k] as? NSNumber)?.doubleValue ?? 0 }
        let clock = { (ms: Double) -> String in
            let d = Date(timeIntervalSince1970: ms / 1000)
            let f = DateFormatter()
            f.dateFormat = Calendar.current.isDateInToday(d) ? "h:mm a" : "EEE h:mm a"
            return f.string(from: d)
        }
        let span = { (ms: Double) -> String in
            let m = Int((abs(ms) / 60000).rounded())
            if m < 1 { return "now" }
            if m < 60 { return "\(m) min" }
            let h = m / 60, r = m % 60
            return r == 0 ? "\(h) h" : "\(h) h \(r) min"
        }
        let rel = { (ms: Double) -> String in ms >= now ? "in " + span(ms - now) : span(now - ms) + " ago" }
        switch (t["kind"] as? String) ?? "" {
        case "at": return "at \(clock(num("at"))) (\(rel(num("at"))))"
        case "every":
            var s = "every \(span(num("everyMs"))) · next \(rel(num("next")))"
            if num("until") > 0 { s += " · until \(clock(num("until")))" }
            return s
        case "idle": return num("afterMs") > 0 ? "when idle for \(span(num("afterMs")))" : "when the agent is next idle"
        case "file": return "when \((t["path"] as? String) ?? "a file") \(num("baselineMtime") > 0 ? "changes" : "exists")"
        case "cmd": return "when `\((t["command"] as? String) ?? "")` succeeds"
        default: return ""
        }
    }
}

/// "claude-opus-5-5" → "opus", "gpt-6.1-sol" → "sol" (hop web's
/// switcherModel.shortModelName, same rules).
func shortModelName(_ model: String?) -> String? {
    guard var m = model?.lowercased(), !m.isEmpty else { return nil }
    if let r = m.range(of: #"\[.*\]$"#, options: .regularExpression) { m.removeSubrange(r) }
    if let r = m.range(of: #"^claude-(\d[\d.-]*-)?[a-z]+"#, options: .regularExpression) {
        let head = String(m[r])
        return head.components(separatedBy: "-").last(where: { $0.range(of: #"^[a-z]+$"#, options: .regularExpression) != nil && $0 != "claude" })
    }
    if m.range(of: #"^gpt-[\d.]+-[a-z][a-z-]*$"#, options: .regularExpression) != nil,
       let dash = m.range(of: #"^gpt-[\d.]+-"#, options: .regularExpression) {
        return String(m[dash.upperBound...])
    }
    // Antigravity's: "Gemini 4 Carbon (Medium)" (as agy names it) or gemini-4-carbon → "carbon".
    if let r = m.range(of: #"^gemini[- ][\d.]+[- ][a-z]+"#, options: .regularExpression) {
        return String(m[r]).components(separatedBy: CharacterSet(charactersIn: " -")).last
    }
    return m.hasPrefix("claude-") ? String(m.dropFirst(7)) : m
}


/// A server pinned with `hop pin` — one entry of /api/sessions "apps".
struct PinnedApp: Identifiable, Equatable, Hashable {
    let name: String
    let label: String
    let port: Int
    let target: String
    var id: String { name }

    /// Missing on hosts older than hop2 d3d36e2, which is just "none".
    static func list(_ raw: Any?) -> [PinnedApp] {
        guard let arr = raw as? [[String: Any]] else { return [] }
        return arr.compactMap { o in
            guard let name = o["name"] as? String, let target = o["target"] as? String,
                  !target.isEmpty else { return nil }
            let port = (o["port"] as? Int) ?? 0
            let label = (o["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (port > 0 ? "Port \(port)" : name)
            return PinnedApp(name: name, label: label, port: port, target: target)
        }
    }

    /// The same live-server row Views opens, so the viewer and its cookie
    /// handling are the ones already proven there.
    var item: ArtifactItem {
        ArtifactItem(session: name, name: label, title: "", path: target,
                     isServer: true, bytes: 0, mtime: 0)
    }
}
