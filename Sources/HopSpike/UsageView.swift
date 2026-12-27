import SwiftUI

// Usage, as hop on the Mac shows it (⌘⇧U, the menu-bar pies): every
// login's limits on one screen, and what the sessions spent. A port of
// hay/apps/web/src/components/UsagePanel.tsx and utils/usage.ts.
// The accounts themselves are managed in Agent accounts; this only reads.

/// One login's limits: the folders signed in to it share them.
struct UsageGroup: Identifiable {
    let account: AgentAccount
    let folders: [AgentAccount]
    let name: String
    let sessions: Int
    var id: String { folders.first?.dir ?? name }
}

enum UsageMath {
    static let order: [AgentKind] = [.codex, .claude, .antigravity]
    static let staleMs: Double = 15 * 60_000

    static func login(_ a: AgentAccount) -> String {
        a.loggedIn != false ? (a.email?.trimmingCharacters(in: .whitespaces) ?? "") : ""
    }
    static func name(_ a: AgentAccount) -> String { let l = login(a); return l.isEmpty ? a.name : l }

    /// usage.ts accountGroups: one row per login (and plan).
    static func groups(_ list: [AgentAccount]) -> [UsageGroup] {
        var groups: [[AgentAccount]] = []
        func samePlan(_ a: AgentAccount, _ b: AgentAccount) -> Bool {
            a.plan == nil || b.plan == nil || a.plan == b.plan
        }
        for a in list {
            let l: String = login(a).lowercased()
            var at: Int? = nil
            if !l.isEmpty {
                for (i, g) in groups.enumerated() where login(g[0]).lowercased() == l {
                    if g.allSatisfy({ samePlan(a, $0) }) { at = i; break }
                }
            }
            if let i = at { groups[i].append(a) } else { groups.append([a]) }
        }
        return groups.map { folders in
            let read = folders.filter { !$0.meters.isEmpty }
            let best = read.max { ($0.usageAt ?? 0) < ($1.usageAt ?? 0) } ?? folders[0]
            return UsageGroup(account: best, folders: folders, name: name(folders[0]),
                              sessions: folders.reduce(0) { $0 + $1.sessions })
        }
    }

    enum State { case ok, stale, unread, out }
    struct Pie { let scoped: Bool; let used: Int }
    struct Mark: Identifiable { let id: String; let agent: AgentKind; let pies: [Pie]; let state: State }

    /// usage.ts accountMark: Claude gets the fullest account-wide and the
    /// fullest model-scoped window; the others their fullest window.
    static func mark(_ a: AgentAccount, now: Double) -> Mark {
        func fullest(_ ms: [AgentAccount.Meter]) -> Int? { ms.map { AgentAccount.used($0, now: now) }.max() }
        var pies: [Pie] = []
        if a.agent == .claude {
            if let o = fullest(a.meters.filter { !$0.scoped }) { pies.append(Pie(scoped: false, used: o)) }
            if let s = fullest(a.meters.filter(\.scoped)) { pies.append(Pie(scoped: true, used: s)) }
        } else if let t = fullest(a.meters) { pies.append(Pie(scoped: false, used: t)) }
        let state: State = a.signedOut ? .out : a.meters.isEmpty ? .unread
            : (a.usageAt.map { now - $0 > staleMs } ?? true) ? .stale : .ok
        return Mark(id: a.dir, agent: a.agent, pies: pies, state: state)
    }

    /// Every login's mark, in the menu bar's order. Accounts out of rotation
    /// are left out, as the Mac's menu bar does.
    static func marks(_ accounts: [AgentKind: [AgentAccount]], now: Double) -> [Mark] {
        order.flatMap { kind in groups((accounts[kind] ?? []).filter { $0.pooled != false }).map { mark($0.account, now: now) } }
    }

    /// usage.ts meterColumns: the short windows first, then the weekly ones.
    static func columns(_ list: [AgentAccount]) -> [String] {
        var seen: [(label: String, window: String, i: Int)] = []
        for a in list { for m in a.meters where !seen.contains(where: { $0.label == m.label }) {
            seen.append((m.label, m.window, seen.count))
        } }
        func rank(_ w: String) -> Int { w == "5h" ? 0 : w == "week" ? 2 : 1 }
        return seen.sorted { rank($0.window) != rank($1.window) ? rank($0.window) < rank($1.window) : $0.i < $1.i }.map(\.label)
    }

    static func tokens(_ n: Double) -> String {
        let v = max(0, n)
        if v < 1000 { return String(Int(v.rounded())) }
        let (d, s): (Double, String) = v >= 1e9 ? (1e9, "B") : v >= 1e6 ? (1e6, "M") : (1e3, "k")
        let x = v / d
        return (x >= 100 ? String(Int(x.rounded())) : String(format: "%g", (x * 10).rounded() / 10)) + s
    }
    static func dollars(_ n: Double) -> String {
        let v = max(0, n)
        if v == 0 { return "$0" }
        if v < 0.01 { return "<$0.01" }
        if v < 100 { return String(format: "$%.2f", v) }
        let f = NumberFormatter(); f.numberStyle = .decimal; f.maximumFractionDigits = 0
        return "$" + (f.string(from: NSNumber(value: v.rounded())) ?? "\(Int(v))")
    }
    /// usage.ts costText: "—" when most tokens have no listed price.
    static func cost(_ t: TokenTotals) -> String {
        let all = t.input + t.output
        if all > 0 && t.unpriced >= all / 2 { return "—" }
        return dollars(t.cost) + (t.unpriced > 0 ? "+" : "")
    }
}

/// A circle holding what is left of a limit, as water: Claude's two limits
/// fill its two halves.
struct UsagePie: View {
    let mark: UsageMath.Mark
    var size: CGFloat = 18

    private func color(_ used: Int) -> Color { used >= 100 ? .red : used >= 80 ? .orange : .green }

    var body: some View {
        ZStack {
            Circle().fill(Color.secondary.opacity(0.18))
            if mark.state != .out {
                if mark.pies.count == 2 {
                    HStack(spacing: 1) {
                        water(mark.pies[0].used)
                        water(mark.pies[1].used)
                    }
                    .clipShape(Circle())
                } else if let p = mark.pies.first {
                    water(p.used).clipShape(Circle())
                }
            }
            Circle().strokeBorder(mark.state == .out ? Color.secondary : Color.secondary.opacity(0.5),
                                  style: StrokeStyle(lineWidth: 1, dash: mark.state == .out ? [2, 2] : []))
        }
        .frame(width: size, height: size)
        .opacity(mark.state == .stale || mark.state == .unread ? 0.5 : 1)
    }

    private func water(_ used: Int) -> some View {
        GeometryReader { g in
            let left = CGFloat(100 - min(100, max(0, used))) / 100
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Rectangle().fill(color(used)).frame(height: g.size.height * left)
            }
        }
    }
}

/// The wall's glance: up to nine logins in one small square, three by
/// three, as the Mac's menu-bar mark (usage.ts markGrid).
struct UsageGlance: View {
    let marks: [UsageMath.Mark]
    var side: CGFloat = 24

    var body: some View {
        let shown = Array(marks.prefix(9))
        let cols = shown.count <= 1 ? 1 : shown.count <= 4 ? 2 : 3
        let rows = Int((Double(shown.count) / Double(cols)).rounded(.up))
        let gap: CGFloat = 1.5
        let cell = (side - gap * CGFloat(max(cols, rows) - 1)) / CGFloat(max(cols, rows))
        VStack(spacing: gap) {
            ForEach(0..<rows, id: \.self) { r in
                HStack(spacing: gap) {
                    ForEach(0..<cols, id: \.self) { c in
                        let i = r * cols + c
                        if i < shown.count { UsagePie(mark: shown[i], size: cell) }
                        else { Color.clear.frame(width: cell, height: cell) }
                    }
                }
            }
        }
        .frame(width: side, height: side)
        .accessibilityLabel("Usage")
    }
}

struct TokenTotals {
    var input: Double = 0, output: Double = 0, cached: Double = 0, cost: Double = 0, unpriced: Double = 0
    init(_ o: [String: Any]) {
        func n(_ k: String) -> Double { (o[k] as? NSNumber)?.doubleValue ?? 0 }
        input = n("input"); output = n("output"); cached = n("cached"); cost = n("cost"); unpriced = n("unpriced")
    }
}

struct TokenPeriod {
    struct Total: Identifiable { let provider: String; let t: TokenTotals; let sessions: Int; var id: String { provider } }
    struct Session: Identifiable {
        let id: String; let provider: String; let name: String; let room: String?
        let t: TokenTotals; let lastActive: Double
    }
    let days: Int
    let totals: [Total]
    let sessions: [Session]
    let outside: (t: TokenTotals, runs: Int)?

    init?(_ o: [String: Any]) {
        guard let d = (o["days"] as? NSNumber)?.intValue else { return nil }
        days = d
        totals = ((o["totals"] as? [[String: Any]]) ?? []).map {
            Total(provider: ($0["provider"] as? String) ?? "", t: TokenTotals($0), sessions: ($0["sessions"] as? NSNumber)?.intValue ?? 0)
        }
        sessions = ((o["sessions"] as? [[String: Any]]) ?? []).compactMap { s in
            guard let hs = s["hopSession"] as? [String: Any] else { return nil }
            let provider = (s["provider"] as? String) ?? ""
            return Session(id: provider + ((s["id"] as? String) ?? "") + ((s["dir"] as? String) ?? ""),
                           provider: provider, name: (hs["name"] as? String) ?? "?",
                           room: hs["internalName"] as? String, t: TokenTotals(s),
                           lastActive: (s["lastActive"] as? NSNumber)?.doubleValue ?? 0)
        }
        if let out = o["outside"] as? [String: Any], let n = (out["sessions"] as? NSNumber)?.intValue, n > 0 {
            outside = (TokenTotals(out), n)
        } else { outside = nil }
    }
}

struct UsageView: View {
    @ObservedObject var store: AgentAccountsStore
    /// Opens Agent accounts (sign in, rotation).
    let openAccounts: () -> Void
    /// Opens a session named in the Tokens list.
    let openSession: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("usageTab") private var tab = "limits"
    @State private var days = 7
    @State private var periods: [TokenPeriod] = []
    @State private var reportState = "Counting what the sessions spent…"
    @State private var now = Date().timeIntervalSince1970 * 1000

    var body: some View {
        NavigationStack {
            List {
                Picker("", selection: $tab) {
                    Text("Limits").tag("limits")
                    Text("Tokens").tag("tokens")
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                if tab == "limits" { limits } else { tokensList }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Usage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Accounts") { openAccounts() }
                }
            }
            .refreshable {
                if tab == "limits" { await store.load(fresh: true) } else { await loadTokens() }
            }
        }
        .task {
            if !store.loaded { await store.load() }
            while !Task.isCancelled {
                now = Date().timeIntervalSince1970 * 1000
                if tab == "tokens" { await loadTokens() }
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .onChange(of: tab) { _, t in if t == "tokens" && periods.isEmpty { Task { await loadTokens() } } }
    }

    // MARK: Limits

    @ViewBuilder private var limits: some View {
        if !store.loaded {
            Text(store.error ?? "Reading each account's usage…").foregroundStyle(.secondary)
        }
        ForEach(UsageMath.order) { kind in
            let list = store.accounts[kind] ?? []
            if !list.isEmpty {
                Section(kind.title) {
                    let cols = UsageMath.columns(list)
                    ForEach(UsageMath.groups(list)) { g in groupRow(g, cols: cols) }
                }
            }
        }
        if store.loaded {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Keep going past a limit: \(store.overview.autoSwitch ? "on" : "off")").font(.footnote)
                    ForEach(Array(store.overview.actions.prefix(3).enumerated()), id: \.offset) { _, x in
                        let t = AccountWords.actionText(x)
                        Text("\(t.lead) \(Text(t.name).bold())\(t.rest) · \(AccountWords.relativeTime(x.at, now: now))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Read from each agent's own command line; reading it uses none of the limit."
                     + (store.checkedAt > 0 ? " Checked \(AccountWords.relativeTime(store.checkedAt, now: now)). Pull down to read again." : ""))
            }
        }
    }

    private func groupRow(_ g: UsageGroup, cols: [String]) -> some View {
        let a = g.account
        let mark = UsageMath.mark(a, now: now)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                UsagePie(mark: mark, size: 18)
                Text(g.name).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                if g.sessions > 0 {
                    Text("\(g.sessions)").font(.caption2.monospacedDigit())
                        .padding(.horizontal, 5).background(Color.secondary.opacity(0.18), in: Capsule())
                }
                if a.resets > 0 {
                    Text("↺\(a.resets)").font(.caption2).foregroundStyle(.secondary)
                }
                if mark.state == .stale { Text("old").font(.caption2).foregroundStyle(.orange) }
                Spacer(minLength: 0)
            }
            if mark.state == .out {
                Button("Signed out — sign in…") { openAccounts() }.font(.caption)
            } else if a.meters.isEmpty {
                Text(a.usageAvailable == false ? "No plan limits on this sign-in" : "Usage not read")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(cols, id: \.self) { c in
                    if let m = a.meters.first(where: { $0.label == c }) { MeterRow(meter: m, now: now) }
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: Tokens

    @ViewBuilder private var tokensList: some View {
        Picker("Period", selection: $days) {
            Text("24 hours").tag(1); Text("7 days").tag(7); Text("30 days").tag(30)
        }
        .pickerStyle(.segmented)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 4, trailing: 0))
        if let p = periods.first(where: { $0.days == days }) {
            Section {
                ForEach(p.totals) { t in
                    HStack(alignment: .firstTextBaseline) {
                        Text(AgentKind(rawValue: t.provider)?.title ?? t.provider).font(.subheadline.weight(.semibold))
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text("\(UsageMath.tokens(t.t.input + t.t.output)) tokens").font(.subheadline.monospacedDigit())
                            Text("\(t.sessions) sessions" + (UsageMath.cost(t.t) == "—" ? " · mostly models with no listed price" : " · \(UsageMath.cost(t.t)) at API prices"))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section {
                ForEach(p.sessions.prefix(80)) { s in
                    Button {
                        if let r = s.room { openSession(r) }
                    } label: {
                        HStack {
                            Text(s.name).font(.subheadline.monospaced()).lineLimit(1)
                            Spacer()
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(UsageMath.tokens(s.t.input + s.t.output)).font(.caption.monospacedDigit())
                                Text((UsageMath.cost(s.t) == "—" ? "" : "\(UsageMath.cost(s.t)) · ") + AccountWords.relativeTime(s.lastActive, now: now))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .tint(.primary)
                }
                if let o = p.outside {
                    HStack {
                        Text("\(o.runs) runs outside hop").font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        Text(UsageMath.tokens(o.t.input + o.t.output)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if p.sessions.isEmpty { Text("Nothing spent in this period.").foregroundStyle(.secondary) }
            } header: {
                Text("Sessions")
            } footer: {
                Text("Counted from the sessions' own history on the host, by the account folder each ran in.")
            }
        } else {
            Text(reportState).foregroundStyle(.secondary)
        }
    }

    private func loadTokens() async {
        guard let base = store.baseURL else { return }
        var req = URLRequest(url: base.appendingPathComponent("api/usage/sessions"))
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("user", forHTTPHeaderField: "x-hop-actor")
        if let t = store.bearer { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ps = o["periods"] as? [[String: Any]] else {
            if periods.isEmpty { reportState = "The sessions' history could not be read." }
            return
        }
        periods = ps.compactMap(TokenPeriod.init)
    }
}
