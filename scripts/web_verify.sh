#!/usr/bin/env bash
# Automated verification gate for Perch website (docs/).
# Fails on broken internal links/images, invalid JSON-LD, CSS brace errors, JS runtime errors,
# animation/reveal flickers, stale version text, or blank screenshots.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK_DIR="/tmp/perch-web-verify"
rm -rf "$WORK_DIR" && mkdir -p "$WORK_DIR/shots"

"$ROOT_DIR/scripts/web_bench.sh" --iters 2 --json "$WORK_DIR/result.json" --shots "$WORK_DIR/shots"

python3 - "$WORK_DIR/result.json" "$WORK_DIR/shots" <<'PY'
import json, os, struct, sys

res = json.load(open(sys.argv[1]))
shot_dir = sys.argv[2]
errs = []

if res["css_syntax_errors"] > 0:
    errs.append(f"CSS syntax errors: {res['css_syntax_errors']}")
if res["jsonld_errors"] > 0:
    errs.append(f"JSON-LD parse errors: {res['jsonld_errors']}")
if res["js_errors"] > 0:
    errs.append(f"Runtime JS errors in WebKit: {res['js_errors']}")
if res["broken_links"]:
    errs.append(f"Broken internal links ({len(res['broken_links'])}): {res['broken_links'][:5]}")
if res["broken_imgs"]:
    errs.append(f"Broken images ({len(res['broken_imgs'])}): {res['broken_imgs'][:5]}")
if res["reveal_flickers_worst"] > 0:
    errs.append(f"Reveal flash-then-hide flickers detected: {res['reveal_flickers_worst']}")
if res["hero_wipes_worst"] > 0:
    errs.append(f"Hero app double-render wipe detected: {res['hero_wipes_worst']}")
if res["ver_flashes_worst"] > 0:
    errs.append(f"Version flash detected: {res['ver_flashes_worst']}")
if res["home_ver_stale"] > 0:
    errs.append(f"Stale hardcoded version in index.html ({res['home_ver_stale']} occurrences)")
if res.get("h1_opacity_min", 1.0) < 0.99 or res.get("shot_opacity_min", 1.0) < 0.99:
    errs.append(f"Hero stayed invisible after settle (h1={res.get('h1_opacity_min')}, shot={res.get('shot_opacity_min')})")

for name in ("home_early_140ms.png", "home_desktop.png", "home_mobile.png"):
    p = os.path.join(shot_dir, name)
    if not os.path.exists(p):
        errs.append(f"Missing snapshot {name}")
        continue
    data = open(p, "rb").read()
    if data[:8] != b"\x89PNG\r\n\x1a\n" or len(data) < 8192:
        errs.append(f"Invalid or blank snapshot {name} ({len(data)} bytes)")
    else:
        w, h = struct.unpack(">II", data[16:24])
        print(f"  OK {name}: {w}x{h} ({len(data)//1024} KB)")

if errs:
    print("\n=== WEB VERIFY FAIL ===", file=sys.stderr)
    for e in errs:
        print("  - " + e, file=sys.stderr)
    sys.exit(1)

print("\n=== WEB VERIFY PASS ===")
PY
