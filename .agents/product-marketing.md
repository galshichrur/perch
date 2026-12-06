# Product Marketing Context — Perch

Last updated: 2026-12-07

## Product Overview
- **Name:** Perch
- **Website:** https://perchgit.com
- **Repository:** https://github.com/galshichrur/perch
- **License & Price:** Free and open source (MIT). $0 forever. No account, no server, no API key required.
- **Platform:** macOS 14 or later (universal binary: Apple silicon and Intel). Not on Windows or Linux.
- **Architecture:** ~20,500 lines of native Swift (AppKit + SwiftUI), zero Electron, zero third-party packages.
- **Install command:** `curl -fsSL https://perchgit.com/install.sh | sh`
- **Direct zip:** https://github.com/galshichrur/perch/releases/latest/download/Perch.zip

## Category & Positioning
- **Old category (crowded):** GitHub menu bar notification app (Gitify, Trailer, PullBar, GitBar, RepoBar).
- **Wedge category (wide open):** The native Mac finish line for pull requests — built for developers shipping with AI coding agents (Claude Code, Codex, Gemini CLI, Copilot, OpenCode) and stacked PRs.
- **One-liner:** Your agents write the code. Perch checks it, sends reviews back to the agent session that wrote it, and lands what is ready — from your Mac menu bar.
- **Core differentiators:**
  1. **Deterministic Proof Card (no LLM):** Instantly flags deleted/skipped/weakened tests (`XCTSkip`, `.skip`), CI config edits, missing tests, secrets, migrations, and oversized diffs — catching what green checks hide.
  2. **Closed-Loop ACP Agent Routing:** Reviews asking for changes go straight back to the coding agent session that wrote the PR (Claude Code, Codex, Gemini CLI, GitHub Copilot, OpenCode) over ACP, capped at 3 rounds before handing back to you. Includes `perch_check` MCP tool.
  3. **Full In-App PR Review + 20+ Mac IDEs:** Read descriptions, inline comments, checks, commits, and full diffs natively inside Perch. Open any file at the changed line in Zed, VS Code, Cursor, Xcode, Antigravity, JetBrains, etc.
  4. **First-Class Stacked PRs + Safe Merge:** Shows stacks in landing order, merges whole approved stacks in one click via `gh stack`, gives a 5-second Undo countdown, and locks one-way doors (migrations, secrets, auth, payments).
  5. **Menu Bar Dots + Option-Space Quick Look + Local Dev Servers:** Three dots in the menu bar (green = ready, amber = waiting on approval, red = needs you), instant `Option-Space` quick panel, and local dev server discovery/start/stop.
  6. **Absurd Native Performance (v2.3.0 verified):** 0.075% idle CPU on 200 open PRs, 77 MB RAM, 6.88 ms p95 scroll (locked 120 fps via AppKit `NSTableView` + CoreText), 22.9 ms for 500 KB Markdown, 2 dropped frames on a 10,000-line diff.

## Honest Limitations (Always State Transparently)
- macOS 14+ only (no Windows/Linux).
- `github.com` only (no GitHub Enterprise or GitLab yet).
- Pull requests only (not an all-purpose GitHub notification inbox — use Gitify if you want issues/discussions/releases).
- Signed, not yet notarized by Apple (the Terminal `curl | sh` install avoids the macOS Gatekeeper prompt; the zip requires System Settings → Privacy & Security → Open Anyway once).

## Target Audience (ICP)
1. **AI-native Mac developers** running 3–10 parallel sessions in Claude Code, Codex, Gemini CLI, Cursor, Zed, T3 Code, Orca, or Conductor who are drowning in open PRs and browser tabs.
2. **Tech leads & staff engineers** on fast-moving GitHub teams using stacked PRs (`gh stack` / Graphite) who review 5–20 PRs/day and hate GitHub's slow web UI.
3. **Native Mac craft enthusiasts** (r/macapps, Swift/AppKit community, Hacker News) who despise Electron wrappers and love tiny, 0%-idle-CPU native tools.

## Competitors (Checked December 2026)
- **Gitify** (`gitify.io`): Free, open source, Electron. Built for all GitHub notifications (issues, releases, discussions, mentions). Does not open diffs, review PRs, merge stacks, or talk to coding agents.
- **Trailer** (`github.com/ptsochantaris/trailer`): Free, open source, native Mac. Tracks PRs + issues across watched repos and supports GitHub Enterprise. Opens PRs in the browser rather than reviewing/merging in-app.
- **PullBar** (`pullbar.app`): Free + paid Pro. Custom GitHub search categories in the menu bar. List/launcher focused; does not review diffs in-app or run coding-agent loops.
- **GitBar** (`gitbar.app`): Menu bar PR/issue tracker supporting GitHub/GitLab/Azure DevOps with one-click merge. Paid/freemium; no deterministic proof card, no ACP coding-agent loop, no local dev servers.

## Brand Voice
- Plain, concrete, direct, human. Short sentences.
- Zero corporate buzzwords, zero AI hype, zero fake enthusiasm.
- Show real numbers, real limitations, and real screenshots/video.
- Never use: "game-changer", "streamline", "elevate", "supercharge", "delve", "it's not X, it's Y", "No X. No Y. Just Z.", or emoji bullet lists.

## Proof Points & Assets Ready to Use
- Launch video (1440p 120fps): `launch-video/renders/perch-launch-v2-1440p120.mp4`
- Flow demo video: `flow-video/renders/perch-flow.mp4`
- 2.3.0 benchmark scorecard image: `docs/img/gemini-4-neon-scorecard.png`
- Flagship blog posts:
  - `https://perchgit.com/blog/gemini-4-neon-347x-faster/` (347× faster builds, 78× lower idle CPU, 120 fps AppKit rewrite)
  - `https://perchgit.com/blog/green-is-not-proof/` (LinearB 8.1M PRs + METR study + Perch Proof Card)
  - `https://perchgit.com/blog/how-to-build-with-agents/` (5 rules for building with AI coding agents)
  - `https://perchgit.com/blog/why-i-built-perch/` (Origin story)
- Zero-setup demo mode for anyone trying it from HN/Reddit: `Perch --demo`
