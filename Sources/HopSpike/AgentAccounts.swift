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

struct AgentAccount: Identifiable, Equatable {
    struct Meter: Equatable { let label: String; let percent: Double; let resetsAt: Double?; let idle: Bool }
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
    var id: String { dir }
    var name: String { isDefault ? "default" : label }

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
        sessions = (o["sessions"] as? Int) ?? 0
        let usage = o["usage"] as? [String: Any]
        meters = ((usage?["meters"] as? [[String: Any]]) ?? []).compactMap { m in
            guard let label = m["label"] as? String else { return nil }
            return Meter(label: label,
                         percent: (m["percent"] as? Double) ?? Double((m["percent"] as? Int) ?? 0),
                         resetsAt: (m["resetsAt"] as? Double) ?? (m["resetsAt"] as? Int).map(Double.init),
                         idle: (m["idle"] as? Bool) ?? false)
        }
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

    /// "5-hour 42% · Week 91%"; idle and already-reset meters read 0%.
    func usageLine(now: Double = Date().timeIntervalSince1970 * 1000) -> String {
        meters.map { m in
            let reset = m.resetsAt.map { $0 <= now } ?? false
            let pct = m.idle || reset ? 0 : min(100, Int(m.percent.rounded()))
            return "\(m.label) \(pct)%"
        }.joined(separator: " · ")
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
    @Published var loaded = false
    @Published var refreshing = false
    @Published var job: SignInJob?
    @Published var error: String?
    @Published var busy = false

    private let base: URL?
    private let token: String?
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
        loaded = true
        error = nil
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
                if let job = store.job, !(store.accounts[job.agent] ?? []).contains(where: { $0.dir == job.dir }) {
                    Section { signInCard(job) }
                }
                if !store.loaded && store.error == nil {
                    Section {
                        HStack { ProgressView(); Text("Reading the accounts on the host…").foregroundStyle(.secondary) }
                    }
                }
                if store.loaded {
                    ForEach(AgentKind.allCases) { agent in section(agent) }
                    Section {
                    } footer: {
                        Text("A sign-in page uses whichever account Safari is signed in to. For a different one, use Copy link and open it in a Private tab.")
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
        .task {
            await store.fetchJob()
            await store.load()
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
                row(a, dupe: dupes[a.dir])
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

    private func row(_ a: AgentAccount, dupe: String?) -> some View {
        let signingIn = store.job?.running == true && store.job?.dir == a.dir
        let out = a.loggedIn == false
        return HStack(alignment: .center, spacing: 10) {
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
                }
                Text(signingIn ? "Signing in…" : dupe.map { "\(a.who) — same login as \($0)" } ?? a.who)
                    .font(.caption).foregroundStyle(out ? .orange : .secondary)
                    .lineLimit(2)
                if !out, !a.meters.isEmpty {
                    Text(a.usageLine()).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 6)
            if !signingIn {
                Button {
                    code = ""
                    Task { await store.signIn(a) }
                } label: {
                    Text(out ? "Sign in" : dupe != nil ? "Sign in as other" : "Sign in again")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(out || dupe != nil ? .accentColor : .secondary)
                .disabled(store.busy || store.job?.running == true)
                .accessibilityIdentifier("sign in \(a.agent.rawValue) \(a.name)")
            }
        }
        .padding(.vertical, 2)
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
