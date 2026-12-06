<p align="center"><img src="docs/img/icon-128.png" width="96" alt="Perch"></p>
<h1 align="center">Perch</h1>
<p align="center">
  <strong>Every pull request, over the finish line — from your Mac menu bar.</strong><br>
  Native Swift Mac app for GitHub PRs, AI coding agents, stacked merges, and local dev servers.<br>
  <a href="https://perchgit.com">Website</a> ·
  <a href="https://github.com/galshichrur/perch/releases/latest/download/Perch.zip">Download for Mac</a> ·
  <a href="https://perchgit.com/changelog/">Changelog</a> ·
  <a href="https://perchgit.com/blog/">Blog</a>
</p>

<p align="center">
  <a href="https://github.com/galshichrur/perch/releases/latest"><img src="https://img.shields.io/github/v/release/galshichrur/perch?style=flat-square&color=5fbf77" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-5b8def?style=flat-square" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20(Apple%20Silicon%20%26%20Intel)-27272b?style=flat-square" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-zero%20dependencies-e8973f?style=flat-square" alt="Zero dependencies">
</p>

<p align="center"><img src="docs/img/app.webp" width="640" alt="Perch showing the Finish line and stacked pull requests on macOS"></p>

Coding agents open pull requests faster than you can track them across browser tabs. Perch sits quietly in your Mac menu bar as three dots, checks what your agents wrote, sends requested changes back to the session that wrote them, and merges what is ready.

Free and open source (MIT). Zero Electron, zero servers, zero accounts, zero API keys.

## Install

```sh
curl -fsSL https://perchgit.com/install.sh | sh
```

Paste that in Terminal. It downloads the latest universal release, places Perch in Applications, and opens it. First start checks for the [GitHub CLI](https://cli.github.com) and walks you through setup in about a minute.

Prefer a zip? Download [Perch.zip](https://github.com/galshichrur/perch/releases/latest/download/Perch.zip). Because Perch is signed but not yet notarized by Apple, macOS stops browser-downloaded copies once: click **Done**, open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**. The Terminal command above skips that prompt.

## What it does

- **Finish line in your menu bar.** Three dots show what is ready (green), waiting on approval (amber), or blocked/needing changes (red). Press **Option-Space** from any app for Quick Look.
- **Proof card on every PR (no LLM).** Deterministic rules run on the diff to flag deleted, skipped, or weakened tests (`XCTSkip`, `.skip`), CI config edits, missing tests, secrets, database migrations, and oversized diffs before you click Merge.
- **Close the loop with your coding agents.** Works with **Claude Code**, **Codex**, **Gemini CLI**, **GitHub Copilot**, and **OpenCode** over ACP (Agent Client Protocol), plus the `perch_check` MCP tool. Reviews asking for changes go back to the session that wrote the PR (capped at 3 rounds).
- **Read and review without the browser.** Full PR descriptions, inline comments under the code they belong to, failed checks first, commits, full diff, viewed marks, and a compact floating review bar. Open any file at its changed line in **Zed, VS Code, Cursor, Xcode, Antigravity, JetBrains**, and 20+ Mac editors.
- **Stacked pull requests, merged safely.** Displays stacks in landing order and merges whole approved stacks in one click via `gh stack`, with a **5-second Undo countdown** and a lock on one-way doors (migrations, auth, secrets, payments).
- **Local dev servers in the same sidebar.** Detects running localhost servers on your Mac with project, branch/worktree, and port, starts projects your way, and stops any port in one click.
- **Native Swift speed.** Pure AppKit + SwiftUI (`~20,500` lines, zero packages). Measured at **0.075% idle CPU** and **77 MB RAM** on 200 open PRs, **120 fps** scrolling via AppKit `NSTableView` + Core Text, and **22.9 ms** for 500 KB Markdown ([read the profiling story](https://perchgit.com/blog/gemini-4-neon-347x-faster/)).

## What it needs

- macOS 14 or later (Apple silicon or Intel).
- [GitHub CLI (`gh`)](https://cli.github.com), signed in to `github.com`. (GitHub Enterprise is not supported yet.)
- Optional: Claude Code, Codex, or Gemini CLI already signed in on your Mac for short PR summaries and stack names — no API key needed.
- Optional: `gh extension install github/gh-stack` for one-click whole-stack squash merges.
- Optional: Slack token (stored locally on your Mac) to share PR links for review, or [T3 Code](https://t3.codes) to jump straight to the chat that opened a PR.

## Your data

Perch has no server and no account. It talks directly to GitHub using your local `gh` sign-in.

| What | Where |
|---|---|
| Settings | `dev.perch.Perch` user defaults |
| Cached PR pages, images, and logs | `~/Library/Application Support/Perch` |
| Open at login | `~/Library/LaunchAgents/dev.perch.Perch.plist` |

## Build & try in demo mode

Requires Xcode Command Line Tools (`xcode-select --install`). Full Xcode is not needed.

```sh
git clone https://github.com/galshichrur/perch.git
cd perch
./build.sh            # builds dist/Perch.app and dist/Perch.zip
./build.sh install    # installs to ~/Applications and launches
```

Try Perch immediately with realistic sample PRs and zero GitHub sign-in:

```sh
dist/Perch.app/Contents/MacOS/Perch --demo
```

## Architecture

Perch is one dependency-free Swift package built with AppKit and SwiftUI:

| Path | Role |
|---|---|
| `Sources/Perch/PRModel.swift`, `GitHub.swift` | Direct HTTP/2 GitHub fetching, adaptive polling, grouping, stacks, merging |
| `Sources/Perch/PRTableView.swift`, `PRViews.swift` | Native AppKit `NSTableView` + Core Text 120 fps PR list and menu bar sheet |
| `Sources/Perch/Detail.swift`, `DiffView.swift` | In-app PR viewer, Proof Card, Core Text diff renderer, floating ReviewBar, IDE switcher |
| `Sources/Perch/Markdown.swift` | Single-pass UTF-8 Markdown parser and native renderer (no WebView) |
| `Sources/Perch/RunModel.swift`, `RunViews.swift`, `Scan.swift` | Local dev server scanner and project runner |
| `Sources/Perch/Viewer.swift`, `Herald.swift` | Pure `CALayer`/`AVPlayerLayer` media viewer and notification pills |
| `Sources/Perch/Updater.swift` | Signature-verified background self-updater |
| `docs/`, `tools/site.py` | Static website at [perchgit.com](https://perchgit.com) |

## Contributing

Issues and pull requests are welcome. Keep PRs small and note how you tested them (`./scripts/verify.sh` runs the automated build, test, and visual verification suite).

## License

[MIT](LICENSE). Built by [galshichrur](https://github.com/galshichrur).
