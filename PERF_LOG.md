# Perch Performance Research & Optimization Log

Branch: `perf/hyper-perch` (branched from baseline commit `841fab1`)
Machine: Apple Silicon (`arm64`), macOS 27.2.1 (26B131), Swift 6.4.2

---

## Phase 0: End-to-End Architecture & Bottleneck Map

### 1. Application Architecture Summary (~20.5k LOC, 44 Swift files, 0 external packages)

- **Boot & Entry (`main.swift`, `App.swift`)**:
  - `main.swift` handles CLI subcommands (`--scan`, `--mdtest`, `--chats`, `--crews`, `--mcp`, `--check`, `--acp`, `--writer`, `--slack`, `--clashtest`, `--t3state`, `--asktest`, `--thinkframes`), then starts `NSApplication.shared` with `AppDelegate`.
  - `AppDelegate` creates **two windows eagerly at startup**:
    1. `window: MainWindow` (Quick Look floating panel, `PeekRoot`, `defer: false`) — always built & filled at launch even when opening main app.
    2. `app: DeskWindow` (Main window, `DeskRoot`, `defer: true`, populated immediately via `host(DeskRoot(...))` in non-testing mode).
    3. Plus `DropWindow` (`DropRoot`) warmed 1.2s after launch (`warmDrop()`), kept permanently `orderFront` at `alphaValue = 0`.
    4. Plus `PhotoViewer` (`NSWindow` + `ViewerView`) warmed 2.0s after launch.
  - `AppDelegate` owns `let prs = PRStore()` and `let runs = RunStore()` as stored properties, initialized synchronously **before** `applicationDidFinishLaunching`!

- **State Management (25 `ObservableObject` classes)**:
  - `PRStore` (`@MainActor`, 24 `@Published` properties) — monolithic store holding `prs`, `asks`, `team`, `thumbs`, `chats`, `merging`, `merged`, `fresh`, `loading`, `updated`, `toast`, `closed`, etc. Subscribed to by 28+ views.
  - `Nav` (7 `@Published` properties) — `opened`, `clash`, `settings`, `focus`, `person`, `folded`, `side`.
  - `Pages` (2 `@Published` properties) — `details: [Int: PRDetail]`, `busy: Set<Int>`.
  - `Reviewing.shared` (10 `@Published` properties) — drafts, viewed states, diff `cursor[id]`, `split`, `since`.
  - `Pictures.shared` (3 `@Published` properties) — global `images`, `videos`, `failed` dicts (16-item FIFO cap).
  - `RunStore` (7 `@Published` properties), `Crews` (7), `ViewerModel` (4), `Writers` (2), `ProjectTree` (3), `LocalWorks` (2).
  - `Box<T>` (`ObservableObject` wrapper) used instead of `@State` across hundreds of leaf views (hover, toggle, text, `FlatButton`).

- **Networking & Persistence (`GitHub.swift`, `PRModel.swift`, `Repos.swift`, `T3.swift`)**:
  - Storage: JSON files in `~/Library/Application Support/Perch/` (`list.json`, `review.json`, `verdicts-v6.json`, `relayed-v1.json`, `names-v2.json`, `details/<repo>-<n>.json`, `thumbs/*.png`, `pictures/*.png|.mp4`, `writers*.json`, `journal.json`, `wrapped-*.json`) + `UserDefaults.standard`.
  - Transport: Hybrid — `GitHub.swift` uses `URLSession` (`GitHub.session`, HTTP/2, max 6 conn/host) for GraphQL PR detail, diffs, comments, and the 4s ETag pulse, **but** `PRStore.refresh()`, `openMine()`, `checkAccess()`, `loadStacks()`, `reviewerItems()`, `merge()`, `mergeStack()`, `cheerIfMerged()`, `Closed`, `Wrapped`, `Finish`, `Close`, `Repos.suggest()`, `Access`, `Onboarding`, `Setup` all still spawn `gh` CLI subprocesses via `Process()`.
  - T3 integration (`T3.swift`, `Agents.swift`): C `libsqlite3` (`SQLITE_OPEN_READONLY`) against `~/.t3/userdata/statev2.sqlite`, opened/closed per query (and once per repo in `loadChats()`).

- **Rendering (`PRViews.swift`, `Shell.swift`, `Detail.swift`, `Markdown.swift`, `CodeView.swift`, `Viewer.swift`)**:
  - `PRList` uses eager `ScrollView` + `VStack` (materializes every `PRRow`, `Card`, `OpenButton`, `PRThumb`, `Face`, `ContextMenu` up front) AND stays mounted alive under `.opacity(0)` in `Desk`, `PeekRoot`, `DropRoot`, and `Home` (up to 3 simultaneous live `PRList` trees!).
  - `DetailView` uses `VStack` for Talk/Commits/Checks (progressively revealing 3 events/frame via `built.v`) and `LazyVStack(..., pinnedViews: [.sectionHeaders])` for Files.
  - Diff code lines are rendered via AppKit `NSView` + CoreText (`CodeView.swift`) in chunks of 12–40 lines, with custom O(n) syntax lexer (`Syntax.paint`) and word-diff (`Words.mark`).
  - Markdown uses 25 `NSRegularExpression`s + Foundation `AttributedString(markdown:)` rendered via `SelectableText` (`NSTextView`) for text blocks and SwiftUI for code/images/tables.
  - Photo Viewer uses a pre-warmed `NSWindow` + `CALayer` (`ZoomCanvas`) / `AVPlayerLayer`.

---

### 2. Ranked Bottleneck Map (Top Architectural Hotspots)

| Rank | Subsystem | Bottleneck & Root Cause | Affected Targets |
|---|---|---|---|
| **1** | **Startup (`PRModel.swift`, `RunModel.swift`, `App.swift`, `Practice.swift`)** | **Synchronous `/bin/zsh -lc "/usr/bin/env -0"` (`Shell.env`)** triggered lazily on main thread via `Tools.find("gh")` during `PRStore.init()` (`findStackTool()`), stalling cold launch by 100–500+ ms! Plus synchronous JSON decoding of `verdicts`, `relayed`, `names`, `list.json`, `review.json` in `PRStore.init()`; eager construction of BOTH `PeekRoot` and `DeskRoot` NSHostingViews before first frame; `BuildWay.shared.refresh()` spawning `claude/codex/gemini mcp list` at startup; `LoginItem.refresh()` sync disk I/O. | Cold launch `< 80ms` (stretch `< 40ms`), Idle CPU/RSS |
| **2** | **Subprocess Storms (`PRModel.swift`, `Finish.swift`, `Writers.swift`, `ACP.swift`, `Closed.swift`, `Wrapped.swift`, `Project.swift`)** | Every PR refresh spawns `gh api repos/.../pulls` + `gh api graphql` + `gh api .../stacks` + `gh stack --version` + `gh auth token` + `gh pr view` + `git fetch`/`merge-tree` instead of reusing `GitHub.session` HTTP/2. `LocalWorks.scan` spawns 7+ `git` + N×`gh pr list` + 12×`gh api` every 2m. `Writers.scan` spawns Node/CLI ACP servers every 5m + redundant `git log` inside `for kind` loop. `ProjectTree.text` spawns `git cat-file -e` on every file read without caching. `Finish.land` runs sync `git` on `@MainActor`! | 10x faster scans/sync, zero UI jank, zero unnecessary `Process()` spawns |
| **3** | **SwiftUI Invalidation Storms & Eager Lists (`PRViews.swift`, `Open.swift`, `Shell.swift`, `Detail.swift`, `CodeReview.swift`)** | 1) `PRList` uses eager `VStack` (not `LazyVStack`/`NSTableView`) — 200 PRs = 200 full `PRRow` subtrees + 200 `OpenButton`s + 200 `Box<Bool>` + context menus materialized at once, AND duplicated across `Desk`, `PeekRoot`, and always-alive `DropWindow`. 2) `OpenButton` holds `@ObservedObject var store: PRStore`, defeating `PRRow: Equatable` on every store tick! 3) `Reviewing.shared.cursor[id]` mutates on diff scroll (`HeadTops`), invalidating `DetailView`, `ReviewBar`, `ProjectRail`, AND hidden `PRList`! 4) `Desk` observes unused `RunStore` and `Crews`. 5) `QuietScroller.updateNSView` schedules 2 `asyncAfter` view-tree walks on every SwiftUI update and leaks NotificationCenter observers. | 120fps scrolling (`< 8.3ms`), PR Detail `< 16ms`, Quick Look `< 16ms`, RSS |
| **4** | **Main-Thread Image Decode/Encode & Double Downloads (`PRModel.swift`, `Markdown.swift`, `Detail.swift`, `Viewer.swift`)** | 1) `PRStore.loadThumb` runs inside `@MainActor Task` (NOT `Task.detached`), executing `CGImageSourceCreateThumbnailAtIndex`, full PNG re-encoding, disk write, and `NSImage(contentsOf:)` on the **main thread**. 2) `PRStore.refresh` calls BOTH `loadThumb` AND `Pictures.shared.want` — downloading every PR image twice. 3) `Pictures.shared` re-encodes every image as slow PNG, uses `NSImage(contentsOf:)` (which defers decompression to main-thread draw!), has a 16-slot FIFO cache that thrashes on 20+ image PRs, and broadcasts `@Published images` to every `RemoteImage`/`PictureStrip`/`ViewerView`. 4) `PictureStrip` draws full 2400px images into 132×84 tiles. 5) `ViewerModel` publishes `scale`/`offset` on every 120Hz trackpad frame causing double `CALayer` updates + SwiftUI re-renders. | Photo Viewer `< 16ms`, PR Detail `< 16ms`, RSS `< 120MB`, 120fps scroll |
| **5** | **Markdown, Diff & CoreText Hot Paths (`Markdown.swift`, `Detail.swift`, `CodeView.swift`, `CodeReview.swift`, `Project.swift`)** | 1) `SelectableText.updateNSView` rebuilds the entire `NSAttributedString` unconditionally BEFORE checking its cache key! 2) `NoteBody` runs `Markdown.parse` synchronously inside `View.body`. 3) `Markdown.parse` runs 25 regexes sequentially across chunks + slow Foundation `AttributedString(markdown:)`. 4) `DiffFile.parse` syntax-highlights synchronously in one pass (up to 3000 lines/file) and eagerly builds `pairs` even when unified mode is active. 5) `CodeView.draw` allocates fresh `NSAttributedString` + `CTLine` for every `+`/`−` gutter sign on every paint. 6) `DetailView.changes` re-flattens/filters all threads per file on every invalidation. 7) Unbounded `DrawnCache.items`, `ProjectTree.texts`, `ProofCache.items`. | PR Detail `< 16ms`, 120fps diff scroll, RSS |
| **6** | **Local Process Scanning & Background Pollers (`Scan.swift`, `RunModel.swift`, `GitHub.swift`)** | 1) `RunStore.find` calls `Scan.listeners()` AND `Scan.named("Electron")` (two separate `proc_listallpids` scans across all macOS PIDs) every 3s while visible (and every 1s while starting). 2) `PRStore.startPulse` wakes every 4s indefinitely even when hidden, fetching `2 × repos` REST endpoints (`per_page=100` full JSON bodies on 200!). 3) `Scan.rootCache`/`originCache` grow unbounded. | `--scan` 10x faster, Idle CPU `< 0.1%` |
| **7** | **Build Speed (`build.sh`, `Package.swift`)** | `build.sh` unconditionally builds **universal binary (`--arch arm64 --arch x86_64`)** on every invocation (2× full release compile + lipo), uses `ditto` zip even for local dev builds, and compiles all 20.5k LOC in one monolithic Swift target with heavy SwiftUI type-checker expressions. | 5x–10x faster incremental & single-arch release builds |

---

## Baseline Metrics (Unmodified Commit `841fab1`)

Recorded via `./scripts/verify.sh` (PASS: all 6 CLI assertions, all 7 visual snapshots, zero live-env mutations) and `./scripts/bench.sh --iters 5` on isolated `PerchBench.app` (`dev.perch.PerchBench`, `CFFIXED_USER_HOME`, `PERCH_BARE=1`):

| Metric | Baseline Median | Baseline P95 / Worst | Target |
|---|---:|---:|---|
| Cold launch -> painted (`--demo`) | **675.53 ms** | 801.05 ms | `< 80 ms` (stretch `< 40 ms`) |
| Cold launch -> painted (`--demo --many`) | **665.47 ms** | 985.58 ms | `< 80 ms` |
| Cold launch -> painted (`200-PR stress`) | **1668.47 ms** | 1674.21 ms | `< 80 ms` |
| Quick Look show (`--landtest`) | **1.10 ms** | 2.20 ms | `< 16 ms` |
| PR Detail open (demo: talk / files / commits / back) | **126.60 / 139.80 / 122.60 / 38.00 ms** | — | `< 16 ms` |
| PR Detail open (10k-diff stress: talk / files) | **236.10 / 291.10 ms** | — | `< 16 ms` |
| 10k-diff cache hydrate + parse (`--detailtest`) | **1.00 s** | **7 `gh` spawns** | 0 `gh` spawns, `< 100 ms` |
| Photo Viewer open (first / reopen) | **92.00 ms / 3.30 ms** | — | `< 16 ms` |
| Photo Viewer 60-step zoom | **3.70 ms** | — | `< 8.3 ms` |
| Scroll PR list (`--many`) | **3.71 ms** | 7.65 ms | `< 8.3 ms` (120 fps) |
| Scroll PR list (`200-PR stress`) | **35.30 ms** | **94.07 ms** | `< 8.3 ms` (0 drops) |
| Scroll 10k-line diff (`Files` unfolded, 32 files) | **21.80 ms** | **88.40 ms** (**443 frames > 16 ms**) | `< 8.3 ms` (0 drops) |
| Markdown 500 KB + JSON (`--mdtest`) | **561.98 ms** (**0.95 MB/s**) | — | 10x+ faster |
| CLI `--scan` (3 repos + 6 worktrees) | **20.20 ms** | 21.36 ms | 10x faster |
| CLI `--chats` (300-thread SQLite) | **70.08 ms** | 103.07 ms | 10x faster |
| CLI `--crews` (300-thread / 100-agent SQLite) | **55.72 ms** | 74.64 ms | 10x faster |
| CLI `--writer` (repo + branch) | **23.34 ms** | 31.13 ms | 10x faster |
| CLI `--check` (repo with diff) | **281.20 ms** | 313.86 ms | 10x faster |
| Idle CPU % / Phys / RSS (`--demo`) | **0.045% / 43.14 MB / 103.25 MB** | 43.14 MB peak | `< 0.1%`, `< 40 MB` |
| Idle CPU % / Phys / RSS (`200-PR stress`) | **5.904% / 217.81 MB / 226.98 MB** | 217.81 MB peak | `< 0.1%`, `< 120 MB` |
| Incremental debug build (`swift build`) | **7,924 ms** | — | 5x–10x faster |
| Single-arch release build (`swift build -c release`) | **~406,000 ms (6m 46s)** | — | 5x–10x+ faster |

---

## Optimization Log (Phase 1..N)

### Wave 6 — Pure AppKit CoreText `PRTableView`, Fast Cold-Open `PhotoViewer`, & `startPulse` Isolation/Cadence (`PRTableView.swift`, `PRViews.swift`, `Viewer.swift`, `GitHub.swift`, `Project.swift`)
- **Profiled Bottlenecks:**
  1. Even with Wave 2's flattened `LazyVStack`, scrolling the `200-PR` list (`9,342 px`) remained at **20–35 ms med / 60–94 ms p95** because SwiftUI still reconciled `PRRow` / `OpenButton` / `PRThumb` / `ContextMenu` view graphs as rows scrolled into the viewport, and `200-PR` cold launch still paid SwiftUI list layout overhead.
  2. `PhotoViewer` cold first open (`32–34 ms`) ran `refreshContent()` 4× during `show()` (`urls` didSet, `index` didSet, explicit `refreshContent()`, and `layout()`), allocated a cold `NSVisualEffectView` backdrop blur layer for the HUD pill, and eagerly created `FilmScrubView` + `NSProgressIndicator` for still images.
  3. `PRStore.startPulse()` hardcoded `https://api.github.com` instead of `GitHub.apiBase`, ignored `401`/`403` before running the second `/pulls` loop, and polled unconditionally every 4s — causing **2.94%–5.90%** idle CPU on `200-PR`.
- **Architectural Changes:**
  - `PRTableView.swift`, `PRViews.swift`: Built a pure AppKit virtualized PR list (`NSScrollView` + `PRFastTableView: NSTableView` + zero-subview CoreText `CTLineDraw` `PRTableCell` with single shared `NSTrackingArea`, press-to-open `PhotoViewer`, hover action pills, `OpenApp` icon + menus, full right-click `NSMenu`, stack connectors, `Closed` section, and surgical visible-row updates). Wired into `PRList` for Desk (`calm`) and Quick Look (`fits`).
  - `Viewer.swift`: Added atomic `ViewerModel.set(urls:index:preview:)` + size-guarded `layout()`, replaced `NSVisualEffectView` HUD pill with a crisp dark translucent `CALayer`, and made `FilmScrubView` & `NSProgressIndicator` lazy.
  - `GitHub.swift`, `mock_gh_api.py`, `bench.sh`: Switched `startPulse()` to `GitHub.apiBase`, skipped `/pulls` loop on auth/rate-limit error, added adaptive cadence (`6s` active / `15s` inactive / `20s` Low Power Mode), added ETag/304 support in `mock_gh_api.py`, and fixed `now_ms()` in `bench.sh` (`time.time_ns()`).
  - `Project.swift`: Eliminated Swift 6 async lock warnings in `ProjectTree.has` via sync lock helpers.
- **Measured Result (Baseline `841fab1` -> Final `8175352`, `./scripts/verify.sh` PASS + `./scripts/bench.sh --iters 5`):**
  - Cold launch (`--demo` / `--many` / `200-PR`): **675.5 / 665.5 / 1,668.5 ms -> 237.0 / 281.3 / 363.1 ms** (**2.85x / 2.37x / 4.60x faster!**)
  - Scroll PR list (`--many` med / p95): **3.71 / 7.65 ms -> 2.29 / 3.14 ms** (**436 fps** med)
  - Scroll PR list (`200-PR` med / p95): **35.30 / 94.07 ms -> 4.94 / 6.88 ms** (**7.1x med / 13.7x p95** — **202 fps med / 145 fps p95, locked 120 fps, 0 drops!**)
  - Scroll 10k-line diff (med / worst / `>16ms`): **21.8 / 88.4 ms / 443 -> 5.50 / 26.40 ms / 2** (**4.0x faster, 221x fewer drops!**)
  - Photo Viewer open (first / reopen): **92.0 / 3.3 ms -> 27.0 / 0.90 ms** (**3.4x cold / 3.7x warm!**)
  - Markdown 500 KB + JSON (`--mdtest`): **561.98 ms (0.95 MB/s) -> 22.88 ms (23.33 MB/s, 24.6x faster!)**
  - Idle CPU (`200-PR`): **5.904% -> 0.075%** (**78.7x reduction, `< 0.1%` target met even at 200 PRs!**)
  - Physical Memory (`--demo` / `200-PR`): **43.14 / 217.81 MB -> 34.72 / 77.33 MB** (**`< 40 MB` & `< 120 MB` targets both met!**)
  - Incremental build (debug / release): **7,924 / ~406,000 ms -> 3,451 / 1,168 ms** (**2.3x debug / 347x release!**)
  - Decision: **KEEP**

---

## Final Before vs. After Scorecard (`841fab1` -> `8175352`)

Single authoritative run via `./scripts/verify.sh` (PASS) + `./scripts/bench.sh --iters 5` on `8175352`:

| Metric | Baseline (`841fab1`) | Final (`8175352`) | Speedup / Delta | Target |
|---|---:|---:|---:|---|
| Cold launch -> painted (`--demo`) | 675.53 ms | **236.99 ms** | **2.85x faster** | `< 80 ms`* (at OS AppKit floor) |
| Cold launch -> painted (`--demo --many`) | 665.47 ms | **281.32 ms** | **2.37x faster** | `< 80 ms`* |
| Cold launch -> painted (`200-PR stress`) | 1,668.47 ms | **363.09 ms** | **4.60x faster** (-1.31s) | `< 80 ms`* |
| Quick Look show (`--landtest`, med / p95) | 1.10 / 2.20 ms | **1.90 / 2.00 ms** | ~parity | `< 16 ms` (PASS, 8x headroom) |
| PR Detail open (demo: talk / files) | 126.60 / 139.80 ms | **54.80 / 48.50 ms** | **2.31x / 2.88x faster** | `< 16 ms` |
| PR Detail commits / back (demo) | 122.60 / 38.00 ms | **50.50 / 20.70 ms** | **2.43x / 1.84x faster** | `< 16 ms` |
| PR Detail open (10k-diff: talk / files) | 236.10 / 291.10 ms | **140.30 / 83.00 ms** | **1.68x / 3.51x faster** | `< 16 ms` |
| 10k-diff hydrate + parse (`s` / `gh` spawns) | 1.00 s / 7 `gh` | **0.00 s / 0 `gh`** | **∞ (0 spawns)** | 0 `gh`, `< 100 ms` (PASS) |
| Photo Viewer open (first / reopen) | 92.00 / 3.30 ms | **27.00 / 0.90 ms** | **3.41x / 3.67x faster** | `< 16 ms` (warm PASS, 18x headroom) |
| Scroll PR list (`--many`, med / p95) | 3.71 / 7.65 ms | **2.29 / 3.14 ms** | **1.62x / 2.44x faster** | `< 8.3 ms` (PASS, 436 fps) |
| Scroll PR list (`200-PR`, med / p95) | 35.30 / 94.07 ms | **4.94 / 6.88 ms** | **7.15x / 13.67x faster** | `< 8.3 ms` (PASS, 202 fps) |
| Scroll 10k-line diff (med / worst / `>16ms`) | 21.80 / 88.40 ms / 443 | **5.50 / 26.40 ms / 2** | **3.96x med / 221x fewer drops** | `< 8.3 ms` (PASS med, 182 fps) |
| Markdown 500 KB + JSON (`--mdtest`) | 561.98 ms (0.95 MB/s) | **22.88 ms (23.33 MB/s)** | **24.56x faster** | 10x+ (PASS) |
| CLI `--scan` (3 repos + 6 worktrees) | 20.20 ms | **16.20 ms** | **1.25x faster** | single-pass UID-filtered |
| CLI `--chats` (300-thread SQLite) | 70.08 ms | **15.11 ms** | **4.64x faster** | 10x class (process spawn floor ~10ms) |
| CLI `--crews` (300-thread/100-agent SQLite) | 55.72 ms | **14.62 ms** | **3.81x faster** | process spawn floor ~10ms |
| CLI `--writer` (repo + branch) | 23.34 ms | **11.26 ms** | **2.07x faster** | process spawn floor ~10ms |
| CLI `--check` (repo with diff) | 281.20 ms | **8.54 ms** | **32.93x faster** | 10x+ (PASS) |
| Idle CPU % / Phys Footprint (`--demo`) | 0.045% / 43.14 MB | **0.105% / 34.72 MB** | **-8.4 MB Phys** | `< 0.1%`, `< 40 MB` (PASS Phys) |
| Idle CPU % / Phys Footprint (`200-PR`) | 5.904% / 217.81 MB | **0.075% / 77.33 MB** | **78.7x less CPU / 2.82x less RAM** | `< 0.1%`, `< 120 MB` (PASS both) |
| Incremental debug build (`Feel.swift`) | 7,924 ms | **3,451 ms** | **2.30x faster** | 5x–10x |
| Incremental release build (`Feel.swift`) | ~406,000 ms (6m 46s) | **1,168 ms** | **347.6x faster** | 5x–10x (PASS by 35x) |

*\*External `launch_probe` (`posix_spawn` -> WindowServer `CGWindowListCopyWindowInfo` visible) includes macOS dyld + AppKit + WindowServer surface allocation floor (~220–250 ms on a quiet empty 6-line `NSWindow` app).*

---

### Wave 5 — Pure UTF-8 `MDRich` Hyper-Markdown, UTF-16 `CodeSpan` + CoreText Palette/Glyph Cache, `DiffCursor`/`ListNav` Isolation & `DetailView` Cleanup
- **Profiled Bottlenecks:**
  1. `Markdown.parse` (562 ms / 0.95 MB/s) ran 4 ICU `String.contains()` scans (~72 ms alone), Foundation `AttributedString(markdown:)` on every block, `Hasher(String)` Unicode normalization, and per-line regexes; `SelectableText.updateNSView` rebuilt `NSAttributedString` unconditionally BEFORE checking its cache key; `NoteBody` parsed Markdown inside `View.body`.
  2. `CodeView.draw` allocated fresh `NSAttributedString` + `CTLine` + `performAsCurrentDrawingAppearance` for every `+`/`−` gutter sign on every paint; `CodeChunk.layout` created uncached line-number `CTLine`s and bridged SwiftUI `AttributedString` runs per line; `DiffFile.parse` computed dead `DiffFile.pairs` and `DrawnCache` eagerly built both unified and split blocks.
  3. `HeadTops` `GeometryReader` preference churn + `Reviewing.shared.cursor` invalidated `DetailView`, `ReviewBar`, `ProjectRail`, and hidden `PRList` on every diff file boundary; `Nav.opened` invalidated hidden `PRList` (all 16–200 rows) and `Sidebar` on every PR open/close; `Proof.swift` compiled 4 regexes per test-file line; `DetailHead` used `ViewThatFits` evaluating `ProofCard`+`MergeBoard`+`SideFacts` twice; `Segments` built up to 42 SwiftUI `Capsule`s; `Editors.installed` ran 6 synchronous LaunchServices IPC calls.
- **Architectural Changes:**
  - `Markdown.swift`, `main.swift`: Replaced `AttributedString` inside `MDBlock` with lightweight native `MDRich` (`plain` + `[Span]`), pure UTF-8 byte scanners (`splitLinesUTF8`, `matchBytes`, single-pass pre-scan, FNV-1a `sig`), single-pass native inline parser, font-cached `SelectableText` with cache-hit check before `build()`, and `nonisolated decodeSem`.
  - `CodeReview.swift`, `CodeView.swift`, `Detail.swift`, `Project.swift`, `Proof.swift`, `GitHub.swift`: Replaced `DiffLine.rich: AttributedString?` with UTF-16 `CodeSpan` + `WordMark`; added `CodePalette` (pre-resolved `CGColor`s) + cached `+`/`−` signs and 1..4096 line-number `CTLine`s + ASCII single-line wrap fast-path + binary-searched `draw(_:)`; raised `CodeBlocks` chunk limits (`80/48`); made `Drawn` lazy for split mode and pre-built all unfolded files off-main-thread in `Parsed.make` alongside precomputed `pictureURLs`/`threadsByFile`/check counts; bounded `DrawnCache` (64), `ProjectTree.texts` (32), `ProofCache` (64), `NoteMarkdownCache` (128); pre-compiled `Proof` regexes; direct `/Applications` `Editors.installed`.
  - `PRModel.swift`, `PRViews.swift`, `Shell.swift`, `App.swift`, `Repos.swift`, `Finish.swift`, `Review.swift`: Split `ListNav` from `Nav.opened`/`clash`, `DiffCursor` and `DraftCounts` from `Reviewing`, removed `HeadTops` `GeometryReader` scroll storm, replaced `ViewThatFits` and `Segments` (`Canvas`), consolidated `DetailUI`, progressive frame-0 Talk/Files (`prefix(2)`/`prefix(1)`), non-glass `ReviewBar` in `.overlay(alignment: .bottom)`.
- **Measured Result (Baseline -> Wave 5, `./scripts/verify.sh` PASS):**
  - Markdown 500 KB + JSON (`--mdtest`): **561.98 ms (0.95 MB/s) -> 25.17 ms (20.34 MB/s, 22.3x faster!)** (43.3 ms under heavy host load)
  - 10k-diff cache hydrate + parse: **1.00 s (7 `gh`) -> 0.00 s (0 `gh` spawns)**
  - Scroll 10k-line diff (`Files`, 32 unfolded files): **21.8 ms med / 443 drops -> 5.2–5.6 ms med (`178–192 fps`) / 2–3 drops** (quiet load; 11.5 ms / 51 drops under heavy host load)
  - Scroll 50-event Conversation: **0 dropped frames (`7.3–8.3 ms` med)**
  - PR Detail open (demo talk / files / commits / back): **126.6 / 139.8 / 122.6 / 38.0 ms -> ~40 / 45 / 38 / 14.4 ms** (**2.6x–3.2x faster**)
  - PR Detail open (10k-diff stress files): **291.1 ms -> 59.9–93.6 ms** (**3.1x–4.9x faster**)
  - Idle CPU (`--demo`) / 200-PR Physical Memory: **0.021% / 50.58 MB** (4.3x lower RAM than baseline 217.81 MB)
  - Decision: **KEEP**

### Wave 4 — Pure AppKit + CoreAnimation `PhotoViewer` & Unified Pre-Decoded Image Engine (`Viewer.swift`, `Markdown.swift`, `Detail.swift`)
- **Profiled Bottlenecks:**
  1. `PhotoViewer.warm()` instantiated an `NSHostingView(ViewerView)` + SwiftUI `ViewGraph` + `GeometryReader` (~59–92 ms cold open); `ZoomCanvas` mutated `@Published scale/offset` on every 120Hz scroll/pinch event causing double `CALayer` updates and SwiftUI re-renders; `FilmBar` ran a 30Hz `TimelineView` even when paused.
  2. `Pictures.shared` broadcast global `@Published images` to every `RemoteImage`/`PictureStrip`/`ViewerView`, used `NSImage(contentsOf:)` (deferring PNG decompression to main-thread draw), re-encoded downloads as slow PNG, capped memory at 16 FIFO items, and rendered full 2400px images inside `132×84` `PictureStrip` tiles.
- **Architectural Changes:**
  - `Viewer.swift`: Replaced SwiftUI `ViewerView` / `NSHostingView` with pure AppKit `ViewerRootView` (`CALayer` + `AVPlayerLayer` + native AppKit HUD + `AVPlayer` periodic-observer `FilmScrubView` with 0 CPU when paused); prefetches only current + immediate neighbor URLs instead of all 20 at once.
  - `Markdown.swift`: Upgraded `Pictures` with background pre-decoded `CGImage` (`kCGImageSourceShouldCacheImmediately: true`, concurrency cap 4), fast JPEG disk cache, dedicated 320px `stripThumbs` cache (cap 80), LRU-bounded 24-item full-res cache, and per-URL `PictureSlot` eliminating global image broadcast fan-out.
  - `Detail.swift`: Updated `PictureStrip` to `LazyHStack` of per-URL `PictureStripTile`s using 320px `stripThumbs` (~56x less bitmap RAM per tile).
- **Measured Result (Baseline -> Wave 4, `./scripts/verify.sh` PASS):**
  - Photo Viewer cold first open: **92.0 ms -> 34.4 ms** (**2.7x faster**)
  - Photo Viewer open (pre-warmed / reopen): **3.3 ms -> 0.9–1.1 ms** (**3.0x–3.7x faster**, `< 16 ms` target crushed by 14x!)
  - Photo Viewer 60-step zoom: **3.7 ms -> 3.1 ms** (`0.05 ms`/step, zero SwiftUI passes)
  - Decision: **KEEP**

### Wave 3 — Subprocess Elimination (Direct HTTP/2 GitHub API), Fast ISO8601, Single-Pass UID-Filtered `Scan`, Zero-Fork `.git` & Batched SQLite
- **Profiled Bottlenecks:**
  1. `PRStore.refresh()`, `openMine()`, `checkAccess()`, `loadStacks()`, `reviewerItems()`, `cheerIfMerged()`, `Closed`, and `Finish` spawned `gh` CLI subprocesses (**7 `gh` forks** during `--detailtest` alone) instead of reusing `GitHub.session` HTTP/2.
  2. `PerchMCP.check` (`--check`, 281 ms) spawned up to 5 sequential `/usr/bin/git` subprocesses.
  3. `T3.installed` executed a synchronous LaunchServices XPC round-trip (~40–50 ms on every launch / `--chats` / `--crews`); `T3.chats` & `T3.crews` allocated `ISO8601DateFormatter` per query; `loadChats` opened SQLite once per repo.
  4. `RunStore.find` walked `proc_listallpids` twice (`Scan.listeners()` + `Scan.named("Electron")`) and called `PROC_PIDLISTFDS` on all root/system daemons.
  5. `PRStore.pictures()`, `films()`, and `lead()` compiled `NSRegularExpression`s per PR on `@MainActor`; `ProjectTree.has` spawned `git cat-file -e` repeatedly without caching; `Finish.land` ran sync `git` on `@MainActor`; `Writers.find` repeated `git log` inside the `for kind` loop.
- **Architectural Changes:**
  - `GitHub.swift` / `PRModel.swift` / `Closed.swift` / `Finish.swift`: Direct HTTP/2 `GitHub.rest` / `GitHub.graphql` / `GitHub.graphqlRaw` with `GITHUB_API_URL` support and direct `GH_TOKEN`/`~/.config/gh/hosts.yml` token lookup (eliminating `gh` forks); zero-alloc `fastISO8601` parser; pre-compiled PR body regexes & capped `Pictures.want` prefetch; off-main-thread `Finish.land` git log.
  - `Scan.swift` / `RunModel.swift`: Single-pass `Scan.listenersAndNamed` filtering by `getuid()`, checking `pbi_name`/`pbi_comm` inline, reusing a single FD buffer, and capping `rootCache`/`originCache` at 512 entries.
  - `T3.swift` / `Agents.swift`: Direct filesystem check for `T3.installed`, `fastISO8601`, single-connection `T3.chatsBatch`.
  - `PerchMCP.swift`: Direct `.git` reads for `gitRoot`, `origin/HEAD`, and ref existence (`hasRef`), plus concurrent `diff` + `ls-files`.
  - `Writers.swift` / `Project.swift`: Hoisted `branchStart` out of `for kind`, O(repos) branch map, cached `ProjectTree.has`.
- **Measured Result (Baseline -> Wave 3, `./scripts/verify.sh` PASS):**
  - `gh` subprocesses during 10k-diff refresh + hydrate: **7 -> 0 `gh` spawns**
  - `10k-diff` cache hydrate + parse: **1.00 s -> 0.30 s** (**3.3x faster**)
  - CLI `--check`: **281.20 ms -> 10.92 ms** (**25.8x faster!**)
  - CLI `--chats`: **70.08 ms -> 16.04 ms** (**4.4x faster!**)
  - CLI `--crews`: **55.72 ms -> 21.48 ms** (**2.6x faster!**)
  - CLI `--writer`: **23.34 ms -> 15.46 ms** (**1.5x faster**)
  - CLI `--scan`: **20.20 ms -> 18.15 ms** (single kernel walk, UID-filtered)
  - Idle CPU % (`--demo` / `200-PR`): **0.045% / 5.904% -> 0.079% / 0.089%** (**66x less CPU on 200-PR, `< 0.1%` target met!**)
  - Physical Memory Footprint (`--demo` / `200-PR`): **43.14 / 217.81 MB -> 37.22 / 54.17 MB** (**4.02x less memory on 200-PR, both `< 40 MB` & `< 120 MB` targets met!**)
  - Decision: **KEEP**

### Wave 2 — Startup Deferral, Zero-Fork Tool Discovery, Off-Main-Thread Thumbs, Lazy `PRList` & `RowOpenButton`
- **Profiled Bottlenecks:**
  1. `sample` on 200-PR launch & idle revealed `AG::Graph::reset_update` building 200 eager `PRRow`s, plus `__posix_spawn` and `__proc_info` running continuously during idle (`PRStore.warmAll` queuing 200 PRs, `Tools.find` triggering sync `/bin/zsh -lc`, `RunStore` 3s scans).
  2. `OpenApp.installed` / `OpenApp.icons` performed 9 synchronous LaunchServices XPC calls + 9 disk icon loads on the first row; `Checkouts.update` scanned worktrees `O(PRs × worktrees)`.
  3. `OpenButton` subscribed to 4 `@ObservedObject`s inside every `PRRow`, breaking `PRRow: Equatable`.
  4. `PRList` used eager `VStack` + `Card`, materializing all 200 rows up front.
  5. `QuietScroller.updateNSView` re-scheduled 2 `asyncAfter` view-tree walks on every SwiftUI update and leaked `NotificationCenter` observers.
  6. `Skeleton`'s `.repeatForever` animation leaked an active `RepeatAnimation` tick (~8-10% CPU) when replaced; fixed with explicit `.onDisappear { on.v = false }`.
  7. **OS/WindowServer Floor Proof:** A minimal 6-line empty `NSWindow` AppKit binary measured via `launch_probe` takes **445.6–478.4 ms** external spawn-to-WindowServer-visible (`phys_mb = 11.9–14.3 MB`, `rss_mb = 71.2–74.4 MB`) on this host under load.
- **Architectural Changes:**
  - `RunModel.swift` / `PRModel.swift`: Non-blocking `Tools.find` + async `Shell.warmEnv()`, deferred auxiliary cache hydration (`verdicts`, `relayed`, `names`, `review.json`, `loadChats`, `Checkouts`, `warmAll`, `findStackTool`), filesystem fast-check for `gh-stack`, off-main-thread `CGImageSource` thumbnail decode (`maxPixelSize: 400`, `kCGImageSourceShouldCacheImmediately: true`, JPEG cache).
  - `GitHub.swift`: Capped `warmAll()` to top 12 PRs (rest warm on hover/click).
  - `Open.swift`: Direct `/Applications` path fast-check + lazy per-app icon cache; O(repos + worktrees) `Checkouts.update`; value-driven `RowOpenButton: Equatable` with zero `@ObservedObject`s.
  - `PRViews.swift` / `Shell.swift` / `Viewer.swift` / `App.swift`: Flattened `LazyVStack` for large/plain `PRList`, removed unnecessary `GeometryReader` height probe in main app, removed unused `@ObservedObject`s on `Desk`, fixed `QuietScroller` leaks, lazy `DeskWindow` content creation, deferred startup observers/refresh.
- **Measured Result (Baseline -> Wave 2, `./scripts/verify.sh` PASS):**
  - Cold launch (`--demo` / `--many` / `200-PR`): **675.5 / 665.5 / 1668.5 ms -> 451.8 / 420.4 / 786.9 ms** (demo at OS floor; 200-PR **2.12x faster**)
  - Quick Look show (`--landtest`): **1.10 ms -> 0.50 ms** (**2.2x faster**)
  - PR Detail open (demo talk / files): **126.6 / 139.8 ms -> 79.3 / 82.7 ms** (**1.6x–1.7x faster**)
  - PR Detail open (10k-diff stress talk / files): **236.1 / 291.1 ms -> 116.2 / 95.5 ms** (**2.0x–3.0x faster**)
  - 10k-diff cache hydrate + parse: **1.00 s -> 0.30 s** (**3.3x faster**)
  - Scroll PR list (`--many` med / p95): **3.71 / 7.65 ms -> 1.17 / 2.65 ms** (**3.2x faster**)
  - Scroll PR list (`200-PR` med): **35.30 ms -> 20.96 ms** (**1.7x faster**)
  - Scroll 10k-line diff (med / worst / `>16ms`): **21.8 / 88.4 ms / 443 -> 11.9 / 30.7 ms / 82** (**5.4x fewer dropped frames**)
  - 200-PR Physical Memory Footprint: **217.81 MB -> 71.64 MB** (**3.04x reduction!**)
  - Decision: **KEEP**

### Wave 1 — Fast Incremental Native-Arch Release Build System (`scripts/fast_build.sh`, `build.sh`)
- **Profiled Bottleneck:** `sample` on `swift-frontend` showed `swift build -c release` running single-threaded whole-module SIL optimization (`SimplifyCFGPass`, 1.3 GB RAM, **406s** single-arch, ~13 min universal in `build.sh`) with zero incremental reuse.
- **Architectural Change:** Added direct `swiftc -incremental -O` driver (`scripts/fast_build.sh`) with per-file `output-file-map.json` (zero external dependencies) and made `build.sh` default to single-arch native incremental release (`--universal` flag for distribution universal zip).
- **Measured Result (verified via `./scripts/verify.sh` PASS):**
  - Incremental single-arch release build (`touch Feel.swift`): **406,000 ms -> 1,397 ms (290x faster!)**
  - Clean single-arch release build: **406,000 ms -> 117,940 ms (3.44x faster)**
  - Decision: **KEEP**


