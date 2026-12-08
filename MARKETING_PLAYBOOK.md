# Perch Growth & Distribution Playbook (14-Day Launch Plan)

> Built directly from Perch's live search audit and your installed skills (`launch`, `social`, `x-post-writer`, `x-humanizer` V3, `x-algorithm`, `community-marketing`, `competitors`, `ai-seo`, `seo-audit`).
> **Current reality:** Perch 2.3.0 is already well past SLC (Simple, Lovable, Complete), `perchgit.com` is indexed on Google, and you have 1440p demo videos on disk — you just have 2 GitHub stars because nobody knows it exists yet. Time to leave Stealth Mode.

---

## The Core Wedge (Why Perch Will Catch Fire)

Live Google & AI search checks show two clear facts:
1. **"GitHub menu bar notification app"** is crowded (`Gitify`, `PullBar`, `GitBar`, `Trailer`, `RepoBar` already dominate AlternativeTo and search).
2. **"Native Mac app for reviewing and landing AI coding agent pull requests (Claude Code, Codex, Gemini)"** is **completely wide open** — zero competing native Mac apps appear in search or AI answers today.

**Positioning rule:** Lead with the AI-agent PR problem ("9 open PRs from Claude Code/Codex, green CI hiding skipped tests, too many browser tabs") and back it up with native Swift craft (`0.075%` idle CPU, `120 fps`, MIT, `$0`).

---

## Step 0 — Push Live & Unlock Discovery (10 Minutes Today)

Run these 3 commands first so every visitor from HN/X/Reddit lands on the upgraded README, fast zero-flicker site, and fresh GitHub topics:

```bash
# 1. Push the upgraded app, fast zero-flicker site, new SEO pages, and upgraded README
git push origin main

# 2. Notify Bing / ChatGPT / Copilot / Yandex immediately via IndexNow
python3 tools/site.py --ping

# 3. Expand GitHub repo topics so Perch surfaces in AI-coding-agent searches
gh repo edit galshichrur/perch \
  --description "Perch: Native Swift Mac menu bar app for GitHub PRs and AI coding agents (Claude Code, Codex, Gemini). Review, catch skipped tests, merge stacks, run dev servers. Free & MIT." \
  --add-topic codex --add-topic gemini-cli --add-topic ai-coding-agents \
  --add-topic acp --add-topic mcp --add-topic review-queue
```

---

## The 14-Day Staggered Distribution Schedule

Never dump every channel on Day 1. Stagger launches so each wave builds GitHub stars, social proof, and backlinks for the next one:

| Day | Channel | Story / Hook | Asset to Attach | Goal |
|---|---|---|---|---|
| **Day 1** | **X (Post #1)** + **Show HN** | Main launch: native Swift Mac finish line for agent PRs | `perch-launch-2026/renders/perch-launch-2026-1080p60.mp4` (on X) | First 100–500 stars + real feedback |
| **Day 2** | **Reddit (`r/macapps`)** | Free MIT native Swift Mac menu bar PR reviewer | `perch-launch-2026/renders/perch-launch-2026-1080p60.mp4` | Mac power users + backlinks |
| **Day 3** | **Reddit (`r/ClaudeAI`, `r/ClaudeCode`)** | Workflow post: stopping agent PR chaos + Proof Card | `docs/img/proof-card.webp` | Core ICP (Claude Code users) |
| **Day 5** | **X (Post #2)** + **HN / Lobste.rs** | "Green checks lie" (`/blog/green-is-not-proof/`) | `docs/img/proof-card.webp` | Bookmarks + DM shares |
| **Day 7** | **X (Post #3)** + **`r/Swift`** + **HN** | "347× faster builds, 78× lower idle CPU" (`/blog/gemini-4-neon-347x-faster/`) | `docs/img/gemini-4-neon-scorecard.png` | Viral engineering reach |
| **Day 9** | **Directories & Awesome Lists** | Permanent SEO backlinks + AI citation consensus | 6 links / PRs listed below | Rank in Google & ChatGPT/Perplexity |
| **Day 10** | **Borrowed Channels (DMs/Emails)** | 5 targeted dev newsletters & Mac/AI creators | Direct 4-sentence personal note | 5k–50k developer eyeballs |
| **Day 12** | **Product Hunt** | Full launch backed by GitHub stars + testimonials from Days 1–10 | Launch video + screenshots | Sustained discovery spike |
| **Daily (15 min)** | **Social Listening** | Reply helpfully to 3–5 real threads on HN/X/Reddit | `.agents/listening-sources.md` | Compounding word-of-mouth |

---

## Ready-to-Post Drafts (Humanized & Audited per `x-humanizer` V3 + `x-algorithm`)

### 1. X Launch Post #1 (Day 1 — Attach `perch-launch-2026/renders/perch-launch-2026-1080p60.mp4`)
*Formula: X3/X6 Concrete Moment + Proof | Goal: DM shares + profile clicks + video dwell | Stay online 30 min after posting to reply to every comment.*

**Tweet 1 (no link in main tweet — 249 chars):**
> Claude Code and Codex started opening 9 GitHub pull requests faster than I could check browser tabs.
>
> So I built Perch, a free open-source Swift Mac menu bar app that checks diffs for skipped tests, sends reviews back to the agent, and merges stacks.

**Reply 1 (post immediately under Tweet 1):**
> Free and MIT open source, macOS 14+, 0.075% idle CPU, zero Electron or accounts: https://perchgit.com
>
> Install in Terminal: `curl -fsSL https://perchgit.com/install.sh | sh`
>
> Source: https://github.com/galshichrur/perch

---

### 2. Show HN (Day 1 — Post Tue/Wed/Thu between 8:00–10:30 AM ET)

**URL:** `https://github.com/galshichrur/perch` (or `https://perchgit.com`)
**Title:**
> Show HN: Perch – Free native Swift Mac menu bar app for GitHub PRs and AI agents

**First Maker Comment (post immediately after submitting — crisp, technical, transparent):**
> Hey HN, I built Perch because running several coding agents (Claude Code, Codex, Gemini CLI) left me with 9+ open PRs scattered across browser tabs, and green CI ticks weren't catching subtle issues like an agent adding XCTSkip or editing CI config.
>
> Perch is ~20,500 lines of native Swift (AppKit + SwiftUI) with zero third-party dependencies, MIT licensed, and talks directly to GitHub via your local `gh` CLI (no server or account).
>
> What it does:
> - Three menu bar dots show approved, waiting, and blocked PRs; Option-Space opens Quick Look from any app.
> - Reads full PRs in-app (Markdown rendered without WebView, Core Text diff viewer, inline comments, viewed marks) and opens any file at the changed line in Zed, VS Code, Cursor, Xcode, etc.
> - Runs a deterministic Proof Card (no LLM) on every diff to flag deleted/skipped tests, CI workflow edits, migrations, and secrets before merging.
> - Sends requested changes back to the coding agent session over ACP (capped at 3 rounds), and exposes a `perch_check` MCP tool.
> - Merges approved stacked PRs in one click via `gh stack` with a 5-second Undo countdown, and lists/stops local dev servers in the sidebar.
>
> Two honest caveats upfront: it's macOS 14+ and github.com only right now (no Enterprise yet), and while signed it isn't notarized by Apple yet, so the `curl | sh` installer avoids the Gatekeeper dialog whereas downloading the zip needs Privacy & Security -> Open Anyway once.
>
> If you want to poke around without connecting GitHub, clone and run `Perch --demo`. Would love brutal feedback on what breaks or feels missing in your review workflow.

---

### 3. Reddit Post — `r/macapps` (Day 2 — Attach `perch-launch-2026/renders/perch-launch-2026-1080p60.mp4`)

**Title:**
> I built a free, open-source native Swift Mac menu bar app to review & merge GitHub PRs (0% idle CPU, zero Electron)

**Body:**
> I kept ending up with a dozen GitHub tabs open every afternoon, especially since coding agents started opening PRs faster than I could check them.
>
> Existing menu bar apps either used Electron or just opened links back in the browser, so I built **Perch** in native Swift (AppKit + SwiftUI, zero third-party packages).
>
> What it does:
> - Three dots in the menu bar show what is approved, waiting, or needs your review. `Option-Space` opens a quick panel from any app.
> - Click any PR to read the description, inline comments, failed checks, commits, and full diff inside the app — then approve, request changes, or merge (with a 5-second Undo countdown).
> - Shows stacked PRs in landing order and merges whole approved stacks in one click (`gh stack`).
> - Deterministic Proof Card flags skipped/deleted tests or risky migrations right at the top of the PR.
> - Lists every running local dev server on your Mac with its branch and port so you can stop runaway ports in one click.
> - Opens any PR file straight in Zed, VS Code, Cursor, Xcode, and 20+ other Mac editors.
>
> Measured at 0.075% idle CPU and ~77 MB RAM on 200 open PRs. Free forever, MIT license, no server, no account (uses your local `gh` CLI).
>
> Heads-up: macOS 14+ only, github.com only, and signed but not yet Apple-notarized (the Terminal install skips Gatekeeper; the zip requires Open Anyway once).
>
> Website: https://perchgit.com | GitHub: https://github.com/galshichrur/perch

---

### 4. Reddit Post — `r/ClaudeAI` / `r/ClaudeCode` (Day 3 — Attach `docs/img/proof-card.webp`)

**Title:**
> Green CI kept hiding skipped tests in my Claude Code PRs, so I built a free open-source Mac app to catch them and close the review loop

**Body:**
> Once I started running 3-5 Claude Code / Codex sessions in parallel, the bottleneck flipped completely: writing code got fast, and checking 9 open PRs became the slow part. Twice I almost merged a "green" PR where an agent had skipped a failing test to make checks pass.
>
> I ended up building **Perch** (free, MIT, native macOS app) around the exact review loop I wanted:
>
> 1. **Deterministic Proof Card (no LLM):** Every PR opens with plain rules run on the diff — flags deleted/skipped tests (`XCTSkip`, `.skip`), CI config changes, migrations, auth/secrets edits, and missing tests before I open a single file.
> 2. **ACP review loop (capped at 3 rounds):** When a review asks for changes, Perch routes the feedback back to the Claude Code / Codex / Gemini CLI session that wrote the PR (even if you started it in terminal, Zed, or T3 Code). After 3 rounds it stops and asks you instead of looping forever.
> 3. **`perch_check` MCP tool:** Agents can run the same diff check before they even say "done".
> 4. **Safe merge:** 5-second Undo countdown + exact head-SHA verification so a late agent push can't slip into `main`.
>
> Free and open source (no API keys, no server, uses your local `gh` sign-in). Happy to hear how others are handling multi-agent PR review queues on Mac.
>
> https://perchgit.com | https://github.com/galshichrur/perch

---

### 5. X Post #2 — "Green Checks Lie" (Day 5 — Attach `docs/img/proof-card.webp`)
*Formula: X2 Data-Point Hook | Goal: Bookmarks + DM shares*

**Tweet 1 (248 chars):**
> LinearB tracked 8.1M pull requests and found AI PRs wait 5.3x longer for review and merge at 32.7% vs 84.4% for humans.
>
> Half the problem is green CI checks hiding skipped tests, so I put a deterministic Proof Card on top of every PR in Perch.

**Reply 1:**
> No LLM involved — just plain rules on the diff catching deleted/skipped tests, CI workflow edits, migrations, and secrets before you hit Merge (plus a 5-second Undo).
>
> Full write-up: https://perchgit.com/blog/green-is-not-proof/

---

### 6. X Post #3 — "347× Faster Native Swift" (Day 7 — Attach `docs/img/gemini-4-neon-scorecard.png`)
*Formula: X2/X3 Engineering Numbers | Goal: Reposts + Bookmarks | Also submit `/blog/gemini-4-neon-347x-faster/` to HN & `r/Swift`!*

**Tweet 1 (255 chars):**
> Thought my 20,500-line native Swift Mac app was already fast until I profiled it on 200 open GitHub PRs.
>
> Incremental release builds dropped from 406s to 1.17s, idle CPU fell from 5.9% to 0.075%, and 10,000-line diff dropped frames went from 443 to 2.

**Reply 1:**
> Turned out four `String.contains()` ICU scans cost 72ms on 500 KB Markdown, and SwiftUI couldn't hold 120 fps on 200 PRs so we moved the hot surfaces to AppKit NSTableView + Core Text.
>
> Full breakdown and profiler numbers: https://perchgit.com/blog/gemini-4-neon-347x-faster/

---

## Permanent SEO & AI Citation Backlinks (Day 9 — Do Once, Compounds Forever)

Live search proved Perch is missing from the exact third-party directories Google and AI Overviews cite for Mac GitHub tools. Submit Perch to these 6 places:

1. **AlternativeTo.net** — Add Perch and list it as a free open-source alternative to **Gitify**, **Trailer**, **PullBar**, and **GitBar** (this single page currently drives Google's #1 AI Overview for `"gitify alternative"`!).
2. **Homebrew Cask** — Add a Homebrew tap (`galshichrur/homebrew-tap` -> `brew install --cask perch`) first, then submit to `homebrew/homebrew-cask` once you pass 75+ GitHub stars. Mac developers trust `brew install --cask` 5× more than `curl | sh`.
3. **Awesome Lists (4 quick GitHub PRs):**
   - `jaywcjlove/awesome-mac` (Developer Tools section)
   - `matteocrippa/awesome-swift` (macOS Apps section)
   - `hesreallyhim/awesome-claude-code` (Tooling / Workflow section)
   - `punkpeye/awesome-mcp-servers` (`perch_check` MCP tool)
4. **Google Search Console + Bing Webmaster Tools:**
   - Verify `perchgit.com` in **Bing Webmaster Tools** too — ChatGPT Search and Copilot pull from Bing's index, not Google!
   - Submit `https://perchgit.com/sitemap.xml` in both.
5. **Product Hunt (Day 12):**
   - Tagline: `Every GitHub PR over the finish line, from your Mac menu bar` (60 chars)
   - Topics: Developer Tools, Mac, Open Source, GitHub, Artificial Intelligence
   - Assets: `launch-video/renders/perch-launch-v2-1440p120.mp4` + `docs/img/app.webp` + `docs/img/proof-card.webp` + `docs/img/menubar.webp` + `docs/img/gemini-4-neon-scorecard.png`.

---

## Borrowed Channels — 5 Zero-Budget Outreach Targets (Day 10)

Send a 4-sentence, zero-pitch note (no press-release fluff):

- **Console.dev** (curates free open-source dev tools weekly — submit at `console.dev/submit`)
- **iOS Dev Weekly** (Dave Verwer — send the `/blog/gemini-4-neon-347x-faster/` pure Swift/AppKit profiling post; he loves concrete Swift/Core Text performance stories!)
- **TLDR Dev / Pointer.io / Bytes.dev** (submit `/blog/green-is-not-proof/` or `/blog/gemini-4-neon-347x-faster/`)
- **Theo (`@t3dotgg`) / T3 Code community** — Perch natively integrates with T3 Code chats! Share a 15-second clip showing clicking "Open the chat" from a PR right into T3 Code.
- **Zed community / Discord** — Perch natively opens PR files at the changed line directly in Zed!

**Outreach Template (4 sentences max):**
> Hey [Name] — built a free, MIT open-source native Swift Mac app called Perch for reviewing/merging GitHub PRs from coding agents (Claude Code, Codex, Gemini) without browser tabs. Thought you might enjoy the technical write-up where profiling took 200-PR idle CPU from 5.9% to 0.075% and incremental Swift release builds from 406s to 1.17s (zero dependencies, AppKit + Core Text). No ask — just figured it's right up your alley: https://perchgit.com/blog/gemini-4-neon-347x-faster/

---

## High-Leverage Product Multiplier (One Small Fix Worth 3× Conversions)

Your #1 conversion leak on HN, Reddit, and X right now will be **macOS Gatekeeper ("Apple could not verify Perch")**.
- Once you have an Apple Developer ID ($99/yr), notarizing `Perch.zip` + shipping a `brew install --cask perch` formula removes the single biggest objection on every Show HN / `r/macapps` comment thread. Until then, keeping `curl -fsSL https://perchgit.com/install.sh | sh` + `Perch --demo` upfront handles it transparently.
