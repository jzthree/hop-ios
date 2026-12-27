import SwiftUI

// Agent accounts (Jian: "get hop ios up to date with the account system — at
// least allow me to sign in accounts on my phone"). The phone's side of hop
// web's Settings → Agent accounts (hop2 AccountSetup.tsx): every Claude Code,
// Codex and Antigravity login on the host, who each one is and how full, and
// signing one in from here — the host runs the agent's own sign-in, the phone
// opens its link in Safari and pastes back the code the page shows. On a
// phone that code step is the normal path: the page cannot reach the Mac's
// localhost callback, so Claude's page hands a code over instead.

enum AgentKind: String, CaseIterable, Identifiable {
    case claude, codex, antigravity
    var id: String { rawValue }
    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }
    var how: String {
        switch self {
        case .claude: return "Signs in through claude.ai. On a phone the page then shows a code: paste it here."
        case .codex: return "Signs in through ChatGPT and finishes in a browser on the Mac running hop."
        case .antigravity: return "Signs in with Google, whose page then shows a code to paste here."
        }
    }
}

/// A JSON number as Double (JSONSerialization hands back NSNumber).
private func num(_ v: Any?) -> Double? {
    guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
    return n.doubleValue
}

struct AgentAccount: Identifiable, Equatable {
    struct Meter: Equatable {
        var id: String
        let label: String
        let percent: Double
        let resetsAt: Double?
        let idle: Bool
        /// A limit of one model only (Claude's Fable week), not the account's.
        var scoped: Bool = false
        /// "5h", "week", …: orders the usage table's columns.
        var window: String = ""
    }
    struct Credits: Equatable { let has: Bool; let unlimited: Bool; let balance: Double? }
    let agent: AgentKind
    let dir: String
    let label: String
    let isDefault: Bool
    /// nil: not checked yet.
    let loggedIn: Bool?
    let email: String?
    let plan: String?
    let meters: [Meter]
    let sessions: Int
    /// Whether a stopped session may be moved here; nil where there is no rotation.
    var pooled: Bool?
    /// Its usage and banked resets go before the others' (a plan about to end).
    var spendFirst: Bool
    /// Whether a usage reading came back at all, and what it said of the plan.
    let usageRead: Bool
    let usageAvailable: Bool?
    /// When its usage was read (ms).
    let usageAt: Double?
    /// Codex: banked full resets and when they expire; whether the plan's own
    /// usage may be used now; its paid credits. Claude: paid extra usage.
    let resets: Int
    let resetsExpire: [Double]
    let ordinaryAllowed: Bool?
    let reached: String?
    let credits: Credits?
    let extraEnabled: Bool
    let extraReached: Bool
    var id: String { dir }
    var name: String { isDefault ? "default" : label }
    var signedOut: Bool { loggedIn == false }

    init?(_ o: [String: Any], agent: AgentKind) {
        guard let dir = o["dir"] as? String else { return nil }
        self.agent = agent
        self.dir = dir
        label = (o["label"] as? String) ?? dir
        isDefault = (o["isDefault"] as? Bool) ?? false
        let login = o["login"] as? [String: Any]
        loggedIn = login?["loggedIn"] as? Bool
        email = login?["email"] as? String
        plan = o["plan"] as? String
        sessions = Int(num(o["sessions"]) ?? 0)
        pooled = o["pooled"] as? Bool
        spendFirst = (o["spendFirst"] as? Bool) ?? false
        let usage = o["usage"] as? [String: Any]
        usageRead = usage != nil
        usageAt = num(o["usageAt"])
        usageAvailable = usage?["available"] as? Bool
        meters = ((usage?["meters"] as? [[String: Any]]) ?? []).enumerated().compactMap { i, m in
            guard let label = m["label"] as? String else { return nil }
            return Meter(id: (m["id"] as? String) ?? "\(i)", label: label,
                         percent: num(m["percent"]) ?? 0,
                         resetsAt: num(m["resetsAt"]),
                         idle: (m["idle"] as? Bool) ?? false,
                         scoped: (m["model"] as? String).map { !$0.isEmpty } ?? false
                            || !((m["models"] as? [Any]) ?? []).isEmpty,
                         window: (m["window"] as? String) ?? "")
        }
        resets = Int(num(usage?["resets"]) ?? 0)
        resetsExpire = ((usage?["resetsExpire"] as? [Any]) ?? []).compactMap(num)
        ordinaryAllowed = usage?["ordinaryAllowed"] as? Bool
        reached = (usage?["reached"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        credits = (usage?["credits"] as? [String: Any]).map {
            Credits(has: ($0["has"] as? Bool) ?? false, unlimited: ($0["unlimited"] as? Bool) ?? false,
                    balance: num($0["balance"]))
        }
        let extra = usage?["extra"] as? [String: Any]
        extraEnabled = (extra?["enabled"] as? Bool) ?? false
        extraReached = (extra?["reached"] as? Bool) ?? false
    }

    /// "max_20x" → "Max 20x" (accounts.ts planName).
    static func planName(_ plan: String?) -> String {
        let words = (plan ?? "").split(whereSeparator: { $0 == "_" || $0 == " " }).map(String.init)
        return words.enumerated().map { i, w in i == 0 ? w.prefix(1).uppercased() + w.dropFirst() : w }
            .joined(separator: " ")
    }

    /// "a@b.org · Max 20x", "Not signed in", "Not checked yet".
    var who: String {
        if loggedIn == false { return "Not signed in" }
        if loggedIn == nil { return "Not checked yet" }
        let s = [email ?? "", Self.planName(plan)].filter { !$0.isEmpty }.joined(separator: " · ")
        return s.isEmpty ? "Signed in" : s
    }

    /// How full a meter's bar is, 0–100: an idle window, or one that has
    /// already reset, is empty until something is spent in it.
    static func used(_ m: Meter, now: Double) -> Int {
        if m.idle || (m.resetsAt.map { $0 <= now } ?? false) { return 0 }
        return min(100, max(0, Int(m.percent.rounded())))
    }

    /// Past its plan's limit now (accounts.ts pastLimit).
    func pastLimit(now: Double) -> Bool {
        ordinaryAllowed == false || reached != nil
            || meters.contains { !$0.idle && ($0.resetsAt.map { $0 > now } ?? true) && $0.percent >= 100 }
    }

    /// "3 banked resets · the first expires Nov 30"; "" with none (accounts.ts resetsLine).
    func resetsLine(now: Double) -> String {
        guard resets > 0 else { return "" }
        let base = "\(resets) banked \(resets == 1 ? "reset" : "resets")"
        guard let first = resetsExpire.first(where: { $0 > now }) else { return base }
        return "\(base) · \(resets == 1 ? "it expires" : "the first expires") \(AccountWords.resetTime(first, now: now))"
    }

    /// Past its limit and still running on paid usage: what that line says, else "" (accounts.ts paidLine).
    func paidLine(now: Double) -> String {
        guard pastLimit(now: now) else { return "" }
        if let c = credits, c.has, !c.unlimited {
            let left = c.balance.map { " (\(Int($0.rounded()).formatted()) left)" } ?? ""
            return "Past its limit: its sessions run on paid credits\(left)."
        }
        if extraEnabled && !extraReached { return "Past its limit: its sessions run on paid extra usage." }
        return ""
    }
}

/// The rest of GET /api/accounts: the rotation's switches, who is waiting on
/// a limit, and what it did lately (accounts.ts AccountsOverview).
struct AccountsOverview: Equatable {
    struct Waiting: Equatable { let name: String; let until: Double?; let held: Double? }
    struct Action: Equatable {
        let at: Double
        let kind: String
        let name: String
        let from: String
        let to: String
        let why: String?
        let paid: Bool
        let model: String?
        let back: Bool
    }
    var autoSwitch = false
    /// Banked resets are spent at most one every this many hours; 0 = as soon as needed.
    var resetGapHours = 0
    var modelFallback = false
    var fallbackTo: String?
    var bridged = 0
    var agyModelFallback = false
    var agyFallbackTo: String?
    var agyBridged = 0
    var waiting: [Waiting] = []
    var actions: [Action] = []

    init() {}
    init(_ o: [String: Any]) {
        autoSwitch = (o["autoSwitch"] as? Bool) ?? false
        resetGapHours = Int(num(o["resetGapHours"]) ?? 0)
        modelFallback = (o["modelFallback"] as? Bool) ?? false
        fallbackTo = (o["fallbackTo"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        bridged = Int(num(o["bridged"]) ?? 0)
        agyModelFallback = (o["agyModelFallback"] as? Bool) ?? false
        agyFallbackTo = (o["agyFallbackTo"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        agyBridged = Int(num(o["agyBridged"]) ?? 0)
        waiting = ((o["waiting"] as? [[String: Any]]) ?? []).map {
            Waiting(name: ($0["name"] as? String) ?? ($0["session"] as? String) ?? "",
                    until: num($0["until"]), held: num($0["held"]))
        }
        actions = ((o["actions"] as? [[String: Any]]) ?? []).compactMap { x in
            guard let at = num(x["at"]) else { return nil }
            return Action(at: at, kind: (x["kind"] as? String) ?? "", name: (x["name"] as? String) ?? "",
                          from: (x["from"] as? String) ?? "", to: (x["to"] as? String) ?? "",
                          why: (x["why"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                          paid: (x["paid"] as? Bool) ?? false, model: x["model"] as? String,
                          back: (x["back"] as? Bool) ?? false)
        }
    }
}

/// The Accounts page's words, as hop web says them (hay utils/accounts.ts).
enum AccountWords {
    /// The paces offered for banked resets, in hours; 0 = as soon as one is needed.
    static let resetGaps = [0, 12, 24, 36, 48, 72]
    static func resetGapLabel(_ hours: Int) -> String { hours > 0 ? "\(hours) h" : "As needed" }

    /// A clock time today, a weekday and time this week, a date beyond.
    static func resetTime(_ at: Double, now: Double, calendar: Calendar = .current) -> String {
        let d = Date(timeIntervalSince1970: at / 1000)
        var time = Date.FormatStyle(date: .omitted, time: .shortened)
        time.timeZone = calendar.timeZone
        if at - now < 20 * 3600_000 && calendar.isDate(d, inSameDayAs: Date(timeIntervalSince1970: now / 1000)) {
            return d.formatted(time)
        }
        var day = Date.FormatStyle().weekday(.abbreviated)
        day.timeZone = calendar.timeZone
        if at - now < 6 * 86400_000 { return "\(d.formatted(day)) \(d.formatted(time))" }
        var date = Date.FormatStyle().month(.abbreviated).day()
        date.timeZone = calendar.timeZone
        return d.formatted(date)
    }

    /// Beside a meter's bar: "58% left · resets 3:10 PM", "not started".
    static func meterNote(_ m: AgentAccount.Meter, now: Double) -> String {
        if m.idle { return "not started" }
        if let r = m.resetsAt, r <= now { return "100% left · reset" }
        let pct = "\(100 - min(100, Int(m.percent.rounded())))% left"
        return m.resetsAt.map { "\(pct) · resets \(resetTime($0, now: now))" } ?? pct
    }

    /// What the rotation is waiting for, in one line; "" when nothing waits.
    static func waitingLine(_ waiting: [AccountsOverview.Waiting], now: Double) -> String {
        guard let firstOne = waiting.first else { return "" }
        let who = waiting.count == 1 ? "\(firstOne.name) is" : "\(waiting.count) sessions are"
        let first = waiting.compactMap(\.until).filter { $0 > now }.min()
        var next = ""
        if let first {
            next = waiting.contains(where: { $0.held == first })
                ? " — the next banked reset is spent \(resetTime(first, now: now))"
                : " — the first limit resets \(resetTime(first, now: now))"
        }
        return "\(who) stopped at a limit with no account to move to\(next)."
    }

    /// "claude-opus-5-5" → "Opus 5.5"; "fable[1m]" → "Fable"; "gemini-4-carbon-high" → "Gemini 4 Carbon".
    static func modelLabel(_ model: String?) -> String {
        let raw = model ?? ""
        let plain = raw.replacingOccurrences(of: "\\[[^\\]]*\\]$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "-(?:low|medium|high|xhigh|max)$", with: "", options: .regularExpression)
        func cap(_ w: Substring) -> String { w.prefix(1).uppercased() + w.dropFirst() }
        let letters = { (w: Substring) in !w.isEmpty && w.allSatisfy { ("a"..."z").contains($0) } }
        let digits = { (w: Substring) in !w.isEmpty && w.allSatisfy(\.isASCII) && w.allSatisfy(\.isNumber) }
        let parts = plain.split(separator: "-", omittingEmptySubsequences: false)
        if parts.count == 3, parts[0] == "gemini", digits(parts[1]), letters(parts[2]) {
            return "Gemini \(parts[1]) \(cap(parts[2]))"
        }
        // [claude-]name[-major[-minor]], the "claude-" optional.
        for p in [parts.first == "claude" ? Array(parts.dropFirst()) : nil, parts].compactMap({ $0 }) {
            guard (1...3).contains(p.count), letters(p[0]), p.dropFirst().allSatisfy(digits) else { continue }
            let version = p.dropFirst().joined(separator: ".")
            return cap(p[0]) + (version.isEmpty ? "" : " \(version)")
        }
        return raw.isEmpty ? "another model" : raw
    }

    /// One line of the rotation's log: the lead, the session's name (bold), the rest.
    static func actionText(_ x: AccountsOverview.Action) -> (lead: String, name: String, rest: String) {
        switch x.kind {
        case "model":
            let at = x.from != x.to ? ", on \(x.to)" : ""
            return x.back
                ? ("Put", x.name, " back on \(modelLabel(x.model))\(at)")
                : ("Continued", x.name, " on \(modelLabel(x.model))\(at) — no account had usage left for its own model")
        case "reset": return ("Spent a banked reset on", x.to, " for \(x.name)")
        case "move": return ("Moved", x.name, " from \(x.from) to \(x.to)\(x.paid ? " — \(x.from) was spending paid credits" : "")")
        default: return ("Told", x.name, " to continue on \(x.to)")
        }
    }

    /// "just now", "42s ago", "5m ago", "3h ago", "2d ago".
    static func relativeTime(_ ts: Double, now: Double) -> String {
        guard ts > 0 else { return "" }
        let s = Int((now - ts) / 1000)
        if s < 10 { return "just now" }
        if s < 60 { return "\(s)s ago" }
        let m = s / 60
        if m < 60 { return "\(m)m ago" }
        let h = m / 60
        if h < 24 { return "\(h)h ago" }
        return "\(h / 24)d ago"
    }
}

struct SignInJob: Equatable {
    let id: String
    let agent: AgentKind
    let dir: String
    let label: String
    let state: String
    let url: String?
    let wantsCode: Bool
    let email: String?
    let duplicateOf: String?
    let message: String?
    let lines: [String]
    var running: Bool { state == "running" }

    init?(_ o: [String: Any]?) {
        guard let o, let id = o["id"] as? String, let dir = o["dir"] as? String,
              let agent = AgentKind(rawValue: (o["agent"] as? String) ?? "") else { return nil }
        self.id = id
        self.agent = agent
        self.dir = dir
        label = (o["label"] as? String) ?? ""
        state = (o["state"] as? String) ?? "running"
        url = (o["url"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        wantsCode = (o["wantsCode"] as? Bool) ?? false
        email = o["email"] as? String
        duplicateOf = o["duplicateOf"] as? String
        message = o["message"] as? String
        lines = (o["lines"] as? [String]) ?? []
    }

    /// Whether this sign-in can take a code: Codex finishes in a browser on
    /// the Mac unless it asks; the others may hand one back (accounts.ts).
    var codeStep: Bool { agent != .codex || wantsCode }

    /// accounts.ts signInStatus.
    var status: String {
        switch state {
        case "done":
            let who = email.map { "Signed in as \($0)" } ?? "Signed in"
            return duplicateOf.map { "\(who) — the same login as \($0)" } ?? who
        case "failed": return message ?? "The sign-in did not finish"
        case "cancelled": return "Cancelled"
        default:
            if url == nil { return "Waiting for the sign-in link…" }
            if wantsCode {
                return agent == .antigravity ? "Waiting for the code Google shows: paste it below"
                    : "Paste the code the sign-in page shows below"
            }
            return agent == .codex ? "Finish in the browser on the Mac" : "Open the page, then paste the code it shows"
        }
    }
}

/// What the host makes of a typed account name ("Work 2" → "work-2"); ""
/// when nothing usable is left (accounts.ts accountSlug).
func accountSlug(_ raw: String) -> String {
    var s = raw.trimmingCharacters(in: .whitespaces).lowercased()
    s = s.replacingOccurrences(of: "[^a-z0-9_-]+", with: "-", options: .regularExpression)
    s = s.replacingOccurrences(of: "^-+|-+$", with: "", options: .regularExpression)
    s = String(s.prefix(24))
    return s == "default" ? "" : s
}

@MainActor
final class AgentAccountsStore: ObservableObject {
    @Published var accounts: [AgentKind: [AgentAccount]] = [:]
    @Published var overview = AccountsOverview()
    @Published var loaded = false
    @Published var refreshing = false
    @Published var job: SignInJob?
    @Published var error: String?
    /// What just happened ("Removed lab…"), until tapped away.
    @Published var notice: String?
    @Published var busy = false

    private var base: URL?
    private var token: String?
    /// Its own session: a fresh reading asks every CLI and can outlast the
    /// app's 25-second cap. Same cookie jar.
    private let http: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.httpCookieStorage = HTTPCookieStorage.shared
        cfg.httpCookieAcceptPolicy = .always
        cfg.timeoutIntervalForRequest = 90
        cfg.timeoutIntervalForResource = 120
        return URLSession(configuration: cfg)
    }()
    private var poll: Task<Void, Never>?

    init(base: URL?, token: String?) { self.base = base; self.token = token }
    /// Point a store made before the server was known (the wall's) at it.
    func configure(base: URL?, token: String?) { self.base = base; self.token = token }
    /// For the Usage screen's own reads.
    var baseURL: URL? { base }
    var bearer: String? { token }

    private func request(_ path: String, body: [String: Any]? = nil) async -> (Int, [String: Any]) {
        guard let base, var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return (0, [:]) }
        let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
        comps.path = "/" + parts[0]
        comps.percentEncodedQuery = parts.count > 1 ? parts[1] : nil
        guard let url = comps.url else { return (0, [:]) }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("user", forHTTPHeaderField: "x-hop-actor")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        guard let (data, resp) = try? await http.data(for: req) else { return (0, [:]) }
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, obj)
    }

    /// The last reading at once, then a fresh one (the web's order).
    func load(fresh: Bool = false) async {
        if !loaded { await read("api/accounts?cached=1") }
        refreshing = true
        await read(fresh ? "api/accounts?refresh=1" : "api/accounts")
        refreshing = false
    }

    private func read(_ path: String) async {
        let (code, obj) = await request(path)
        guard code == 200, let agents = obj["agents"] as? [String: Any] else {
            if !loaded { error = code == 0 ? "Couldn't reach the host" : "Couldn't read the accounts (\(code))" }
            return
        }
        var out: [AgentKind: [AgentAccount]] = [:]
        for kind in AgentKind.allCases {
            out[kind] = ((agents[kind.rawValue] as? [[String: Any]]) ?? []).compactMap { AgentAccount($0, agent: kind) }
        }
        accounts = out
        overview = AccountsOverview(obj)
        loaded = true
        error = nil
    }

    /// When the newest usage reading was taken (ms), 0 before any.
    var checkedAt: Double { accounts.values.flatMap { $0 }.compactMap(\.usageAt).max() ?? 0 }

    // ---- The rotation (POST /api/accounts/settings, as hop web's Settings) ----

    /// The switch flips at once; the host's answer, read back, has the last word.
    private func setting(_ body: [String: Any]) async {
        let (code, _) = await request("api/accounts/settings", body: body)
        if code != 200 { error = "That didn't work" }
        await read("api/accounts?cached=1")
    }

    func setRotation(_ on: Bool) async { overview.autoSwitch = on; await setting(["autoSwitch": on]) }
    func setResetGap(_ hours: Int) async { overview.resetGapHours = hours; await setting(["resetGapHours": hours]) }
    func setModelFallback(_ on: Bool) async { overview.modelFallback = on; await setting(["modelFallback": on]) }
    func setAgyModelFallback(_ on: Bool) async { overview.agyModelFallback = on; await setting(["agyModelFallback": on]) }

    private func update(_ a: AgentAccount, _ change: (inout AgentAccount) -> Void) {
        guard var list = accounts[a.agent], let i = list.firstIndex(where: { $0.dir == a.dir }) else { return }
        change(&list[i])
        accounts[a.agent] = list
    }

    /// Whether a stopped session may be moved to this account.
    func setPooled(_ a: AgentAccount, _ on: Bool) async {
        update(a) { $0.pooled = on }
        await setting(["dir": a.dir, "pooled": on])
    }

    /// Sessions go to this account before the others, and its banked resets first.
    func setSpendFirst(_ a: AgentAccount, _ on: Bool) async {
        update(a) { $0.spendFirst = on }
        await setting(["dir": a.dir, "spendFirst": on])
    }

    /// Out of hop's lists and the rotation, its sign-in forgotten; the host
    /// keeps its folder in removed-accounts. Not the agent's own folder.
    func remove(_ a: AgentAccount) async {
        busy = true
        let (code, obj) = await request("api/accounts/remove", body: ["agent": a.agent.rawValue, "dir": a.dir])
        busy = false
        guard code == 200 else { error = (obj["error"] as? String) ?? "Could not remove it"; return }
        notice = "Removed \(a.label)" + ((obj["movedTo"] as? String).map { ". Its folder is kept in \($0)" } ?? "")
        await load(fresh: true)
    }

    /// A sign-in already running on the host (from the web, or before the
    /// app was closed) is picked up and followed.
    func fetchJob() async {
        let (code, obj) = await request("api/accounts/signin")
        guard code == 200 else { return }
        apply(SignInJob(obj["job"] as? [String: Any]))
    }

    private func apply(_ next: SignInJob?) {
        let ended = job?.running == true && next?.running != true && next?.id == job?.id
        job = next
        if ended { Task { await load(fresh: true) } }
        if next?.running == true { follow() } else { poll?.cancel(); poll = nil }
    }

    private func follow() {
        guard poll == nil else { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard let self, !Task.isCancelled else { return }
                let (code, obj) = await self.request("api/accounts/signin")
                if code == 200 {
                    let next = SignInJob(obj["job"] as? [String: Any])
                    if next != self.job {
                        self.poll = nil   // apply re-arms it while running
                        self.apply(next)
                        return
                    }
                }
            }
        }
    }

    func stop() { poll?.cancel(); poll = nil }

    func signIn(_ account: AgentAccount) async { await signIn(agent: account.agent, dir: account.dir) }

    func signIn(agent: AgentKind, dir: String, email: String? = nil) async {
        busy = true
        defer { busy = false }
        var body: [String: Any] = ["agent": agent.rawValue, "dir": dir]
        if let email, !email.isEmpty { body["email"] = email }
        let (code, obj) = await request("api/accounts/signin", body: body)
        if let j = SignInJob(obj["job"] as? [String: Any]) { apply(j) }
        if code != 200 { error = (obj["error"] as? String) ?? "Could not start the sign-in" }
    }

    func add(agent: AgentKind, name: String, email: String) async {
        let slug = accountSlug(name)
        guard !slug.isEmpty else { error = "A short name is needed: letters, digits, - or _"; return }
        busy = true
        let (code, obj) = await request("api/accounts/add", body: ["agent": agent.rawValue, "name": slug])
        busy = false
        guard code == 200, let dir = (obj["home"] as? [String: Any])?["dir"] as? String else {
            error = (obj["error"] as? String) ?? "Could not add the account"
            return
        }
        await read("api/accounts?cached=1")
        await signIn(agent: agent, dir: dir, email: agent == .claude ? email.trimmingCharacters(in: .whitespaces) : nil)
    }

    @discardableResult
    func send(code text: String) async -> Bool {
        guard let job, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let (code, obj) = await request("api/accounts/signin/input",
                                        body: ["id": job.id, "text": text.trimmingCharacters(in: .whitespacesAndNewlines)])
        if let j = SignInJob(obj["job"] as? [String: Any]) { apply(j) }
        if code != 200 { error = (obj["error"] as? String) ?? "That didn't go through" }
        return code == 200
    }

    func cancel() async {
        guard let job else { return }
        let (_, obj) = await request("api/accounts/signin/cancel", body: ["id": job.id])
        if let j = SignInJob(obj["job"] as? [String: Any]) { apply(j) }
    }

    func dismissJob() { stop(); job = nil }

    var progress: (signedIn: Int, total: Int) {
        let all = accounts.values.flatMap { $0 }
        return (all.filter { $0.loggedIn == true }.count, all.count)
    }

    /// dir → the name of an earlier folder of the same agent with the same login.
    func sameLogin(_ list: [AgentAccount]) -> [String: String] {
        var out: [String: String] = [:]
        for (i, a) in list.enumerated() {
            guard a.loggedIn == true, let mail = a.email?.lowercased() else { continue }
            if let first = list.firstIndex(where: { $0.loggedIn == true && $0.email?.lowercased() == mail }), first != i {
                out[a.dir] = list[first].name
            }
        }
        return out
    }
}

struct AgentAccountsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store: AgentAccountsStore
    @State private var code = ""
    @FocusState private var codeFocused: Bool
    @State private var adding: AgentKind?
    @State private var newName = ""
    @State private var newEmail = ""
    @State private var copied = false
    /// Out to the sign-in page and not back yet.
    @State private var away = false
    /// The account whose Remove is being asked about.
    @State private var removing: AgentAccount?

    init(base: URL?, token: String?) {
        _store = StateObject(wrappedValue: AgentAccountsStore(base: base, token: token))
    }

    var body: some View {
        NavigationStack {
            List {
                if let err = store.error {
                    Section {
                        Button { store.error = nil } label: {
                            Label(err, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if let note = store.notice {
                    Section {
                        Button { store.notice = nil } label: {
                            Label(note, systemImage: "checkmark.circle").font(.footnote)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if let job = store.job, !(store.accounts[job.agent] ?? []).contains(where: { $0.dir == job.dir }) {
                    Section { signInCard(job) }
                }
                if !store.loaded && store.error == nil {
                    Section {
                        HStack { ProgressView(); Text("Reading the accounts on the host…").foregroundStyle(.secondary) }
                    }
                }
                if store.loaded {
                    rotationSection
                    ForEach(AgentKind.allCases) { agent in section(agent) }
                    latelySection
                    Section {
                    } footer: {
                        let checked = store.checkedAt
                        Text("Usage is read from each agent's own command line; reading it uses none of the limit."
                             + (checked > 0 ? " Checked \(AccountWords.relativeTime(checked, now: nowMs)); pull down to read it again." : "")
                             + "\n\nA sign-in page uses whichever account Safari is signed in to. For a different one, use Copy link and open it in a Private tab.")
                    }
                }
            }
            .refreshable { await store.load(fresh: true) }
            .navigationTitle("Agent accounts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if store.loaded {
                        let p = store.progress
                        Label("\(p.signedIn)/\(p.total)", systemImage: "checkmark.circle")
                            .labelStyle(.titleAndIcon)
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            .fixedSize()
                            .accessibilityLabel("\(p.signedIn) of \(p.total) accounts signed in")
                            .accessibilityIdentifier("accounts progress")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
            .alert("Add \(adding?.title ?? "") account", isPresented: Binding(
                get: { adding != nil }, set: { if !$0 { adding = nil } })) {
                TextField("Name: work, lab, personal…", text: $newName)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if adding == .claude {
                    TextField("Email (optional)", text: $newEmail)
                        .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Button("Cancel", role: .cancel) { adding = nil }
                Button("Add and sign in") {
                    if let a = adding {
                        let n = newName, e = newEmail
                        Task { await store.add(agent: a, name: n, email: e) }
                    }
                    adding = nil
                }
            } message: {
                let slug = accountSlug(newName)
                if let a = adding, !slug.isEmpty {
                    Text("Folder ~/.\(a == .antigravity ? "gemini" : a.rawValue)_\(slug) on the host")
                } else {
                    Text("Each account gets its own folder on the host.")
                }
            }
        }
        .alert(removing.map { $0.sessions > 0 ? "\($0.label) is in use" : "Remove \($0.label)?" } ?? "",
               isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { a in
            if a.sessions > 0 {
                Button("OK", role: .cancel) {}
            } else {
                Button("Remove \(a.label)", role: .destructive) { Task { await store.remove(a) } }
                Button("Cancel", role: .cancel) {}
            }
        } message: { a in
            if a.sessions > 0 {
                Text("\(a.sessions) running \(a.sessions == 1 ? "session uses" : "sessions use") \(a.label). Move \(a.sessions == 1 ? "it" : "them") to another account, or close \(a.sessions == 1 ? "it" : "them"), before removing it.")
            } else {
                Text("It leaves hop's lists and the rotation, and the host forgets its sign-in. Its folder, \(Self.shortPath(a.dir)), is kept with its conversations in hop's removed-accounts folder.")
            }
        }
        .task {
            await store.fetchJob()
            await store.load()
            // Every minute while it is open, as hop web's page does (the host
            // keeps each reading that long, so the CLIs are asked no oftener).
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { break }
                if scenePhase == .active { await store.load() }
            }
        }
        .onDisappear { store.stop() }
        // Back from Safari with a sign-in waiting on its code: the box, ready.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background || phase == .inactive {
                if store.job?.running == true { away = true }
            } else if phase == .active, away {
                away = false
                Task {
                    await store.fetchJob()
                    if store.job?.running == true, store.job?.codeStep == true {
                        codeFocused = true
                    }
                }
            }
        }
    }

    @ViewBuilder private func section(_ agent: AgentKind) -> some View {
        let list = store.accounts[agent] ?? []
        let dupes = store.sameLogin(list)
        Section {
            ForEach(list) { a in
                row(a, dupe: dupes[a.dir], several: list.count > 1)
                if let job = store.job, job.dir == a.dir { signInCard(job) }
            }
            if list.isEmpty {
                Text(agent == .antigravity ? "Antigravity (agy) has not run on this host." : "None on this host yet.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button {
                newName = ""; newEmail = ""; adding = agent
            } label: {
                Label("Add \(agent == .antigravity ? "an" : "a") \(agent.title) account", systemImage: "plus")
                    .font(.subheadline)
            }
            .disabled(store.busy || store.job?.running == true || (agent == .antigravity && list.isEmpty))
        } header: {
            Text(agent.title)
        } footer: {
            Text(agent.how)
        }
    }

    private var nowMs: Double { Date().timeIntervalSince1970 * 1000 }

    static func shortPath(_ dir: String) -> String {
        dir.replacingOccurrences(of: "^/Users/[^/]+|^/home/[^/]+", with: "~", options: .regularExpression)
    }

    private func onOff(_ get: Bool, _ set: @escaping (Bool) async -> Void) -> Binding<Bool> {
        Binding(get: { get }, set: { v in Task { await set(v) } })
    }

    private func titled(_ title: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
    }

    /// Keep going past a limit, and its paces (hop web: Settings → Agent accounts).
    @ViewBuilder private var rotationSection: some View {
        let o = store.overview
        let now = nowMs
        Section {
            Toggle(isOn: onOff(o.autoSwitch) { await store.setRotation($0) }) {
                titled("Keep going past a limit",
                       "A session stopped at its account's limit moves to one with room and is told to continue.")
            }
            .accessibilityIdentifier("rotation")
            if o.autoSwitch, case let waiting = AccountWords.waitingLine(o.waiting, now: now), !waiting.isEmpty {
                Label(waiting, systemImage: "hourglass").font(.footnote).foregroundStyle(.orange)
            }
            if o.autoSwitch, !(store.accounts[.codex] ?? []).isEmpty {
                Picker(selection: Binding(get: { o.resetGapHours }, set: { h in Task { await store.setResetGap(h) } })) {
                    ForEach(Array(Set(AccountWords.resetGaps + [o.resetGapHours])).sorted(), id: \.self) { h in
                        Text(AccountWords.resetGapLabel(h)).tag(h)
                    }
                } label: {
                    titled("Spend Codex's banked resets",
                           "At most one this often when no account has room. One about to expire is spent all the same.")
                }
                .pickerStyle(.menu)
            }
            if o.autoSwitch, let to = o.fallbackTo, !(store.accounts[.claude] ?? []).isEmpty {
                let model = AccountWords.modelLabel(to)
                Toggle(isOn: onOff(o.modelFallback) { await store.setModelFallback($0) }) {
                    titled("Continue on \(model) when Fable runs out",
                           "With no Fable usage left on any account, a stopped session goes on with \(model), and back on Fable once there is room."
                           + (o.bridged > 0 ? " \(o.bridged) \(o.bridged == 1 ? "session is" : "sessions are") on \(model) now." : ""))
                }
            }
            if o.autoSwitch, let to = o.agyFallbackTo, !(store.accounts[.antigravity] ?? []).isEmpty {
                let model = AccountWords.modelLabel(to)
                Toggle(isOn: onOff(o.agyModelFallback) { await store.setAgyModelFallback($0) }) {
                    titled("Continue on \(model) when Gemini runs out",
                           "An Antigravity session with no Gemini usage on any account for two hours goes on with \(model) in the same conversation."
                           + (o.agyBridged > 0 ? " \(o.agyBridged) \(o.agyBridged == 1 ? "session is" : "sessions are") on \(model) now." : ""))
                }
            }
        } header: {
            Text("Rotation")
        } footer: {
            if o.autoSwitch {
                Text("Accounts marked Use up first get sessions first. With nothing left anywhere, a session continues when a limit resets.")
            }
        }
    }

    /// What the rotation did lately, newest first.
    @ViewBuilder private var latelySection: some View {
        let actions = store.overview.actions
        if !actions.isEmpty {
            let now = nowMs
            Section("Lately") {
                ForEach(Array(actions.enumerated()), id: \.offset) { _, x in
                    let t = AccountWords.actionText(x)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(t.lead) \(Text(t.name).bold())\(t.rest)")
                                .font(.footnote)
                            Spacer(minLength: 6)
                            Text(AccountWords.relativeTime(x.at, now: now))
                                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        if let why = x.why {
                            Text(why).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
            }
        }
    }

    private func row(_ a: AgentAccount, dupe: String?, several: Bool) -> some View {
        let signingIn = store.job?.running == true && store.job?.dir == a.dir
        let out = a.signedOut
        let now = nowMs
        // Signed out, or the same login as another folder: Sign in, in view.
        let signInShown = out || dupe != nil
        let inRotation = a.pooled != false
        let switches = !out && several && a.pooled != nil
        let resets = out ? "" : a.resetsLine(now: now)
        let paid = out ? "" : a.paidLine(now: now)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                Circle()
                    .fill(signingIn ? Color.blue : out ? Color.orange : dupe != nil ? Color.yellow
                          : a.loggedIn == true ? Color.green : Color.gray)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(a.name).font(.subheadline.weight(.semibold))
                        if a.sessions > 0 {
                            Text("\(a.sessions) session\(a.sessions == 1 ? "" : "s")")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        if switches && !inRotation { tag("not in rotation", .secondary) }
                        if switches && inRotation && a.spendFirst { tag("use up first", .purple) }
                    }
                    Text(signingIn ? "Signing in…" : dupe.map { "\(a.who) — same login as \($0)" } ?? a.who)
                        .font(.caption).foregroundStyle(out ? .orange : .secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                if !signingIn {
                    if signInShown {
                        Button {
                            code = ""
                            Task { await store.signIn(a) }
                        } label: {
                            Text(out ? "Sign in" : "Sign in as other").font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.busy || store.job?.running == true)
                        .accessibilityIdentifier("sign in \(a.agent.rawValue) \(a.name)")
                    }
                    if !signInShown || switches || !a.isDefault {
                        Menu {
                            if !signInShown {
                                Button {
                                    code = ""
                                    Task { await store.signIn(a) }
                                } label: { Label("Sign in again", systemImage: "person.badge.key") }
                                .disabled(store.busy || store.job?.running == true)
                            }
                            if switches {
                                Toggle(isOn: onOff(inRotation) { await store.setPooled(a, $0) }) {
                                    Label("In rotation", systemImage: "arrow.triangle.2.circlepath")
                                }
                                if inRotation {
                                    Toggle(isOn: onOff(a.spendFirst) { await store.setSpendFirst(a, $0) }) {
                                        Label("Use up first", systemImage: "hourglass.bottomhalf.filled")
                                    }
                                }
                            }
                            if !a.isDefault {
                                Divider()
                                Button(role: .destructive) { removing = a } label: {
                                    Label("Remove…", systemImage: "trash")
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.title3)
                                .frame(width: 32, height: 32).contentShape(Rectangle())
                        }
                        .accessibilityLabel("\(a.name) options")
                        .accessibilityIdentifier("options \(a.agent.rawValue) \(a.name)")
                    }
                }
            }
            if !out {
                if !a.meters.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(a.meters, id: \.id) { m in MeterRow(meter: m, now: now) }
                    }
                    .padding(.leading, 18)
                } else if a.loggedIn == true {
                    Text(a.usageRead && a.usageAvailable == false
                         ? "No plan limits on this sign-in (an API key, or no subscription)."
                         : "Its usage could not be read.")
                        .font(.caption2).foregroundStyle(.secondary).padding(.leading, 18)
                }
                if !resets.isEmpty {
                    Text(resets).font(.caption2).foregroundStyle(.secondary).padding(.leading, 18)
                }
                if !paid.isEmpty {
                    Text(paid).font(.caption2).foregroundStyle(.orange).padding(.leading, 18)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color.opacity(0.12), in: Capsule())
            .lineLimit(1).fixedSize()
    }

    @ViewBuilder private func signInCard(_ job: SignInJob) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(job.agent.title) · \(job.label)").font(.subheadline.weight(.semibold))
                Spacer()
                if job.running { ProgressView().controlSize(.small) }
            }
            Text(job.status)
                .font(.footnote)
                .foregroundStyle(job.state == "failed" ? .orange : job.duplicateOf != nil ? .yellow : .secondary)
                .accessibilityIdentifier("sign-in status")
            if job.running {
                if let link = job.url, let url = URL(string: link) {
                    HStack(spacing: 8) {
                        Button {
                            away = true
                            openURL(url)
                        } label: {
                            Label("Open sign-in page", systemImage: "safari")
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("open sign-in page")
                        Button {
                            UIPasteboard.general.string = link
                            copied = true
                            Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                        } label: { Text(copied ? "Copied" : "Copy link") }
                        .buttonStyle(.bordered)
                    }
                }
                if job.codeStep {
                    HStack(spacing: 8) {
                        TextField("Paste the code here", text: $code)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced))
                            .focused($codeFocused)
                            .submitLabel(.send)
                            .onSubmit { sendCode() }
                            .padding(.horizontal, 10).frame(height: 36)
                            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityIdentifier("sign-in code")
                        if code.isEmpty {
                            PasteButton(payloadType: String.self) { strings in
                                if let s = strings.first { code = s.trimmingCharacters(in: .whitespacesAndNewlines) }
                            }
                            .labelStyle(.iconOnly)
                            .buttonBorderShape(.roundedRectangle)
                        } else {
                            Button("Send") { sendCode() }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("send sign-in code")
                        }
                    }
                }
            }
            if !job.lines.isEmpty {
                DisclosureGroup("What the sign-in says") {
                    Text(job.lines.suffix(12).joined(separator: "\n"))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption)
            }
            HStack {
                if job.running {
                    Button("Cancel sign-in", role: .destructive) { Task { await store.cancel() } }
                        .font(.footnote)
                } else {
                    if job.state != "done" || job.duplicateOf != nil {
                        Button("Try again") { code = ""; Task { await store.signIn(agent: job.agent, dir: job.dir) } }
                            .font(.footnote)
                    }
                    Spacer()
                    Button("Close") { store.dismissJob() }.font(.footnote)
                }
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }

    private func sendCode() {
        let c = code
        Task { if await store.send(code: c) { code = "" } }
    }
}

/// One limit: its name, how much is left as a bar, and when it resets.
struct MeterRow: View {
    let meter: AgentAccount.Meter
    let now: Double

    var body: some View {
        let used = AgentAccount.used(meter, now: now)
        let left = Double(100 - used) / 100
        let color: Color = used >= 100 ? .red : used >= 80 ? .orange : .green
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(meter.label).font(.caption2).foregroundStyle(.primary.opacity(0.8)).lineLimit(1)
                Spacer(minLength: 4)
                Text(AccountWords.meterNote(meter, now: now))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.18))
                    Capsule().fill(color.opacity(0.85)).frame(width: max(0, g.size.width * left))
                }
            }
            .frame(height: 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(meter.label): \(AccountWords.meterNote(meter, now: now))")
    }
}
