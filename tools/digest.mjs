#!/usr/bin/env node
// The digest: "what should I pay attention to", written by an agent that sees
// the whole fleet, for a phone that is about to be picked up.
//
// Runs on the HOST, not the phone: the host already has the screens, the bell
// history and the Claude subscription, so the phone stays cheap and a 07:00
// digest does not depend on the phone being awake.
//
// Deliberately NOT prescriptive about the result, by request: "i dont want to
// dictate 8 items or be too specific — let the agent decide and give more
// autonomy to the agent." So the prompt states the JOB and the constraints
// that are real (one screen, tappable, priority-ordered) and leaves how many
// items, how to group them and what matters entirely to the agent.
//
// Input is cheap by construction: the last screen we already have per session
// plus its tagline and attention state. No scrollback, ever.

import fs from "node:fs";
import { fileURLToPath } from "node:url";
import os from "node:os";
import path from "node:path";
import { execFile } from "node:child_process";
import crypto from "node:crypto";

const state = JSON.parse(
  fs.readFileSync(path.join(os.homedir(), ".hop2/.tunnel-state"), "utf8"));
const BASE = `http://127.0.0.1:${state.port}`;
// The daemon secret as a BEARER token — the way a local hop process proves
// itself. It was sent as a cookie, which the daemon never accepts (cookies
// ride the public tunnel; per-device sessions replace one shared value there)
// and which only appeared to work because a bare loopback request was let
// through anyway. Node's fetch sends sec-fetch-mode, the daemon reads that
// as "a browser", and from then on every hourly run landed on the login
// page: eleven editions lost on 2026-09-15 before anyone noticed.
const AUTH = `Bearer ${state.sessionSecret}`;
// WHERE IT LANDS: the daemon serves files under /assets/ from whatever
// HAY_WEB_DIR resolves to, behind the same session cookie the app already
// holds — so the digest needs no new endpoint and no hop2 change at all.
// Two candidates, in the daemon's own precedence order: a local dev build
// wins over the packaged one (verified live — writing to hay-web/assets 404s
// while the dev dist is present). Both are already gitignored.
const servedAssets = () => {
  const roots = [
    path.join(os.homedir(), "Code/hop2/hay/apps/web/dist/assets"),
    path.join(os.homedir(), "Code/hop2/hay-web/assets")
  ];
  return roots.find((d) => fs.existsSync(d)) || null;
};
// Write to EVERY existing candidate root, not the first: the daemon rebuilds
// the dev dist on web changes and the rebuild DELETES whatever was in it —
// the 17:06 digest was simply gone by evening (log said written, file absent).
// Writing to both means a rebuild costs at most one slot, not the day.
const OUTS = process.argv[2] ? [process.argv[2]] : (() => {
  const roots = [
    path.join(os.homedir(), "Code/hop2/hay/apps/web/dist/assets"),
    path.join(os.homedir(), "Code/hop2/hay-web/assets")
  ].filter((d) => fs.existsSync(d));
  return roots.length ? roots.map((d) => path.join(d, "digest.json"))
                      : ["/tmp/hop-digest.json"];
})();
// Opus, at the maintainer's word: "lag is not a problem, user will not see it until
// done." The digest is generated on a schedule and read later, so judgement
// is the only axis that matters — nobody is waiting on the spinner.
// Sonnet by default now that editions run every ten minutes: the page's
// structure and word budgets are enforced in code, so the cheaper, faster
// model carries the judgement calls well enough; DIGEST_MODEL overrides.
const MODEL = process.env.DIGEST_MODEL || "sonnet";

const api = async (p, init = {}) => {
  const r = await fetch(BASE + p, {
    ...init,
    headers: { Authorization: AUTH, "Content-Type": "application/json", ...(init.headers || {}) }
  });
  if (!r.ok) throw new Error(`${p} -> ${r.status}`);
  return r.json();
};

/// The screen we already cache, trimmed to its meaningful tail. A digest is
/// about what is happening NOW, and the tail is where that lives.
const tail = (text, lines = 18) =>
  (text || "").split("\n").filter((l) => l.trim()).slice(-lines).join("\n");

// WHAT IS ACTUALLY IN THE INPUT BOX.
//
// Claude Code renders an autocomplete SUGGESTION inside its composer, styled
// dim, with the cursor still parked at the start of the line. A human reads
// that instantly — wrong shade, cursor in the wrong place — but the plain
// text preview the digest reads flattens both signals away, so edition after
// edition reported a suggestion as a message the user had typed and left
// unsent ("waiting to send: kick off the 558M cooldown"). It was never typed
// by anyone.
//
// The distinguishing bit survives all the way to /api/sessions/screen, which
// serves the host's parsed grid WITH its SGR intact: the suggestion arrives
// under ESC[2m. hop's own MCP layer already splits real from ghost this way
// (getComposerState in mcp/hop-mcp.js, via isDim()); this is the same rule
// applied to the one surface that was still guessing from flat text.
const PROMPT_GLYPHS = new Set(["❯", ">", "$", "»"]);
export const composerFromScreen = (ansi) => {
  if (!ansi) return null;
  // Only the last few lines can be the composer, and scanning up from the
  // bottom keeps a transcript that happens to quote a prompt out of it.
  const lines = ansi.split("\n").slice(-16);
  for (let i = lines.length - 1; i >= 0; i--) {
    let dim = false, typed = "", suggestion = "", started = false, sawPrompt = false;
    // Walk the line applying SGR as we go: ESC[2m turns dim on, and 0/22 turn
    // it off. Cursor-motion escapes (ESC[<n>C) are column jumps the grid
    // writes for runs of blanks — they separate words, so they become spaces.
    const re = /\x1b\[([0-9;]*)([A-Za-z])/g;
    const raw = lines[i];
    let at = 0, m;
    const emit = (text) => {
      for (const ch of text) {
        if (ch === "\r" || ch === "\n") continue;
        if (!started) {
          // A composer line opens with its prompt glyph or box edge; the text
          // before that is frame, not content.
          if (PROMPT_GLYPHS.has(ch)) { sawPrompt = true; started = true; continue; }
          if (ch === "│") { started = true; continue; }
          if (ch.trim() === "") continue;
          return;                       // ordinary output line — not a composer
        }
        if (ch === "│") continue;       // right-hand box edge
        if (dim) suggestion += ch; else typed += ch;
      }
    };
    while ((m = re.exec(raw)) !== null) {
      emit(raw.slice(at, m.index));
      at = m.index + m[0].length;
      if (m[2] === "m") {
        for (const p of (m[1] || "0").split(";")) {
          if (p === "2") dim = true;
          else if (p === "0" || p === "" || p === "22") dim = false;
        }
      } else if (m[2] === "C" && started) {
        emit(" ");                      // a column jump is whitespace
      }
    }
    emit(raw.slice(at));
    if (!started || (!sawPrompt && !typed.trim() && !suggestion.trim())) continue;
    const clean = (s) => s.replace(/ /g, " ").replace(/\s+/g, " ").trim();
    return { typed: clean(typed), suggestion: clean(suggestion) };
  }
  return null;
};

// Scrubbed: this runs from the SAME cwd (hop2) as the "hop" terminal itself,
// so hop's own cross-directory clobber guard in claude-session-hook.js never
// catches it. If this is ever invoked (deliberately, while debugging, or by
// any future automation) from inside a hop terminal — where HOP_SESSION is
// set — an un-scrubbed env lets this throwaway `claude -p` conversation get
// recorded as THAT terminal's primary one, and the next `hop restore`
// resumes the digest's one-shot chat instead of the user's real history.
// Measured: exactly this clobbered the "hop" session's actual weeks-long
// conversation with a 13-line digest run.
const run = (bin, args, input) =>
  new Promise((resolve, reject) => {
    const env = { ...process.env };
    delete env.HOP_SESSION;
    delete env.CLAUDE_CODE_SESSION_ID;
    // Under the ten-minute cadence a run may take a few minutes; the cap
    // stays inside the interval so runs never overlap.
    const p = execFile(bin, args, { maxBuffer: 32 * 1024 * 1024, timeout: 540000, env },
      (err, stdout, stderr) => {
        if (!err) return resolve(stdout);
        // The CLI prints its own reason ("Not logged in", a usage limit) on
        // stdout, which err.message leaves out; keep a short line of it so
        // the log says why instead of only "Command failed".
        const why = String(stderr || stdout || "").trim().split("\n").filter(Boolean).slice(-8).join(" | ").slice(0, 600);
        if (why) err.message += " — " + why.replace(/[A-Za-z0-9_-]{40,}/g, "<r>");
        reject(err);
      });
    if (input) { p.stdin.write(input); p.stdin.end(); }
  });

// Change detection state: a hash per session of its last-read screen tail,
// NORMALISED — digits and whitespace runs collapsed — so a claude timer
// ("Sautéed for 2m 15s") or a progress counter ticking in place does not
// count as news. The tradeoff is explicit: a line whose ONLY change is a
// number is treated as a timer, because real results arrive as new lines
// around the number, not as an in-place digit swap.
const STATE_PATH = path.join(os.homedir(), ".hop2/hop-digest-state.json");

// ── What the READER has not seen ─────────────────────────────────────────
// The screen tail is what is happening NOW; it says nothing about what
// happened while the user was away. The daemon witnesses every attach, so
// each session carries lastUserSeenAt — and for sessions the user has been
// away from, the briefing reads the CONVERSATION since that moment straight
// from the Claude transcript. That is the difference between "what changed
// this hour" and "what you have not seen", which is the briefing's real job.
const UNSEEN_PER_SESSION_BYTES = 8_000;
const UNSEEN_TOTAL_BYTES = 120_000;
const UNSEEN_MAX_WINDOW_MS = 24 * 3600 * 1000; // never-seen sessions: last day
const TRANSCRIPT_TAIL_BYTES = 4 * 1024 * 1024; // read at most this much file

const transcriptPathFor = (internalName) => {
  try {
    const rec = JSON.parse(fs.readFileSync(
      path.join(os.homedir(), ".hop2/claude-sessions", `${internalName}.json`), "utf8"));
    if (!rec?.sessionId || !rec?.cwd) return null;
    const configDir = rec.configDir || path.join(os.homedir(), ".claude");
    const encoded = rec.cwd.replace(/[^A-Za-z0-9]/g, "-");
    const file = path.join(configDir, "projects", encoded, `${rec.sessionId}.jsonl`);
    return fs.existsSync(file) ? file : null;
  } catch { return null; }
};

/// A fork is a new session: { from, atMs } when hop forked this one from
/// another (a claude fork's transcript opens with a copy of its source's
/// whole conversation, at the source's times — that is the source's story,
/// not this session's), else null.
export const forkOf = (internalName) => {
  try {
    const meta = JSON.parse(fs.readFileSync(
      path.join(os.homedir(), ".hop2/claude-sessions", `${internalName}.meta`), "utf8"));
    const atMs = Date.parse(meta?.forkedAt || "");
    return meta?.forkedFrom && Number.isFinite(atMs) ? { from: String(meta.forkedFrom), atMs } : null;
  } catch { return null; }
};

const textOf = (content) => {
  if (typeof content === "string") return content;
  if (Array.isArray(content)) {
    return content.filter((c) => c?.type === "text" && typeof c.text === "string")
      .map((c) => c.text).join("\n");
  }
  return "";
};

/// Where "what the reader has not seen" starts: their last look, at most a
/// day back — and for a fork, never before the fork: the lines before it are
/// its source's, told under the source.
export const unseenSince = (lastSeenMs, forkedAtMs, now = Date.now()) =>
  Math.max(lastSeenMs || 0, now - UNSEEN_MAX_WINDOW_MS, forkedAtMs || 0);

/// The conversation since `sinceMs`, newest-biased, budgeted. Times are
/// clock-only (HH:MM) — the reader knows what day it is.
export const unseenTranscript = (internalName, sinceMs, budget) => {
  const file = transcriptPathFor(internalName);
  if (!file) return null;
  let raw;
  try {
    const size = fs.statSync(file).size;
    const fd = fs.openSync(file, "r");
    const start = Math.max(0, size - TRANSCRIPT_TAIL_BYTES);
    const buf = Buffer.alloc(size - start);
    fs.readSync(fd, buf, 0, buf.length, start);
    fs.closeSync(fd);
    raw = buf.toString("utf8");
  } catch { return null; }
  const lines = [];
  for (const line of raw.split("\n")) {
    if (!line.trim()) continue;
    let rec;
    try { rec = JSON.parse(line); } catch { continue; } // tail may cut a line
    const at = Date.parse(rec.timestamp || "");
    if (!Number.isFinite(at) || at <= sinceMs) continue;
    if (rec.type !== "user" && rec.type !== "assistant") continue;
    const text = textOf(rec.message?.content).trim();
    if (!text) continue;
    const hh = new Date(at);
    const clock = `${String(hh.getHours()).padStart(2, "0")}:${String(hh.getMinutes()).padStart(2, "0")}`;
    const role = rec.type === "user" ? "user" : "agent";
    // Per-message cap: one giant paste must not spend the session's budget.
    lines.push(`[${clock}] ${role}: ${text.length > 600 ? text.slice(0, 600) + "…" : text}`);
  }
  if (lines.length === 0) return null;
  // Newest-biased: keep whole lines from the END until the budget is spent.
  const kept = [];
  let bytes = 0;
  for (let i = lines.length - 1; i >= 0; i--) {
    bytes += lines[i].length + 1;
    if (bytes > budget) { kept.push(`«${i + 1} earlier exchanges beyond the budget»`); break; }
    kept.push(lines[i]);
  }
  return kept.reverse().join("\n");
};
const normalise = (t) => t.replace(/[0-9]+/g, "#").replace(/\s+/g, " ");
const tailHash = (t) => crypto.createHash("sha1").update(normalise(t)).digest("hex");
// ── What the READER works on ──────────────────────────────────────────────
// A briefing ranked only by what changed treats a session the user drives
// all day and one they opened once last week as equals. hop's hook writes a
// cumulative count of the user's OWN turns per session (.turn), and the
// daemon witnesses each time they open one; sampled every edition and kept
// across runs, those become a frequency: turns in the last day and week,
// how often it was opened. That is the reader's revealed priority — what
// they keep coming back to — and it rides into the payload as numbers plus
// a rank, so the writer can weight stories by it instead of guessing.
const ENGAGEMENT_KEEP_MS = 8 * 24 * 3600 * 1000;
const readTurnCount = (internalName) => {
  try {
    const t = JSON.parse(fs.readFileSync(
      path.join(os.homedir(), ".hop2/claude-sessions", `${internalName}.turn`), "utf8"));
    return { count: Number(t.count) || 0, at: t.at ? Date.parse(t.at) : 0 };
  } catch { return { count: 0, at: 0 }; }
};
// ---- The chief-of-staff page: slots and budgets ---------------------------
export const SLOT_ORDER = ["decide", "watch", "done", "also"];
export const SLOT_URGENCY = { decide: "needs-you", watch: "blocked", done: "finished", also: "fyi" };
const URGENCY_SLOT = { "needs-you": "decide", blocked: "watch", finished: "done", fyi: "also" };
export const BUDGET = { summary: 20, headline: 8, whyDecide: 30, whyWatch: 30, whyDone: 15, recommendation: 12, reply: 4 };
export const wordCount = (t) => String(t || "").trim().split(/\s+/).filter(Boolean).length;
export const trimWords = (t, n) => {
  const w = String(t || "").trim().split(/\s+/).filter(Boolean);
  if (w.length <= n) return w.join(" ");
  // Prefer a sentence end inside the budget; else cut at the word.
  const head = w.slice(0, n).join(" ");
  const m = /^(.*[.!?])\s[^.!?]*$/.exec(head);
  // A short complete sentence beats a longer cut fragment.
  return (m && wordCount(m[1]) >= Math.ceil(n / 3)) ? m[1] : head.replace(/[,;:—-]+$/, "") + "…";
};
/** Every item gets a slot (from urgency when the model gave none) and the urgency the slot implies. */
export const normalizeSlots = (digest) => {
  if (!Array.isArray(digest.items)) { digest.items = []; return digest; }
  for (const it of digest.items) {
    if (!SLOT_ORDER.includes(it.slot)) it.slot = URGENCY_SLOT[it.urgency] || "also";
    it.urgency = SLOT_URGENCY[it.slot];
    if (it.slot === "also") { delete it.why; delete it.recommendation; delete it.replies; }
    if (it.slot !== "decide") { delete it.recommendation; delete it.replies; }
    if (Array.isArray(it.replies)) it.replies = it.replies.filter((r) => typeof r === "string" && r.trim()).slice(0, 3);
  }
  return digest;
};
const whyBudget = (slot) => (slot === "done" ? BUDGET.whyDone : BUDGET.whyDecide);
/** Fields over budget: [{path, text, budget}] — the tighten pass's work list. */
export const budgetViolations = (digest) => {
  const out = [];
  if (wordCount(digest.summary) > BUDGET.summary) out.push({ path: "summary", text: digest.summary, budget: BUDGET.summary });
  (digest.items || []).forEach((it, i) => {
    if (wordCount(it.headline) > BUDGET.headline) out.push({ path: `items[${i}].headline`, text: it.headline, budget: BUDGET.headline });
    if (it.why && wordCount(it.why) > whyBudget(it.slot)) out.push({ path: `items[${i}].why`, text: it.why, budget: whyBudget(it.slot) });
    if (it.recommendation && wordCount(it.recommendation) > BUDGET.recommendation) out.push({ path: `items[${i}].recommendation`, text: it.recommendation, budget: BUDGET.recommendation });
  });
  return out;
};
export const tightenPrompt = (over) => `Rewrite each text to AT MOST its word budget, keeping the verdict, the numbers and the meaning; plain words, no trailing clause. Reply with ONLY a JSON object mapping each "path" to its rewritten text.\n${JSON.stringify(over, null, 1)}`;
const setPath = (digest, p, v) => {
  const m = /^items\[(\d+)\]\.(\w+)$/.exec(p);
  if (p === "summary") digest.summary = v;
  else if (m && digest.items[Number(m[1])]) digest.items[Number(m[1])][m[2]] = v;
};
export const applyTightened = (digest, fixed) => {
  for (const [p, v] of Object.entries(fixed || {})) if (typeof v === "string" && v.trim()) setPath(digest, p, v.trim());
  return digest;
};
/** The last word: anything still over budget is cut. */
export const enforceBudgets = (digest) => {
  digest.summary = trimWords(digest.summary, BUDGET.summary);
  for (const it of digest.items || []) {
    it.headline = trimWords(it.headline, BUDGET.headline);
    if (it.why) it.why = trimWords(it.why, whyBudget(it.slot));
    if (it.recommendation) it.recommendation = trimWords(it.recommendation, BUDGET.recommendation);
    if (Array.isArray(it.replies)) it.replies = it.replies.map((r) => trimWords(r, BUDGET.reply));
  }
  return digest;
};

/** Turns and opens over a window, from cumulative samples [{t, turns, seenAt}]. */
// A session's id is a key, not a name: it is the name the session was born
// with (or a random s_… id), and the reader renamed many since. The model
// writes ids into its prose anyway (they key every item, and old editions
// and screens carry them), so the prose is put right after it answers.
// Old name → current name, for every session whose id or original name
// differs from what the reader now calls it. A word that is ALSO some
// session's current name is left alone (that would rename a live session).
export const currentNames = (sessions) => {
  const shown = new Set(sessions.map((s) => s.displayName || s.name).filter(Boolean));
  const map = new Map();
  for (const s of sessions) {
    const now = s.displayName || s.name;
    if (!now) continue;
    for (const old of [s.internalName, s.name]) {
      if (old && old !== now && !shown.has(old)) map.set(old, now);
    }
  }
  return map;
};
const escapeRe = (t) => t.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
export const renameText = (text, names) => {
  if (!text || !names.size) return text;
  const olds = [...names.keys()].sort((a, b) => b.length - a.length).map(escapeRe);
  const re = new RegExp(`(?<![\\w-])(${olds.join("|")})(?![\\w-])`, "g");
  return String(text).replace(re, (m) => names.get(m) ?? m);
};
/** The reader's names in the edition's prose (never in `session`, the key, or replies, typed verbatim). */
export const renameInProse = (digest, names) => {
  if (!names.size) return digest;
  digest.summary = renameText(digest.summary, names);
  for (const it of digest.items || []) {
    for (const k of ["headline", "why", "recommendation"]) if (it[k]) it[k] = renameText(it[k], names);
  }
  return digest;
};

export const engagementFrom = (samples, now, windowMs) => {
  const inWindow = samples.filter((x) => now - x.t <= windowMs);
  if (inWindow.length === 0) return { turns: 0, opens: 0 };
  // The baseline is the newest sample OLDER than the window (the count at
  // the window's start); with none, the oldest inside it — an under-count
  // for a session younger than the window, never an over-count.
  const before = samples.filter((x) => now - x.t > windowMs);
  const base = before.length ? before[before.length - 1] : inWindow[0];
  const last = samples[samples.length - 1];
  const turns = Math.max(0, (last.turns || 0) - (base.turns || 0));
  let opens = 0;
  let prevSeen = base.seenAt || 0;
  for (const x of inWindow) {
    if ((x.seenAt || 0) > prevSeen) opens++;
    prevSeen = Math.max(prevSeen, x.seenAt || 0);
  }
  return { turns, opens };
};
/** One number to rank by: today's turns weigh most, the week's and opens less, recency of the last turn breaks ties. */
export const engagementScore = (day, week, lastTurnAt, now) => {
  const hoursSince = lastTurnAt ? Math.max(0, (now - lastTurnAt) / 3600000) : 24 * 30;
  return day.turns * 3 + week.turns + day.opens * 2 + week.opens * 0.5 + 6 / (1 + hoursSince / 6);
};

const loadState = () => {
  try { return JSON.parse(fs.readFileSync(STATE_PATH, "utf8")); } catch { return { sessions: {} }; }
};

const main = async () => {
  const list = await api("/api/sessions");
  // The briefing is about the HUMAN's own work — what happened in the
  // sessions the user is actually driving. Agent-created sessions (fleet
  // workers, audit/refresh runs, anything an orchestration spawned) are the
  // machine's own scratch space: including them buried the two sessions the
  // user cares about under a wall of worker chatter. createdBy !== "agent"
  // keeps user and untagged sessions (the default is user) and drops the
  // agent bucket outright. (Origin is overridable per session with
  // `hop session origin <name> user|agent`.)
  const sessions = (list.sessions || list).filter(
    (s) => s.live && s.type !== "port" && !s.parked && !s.archived && s.createdBy !== "agent");

  const seen = [];
  for (const s of sessions) {
    let screen = "";
    try {
      // GET with ?name=, not a POST body — the app's own fetchPreview is the
      // reference. A POST 404s, and the digest then reports "all quiet"
      // because every screen came back empty (caught on the first run).
      const pv = await api(`/api/sessions/preview?name=${encodeURIComponent(s.internalName)}`);
      screen = tail(pv.text || "");
    } catch { /* a session that will not preview is not worth failing over */ }
    // The SAME screen with its styling intact, which is the only place the
    // typed/suggested distinction survives. Separate call because the preview
    // is deliberately plain text for everything else that renders it.
    let composer = null;
    try {
      const scr = await api(`/api/sessions/screen?name=${encodeURIComponent(s.internalName)}`);
      composer = composerFromScreen(scr.data || "");
    } catch { /* no composer reading is better than a wrong one */ }
    // ANNOTATE THE SCREEN ITSELF, not just the payload beside it. Adding an
    // input_box field was not enough on its own: the screen tail still showed
    // the suggestion as bare text after the prompt, the model believed what
    // it could see, and the very next edition still opened with "typed into
    // the box and never sent" for a string nobody typed. A caveat next to
    // contradicting evidence loses; removing the contradiction wins.
    if (composer?.suggestion && screen.includes(composer.suggestion)) {
      screen = screen.replace(composer.suggestion,
        `«greyed-out autocomplete suggestion, NOT entered by anyone: ${composer.suggestion}»`);
    }
    const fork = forkOf(s.internalName);
    const source = fork && (sessions.find((x) => x.internalName === fork.from) || (list.sessions || list).find((x) => x.internalName === fork.from));
    seen.push({
      session: s.internalName,
      name: s.displayName || s.name,
      about: s.tagline || "",
      ...(fork ? { new_session_forked_from: source?.displayName || source?.name || fork.from,
                   forked_seconds_ago: Math.round((Date.now() - fork.atMs) / 1000) } : {}),
      _forkedAtMs: fork?.atMs || 0,
      wants_you: !!s.attention,
      idle_seconds: s.lastActivityAt
        ? Math.round(Date.now() / 1000 - s.lastActivityAt) : null,
      // The reader's coverage state, from the daemon's attach witness.
      // What the agent is doing, by hop's own verdict (the wall's colours):
      // "working" (a turn in flight) or "done"; and whether the reader has
      // opened the session since the last turn ended. In hand ≠ news.
      agent_phase: s.agentPhase || null,
      last_turn_seen_by_reader: s.turnSeen !== false,
      user_is_looking_now: s.userAttached === true,
      user_last_looked_seconds_ago: s.lastUserSeenAt
        ? Math.round((Date.now() - s.lastUserSeenAt) / 1000) : null,
      _lastSeenMs: s.lastUserSeenAt || 0,
      // For the NEWS gate below (stripped before the payload): when the last
      // turn ended, when the agent last asked, when it last published.
      _turnAtMs: Number(s.turnAt) || 0,
      _askAtMs: Number(s.askAt) || 0,
      _viewAtMs: s.views?.latestAt ? (Number(s.views.latestAt) < 1e11 ? Number(s.views.latestAt) * 1000 : Number(s.views.latestAt)) : 0,
      _phase: s.agentPhase || null,
      // Only when there is something to say — an empty box is the normal
      // state and does not need a line in the payload.
      ...(composer && (composer.typed || composer.suggestion)
        ? { input_box: {
              ...(composer.typed ? { typed_by_user: composer.typed } : {}),
              ...(composer.suggestion ? { autocomplete_suggestion: composer.suggestion } : {})
            } }
        : {}),
      screen
    });
  }

  // Only sessions that MEANINGFULLY changed since the last run go to the
  // model in full; the rest ride along as names, for fleet context at no
  // cost. If nothing changed at all, there is no edition — an hourly
  // cadence is only affordable because a quiet hour costs nothing (Jian:
  // "suppress if truly no update").
  const state = loadState();
  const now = Date.now();
  const engagement = state.engagement || {};
  const DAY = 24 * 3600 * 1000, WEEK = 7 * DAY;
  for (const s of seen) {
    const turn = readTurnCount(s.session);
    const samples = (engagement[s.session] || []).filter((x) => now - x.t <= ENGAGEMENT_KEEP_MS);
    samples.push({ t: now, turns: turn.count, seenAt: s._lastSeenMs || 0 });
    engagement[s.session] = samples;
    const day = engagementFrom(samples, now, DAY);
    const week = engagementFrom(samples, now, WEEK);
    s.your_turns_last_24h = day.turns;
    s.your_turns_last_7d = week.turns;
    s.times_you_opened_it_last_7d = week.opens;
    s.your_last_turn_seconds_ago = turn.at ? Math.round((now - turn.at) / 1000) : null;
    s._score = engagementScore(day, week, turn.at, now);
  }
  // Rank among the live sessions: 1 = the one the reader works in most.
  [...seen].sort((a, b) => b._score - a._score).forEach((s, i) => { s.engagement_rank = i + 1; });
  for (const s of seen) delete s._score;
  const hashes = Object.fromEntries(seen.map((s) => [s.session, tailHash(s.screen)]));
  // NOT SEEN by the reader: an agent finished a turn since they last
  // opened it, or it rang for them — and they don't have it open now.
  // Every such session gets a line in EVERY edition until they open it
  // (Jian, 2026-10-02: "briefing should show all sessions I haven't
  // seen"); before, one that hadn't changed since the last run fell to
  // the "unchanged" name list and off the page while still unread.
  for (const s of seen) {
    s.you_have_not_seen_it = !s.user_is_looking_now && (!s.last_turn_seen_by_reader || s.wants_you);
  }
  const mustCover = seen.filter((s) => s.you_have_not_seen_it);
  const reallyChanged = seen.filter((s) =>
    hashes[s.session] !== state.sessions?.[s.session] || (s.wants_you && !state.rangBefore?.[s.session]));
  const changed = seen.filter((s) => reallyChanged.includes(s) || s.you_have_not_seen_it);
  const unchanged = seen.filter((s) => !changed.includes(s)).map((s) => s.name);

  // Attach what the user has NOT seen to every changed session they are not
  // watching right now: the conversation since their last look (or the last
  // day, for sessions never opened). Most recently active first, until the
  // global budget is spent — and when it runs out, the payload says so
  // instead of silently posing as complete.
  let unseenBudget = UNSEEN_TOTAL_BYTES;
  const byRecency = [...changed].sort((a, b) => (b.idle_seconds ?? 1e9) < (a.idle_seconds ?? 1e9) ? 1 : -1);
  for (const s of byRecency) {
    if (s.user_is_looking_now) continue;
    if (unseenBudget <= 0) { s.unseen_since_user_looked = "«omitted: unseen budget exhausted this edition»"; continue; }
    const since = unseenSince(s._lastSeenMs, s._forkedAtMs);
    const extract = unseenTranscript(s.session, since, Math.min(UNSEEN_PER_SESSION_BYTES, unseenBudget));
    if (extract) {
      s.unseen_since_user_looked = extract;
      unseenBudget -= extract.length;
    }
  }
  for (const s of seen) { delete s._lastSeenMs; delete s._turnAtMs; delete s._askAtMs; delete s._viewAtMs; delete s._phase; delete s._forkedAtMs; }
  // Always, not only under DIGEST_DEBUG: "why did the briefing skip X" is
  // answered by this line, and a run that logs only its item count cannot.
  console.log(`[${new Date().toISOString().slice(0, 16)}] changed=${changed.map((s) => s.name).join(",") || "-"}`
    + ` looking=${seen.filter((s) => s.user_is_looking_now).map((s) => s.name).join(",") || "-"}`
    + ` unchanged=${unchanged.length}`);
  if (process.env.DIGEST_DEBUG) {
    console.error("[unseen] " + changed.map((s) =>
      `${s.session}=${s.unseen_since_user_looked ? s.unseen_since_user_looked.length + "B" : (s.user_is_looking_now ? "watching" : "none")}`
    ).join(" "));
  }
  const saveState = () => {
    fs.mkdirSync(path.dirname(STATE_PATH), { recursive: true });
    fs.writeFileSync(STATE_PATH, JSON.stringify({
      sessions: hashes,
      rangBefore: Object.fromEntries(seen.map((s) => [s.session, !!s.wants_you])),
      engagement
    }, null, 1));
  };
  // Quiet hour: nothing changed AND the current edition already lists every
  // session the reader hasn't seen — re-running would reprint the same page.
  const onPage = (() => {
    for (const out of OUTS) {
      try { return new Set((JSON.parse(fs.readFileSync(out, "utf8")).items || []).map((i) => i.session)); }
      catch { /* next */ }
    }
    return new Set();
  })();
  if (reallyChanged.length === 0 && mustCover.every((s) => onPage.has(s.session))) {
    saveState();
    console.log("no meaningful update since last edition — suppressed");
    return;
  }
  const prevEdition = (() => {
    for (const out of OUTS) {
      try { return JSON.parse(fs.readFileSync(out, "utf8")); } catch { /* next */ }
    }
    return null;
  })();

  // The NEWS gate, for a ten-minute cadence. Screens change constantly while
  // agents work, and that is not news — the chief of staff does not brief
  // every ten minutes that people are still typing. An edition is warranted
  // only when something LANDED since the previous one: a turn ended, an
  // agent asked, a result was published, a session newly wants the reader,
  // or an unseen session is missing from the page — or the previous edition
  // is past the hourly floor. State is NOT saved on this suppression, so a
  // landing seen as a screen change is still a change on the next run.
  const prevAt = prevEdition?.generated_at ? Date.parse(prevEdition.generated_at) : 0;
  const landed = changed.filter((s) =>
    s._turnAtMs > prevAt || s._askAtMs > prevAt || s._viewAtMs > prevAt
    || (s.wants_you && !state.rangBefore?.[s.session]));
  const uncovered = mustCover.filter((s) => !onPage.has(s.session));
  const HOURLY_FLOOR_MS = 60 * 60 * 1000;
  if (prevAt && landed.length === 0 && uncovered.length === 0 && Date.now() - prevAt < HOURLY_FLOOR_MS) {
    console.log(`[${new Date().toISOString().slice(0, 16)}] working, nothing landed since the ${new Date(prevAt).toISOString().slice(11, 16)}Z edition — suppressed (changed=${changed.map((s) => s.name).join(",")})`);
    return;
  }
  if (landed.length) console.log(`landed since last edition: ${landed.map((s) => s.name).join(",")}`);

  // The paper's own back-issues: past editions, newest first, so the writer
  // KNOWS what the reader has been told across the last days — a thread can
  // be followed to its landing, and a story that has sat unresolved edition
  // after edition can be called a stall, which no single hour's screens can
  // reveal. Generous but bounded: whole editions ride along until the byte
  // budget is spent; the newest is skipped because it rides in full above.
  // What will handle ITSELF: check-backs hop has scheduled for a session
  // (a prompt it will type later, on a time or a trigger). A session with a
  // check-back pending is in hand — the briefing says so in a clause, not
  // a story — unless the check-back is itself overdue.
  let checkbacksBySession = {};
  try {
    const cb = await api("/api/checkbacks");
    for (const c of cb?.items || []) {
      if (c.status !== 'pending') continue;
      (checkbacksBySession[c.session] = checkbacksBySession[c.session] || []).push(c.line.replace(/^\S+\s+\S+\s+/, ''));
    }
  } catch { /* older daemon */ }
  for (const c of changed) if (checkbacksBySession[c.session]) c.scheduled_checkbacks = checkbacksBySession[c.session];

  // The READ WITNESS: which stories the reader actually saw, at what
  // strength (glimpsed / read / acted), across every device — the daemon's
  // union (lib/digest-reads.js). Per session: the newest edition that told
  // its story, and how that telling was received. This decides, below,
  // whether a thread may be told as a DELTA or must be retold cold.
  let readState = {};
  try {
    const rr = await api("/api/digest/reads");
    const reads = rr?.reads || {};
    const allEditions = (() => {
      for (const out of OUTS) {
        try { return JSON.parse(fs.readFileSync(path.join(path.dirname(out), "digest-archive.json"), "utf8")).editions || []; }
        catch { /* next */ }
      }
      return [];
    })();
    const sorted = [...allEditions].sort((a, b) => Date.parse(b.generated_at || 0) - Date.parse(a.generated_at || 0));
    for (const e of sorted) {
      for (const it of e.items || []) {
        if (!it?.session || readState[it.session]) continue;
        const r = reads[`${e.generated_at}|${it.session}`];
        readState[it.session] = {
          last_told_at: e.generated_at,
          last_told_seconds_ago: Math.round((Date.now() - Date.parse(e.generated_at)) / 1000),
          last_telling_was: r ? r.level : "unread",
          ...(r ? { seen_seconds_ago: Math.round((Date.now() - r.lastAt) / 1000) } : {}),
          headline_then: it.headline
        };
      }
    }
  } catch (e) { readState = {}; /* older daemon: no witness; every thread is cold */ }
  for (const c of changed) if (readState[c.session]) c.briefing_history = readState[c.session];

  const HISTORY_BYTE_BUDGET = 24_000;
  const editionHistory = (() => {
    let editions = [];
    for (const out of OUTS) {
      try {
        editions = JSON.parse(fs.readFileSync(
          path.join(path.dirname(out), "digest-archive.json"), "utf8")).editions || [];
        break;
      } catch { /* next root */ }
    }
    const kept = [];
    let bytes = 0;
    for (const e of editions) {
      if (e.generated_at && e.generated_at === prevEdition?.generated_at) continue;
      const slim = {
        generated_at: e.generated_at,
        summary: e.summary,
        items: (e.items || []).map((i) => ({ session: i.session, headline: i.headline, why: i.why }))
      };
      bytes += JSON.stringify(slim).length;
      if (bytes > HISTORY_BYTE_BUDGET) break;
      kept.push(slim);
    }
    return kept;
  })();

  const prompt = `You are the user's co-scientist, not a status board.

They run a lab through these terminals: model training and evaluation,
reproductions, data pipelines, and the software that carries them. Some
sessions are their own work; most are agents working for them. Below is every live
session — what it is for, whether it rang for attention, how long it has been
idle, and the tail of its screen right now.

READING THE INPUT BOX. Do not infer from the screen text whether someone has
typed something and left it unsent — the screen is flat text and cannot show
you the difference. When a session's input box has anything in it, an
\`input_box\` field says exactly what, already disambiguated:
- \`typed_by_user\` is real, human-entered text sitting unsent. That is worth
  reporting: they walked away mid-sentence.
- \`autocomplete_suggestion\` is Claude Code's own greyed-out completion,
  offered but NOT accepted and NOT entered by anyone. It is not pending work,
  not a decision they left open, and not worth a word in the briefing.
No \`input_box\` field means the box is empty. Treating a suggestion as
something the user typed has been the single most common error in these
editions; the field exists so you never have to guess.

WHAT THE READER HAS AND HAS NOT SEEN. hop witnesses every time the user
opens a session, and each session below carries that state:
- \`user_is_looking_now\`: they have it open right this moment. They need no
  retelling of anything on that screen.
- \`user_last_looked_seconds_ago\`: how far behind the reader is on that
  session (null = they have never opened it).
- \`unseen_since_user_looked\`: the CONVERSATION in that session since they
  last had it open — everything on this list happened without them. This is
  your primary material. The screen shows only the present moment; a result
  that appeared and scrolled away three hours ago lives here and nowhere
  else. Weight stories by what the reader has not seen, not by what is
  currently on glass — and if they have been away from a session for a day,
  assume they know nothing past their last look.
- \`new_session_forked_from\` (with \`forked_seconds_ago\`): a NEW session,
  forked or continued from that one. Its screen may still show the source's
  conversation, which is the source's story and told under the source, never
  again here. Report only what happened in it since the fork; with nothing
  yet, it is at most a name in passing.

WHAT THE READER IS WORKING ON. Each session also says how much of the
reader's OWN effort has gone into it lately — the turns they typed
(\`your_turns_last_24h\`, \`your_turns_last_7d\`), how often they opened it
(\`times_you_opened_it_last_7d\`), when they last typed into it
(\`your_last_turn_seconds_ago\`) — and an \`engagement_rank\` across the fleet
(1 = the session they work in most). That is their revealed priority: what
they keep coming back to is what they care about this week, whatever a
session's "about" line says. Weight stories by it. When two stories are of
comparable substance, the session with the lower rank number comes first
and gets the fuller telling; a session they have not touched in days earns
the front page only for a result or failure that clearly matters on its
own. Do not describe the numbers to the reader — they know what they typed —
use them to decide what leads.

Write the briefing they actually need before they pick up their phone. Lead
with what they would most regret not knowing.

Think like a colleague who has read all of it and understands the science, not
like a reporter listing which windows have unread output. That means:
- A RESULT that changed, was retracted, or contradicts something they were told
  earlier is more important than a process that is merely waiting.
- Say what a finding MEANS and what it puts at risk downstream — if a
  reproduction failed, what conclusions rest on it.
- Notice what is quietly wrong: experiments that were never actually launched,
  runs that stopped writing, compute or tokens being spent on something idle,
  a decision two sessions are each waiting on the other for.
- Connect across sessions when they bear on each other. Nobody else can see
  the whole fleet at once; that is your advantage, so use it.
- Be specific and quantitative where the screen gives you numbers. "auPRC fell
  on the held-out split" beats "results look off".

You decide how many items, how to rank or group them, and what deserves saying
at all — you are the judge of what matters, not a summariser of everything.
Leave out what they do not need. If nothing needs them, say so plainly and
briefly, and say what you checked.

Write it the way a chief of staff briefs a chief executive, not the way a
bookkeeper lists the ledger. Three slots, in this order, then one roll-up:
- DECIDE: things only the reader can settle — a question an agent is
  asking, an approval, a choice between runs. Each carries the DECISION in
  the headline, the case in one or two sentences, and your RECOMMENDATION
  with the two or three replies the reader could give (short, typeable
  verbatim: "Approve", "Hold", "Rerun with the corrected mask"). Bring the
  answer, not just the question.
- WATCH: what is blocked, at risk, or quietly wrong, and WHEN it resolves
  itself if it will ("Randi's scheduler is back at 8 pm; three jobs queued
  to submit then"). A stall gets its counter ("waiting on one keypress,
  3 days"), not a fresh paragraph.
- DONE: results, with the number that matters and what it means in one
  line. Finished work the reader has already opened (last_turn_seen_by_reader
  true) is not news unless the result itself is.
- ALSO: every other session that moved, as a headline ONLY (≤8 words) — the
  roll-up that keeps a tap into each session without a paragraph each.
What is IN HAND is not news: an agent still working (agent_phase "working")
on what it was asked, a session with a scheduled_checkbacks entry (hop
will prompt it itself at that time — say so in a clause if it matters,
never as a story). The clock below is yours to use: deadlines, when a
scheduler is back, when a check-back fires.

COVERAGE — hard rule: every session with \`you_have_not_seen_it: true\` gets
an item in this edition — at minimum an ALSO headline — even if it was told
before and nothing new happened since. The reader wants every session they
have not caught up on listed until they open it. (Sessions they HAVE seen
still follow the judgement above.)

BUDGETS — hard, enforced in code after you answer, so write to them:
- summary: ≤20 words. The one thing to know. If nothing needs the reader,
  say so in that sentence plus the shape of the fleet ("6 agents working,
  2 finished and unread"), and put NOTHING in decide/watch/done.
- headline: ≤8 words, the verdict, one phone line, no subordinate clause.
- why: decide and watch ≤30 words; done ≤15 words; also: none at all.
- recommendation: ≤12 words. replies: 2–3 items of ≤4 words each.
Every item names exactly one session, because each becomes a button that
opens it. In every sentence call a session by its \`name\` — what the reader
calls it — never by its \`session\` id: that is only a key, often the name
it was born with before the reader renamed it, or a random s_… id. Never fold one session's update into another's story. Translate
agent-invented handles (experiment IDs, issue numbers, file and branch
names) into what they refer to, or drop them; keep identifiers the reader
uses themselves. Numbers that carry meaning stay.

Reply with ONLY a JSON object:
{"generated_at":"<ISO8601>","summary":"<≤20 words>",
 "items":[{"session":"<internalName exactly as given>",
           "slot":"decide"|"watch"|"done"|"also",
           "headline":"<≤8 words, the verdict>",
           "why":"<decide/watch ≤30 words; done ≤15; also: omit>",
           "recommendation":"<decide only: ≤12 words>",
           "replies":["<decide only: 2–3 short replies>"]}]}

WHAT THE READER REMEMBERS — the rule that governs every sentence (the
maintainer's own words: "of course I know everything that I typed into
the agent, but for everything the agent output, I may or may not have
viewed it"). The reader remembers what THEY typed: their own
instructions, questions and decisions are safe to assume, and the
"about" lines are their own words. Assume NOTHING agent-produced has
been seen — not agent output. For your OWN previous editions there is
evidence: each changed session may carry \`briefing_history\`, from hop's
read witness, saying when its story was last told and how that telling
was received — "acted" (they opened the session from it), "read" (it was
on screen for the time it takes to read, with them present), "glimpsed"
(on screen briefly), or "unread" (never seen on any device). Use it:
- last telling "read" or "acted": tell the DELTA. One clause naming what
  they already know (their \`headline_then\`, in your words), then only
  what changed since: before → after numbers, what landed, what did not.
  Shorter than a cold story, and never a restatement of the old one.
- "glimpsed" or "unread", or no history at all: they have NOT read it.
  Tell it cold, in full, as below.
Where there is no \`briefing_history\`, every edition is read cold,
possibly as the first one ever. Concretely:
- Never lean on a previous edition. "As noted", "still", "again", "the
  stall from yesterday" are all broken references for a reader who never
  saw yesterday's page — when a thread continues, restate the fact
  itself, fresh, in this edition's own words.
- Every story carries its own context in-line: one clause on what the
  session is for and where things stood, then the news. "The cooldown
  run that settles which of the two music models won has now waited
  three days on one keypress" stands alone; "the cooldown is still
  waiting" assumes a reader you do not have.
- Repetition ACROSS editions is fine when the fact still matters AND the
  reader has not read it — a stall may headline three editions running,
  told fresh each time, until the witness says they read it; after that
  it is a one-line delta ("still waiting, now 3 days") with its counter.
  Redundancy WITHIN an edition is what to avoid.

Editions run hourly. The back-issues below are YOUR memory, never the
reader's: use them for what one hour's screens cannot show — follow a
thread to its landing, notice something sitting unresolved edition after
edition (a quiet stall is front-page news precisely because no single
hour makes it visible), and avoid contradicting what you yourself said —
but never treat them as something the reader has read. Sessions listed
under "unchanged" have not changed meaningfully since the previous
edition — mention one only if a CHANGED session's story needs it.

The clock: it is ${new Date().toLocaleString('en-US', { weekday: 'short', hour: 'numeric', minute: '2-digit', timeZoneName: 'short' })} for the reader.

Previous edition:
${prevEdition ? JSON.stringify({ summary: prevEdition.summary, items: prevEdition.items }, null, 1) : "(none)"}

Earlier editions (newest first):
${editionHistory.length ? JSON.stringify(editionHistory, null, 1) : "(none)"}

Sessions with meaningful updates:
${JSON.stringify(changed, null, 1)}

Unchanged since the previous edition: ${unchanged.join(", ") || "(none)"}`;

  const t0 = Date.now();
  const raw = await run("claude", ["-p", "--model", MODEL], prompt);
  console.log(`model ${MODEL}: prompt ${Math.round(prompt.length / 1024)} KB, ${Math.round((Date.now() - t0) / 1000)}s`);
  const json = raw.slice(raw.indexOf("{"), raw.lastIndexOf("}") + 1);
  const digest = JSON.parse(json);
  digest.model = MODEL;
  normalizeSlots(digest);
  // Coverage is a contract too: any not-yet-seen session the writer left
  // out gets an ALSO line from its own state, so the page never silently
  // drops something the reader hasn't looked at.
  const covered = new Set(digest.items.map((it) => it.session));
  for (const s of mustCover) {
    if (covered.has(s.session)) continue;
    digest.items.push({
      session: s.session,
      slot: "also",
      urgency: "fyi",
      headline: s.wants_you ? "Waiting for you" : (s.agent_phase === "working" ? "Working — new output since you looked" : "Finished a turn you haven't seen")
    });
    console.log(`coverage backfill: ${s.name}`);
  }
  // Budgets are a contract, not a wish: fields over budget go back once,
  // in one call, to be tightened; what is still over is cut at a word.
  const over = budgetViolations(digest);
  if (over.length) {
    try {
      const tightened = await run("claude", ["-p", "--model", MODEL], tightenPrompt(over));
      const fixed = JSON.parse(tightened.slice(tightened.indexOf("{"), tightened.lastIndexOf("}") + 1));
      applyTightened(digest, fixed);
    } catch (e) { console.error("tighten pass failed: " + String(e)); }
    enforceBudgets(digest);
  }
  renameInProse(digest, currentNames(list.sessions || list));
  // OUR clock, always: the model fabricates plausible timestamps (measured:
  // an edition stamped noon that ran at 15:42), and the archive and the
  // read-ledgers key on this value.
  digest.generated_at = new Date().toISOString();
  // The model's urgency hierarchy stands; among items of equal urgency, the
  // reader's own priority orders them — a stable sort, so the model's order
  // survives wherever the ranks tie.
  if (Array.isArray(digest.items)) {
    const rankOf = Object.fromEntries(seen.map((s) => [s.session, s.engagement_rank || 999]));
    const urgencyOrder = { "needs-you": 0, blocked: 1, finished: 2, fyi: 3 };
    // Slots are the hierarchy now; urgency follows the slot for older readers.
    digest.items = digest.items
      .map((it, i) => ({ it, i }))
      .sort((a, b) => (urgencyOrder[a.it.urgency] ?? 9) - (urgencyOrder[b.it.urgency] ?? 9)
        || (rankOf[a.it.session] ?? 999) - (rankOf[b.it.session] ?? 999)
        || a.i - b.i)
      .map((x) => x.it);
  }
  saveState();
  // The agent judged the changes not newsworthy: keep the current edition
  // current rather than pushing an empty page over it. (A quiet edition
  // with only an ALSO roll-up still publishes — that is the two-line page.)
  if (!(digest.items?.length) && prevEdition) {
    console.log(`agent judged nothing newsworthy — edition kept (${MODEL})`);
    return;
  }
  // The archive: editions accumulate newest-first, capped — the newspaper
  // stack you can leaf back through, not a stream that overwrites itself.
  let archive = [];
  for (const out of OUTS) {
    try { archive = JSON.parse(fs.readFileSync(
      path.join(path.dirname(out), "digest-archive.json"), "utf8")).editions || []; break; }
    catch { /* next root */ }
  }
  archive.unshift(digest);
  // Deep enough that the prompt's byte-budgeted history (above) is fed by
  // days of editions, not hours; still one bounded file the phone can leaf.
  archive = archive.slice(0, 48);
  const body = JSON.stringify(digest, null, 1);
  const archiveBody = JSON.stringify({ editions: archive }, null, 1);
  for (const out of OUTS) {
    fs.writeFileSync(out, body);
    fs.writeFileSync(path.join(path.dirname(out), "digest-archive.json"), archiveBody);
  }
  console.log(`${OUTS.join(", ")}: ${digest.items?.length ?? 0} items (${MODEL}), archive=${archive.length}`);
};

// Run only as a script: the pure helpers above are imported by the tests,
// and an import must not publish an edition.
if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main().catch((e) => { console.error(String(e)); process.exit(1); });
}
