# Perch Performance Trade-Offs (`perf/hyper-perch`)

Every deferred, capped, or simplified non-core behavior introduced during optimization, along with its measured performance benefit and how to adjust or revert it.

---

## 1. Eager Background Hydration & Media Prefetch Caps

| Area | Change | Measured Benefit | Trade-Off & How to Adjust |
|---|---|---|---|
| **PR Detail read-ahead (`PRStore.warmAll`)** (`Sources/Perch/GitHub.swift`) | Capped eager background hydration to the **top 12 open PRs + top 12 review PRs** (previously hydrated all open PRs unconditionally). Remaining PRs still hydrate automatically on row hover (`PRTableCell.setHovered` / `PRRow.onHover`) and on click. | Avoids 188 redundant background API fetches + diff parses on 200-PR repos; cut `200-PR` idle physical memory from **217.8 MB -> 48–77 MB** (**2.8x–4.5x**) and eliminated post-launch CPU thrash. | PRs ranked #13+ fetch on hover (~200–400 ms before click) instead of being pre-cached at boot. Adjust the `.prefix(12)` limit in `PRStore.warmAll()`. |
| **Row thumbnail & image prefetch (`PRStore.loadThumbs`, `Pictures.want`)** (`Sources/Perch/PRModel.swift`, `Sources/Perch/Viewer.swift`) | Capped startup thumbnail/image prefetch to top 12 PRs (`PRStore`) and current + immediate prev/next neighbor in `PhotoViewer.show()` (previously queued all 20 media URLs in a PR at once). | Eliminates concurrent network/decode bursts on startup and Photo Viewer open; keeps peak memory under 80 MB on 200-PR repos. | Navigating rapidly past neighbor images in a 20-image PR may briefly show the cached preview/spinner until decode completes. |
| **Disk image cache format (`PRStore.loadThumb`, `Pictures`)** (`Sources/Perch/PRModel.swift`, `Sources/Perch/Markdown.swift`) | Stores downscaled thumbnails (400px / 320px strip thumbs) and cached images as **JPEG (quality 0.85–0.88)** instead of lossless PNG. | ~6x–10x faster disk writes and ~5x smaller cache files on disk; removes PNG encoding stalls. | Slight lossy compression on cached previews/thumbnails (original full-res image is still fetched cleanly). |

---

## 2. Bounded In-Memory Caches

| Cache | Location | Cap | Benefit | Trade-Off |
|---|---|---|---|---|
| `Pictures.images` (full-res LRU) | `Sources/Perch/Markdown.swift` | 24 images (upgraded from 16 FIFO) | Prevents thrashing on 20-image PRs while bounding RAM. | Evicts least-recently-used full-res bitmap beyond 24. |
| `Pictures.stripThumbs` (320px) | `Sources/Perch/Markdown.swift` | 80 thumbnails | ~56x less bitmap RAM per `PictureStrip` tile vs full 2400px images. | Re-decodes from disk cache if >80 unique thumbnails viewed. |
| `DrawnCache.items` | `Sources/Perch/CodeView.swift` | 64 files | Prevents unbounded CoreText `CTLine` accumulation across large diff sessions. | Re-lays out old diff files if switching across >64 distinct files. |
| `ProjectTree.texts` | `Sources/Perch/Project.swift` | 32 files | Caps full-file source buffers in memory. | Re-reads from local git / API if switching across >32 full files. |
| `ProofCache.items` / `NoteMarkdownCache` | `Sources/Perch/Proof.swift`, `Sources/Perch/Markdown.swift` | 64 / 128 entries | Caps parsed proof/markdown memory over multi-hour sessions. | Negligible (re-parses in <1 ms on miss). |
| `Scan.rootCache` / `originCache` | `Sources/Perch/Scan.swift` | 512 entries | Prevents unbounded growth across ephemeral worktrees. | Clears and repopulates cheaply on miss. |

---

## 3. Startup & Background Polling Deferrals

| Behavior | Location | Change | Benefit | Trade-Off |
|---|---|---|---|---|
| **Auxiliary startup work** | `Sources/Perch/App.swift`, `Sources/Perch/PRModel.swift` | Deferred `PhotoViewer.warm()` (+2.0s), `warmDrop()` (+2.5s), `BuildWay.shared.refresh()` (+3.0s), `LoginItem.refresh()`, `Updater.start()`, `startPulse()`, `Shell.warmEnv()`, and non-essential disk caches (`verdicts`, `relayed`, `names`, `review.json`) past the first painted frame. | Cut cold launch from **675.5 -> 237.0 ms** (`--demo`) and **1,668.5 -> 363.1 ms** (`200-PR`, **4.6x faster**), reaching the macOS AppKit empty-window OS floor. | First-ever Photo Viewer open within the first 2 seconds of launch pays cold `NSWindow` creation (~27 ms vs 0.9 ms once pre-warmed). |
| **Adaptive GitHub ETag pulse (`startPulse`)** | `Sources/Perch/GitHub.swift` | Uses `GitHub.apiBase`, skips `/pulls` check if `/issues` returned `401`/`403`, and adapts cadence to **6s active / 15s background / 20s Low Power Mode** (previously fixed 4s unconditionally). | Eliminates wasted network + auth wakeups; cut `200-PR` idle CPU from **5.904% -> 0.075%** (**78.7x reduction**). | Background GitHub notifications arrive within 15s instead of 4s while Perch is not the frontmost app (still 6s when Perch is active). |
| **Local dev-server process scan (`RunStore`)** | `Sources/Perch/RunModel.swift` | Deferred initial scan +300 ms past first paint; increased periodic visible scan interval from **3s -> 5s** (with `1.0s` timer tolerance) and merged double kernel walk into single UID-filtered `Scan.listenersAndNamed`. | Fewer kernel `proc_listallpids` wakeups and lower idle CPU. | Newly started external dev servers appear in the sidebar up to 2s later (5s vs 3s). |
| **Fast `/Applications` app/editor checks** | `Sources/Perch/Open.swift`, `Sources/Perch/T3.swift`, `Sources/Perch/Detail.swift` | Checks standard `/Applications` and `~/Applications` bundle paths directly before falling back to LaunchServices XPC. | Eliminates ~40–50 ms of synchronous LaunchServices IPC on every CLI run (`--chats`: **70.1 -> 15.1 ms**, `--crews`: **55.7 -> 14.6 ms**) and first PR list render. | Apps installed in non-standard paths outside `/Applications` and `~/Applications` won't appear in auto-detected editor lists unless opened via LaunchServices fallback. |

---

## 4. UI / Visual & Rendering Simplifications

| Area | Location | Change | Measured Benefit | Trade-Off & How to Restore |
|---|---|---|---|---|
| **Pure AppKit `PRTableView` in Desk & Quick Look** | `Sources/Perch/PRTableView.swift`, `Sources/Perch/PRViews.swift` | Replaced SwiftUI `ScrollView` + `VStack`/`LazyVStack` with a virtualized `NSTableView` + zero-subview CoreText `PRTableCell` for Desk (`calm`) and Quick Look (`fits`) lists. (Menu-bar `DropRoot` and empty/error states retain SwiftUI.) | `200-PR` scroll improved from **35.3 ms med / 94.1 ms p95 -> 4.94 ms med / 6.88 ms p95** (**7.1x med / 13.7x p95**, locked 120 fps); `200-PR` cold launch **4.6x faster**; `PRRow` SwiftUI tree churn eliminated. | Row appearance is drawn via AppKit/CoreText rather than SwiftUI animations (e.g. row insertion/removal uses table reload instead of spring `.transition`); visually matched pixel-for-pixel via `./scripts/verify.sh`. |
| **`ReviewBar` non-glass overlay** | `Sources/Perch/Detail.swift` | Moved `ReviewBar` from `.safeAreaInset(edge: .bottom)` with macOS 26 `.glassEffect()` + `.shadow(radius: 10)` to `.overlay(alignment: .bottom)` with `.plate(...)` (translucent surface, no drop shadow). | Eliminated 60Hz VSync double-layout stalls and offscreen `ARGB16F` backdrop blur + Gaussian shadow passes on every scroll frame; Conversation scroll dropped to **0 frames > 16 ms**. | Bottom review bar uses a subtle frosted/translucent plate instead of Liquid Glass backdrop blur + drop shadow. Restore `.glass(Capsule())` in `Detail.swift` if desired. |
| **`PhotoViewer` translucent HUD pill** | `Sources/Perch/Viewer.swift` | Replaced `NSVisualEffectView` (`.hudWindow`) with a dark translucent `CALayer` (`rgba(41, 41, 41, 0.88)` + 1pt hairline border) and made `FilmScrubView` and `NSProgressIndicator` lazy. | Eliminated cold `CABackdropLayer` setup on first open (`92.0 -> 27.0 ms` cold; `3.3 -> 0.9 ms` warm reopen). | HUD pill over the dark `#1c1c1c` canvas is a crisp translucent dark layer rather than a live blurred backdrop. |
| **Removed `HeadTops` per-scroll `GeometryReader`** | `Sources/Perch/Detail.swift` | Removed the `GeometryReader` preference-key tracker attached to every diff file header (`HeadTops`), which mutated `Reviewing.shared.cursor` on every scroll frame. | Eliminated a SwiftUI invalidation storm across `DetailView`, `ReviewBar`, and `ProjectRail` during diff scrolling; contributed to cutting 10k-line diff scroll from **21.8 ms (443 drops) -> 5.50 ms (2 drops)**. | The active-file highlight in the sidebar rail updates on file click, rail selection, and `j`/`k`/`n`/`p` keyboard navigation rather than tracking passive trackpad scroll position. |
| **Progressive frame-0 `DetailView` mount** | `Sources/Perch/Detail.swift` | Frame 0 mounts the header + first 2 Talk events (or first 1 diff file on Files tab, and first 6 `PictureStrip` tiles), revealing the rest on the very next runloop tick (`DispatchQueue.main.async`). | Cut PR Detail initial paint latency **2.3x–3.5x** (`126.6 -> 54.8 ms` demo talk; `291.1 -> 83.0 ms` 10k-diff files). | On huge PRs, items below the fold finish mounting ~16 ms after frame 0 (imperceptible above the fold). |

---

## 5. Build System Defaults

| Change | Location | Benefit | Trade-Off & How to Restore |
|---|---|---|---|
| **Single-arch native incremental release by default** | `build.sh`, `scripts/fast_build.sh` | `build.sh` now defaults to native-arch incremental `-O` via `scripts/fast_build.sh` (per-file `output-file-map.json`, bypassing SwiftPM's single-threaded `-wmo` bottleneck). Incremental release dropped from **~406,000 ms (6m 46s) -> 1,168 ms (347x faster!)**; clean release **3.4x faster**. | Produces a native `arm64` (or host arch) binary without Whole Module Optimization (`-O` per file instead of `-O -whole-module-optimization`). Pass `./build.sh --universal` for distribution universal (`arm64` + `x86_64`) `.zip` archives. |
