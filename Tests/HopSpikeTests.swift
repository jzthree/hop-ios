import XCTest
import SwiftTerm
import UserNotifications
import SwiftUI
@testable import HopSpike

// Regression cover for the pure logic behind the UI. Every case here is one
// that was either wrong at some point or would be invisible until it shipped.
final class HopSpikeTests: XCTestCase {

    private func session(_ json: [String: Any], seen: [String: Int] = [:]) -> HopSession {
        HopSession(json: json, seenBellSeq: seen)!
    }

    // MARK: attention / seen markers

    func testAttentionNeedsAStoredBaseline() {
        // The bug that shipped: with no stored marker the fallback was the
        // CURRENT bellSeq, so a session never opened on this device could
        // never signal attention — no dot, no notification, ever.
        let unseen = session(["name": "a", "bellSeq": 5])
        XCTAssertFalse(unseen.attention, "first sight must be silent, not noisy")

        let rung = session(["name": "a", "bellSeq": 6], seen: ["a": 5])
        XCTAssertTrue(rung.attention, "a bell past the baseline must raise attention")

        let quiet = session(["name": "a", "bellSeq": 5], seen: ["a": 5])
        XCTAssertFalse(quiet.attention)
    }

    // MARK: preview extraction

    func testPreviewSkipsTUIChrome() {
        // A naive tail showed every claude session as identical box-drawing.
        let screen = """
        Ran 2 shell commands
        002.slide.html was rebuilt at 22:37
        ╭──────────────────────────────────────╮
        │ ❯                                    │
        ╰──────────────────────────────────────╯
          ⏵⏵ bypass permissions on (shift+tab to cycle)
        """
        let tail = AppModel.meaningfulTail(of: screen, lines: 3)
        XCTAssertTrue(tail.contains("Ran 2 shell commands"))
        XCTAssertTrue(tail.contains("002.slide.html"))
        XCTAssertFalse(tail.contains("bypass permissions"))
        XCTAssertFalse(tail.contains("╭"))
        XCTAssertFalse(tail.contains("❯"))
    }

    func testPreviewKeepsOnlyTheRequestedNumberOfLines() {
        let screen = (1...10).map { "line \($0)" }.joined(separator: "\n")
        let tail = AppModel.meaningfulTail(of: screen, lines: 3)
        XCTAssertEqual(tail.split(separator: "\n").count, 3)
        XCTAssertTrue(tail.contains("line 10"), "must keep the newest lines")
        XCTAssertFalse(tail.contains("line 7"))
    }

    // MARK: row metadata

    func testForegroundProcessVersionRendersAsClaude() {
        // claude retitles its process to a bare version ("2.1.220"), which is
        // meaningless as a badge.
        XCTAssertEqual(session(["name": "s", "foregroundProcess": "2.1.220"]).runningApp, "claude")
        XCTAssertEqual(session(["name": "s", "foregroundProcess": "vim"]).runningApp, "vim")
        XCTAssertEqual(session(["name": "s", "foregroundProcess": "zsh"]).runningApp, "",
                       "a plain shell is not worth a badge")
    }

    func testRelativeTimeAssumesMillisecondsAndSurvivesClockSkew() {
        // lastActivityAt is epoch MILLISECONDS. If hop ever sent seconds, every
        // row would read "56y" and nothing would fail loudly — so pin it.
        let nowMs = Date().timeIntervalSince1970 * 1000
        XCTAssertEqual(session(["name": "s", "lastActivityAt": nowMs]).relativeTime, "now")
        XCTAssertEqual(session(["name": "s", "lastActivityAt": nowMs - 30_000]).relativeTime, "30s")
        XCTAssertEqual(session(["name": "s", "lastActivityAt": nowMs - 5 * 60_000]).relativeTime, "5m")
        XCTAssertEqual(session(["name": "s", "lastActivityAt": nowMs - 3 * 3_600_000]).relativeTime, "3h")
        XCTAssertEqual(session(["name": "s", "lastActivityAt": nowMs - 2 * 86_400_000]).relativeTime, "2d")
        // A host clock slightly ahead of the phone gives a negative age; it
        // must read "now", never "-4s".
        XCTAssertEqual(session(["name": "s", "lastActivityAt": nowMs + 4_000]).relativeTime, "now")
        XCTAssertEqual(session(["name": "s"]).relativeTime, "", "never seen: no time at all")
    }

    func testHomeDirectoryShortensToTilde() {
        XCTAssertEqual(session(["name": "s", "cwd": "/Users/jianzhou/Code/hop2"]).shortCwd, "~/Code/hop2")
        XCTAssertEqual(session(["name": "s", "cwd": "/etc"]).shortCwd, "/etc")
    }

    // MARK: scope + filter

    func testScopeSplitsUserAndAgentSessions() {
        let list = [
            session(["name": "mine", "createdBy": "user"]),
            session(["name": "worker", "createdBy": "agent"]),
            session(["name": "legacy"])   // no createdBy => user side
        ]
        XCTAssertEqual(filterSessions(list, scope: .user, query: "").map(\.name), ["mine", "legacy"])
        XCTAssertEqual(filterSessions(list, scope: .agent, query: "").map(\.name), ["worker"])
        XCTAssertEqual(filterSessions(list, scope: .all, query: "").count, 3)
        // A search looks past the picker: an agent's session is found under You.
        XCTAssertEqual(filterSessions(list, scope: .user, query: "worker").map(\.name), ["worker"])
    }

    func testFilterMatchesNameCwdProcessAndTagline() {
        let list = [
            session(["name": "alpha", "cwd": "/Users/j/Code/hop2"]),
            session(["name": "beta", "foregroundProcess": "vim"]),
            session(["name": "gamma", "tagline": "Polish mobile client"])
        ]
        XCTAssertEqual(filterSessions(list, scope: .all, query: "hop2").map(\.name), ["alpha"])
        XCTAssertEqual(filterSessions(list, scope: .all, query: "vim").map(\.name), ["beta"])
        XCTAssertEqual(filterSessions(list, scope: .all, query: "mobile").map(\.name), ["gamma"])
        XCTAssertEqual(filterSessions(list, scope: .all, query: "  ").count, 3, "blank query filters nothing")
    }

    /// A search ranks, best match first (Jian: "search seems bugged as first
    /// result is shown more than one screen below") — the session named what
    /// you typed comes first, wherever recency put it on the wall.
    func testSearchRanksTheBestMatchFirst() {
        // Wall order: most recent first.
        let list = [
            session(["name": "hop-ios", "cwd": "/Users/j/Code/hop-ios"]),
            session(["name": "angler", "tagline": "hop wiki rewrite"]),
            session(["name": "Accessibility-fork-hop"]),
            session(["name": "worker", "cwd": "/Users/j/Code/hop"]),
            session(["name": "hop", "cwd": "/Users/j/Code/hop2"]),
            session(["name": "Hubble"]),
        ]
        XCTAssertEqual(filterSessions(list, scope: .all, query: "hop").map(\.name),
                       ["hop", "hop-ios", "worker", "Accessibility-fork-hop", "angler"],
                       "exact name, then prefix, then workdir name, then substring, then tagline")
        // Ties keep the wall's order: four names with an "e", then two
        // workdirs with one.
        XCTAssertEqual(filterSessions(list, scope: .all, query: "e").map(\.name),
                       ["angler", "Accessibility-fork-hop", "worker", "Hubble", "hop-ios", "hop"])
        // Words are AND-terms, each free to hit a different field.
        XCTAssertEqual(filterSessions(list, scope: .all, query: "hop2 hop").map(\.name), ["hop"])
        // A typo still finds it, last.
        XCTAssertEqual(filterSessions(list, scope: .all, query: "hubl").map(\.name), ["Hubble"])
        // A folder's name finds what is filed in it.
        let filed = [session(["name": "a"]), session(["name": "b", "folderId": "f1"])]
        XCTAssertEqual(filterSessions(filed, scope: .all, query: "softwares",
                                      folderNames: ["f1": "Softwares"]).map(\.name), ["b"])
    }

    @MainActor
    func testServerURLNormalization() {
        // AppModel.serverURL is @AppStorage-backed and the test host IS the
        // app, so mutating it leaked into the installed app's real settings
        // (a test run left the app pointed at 127.0.0.1:8080). Restore it.
        let original = UserDefaults.standard.string(forKey: "serverURL")
        defer {
            if let original { UserDefaults.standard.set(original, forKey: "serverURL") }
            else { UserDefaults.standard.removeObject(forKey: "serverURL") }
        }
        let m = AppModel()
        m.serverURL = "hop.zhoulab.io"
        XCTAssertEqual(m.normalizedServerURL, "https://hop.zhoulab.io", "bare host gets https")
        XCTAssertEqual(m.wsBase, "wss://hop.zhoulab.io")

        m.serverURL = "https://hop.zhoulab.io/"
        XCTAssertEqual(m.normalizedServerURL, "https://hop.zhoulab.io", "trailing slash dropped")

        m.serverURL = "  http://127.0.0.1:8080  "
        XCTAssertEqual(m.normalizedServerURL, "http://127.0.0.1:8080", "explicit scheme kept")
        XCTAssertEqual(m.wsBase, "ws://127.0.0.1:8080")
    }

    func testNumericFieldsSurviveIntOrDoubleJSON() {
        // as? Double on an Int (or as? Int on a Double) silently yields nil,
        // which would zero activity time and bell counts with no error.
        let asInt = session(["name": "a", "lastActivityAt": 1_700_000_000, "bellSeq": 3])
        let asDouble = session(["name": "b", "lastActivityAt": 1_700_000_000.0, "bellSeq": 3.0])
        XCTAssertEqual(asInt.lastActivityAt, 1_700_000_000)
        XCTAssertEqual(asDouble.lastActivityAt, 1_700_000_000)
        XCTAssertEqual(asInt.bellSeq, 3)
        XCTAssertEqual(asDouble.bellSeq, 3)
    }

    func testProjectGroupingBucketsByWorkdir() {
        XCTAssertEqual(projectKey("/Users/jianzhou/Code/hop2/hay/apps"), "~/Code/hop2")
        XCTAssertEqual(projectKey("/Users/jianzhou"), "~")
        XCTAssertEqual(projectKey("/opt/data/things/deep"), "/opt/data/things")
        XCTAssertEqual(projectKey(nil), "Other")

        let list = [
            session(["name": "a", "cwd": "/Users/j/Code/hop2", "lastActivityAt": 900]),
            session(["name": "b", "cwd": "/Users/j/Code/hop2/hay", "lastActivityAt": 500]),
            session(["name": "c", "cwd": "/Users/j/Notes", "lastActivityAt": 950])
        ]
        let groups = groupSessionsByProject(list)
        XCTAssertEqual(groups.first?.label, "~/Notes", "most recent bucket leads")
        let hop2 = groups.first { $0.label == "~/Code/hop2" }
        XCTAssertEqual(hop2?.rows.map(\.name).sorted(), ["a", "b"], "root and subdir share a bucket")
    }

    func testOnlyNavigationKeysRepeatWhenHeld() {
        // A stuck ^C or a repeating paste is destructive; a repeating modifier
        // would just flap its armed state.
        for key in [AccessoryKey.up, .down, .left, .right, .pageUp, .pageDown] {
            XCTAssertTrue(key.repeats)
        }
        for key in [AccessoryKey.ctrlC, .paste, .ctrl, .alt, .esc, .tab, .dismiss, .tilde] {
            XCTAssertFalse(key.repeats)
        }
    }

    func testKeysWithoutAStaticSequenceAreHandledByTheView() {
        // ctrl/alt arm locally and dismiss is pure UI. paste belongs here too:
        // it must go through SwiftTerm so bracketed-paste markers are added
        // when the app asked for them — sending the clipboard raw made every
        // newline in a multi-line paste execute a line.
        for key in [AccessoryKey.ctrl, .alt, .dismiss, .paste] {
            XCTAssertNil(key.sequence)
        }
    }

    // MARK: links on screen

    func testLinkExtractionHandlesProsePunctuation() {
        let screen = """
        opened https://github.com/jzthree/hop/pull/12.
        preview at (http://localhost:5173) — try it
        docs: https://example.com/a_(b)_c
        """
        let links = extractLinks(from: screen)
        XCTAssertTrue(links.contains("https://github.com/jzthree/hop/pull/12"),
                      "a sentence period is not part of the URL")
        XCTAssertTrue(links.contains("http://localhost:5173"),
                      "a wrapping paren is not part of the URL")
        XCTAssertTrue(links.contains("https://example.com/a_(b)_c"),
                      "a balanced paren IS part of the URL")
    }

    func testLinkExtractionAddsSchemeAndOrdersNewestFirst() {
        let links = extractLinks(from: "server on localhost:3000\nthen https://later.example")
        XCTAssertEqual(links.first, "https://later.example", "the bottom of the screen is what you saw last")
        XCTAssertEqual(links.last, "http://localhost:3000", "a bare host:port still opens")
    }

    func testLinkExtractionDedupesAndIgnoresBareSchemes() {
        let links = extractLinks(from: "https://a.example\nhttp://\nhttps://a.example")
        XCTAssertEqual(links, ["https://a.example"])
    }

    func testWrappedRowsRejoinBeforeExtraction() {
        // A terminal wraps without a newline, so a long URL arrives split.
        let rows = [(text: "see https://example.com/very/long/", wrapped: false),
                    (text: "path/to/thing", wrapped: true),
                    (text: "done", wrapped: false)]
        XCTAssertEqual(extractLinks(from: screenText(rows: rows)),
                       ["https://example.com/very/long/path/to/thing"])
        XCTAssertEqual(extractLinks(from: rows.map(\.text).joined(separator: "\n")).first,
                       "https://example.com/very/long/", "naive join proves the wrap handling matters")
    }

    func testTUIBorderNeverJoinsTheLink() {
        // Rejoining a wrapped row can butt the URL against a box-drawing
        // border; "not whitespace" would swallow it into the link.
        let rows = [(text: "│ https://example.com/x", wrapped: false),
                    (text: "│", wrapped: true)]
        XCTAssertEqual(extractLinks(from: screenText(rows: rows)), ["https://example.com/x"])
    }

    // MARK: input buffered through an outage

    func testBufferedInputReplaysInOrderWithinTheAgeWindow() {
        let t0 = Date()
        var buf = PendingInput()
        buf.append("ls ", at: t0)
        buf.append("-la\n", at: t0.addingTimeInterval(1))
        let (replay, dropped) = buf.drain(now: t0.addingTimeInterval(2))
        XCTAssertEqual(replay, "ls -la\n", "order matters: it's a command line")
        XCTAssertEqual(dropped, 0)
        XCTAssertTrue(buf.isEmpty, "draining must not leave a double-send behind")
    }

    func testStaleBufferedInputIsDiscardedNotReplayed() {
        // The whole point of the age cap: a command typed a minute before the
        // reconnect must never land mid-something-else.
        let t0 = Date()
        var buf = PendingInput()
        buf.append("rm -rf old\n", at: t0)
        buf.append("echo hi\n", at: t0.addingTimeInterval(PendingInput.maxAge + 10))
        let (replay, dropped) = buf.drain(now: t0.addingTimeInterval(PendingInput.maxAge + 11))
        XCTAssertEqual(replay, "echo hi\n")
        XCTAssertEqual(dropped, 1)
    }

    func testBufferIsBoundedAndKeepsTheNewest() {
        let t0 = Date()
        var buf = PendingInput()
        for i in 0..<(PendingInput.maxEntries + 5) { buf.append("\(i % 10)", at: t0) }
        let (replay, _) = buf.drain(now: t0)
        XCTAssertEqual(replay.count, PendingInput.maxEntries, "a long outage must not grow without bound")
    }

    func testAccessoryKeysCarryTheRightEscapeSequences() {
        XCTAssertEqual(AccessoryKey.esc.sequence, "\u{1b}")
        XCTAssertEqual(AccessoryKey.tab.sequence, "\t")
        XCTAssertEqual(AccessoryKey.shiftTab.sequence, "\u{1b}[Z", "CSI Z is back-tab")
        XCTAssertEqual(AccessoryKey.ctrlC.sequence, "\u{03}")
        XCTAssertEqual(AccessoryKey.up.sequence, "\u{1b}[A")
        XCTAssertEqual(AccessoryKey.down.sequence, "\u{1b}[B")
        XCTAssertEqual(AccessoryKey.right.sequence, "\u{1b}[C")
        XCTAssertEqual(AccessoryKey.left.sequence, "\u{1b}[D")
        XCTAssertEqual(AccessoryKey.pageUp.sequence, "\u{1b}[5~")
        XCTAssertEqual(AccessoryKey.pageDown.sequence, "\u{1b}[6~")
        XCTAssertNil(AccessoryKey.ctrl.sequence, "modifiers arm locally")
        XCTAssertNil(AccessoryKey.dismiss.sequence)
    }

    func testPollingBacksOffOnCellularAndStopsPreviewsInLowDataMode() {
        XCTAssertEqual(pollInterval(expensive: false, constrained: false), 5, "Wi-Fi keeps attention immediate")
        XCTAssertGreaterThan(pollInterval(expensive: true, constrained: false), 5, "cellular costs the user money")
        XCTAssertGreaterThan(pollInterval(expensive: true, constrained: true),
                             pollInterval(expensive: true, constrained: false),
                             "Low Data Mode is an explicit instruction, not a hint")
        XCTAssertNotNil(previewInterval(expensive: true, constrained: false))
        XCTAssertNil(previewInterval(expensive: false, constrained: true),
                     "previews are a nicety and cost a render each — drop them in Low Data Mode")
    }

    func testRowSummaryLeadsWithWhatMatters() {
        // VoiceOver reads one utterance per row; attention has to come early,
        // and the raw terminal preview must not be in it at all.
        let s = session(["name": "Orion", "tagline": "Polish mobile client",
                         "foregroundProcess": "vim", "bellSeq": 4], seen: ["Orion": 3])
        let spoken = SessionRow(session: s, preview: "╭───╮\n│ ❯ │").spokenSummary
        XCTAssertTrue(spoken.hasPrefix("Orion, wants attention"), "got: \(spoken)")
        XCTAssertTrue(spoken.contains("Polish mobile client"))
        XCTAssertFalse(spoken.contains("╭"), "scrollback is a glance aid, not something to listen to")
    }

    // MARK: find in scrollback

    func testFindStepsToEarlierMatchesInsteadOfRepeatingTheNewest() {
        // The bug: search always restarted at the live edge, so "find again"
        // returned the same row forever and an earlier occurrence — the one
        // you're usually hunting — was unreachable.
        let rows = ["error: first", "ok", "error: second", "ok", "tail"]
        let line: (Int) -> String? = { $0 >= 0 && $0 < rows.count ? rows[$0] : nil }
        let newest = findMatchRow(from: rows.count, direction: -1, needle: "error", line: line)
        XCTAssertEqual(newest, 2)
        let earlier = findMatchRow(from: newest!, direction: -1, needle: "error", line: line)
        XCTAssertEqual(earlier, 0, "stepping up must reach the older match")
        XCTAssertNil(findMatchRow(from: earlier!, direction: -1, needle: "error", line: line),
                     "and then honestly run out")
    }

    func testFindWalksForwardAndStopsAtTheLiveEdge() {
        let rows = ["error: first", "ok", "error: second"]
        let line: (Int) -> String? = { $0 >= 0 && $0 < rows.count ? rows[$0] : nil }
        XCTAssertEqual(findMatchRow(from: 0, direction: 1, needle: "error", line: line), 2)
        XCTAssertNil(findMatchRow(from: 2, direction: 1, needle: "error", line: line),
                     "past the live edge is the end, not a wrap")
    }

    func testFindIsCaseInsensitiveAndIgnoresEmptyQueries() {
        let line: (Int) -> String? = { $0 == 3 ? "Fatal: BOOM" : "quiet" }
        XCTAssertEqual(findMatchRow(from: 9, direction: -1, needle: "fatal", line: line), 3)
        XCTAssertNil(findMatchRow(from: 9, direction: -1, needle: "", line: line))
    }

    func testTheSessionYouAreWatchingNeverAlertsYou() {
        // A banner over the terminal you're reading, for that terminal, is
        // noise — and it inflates the badge for something already seen.
        let list = [
            session(["name": "watching", "bellSeq": 7], seen: ["watching": 6]),
            session(["name": "elsewhere", "bellSeq": 3], seen: ["elsewhere": 2])
        ]
        XCTAssertEqual(list.filter(\.attention).count, 2, "both want attention")
        XCTAssertEqual(alertable(list, openSession: "watching").map(\.name), ["elsewhere"])
        XCTAssertEqual(alertable(list, openSession: nil).count, 2, "in the list, both still count")

        // A port forward has no terminal and cannot ring; counting one would
        // inflate a badge with nothing behind it to clear.
        let withPort = list + [session(["name": "web", "type": "port", "bellSeq": 9],
                                       seen: ["web": 0])]
        XCTAssertEqual(alertable(withPort, openSession: nil).count, 2, "ports never alert")
    }

    func testAuthenticatorCodeIsCleanedAndBounded() {
        XCTAssertEqual(sanitizedCode("123 456"), "123456", "authenticators copy a space in")
        XCTAssertEqual(sanitizedCode("123-456"), "123456")
        XCTAssertEqual(sanitizedCode("1234567890"), "123456", "six digits, not the whole paste")
        XCTAssertEqual(sanitizedCode("abc"), "", "a number pad can still receive a paste")
    }

    func testMarkerRebaselinesWhenASessionIsRecreated() {
        // Never seen: silent baseline, so history isn't a pile of unread bells.
        XCTAssertEqual(rebaselinedMarker(existing: nil, bellSeq: 7), 7)
        // Normal progress: leave the marker alone so the bell still counts.
        XCTAssertNil(rebaselinedMarker(existing: 7, bellSeq: 9))
        XCTAssertNil(rebaselinedMarker(existing: 7, bellSeq: 7))
        // Counter went backwards — killed and recreated under the same name.
        // Without this, the new session stays silent until it out-rings the
        // one it replaced.
        XCTAssertEqual(rebaselinedMarker(existing: 50, bellSeq: 0), 0)
        XCTAssertEqual(rebaselinedMarker(existing: 50, bellSeq: 1), 1)
    }

    func testPortSessionsNeverAppear() {
        let list = [session(["name": "web", "type": "port"]), session(["name": "shell"])]
        XCTAssertEqual(filterSessions(list, scope: .all, query: "").map(\.name), ["shell"])
    }

    // MARK: - Whether the remote app takes wheel events

    func testWheelNeedsBothTrackingAndSgr() {
        var m = RemoteModes()
        XCTAssertFalse(m.takesWheel)                 // a plain shell: neither
        m.seed(altScreen: true, mouseReporting: true, mouseSgr: false)
        // Tracking without SGR means the app expects the legacy encoding,
        // which caps coordinates at 223 and is not what we send.
        XCTAssertFalse(m.takesWheel)
        m.seed(altScreen: true, mouseReporting: true, mouseSgr: true)
        XCTAssertTrue(m.takesWheel)                  // claude, as measured
    }

    func testModesFollowTheAppMidSession() {
        var m = RemoteModes()
        // claude starting inside a shell session we're already watching.
        m.note("\u{1b}[?1003h\u{1b}[?1006h")
        XCTAssertTrue(m.takesWheel)
        // ...and exiting, handing the screen back. A stale "on" here would
        // send wheel events at a bash prompt, which arrive as junk input.
        m.note("\u{1b}[?1003l\u{1b}[?1006l")
        XCTAssertFalse(m.takesWheel)
    }

    func testCombinedAndSplitModeSequences() {
        var m = RemoteModes()
        m.note("\u{1b}[?1000;1006h")                  // one sequence, both params
        XCTAssertTrue(m.takesWheel)

        // A mode set can arrive split across two WebSocket messages; without
        // the carry-over the app looks like it never asked for anything.
        var split = RemoteModes()
        split.note("output\u{1b}[?10")
        split.note("03h\u{1b}[?1006h")
        XCTAssertTrue(split.takesWheel)
    }

    func testUnrelatedModesAreIgnored() {
        var m = RemoteModes()
        m.seed(altScreen: true, mouseReporting: true, mouseSgr: true)
        m.note("\u{1b}[?1049h\u{1b}[?25l\u{1b}[?2004h")  // alt screen, cursor, paste
        XCTAssertTrue(m.takesWheel)
    }

    // MARK: - The wheel events themselves

    func testWheelDirectionAndAim() {
        // Dragging DOWN reveals older output, which is wheel UP (64).
        XCTAssertEqual(wheelSequence(rows: 1, cols: 80, screenRows: 24),
                       "\u{1b}[<64;40;12M")
        XCTAssertEqual(wheelSequence(rows: -1, cols: 80, screenRows: 24),
                       "\u{1b}[<65;40;12M")
        // One notch per row of travel, and no events for no travel.
        XCTAssertEqual(wheelSequence(rows: 3, cols: 80, screenRows: 24).count,
                       "\u{1b}[<64;40;12M".count * 3)
        XCTAssertEqual(wheelSequence(rows: 0, cols: 80, screenRows: 24), "")
    }

    func testWheelIsCappedAndNeverAimsAtRowZero() {
        // A fling isn't a thousand notches the app has to chew through.
        let seq = wheelSequence(rows: 500, cols: 80, screenRows: 24, cap: 40)
        XCTAssertEqual(seq.components(separatedBy: "M").count - 1, 40)
        // Coordinates are 1-based: a tiny terminal must not report row 0.
        XCTAssertEqual(wheelSequence(rows: 1, cols: 1, screenRows: 1), "\u{1b}[<64;1;1M")
    }

    // MARK: - The coast after a flick

    func testOnlyAFlickCoasts() {
        var m = ScrollMomentum()
        // Letting go of a slow, careful drag should stop where you left it.
        XCTAssertFalse(m.start(pointsPerSecond: 40))
        XCTAssertNil(m.step(elapsed: 1.0 / 60))
        XCTAssertTrue(m.start(pointsPerSecond: 900))
        XCTAssertNotNil(m.step(elapsed: 1.0 / 60))
    }

    func testCoastDecaysAndEnds() {
        var m = ScrollMomentum()
        _ = m.start(pointsPerSecond: 1200)
        var seconds = 0.0
        var last = Double.infinity
        while let step = m.step(elapsed: 1.0 / 60) {
            XCTAssertLessThan(abs(step), abs(last), "coast must slow every frame")
            last = step
            seconds += 1.0 / 60
            XCTAssertLessThan(seconds, 30, "coast never ended")
        }
        // A couple of seconds — long enough to feel like inertia, short enough
        // that the screen isn't still moving when you look up.
        XCTAssertGreaterThan(seconds, 1.0)
        XCTAssertLessThan(seconds, 3.0)
    }

    /// The one that matters on real hardware. CADisplayLink runs at 120Hz on a
    /// ProMotion phone and 60Hz in the simulator, so a coast that decays per
    /// FRAME is twice as fast and half as long on the device — while every
    /// test and every simulator run says it's fine.
    func testCoastIsTheSameAtAnyRefreshRate() {
        func run(fps: Double) -> (distance: Double, seconds: Double) {
            var m = ScrollMomentum()
            _ = m.start(pointsPerSecond: 1500)
            var distance = 0.0, seconds = 0.0
            while let step = m.step(elapsed: 1 / fps) {
                distance += step
                seconds += 1 / fps
            }
            return (distance, seconds)
        }
        let sixty = run(fps: 60), oneTwenty = run(fps: 120)
        XCTAssertEqual(sixty.distance, oneTwenty.distance, accuracy: 10)
        XCTAssertEqual(sixty.seconds, oneTwenty.seconds, accuracy: 0.05)
    }

    func testCoastDistanceStaysWithinAFewScreenfuls() {
        // A hard flick on a phone is roughly 2000 pt/s. The coast that follows
        // should be measured in screens, not in thousands of lines: this is
        // sent to the remote app as wheel notches, and there is no taking it
        // back once it's gone.
        let hard = ScrollMomentum.coastDistance(pointsPerSecond: 2000)
        XCTAssertGreaterThan(hard, 400)              // more than one screen
        XCTAssertLessThan(hard, 1600)                // fewer than ~2 screens
        XCTAssertEqual(ScrollMomentum.coastDistance(pointsPerSecond: 10), 0)
        // Direction is preserved: flicking up coasts up.
        XCTAssertLessThan(ScrollMomentum.coastDistance(pointsPerSecond: -2000), 0)
        // And the closed form agrees with actually stepping it.
        var m = ScrollMomentum()
        _ = m.start(pointsPerSecond: 2000)
        var stepped = 0.0
        while let step = m.step(elapsed: 1.0 / 60) { stepped += step }
        XCTAssertEqual(stepped, hard, accuracy: hard * 0.05)
    }

    // MARK: - Which sink a drag goes to

    func testAFreshShellPromptNeverGetsPageKeys() {
        // The bug this pins: deciding by "do we have scrollback yet" fires
        // Page keys at a bare shell that never asked for them, and then
        // silently switches to scrolling our own buffer once enough output has
        // piled up — the same gesture doing two different things on the same
        // session depending on how long you'd been looking at it.
        XCTAssertEqual(scrollSink(altScreen: false, takesWheel: false), .viewport)
        XCTAssertEqual(scrollSink(altScreen: false, takesWheel: true), .viewport)
        // The app owns the screen: it scrolls, we don't.
        XCTAssertEqual(scrollSink(altScreen: true, takesWheel: true), .wheel)
        XCTAssertEqual(scrollSink(altScreen: true, takesWheel: false), .pageKeys)
    }

    func testAltScreenFollowsTheApp() {
        var m = RemoteModes()
        XCTAssertFalse(m.altScreen)
        m.note("\u{1b}[?1049h")                        // claude starts
        XCTAssertTrue(m.altScreen)
        m.note("\u{1b}[?1049l")                        // ...and exits
        XCTAssertFalse(m.altScreen)
        // The older spellings of the same thing.
        m.note("\u{1b}[?47h")
        XCTAssertTrue(m.altScreen)
        m.note("\u{1b}[?1047l")
        XCTAssertFalse(m.altScreen)
    }

    func testScrollSpeedUsesTheROWSWEDRAW() {
        // hop runs ONE PTY at one size for everyone, so this phone's terminal
        // is often sized by a desktop peer. Dividing the view height by the
        // terminal's row count then makes every row of finger travel count as
        // two, and scrolling runs at double speed for as long as the desktop
        // holds the size.
        let phone = drawnCellHeight(viewHeight: 460, drawnRows: 23, terminalRows: 50)
        XCTAssertEqual(phone, 20, accuracy: 0.01)
        // Before the first layout there is nothing better than the terminal.
        XCTAssertEqual(drawnCellHeight(viewHeight: 460, drawnRows: 0, terminalRows: 23),
                       20, accuracy: 0.01)
        // Degenerate sizes must not divide by zero or return zero: a zero cell
        // turns one point of travel into an infinite number of rows.
        XCTAssertEqual(drawnCellHeight(viewHeight: 0, drawnRows: 0, terminalRows: 0), 1)
        XCTAssertGreaterThan(drawnCellHeight(viewHeight: 10, drawnRows: 1000, terminalRows: 0), 0)
    }

    func testOneBellIsOneNotification() {
        XCTAssertTrue(shouldNotify(bellSeq: 3, lastNotified: nil))    // never posted
        XCTAssertFalse(shouldNotify(bellSeq: 3, lastNotified: 3))     // already posted
        XCTAssertTrue(shouldNotify(bellSeq: 4, lastNotified: 3))      // rang again
        // Killed and recreated under the same name: the counter restarts, and
        // the predecessor's record must not silence the new session.
        XCTAssertTrue(shouldNotify(bellSeq: 1, lastNotified: 50))
        XCTAssertTrue(shouldNotify(bellSeq: 0, lastNotified: 50))
    }

    // MARK: - Parked sessions

    func testParkedSessionsAreHiddenFromBrowsingButStillSearchable() {
        let list = [session(["name": "Orion"]),
                    session(["name": "Umbra", "parked": true])]
        // Browsing: parking is what the user did to stop seeing it. A session
        // parked from the desk that still fills your pocket is not parked.
        XCTAssertEqual(filterSessions(list, scope: .all, query: "").map(\.name), ["Orion"])
        // Searching: parked is "not my working set", not "gone" — and hiding a
        // session you explicitly typed the name of just looks broken. Same rule
        // as hop's own switcher.
        XCTAssertEqual(filterSessions(list, scope: .all, query: "umb").map(\.name), ["Umbra"])
    }

    func testParkedSessionsDoNotRingThePhone() {
        let ringing = session(["name": "Umbra", "bellSeq": 5, "parked": true])
        let alsoRinging = session(["name": "Orion", "bellSeq": 5])
        let seen = ["Umbra": 0, "Orion": 0]
        let list = [HopSession(json: ["name": "Umbra", "bellSeq": 5, "parked": true],
                               seenBellSeq: seen)!,
                    HopSession(json: ["name": "Orion", "bellSeq": 5], seenBellSeq: seen)!]
        XCTAssertTrue(list[0].attention, "the parked one IS ringing")
        // ...but a notification from something deliberately hidden, which then
        // isn't in the list you open to find it, is the worst of both.
        XCTAssertEqual(alertable(list, openSession: nil).map(\.name), ["Orion"])
        _ = (ringing, alsoRinging)
    }

    func testArchivedIsParkedAndStopped() {
        // Archived sessions are parked too (the daemon sets both), so they
        // follow the same hiding rule; `archived` only says that opening one
        // resumes a stopped process rather than attaching to a running one.
        let s = session(["name": "Titan", "parked": true, "archived": true])
        XCTAssertTrue(s.parked)
        XCTAssertTrue(s.archived)
        XCTAssertFalse(session(["name": "Titan"]).archived)
    }

    func testJSONNumbersSurviveEitherForm() {
        // The hazard these helpers exist for: JSONSerialization hands back
        // NSNumber, and a straight cast to the WRONG one of Int/Double yields
        // nil — silently, so the value just becomes a default.
        XCTAssertEqual(jsonInt(NSNumber(value: 51)), 51)
        XCTAssertEqual(jsonInt(NSNumber(value: 51.0)), 51)
        XCTAssertEqual(jsonInt(Double(51)), 51)
        XCTAssertEqual(jsonInt(Int(51)), 51)
        XCTAssertNil(jsonInt("51"))          // a string is not a number
        XCTAssertNil(jsonInt(nil))

        XCTAssertEqual(jsonDouble(NSNumber(value: 12)), 12)
        XCTAssertEqual(jsonDouble(Int(12)), 12)
        XCTAssertEqual(jsonDouble(12.5), 12.5)
        XCTAssertNil(jsonDouble("12.5"))
    }

    func testBellSeqFromAPushSurvives() {
        // The APNs case specifically: a bell counter decoded from a push
        // arrives as NSNumber, and losing it means marking the session seen at
        // 0 — so answering a notification would leave the dot and the badge
        // exactly where they were.
        let fromPush: [String: Any] = ["session": "Orion", "bellSeq": NSNumber(value: 42)]
        XCTAssertEqual(jsonInt(fromPush["bellSeq"]), 42)
    }

    func testNotificationBodySkipsThePromptNotTheMessage() {
        // The measured case: printf output, then the prompt returns. The body
        // must be what the session SAID, not where it said it.
        XCTAssertEqual(notificationLine(from:
            "answer me \njianzhou@MED-GEN-ML-15 hop2 %"), "answer me")
        // A claude question is the last line and must survive untouched.
        XCTAssertEqual(notificationLine(from:
            "2. Resume full session\nEnter to confirm · Esc to cancel"),
            "Enter to confirm · Esc to cancel")
        // "CPU 97%" ends in % but is not a prompt — no user@host shape.
        XCTAssertEqual(notificationLine(from: "build ok\nCPU 97%"), "CPU 97%")
        // A bare composer line is a prompt.
        XCTAssertEqual(notificationLine(from: "done here\n❯"), "done here")
        // All prompts: better a prompt than an empty notification.
        XCTAssertEqual(notificationLine(from: "jian@host dir %"), "jian@host dir %")
        XCTAssertNil(notificationLine(from: "  \n a "))
    }

    func testSwitcherMenuMatchesTheParkedRules() {
        let seen: [String: Int] = [:]
        func mk(_ json: [String: Any]) -> HopSession { HopSession(json: json, seenBellSeq: seen)! }
        let sessions = [
            mk(["name": "here", "live": true]),
            mk(["name": "other", "live": true]),
            mk(["name": "napping", "live": true, "parked": true]),
            mk(["name": "web", "live": true, "type": "port"]),
            mk(["name": "dead", "live": false]),
        ]
        // Parked is "not my working set" — the same rule that hides it from
        // browsing and silences its bells. The switcher offering it anyway
        // made the rule mean different things in different places.
        XCTAssertEqual(switcherCandidates(sessions, excluding: "here").map(\.name),
                       ["other"])
        // The cap is a cap.
        let many = (0..<20).map { mk(["name": "s\($0)", "live": true]) }
        XCTAssertEqual(switcherCandidates(many, excluding: "none").count, 12)
    }

    func testFitFontSizeMapsColumnsToPoints() {
        // 12pt font, 7.2pt cells, 402pt view: 51 cols fit naturally. Fitting
        // 90 columns needs cells of 402/90 = 4.47pt → about 7.4pt type.
        let f = fitFontSize(base: 12, baseCellWidth: 7.2, viewWidth: 402, gridCols: 90)
        XCTAssertEqual(f, 12 * (402.0/90.0) / 7.2, accuracy: 0.01)
        // Never grows past the user's chosen size…
        XCTAssertEqual(fitFontSize(base: 12, baseCellWidth: 7.2, viewWidth: 402, gridCols: 40), 12)
        // …and never shrinks below the readability floor: 500 columns would
        // want sub-pixel glyphs, which is a texture, not text.
        XCTAssertEqual(fitFontSize(base: 12, baseCellWidth: 7.2, viewWidth: 402, gridCols: 500), 4)
        // Degenerate inputs change nothing.
        XCTAssertEqual(fitFontSize(base: 12, baseCellWidth: 0, viewWidth: 402, gridCols: 90), 12)
    }

    func testBackspaceRepeatsBecauseNothingElseCan() {
        XCTAssertEqual(AccessoryKey.backspace.sequence, "\u{7f}")
        // Removed once on the belief the system delete repeats on hardware.
        // It does not — the observation that retired this key was made on a
        // build where this key sat one row above the system delete. Hold-to-
        // delete vanished the release after. This test is the tombstone.
        XCTAssertTrue(AccessoryKey.backspace.repeats)
        XCTAssertFalse(AccessoryKey.ctrlC.repeats)
        XCTAssertFalse(AccessoryKey.paste.repeats)
    }

    // MARK: tile typography

    func testTileTypeScalesWhenItFitsLegibly() {
        // 40 columns across 174pt wants 174/40/0.6 = 7.25pt — above the floor,
        // so the whole screen renders untouched.
        let r = TileTypography.window(text: "a\nb\nc", cols: 40, width: 174, height: 160)
        XCTAssertEqual(r.text, "a\nb\nc")
        XCTAssertEqual(r.pt, 174.0 / 40.0 / 0.6, accuracy: 0.001)
    }

    func testTileTypeHoldsTheFloorAndWindowsTheBottom() {
        // 90 columns would need 3.2pt — illegible. The floor holds and the
        // tile shows the LAST rows that fit instead: 160pt / (7 × 1.19) = 19.
        let lines = (1...44).map { "row\($0)" }
        let r = TileTypography.window(text: lines.joined(separator: "\n"),
                                      cols: 90, width: 174, height: 160)
        XCTAssertEqual(r.pt, TileTypography.floorPt)
        let out = r.text.split(separator: "\n")
        XCTAssertEqual(out.count, 19)
        XCTAssertEqual(out.last, "row44")     // live edge kept, history dropped
        XCTAssertEqual(out.first, "row26")
    }

    func testBioLockLocksOnBackgroundOnly() {
        // .inactive fires for the app-switcher flash, permission alerts and
        // notification pulls — locking there is churn, not protection.
        XCTAssertTrue(BioLock.shouldLock(enabled: true, phase: .background))
        XCTAssertFalse(BioLock.shouldLock(enabled: true, phase: .inactive))
        XCTAssertFalse(BioLock.shouldLock(enabled: true, phase: .active))
        // Off means off, in every phase.
        XCTAssertFalse(BioLock.shouldLock(enabled: false, phase: .background))
    }

    func testClickSequenceIsPressAndRelease() {
        XCTAssertEqual(clickSequence(col: 12, row: 40),
                       "\u{1b}[<0;12;40M\u{1b}[<0;12;40m")
        XCTAssertEqual(clickSequence(col: 0, row: -3),
                       "\u{1b}[<0;1;1M\u{1b}[<0;1;1m", "clamped to the grid")
    }

    func testCtrlComboMasksLikeTheArmedPath() {
        XCTAssertEqual(AccessoryKey.ctrlCombo("a").sequence, "\u{01}")
        XCTAssertEqual(AccessoryKey.ctrlCombo("r").sequence, "\u{12}")
        XCTAssertEqual(AccessoryKey.ctrlCombo("l").sequence, "\u{0c}")
        XCTAssertEqual(AccessoryKey.ctrlCombo("z").sequence, "\u{1a}")
        XCTAssertEqual(AccessoryKey.ctrlCombo("C").sequence, "\u{03}",
                       "case-insensitive, same as holding shift at a real keyboard")
        XCTAssertNil(AccessoryKey.ctrlCombo("1").sequence, "non-letters send nothing")
        XCTAssertFalse(AccessoryKey.ctrlCombo("c").repeats, "a repeating ^C is destructive")
    }

    func testFleetStatusLineSpeaksLikeASentence() {
        XCTAssertEqual(fleetStatusLine(wanting: 0, total: 0), "No sessions running.")
        XCTAssertEqual(fleetStatusLine(wanting: 0, total: 1),
                       "1 session running, nothing waiting on you.")
        XCTAssertEqual(fleetStatusLine(wanting: 1, total: 19),
                       "19 sessions running, 1 wants you.")
        XCTAssertEqual(fleetStatusLine(wanting: 3, total: 19),
                       "19 sessions running, 3 want you.")
    }

    /// The Shortcuts write-verbs, against the REAL daemon: NewSessionIntent
    /// creates a scratch session, ReplyToSessionIntent sends a line into it,
    /// and the daemon's own preview shows the text arrived. perform() is
    /// just a function — the whole intent body runs, not a mock of it.
    @MainActor
    func testWriteIntentsRoundTripAgainstTheDaemon() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HOP_DEV_TOKEN"] != nil,
                          "no daemon token in this environment")
        let model = AppModel.shared
        let scratch = "IntentProbe"

        var create = NewSessionIntent()
        create.name = scratch
        _ = try await create.perform()
        defer { Task { @MainActor in
            if let dead = byName(model, scratch) {
                _ = await model.killSession(dead)
            }
        } }
        await model.refreshSessions(silent: true)
        let made = byName(model, scratch)
        let entity = try XCTUnwrap(made.map {
            SessionEntity(id: $0.internalName, name: $0.name, tagline: "")
        }, "NewSessionIntent did not create the session")

        var reply = ReplyToSessionIntent()
        reply.session = entity
        reply.text = "echo intent-ok"
        _ = try await reply.perform()

        // The daemon's preview is the witness: poll until the sent line shows.
        var seen = false
        for _ in 0..<20 where !seen {
            try await Task.sleep(for: .milliseconds(500))
            seen = await previewText(of: entity.id)?.contains("intent-ok") ?? false
        }
        XCTAssertTrue(seen, "the reply never reached the session's screen")
    }

    /// Origin declaration (hop2 18f86ce): an undeclared Bearer-token caller
    /// now files sessions as AGENT. This app declares x-hop-actor: user on
    /// every write — so a session it creates over token auth must land
    /// createdBy=user. This test FAILS without the header on today's daemon.
    @MainActor
    func testAppCreatedSessionsDeclareHumanOrigin() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HOP_DEV_TOKEN"] != nil,
                          "no daemon token in this environment")
        let model = AppModel.shared
        let scratch = "OriginProbe"
        let created = await model.createSession(name: scratch, cwd: "/tmp")
        XCTAssertTrue(created, "create refused: \(model.actionError ?? "no error") — server \(model.normalizedServerURL)")
        defer { Task { @MainActor in
            if let s = byName(model, scratch) {
                _ = await model.killSession(s)
            }
        } }
        await model.refreshSessions(silent: true)
        let made = try XCTUnwrap(byName(model, scratch))
        XCTAssertEqual(made.createdBy, "user",
                       "a phone-created session filed as \(made.createdBy) — the actor declaration is broken")
    }

    func testFolderGroupingRendersJiansFilingVerbatim() {
        func f(_ id: String, _ name: String) -> HopFolder {
            HopFolder(json: ["id": id, "name": name])!
        }
        let folders = [f("f_1", "Research"), f("f_2", "Softwares")]
        let list = [
            session(["name": "a", "folderId": "f_2"]),
            session(["name": "b", "folderId": "f_1"]),
            session(["name": "c"]),
            session(["name": "d", "folderId": "f_gone"])   // deleted folder
        ]
        let groups = groupSessionsByFolder(list, folders: folders)
        XCTAssertEqual(groups.map(\.label), ["Research", "Softwares", "Unfiled"],
                       "daemon folder order, unfiled last")
        XCTAssertEqual(groups[0].rows.map(\.name), ["b"])
        XCTAssertEqual(groups[1].rows.map(\.name), ["a"])
        XCTAssertEqual(groups[2].rows.map(\.name), ["c", "d"],
                       "a dead folderId lands in Unfiled, never vanishes")
        // No folders at all: one flat unlabeled bucket, no "Unfiled" noise.
        let flat = groupSessionsByFolder(list, folders: [])
        XCTAssertEqual(flat.count, 1)
        XCTAssertEqual(flat[0].label, "")
    }

    /// Folders, against the real daemon: create one, file a scratch into
    /// it, the folderId round-trips on refresh, then unfile and delete —
    /// Jian's live folders are DATA and are never touched.
    @MainActor
    func testFolderMoveRoundTripsAgainstTheDaemon() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HOP_DEV_TOKEN"] != nil,
                          "no daemon token in this environment")
        let model = AppModel.shared
        let scratch = "FolderProbe"
        let folderName = "ProbeFolder"
        let created = await model.createSession(name: scratch, cwd: "/tmp")
        XCTAssertTrue(created, "create refused: \(model.actionError ?? "no error") — server \(model.normalizedServerURL)")
        defer { Task { @MainActor in
            if let s = byName(model, scratch) {
                _ = await model.killSession(s)
            }
            if let f = model.folders.first(where: { $0.name == folderName }) {
                _ = await model.deleteFolder(id: f.id)
            }
        } }
        let made = await model.createFolder(named: folderName)
        XCTAssertTrue(made, "folder create refused: \(model.actionError ?? "?")")
        let folder = try XCTUnwrap(model.folders.first { $0.name == folderName })
        let sid = try XCTUnwrap(byName(model, scratch)).internalName
        let moved = await model.moveSession(sid, toFolder: folder.id)
        XCTAssertTrue(moved)
        XCTAssertEqual(byName(model, scratch)?.folderId,
                       folder.id, "folderId must round-trip through refresh")
        let unfiled = await model.moveSession(sid, toFolder: nil)
        XCTAssertTrue(unfiled)
        XCTAssertNil(byName(model, scratch)?.folderId)
    }

    /// Origin refile (web parity: "Move to user/agent sessions"): a scratch
    /// created as user moves to agent and back, round-tripped through the
    /// live daemon's list.
    @MainActor
    func testOriginMoveRoundTripsAgainstTheDaemon() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HOP_DEV_TOKEN"] != nil,
                          "no daemon token in this environment")
        let model = AppModel.shared
        let scratch = "OriginMoveProbe"
        let created = await model.createSession(name: scratch, cwd: "/tmp")
        XCTAssertTrue(created, "create refused: \(model.actionError ?? "no error") — server \(model.normalizedServerURL)")
        defer { Task { @MainActor in
            if let s = byName(model, scratch) {
                _ = await model.killSession(s)
            }
        } }
        let sid = try XCTUnwrap(byName(model, scratch)).internalName
        let moved = await model.setOrigin(sid, createdBy: "agent")
        XCTAssertTrue(moved, "origin move refused: \(model.actionError ?? "?")")
        XCTAssertEqual(byName(model, scratch)?.createdBy,
                       "agent")
        let back = await model.setOrigin(sid, createdBy: "user")
        XCTAssertTrue(back)
        XCTAssertEqual(byName(model, scratch)?.createdBy,
                       "user")
    }

    /// Fork, against the real daemon: fork a scratch, the fork exists with
    /// the "-fork" name and the SAME cwd, and both die at teardown.
    @MainActor
    func testForkSessionRoundTripsAgainstTheDaemon() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HOP_DEV_TOKEN"] != nil,
                          "no daemon token in this environment")
        let model = AppModel.shared
        let scratch = "ForkProbe"
        let created = await model.createSession(name: scratch, cwd: "/tmp")
        XCTAssertTrue(created, "create refused: \(model.actionError ?? "no error") — server \(model.normalizedServerURL)")
        await model.refreshSessions(silent: true)
        defer { Task { @MainActor in
            for name in [scratch, scratch + "-fork"] {
                if let s = byName(model, name) {
                    _ = await model.killSession(s)
                }
            }
            await model.refreshSessions(silent: true)
        } }

        // Fork by the INTERNAL name the daemon minted, not the display name
        // the fixture chose.
        let src = try XCTUnwrap(byName(model, scratch), "scratch never appeared in the list")
        let fork = await model.forkSession(src.internalName)
        XCTAssertNotNil(fork, "fork refused: \(model.actionError ?? "no error")")
        guard let fork else { return }
        // The daemon mints an opaque internal id for a fork (s_…); its
        // DISPLAY name says what it is.
        let made = model.sessions.first { $0.internalName == fork }
        XCTAssertNotNil(made, "fork not in the refreshed list")
        XCTAssertTrue(made?.name.contains("\(scratch)-fork") == true,
                      "fork name unexpected: \(made?.name ?? fork)")
        XCTAssertEqual(made?.cwd, "/tmp", "fork must inherit the source cwd")
    }

    /// A fixture picks a DISPLAY name; the daemon mints an opaque internal
    /// name for it (s_…). Every lookup goes through here rather than
    /// assuming the two coincide — they stopped coinciding, and thirteen
    /// live-daemon tests broke at once, all "Session not found".
    @MainActor
    private func byName(_ model: AppModel, _ name: String) -> HopSession? {
        model.sessions.first { $0.internalName == name || $0.name == name }
    }

    @MainActor
    private func previewText(of internalName: String) async -> String? {
        let model = AppModel.shared
        guard var comps = model.baseURL
            .map({ $0.appendingPathComponent("api/sessions/preview") })
            .flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }) else { return nil }
        comps.queryItems = [.init(name: "name", value: internalName)]
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url)
        if let t = model.accessToken { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["text"] as? String
    }

    // Transliterated from hay/apps/web/test/optimisticEcho.test.ts — the
    // model is a PORT, so its proof travels with it.
    func testOptimisticEchoConsumesItsOwnEcho() {
        var echo = OptimisticEcho()
        XCTAssertEqual(echo.onInput("hello", enabled: true), "hello")
        XCTAssertEqual(echo.reconcileOutput("hello"), "")
        XCTAssertEqual(echo.pendingText, "")
    }

    func testOptimisticEchoHandlesPartialChunks() {
        var echo = OptimisticEcho()
        _ = echo.onInput("abc", enabled: true)
        XCTAssertEqual(echo.reconcileOutput("ab"), "")
        XCTAssertEqual(echo.reconcileOutput("cX"), "X")
    }

    func testOptimisticEchoFiltersNonPrintableInput() {
        var echo = OptimisticEcho()
        XCTAssertEqual(echo.onInput("\u{1b}[A", enabled: true), "")
        XCTAssertEqual(echo.pendingText, "")
        XCTAssertEqual(echo.onInput("x", enabled: false), "", "disabled echoes nothing")
    }

    func testOptimisticEchoExpiresPending() {
        var time: TimeInterval = 0
        var echo = OptimisticEcho(maxPendingMs: 10, now: { time })
        _ = echo.onInput("abc", enabled: true)
        time = 20
        XCTAssertEqual(echo.reconcileOutput("XYZ"), "XYZ")
        XCTAssertEqual(echo.pendingText, "")
    }

    func testOptimisticEchoPassesRedrawsUntouchedAndDropsPending() {
        var echo = OptimisticEcho(now: { 1000 })
        _ = echo.onInput("e", enabled: true)
        // Claude-Code-style composer repaint: erase + cursor moves + text.
        let redraw = "\u{1b}[2K\u{1b}[1A\u{1b}[G> some earlier text e more\u{1b}[B"
        XCTAssertEqual(echo.reconcileOutput(redraw), redraw)
        XCTAssertEqual(echo.pendingText, "")
    }

    func testOptimisticEchoReconcilesCoalescedEchoesWithSGR() {
        var echo = OptimisticEcho(now: { 1000 })
        _ = echo.onInput("a", enabled: true)
        _ = echo.onInput("l", enabled: true)
        // The "alal"->"llllllalal" bug's fix: SGR is styling, not redraw.
        XCTAssertEqual(echo.reconcileOutput("\u{1b}[1mal\u{1b}[0m"), "\u{1b}[1m\u{1b}[0m")
        XCTAssertEqual(echo.pendingText, "")
    }

    func testOptimisticEchoStopsAtForeignPrintable() {
        var echo = OptimisticEcho(now: { 1000 })
        _ = echo.onInput("ab", enabled: true)
        // 'X' isn't the expected 'a': nothing consumed, output intact; the
        // second mismatch clears pending (two-strike rule).
        XCTAssertEqual(echo.reconcileOutput("XY"), "XY")
        XCTAssertEqual(echo.pendingText, "ab")
        XCTAssertEqual(echo.reconcileOutput("QR"), "QR")
        XCTAssertEqual(echo.pendingText, "")
    }

    func testFleetCacheRoundTripsThroughTheLiveParsers() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("fleet-cache-test.json")
        defer { FleetCache.delete(at: url) }
        let raw: [[String: Any]] = [
            ["internalName": "Meridian", "name": "nebula", "bellSeq": 7,
             "lastActivityAt": 1_700_000_000_000.0, "live": true],
            ["internalName": "Umbra", "name": "Umbra", "type": "port"]
        ]
        let screens: [String: [String: Any]] = [
            "Meridian": ["text": "$ make test\n ok", "cols": 51, "rows": 49,
                         "color": [[["t": "$ make test", "f": "#fff"]]]]
        ]
        FleetCache.save(.init(sessions: raw,
                              previews: ["Meridian": "make test ok"],
                              screens: screens), to: url)
        let back = try XCTUnwrap(FleetCache.load(from: url))
        // The point of raw JSON: the LIVE parsers run on the way out.
        let parsed = back.sessions.compactMap { HopSession(json: $0, seenBellSeq: ["Meridian": 5]) }
        XCTAssertEqual(parsed.count, 2)
        let m = try XCTUnwrap(parsed.first { $0.internalName == "Meridian" })
        XCTAssertEqual(m.name, "nebula")
        XCTAssertTrue(m.attention, "attention recomputes against CURRENT markers, not cached state")
        XCTAssertEqual(back.previews["Meridian"], "make test ok")
        let sp = try XCTUnwrap(back.screens["Meridian"])
        XCTAssertEqual(sp["text"] as? String, "$ make test\n ok")
        XCTAssertFalse(TileInk.decode(sp["color"]).isEmpty, "color runs survive the round trip")
        // Corrupt file → nil, never a crash or a half-loaded wall.
        try Data("not json".utf8).write(to: url)
        XCTAssertNil(FleetCache.load(from: url))
    }

    func testHopBoardReachesAllPrintableASCII() {
        // A terminal keyboard with an unreachable | or backtick is a desk
        // you must walk back to. Every printable ASCII char, via some plane.
        let reachable = HopBoardLayout.reachable
        for code in UInt8(0x20)...0x7e {
            let ch = Character(UnicodeScalar(code))
            XCTAssertTrue(reachable.contains(ch),
                          "'\(ch)' (0x\(String(code, radix: 16))) unreachable on the hop keyboard")
        }
        // And the planes never wrap a row past ten keys — a phone's width.
        for plane in [HopBoardLayout.letters, HopBoardLayout.numbers, HopBoardLayout.symbols] {
            for row in plane { XCTAssertLessThanOrEqual(row.count, 10) }
        }
    }

    func testRenamesNeverBreakIdentity() {
        // Renames are an intentional hop mechanism (Jian, 2026-07-29): the
        // daemon reassigns DISPLAY names freely (Meridian shows "nebula");
        // identity is internalName. This pins the discipline the audit
        // found: markers keyed by internalName survive any display rename.
        let renamed = session(["internalName": "Meridian", "name": "nebula",
                               "bellSeq": 7], seen: ["Meridian": 5])
        XCTAssertTrue(renamed.attention,
                      "a bell must ring through a display rename")
        let quiet = session(["internalName": "Meridian", "name": "totally-new",
                             "bellSeq": 5], seen: ["Meridian": 5])
        XCTAssertFalse(quiet.attention,
                       "a rename alone must not re-ring an already-seen bell")
        // And a marker keyed by the DISPLAY name must not match — display
        // names are labels other sessions can inherit tomorrow.
        let wrongKey = session(["internalName": "Meridian", "name": "nebula",
                                "bellSeq": 7], seen: ["nebula": 5])
        XCTAssertFalse(wrongKey.attention,
                       "display-name markers must be dead keys")
    }

    @MainActor
    func testKBLogRingCapsAndTails() {
        for i in 0..<100 { KBLog.record("event \(i)") }
        let dump = KBLog.dump(last: 40)
        XCTAssertTrue(dump.contains("event 99"), "newest line must survive")
        XCTAssertFalse(dump.contains("event 59 "), "dump keeps only the tail")
        XCTAssertEqual(dump.split(separator: "\n").count, 40)
        XCTAssertTrue(dump.split(separator: "\n").allSatisfy { $0.contains("t+") },
                      "every line is timestamped")
    }

    func testHandoffURLIsTheWebDeepLink() {
        // The PATH form, not ?room=: the daemon serves the hub at / and
        // ignores the query — device-tested by Jian, the query form opened
        // the hub and went nowhere.
        XCTAssertEqual(handoffURL(server: "https://hop.zhoulab.io",
                                  internalName: "Meridian")?.absoluteString,
                       "https://hop.zhoulab.io/s/Meridian/")
        // Session names are user text — the escaping is the point (and a /
        // in a name must NOT become a path separator).
        XCTAssertEqual(handoffURL(server: "https://hop.zhoulab.io",
                                  internalName: "my session")?.absoluteString,
                       "https://hop.zhoulab.io/s/my%20session/")
        XCTAssertEqual(handoffURL(server: "https://hop.zhoulab.io",
                                  internalName: "a/b")?.absoluteString,
                       "https://hop.zhoulab.io/s/a%2Fb/")
        // A schemeless or hostless server must produce nothing rather than a
        // relative URL Safari can't open (the cookie-seed wipeout's cousin).
        XCTAssertNil(handoffURL(server: "not a url", internalName: "x"))
        XCTAssertNil(handoffURL(server: "https://hop.zhoulab.io", internalName: ""))
    }

    func testCopyableScreenStripsThePadding() {
        // Grid padding: every line padded to cols, quiet tail is blank rows.
        XCTAssertEqual(copyableScreen("$ ls   \n a.txt  \n       \n       "),
                       "$ ls\n a.txt")
        // Leading whitespace is CONTENT (indentation); only trailing goes.
        XCTAssertEqual(copyableScreen("  indented   "), "  indented")
        // Interior blank lines survive — only the tail is padding.
        XCTAssertEqual(copyableScreen("a\n\nb\n\n"), "a\n\nb")
        // Nothing worth copying hides the menu item.
        XCTAssertNil(copyableScreen(nil))
        XCTAssertNil(copyableScreen("   \n   "))
    }

    func testFleetSummaryFullAndCompactAgreeOnTheFacts() {
        // Quiet fleet, everything visible.
        XCTAssertEqual(fleetSummaryLine(shown: 21, total: 21, wanting: 0,
                                        hiddenWanting: 0, parked: 0),
                       "21 sessions · nothing waiting on you")
        XCTAssertEqual(fleetSummaryCompact(shown: 21, total: 21, wanting: 0,
                                           hiddenWanting: 0, parked: 0),
                       "21 · quiet")
        // Filtered scope + parked note.
        XCTAssertEqual(fleetSummaryLine(shown: 18, total: 21, wanting: 0,
                                        hiddenWanting: 0, parked: 1),
                       "18 of 21 · nothing waiting on you · 1 parked")
        XCTAssertEqual(fleetSummaryCompact(shown: 18, total: 21, wanting: 0,
                                           hiddenWanting: 0, parked: 1),
                       "18/21 · quiet · 1 parked")
        // Attention, with one wanter outside the visible rows.
        XCTAssertEqual(fleetSummaryLine(shown: 18, total: 21, wanting: 2,
                                        hiddenWanting: 1, parked: 0),
                       "18 of 21 · 2 want you (1 not shown here)")
        XCTAssertEqual(fleetSummaryCompact(shown: 18, total: 21, wanting: 2,
                                           hiddenWanting: 1, parked: 0),
                       "18/21 · 2 want you (+1)")
        // Singular agreement survives compaction.
        XCTAssertEqual(fleetSummaryCompact(shown: 1, total: 1, wanting: 1,
                                           hiddenWanting: 0, parked: 0),
                       "1 · 1 wants you")
    }

    func testSpotlightEntriesShapeAndExclusions() {
        func s(_ name: String, tagline: String = "", cwd: String = "",
               port: Bool = false) -> HopSession {
            HopSession(json: ["internalName": name, "name": name, "live": true,
                              "type": port ? "port" : "terminal",
                              "tagline": tagline, "cwd": cwd], seenBellSeq: [:])!
        }
        let entries = spotlightEntries([
            s("Orion", tagline: "Improving the switcher"),
            s("bare", cwd: "/Users/x/Code/hop2"),
            s("prt", port: true),
        ])
        XCTAssertEqual(entries.map(\.id), ["Orion", "bare"], "ports never index")
        XCTAssertEqual(entries[0].description, "Improving the switcher")
        XCTAssertEqual(entries[1].description, projectKey("/Users/x/Code/hop2"),
                       "cwd stands in when there is no tagline")
    }

    func testScreenPreviewEqualityGatesTheStoreWrite() {
        let rows = TileInk.decode([[["t": "x", "f": "#ff0000"]]])
        let a = ScreenPreview(text: "same", cols: 80, rows: 24, colorRows: rows)
        let b = ScreenPreview(text: "same", cols: 80, rows: 24, colorRows: rows)
        XCTAssertEqual(a, b, "identical screens must compare equal, or the skip never fires")
        let c = ScreenPreview(text: "same", cols: 80, rows: 24,
                              colorRows: TileInk.decode([[["t": "x", "f": "#00ff00"]]]))
        XCTAssertNotEqual(a, c, "a colour-only change must still invalidate")
    }

    func testHighlightMatchesLightsEveryHitAndKeepsTheText() {
        let out = highlightMatches(in: "Error in hopper: hop failed", query: "hop")
        XCTAssertEqual(String(out.characters), "Error in hopper: hop failed",
                       "highlighting must never alter the text")
        // Two hits ("hopper", "hop"), each its own styled run.
        let styled = out.runs.filter { $0.foregroundColor != nil }.count
        XCTAssertEqual(styled, 2)
        // Case-insensitive, and an empty query styles nothing.
        XCTAssertEqual(highlightMatches(in: "HOP", query: "hop").runs
            .filter { $0.foregroundColor != nil }.count, 1)
        XCTAssertTrue(highlightMatches(in: "text", query: "  ").runs
            .allSatisfy { $0.foregroundColor == nil })
    }

    func testAgentPhaseParsesTheDaemonsVerdict() {
        let seen: [String: Int] = ["Aurora": 3]
        func mk(_ extra: [String: Any]) -> HopSession {
            var j: [String: Any] = ["name": "Aurora", "bellSeq": 3]
            for (k, v) in extra { j[k] = v }
            return HopSession(json: j, seenBellSeq: seen)!
        }
        XCTAssertEqual(mk(["agentPhase": "working", "turnSeen": true]).phase, .working)
        XCTAssertEqual(mk(["agentPhase": "done", "turnSeen": false]).phase, .doneUnread)
        XCTAssertEqual(mk(["agentPhase": "done", "turnSeen": true]).phase, .doneRead)
        // A daemon that omits the fields (older, or a plain shell): no phase, liveness colours.
        XCTAssertNil(mk([:]).phase)
        XCTAssertNil(mk(["agentPhase": NSNull()]).phase)
        XCTAssertNil(phaseTint(nil))
        XCTAssertNotNil(phaseTint(.working))
        XCTAssertTrue(sessionSpokenSummary(mk(["agentPhase": "done", "turnSeen": false])).contains("not yet read"))
    }

    func testSessionBusyToleratesBothUnitsAndExpires() {
        let nowS = 1_785_226_000.0
        // Milliseconds (what the daemon actually sends) and seconds both work:
        // a unit isn't something to trust across a protocol boundary.
        XCTAssertTrue(sessionBusy(lastActivityAt: (nowS - 3) * 1000, now: nowS))
        XCTAssertTrue(sessionBusy(lastActivityAt: nowS - 3, now: nowS))
        // Quiet for longer than the window → not busy; zero → never busy.
        XCTAssertFalse(sessionBusy(lastActivityAt: (nowS - 30) * 1000, now: nowS))
        XCTAssertFalse(sessionBusy(lastActivityAt: 0, now: nowS))
    }

    func testRecentProjectsDedupesByProjectMostRecentFirst() {
        func s(_ name: String, cwd: String, at: Double, port: Bool = false) -> HopSession {
            HopSession(json: ["internalName": name, "name": name, "live": true,
                              "type": port ? "port" : "terminal",
                              "cwd": cwd, "lastActivityAt": at], seenBellSeq: [:])!
        }
        let fleet = [
            s("old", cwd: "/Users/x/Code/hop2/hay", at: 10),
            s("new", cwd: "/Users/x/Code/hop2", at: 99),        // same project, newer
            s("ios", cwd: "/Users/x/Code/hop-ios", at: 50),
            s("prt", cwd: "/Users/x/Code/elsewhere", at: 98, port: true),
        ]
        let projects = recentProjects(fleet)
        XCTAssertEqual(projects.map(\.path),
                       ["/Users/x/Code/hop2", "/Users/x/Code/hop-ios"],
                       "one entry per project, newest session's path wins, ports excluded")
        XCTAssertEqual(projects.first?.label, projectKey("/Users/x/Code/hop2"))
    }

    func testNeighborSessionWrapsAndRefusesToGuess() {
        func s(_ name: String, live: Bool = true) -> HopSession {
            HopSession(json: ["internalName": name, "name": name,
                              "live": live, "type": "terminal"], seenBellSeq: [:])!
        }
        let fleet = [s("a"), s("b"), s("c")]
        XCTAssertEqual(neighborSession(fleet, of: "a", step: 1)?.internalName, "b")
        XCTAssertEqual(neighborSession(fleet, of: "c", step: 1)?.internalName, "a", "wraps forward")
        XCTAssertEqual(neighborSession(fleet, of: "a", step: -1)?.internalName, "c", "wraps back")
        // Nowhere to go: lone session, or a current that already left the
        // fleet — a stale swipe must not jump somewhere random.
        XCTAssertNil(neighborSession([s("a")], of: "a", step: 1))
        XCTAssertNil(neighborSession(fleet, of: "ghost", step: 1))
        // Dead sessions are not stops on the ring.
        XCTAssertEqual(neighborSession([s("a"), s("dead", live: false), s("c")],
                                       of: "a", step: 1)?.internalName, "c")
    }

    func testNeighborSessionWalksByRecencyNotListOrder() {
        // The swipe is "between most recent sessions" (Jian): one flick from
        // the busiest session lands on the second-busiest, wherever the
        // daemon happened to place it in the list.
        func s(_ name: String, at: Double) -> HopSession {
            HopSession(json: ["internalName": name, "name": name, "live": true,
                              "type": "terminal", "lastActivityAt": at],
                       seenBellSeq: [:])!
        }
        let fleet = [s("idle", at: 10), s("busy", at: 99), s("mid", at: 50)]
        XCTAssertEqual(neighborSession(fleet, of: "busy", step: 1)?.internalName, "mid")
        XCTAssertEqual(neighborSession(fleet, of: "mid", step: 1)?.internalName, "idle")
        XCTAssertEqual(neighborSession(fleet, of: "busy", step: -1)?.internalName, "idle",
                       "backwards wraps to the ring's far end")
    }

    func testMeaningfulTailIndicesAgreeWithTheStringVersion() {
        // The indices are the contract between the plain screen and its
        // colour report: mapping them back must reproduce meaningfulTail.
        let screen = "── chrome ──\n  real output here  \n❯\nanother line\nbypass permissions on\nfinal thought"
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let viaIndices = AppModel.meaningfulTailIndices(of: screen, lines: 3)
            .map { lines[$0].trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
        XCTAssertEqual(viaIndices, AppModel.meaningfulTail(of: screen, lines: 3))
        XCTAssertEqual(viaIndices, "real output here\nanother line\nfinal thought")
    }

    func testTileInkTrimsRunsAtRunGranularity() {
        let runs = TileInk.decode([[
            ["t": "    "], ["t": "  lead", "f": "#ff0000"], ["t": "tail  ", "f": "#00ff00"], ["t": "   "],
        ]])[0]
        let t = TileInk.trimmed(runs)
        XCTAssertEqual(t.count, 2)
        XCTAssertEqual(t[0].t, "lead")
        XCTAssertEqual(t[0].f, "#ff0000", "styling survives the cut")
        XCTAssertEqual(t[1].t, "tail")
        // A row that is nothing but space disappears entirely.
        XCTAssertTrue(TileInk.trimmed(TileInk.decode([[["t": "   "], ["t": " "]]])[0]).isEmpty)
    }

    func testTileInkSnippetPicksTheMeaningfulRows() {
        let text = "╭──────────────╮\ncolored output\n❯\nplain fallback row"
        let color: [[[String: Any]]] = [
            [["t": "╭──────────────╮"]],
            [["t": "colored output", "f": "#aabbcc"]],
            [["t": "❯"]],
            [],                                  // no colour for the last row
        ]
        let screen = ScreenPreview(text: text, cols: 80, rows: 4,
                                   colorRows: TileInk.decode(color))
        let snip = TileInk.snippet(screen, lines: 3)
        XCTAssertEqual(String(snip!.characters), "colored output\nplain fallback row")
        // No colour report at all → nil, so the caller uses the plain path.
        let bare = ScreenPreview(text: text, cols: 80, rows: 4, colorRows: [])
        XCTAssertNil(TileInk.snippet(bare, lines: 3))
    }

    func testTileInkDecodesRunsAndTolneratesJunk() {
        let rows = TileInk.decode([
            [["t": "hi", "f": "#ffcc00", "o": 1], ["t": " there", "i": 1]],
            [],
            [["notext": true]],
        ])
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0].count, 2)
        XCTAssertEqual(rows[0][0].t, "hi")
        XCTAssertEqual(rows[0][0].f, "#ffcc00")
        XCTAssertTrue(rows[0][0].o)
        XCTAssertFalse(rows[0][0].i)
        XCTAssertNil(rows[0][1].f)
        XCTAssertTrue(rows[0][1].i, "inverse flag survives decoding")
        XCTAssertTrue(rows[1].isEmpty)
        XCTAssertTrue(rows[2].isEmpty, "a run without text is dropped, not crashed on")
        // Absent or malformed field → empty, which means "plain render".
        XCTAssertTrue(TileInk.decode(nil).isEmpty)
        XCTAssertTrue(TileInk.decode("nope").isEmpty)
    }

    func testTileInkStylesTheSameWindowThePlainRenderShows() {
        // Colour report covers row 0 only; the window asks for rows 1..<3.
        // Row 1 must fall back to the plain line, row 2 to empty — never a
        // crash, never rows the plain render wouldn't show.
        let rows = TileInk.decode([[["t": "row0", "f": "#ff0000"]], [], []])
        let out = TileInk.attributed(rows: rows, lines: ["row0", "row1", "row2"],
                                     range: 1..<3)
        XCTAssertEqual(String(out.characters), "row1\nrow2")
    }

    func testAppTintSeparatesAppsAndDefaultsNeutral() {
        XCTAssertEqual(appTint("claude"), appTint("CLAUDE"))
        XCTAssertNotEqual(appTint("claude"), appTint("vim"))
        XCTAssertNotEqual(appTint("vim"), appTint("somethingelse"))
        XCTAssertEqual(appTint("unknown-app"), appTint("another-unknown"))
    }

    // MARK: - linkHit (tap-on-link)

    private func joined(_ rows: [String], cols: Int) -> String {
        rows.map { $0.padding(toLength: cols, withPad: " ", startingAt: 0) }.joined()
    }

    func testTapInsideAUrlHitsIt() {
        let rows = ["View: https://hop.example/a.pdf", "$ "]
        let j = joined(rows, cols: 40)
        // Offset on the 'h' of https (row 0, col 6).
        XCTAssertEqual(linkHit(atOffset: 6, in: j), "https://hop.example/a.pdf")
    }

    func testTapOnPlainTextMisses() {
        let rows = ["View: https://hop.example/a.pdf", "$ "]
        let j = joined(rows, cols: 40)
        XCTAssertNil(linkHit(atOffset: 2, in: j), "tap on 'View:' is not a tap on the URL")
        XCTAssertNil(linkHit(atOffset: 41, in: j), "the prompt row has no link")
    }

    func testWrappedUrlConnectsAcrossRows() {
        // The demo case verbatim: a served artifact URL wider than the grid.
        // The first row is FULL (that is what wrapping means), so the joined
        // string carries the URL through the boundary.
        let cols = 30
        let url = "https://hop.example/assets/view/demo/hop-demo.html"
        let line = "View: " + url                     // 56 chars, wraps at 30
        let row0 = String(line.prefix(cols))
        let row1 = String(line.dropFirst(cols))
        let j = joined([row0, row1], cols: cols)
        // Tap on the SECOND row, middle of the continuation.
        XCTAssertEqual(linkHit(atOffset: cols + 5, in: j), url)
        // And on the first row, inside the URL's start.
        XCTAssertEqual(linkHit(atOffset: 8, in: j), url)
    }

    /// Claude renders under bullets, so a URL that wraps at the right edge
    /// comes back INDENTED on the next row. The indent used to terminate the
    /// match: tapping the first half opened a truncated link and tapping the
    /// second half (no scheme there) found nothing (Jian: "tapping a
    /// multiline url seems to break"). Both halves must resolve to the whole.
    func testIndentedWrappedUrlResolvesFromEitherHalf() {
        let cols = 30
        let url = "https://hop.example/assets/view/demo/hop-demo.html"
        // "  ⏺ " style prefix, then the URL fills the row to its last column,
        // and the continuation is indented by the same 4 spaces.
        let prefix = "    "
        let first = prefix + url                        // wraps at 30
        let row0 = String(first.prefix(cols))          // full to the edge
        let rest = String(first.dropFirst(cols))
        let row1 = prefix + rest                       // indented continuation
        let pad = { (s: String) in s.padding(toLength: cols, withPad: " ", startingAt: 0) }
        let rows = [pad(row0), pad(row1), pad("$ ")]
        // First half: inside the URL on row 0.
        XCTAssertEqual(linkHit(rows: rows, row: 0, col: 8), url)
        // Second half: on the continuation text, past the indent.
        XCTAssertEqual(linkHit(rows: rows, row: 1, col: prefix.count + 3), url)
        // Tapping the INDENT itself is not a tap on the link.
        XCTAssertNil(linkHit(rows: rows, row: 1, col: 1))
        // A row that merely starts indented after a full row is NOT a
        // continuation when it resumes with a non-URL glyph (a bullet — the
        // realistic neighbour under Claude's output). Known, accepted
        // limitation: a full-width URL ending on the very last column
        // followed by an indented WORD would fuse — it needs an exact-edge
        // coincidence, and the alternative was every indented wrap broken.
        let unrelated = [pad(row0), pad("    • next item"), pad("$ ")]
        XCTAssertEqual(linkHit(rows: unrelated, row: 0, col: 8),
                       String(row0.dropFirst(prefix.count)),
                       "an indented bullet row must not be fused onto the link")
    }

    // MARK: - keyboard protocol tracking (shift+enter gate)

    func testKittyPushEnablesAndPopDisables() {
        var m = RemoteModes()
        m.note("\u{1b}[>1u")
        XCTAssertTrue(m.kbdEnhanced, "kitty push should enable")
        m.note("\u{1b}[<u")
        XCTAssertFalse(m.kbdEnhanced, "kitty pop should disable")
    }

    func testModifyOtherKeysEnablesAndZeroDisables() {
        var m = RemoteModes()
        m.note("\u{1b}[>4;2m")
        XCTAssertTrue(m.kbdEnhanced, "modifyOtherKeys level 2 should enable")
        m.note("\u{1b}[>4;0m")
        XCTAssertFalse(m.kbdEnhanced, "level 0 should disable")
    }

    func testPopThenPushInsideOneChunkStaysOn() {
        // The web's NET-state rule: a re-render that pops and re-pushes
        // inside one chunk must not flicker the gate off.
        var m = RemoteModes()
        m.note("\u{1b}[<u\u{1b}[>1u")
        XCTAssertTrue(m.kbdEnhanced)
    }

    func testMouseModeChunksDoNotTouchTheKeyboardGate() {
        var m = RemoteModes()
        m.note("\u{1b}[?1049h\u{1b}[?1000h")
        XCTAssertFalse(m.kbdEnhanced)
        XCTAssertTrue(m.altScreen)
    }

        // MARK: - letterboxOffset

    func testLetterboxIsZeroWhenTheGridFillsTheView() {
        // The normal case: we own the grid, so capacity == rows.
        XCTAssertEqual(letterboxOffset(viewHeight: 800, gridRows: 49, capacityRows: 49), 0)
    }

    func testLetterboxSplitsTheSlackEvenly() {
        // A desk's 24 rows on a phone that fits 48 at the scaled font: the
        // content covers half the height, so half the slack goes above.
        XCTAssertEqual(letterboxOffset(viewHeight: 800, gridRows: 24, capacityRows: 48), 200)
    }

    func testLetterboxIgnoresRoundingSlack() {
        // One row of difference out of fifty is rounding, not letterboxing —
        // nudging for it would jitter the terminal on every refit.
        XCTAssertEqual(letterboxOffset(viewHeight: 800, gridRows: 49, capacityRows: 50), 0)
    }

    func testLetterboxNeverMovesAGridBiggerThanTheView() {
        // Panning territory: more rows than fit. Centring would hide the top.
        XCTAssertEqual(letterboxOffset(viewHeight: 800, gridRows: 60, capacityRows: 40), 0)
    }

    // MARK: - ArtifactItem (a row in the Views list)

    func testViewRowLeadsWithTheTitleWhenThereIsOne() {
        let i = ArtifactItem(session: "Orion", name: "roc.png",
                             title: "ROC curve: new vs baseline",
                             path: "/view/Orion/roc.png/inline", isServer: false, bytes: 1, mtime: 0)
        XCTAssertEqual(i.label, "ROC curve: new vs baseline")
    }

    func testViewRowFallsBackToADecodedFilename() {
        // Manifest paths are percent-encoded; the row must not show %20.
        let i = ArtifactItem(session: "Orion", name: "run%20two.pdf", title: "",
                             path: "/view/Orion/run%20two.pdf/inline", isServer: false, bytes: 1, mtime: 0)
        XCTAssertEqual(i.label, "run two.pdf")
    }

    func testViewRowGlyphKnowsTheRenderableKinds() {
        let kinds = ["a.pdf": "doc.richtext", "b.png": "photo", "c.html": "safari",
                     "d.md": "doc.text", "e.mp4": "play.rectangle", "f.bin": "doc"]
        for (name, glyph) in kinds {
            let i = ArtifactItem(session: "s", name: name, title: "", path: "/p",
                                 isServer: false, bytes: 0, mtime: 0)
            XCTAssertEqual(i.glyph, glyph, "wrong glyph for \(name)")
        }
    }

    func testAProxiedServerRowLooksLikeADoorNotADocument() {
        let i = ArtifactItem(session: "Orion", name: "probe.html",
                             title: "probe — live server on port 8899",
                             path: "/s/Orion-probe/", isServer: true, bytes: 180, mtime: 0)
        XCTAssertEqual(i.glyph, "globe")
        XCTAssertEqual(i.label, "probe — live server on port 8899")
    }

    // MARK: - ViewSummary

    func testViewSummaryLeadsWithTheAgentsTitle() {
        let v = ViewSummary(json: ["count": 2, "latestAt": 1700.0,
                                   "latestTitle": "ROC curve: new vs baseline",
                                   "latestName": "roc.png", "latestPath": "/view/a/roc.png/inline"])
        XCTAssertEqual(v?.count, 2)
        XCTAssertEqual(v?.latestLabel, "ROC curve: new vs baseline")
    }

    func testViewSummaryFallsBackToTheFilename() {
        // Published without --title: the filename is all there is to show.
        let v = ViewSummary(json: ["count": 1, "latestAt": 1.0, "latestTitle": "",
                                   "latestName": "out.pdf", "latestPath": "/view/a/out.pdf/inline"])
        XCTAssertEqual(v?.latestLabel, "out.pdf")
    }

    func testViewSummaryIsAbsentForASessionThatPublishedNothing() {
        // The daemon omits the key entirely rather than sending a zero, and a
        // zero-count summary must not light a chip.
        XCTAssertNil(ViewSummary(json: nil))
        XCTAssertNil(ViewSummary(json: ["count": 0]))
    }

    // MARK: - scaledFit (the half-screen convict)

    func testStaleDrawnNumbersAreScaledToTheCurrentBounds() {
        // The Accessibility-fork trace, verbatim: 28 rows were measured in a
        // transient 344pt keyboard frame; the view settled at 572pt; reading
        // the record raw re-claimed 28 rows — half the screen. The measured
        // cell (344/28 ≈ 12.3pt) against 572pt says ~46: honest, and a hair
        // UNDER the true 47, which is letterbox, not an undrawable claim.
        let fit = scaledFit(bounds: CGSize(width: 398, height: 572),
                            measuredAt: CGSize(width: 398, height: 344),
                            drawnCols: 62, drawnRows: 28)
        XCTAssertEqual(fit?.cols, 62)
        XCTAssertEqual(fit?.rows, 46)
    }

    func testFreshDrawnNumbersPassThroughExactly() {
        // Measured here, at this size, at the natural font: SwiftTerm's own
        // numbers are ground truth and must not be re-derived (re-deriving is
        // how the analytic 80x50-vs-79x48 overclaim happened in build 325).
        let fit = scaledFit(bounds: CGSize(width: 398, height: 480),
                            measuredAt: CGSize(width: 398, height: 480),
                            drawnCols: 62, drawnRows: 40)
        XCTAssertEqual(fit?.cols, 62)
        XCTAssertEqual(fit?.rows, 40)
    }

    func testScaledFitWithNoMeasurementBaseUsesCurrentBounds() {
        // Before the first sizeChanged there is no measuredAt; the current
        // bounds are the only base there is.
        let fit = scaledFit(bounds: CGSize(width: 398, height: 480),
                            measuredAt: .zero, drawnCols: 62, drawnRows: 40)
        XCTAssertEqual(fit?.rows, 40)
    }

    func testEuropaTraceCapacityRestoresScrollingOverPanning() {
        // The day-after regression (Europa, 2026-08-15): the half-screen fix
        // claimed a healthy 62x46 grid, but pan-vs-scroll still compared it
        // to the raw drawn 62x28 from the dead 344pt viewport — "too big to
        // draw" — and pan mode swallowed claude's wheel gestures. Capacity
        // in CURRENT bounds says 46 rows fit, so the grid draws and scroll
        // stays scroll.
        let cap = scaledFit(bounds: CGSize(width: 398, height: 572),
                            measuredAt: CGSize(width: 398, height: 344),
                            drawnCols: 62, drawnRows: 28)
        XCTAssertNotNil(cap)
        XCTAssertGreaterThanOrEqual(cap!.rows, 46, "grid 62x46 must count as drawable")
        XCTAssertGreaterThanOrEqual(cap!.cols, 62)
    }

    func testFontMismatchedMeasurementRescalesToNatural() {
        // The 2026-08-18 half-height: a transient LARGE font measured 64x19
        // at the full 398x480 bounds (cell 25pt), then the font corrected to
        // the natural 10pt but no new sizeChanged fired. Rescaling by the
        // measurement's font (20pt) to natural (10pt) — ratio 0.5 — must
        // recover ~38 rows, not leave 19. measuredAt == bounds here, so the
        // ONLY thing that skips the "exact" shortcut is the font ratio.
        let fit = scaledFit(bounds: CGSize(width: 398, height: 480),
                            measuredAt: CGSize(width: 398, height: 480),
                            drawnCols: 64, drawnRows: 19, fontRatio: 0.5)
        XCTAssertNotNil(fit)
        XCTAssertGreaterThanOrEqual(fit!.rows, 36, "a font-mismatched 19-row measurement must rescale up")
        XCTAssertGreaterThanOrEqual(fit!.cols, 120)
    }

    func testFontMatchedMeasurementStaysExact() {
        // Ratio 1 (font unchanged since measurement): trust SwiftTerm's own
        // numbers verbatim — re-deriving is the analytic overclaim bug.
        let fit = scaledFit(bounds: CGSize(width: 398, height: 480),
                            measuredAt: CGSize(width: 398, height: 480),
                            drawnCols: 64, drawnRows: 40, fontRatio: 1)
        XCTAssertEqual(fit?.rows, 40)
        XCTAssertEqual(fit?.cols, 64)
    }

    // MARK: - the alt-buffer wake trap (SwiftTerm behavior, pinned)

    func testAltBufferSurvivesResetUnlessScrubbed() {
        // Documents the SwiftTerm chain behind "text mixed up after coming
        // back from background": resetToInitialState keeps the alt buffer
        // (clearAlt: false), and ?1049h re-entry "clears" it with
        // fillViewportRows, which early-returns when lines exist. If a
        // library upgrade fixes this upstream, this test says so and the
        // ED2 scrub in the snapshot handler can retire.
        let t = Terminal(delegate: MuteTerminalDelegate(), options: TerminalOptions(cols: 20, rows: 4))
        t.feed(text: "\u{1b}[?1049h")            // enter alt screen
        t.feed(text: "OLDTEXT")                    // pre-sleep content
        t.resetToInitialState()                    // the wake reset
        t.feed(text: "\u{1b}[?1049h")            // plain re-enter
        let stale = t.getLine(row: 0)?.translateToString(trimRight: true) ?? ""
        XCTAssertEqual(stale, "OLDTEXT",
                       "SwiftTerm now clears the alt buffer — the ED2 scrub can retire")
        // The workaround the snapshot handler ships: scrub on entry.
        t.resetToInitialState()
        t.feed(text: "\u{1b}[?1049h\u{1b}[2J\u{1b}[H")
        let scrubbed = t.getLine(row: 0)?.translateToString(trimRight: true) ?? ""
        XCTAssertEqual(scrubbed, "", "ED2+home must leave a clean canvas for the replay")
    }

    // MARK: - replayGrid

    func testReplayUsesThePtyGridNotTheLocalFit() {
        // THE HALF-HEIGHT / OVERLAPPING-PAGES BUG. The fit was measured with
        // the keyboard up (24 rows); the PTY is 48. Feeding the replay at the
        // fit writes a 48-row screen into a 24-row terminal — pages overlap,
        // and the session sits at half the height it should.
        let g = replayGrid(pinned: (cols: 80, rows: 48), fitted: (cols: 80, rows: 24))
        XCTAssertEqual(g?.rows, 48)
        XCTAssertEqual(g?.cols, 80)
    }

    func testReplayFallsBackToTheFitBeforeAnyServerNumber() {
        // First attach: no pin yet, so this screen's own measurement is the
        // only answer available.
        let g = replayGrid(pinned: nil, fitted: (cols: 52, rows: 26))
        XCTAssertEqual(g?.cols, 52)
        XCTAssertEqual(g?.rows, 26)
    }

    func testReplayIgnoresADegeneratePin() {
        // A (0,0) pin is not an answer — it must not beat a usable fit.
        let g = replayGrid(pinned: (cols: 0, rows: 0), fitted: (cols: 52, rows: 26))
        XCTAssertEqual(g?.rows, 26)
    }

    func testReplayHasNoAnswerWithoutEitherSize() {
        XCTAssertNil(replayGrid(pinned: nil, fitted: (cols: 0, rows: 0)))
    }

    // MARK: - resolveSessionName (hop2 e4bdd86 mirror)

    private func fleet(_ pairs: [(display: String, internal_: String)]) -> [HopSession] {
        pairs.map {
            HopSession(json: ["displayName": $0.display, "internalName": $0.internal_],
                       seenBellSeq: [:])!
        }
    }

    func testResolveExactInternalWinsOverEverything() {
        // A session whose DISPLAY name equals another's internal name must
        // not steal the address: internal-exact ranks first.
        let s = fleet([("Meridian", "orion"), ("orion", "nebula")])
        XCTAssertEqual(resolveSessionName("orion", in: s), "orion")
    }

    func testResolveExactDisplayResolvesToItsInternal() {
        let s = fleet([("Meridian", "room-7")])
        XCTAssertEqual(resolveSessionName("Meridian", in: s), "room-7")
    }

    func testResolveUniqueCaseFoldMatches() {
        let s = fleet([("Meridian", "Orion"), ("Umbra", "Nebula")])
        XCTAssertEqual(resolveSessionName("oRiOn", in: s), "Orion",
                       "unique internal fold should resolve")
        XCTAssertEqual(resolveSessionName("meridian", in: s), "Orion",
                       "unique display fold should resolve to the internal name")
    }

    func testResolveAmbiguousFoldResolvesToNothing() {
        // The daemon's rule: an ambiguous fold is a MISS, never a guess.
        let s = fleet([("A", "Titan"), ("B", "titan")])
        XCTAssertNil(resolveSessionName("TITAN", in: s))
        // Exact still works even while the fold is ambiguous.
        XCTAssertEqual(resolveSessionName("titan", in: s), "titan")
    }

    func testResolveUnknownNameMisses() {
        let s = fleet([("Meridian", "Orion")])
        XCTAssertNil(resolveSessionName("Vega", in: s))
    }

    func testTileTypeDropsTrailingBlanksBeforeHistory() {
        // A 44-row grid holding 6 rows of content: the blank tail is not
        // "recent activity", it is empty screen — trim it first so the window
        // is content, then keep whatever history still fits.
        let text = "one\ntwo\nthree\nfour\nfive\nsix" + String(repeating: "\n", count: 38)
        let r = TileTypography.window(text: text, cols: 90, width: 174, height: 160)
        XCTAssertEqual(r.text, "one\ntwo\nthree\nfour\nfive\nsix")
        XCTAssertEqual(r.pt, TileTypography.floorPt)
    }

    // MARK: following a server that moved

    func testFollowsOnlyWhenTheServerSaysItMoved() {
        // The daemon names a destination AND says we are not at it.
        XCTAssertEqual(
            AppModel.canonicalDestination(from: [
                "canonicalUrl": "https://me.hop.example.com", "isCanonical": false
            ]),
            "https://me.hop.example.com")

        // Already home: staying put must be the answer, or the app would
        // loop re-pointing itself at the address it is already using.
        XCTAssertNil(AppModel.canonicalDestination(from: [
            "canonicalUrl": "https://me.hop.example.com", "isCanonical": true
        ]))

        // A server with no canonical host configured never moves anyone.
        XCTAssertNil(AppModel.canonicalDestination(from: ["isCanonical": true]))
        XCTAssertNil(AppModel.canonicalDestination(from: [
            "canonicalUrl": "", "isCanonical": false
        ]))
        XCTAssertNil(AppModel.canonicalDestination(from: [:]))
    }

    func testRedeemURLMustBelongToTheNamedDestination() {
        let dest = "https://me.hop.example.com"

        XCTAssertNotNil(AppModel.acceptableRedeemURL(
            dest + "/api/handoff/redeem?token=abc", destination: dest))

        // A handoff token grants a session. Anywhere but the named
        // destination is a credential handed to a stranger.
        XCTAssertNil(AppModel.acceptableRedeemURL(
            "https://evil.example.com/api/handoff/redeem?token=abc", destination: dest))

        // Prefix lookalikes: "https://me.hop.example.com.evil.com" must not
        // pass a naive hasPrefix against a destination without the slash.
        XCTAssertNil(AppModel.acceptableRedeemURL(
            "https://me.hop.example.com.evil.com/api/handoff/redeem?token=abc", destination: dest))

        // Downgrade to plaintext would put the token on the wire in the clear.
        XCTAssertNil(AppModel.acceptableRedeemURL(
            "http://me.hop.example.com/api/handoff/redeem?token=abc", destination: dest))

        XCTAssertNil(AppModel.acceptableRedeemURL("not a url", destination: dest))
    }


    /// Codex renders a hop view link as a plain, dim, 4-space-indented URL
    /// that the TERMINAL hard-wraps (no app indent on the continuation) —
    /// the row is full to its last column and the rest starts at column 0.
    func testCodexHardWrappedUrlResolvesFromEitherRow() {
        let url = "https://hop.zhoulab.io/view/angler-codex/optimization_report.html/inline"
        let cols = 62
        let first = "    " + String(url.prefix(cols - 4))
        let rest = String(url.dropFirst(cols - 4))
        let rows = [
            "  └ View:".padding(toLength: cols, withPad: " ", startingAt: 0),
            first,
            rest.padding(toLength: cols, withPad: " ", startingAt: 0),
            "    Session: angler-codex".padding(toLength: cols, withPad: " ", startingAt: 0)
        ]
        XCTAssertEqual(first.count, cols)
        XCTAssertEqual(linkHit(rows: rows, row: 1, col: 10), url)
        XCTAssertEqual(linkHit(rows: rows, row: 2, col: 3), url)
    }

    /// A swipe FROM a session the scope filter would drop (an agent session
    /// opened under the user scope) must still have neighbours.
    func testSwipeRingAlwaysIncludesTheCurrentSession() {
        func mk(_ n: String, by: String, at: Double, live: Bool = true) -> HopSession {
            HopSession(json: ["name": n, "internalName": n, "createdBy": by, "live": live,
                              "lastActivityAt": at, "bellSeq": 0], seenBellSeq: [:])!
        }
        let a = mk("a", by: "user", at: 30), me = mk("me", by: "agent", at: 20), b = mk("b", by: "user", at: 10)
        let plain = swipeRing([a, me, b], order: [], scope: .user)
        XCTAssertEqual(plain.map(\.name), ["a", "b"])
        let mine = swipeRing([a, me, b], order: [], scope: .user, including: "me")
        XCTAssertEqual(mine.map(\.name), ["a", "me", "b"], "current inserted at its recency slot")
        // Already present: unchanged.
        XCTAssertEqual(swipeRing([a, me, b], order: [], scope: .all, including: "me").map(\.name), ["a", "me", "b"])
    }

    /// Accessory arrows under modifiers: xterm's CSI 1;<param> form.
    func testArrowSequenceCarriesModifiers() {
        XCTAssertEqual(arrowSequence(.up, shift: false, alt: false, ctrl: false), "\u{1b}[A")
        XCTAssertEqual(arrowSequence(.shiftUp, shift: false, alt: false, ctrl: false), "\u{1b}[1;2A")
        XCTAssertEqual(arrowSequence(.up, shift: true, alt: false, ctrl: false), "\u{1b}[1;2A")
        XCTAssertEqual(arrowSequence(.right, shift: false, alt: false, ctrl: true), "\u{1b}[1;5C")
        XCTAssertEqual(arrowSequence(.left, shift: false, alt: true, ctrl: false), "\u{1b}[1;3D")
        XCTAssertEqual(arrowSequence(.shiftDown, shift: false, alt: false, ctrl: true), "\u{1b}[1;6B")
        XCTAssertNil(arrowSequence(.tab, shift: true, alt: false, ctrl: false))
    }

    /// The swipe's release contract: the lit card, nothing else.
    func testSwipeCommitsExactlyWhatIsLit() {
        XCTAssertTrue(swipeShouldCommit(lit: true, released: true))
        XCTAssertFalse(swipeShouldCommit(lit: false, released: true), "nothing lit — no jump")
        XCTAssertFalse(swipeShouldCommit(lit: true, released: false), "cancelled — no switch")
        XCTAssertFalse(swipeShouldCommit(lit: false, released: false))
    }

    /// A Mac chord on the wire: the classic encodings where they exist, and
    /// CSI-u — the only form that carries ⌘ — where they don't.
    func testModifiedKeyEncodesMacChords() {
        let e = true, plain = false
        XCTAssertEqual(modifiedKey("a", shift: false, alt: false, ctrl: false, cmd: false, enhanced: plain), "a")
        XCTAssertEqual(modifiedKey("c", shift: false, alt: false, ctrl: true, cmd: false, enhanced: plain), "\u{03}")
        XCTAssertEqual(modifiedKey("f", shift: false, alt: true, ctrl: false, cmd: false, enhanced: plain), "\u{1b}f")
        XCTAssertEqual(modifiedKey("a", shift: false, alt: true, ctrl: true, cmd: false, enhanced: plain), "\u{1b}\u{01}")
        // ⌘ only exists in CSI-u: 1 + shift0 + alt0 + ctrl0 + super8 = 9.
        XCTAssertEqual(modifiedKey("k", shift: false, alt: false, ctrl: false, cmd: true, enhanced: e), "\u{1b}[107;9u")
        XCTAssertNil(modifiedKey("k", shift: false, alt: false, ctrl: false, cmd: true, enhanced: plain),
                     "⌘ must not be faked at an app that cannot read it")
        // Shift never doubles a letter's case, but it does ride the bitmask.
        XCTAssertEqual(modifiedKey("K", shift: true, alt: false, ctrl: false, cmd: true, enhanced: e), "\u{1b}[75;10u")
        XCTAssertEqual(modifiedKey("A", shift: true, alt: false, ctrl: false, cmd: false, enhanced: plain), "A")
    }

    /// ⌘ rides the same bitmask on arrows: 1 + 8 = 9.
    func testArrowSequenceCarriesCommand() {
        XCTAssertEqual(arrowSequence(.left, shift: false, alt: false, ctrl: false, cmd: true), "\u{1b}[1;9D")
        XCTAssertEqual(arrowSequence(.up, shift: true, alt: false, ctrl: true, cmd: true), "\u{1b}[1;14A")
    }

    /// Tap-to-position walks: vertical first, then horizontal FROM WHERE THE
    /// VERTICAL LANDED — the bug that made multiline taps land wrong.
    func testCursorWalkPlansFromWhereTheVerticalLands() {
        let up = "\u{1b}[A", down = "\u{1b}[B", right = "\u{1b}[C", left = "\u{1b}[D"
        // Same row: plain left/right, and no vertical at all.
        XCTAssertEqual(cursorWalk(fromRow: 5, fromCol: 10, toRow: 5, toCol: 4,
                                  targetLineLength: 40), String(repeating: left, count: 6))
        // Two rows up, same column: the column is kept, so no horizontal leg.
        XCTAssertEqual(cursorWalk(fromRow: 5, fromCol: 10, toRow: 3, toCol: 10,
                                  targetLineLength: 40), up + up)
        // Up onto a SHORT line: the cursor clamps to its end (7), so reaching
        // column 3 is 4 lefts — measured from 7, never from the original 10.
        XCTAssertEqual(cursorWalk(fromRow: 5, fromCol: 10, toRow: 4, toCol: 3,
                                  targetLineLength: 7), up + String(repeating: left, count: 4))
        // Tapping past the end of a line lands at its end, not beyond it.
        XCTAssertEqual(cursorWalk(fromRow: 5, fromCol: 2, toRow: 6, toCol: 30,
                                  targetLineLength: 9), down + String(repeating: right, count: 7))
        // Already there: nothing to send.
        XCTAssertNil(cursorWalk(fromRow: 5, fromCol: 10, toRow: 5, toCol: 10, targetLineLength: 40))
        // A composer's worth of travel is fine — this is the case that made
        // tapping an earlier line of a long message do nothing.
        XCTAssertEqual(cursorWalk(fromRow: 20, fromCol: 0, toRow: 8, toCol: 0, targetLineLength: 40),
                       String(repeating: "\u{1b}[A", count: 12))
        // A whole screen away is still refused: that is a mis-tap, not a move.
        XCTAssertNil(cursorWalk(fromRow: 40, fromCol: 0, toRow: 2, toCol: 0, targetLineLength: 40))
    }

    /// ↑ past a composer's top row is history recall (Jian: "i seem to trigger
    /// inadverdently a lot of up arrows which show historical commands"), so
    /// walks stay inside the composer holding the cursor.
    func testWalksStayInsideTheComposer() {
        let up = "\u{1b}[A"
        // Claude: output, then the composer between two rules, cursor on its
        // third row (row 6), then the status line.
        let claude = [
            "⏺ Done. The tests pass.",          // 0
            "",                                  // 1
            "────────────────────────────────",  // 2
            "❯ first line of a message",         // 3
            "  second line",                     // 4
            "  third line",                      // 5
            "────────────────────────────────",  // 6
            "  ? for shortcuts",                 // 7
        ]
        let line: ([String]) -> (Int) -> String? = { rows in { $0 >= 0 && $0 < rows.count ? rows[$0] : nil } }
        let room = walkRoom(line: line(claude), cursorRow: 5, altScreen: false)
        XCTAssertEqual(room, WalkRoom(up: 2, down: 0))
        // Up to the composer's first row: allowed.
        XCTAssertEqual(cursorWalk(fromRow: 5, fromCol: 4, toRow: 3, toCol: 4,
                                  targetLineLength: 25, room: room), up + up)
        // A tap on the output above it: nothing at all — before, three ↑ went
        // out and the last one recalled an old message.
        XCTAssertNil(cursorWalk(fromRow: 5, fromCol: 4, toRow: 0, toCol: 4,
                                targetLineLength: 23, room: room))
        XCTAssertNil(cursorWalk(fromRow: 5, fromCol: 4, toRow: 7, toCol: 4,
                                targetLineLength: 17, room: room))
        // An empty composer has no room at all: a tap above it sends nothing.
        let empty = ["⏺ Done.", "", "──────────────────", "❯ ", "──────────────────"]
        let emptyRoom = walkRoom(line: line(empty), cursorRow: 3, altScreen: false)
        XCTAssertEqual(emptyRoom, WalkRoom(up: 0, down: 0))
        XCTAssertNil(cursorWalk(fromRow: 3, fromCol: 2, toRow: 0, toCol: 2,
                                targetLineLength: 7, room: emptyRoom))
        // Codex: `›` and indented rows, ended by a blank row.
        let codex = ["• Ran the tests", "", "› fix the", "  walk", "", "  100% context left"]
        XCTAssertEqual(walkRoom(line: line(codex), cursorRow: 3, altScreen: false), WalkRoom(up: 1, down: 0))
        // A shell prompt: its own row only (↑ there is the previous command).
        let shell = ["total 8", "jian@mac ~ % ls -la"]
        XCTAssertEqual(walkRoom(line: line(shell), cursorRow: 1, altScreen: false), WalkRoom(up: 0, down: 0))
        // An editor on the alt screen, no composer: ↑ moves its cursor — no limit.
        XCTAssertNil(walkRoom(line: line(shell), cursorRow: 1, altScreen: true))
    }

    /// A long URL broken by a TUI's own box rule — the shape that made hop
    /// "sometimes not recognize long url". The row ends at the rule, never at
    /// the grid edge, so the old full-to-edge test refused to join.
    func testLinkHitJoinsAcrossBoxRules() {
        let cols = 40
        let head = "https://example.com/a/very/long/"
        let tail = "path/to/thing?x=1"
        func pad(_ s: String) -> String { s.padding(toLength: cols, withPad: " ", startingAt: 0) }
        let rows = [
            pad("│ intro text"),
            pad("│ " + head + "│"),           // URL butts against the rule
            pad("│ " + tail),
            pad("│ after")
        ]
        XCTAssertEqual(linkHit(rows: rows, row: 1, col: 6), head + tail, "tapping the first half")
        XCTAssertEqual(linkHit(rows: rows, row: 2, col: 4), head + tail, "tapping the second half")
    }

    /// A URL that merely ENDS inside a box has spaces before the rule, so the
    /// row below must NOT be glued on.
    func testLinkHitDoesNotGlueAnEndedURL() {
        let cols = 44
        func pad(_ s: String) -> String { s.padding(toLength: cols, withPad: " ", startingAt: 0) }
        let rows = [
            pad("│ https://example.com/done      │"),
            pad("│ and then some prose           │")
        ]
        XCTAssertEqual(linkHit(rows: rows, row: 0, col: 5), "https://example.com/done")
    }

    /// The grid-edge wrap and the indented continuation still work.
    func testLinkHitStillJoinsWrapAndIndent() {
        let cols = 30
        let head = "https://example.com/abcdefghi"     // 29 chars + 1 = full row
        let rows = ["x" + head, "    tail/end".padding(toLength: cols, withPad: " ", startingAt: 0)]
        XCTAssertEqual(rows[0].count, cols)
        XCTAssertEqual(linkHit(rows: rows, row: 0, col: 5), head + "tail/end")
    }

    /// Copying a link that was broken across rows must paste as a live link.
    func testRejoinWrappedURLRebuildsAPastableLink() {
        // What the pasteboard holds today: the break, the indent, the rules.
        XCTAssertEqual(rejoinWrappedURL("https://example.com/a/very/\n    long/path"),
                       "https://example.com/a/very/long/path")
        XCTAssertEqual(rejoinWrappedURL("│ https://example.com/a/ │\n│ b/c                    │"),
                       "https://example.com/a/b/c")
        // Not one URL: leave it exactly as the user selected it.
        XCTAssertNil(rejoinWrappedURL("see https://example.com/a\nand also more text"))
        XCTAssertNil(rejoinWrappedURL("plain one-line text"))
        XCTAssertNil(rejoinWrappedURL("https://example.com/a\n\nhttps://example.com/b"))
    }

    /// "Open link…" must offer the same links a tap can reach. It used the
    /// terminal's wrap flag alone, which an app's own line breaking never
    /// sets, so long URLs inside a box were missing from the list.
    func testLinksInFindsABoxBrokenURL() {
        let cols = 40
        func pad(_ s: String) -> String { s.padding(toLength: cols, withPad: " ", startingAt: 0) }
        let head = "https://example.com/a/very/long/"
        let rows = [
            pad("│ result"),
            pad("│ " + head + "│"),
            pad("│ path/end"),
            pad("│ done")
        ]
        XCTAssertEqual(linksIn(rows: rows), [head + "path/end"])
    }

    /// The size ping-pong from Jian's 2026-09-26 trace: ours, theirs, ours,
    /// theirs, three round trips in 70ms, the page flashing between two
    /// sizes. A declare right after adopting a peer's grid is the move that
    /// restarts it.
    func testSizeDeclareStopsThePingPong() {
        // Nothing sent yet: say our size once.
        XCTAssertTrue(shouldDeclareSize(cols: 58, rows: 34, now: 100,
                                        lastSent: nil, lastForeignAdoptAt: nil))
        // Just adopted the peer's grid — stay quiet.
        XCTAssertFalse(shouldDeclareSize(cols: 58, rows: 34, now: 100,
                                         lastSent: nil, lastForeignAdoptAt: 99.5),
                       "answering an adopt is the fight itself")
        // The cooldown expires and we may speak again.
        XCTAssertTrue(shouldDeclareSize(cols: 58, rows: 34, now: 102.5,
                                        lastSent: nil, lastForeignAdoptAt: 99.5))
        // The keyboard churn re-sends the same dims: once is enough.
        XCTAssertFalse(shouldDeclareSize(cols: 58, rows: 34, now: 100.1,
                                         lastSent: (58, 34, 100), lastForeignAdoptAt: nil))
        // A genuinely NEW fit still goes out (rotation, keyboard away).
        XCTAssertTrue(shouldDeclareSize(cols: 58, rows: 76, now: 100.1,
                                        lastSent: (58, 34, 100), lastForeignAdoptAt: nil))
        // Degenerate fits are never announced.
        XCTAssertFalse(shouldDeclareSize(cols: 1, rows: 34, now: 100,
                                         lastSent: nil, lastForeignAdoptAt: nil))
    }
}

/// Headless SwiftTerm needs a delegate; the trap test needs none of it.
final class MuteTerminalDelegate: TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) {}




}

/// The size the phone CLAIMS must be the size SwiftTerm actually DRAWS. A
/// 2-col/2-row overestimate made the PTY 58x34 while the view drew 56x32 —
/// the last columns and rows cut off (diagnostic 2026-10-03).
final class CellMetricsTests: XCTestCase {
    @MainActor
    func testEstimatedFitEqualsSwiftTermsOwnFit() {
        for pt in [9.0, 10.0, 11.0, 12.0, 14.0] as [CGFloat] {
            for size in [CGSize(width: 398, height: 458), CGSize(width: 398, height: 778),
                         CGSize(width: 398, height: 504), CGSize(width: 874, height: 300)] {
                let tv = TerminalView(frame: CGRect(origin: .zero, size: size))
                tv.font = UIFont.monospacedSystemFont(ofSize: pt, weight: .regular)
                tv.frame = CGRect(origin: .zero, size: size)
                tv.layoutIfNeeded()
                let t = tv.getTerminal()
                let cell = HopTermView.cellSize(fontPt: pt, lineSpacing: tv.lineSpacing)
                let est = (Int(size.width / cell.width), Int(size.height / cell.height))
                XCTAssertEqual(est.0, t.cols, "cols at \(pt)pt \(size)")
                XCTAssertEqual(est.1, t.rows, "rows at \(pt)pt \(size)")
            }
        }
    }
}

/// Emulator replies are not keystrokes (the 2026-10-05 flicker loop).
final class TerminalReplyTests: XCTestCase {
    @MainActor
    func testRepliesAreRecognisedAndKeysAreNot() {
        let replies = ["\u{1b}[12;40R", "\u{1b}[?62;22c", "\u{1b}[>1;10;0c", "\u{1b}[I", "\u{1b}[O",
                       "\u{1b}[?2026;2$y", "\u{1b}[?1u", "\u{1b}[0n",
                       "\u{1b}]11;rgb:0d0d/1111/1717\u{07}", "\u{1b}P>|xterm(1)\u{1b}\\", "\u{1b}[12;40R\u{1b}[?1u"]
        for r in replies { XCTAssertTrue(TerminalScreen.Coordinator.isTerminalReply(r), "reply: \(r.debugDescription)") }
        let keys = ["y", "\r", "ls\r", "\u{1b}[A", "\u{1b}", "\u{1b}[13;2u", "\u{1b}[12;40Rx", "\u{1b}[<64;40;12M"]
        for k in keys { XCTAssertFalse(TerminalScreen.Coordinator.isTerminalReply(k), "key: \(k.debugDescription)") }
    }

    /// Same answers as hop web's shortModelName — the chip says the model.
    /// The calendar's arithmetic (hop web's calendar.test.ts): a repeat sits
    /// on every occurrence in range, a frequent one is a band, `until` ends it.
    func testCheckbackOccurrences() {
        let h = 3_600_000.0
        func cb(_ t: [String: Any]) -> Checkback {
            Checkback(json: ["id": "x", "session": "s", "message": "m", "trigger": t])!
        }
        XCTAssertEqual(cb(["kind": "at", "at": 5 * h]).occurrences(from: 0, to: 24 * h).times, [5 * h])
        XCTAssertEqual(cb(["kind": "at", "at": 30 * h]).occurrences(from: 0, to: 24 * h).times, [])
        XCTAssertEqual(cb(["kind": "every", "everyMs": 6 * h, "next": 2 * h]).occurrences(from: 0, to: 24 * h).times,
                       [2 * h, 8 * h, 14 * h, 20 * h])
        XCTAssertEqual(cb(["kind": "every", "everyMs": 6 * h, "next": 2 * h]).occurrences(from: 10 * h, to: 24 * h).times,
                       [14 * h, 20 * h])
        XCTAssertEqual(cb(["kind": "every", "everyMs": 6 * h, "next": 2 * h, "until": 9 * h]).occurrences(from: 0, to: 24 * h).times,
                       [2 * h, 8 * h])
        let band = cb(["kind": "every", "everyMs": 0.5 * h, "next": 1 * h]).occurrences(from: 0, to: 24 * h)
        XCTAssertEqual(band.times, []); XCTAssertEqual(band.band, 0.5 * h)
        XCTAssertNil(cb(["kind": "idle"]).occurrences(from: 0, to: 24 * h).band)
    }

    /// "I still have trouble opening html in hop view": links copied out of
    /// markdown kept "**" / ")." and the host served its SPA instead of the
    /// file; a loopback view link went to Safari, which cannot reach the Mac.
    func testAgentAccounts() {
        XCTAssertEqual(accountSlug("Work 2"), "work-2")
        XCTAssertEqual(accountSlug("  default "), "")
        XCTAssertEqual(accountSlug("--"), "")
        let a = AgentAccount(["dir": "/Users/x/.claude_lab", "label": "lab", "isDefault": false,
                              "login": ["loggedIn": true, "email": "a@b.org"], "plan": "max_20x", "sessions": 2,
                              "usage": ["meters": [["label": "5-hour", "percent": 42.4, "resetsAt": 4e12],
                                                   ["label": "Week", "percent": 91, "resetsAt": 1.0]]]],
                             agent: .claude)!
        XCTAssertEqual(a.who, "a@b.org · Max 20x")
        XCTAssertEqual(a.meters.map { AgentAccount.used($0, now: 2e12) }, [42, 0])
        XCTAssertEqual(AccountWords.meterNote(a.meters[1], now: 2e12), "100% left · reset")
        XCTAssertEqual(a.sessions, 2)
        let out = AgentAccount(["dir": "/d", "label": "d", "login": ["loggedIn": false]], agent: .codex)!
        XCTAssertEqual(out.who, "Not signed in")
        let job = SignInJob(["id": "j", "agent": "antigravity", "dir": "/d", "state": "running",
                             "url": "https://x", "wantsCode": true])!
        XCTAssertTrue(job.codeStep)
        XCTAssertEqual(job.status, "Waiting for the code Google shows: paste it below")
        XCTAssertFalse(SignInJob(["id": "j", "agent": "codex", "dir": "/d", "state": "running"])!.codeStep)
    }

    /// The phone's Accounts page says what hop web's does (accounts.ts):
    /// the rotation's switches, banked resets, paid usage and its log.
    func testAccountWords() {
        XCTAssertEqual(AccountWords.modelLabel("claude-opus-5-5"), "Opus 5.5")
        XCTAssertEqual(AccountWords.modelLabel("claude-opus-5-5-high"), "Opus 5.5")
        XCTAssertEqual(AccountWords.modelLabel("fable[1m]"), "Fable")
        XCTAssertEqual(AccountWords.modelLabel("claude-fable-5-2"), "Fable 5.2")
        XCTAssertEqual(AccountWords.modelLabel("gemini-4-carbon-high"), "Gemini 4 Carbon")
        XCTAssertEqual(AccountWords.modelLabel("claude-5"), "Claude 5")
        XCTAssertEqual(AccountWords.modelLabel("gpt-5.6-sol"), "gpt-5.6-sol")
        XCTAssertEqual(AccountWords.modelLabel(nil), "another model")
        XCTAssertEqual(AccountWords.resetGapLabel(0), "As needed")
        XCTAssertEqual(AccountWords.resetGapLabel(36), "36 h")
        XCTAssertEqual(AccountWords.relativeTime(1_000_000, now: 1_005_000), "just now")
        XCTAssertEqual(AccountWords.relativeTime(1_000_000, now: 1_000_000 + 5 * 60_000), "5m ago")
        XCTAssertEqual(AccountWords.relativeTime(1_000_000, now: 1_000_000 + 50 * 3_600_000), "2d ago")

        let idle = AgentAccount.Meter(id: "s", label: "5-hour", percent: 0, resetsAt: nil, idle: true)
        XCTAssertEqual(AccountWords.meterNote(idle, now: 0), "not started")
        let flat = AgentAccount.Meter(id: "w", label: "Week", percent: 58.4, resetsAt: nil, idle: false)
        XCTAssertEqual(AccountWords.meterNote(flat, now: 0), "42% left")

        let o = AccountsOverview(["autoSwitch": true, "resetGapHours": 36, "modelFallback": true,
                                  "fallbackTo": "claude-opus-5-5", "bridged": 3,
                                  "waiting": [["session": "s_1", "name": "room", "until": 5e12]],
                                  "actions": [["at": 1797427148265, "kind": "move", "name": "room", "from": "fable",
                                               "to": "claude2", "why": "signed out", "paid": true],
                                              ["at": 1, "kind": "model", "name": "lab", "from": "a", "to": "a",
                                               "model": "claude-opus-5-5", "back": false],
                                              ["at": 1, "kind": "reset", "name": "lab", "from": "a", "to": "gptb"],
                                              ["at": 1, "kind": "resume", "name": "lab", "from": "a", "to": "a"]]])
        XCTAssertTrue(o.autoSwitch)
        XCTAssertEqual(o.resetGapHours, 36)
        XCTAssertEqual(o.bridged, 3)
        XCTAssertEqual(o.actions.count, 4)
        XCTAssertEqual(o.actions[0].at, 1797427148265)
        let move = AccountWords.actionText(o.actions[0])
        XCTAssertEqual(move.lead + " " + move.name + move.rest, "Moved room from fable to claude2 — fable was spending paid credits")
        let model = AccountWords.actionText(o.actions[1])
        XCTAssertEqual(model.lead + " " + model.name + model.rest,
                       "Continued lab on Opus 5.5 — no account had usage left for its own model")
        let reset = AccountWords.actionText(o.actions[2])
        XCTAssertEqual(reset.lead + " " + reset.name + reset.rest, "Spent a banked reset on gptb for lab")
        let told = AccountWords.actionText(o.actions[3])
        XCTAssertEqual(told.lead + " " + told.name + told.rest, "Told lab to continue on a")
        XCTAssertTrue(AccountWords.waitingLine(o.waiting, now: 0)
            .hasPrefix("room is stopped at a limit with no account to move to — the first limit resets "))
        XCTAssertEqual(AccountWords.waitingLine([], now: 0), "")
        let two = [AccountsOverview.Waiting(name: "a", until: nil, held: nil),
                   AccountsOverview.Waiting(name: "b", until: 10, held: 10)]
        XCTAssertTrue(AccountWords.waitingLine(two, now: 0).contains("— the next banked reset is spent"))
        XCTAssertTrue(AccountWords.waitingLine(two, now: 0).hasPrefix("2 sessions are"))

        // Codex: banked resets, and paid credits past the limit.
        let codex = AgentAccount(["dir": "/d", "label": "gptb", "pooled": false, "spendFirst": true,
                                  "login": ["loggedIn": true],
                                  "usage": ["resets": 2, "resetsExpire": [5, 9e12], "ordinaryAllowed": false,
                                            "credits": ["has": true, "unlimited": false, "balance": 1234.4],
                                            "meters": [["id": "week", "label": "Week", "percent": 100]]]],
                                 agent: .codex)!
        XCTAssertEqual(codex.pooled, false)
        XCTAssertTrue(codex.spendFirst)
        XCTAssertTrue(codex.resetsLine(now: 10).hasPrefix("2 banked resets · the first expires "))
        XCTAssertEqual(codex.paidLine(now: 10), "Past its limit: its sessions run on paid credits (1,234 left).")
        let fine = AgentAccount(["dir": "/e", "label": "e", "login": ["loggedIn": true],
                                 "usage": ["resets": 0, "ordinaryAllowed": true,
                                           "meters": [["label": "Week", "percent": 30]]]], agent: .codex)!
        XCTAssertEqual(fine.resetsLine(now: 0), "")
        XCTAssertEqual(fine.paidLine(now: 0), "")
        XCTAssertNil(fine.pooled)
        let claude = AgentAccount(["dir": "/f", "label": "f", "login": ["loggedIn": true],
                                   "usage": ["extra": ["enabled": true, "reached": false],
                                             "meters": [["label": "5-hour", "percent": 100, "resetsAt": 9e12]]]],
                                  agent: .claude)!
        XCTAssertEqual(claude.paidLine(now: 0), "Past its limit: its sessions run on paid extra usage.")
        XCTAssertEqual(AgentAccountsView.shortPath("/Users/jz/.claude_fable"), "~/.claude_fable")
    }

    func testPinnedApps() {
        let raw: [[String: Any]] = [
            ["name": "s_1", "label": "Wiki", "port": 8377, "target": "/s/s_2-lab-wiki/"],
            ["name": "s_3", "label": "", "port": 9000, "target": "/s/x/"],
            ["name": "s_4", "label": "No target"],
        ]
        let apps = PinnedApp.list(raw)
        XCTAssertEqual(apps.map(\.label), ["Wiki", "Port 9000"])
        XCTAssertEqual(apps[0].item.path, "/s/s_2-lab-wiki/")
        XCTAssertTrue(apps[0].item.isServer)
        XCTAssertEqual(PinnedApp.list(nil), [])   // a host older than hop pin
    }

    func testNebulaRelay() {
        let srv = "https://hop.example.io"
        XCTAssertEqual(nebulaRelayURL("http://localhost:3000/?file=%2Fa%2Fb.ipynb", serverURL: srv)?.absoluteString,
                       "https://hop.example.io/nebula/3000/?file=%2Fa%2Fb.ipynb")
        XCTAssertNil(nebulaRelayURL("https://nebula.example.org/x", serverURL: srv))
        XCTAssertEqual(loopbackOnServer(URL(string: "http://127.0.0.1:8088/view/s/a.html/inline")!, serverURL: srv)?.absoluteString,
                       "https://hop.example.io/view/s/a.html/inline")
        XCTAssertNil(loopbackOnServer(URL(string: "https://hop.example.io/view/s/a.html")!, serverURL: srv))
        let nb = ArtifactItem(session: "s", name: "demo.ipynb.nebula.html", title: "",
                              path: "/view/s/demo.ipynb.nebula.html/inline", isServer: false, bytes: 0, mtime: 0)
        XCTAssertTrue(nb.isNebula)
        XCTAssertEqual(nb.notebookPath, "/view/s/demo.ipynb.nebula.html/notebook")
    }

    func testOwnViewLinks() {
        let server = "https://hop.zhoulab.io"
        XCTAssertEqual(extractLinks(from: "see **https://hop.zhoulab.io/view/o/g.md/inline**"),
                       ["https://hop.zhoulab.io/view/o/g.md/inline"])
        XCTAssertEqual(ownServerURL("https://hop.zhoulab.io/view/m/a.html/inline).", serverURL: server)?.absoluteString,
                       "https://hop.zhoulab.io/view/m/a.html/inline")
        XCTAssertEqual(ownServerURL("http://127.0.0.1:7681/view/m/a.html/inline", serverURL: server)?.absoluteString,
                       "https://hop.zhoulab.io/view/m/a.html/inline")
        XCTAssertEqual(ownServerURL("https://hop.zhoulab.io/view/a/b(1).png/inline", serverURL: server)?.absoluteString,
                       "https://hop.zhoulab.io/view/a/b(1).png/inline")
        XCTAssertNil(ownServerURL("http://127.0.0.1:5173/", serverURL: server), "a dev server is not a view")
        XCTAssertNil(ownServerURL("https://github.com/x/view/y", serverURL: server))
    }

    /// HTML and rendered documents are fetched by the app; PDFs, media and
    /// live servers stay WebKit's.
    func testViewerFetchesDocumentsNatively() {
        func native(_ p: String) -> Bool { ArtifactWebView.fetchesNatively(URL(string: "https://h" + p)!) }
        XCTAssertTrue(native("/view/s/a.html/inline"))
        XCTAssertTrue(native("/view/s/a.HTM"))
        XCTAssertTrue(native("/view/s/a.md/inline?theme=dark"))
        XCTAssertFalse(native("/view/s/a.pdf/inline"))
        XCTAssertFalse(native("/s/room-x/index.html"))
    }

    func testMathDetect() {
        func tex(_ s: String) -> [String] { findMathSpans(s).map(\.tex) }
        // Delimited forms (mirrors hop web's test/mathDetect.test.ts).
        XCTAssertEqual(tex("so $e^{i\\pi} + 1 = 0$ holds"), ["e^{i\\pi} + 1 = 0"])
        let d = findMathSpans("$$\\sum_{n=1}^{\\infty} \\frac{1}{n^2} = \\frac{\\pi^2}{6}$$")
        XCTAssertEqual(d.count, 1); XCTAssertEqual(d.first?.display, true)
        XCTAssertEqual(tex("value \\(a^2 + b^2 = c^2\\) here"), ["a^2 + b^2 = c^2"])
        XCTAssertEqual(findMathSpans("\\[ x = \\frac{-b}{2a} \\]").first?.display, true)
        XCTAssertEqual(tex("it costs $5 and $10 today"), [])
        XCTAssertEqual(tex("between $3.50 and $4"), [])
        let s = "see $x_i$ now", m = findMathSpans(s)[0]
        XCTAssertEqual((s as NSString).substring(with: NSRange(location: m.start, length: m.end - m.start)), "$x_i$")
        XCTAssertEqual(m.tex, "x_i")
        // Bare LaTeX.
        XCTAssertEqual(tex("the root is \\frac{-b \\pm \\sqrt{b^2-4ac}}{2a}, as expected."), ["\\frac{-b \\pm \\sqrt{b^2-4ac}}{2a}"])
        XCTAssertEqual(tex("so x = \\alpha^2 + \\beta here"), ["x = \\alpha^2 + \\beta"])
        XCTAssertEqual(tex("use \\sqrt{2} which is irrational"), ["\\sqrt{2}"])
        XCTAssertEqual(tex("broken \\frac{a}{b and more"), [])
        XCTAssertEqual(tex("path C:\\Users\\demo and \\n newlines"), [])
        XCTAssertEqual(tex("first $a+b$ then \\gamma(t) and $$c$$"), ["a+b", "\\gamma(t)", "c"])
        // Taps: a display block followed across rows; soft wraps joined; misses.
        let rows = ["  $$", "  \\int_0^1 x\\,dx = \\tfrac12", "  $$", "plain text"]
        XCTAssertEqual(mathHit(rows: rows, wrapped: [false, false, false, false], row: 1, col: 6)?.display, true)
        XCTAssertNil(mathHit(rows: rows, wrapped: [false, false, false, false], row: 3, col: 2))
        let wrap = ["energy is $E = mc", "^2$ ok"]
        XCTAssertEqual(mathHit(rows: wrap, wrapped: [false, true], row: 1, col: 1)?.tex, "E = mc^2")
    }

    func testShortModelName() {
        XCTAssertEqual(shortModelName("claude-opus-5-5"), "opus")
        XCTAssertEqual(shortModelName("claude-fable-5-1"), "fable")
        XCTAssertEqual(shortModelName("claude-opus-5"), "opus")
        XCTAssertEqual(shortModelName("claude-3-5-sonnet-20241022"), "sonnet")
        XCTAssertEqual(shortModelName("claude-opus-5-5[1m]"), "opus")
        XCTAssertEqual(shortModelName("gpt-6-astra"), "astra")
        XCTAssertEqual(shortModelName("gpt-6.1-sol"), "sol")
        XCTAssertEqual(shortModelName("Gemini 4 Carbon (Medium)"), "carbon")
        XCTAssertEqual(shortModelName("gemini-4-carbon"), "carbon")
        XCTAssertEqual(shortModelName("o3"), "o3")
        XCTAssertNil(shortModelName(nil))
        XCTAssertNil(shortModelName(""))
    }

    // ── Typing over a selection in the agent's input box (InputBox) ──
    // Claude's box: "❯" and a no-break space, continuation rows indented two
    // spaces, between rules; Codex's: "›", ended by a blank row.
    private let rule = String(repeating: "─", count: 40)
    private func lines(_ rows: [String]) -> (Int) -> String? { { r in r >= 0 && r < rows.count ? rows[r] : nil } }

    func testInputBoxIsFoundAroundTheCursorOnly() {
        let l = lines(["● Done.", "", rule, "❯\u{00a0}hello world from hop and a long", "  second line of the draft", rule, "  ⏵⏵ auto mode on"])
        XCTAssertEqual(InputBox.rows(line: l, cursorRow: 3), BoxRows(start: 3, end: 4))
        XCTAssertEqual(InputBox.rows(line: l, cursorRow: 4), BoxRows(start: 3, end: 4))
        XCTAssertNil(InputBox.rows(line: l, cursorRow: 0))
        XCTAssertNil(InputBox.rows(line: l, cursorRow: 6))
        let codex = lines(["• Ran tests", "", "› send the report", "", "  model · ~"])
        XCTAssertEqual(InputBox.rows(line: codex, cursorRow: 2), BoxRows(start: 2, end: 2))
    }

    func testSelectedCharactersSkipThePromptAndCountARowBreakAsOne() {
        let l = lines(["", "", "", "❯\u{00a0}hello world from hop and a long", "  second line of the draft"])
        let box = BoxRows(start: 3, end: 4)
        XCTAssertEqual(InputBox.selectedCharCount(line: l, sel: BoxSelection(startRow: 3, startCol: 8, endRow: 3, endCol: 13), box: box, cols: 80), 5, "world")
        XCTAssertEqual(InputBox.selectedCharCount(line: l, sel: BoxSelection(startRow: 3, startCol: 0, endRow: 3, endCol: 7), box: box, cols: 80), 5, "the glyph and its space are not text")
        XCTAssertEqual(InputBox.selectedCharCount(line: l, sel: BoxSelection(startRow: 3, startCol: 29, endRow: 4, endCol: 8), box: box, cols: 80), 11, "long + break + second")
        let full = lines(["❯ " + String(repeating: "x", count: 38), "  yy"])
        XCTAssertEqual(InputBox.selectedCharCount(line: full, sel: BoxSelection(startRow: 0, startCol: 38, endRow: 1, endCol: 4), box: BoxRows(start: 0, end: 1), cols: 40), 4, "a row cut at the edge has no character at the break")
        let t = InputBox.targetAfter(line: l, sel: BoxSelection(startRow: 3, startCol: 8, endRow: 3, endCol: 13), box: box)
        XCTAssertEqual(t.row, 3); XCTAssertEqual(t.col, 13)
        XCTAssertFalse(InputBox.selectionInBox(BoxSelection(startRow: 0, startCol: 0, endRow: 3, endCol: 7), box))
        XCTAssertTrue(InputBox.hasWideChars("改成中文"))
        XCTAssertTrue(InputBox.hasWideChars("ship it 🚀"))
        XCTAssertFalse(InputBox.hasWideChars("café — ok"))
    }

    /// SwiftTerm keeps the selection's position internal; hop reads it by
    /// reflection. If SwiftTerm changes shape this fails here, not silently
    /// on a phone.
    @MainActor func testSelectionBoundsAreReadOffTheTerminalView() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        view.getTerminal().feed(text: "hello world from hop\r\n")
        view.setSelectionRange(start: Position(col: 6, row: 0), end: Position(col: 11, row: 0))
        let b = InputBox.selectionBounds(of: view)
        XCTAssertNotNil(b)
        XCTAssertEqual(b?.start, Position(col: 6, row: 0))
        XCTAssertEqual(b?.end, Position(col: 11, row: 0))
    }

    // MARK: usage (the Mac's ⌘⇧U, utils/usage.ts)

    func testUsageGroupsAndPies() {
        func acct(_ dir: String, _ email: String?, _ meters: [[String: Any]], kind: AgentKind = .claude, pooled: Bool? = true) -> AgentAccount {
            var o: [String: Any] = ["dir": dir, "label": dir, "isDefault": false, "sessions": 1,
                                    "usage": ["meters": meters], "usageAt": 1_000_000.0]
            if let email { o["login"] = ["loggedIn": true, "email": email] }
            if let pooled { o["pooled"] = pooled }
            return AgentAccount(o, agent: kind)!
        }
        let five: [String: Any] = ["label": "5-hour", "window": "5h", "percent": 30.0]
        let week: [String: Any] = ["label": "Week", "window": "week", "percent": 90.0]
        let fable: [String: Any] = ["label": "Fable week", "window": "week", "percent": 10.0, "model": "fable"]
        // Two folders on one login are one row; a third login is its own.
        let list = [acct("a", "x@y.com", [five, week, fable]), acct("b", "X@y.com", []), acct("c", "z@y.com", [five])]
        let groups = UsageMath.groups(list)
        XCTAssertEqual(groups.map(\.name), ["x@y.com", "z@y.com"])
        XCTAssertEqual(groups[0].sessions, 2)
        XCTAssertEqual(groups[0].account.dir, "a", "the folder with a reading speaks for the login")
        // Claude: the fullest account-wide window, and the model-scoped one apart.
        let mark = UsageMath.mark(groups[0].account, now: 1_000_000)
        XCTAssertEqual(mark.pies.map(\.used), [90, 10])
        XCTAssertEqual(mark.pies.map(\.scoped), [false, true])
        // Columns: short windows first.
        XCTAssertEqual(UsageMath.columns(list), ["5-hour", "Week", "Fable week"])
        // Out of rotation: no pie on the wall.
        XCTAssertEqual(UsageMath.marks([.claude: [acct("d", "q@y.com", [five], pooled: false)]], now: 0).count, 0)
        XCTAssertEqual(UsageMath.tokens(1_234_567), "1.2M")
        XCTAssertEqual(UsageMath.dollars(1234.4), "$1,234")
    }

    func testViewPageHeaderAndBase() {
        let u = URL(string: "https://h.example/view/s_1/a.html/inline")!
        XCTAssertEqual(ArtifactWebView.pageHeader(u, interactive: true), "2")
        XCTAssertEqual(ArtifactWebView.pageHeader(u, interactive: false), "2", "the preview gets the walls too")
        XCTAssertEqual(ArtifactWebView.pageHeader(URL(string: "https://h.example/view/s_1/a.html")!, interactive: true), "2")
        XCTAssertEqual(ArtifactWebView.pageHeader(URL(string: "https://h.example/view/s_1/n.md/inline")!, interactive: true), "1")
        XCTAssertNil(ArtifactWebView.pageHeader(URL(string: "https://h.example/view/s_1/n.md/inline")!, interactive: false))
        XCTAssertNil(ArtifactWebView.pageHeader(URL(string: "https://h.example/s/app/x.html")!, interactive: true))
        XCTAssertEqual(ArtifactWebView.pageBase(u).absoluteString, "https://h.example/view/s_1/a.html")
        XCTAssertEqual(URL(string: "other.html", relativeTo: ArtifactWebView.pageBase(u))!.absoluteURL.path, "/view/s_1/other.html")
    }

    func testViewBytesRunScriptsOnlyWithTheirWalls() {
        let page = Data("<!doctype html><p>hi</p><script>x()</script>".utf8)
        XCTAssertTrue(ArtifactWebView.scriptsMayRun(policy: nil, body: page), "no policy sent: nothing lost")
        XCTAssertFalse(ArtifactWebView.scriptsMayRun(policy: "sandbox allow-scripts allow-popups", body: page),
                       "a sandbox can only come as a header, which bytes do not carry")
        let policy = "script-src 'nonce-abc+/='; object-src 'none'; base-uri 'none'; form-action 'none'"
        XCTAssertFalse(ArtifactWebView.scriptsMayRun(policy: policy, body: page), "the policy is not in the bytes")
        let walled = Data("<!doctype html><meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\"><p>hi</p>".utf8)
        XCTAssertTrue(ArtifactWebView.scriptsMayRun(policy: policy, body: walled))
    }

    func testOtherAppsAreAskedFirst() {
        XCTAssertTrue(ArtifactWebView.opensWithoutAsking(URL(string: "itms-services://?action=download-manifest&url=https://h.example/m.plist")!))
        XCTAssertFalse(ArtifactWebView.opensWithoutAsking(URL(string: "shortcuts://run-shortcut?name=x")!))
        XCTAssertFalse(ArtifactWebView.opensWithoutAsking(URL(string: "hop://session/s_1")!))
        XCTAssertFalse(ArtifactWebView.opensWithoutAsking(URL(string: "tel:5551234")!))
    }

    func testFormulaTextCannotEndItsScript() {
        let page = KaTeXView.page(tex: "x</script><script>alert(1)</script>", display: true, light: false)
        XCTAssertFalse(page.contains("</script><script>alert"), "TeX goes in as a JSON string, its slashes escaped")
        XCTAssertEqual(page.components(separatedBy: "</script>").count - 1, 2, "only the page's own two scripts end")
    }

    @MainActor func testBellReplyNeedsAnUnlockedPhone() {
        let category = HopNotifier.bellCategoryDefinition()
        let reply = category.actions.first { $0.identifier == "HOP_REPLY" }
        XCTAssertNotNil(reply)
        XCTAssertTrue(reply!.options.contains(.authenticationRequired), "a reply types into an agent: never from the lock screen")
        XCTAssertTrue(HopNotifier.replyWaitsForApp(lockOn: true))
        XCTAssertFalse(HopNotifier.replyWaitsForApp(lockOn: false))
    }
}

// hop's mark (Dec 29 logo): five dots in formation, the front one in the
// text colour. Rendered for real, so a wrong place or colour shows here and
// not first on the phone.
final class HopMarkTests: XCTestCase {
    @MainActor func testTheMarkDrawsFiveDotsInFormation() throws {
        let view = HopMark(size: 90).foregroundStyle(Color.white).background(Color.black)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(image.width, 77)
        XCTAssertEqual(image.height, 90)
        var px = [UInt8](repeating: 0, count: 77 * 90 * 4)
        let ctx = try XCTUnwrap(CGContext(data: &px, width: 77, height: 90, bitsPerComponent: 8, bytesPerRow: 77 * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 77, height: 90))
        func at(_ x: Int, _ y: Int) -> [Int] { let i = (y * 77 + x) * 4; return [Int(px[i]), Int(px[i + 1]), Int(px[i + 2])] }
        func near(_ got: [Int], _ hex: Int, _ what: String) {
            let want = [(hex >> 16) & 255, (hex >> 8) & 255, hex & 255]
            XCTAssert(zip(got, want).allSatisfy { abs($0 - $1) <= 12 }, "\(what): \(got) is not \(want)")
        }
        near(at(60, 45), 0xffffff, "the front dot takes the text colour")
        near(at(36, 24), 0xa98bff, "violet")
        near(at(36, 65), 0x2fc4b2, "teal")
        near(at(13, 11), 0xffb547, "amber")
        near(at(13, 79), 0x5b9bff, "blue")
        near(at(76, 0), 0x000000, "the corner is background")
        near(at(36, 45), 0x000000, "between the two arms is background")
    }
}
