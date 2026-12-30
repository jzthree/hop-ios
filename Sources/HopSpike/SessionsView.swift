import os
import SwiftUI
import TipKit

// Home screen: the fleet, attention-first — the native sibling of the web
// switcher. Search, user/agent/all scope, optional project grouping, and
// create / rename / kill / agent-access.
//
// Structure note: this body is deliberately split into small computed pieces.
// One flat `List { … }` carrying the whole modifier chain blew past SwiftUI's
// type-checker budget ("unable to type-check this expression in reasonable
// time") — a compile-time cliff, not a style preference.
struct SessionsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var notifier = HopNotifier.shared
    @StateObject private var network = NetworkConditions.shared

    @State private var path: [String] = []
    @State private var showingPulse = false
    @State private var filter = ProcessInfo.processInfo.environment["HOP_DEV_FILTER"] ?? ""
    /// The Parked section starts folded, like the desktop's "▸ parked · N".
    @State private var parkedOpen = false
    /// The session whose check-backs sheet is open.
    @State private var checkbackTarget: HopSession?
    @State private var wallConfirm: WallConfirm?
    @State private var desktopReady = false
    @State private var showDesktop = ProcessInfo.processInfo.environment["HOP_DEV_SHEET"] == "desktop"
    @State private var updateInfo: HopUpdateInfo?
    @AppStorage("hopUpdateDismissed") private var updateDismissed = ""
    /// The outcome of a wall verb that reports back (take, account switch).
    @State private var wallNotice: String?
    @State private var scope: SessionScope = {
        switch ProcessInfo.processInfo.environment["HOP_DEV_SCOPE"] {
        case "all": return .all
        case "agent": return .agent
        default: return .user
        }
    }()
    @State private var creating = ProcessInfo.processInfo.environment["HOP_DEV_SHEET"] == "new"
    @State private var newName = ""
    @State private var renaming: HopSession?
    @State private var renameText = ""
    @State private var taglineTarget: HopSession?
    @State private var taglineText = ""
    @State private var killTarget: HopSession?
    @State private var replyTarget: HopSession?
    @State private var newFolderFor: HopSession?
    @State private var newFolderName = ""
    @State private var replyText = ""
    /// Recent (flat) / By project (cwd heuristic) / By folder (Jian's own
    /// filing). Migrates the old Bool preference on first read.
    @AppStorage("groupMode") private var groupModeRaw = ""
    private var groupMode: GroupMode {
        get {
            if let m = GroupMode(rawValue: groupModeRaw) { return m }
            return UserDefaults.standard.bool(forKey: "groupByProject") ? .project : .recent
        }
    }
    private func setGroupMode(_ m: GroupMode) { groupModeRaw = m.rawValue }
    /// The list/tiles choice is the user's: tiles are the web switcher's
    /// space-efficient wall of live screens; the list keeps taglines, swipe
    /// actions and grouping. Neither is objectively right — so a toggle.
    @AppStorage("switcherTiles") private var switcherTiles = false
    /// The list/tiles choice is UserDefaults-STICKY and the suite shares one
    /// app container, so a probe that ends in tiles silently rewrites what
    /// every later wall test is looking at — tiles have no list rows, so row
    /// swipe actions simply do not exist and the failures read as feature
    /// regressions (this cost a long bisect on 2026-07-31). Tests pin the
    /// mode explicitly instead of inheriting whatever ran last.
    private var showTiles: Bool {
        if let v = ProcessInfo.processInfo.environment["HOP_DEV_TILES"] { return v == "1" }
        return switcherTiles
    }
    /// Dark / Light / Match iPhone — its one home is this menu (Appearance.swift).
    @AppStorage(AppAppearance.key) private var appearanceRaw = AppAppearance.dark.rawValue
    @State private var showAgentAccounts = ProcessInfo.processInfo.environment["HOP_DEV_SHEET"] == "accounts"
    @State private var showUsage = ProcessInfo.processInfo.environment["HOP_DEV_SHEET"] == "usage"
    /// Dev only: the queue card over a blank page, on a real session's queue,
    /// with its buttons inert — a look without opening (resizing) a terminal.
    @State private var showQueueDev = ProcessInfo.processInfo.environment["HOP_DEV_SHEET"] == "queue"
    @State private var queueDevCollapsed = true
    /// The accounts, read for the wall's usage pies and the Usage screen.
    @StateObject private var usageStore = AgentAccountsStore(base: nil, token: nil)
    @State private var usageNow = Date().timeIntervalSince1970 * 1000
    private var usageMarks: [UsageMath.Mark] { UsageMath.marks(usageStore.accounts, now: usageNow) }
    @State private var showAccount = ProcessInfo.processInfo.environment["HOP_DEV_SHEET"] == "account"
    @State private var showCodexApp = ProcessInfo.processInfo.environment["HOP_DEV_SHEET"] == "codex"
    @State private var showAllCheckbacks = ProcessInfo.processInfo.environment["HOP_DEV_SHEET"] == "scheduled"
    // Same dev hook the Account sheet uses, so a screenshot check can reach
    // the fleet-wide list without a gesture.
    @State private var showArtifacts = {
#if DEBUG
        ProcessInfo.processInfo.environment["HOP_DEV_SHEET"] == "views"
#else
        false
#endif
    }()
    @State private var contentMatches: [ContentMatch] = []
    /// Rows currently on screen. Previews cost the daemon a render each, so the
    /// budget is small and fixed — this decides WHERE it is spent.
    @State private var visibleRows: Set<String> = []
    @State private var previewSweep = 0
    /// Asked once, ever. The whole point of this app is being told when an
    /// agent wants you, and that shipped OFF and three taps deep in a menu —
    /// so the one person who'd benefit had to already know it existed.
    @AppStorage("askedAboutNotifications") private var askedAboutNotifications = false
    @State private var offerNotifications = false
    /// Same reasoning as the notification offer, same shape: the biometric
    /// lock shipped OFF and three taps deep in Server & account, so the one
    /// person who wanted it reported the app "still does not have biometric
    /// login" — it had had it for weeks. Offer it once, in context.
    @AppStorage("askedAboutBioLock") private var askedAboutBioLock = false
    @State private var offerBioLock = false
    /// Which briefing has been read. Keyed by its timestamp, so dismissing
    /// hides THIS one and the next scheduled digest appears on its own.
    @AppStorage("digestDismissed") private var digestDismissed = ""
    /// Read state, per briefing: which stories have been opened, keyed to the
    /// briefing they belong to so a new edition arrives all-unread. Stored as
    /// generatedAt + the opened session names, comma-joined — one default,
    /// self-pruning, no migration.
    @AppStorage("digestReadLedger") private var digestReadLedger = ""
    /// The briefing's read witness for this device (see DigestReadWitness).
    @StateObject private var digestWitness = DigestReadWitness()

    private func digestReadSet(for stamp: String) -> Set<String> {
        var read: Set<String> = []
        let parts = digestReadLedger.components(separatedBy: "|")
        if parts.first == stamp, parts.count > 1 {
            read = Set(parts[1].components(separatedBy: ",").filter { !$0.isEmpty })
        }
        // Plus what ANY device actually read (daemon union). Read or acted
        // clears the dot; a glimpse doesn't — you saw it go by, not read it.
        for (k, level) in model.digestReads where level == "read" || level == "acted" {
            let kp = k.split(separator: "|", maxSplits: 1).map(String.init)
            if kp.count == 2, kp[0] == stamp { read.insert(kp[1]) }
        }
        return read
    }

    private func markDigestRead(_ session: String, stamp: String) {
        var read = digestReadSet(for: stamp)
        read.insert(session)
        digestReadLedger = stamp + "|" + read.sorted().joined(separator: ",")
    }


    // MARK: data

    private var visible: [HopSession] { visibleFor(filter) }

    private func visibleFor(_ q: String) -> [HopSession] {
        filterSessions(model.sessions, scope: scope, query: q,
                       folderNames: Dictionary(model.folders.map { ($0.id, $0.name) },
                                               uniquingKeysWith: { a, _ in a }))
    }

    /// Attention is counted across the WHOLE fleet, not the filtered view.
    /// Counting only what's on screen meant filtering to one project could
    /// report "nothing waiting on you" while a session in another project was
    /// waiting — the summary quietly agreeing with whatever you'd narrowed to.
    /// Output matches from every session: a search ignores the You / Agents
    /// picker, as the name matches above do.
    private var inScopeMatches: [ContentMatch] { contentMatches }

    /// Parked sessions are left out on purpose: they don't ring the phone (see
    /// `alertable`), so counting them here would promise a bell that never
    /// comes, for a row that isn't in the list either.
    private var wanting: Int {
        model.sessions.filter { $0.attention && !$0.isPort && !$0.parked }.count
    }

    private var parkedCount: Int { model.sessions.filter { !$0.isPort && $0.parked }.count }

    /// "Copy screen" from the wall. The marker file exists because the UI
    /// test CANNOT read the pasteboard back: since iOS 16, pasteboard reads
    /// from a backgrounded process (the test runner) are silently denied, so
    /// the probe verifies the action's content through this side channel and
    /// the pasteboard write stays one uninstrumented line.
    private func copyScreen(_ text: String) {
        UIPasteboard.general.string = text
        #if DEBUG
        if let marker = ProcessInfo.processInfo.environment["HOP_COPY_MARKER"] {
            try? text.write(toFile: marker, atomically: true, encoding: .utf8)
        }
        #endif
    }

    /// (shown, total, wanting, hiddenWanting, parked) — one gathering point
    /// for both renderings of the toolbar summary.
    private var fleetCounts: (Int, Int, Int, Int, Int) {
        // The denominator is what you could BROWSE to, so parking something
        // doesn't leave the list permanently reading "19 of 24" as though a
        // filter were stuck on. Parked sessions get their own count instead —
        // hidden, but never silently.
        let total = model.sessions.filter { !$0.isPort && !$0.parked }.count
        return (visible.count, total, wanting,
                wanting - visible.filter(\.attention).count, parkedCount)
    }

    /// The sentence when it fits, the numbers when it doesn't — the slot
    /// between the two toolbar groups used to ellipsize the sentence exactly
    /// at its informative part. VoiceOver always gets the sentence.
    private var summaryText: some View {
        let (shown, total, wanting, hidden, parked) = fleetCounts
        // COMPACT ONLY (Jian, on device: the sentence overlapped the toolbar
        // buttons — ViewThatFits measures the proposal, not the neighbors'
        // appetite). The numbers can't overlap anything; VoiceOver still
        // hears the sentence.
        return Text(fleetSummaryCompact(shown: shown, total: total, wanting: wanting,
                                        hiddenWanting: hidden, parked: parked))
        .lineLimit(1)
        .accessibilityLabel(fleetSummaryLine(shown: shown, total: total,
                                             wanting: wanting,
                                             hiddenWanting: hidden,
                                             parked: parked))
    }

    /// One unlabelled section normally; project buckets when grouping is on.
    /// Filtering always flattens — you're hunting one thing, not browsing.
    private var sections: [(label: String, rows: [HopSession])] { sectionsFor(filter) }

    private func sectionsFor(_ q: String) -> [(label: String, rows: [HopSession])] {
        let visible = visibleFor(q)
        guard q.isEmpty else { return [(label: "", rows: visible)] }
        switch groupMode {
        case .recent: return [(label: "", rows: visible)]
        case .used: return groupSessionsByUse(visible)
        case .project: return groupSessionsByProject(visible)
        case .folder: return groupSessionsByFolder(visible, folders: model.folders)
        }
    }

    /// Fork (same tool) plus the cross-tool handoffs — "Continue in Codex…"
    /// / "Continue in Claude…" — minus the tool the session is visibly
    /// running. The daemon extracts the conversation to a document the new
    /// agent reads first (context handoff, not a resume; hop2 b81b17a) and
    /// decides what a session REALLY runs; a wrong guess comes back as its
    /// error through actionError. Shared by the row swipe menu and the tile
    /// context menu.
    @ViewBuilder
    private func forkVerbs(_ session: HopSession) -> some View {
        Button {
            Task {
                if let fork = await model.forkSession(session.internalName) {
                    model.requestedSession = fork
                }
            }
        } label: { Label("Fork session", systemImage: "arrow.triangle.branch") }
        // Every agent CLI, always — into the same tool it is a fresh session
        // that reads the condensed trajectory (see AppModel.forkSession's condense).
        ForEach(["claude", "codex", "antigravity"], id: \.self) { target in
            Button {
                Task {
                    if let fork = await model.forkSession(session.internalName, target: target) {
                        model.requestedSession = fork
                    }
                }
            } label: {
                let tool = target == "codex" ? "Codex" : target == "antigravity" ? "Antigravity" : "Claude"
                Label(session.agentApp == target ? "Continue in fresh \(tool)…" : "Continue in \(tool)…",
                      systemImage: "arrow.right.doc.on.clipboard")
            }
        }
        // To and from the agent's desktop app on the Mac, as in the session.
        if session.agentApp == "codex" || session.agentApp == "claude" {
            Button { wallConfirm = .handOff(session.agentApp, session) } label: {
                Label("Hand off to \(session.agentApp == "codex" ? "Codex" : "Claude") app…", systemImage: "macwindow")
            }
        }
        if session.agentApp == "codex" {
            Button { wallConfirm = .take(session) } label: {
                Label("Take back from Codex app…", systemImage: "arrow.uturn.backward.circle")
            }
        }
        let homes = model.homes(for: session)
        if homes.count > 1 {
            Menu {
                ForEach(homes, id: \.dir) { (h: AgentHome) in
                    Button {
                        if h.loggedIn == false { wallConfirm = .account(session, h) }
                        else { run(.account(session, h)) }
                    } label: {
                        if h.dir == session.agentHomeDir { Label(h.described, systemImage: "checkmark") }
                        else { Text(h.described) }
                    }
                }
            } label: {
                Label("Account: \(homes.first { $0.dir == session.agentHomeDir }?.label ?? "default")",
                      systemImage: "person.crop.circle")
            }
        }
    }

    private func run(_ c: WallConfirm) {
        wallConfirm = nil
        switch c {
        case .handOff(let app, let s):
            Task {
                if await model.openInDesktopApp(app, internalName: s.internalName, handOff: true) {
                    wallNotice = "\(s.name) handed to the \(app == "codex" ? "Codex" : "Claude") app"
                }
            }
        case .take(let s):
            wallNotice = "Taking \(s.name) back from the Codex app…"
            Task { wallNotice = await model.takeFromCodexApp(s) }
        case .account(let s, let h):
            wallNotice = "Moving \(s.name) to the \(h.label) account…"
            Task { wallNotice = await model.switchAgentHome(s, to: h) }
        }
    }

    /// "Move to ▸": Jian's folders, Unfiled, New folder…. The daemon owns
    /// the structure; this is the web drag's POST wearing a native menu.
    @ViewBuilder
    private func moveToMenu(_ session: HopSession) -> some View {
        Menu {
            ForEach(model.folders) { f in
                Button {
                    Task { _ = await model.moveSession(session.internalName, toFolder: f.id) }
                } label: {
                    if session.folderId == f.id {
                        Label(f.name, systemImage: "checkmark")
                    } else {
                        Text(f.name)
                    }
                }
            }
            if session.folderId != nil {
                Button {
                    Task { _ = await model.moveSession(session.internalName, toFolder: nil) }
                } label: { Label("Unfiled", systemImage: "tray") }
            }
            Divider()
            Button { newFolderFor = session } label: {
                Label("New folder…", systemImage: "folder.badge.plus")
            }
        } label: {
            Label("Move to", systemImage: "folder")
        }
    }

    // MARK: pieces

    @ViewBuilder
    private func row(for session: HopSession) -> some View {
        NavigationLink(value: session.internalName) {
            SessionRow(session: session, preview: model.previews[session.internalName],
                       screen: model.screens[session.internalName])
        }
        .modifier(ResultID(id: "session \(session.internalName)"))
        .contextMenu {
            Button {
                Task { _ = await model.setAgentAccess(session, allowed: !session.agentPermitted) }
            } label: {
                Label(session.agentPermitted ? "Block agent access" : "Allow agent access",
                      systemImage: session.agentPermitted ? "hand.raised.slash" : "cpu")
            }
            Button {
                Task { _ = await model.setOrigin(session.internalName,
                                                 createdBy: session.createdBy == "agent" ? "user" : "agent") }
            } label: {
                Label(session.createdBy == "agent" ? "Move to You" : "Move to Agents",
                      systemImage: "arrow.left.arrow.right")
            }
            // The peek lets you READ a screen without opening the session;
            // this is the matching WRITE half — share it without entering
            // the terminal. Menu dismissal is the ack.
            if let grab = copyableScreen(model.screens[session.internalName]?.text) {
                Button { copyScreen(grab) } label: {
                    Label("Copy screen", systemImage: "doc.on.doc")
                }
                // Copy's sibling for OTHER apps: straight to Messages/Mail
                // through the system sheet, no paste step.
                ShareLink(item: grab, subject: Text(session.name)) {
                    Label("Share screen…", systemImage: "square.and.arrow.up")
                }
            }
            // A copy to try something in, while the original runs untouched —
            // or the same conversation handed to the other tool.
            forkVerbs(session)
            moveToMenu(session)
            Button { startRename(session) } label: { Label("Rename", systemImage: "pencil") }
            Button { startTagline(session) } label: { Label("Edit tagline", systemImage: "text.quote") }
            Button { checkbackTarget = session } label: {
                Label(session.checkbacks > 0 ? "Check-backs (\(session.checkbacks))…" : "Check back later…", systemImage: "alarm")
            }
            // Park ⇄ Unpark: a parked row (the folded section, or a search
            // hit) used to offer "Park" again, and unparking meant opening it.
            Button {
                Task { _ = await model.setParked(session, parked: !session.parked) }
            } label: {
                Label(session.parked ? "Unpark" : "Park", systemImage: session.parked ? "sun.max" : "moon.zzz")
            }
            // Desktop's "Stop & park (resumable)": frees the process, keeps
            // the conversation — opening it later resumes.
            if session.live {
                Button {
                    Task { _ = await model.archiveSession(session) }
                } label: { Label("Stop & park", systemImage: "stop.circle") }
            }
            Button(role: .destructive) { killTarget = session } label: {
                Label("Kill", systemImage: "xmark.circle")
            }
        } preview: {
            // The same long-press peek the tiles have — the two modes differ
            // in layout, not in capability.
            TilePeek(session: session, screen: model.screens[session.internalName])
        }
        // On the ROW, not inside it: listRowBackground only takes effect on the
        // element the List owns. A wash the width of the row is what makes the
        // one that wants you findable while scrolling past nineteen.
        .listRowBackground(session.attention ? Color.hopAttention.opacity(0.13) : nil)
        // Dense rows: the default insets spent ~14pt per row on air.
        .listRowInsets(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12))
        .onAppear { visibleRows.insert(session.internalName) }
        .onDisappear { visibleRows.remove(session.internalName) }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { killTarget = session } label: {
                Label("Kill", systemImage: "xmark.circle")
            }
            Button { startRename(session) } label: { Label("Rename", systemImage: "pencil") }
                .tint(.hopPurple)
            // Parking is the web switcher's triage verb the app never had:
            // out of the working set, still running, still searchable.
            // Opening it again (via search) unparks it — that half existed.
            Button {
                Task { _ = await model.setParked(session, parked: !session.parked) }
            } label: {
                Label(session.parked ? "Unpark" : "Park", systemImage: session.parked ? "sun.max" : "moon.zzz")
            }
            .tint(session.parked ? .orange : .indigo)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            // Triage without opening anything. Three agents each waiting on a
            // one-word answer used to mean three round trips through a
            // terminal; this is the in-app twin of replying from the lock
            // screen, and shares its send path.
            Button { replyTarget = session; replyText = "" } label: {
                Label("Reply", systemImage: "arrowshape.turn.up.left")
            }
            .tint(.hopAttention)
        }
    }

    /// The handful of sessions worth a preview right now: what's on screen
    /// first, then the rendered order to fill the budget.
    ///
    /// It used to be the first six of the rendered list, full stop. With
    /// nineteen sessions that leaves two-thirds of the fleet showing a name and
    /// no output — and scrolling never changed it, so the rows you were looking
    /// at stayed blank while six off-screen ones stayed fresh. Same cost to the
    /// daemon, pointed where the eyes are.
    private var previewCandidates: [String] {
        let rendered = sections.flatMap(\.rows).filter(\.live).map(\.internalName)
        var onScreen = rendered.filter { visibleRows.contains($0) }
        var off = rendered.filter { !visibleRows.contains($0) }
        // Rotate BOTH segments each poll. The tail sweep alone wasn't
        // enough: LazyVGrid keeps more cells alive than the fetch budget
        // covers, so the "visible" head could exceed the budget by itself —
        // and prefix() then starved the SAME overflow tiles every tick,
        // which is exactly "some sessions just show …" (Jian, on device;
        // also visible in the iteration-161 probe shots, misread then as
        // the sweep not having arrived yet). Round-robin inside each
        // segment keeps visible-first priority while guaranteeing every
        // tile takes a turn.
        if onScreen.count > 1 {
            let shift = previewSweep % onScreen.count
            onScreen = Array(onScreen[shift...]) + Array(onScreen[..<shift])
        }
        if off.count > 1 {
            let shift = previewSweep % off.count
            off = Array(off[shift...]) + Array(off[..<shift])
        }
        // The head must never eat the whole budget: the marker logs showed
        // ~16 "visible" cells consuming every slot, so off-screen names
        // NEVER fetched — the third face of the same starvation bug. Cap
        // the head's share; the tail is guaranteed the rest.
        let headCap = 12
        return Array(onScreen.prefix(headCap)) + off + Array(onScreen.dropFirst(headCap))
    }

    /// One list for the wall (`q` empty) and one for a search's results:
    /// the two are separate Lists (see `wallAndResults`), so neither inherits
    /// the other's scroll place or row heights.
    private func listView(_ q: String) -> some View {
        List {
            // Offline with sessions already loaded looks EXACTLY like a live
            // list — same rows, same relative times quietly going stale. Say
            // so, or the app is lying about how current it is.
            if !network.isOnline {
                Section {
                    Label("Offline — this list may be out of date.", systemImage: "wifi.slash")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // The verdict on something the user just did. It stays until they
            // dismiss it or try again — a poll succeeding says nothing about a
            // rename the daemon refused.
            // A newer hop for the host — notify-only, as on the web: the
            // update runs on the Mac. Dismissed per release.
            if let u = updateInfo, updateDismissed != u.latest {
                Section {
                    HStack(alignment: .firstTextBaseline) {
                        Label("hop \(u.latest) is out (the host runs \(u.current)). Run `\(u.command)` on the Mac.",
                              systemImage: "arrow.down.circle")
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button { UIPasteboard.general.string = u.command } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Copy \(u.command)")
                        Button { updateDismissed = u.latest } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Dismiss")
                    }
                }
            }
            if let note = wallNotice {
                Section {
                    Button { wallNotice = nil } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Label(note, systemImage: "info.circle")
                                .font(.footnote)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Dismiss")
                        }
                    }
                }
            }
            if let err = model.actionError {
                Section {
                    Button { model.actionError = nil } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Label(err, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Dismiss")
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            if let err = model.lastError, network.isOnline {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section {
                // This section held the scope row, then just the summary.
                // Both live in the toolbar now (Jian: "the top part just
                // displays a small text message and still has a lot of blank
                // space") — nothing left here but the wall itself.
                EmptyView()
            }
            // Pinned apps (hop pin on the Mac — the lab wiki): one chip each,
            // ABOVE the briefing, which can run a screen long. One tap to the
            // page, as in hop web's sidebar.
            if !appsFor(q).isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(appsFor(q)) { app in
                                Button { model.openApp = app } label: {
                                    Label(app.label, systemImage: "globe")
                                        .font(.subheadline.weight(.semibold))
                                        .padding(.horizontal, 14).padding(.vertical, 8)
                                        .background(Color.hopPill, in: Capsule())
                                        .foregroundStyle(Color.hopSpark)
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(app.label), pinned app")
                                .accessibilityIdentifier("app \(app.label)")
                                .contextMenu {
                                    Button(role: .destructive) {
                                        Task { _ = await model.unpinApp(app) }
                                    } label: { Label("Unpin", systemImage: "pin.slash") }
                                }
                            }
                        }
                        .padding(.horizontal, 4)
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            // The briefing sits ABOVE the fleet, because it exists to answer
            // "what should I look at" before you start looking. Hidden once
            // dismissed until a newer one is written, and absent entirely
            // until the scheduled job has run at least once.
            if let d = model.digest, d.generatedAt != digestDismissed,
               q.isEmpty {
                Section {
                    DigestCard(digest: d,
                               witness: digestWitness,
                               readSessions: digestReadSet(for: d.generatedAt),
                               earlier: model.digestArchive,
                               onReply: { session, text in
                                   let room = resolveSessionName(session, in: model.sessions) ?? session
                                   let ok = await QuickReply.send(text, to: room, model: model)
                                   model.actionError = ok ? nil : "Couldn't send to \(model.sessions.first { $0.internalName == room }?.name ?? session)"
                                   return ok
                               },
                               readSetFor: { digestReadSet(for: $0) },
                               nameFor: { internalName in
                        model.sessions.first(where: { $0.internalName == internalName })?.name
                            ?? internalName
                    }) { name in
                        markDigestRead(name, stamp: d.generatedAt)
                        path = [resolveSessionName(name, in: model.sessions) ?? name]
                    } onDismiss: {
                        withAnimation(.easeOut(duration: 0.2)) {
                            digestDismissed = d.generatedAt
                        }
                    }
                    // Row styling and swipes live INSIDE DigestCard now: one
                    // row per story (swipe a story to clear or open it), and
                    // the header row's swipe archives the whole briefing.
                }
            }
            // mybot's pulse sits under the briefing: the briefing is what the
            // fleet needs from you, the pulse is ideas and loose ends.
            if let feed = model.mybotPulse, let first = feed.pulses.first, q.isEmpty {
                Section {
                    MybotPulseCard(pulse: first) { showingPulse = true }
                        .listRowInsets(EdgeInsets(top: 2, leading: 10, bottom: 6, trailing: 10))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            if showTiles {
                // The wall honours project grouping the same way the list
                // does — `sectionsFor(q)` is one unlabelled bucket when grouping is
                // off, so the ungrouped render is unchanged.
                ForEach(keyed(sectionsFor(q), q), id: \.key) { tileSection in
                Section {
                    // Adaptive, not a fixed pair: two columns on a portrait
                    // phone, four in landscape or on an iPad — the wall uses
                    // whatever width it's given.
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 168, maximum: 280),
                                                 spacing: 8)],
                              spacing: 8) {
                        ForEach(tileSection.rows) { session in
                            Button { path.append(session.internalName) } label: {
                                SessionTile(session: session,
                                            screen: model.screens[session.internalName])
                            }
                            .buttonStyle(.plain)
                            .modifier(ResultID(id: "session \(session.internalName)"))
                            .tipIf(session.internalName == tileSection.rows.first?.internalName,
                                   PeekTip())
                            .contextMenu {
                                Button {
                                    Task { _ = await model.setAgentAccess(session, allowed: !session.agentPermitted) }
                                } label: {
                                    Label(session.agentPermitted ? "Block agent access" : "Allow agent access",
                                          systemImage: session.agentPermitted ? "hand.raised.slash" : "cpu")
                                }
                                Button {
                                    Task { _ = await model.setOrigin(session.internalName,
                                                                     createdBy: session.createdBy == "agent" ? "user" : "agent") }
                                } label: {
                                    Label(session.createdBy == "agent" ? "Move to You" : "Move to Agents",
                                          systemImage: "arrow.left.arrow.right")
                                }
                                Button { replyTarget = session; replyText = "" } label: {
                                    Label("Reply", systemImage: "arrowshape.turn.up.left")
                                }
                                if let grab = copyableScreen(model.screens[session.internalName]?.text) {
                                    Button { copyScreen(grab) } label: {
                                        Label("Copy screen", systemImage: "doc.on.doc")
                                    }
                                    ShareLink(item: grab, subject: Text(session.name)) {
                                        Label("Share screen…", systemImage: "square.and.arrow.up")
                                    }
                                }
                                forkVerbs(session)
                                moveToMenu(session)
                                Button { startRename(session) } label: { Label("Rename", systemImage: "pencil") }
                                Button { startTagline(session) } label: { Label("Edit tagline", systemImage: "text.quote") }
                                Button { checkbackTarget = session } label: {
                                    Label(session.checkbacks > 0 ? "Check-backs (\(session.checkbacks))…" : "Check back later…", systemImage: "alarm")
                                }
                                Button {
                                    Task { _ = await model.setParked(session, parked: true) }
                                } label: {
                                    Label("Park", systemImage: "moon.zzz")
                                }
                                if session.live {
                                    Button {
                                        Task { _ = await model.archiveSession(session) }
                                    } label: { Label("Stop & park", systemImage: "stop.circle") }
                                }
                                Button(role: .destructive) { killTarget = session } label: {
                                    Label("Kill", systemImage: "xmark.circle")
                                }
                            } preview: {
                                // The long-press peek: the whole screen at
                                // reading size — a native "glance without
                                // opening" the web wall has no equivalent of.
                                TilePeek(session: session,
                                         screen: model.screens[session.internalName])
                            }
                            .onAppear { visibleRows.insert(session.internalName) }
                            .onDisappear { visibleRows.remove(session.internalName) }
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 8))
                } header: {
                    if !tileSection.label.isEmpty { Text(tileSection.label) }
                }
                }
            } else {
            ForEach(keyed(sectionsFor(q), q), id: \.key) { section in
                Section {
                    ForEach(section.rows) { row(for: $0) }
                } header: {
                    if !section.label.isEmpty { Text(section.label) }
                }
            }
            }
            // Desktop parity: the web wall's collapsible "parked · N" at the
            // bottom. Parked sessions used to be reachable on the phone ONLY
            // by searching for a name you had to remember (Jian: "can iOS
            // support archived/hidden sessions too?"). Browse-only — a search
            // already lists them inline. Opening one unparks it (the existing
            // rule); swipe to Unpark without opening.
            if q.isEmpty && !parkedInScope.isEmpty {
                Section {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) { parkedOpen.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: parkedOpen ? "chevron.down" : "chevron.right")
                                .font(.caption.weight(.semibold))
                            Text("Parked · \(parkedInScope.count)")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("parked section")
                    if parkedOpen {
                        ForEach(parkedInScope) { parkedRow($0) }
                    }
                }
            }
            if !(q.isEmpty ? [] : inScopeMatches).isEmpty {
                Section {
                    ForEach((q.isEmpty ? [] : inScopeMatches)) { match in
                        NavigationLink(value: match.internalName) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(match.name)
                                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                                Text(highlightMatches(in: match.snippet, query: q))
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .modifier(ResultID(id: "match \(match.internalName)"))
                    }
                } header: {
                    Text("Found in output")
                }
            }
            if visibleFor(q).isEmpty && (q.isEmpty || contentMatches.isEmpty) {
                Section {
                    EmptyStateView(
                        filtering: !q.isEmpty,
                        filter: q,
                        unreachable: model.sessions.isEmpty && model.lastError != nil,
                        offline: !network.isOnline,
                        server: model.normalizedServerURL,
                        scope: scope,
                        retry: { Task { await model.refreshSessions() } },
                        create: { newName = ""; creating = true }
                    )
                }
            }
        }
        .listStyle(.insetGrouped)
        // Inset-grouped defaults spend ~140pt before the first control and
        // ~20pt on each side — a fifth of the screen and two tile columns'
        // worth of gutter saying nothing. Sessions above the fold, wall to
        // the glass.
        .contentMargins(.top, 0, for: .scrollContent)
        .contentMargins(.horizontal, 6, for: .scrollContent)
        .listSectionSpacing(14)
        // Short rows (briefing lines, the Parked header) size to their
        // content; the default 44pt minimum padded them into blank bands.
        .environment(\.defaultMinListRowHeight, 10)
    }

    /// Pinned apps, narrowed by the search box like the sessions are.
    private func appsFor(_ query: String) -> [PinnedApp] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return model.apps.filter { q.isEmpty || $0.label.lowercased().contains(q) }
    }

    /// Sections keyed by the query too, so each search's rows are NEW rows:
    /// a kept row kept its self-sized height from the wall (a whole wall's
    /// worth of tiles in one row) and the few results sat under a blank.
    private func keyed(_ sections: [(label: String, rows: [HopSession])], _ q: String)
        -> [(key: String, label: String, rows: [HopSession])] {
        sections.map { (key: q + "\u{1F}" + $0.label, label: $0.label, rows: $0.rows) }
    }

    /// The wall and a search's results are two Lists. The wall stays as it
    /// was underneath (hidden), so clearing the search returns to the same
    /// place; the results list is made fresh when a search starts, at the
    /// top, so it never inherits the wall's scroll place (Jian, Dec 30:
    /// "search often show large blank space before any result"). The
    /// search field sits outside both, so typing and the keyboard go on.
    private var wallAndResults: some View {
        ZStack {
            listView("")
                .opacity(filter.isEmpty ? 1 : 0)
                .allowsHitTesting(filter.isEmpty)
                .accessibilityHidden(!filter.isEmpty)
                .environment(\.wallHiddenUnderResults, !filter.isEmpty)
            if !filter.isEmpty {
                listView(filter)
            }
        }
    }

    /// Parked sessions in the current You / Agents / All scope — the same
    /// scoping the wall above uses, so the section never shows what the
    /// picker is hiding.
    private var parkedInScope: [HopSession] {
        model.sessions
            .filter { !$0.isPort && $0.parked && matchesScope($0.createdBy, scope) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func parkedRow(_ session: HopSession) -> some View {
        NavigationLink(value: session.internalName) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.name)
                        .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                        .lineLimit(1)
                    if !session.tagline.isEmpty {
                        Text(session.tagline)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                // Same two words as the desktop chip: still running, or
                // stopped-but-resumable (archived).
                Text(session.live ? "PARKED" : "STOPPED")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.18), in: Capsule())
                    .foregroundStyle(.secondary)
            }
            .opacity(0.8)
        }
        .listRowInsets(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12))
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                Task { _ = await model.setParked(session, parked: false) }
            } label: {
                Label("Unpark", systemImage: "sun.max")
            }
            .tint(.hopPurple)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { killTarget = session } label: {
                Label("Kill", systemImage: "xmark.circle")
            }
        }
        .contextMenu {
            Button {
                Task { _ = await model.setParked(session, parked: false) }
            } label: { Label("Unpark", systemImage: "sun.max") }
            Button { startRename(session) } label: { Label("Rename", systemImage: "pencil") }
            Button(role: .destructive) { killTarget = session } label: {
                Label("Kill", systemImage: "xmark.circle")
            }
        }
    }

    private var searchRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search sessions by name", text: $filter)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !filter.isEmpty {
                Button { filter = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(Color.hopRaised, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.hopLine(0.08), lineWidth: 0.5))
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .background(.bar)   // opaque: the list scrolls under it
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // The mark was decoration; its place holds every login's usage now,
        // as the Mac's menu-bar mark (a tap opens Usage). hop's mark stays
        // until the first reading comes back.
        ToolbarItem(placement: .topBarLeading) {
            if usageMarks.isEmpty {
                HopMark(size: 18)
            } else {
                Button { showUsage = true } label: { UsageGlance(marks: usageMarks) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("usage glance")
            }
        }
        // The summary IS the title: "hop" said nothing while a whole row
        // below said the useful thing over blank space. Not a button: catch
        // up (open the next session with news) went — with this many
        // sessions, in an order you cannot steer, it was no help (Jian).
        ToolbarItem(placement: .principal) {
            summaryText
                .font(.caption.monospacedDigit())
                .foregroundStyle(wanting > 0 ? Color.hopAttention : Color.secondary)
        }
        // Scope as a dropdown, not a row: You/Agents/All spent a full row of
        // the screen on a choice made once in a while. A Picker inside a Menu
        // gets the system checkmark treatment for free.
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Picker("Scope", selection: $scope) {
                    ForEach(SessionScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(scope.rawValue).font(.footnote.weight(.semibold))
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                }
                .foregroundStyle(Color.hopGlow)
            }
            .accessibilityLabel("Scope: \(scope.rawValue)")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Toggle(isOn: Binding(get: { notifier.enabled },
                                     set: { on in Task { await notifier.setEnabled(on) } })) {
                    Label("Bell notifications", systemImage: "bell.badge")
                }
                Picker("Arrange", selection: Binding(get: { groupMode },
                                                     set: { setGroupMode($0) })) {
                    ForEach(GroupMode.allCases, id: \.self) { m in
                        Label(m.label, systemImage: m.icon).tag(m)
                    }
                }
                Toggle(isOn: $switcherTiles) {
                    Label("Tile view", systemImage: "square.grid.2x2")
                }
                // Dismissing a briefing used to be one-way — there was no
                // route back to it, which is a bad trade for a card that
                // holds the one thing you most needed to know. Shown
                // whenever a briefing exists, so it is also how you find one
                // written while the app was closed.
                if let d = model.digest {
                    let unread = d.items.count - digestReadSet(for: d.generatedAt)
                        .intersection(d.items.map(\.session)).count
                    Button {
                        digestDismissed = ""
                        Task { await model.refreshDigest() }
                    } label: {
                        Label(unread > 0 ? "Show briefing · \(unread) unread"
                                         : "Show briefing",
                              systemImage: "sparkles")
                    }
                }
                // The virtual folder: everything hop view has published,
                // fleet-wide, grouped by session.
                Button { showArtifacts = true } label: {
                    Label("Views", systemImage: "tray.full")
                }
                // Every check-back hop will type, across the fleet.
                Button { showAllCheckbacks = true } label: {
                    Label("Calendar", systemImage: "calendar")
                }
                if desktopReady {
                    Button { showDesktop = true } label: {
                        Label("Desktop", systemImage: "desktopcomputer")
                    }
                }
                // The Codex desktop app's threads on the Mac, continued here.
                Button { showCodexApp = true } label: {
                    Label("Codex app threads", systemImage: "macwindow")
                }
                // Claude Code, Codex and Antigravity logins on the host:
                // who each is, how full, and signing one in from the phone.
                Button { showUsage = true } label: {
                    Label("Usage", systemImage: "chart.pie")
                }
                Button { showAgentAccounts = true } label: {
                    Label("Agent accounts", systemImage: "person.2.badge.key")
                }
                Picker(selection: $appearanceRaw) {
                    ForEach(AppAppearance.allCases) { a in
                        Label(a.title, systemImage: a.icon).tag(a.rawValue)
                    }
                } label: {
                    Label("Appearance", systemImage: "circle.lefthalf.filled")
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("appearance")
                Divider()
                Button { showAccount = true } label: {
                    Label("Server & account", systemImage: "person.crop.circle")
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .accessibilityLabel("Settings")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { showArtifacts = true } label: { Image(systemName: "tray.full") }
                .accessibilityLabel("Views")
                .accessibilityIdentifier("views")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { newName = ""; creating = true } label: { Image(systemName: "plus") }
                .accessibilityLabel("New session")
        }
    }

    // MARK: body

    /// The Slack-style drawer, reachable from the wall too (Jian: "we
    /// should be able to swipe in the session view too"). A left-edge swipe
    /// opens it while the list is showing; inside a terminal, TerminalScreen
    /// owns the edge and its own drawer.
    @State private var wallDrawerOpen = false

    var body: some View {
        stack
            // A pinned app (hop pin — the lab wiki) opens here, over the
            // wall or over a terminal alike: the drawer can pick one from
            // either place.
            .fullScreenCover(item: $model.openApp, onDismiss: {
                if !path.isEmpty {
                    NotificationCenter.default.post(name: .hopRefocusTerminal, object: nil)
                }
            }) { app in
                ArtifactSheet(viewing: ArtifactViewing(items: [app.item], index: 0,
                                                       serverURL: model.normalizedServerURL))
            }
            #if DEBUG
            .onChange(of: path) { old, new in HopSceneDelegate.mark("path \(old) -> \(new)") }
            .onChange(of: model.requestedSession) { _, w in HopSceneDelegate.mark("requestedSession \(w ?? "nil")") }
            .onChange(of: notifier.pendingOpen) { _, w in HopSceneDelegate.mark("pendingOpen \(w ?? "nil")") }
            #endif
            .background(EdgeSwipeCatcher(enabled: path.isEmpty && !wallDrawerOpen) {
                NotificationCenter.default.post(name: .hopOpenWallDrawer, object: nil)
            })
            .onReceive(NotificationCenter.default.publisher(for: .hopOpenWallDrawer)) { _ in
                guard path.isEmpty, !wallDrawerOpen else { return }
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { wallDrawerOpen = true }
            }
            .overlay {
                if wallDrawerOpen && path.isEmpty {
                    SessionDrawer(currentInternal: "",
                                  onPick: { name in
                                      wallDrawerOpen = false
                                      model.requestedSession = name
                                  },
                                  onAllSessions: { withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { wallDrawerOpen = false } },
                                  onPickApp: { app in
                                      wallDrawerOpen = false
                                      model.openApp = app
                                  },
                                  onClose: { withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { wallDrawerOpen = false } })
                        .environmentObject(model)
                        .transition(.move(edge: .leading))
                }
            }
    }

    private var stack: some View {
        NavigationStack(path: $path) {
            wallAndResults
                // ALWAYS visible, not pull-to-reveal: with an inline title the
                // default search bar hides until you drag the list down, so the
                // one thing you open hop to do — find a session by name, the
                // way `hop` on the desktop drops you straight into a search —
                // was invisible on arrival (Jian: "i dont find where i can
                // search the session name"). Pin it under the title.
                // Our own row, not `.searchable(.navigationBarDrawer(.always))`:
                // the system search bar animated on every navigation and
                // list refresh — "bounces to the left, comes back, bounces
                // left again" (Jian) — for a field that has never needed to
                // move. A plain field pinned under the bar cannot animate.
                .safeAreaInset(edge: .top, spacing: 0) { searchRow }
                .scrollDismissesKeyboard(.immediately)
                .navigationTitle("hop")
                // Inline, not large: the large title spent ~50pt of the first
                // screen writing the app's own name. This is a terminal app —
                // Jian's rule is that the real estate belongs to the sessions.
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .navigationDestination(for: String.self) { name in
                    // Fall back to the last known value: a session that ends
                    // while you're reading it must not blank the screen.
                    if let session = model.sessions.first(where: { $0.internalName == name })
                        ?? model.lastKnown[name] {
                        TerminalHostView(session: session)
                            // IDENTITY BY SESSION. A swipe-switch replaces
                            // path ["room"] with ["lightscope"] — the SAME
                            // shape, one String — so NavigationStack REUSED
                            // this view: the Coordinator's `room` is a let
                            // captured at creation, its socket stayed on the
                            // old PTY, and only the live title followed the
                            // new session (Jian: "the title changes to the
                            // other session name but the terminal content
                            // didn't switch"). Keyed by session, a switch
                            // tears the old terminal down and connects a
                            // fresh one — the same lifecycle a push gets.
                            .id(session.internalName)
                            // BOTH layers, deliberately: .toolbar(.hidden)
                            // inside the terminal screen leaks on some entry
                            // paths (deep links, post-sheet returns — a known
                            // SwiftUI failure), and a leaked system bar was
                            // "sometimes a standalone back button, sometimes
                            // both" — three visual languages for one screen.
                            // Hiding at the destination too makes the pill's
                            // menu the ONE chrome, every path.
                            .navigationBarBackButtonHidden(true)
                            .toolbar(.hidden, for: .navigationBar)
                            .task { await model.unpark(session) }
                            // Handoff: the open session follows you to the
                            // desk. SwiftUI invalidates the activity when
                            // this view goes away, so leaving the session
                            // clears the Mac's Dock icon by itself.
                            .userActivity("io.zhoulab.hop.session.handoff") { activity in
                                activity.isEligibleForHandoff = true
                                activity.isEligibleForSearch = false
                                activity.title = session.name
                                activity.webpageURL = handoffURL(
                                    server: model.normalizedServerURL,
                                    internalName: session.internalName)
                                #if DEBUG
                                if let marker = ProcessInfo.processInfo
                                    .environment["HOP_HANDOFF_MARKER"] {
                                    try? (activity.webpageURL?.absoluteString ?? "nil")
                                        .write(toFile: marker, atomically: true,
                                               encoding: .utf8)
                                }
                                #endif
                            }
                    } else {
                        ContentUnavailableView("Session not found", systemImage: "questionmark.folder")
                    }
                }
                // A physical tick when the scope changes — the dropdown is in
                // the toolbar now, and the haptic closes the loop the moment
                // the wall re-filters. And on every navigation change: opening
                // a session, leaving one, and above all the pill-swipe switch,
                // whose whole feedback would otherwise be a repainted screen.
                .sensoryFeedback(.selection, trigger: scope)
                .sensoryFeedback(.selection, trigger: path)
                .refreshable { await model.refreshSessions() }
                .alert("Lock hop with \(BioLock.biometryName)?", isPresented: $offerBioLock) {
                    Button("Turn on") { BioLock.shared.enabled = true }
                    Button("Not now", role: .cancel) {}
                } message: {
                    Text("These are real terminals on your machine — anyone holding the phone can type into them. hop will ask on launch and whenever it leaves the screen.")
                }
                .alert("Get told when a session wants you?", isPresented: $offerNotifications) {
                    Button("Turn on") { Task { await notifier.setEnabled(true) } }
                    Button("Not now", role: .cancel) {}
                } message: {
                    Text("A bell from an agent raises a notification, a badge, and a haptic — the reason to have this on a phone rather than a tab.")
                }
                // Every session's Views: hop web's own Views page (unread,
                // replies under a view, buttons that message a session) —
                // the command center, the same one the Mac has.
                .fullScreenCover(isPresented: $showArtifacts) {
                    ViewsSheet { name in model.requestedSession = name }
                        .environmentObject(model)
                }
                .sheet(isPresented: $showAllCheckbacks) {
                    AllCheckbacksSheet().environmentObject(model)
                }
                .sheet(isPresented: $showCodexApp) {
                    CodexAppSheet { name in model.requestedSession = name }
                        .environmentObject(model)
                }
                .sheet(isPresented: $showQueueDev) {
                    if let q = model.sessions.first(where: { !$0.queued.isEmpty }) {
                        VStack(alignment: .trailing) {
                            Text(q.name).font(.caption.monospaced())
                            QueueCard(items: q.queued, agent: q.agentApp.capitalized, collapsed: $queueDevCollapsed,
                                      act: { op, _, _ in "dev: \(op) not sent" }, notice: { _ in })
                            Spacer()
                        }.padding()
                    } else { Text("Nothing queued") }
                }
                .sheet(isPresented: $showUsage) {
                    UsageView(store: usageStore,
                              openAccounts: {
                                  showUsage = false
                                  Task { try? await Task.sleep(for: .milliseconds(400)); showAgentAccounts = true }
                              },
                              openSession: { room in
                                  showUsage = false
                                  model.requestedSession = room
                              })
                }
                .sheet(isPresented: $showAgentAccounts) {
                    AgentAccountsView(base: model.baseURL, token: model.accessToken)
                        .environmentObject(model)
                }
                .sheet(isPresented: $showAccount) {
                    // .medium clipped the last row once diagnostics arrived;
                    // sized to the content instead of a fixed half-sheet.
                    AccountView().presentationDetents([.fraction(0.75), .large])
                }
                // A sheet, not an alert: answering blind is how you send "y"
                // to something that asked which of three options you wanted.
                // The sheet shows the last meaningful rows in colour — the
                // question itself — above the composer.
                .sheet(item: $checkbackTarget) { target in
                    CheckbacksSheet(session: target).environmentObject(model)
                }
                .sheet(item: $replyTarget) { target in
                    ReplySheet(session: target,
                               screen: model.screens[target.internalName],
                               fallback: model.previews[target.internalName] ?? "") { text in
                        Task {
                            let ok = await QuickReply.send(text, to: target.internalName,
                                                           model: model)
                            // Say when it didn't land — a reply that silently
                            // vanished is worse than no reply button. And
                            // confirm when it did: sending into a list with no
                            // visible result is the same uncertainty in the
                            // other direction, so use the haptic iOS reserves
                            // for exactly this.
                            model.actionError = ok ? nil : "Couldn't send to \(target.name)"
                            UINotificationFeedbackGenerator()
                                .notificationOccurred(ok ? .success : .error)
                            if ok { model.markSeen(target) }
                        }
                    }
                }
                .modifier(SessionDialogs(
                    creating: $creating, newName: $newName,
                    renaming: $renaming, renameText: $renameText,
                    taglineTarget: $taglineTarget, taglineText: $taglineText,
                    killTarget: $killTarget, path: $path
                ))
                .confirmationDialog(wallConfirm?.title ?? "", isPresented: Binding(get: { wallConfirm != nil },
                                                                                  set: { if !$0 { wallConfirm = nil } }),
                                    titleVisibility: .visible, presenting: wallConfirm) { c in
                    Button(c.action) { run(c) }
                    Button("Cancel", role: .cancel) {}
                } message: { c in
                    Text(c.message)
                }
                .alert("New folder",
                       isPresented: Binding(get: { newFolderFor != nil },
                                            set: { if !$0 { newFolderFor = nil } })) {
                    TextField("Folder name", text: $newFolderName)
                        .textInputAutocapitalization(.never)
                    Button("Cancel", role: .cancel) { newFolderFor = nil }
                    Button("Create & move") {
                        let session = newFolderFor
                        let name = newFolderName.trimmingCharacters(in: .whitespaces)
                        newFolderFor = nil
                        newFolderName = ""
                        guard let session, !name.isEmpty else { return }
                        Task {
                            // Create, find the fresh id in the refreshed list,
                            // file the session into it — one gesture's worth.
                            guard await model.createFolder(named: name),
                                  let made = model.folders.first(where: { $0.name == name })
                            else { return }
                            _ = await model.moveSession(session.internalName,
                                                        toFolder: made.id)
                        }
                    }
                }
                // resolveSessionName: outside doors (Handoff, Shortcuts,
                // Spotlight, hop://) can carry a display name or a case
                // variant the daemon would accept (hop2 e4bdd86) but an
                // exact lookup would dead-end at "Session not found". The
                // raw fallback keeps truly-unknown names landing on that
                // screen instead of silently doing nothing.
                .onChange(of: model.requestedSession) { _, want in
                    guard let want else { return }
                    path = [resolveSessionName(want, in: model.sessions) ?? want]
                    model.requestedSession = nil     // replaces the pushed terminal
                }
                .onChange(of: notifier.pendingOpen) { _, want in
                    guard let want else { return }   // tapped a bell notification
                    path = [resolveSessionName(want, in: model.sessions) ?? want]
                    notifier.pendingOpen = nil
                }
                // The route changed, so the request in flight is already lost.
                // The loop below would wait out a whole interval before trying
                // again — up to 30 seconds in Low Data Mode, showing a list
                // from the network you just left, including whether anything
                // is waiting on you.
                .onChange(of: network.pathGeneration) {
                    Task { await model.refreshSessions(silent: true) }
                }
                .task(id: scenePhase) {
                    digestWitness.active = scenePhase == .active
                    digestWitness.send = { reads in await model.reportDigestReads(reads) }
                    if scenePhase != .active { digestWitness.flush() }
                    await pollSessions()
                }
                .task(id: "\(scenePhase)-\(path.isEmpty)") { await pollPreviews() }
                // The browse boundary: whenever the list is showing (launch, or
                // back from a terminal), take a fresh recency snapshot for the
                // swipe ring. Between these — while you swipe terminal→terminal —
                // the order stays frozen, so neighbours never move under you.
                .onChange(of: path.isEmpty, initial: true) { _, onList in
                    if onList { model.reconcileSwipeOrder(fullResort: true) }
                }
                // The swipe ring stays inside the browsing scope: push it to
                // the model and re-freeze so a swipe from a terminal never
                // crosses into a scope the list is hiding (Jian).
                .onChange(of: scope, initial: true) { _, s in
                    model.swipeScope = s
                    model.reconcileSwipeOrder(fullResort: true)
                }
                .task { await openPendingSession() }
                // The usage pies: the last reading each minute (cheap — the
                // host reads the agents itself; a fresh read is a pull-down
                // in Usage).
                .task {
                    while !Task.isCancelled {
                        usageStore.configure(base: model.baseURL, token: model.accessToken)
                        await usageStore.load()
                        usageNow = Date().timeIntervalSince1970 * 1000
                        try? await Task.sleep(for: .seconds(60))
                    }
                }
                .task {
                    await model.loadAgentHomes()
                    desktopReady = await model.desktopAvailable()
                    updateInfo = await model.fetchUpdateInfo()
                }
                .fullScreenCover(isPresented: $showDesktop) { DesktopSheet() }
                .task {
                    // Once the list is up, not at launch: asking before there's
                    // anything on screen is asking about nothing. Waits for
                    // real sessions so the offer lands in context.
                    let wantNotifications = !askedAboutNotifications && !notifier.enabled
                    let wantBioLock = !askedAboutBioLock && !BioLock.shared.enabled
                        && BioLock.available
                    guard wantNotifications || wantBioLock else { return }
                    for _ in 0..<20 where model.sessions.isEmpty {
                        try? await Task.sleep(for: .milliseconds(400))
                    }
                    guard !model.sessions.isEmpty else { return }
                    // ONE ask per launch — two alerts cannot stack, and the
                    // second would be dismissed unread by the first's tap.
                    if wantNotifications {
                        askedAboutNotifications = true
                        offerNotifications = true
                        return
                    }
                    askedAboutBioLock = true
                    offerBioLock = true
                }
                .task(id: filter) { await searchContent() }
                // Cheap and idempotent: a static file behind the cookie we
                // already send. Re-read on every foreground so a briefing
                // written while the phone slept is there when it wakes.
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    await model.refreshDigest()
                    await model.refreshMybotPulse()
                }
                .sheet(isPresented: $showingPulse) {
                    if let feed = model.mybotPulse {
                        MybotPulsePage(feed: feed, existing: Set(model.sessions.map(\.name))) { action in
                            guard let room = await model.startPulseFollowUp(action) else { return false }
                            showingPulse = false
                            try? await Task.sleep(for: .milliseconds(350))
                            path = [room]
                            return true
                        }
                    }
                }
        }
    }

    // MARK: actions

    /// Content search costs a server-side scan of every session, so it waits
    /// for typing to stop rather than firing per keystroke.
    private func searchContent() async {
        let query = filter
        guard query.trimmingCharacters(in: .whitespaces).count >= 2 else {
            contentMatches = []
            return
        }
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }
        let found = await model.searchContent(query)
        guard !Task.isCancelled else { return }
        contentMatches = found
    }

    private func startRename(_ session: HopSession) {
        renameText = session.name
        renaming = session
    }

    private func startTagline(_ session: HopSession) {
        taglineText = session.tagline
        taglineTarget = session
    }

    private func pollSessions() async {
        guard scenePhase == .active else { return }
        while !Task.isCancelled {
            // Offline: don't wake the radio to fail. NWPathMonitor flips this
            // back the moment there's a path, and the loop resumes.
            if network.isOnline {
                await model.refreshSessions(silent: true)
            }
            // Deliberately NOT slowed while a terminal is open. That was tried
            // on the theory it saved ~3 MB/hour on cellular, but the server
            // gzips: the list is 9.9 KB raw and 1.7 KB on the wire, which
            // URLSession requests by default. Real cost is well under a
            // megabyte an hour, and tripling the interval would have delayed
            // "another agent needs you" — the one thing this poll is for — to
            // buy nothing.
            try? await Task.sleep(for: .seconds(network.isOnline ? network.sessionPollInterval : 4))
        }
    }

    /// Previews cost the daemon a render each: only while the list is
    /// FRONTMOST (a pushed terminal keeps this view alive), only the top few.
    private func pollPreviews() async {
        guard scenePhase == .active, path.isEmpty else { return }
        while !Task.isCancelled {
            // nil = Low Data Mode: skip previews entirely. They're a nicety,
            // and the only part of the list that costs a render per session.
            // Idle rather than return, so switching Low Data Mode back off
            // resumes them instead of waiting for the app to be backgrounded.
            guard let every = network.previewPollInterval else {
                try? await Task.sleep(for: .seconds(20))
                continue
            }
            // Follow the order the list actually RENDERS, not the raw
            // attention order: with grouping on they differ, and fetching the
            // top 6 of the wrong order leaves visible rows preview-less while
            // off-screen ones stay fresh.
            await model.refreshPreviews(for: previewCandidates)
            previewSweep &+= 2
            try? await Task.sleep(for: .seconds(every))
        }
    }

    /// Consume a navigation request that arrived BEFORE this view existed. A
    /// cold-launch quick action sets it during scene connect, and a notification
    /// tapped while the app isn't running sets it as the delegate comes up — in
    /// both cases `onChange` never fires, because the value was already there.
    /// That silently broke the two headline entry points: tap a bell
    /// notification or long-press the icon with the app closed, and nothing
    /// happened at all.
    ///
    /// Waits for the list to know the session, so the destination isn't pushed
    /// against a list that simply hasn't loaded yet.
    private static var devOpenUsed = false

    private func openPendingSession() async {
        // The dev hook opens ONCE per launch: re-firing every time the list
        // reappeared bounced a test (or a dev) straight back into that
        // session after "All sessions" / Back.
        var devOpen: String? = nil
        if !Self.devOpenUsed, let d = ProcessInfo.processInfo.environment["HOP_DEV_OPEN"] {
            devOpen = d
            Self.devOpenUsed = true
        }
        guard let want = model.requestedSession ?? notifier.pendingOpen ?? devOpen else { return }
        var target: String?
        for _ in 0..<40 {
            // Same folding contract as the warm doors (hop2 e4bdd86) — but
            // against a LIVE list only. The launch cache is hearsay: a name
            // deleted and re-created since (the daemon mints a fresh internal
            // id each time) resolved here to the STALE id, attached to it,
            // and the reconnect verify then rightly found it gone — "Session
            // ended while the app was away" on a session that was very much
            // alive (caught by the select-copy UITest's scratch session).
            if model.liveListSeen, let hit = resolveSessionName(want, in: model.sessions) {
                target = hit
                break
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        model.requestedSession = nil
        notifier.pendingOpen = nil
        if let target { path = [target] }   // gone: drop it, don't push a dead route
    }
}

/// The create/rename/kill prompts, lifted out of the main body so the
/// type-checker only ever sees a handful of modifiers at a time.
private struct SessionDialogs: ViewModifier {
    @EnvironmentObject var model: AppModel
    @Binding var creating: Bool
    @Binding var newName: String
    @Binding var renaming: HopSession?
    @Binding var renameText: String
    @Binding var taglineTarget: HopSession?
    @Binding var taglineText: String
    @Binding var killTarget: HopSession?
    @Binding var path: [String]

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $creating) {
                NewSessionSheet(name: $newName) { r in
                    Task {
                        if await model.createSession(name: r.name, cwd: r.cwd, startup: r.startup, agentHome: r.agentHome) {
                            path = [r.name]
                        }
                    }
                }
            }
            .alert("Rename session",
                   isPresented: Binding(get: { renaming != nil },
                                        set: { if !$0 { renaming = nil } })) {
                TextField("name", text: $renameText).textInputAutocapitalization(.never)
                Button("Cancel", role: .cancel) { renaming = nil }
                Button("Rename") {
                    if let s = renaming { Task { _ = await model.renameSession(s, to: renameText) } }
                    renaming = nil
                }
            }
            .alert("Edit tagline",
                   isPresented: Binding(get: { taglineTarget != nil },
                                        set: { if !$0 { taglineTarget = nil } })) {
                TextField("What is this session for?", text: $taglineText)
                Button("Cancel", role: .cancel) { taglineTarget = nil }
                Button("Save") {
                    if let s = taglineTarget {
                        let text = taglineText.trimmingCharacters(in: .whitespaces)
                        Task {
                            let ok = await model.setTagline(s, to: text)
                            model.actionError = ok ? nil : "Couldn't set tagline on \(s.name)"
                        }
                    }
                    taglineTarget = nil
                }
            } message: {
                Text("Shown under the name, in tiles and on the widget — what this session is for. Empty clears it.")
            }
            .alert("Kill session?",
                   isPresented: Binding(get: { killTarget != nil },
                                        set: { if !$0 { killTarget = nil } })) {
                Button("Cancel", role: .cancel) { killTarget = nil }
                Button("Kill", role: .destructive) {
                    if let s = killTarget { Task { _ = await model.killSession(s) } }
                    killTarget = nil
                }
            } message: {
                Text("\(killTarget?.name ?? "") and its running process end for everyone.")
            }
    }
}

/// A wall verb that asks first — the ones that quit an app on the Mac or
/// move a conversation somewhere else.
enum WallConfirm {
    case handOff(String, HopSession), take(HopSession), account(HopSession, AgentHome)
    var title: String {
        switch self {
        case .handOff(let app, let s): return "Hand \(s.name) to the \(app == "codex" ? "Codex" : "Claude") app?"
        case .take(let s): return "Take \(s.name) back from the Codex app?"
        case .account(_, let h): return "The \(h.label) account is logged out"
        }
    }
    var action: String {
        switch self {
        case .handOff(let app, _): return "Stop here & open in \(app == "codex" ? "Codex" : "Claude") app"
        case .take: return "Quit Codex app & resume here"
        case .account: return "Switch anyway"
        }
    }
    var message: String {
        switch self {
        case .handOff: return "Opens on the Mac and continues there. It's parked here; opening it in hop again picks it back up."
        case .take: return "Quits the Codex app on the Mac (all its windows; it reopens normally) and pauses any app automation in this conversation, then resumes it here."
        case .account: return "You will need to run /login in the session."
        }
    }
}

/// What to say when the list has nothing in it — and what to do about it.
struct EmptyStateView: View {
    let filtering: Bool
    let filter: String
    let unreachable: Bool
    let offline: Bool
    let server: String
    let scope: SessionScope
    let retry: () -> Void
    let create: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: offline ? "wifi.slash"
                  : unreachable ? "wifi.exclamationmark"
                  : filtering ? "magnifyingglass" : "terminal")
                .font(.system(size: 30))
                .foregroundStyle(unreachable ? .orange : Color.hopPurple)
            Text(title).font(.headline)
            Text(detail).font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if unreachable {
                Button("Try again", action: retry).buttonStyle(.borderedProminent)
            } else if !filtering && scope != .agent {
                Button("New session", action: create).buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    private var title: String {
        if offline { return "No internet connection" }
        if unreachable { return "Can't reach hop" }
        if filtering { return "No matches" }
        return scope == .agent ? "No agent sessions" : "No sessions yet"
    }

    private var detail: String {
        if offline { return "This phone has no network. hop is probably fine." }
        if unreachable { return "\(server) didn't answer. Check that the daemon and tunnel are up." }
        if filtering { return "Nothing matches “\(filter)”." }
        return scope == .agent
            ? "Sessions started by agents over MCP show up here."
            : "Start one here, or run `hop` on your machine."
    }
}

struct SessionRow: View {
    let session: HopSession
    var preview: String?
    var screen: ScreenPreview?

    var body: some View {
        HStack(spacing: 12) {
            // The dot said two things at once — running/stopped AND wants-you —
            // by ringing a green dot in red, which is easy to miss when you're
            // scanning nineteen rows. Attention now OWNS the dot: amber, filled,
            // with a soft halo. Liveness keeps green, and anything not wanting
            // you stays quiet.
            ZStack {
                if session.attention {
                    Circle().fill(Color.hopAttention.opacity(0.22)).frame(width: 22, height: 22)
                    Circle().fill(Color.hopAttention).frame(width: 11, height: 11)
                        .shadow(color: Color.hopAttention.opacity(0.9), radius: 3.5)
                } else if let tint = phaseTint(session.phase) {
                    // The agent's phase: working blue (ringing), finished and
                    // unread green, read quiet — same three as the web wall.
                    Circle()
                        .fill(tint)
                        .shadow(color: session.phase == .doneRead ? .clear : tint.opacity(0.7),
                                radius: 2.5)
                        .frame(width: 9, height: 9)
                        .sonar(when: session.phase == .working && session.live, color: .hopWorking)
                } else {
                    Circle()
                        .fill(session.live ? Color.hopLive : Color.secondary.opacity(0.35))
                        .shadow(color: session.live ? Color.hopLive.opacity(0.7) : .clear,
                                radius: 2.5)
                        .frame(width: 9, height: 9)
                        .sonar(when: session.busy && session.live, color: .hopLive)
                }
            }
            .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(session.name)
                        .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                        // TWO lines, at Jian's word: the title matters more
                        // than the preview, so a long one wraps rather than
                        // truncating. Still shrink before truncating — at
                        // accessibility sizes a one-word name wrapped
                        // mid-word ("Sol-" / "stice").
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .fixedSize(horizontal: false, vertical: true)
                    if !session.appChip.isEmpty {
                        let tint = appTint(session.agentApp)
                        Text(session.appChip)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(tint.opacity(0.16), in: Capsule())
                            .foregroundStyle(tint)
                    }
                    // Check-backs waiting on it (the web's ⏰ chip). Long-press
                    // → Check-backs… lists and cancels them.
                    if session.checkbacks > 0 {
                        Text("⏰ \(session.checkbacks)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("\(session.checkbacks) check-back\(session.checkbacks == 1 ? "" : "s") waiting")
                    }
                    if session.createdBy == "agent" {
                        Image(systemName: "cpu").font(.caption2).foregroundStyle(.secondary)
                    } else if session.agentPermitted {
                        Image(systemName: "cpu").font(.caption2)
                            .foregroundStyle(Color.hopGlow.opacity(0.8))
                    }
                    // Presence at list distance — same eye the tiles wear.
                    if session.attached {
                        Image(systemName: "eye.fill").font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    // Inline, not a trailing column: the column reserved a
                    // whole gutter for four characters (Jian: the list "is
                    // not using the screen real estate efficiently").
                    Text(session.relativeTime)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                // WHY it wants you — "finished" (Codex rings at every turn end),
                // "asking: …", "published: …" — so an amber dot never sends
                // you hunting a screen for a question that isn't there.
                if let why = session.attentionLabel {
                    Text(why)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.hopAttention)
                        .lineLimit(1)
                        .accessibilityLabel("Attention: \(why)")
                }
                if !session.tagline.isEmpty {
                    Text(session.tagline).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                } else if !session.shortCwd.isEmpty {
                    Text(session.shortCwd)
                        .font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head)
                }
                if let preview, !preview.isEmpty {
                    // Coloured when the session has a colour report — the
                    // same ink the tiles use — with the plain text as the
                    // fallback, not a second code path.
                    // FIVE lines, at Jian's word. Two showed the tail of a
                    // command and none of its answer; five is enough to see
                    // what a session is actually doing without opening it,
                    // and the rows still fit several sessions per screen.
                    Text(screen.flatMap { TileInk.snippet($0, lines: 5) }
                         ?? AttributedString(preview))
                        .font(.system(size: 9, design: .monospaced))
                        // The preview is a glance aid, not body text. Letting
                        // it scale to accessibility sizes pushed the list down
                        // to two visible sessions, which costs more than the
                        // legibility gains — the name and tagline above still
                        // scale all the way.
                        .dynamicTypeSize(...DynamicTypeSize.large)
                        .foregroundStyle(.secondary.opacity(0.85))
                        .lineLimit(5)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 5).padding(.vertical, 4)
                        .background(Color.hopSurface, in: RoundedRectangle(cornerRadius: 6))
                        .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 2)
        // One row = one utterance. Element-by-element, VoiceOver would read a
        // dot, a name, a badge, a tagline and three lines of raw terminal
        // scrollback — the preview is a glance aid, not something to listen to.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenSummary)
        .accessibilityHint("Opens the terminal")
    }

    /// Internal rather than private so the test can hold it to what a row
    /// should actually say. Shared with the tiles via sessionSpokenSummary —
    /// the two switcher modes must SOUND the same, whatever they look like.
    var spokenSummary: String { sessionSpokenSummary(session) }
}

/// The wall's own left-edge pan, on the WINDOW (the wall is a List at the
/// root of a NavigationStack; the system's back-swipe recogniser is not
/// reliably consulted where there is nothing to pop). BackSwipe relays the
/// same swipe when UIKit does ask it; whichever hears it first opens the
/// drawer, and the receiver ignores the second.
struct EdgeSwipeCatcher: UIViewRepresentable {
    var enabled: Bool
    var onSwipe: () -> Void

    func makeUIView(context: Context) -> CatcherView { CatcherView() }
    func updateUIView(_ v: CatcherView, context: Context) {
        v.enabled = enabled
        v.onSwipe = onSwipe
    }

    final class CatcherView: UIView, UIGestureRecognizerDelegate {
        var enabled = false
        var onSwipe: () -> Void = {}
        private weak var installedOn: UIWindow?
        private lazy var pan: UIScreenEdgePanGestureRecognizer = {
            let g = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handle(_:)))
            g.edges = .left
            g.cancelsTouchesInView = true   // the drag must not ALSO tap the row under it
            g.delegate = self
            return g
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let old = installedOn, old !== window { old.removeGestureRecognizer(pan) }
            if let w = window, installedOn !== w { w.addGestureRecognizer(pan); installedOn = w }
        }

        // The delegate's shouldBegin, not a guard in the handler: an edge pan
        // that RECOGNIZES (even to do nothing) beats the terminal's own.
        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            g === pan ? enabled : super.gestureRecognizerShouldBegin(g)
        }

        /// A rightward drag from the edge is also a row's leading swipe
        /// (Reply) to the List; other pans wait for this one to decline,
        /// which it does at once for a touch that starts away from the edge.
        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            g === pan && enabled && other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer)
        }

        /// Alongside the system's back-swipe recogniser, never instead of it:
        /// when UIKit asked that one first, this one used to never begin.
        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other is UIScreenEdgePanGestureRecognizer
        }

        @objc private func handle(_ g: UIScreenEdgePanGestureRecognizer) {
            // An edge pan only BEGINS once the finger has travelled inward,
            // so began is already a committed swipe.
            if g.state == .began, enabled { onSwipe() }
        }
    }
}

/// Tests find sessions by these ids. The wall stays laid out (invisible)
/// under search results so clearing returns to the same place; its rows
/// drop their ids meanwhile so only the results answer to them.
private struct WallHiddenKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var wallHiddenUnderResults: Bool {
        get { self[WallHiddenKey.self] }
        set { self[WallHiddenKey.self] = newValue }
    }
}
private struct ResultID: ViewModifier {
    @Environment(\.wallHiddenUnderResults) private var hidden
    let id: String
    func body(content: Content) -> some View { content.accessibilityIdentifier(hidden ? "" : id) }
}
