# Perch Website Performance, Zero-Flicker, SEO & AEO Optimization Log

> Branch: `perf/hyper-web` (branched from `main` @ `dde10ba`)
> Target: `https://perchgit.com` (`docs/` + `tools/site.py`)
> Methodology: Profile first -> build deterministic real-WebKit benchmark & verification harness -> execute incremental, keep-or-revert waves -> prove every win with measurements and screenshots.

---

## Phase 0 — Architecture Map & Baseline

### Critical Rendering Path & Bottleneck Audit
1. **First-Screen Load & Animation Flickers (`docs/index.html`):**
   - **Reveal flash-then-hide (`1` detected):** `#with .lap` intentionally peeks `2.75rem` into the bottom of the first viewport (`.desk { --hh: calc(var(--vh) - 2*var(--gap) - 2.75rem) }`). It renders visible during HTML parse (`opacity: 1`), then line 1626 dynamically adds `.rv` (`opacity: 0; translate: 0 1.25rem`) while `IntersectionObserver` uses `rootMargin: "0px 0px -6% 0px"` -> `#with .lap` flashes visible at `140ms` then vanishes!
   - **Hero double-render wipe (`1` detected):** Line 1366 mounts `.shot .w` (`app("finish", true)`), then line 1470 inside the hero loop immediately calls `build()`, replacing `shot.innerHTML` a second time mid-`popin` animation.
   - **Version flash (`1` detected, `2` stale occurrences):** Lines 1088 & 1235 hardcode `Version 2.0.0`, then line 1640 fetches `https://api.github.com/repos/galshichrur/perch/releases/latest` at runtime on every visit to rewrite it to `Version 2.3.0`.
   - **Blank early paint (`140ms` screenshot blank, `FCP = 368ms`, `LCP = 420ms`):** 81.8 KB of inline CSS (987 lines, mostly iterative overrides + dead rules + 1 stray CSS syntax error at line 991-992) sits before `<body>`, fonts (`471.4 KB`) and hero wallpaper (`wall.webp`) lack `<link rel="preload">`, and all 6 interactive app mockups (2,341 DOM nodes) are built synchronously before first paint.
   - **Background timer & off-screen work:** `ANALYTICS` runs a `setInterval(..., 500)` loop for 15 seconds; 5 `canvas.px` particle loops, `.art::before` wallpaper pan, and `.look .film .stage` 3-layer masked `backdrop-filter: blur()` run eagerly even off-screen.
2. **Payload Bloat:**
   - `docs/index.html`: **162.9 KB raw / 46.3 KB gzip** (inline CSS alone is **81.8 KB**).
   - `docs/fonts/OpenRunde-{Regular,Medium,Semibold}.woff2`: **471.4 KB** loaded on every page (home + all subpages).
   - `docs/img/gemini-4-neon-scorecard.png`: **83 KB PNG** (can convert to crisp WebP) plus heavy WebPs (`menubar.webp` 188 KB, `streams.webp` 105 KB).
3. **SEO & AEO Gaps (`53 / 100` baseline):**
   - Home FAQ mismatch: `9` visible `<details>` questions vs `7` in `FAQPage` JSON-LD.
   - Heading hierarchy skip (`h2 -> h5` in `docs/index.html` footer) and skip-link pointing to `#dots` instead of `#top`.
   - Missing `HowTo` JSON-LD on `/install/`, `ItemList`/`TechArticle` on `/alternatives/`, missing `image`/`wordCount`/`publisher` on `BlogPosting`, and minimal `SoftwareApplication` metadata.
   - Missing AEO assets: no `llms-full.txt`, no explicit AI search crawler rules in `robots.txt`, no `feed.xml`, and `0/20` pages linking `<link rel="alternate" type="text/plain" href=".../llms.txt">`.

### Harness Created
- `scripts/lib/web_probe.swift` — Real macOS `WKWebView` cold-cache browser probe (FCP, LCP, CLS, DCL, Load, Fonts Ready, Hero Mount, DOM count, byte breakdown, real-time flicker/wipe/version-flash detectors, early `140ms` + settled desktop/mobile PNG snapshots).
- `scripts/lib/web_audit.py` — Static auditor across all 22 HTML pages (payloads, CSS brace balance, JSON-LD validation, link/image integrity, heading hierarchy, SEO/AEO 100-point rubric).
- `scripts/web_bench.sh` — Repeatable local HTTP server + warmup + 5 desktop + mobile + blog benchmark runner.
- `scripts/web_verify.sh` — Strict automated regression gate.

### Phase 0 Baseline (`dde10ba`, 5 desktop iterations + mobile + blog)
| Metric | Baseline |
|---|---|
| Home FCP (desktop 1440×900, med / p95) | `368.00 ms` / `485.00 ms` |
| Home LCP (desktop 1440×900, med / p95) | `420.00 ms` / `524.00 ms` |
| Home DOMContentLoaded / Load | `234.00 ms` / `405.00 ms` |
| Home Fonts Ready / Hero App Mounted | `406.00 ms` / `218.00 ms` |
| Home CLS (desktop / mobile) | `0.0000` / `0.0000` |
| Mobile FCP / LCP (390×844) | `269.00 ms` / `316.00 ms` |
| Reveal Flickers / Hero Wipes / Ver Flashes | `1 / 1 / 1` |
| Initial DOM Nodes (DCL / Load) | `2,341` / `2,341` |
| Home Payload Loaded (KB / local reqs) | `669.9 KB` (`11` reqs) |
| Fonts Loaded / Images Loaded (Home) | `471.4 KB` / `35.1 KB` |
| `docs/index.html` Size (raw / gzip) | `162.9 KB` / `46.3 KB` |
| `index.html` Inline CSS / `site.css` | `81.8 KB` / `14.2 KB` |
| Blog Post FCP / Loaded Payload | `46.00 ms` / `509.8 KB` |
| CSS Syntax / JSON-LD / JS Errors | `1 / 0 / 0` |
| Home FAQ Visible / Schema / Stale Ver | `9 / 7` (`stale: 2`) |
| Heading Skips / Missing Img Dims | `1` / `0` |
| AEO (`llms-full` / AI bots / `feed.xml` / head links) | `no / no / no` (`0/20`) |
| **SEO + AEO Audit Score** | **`53 / 100`** (`6` schemas) |
