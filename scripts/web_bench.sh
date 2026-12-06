#!/usr/bin/env bash
# Deterministic real-WebKit performance, flicker, payload, and SEO/AEO benchmark suite for Perch website (docs/).
# Usage: ./scripts/web_bench.sh [--iters N] [--json <out.json>] [--shots <dir>]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DOCS_DIR="$ROOT_DIR/docs"
WORK_DIR="/tmp/perch-web-bench"
PROBE_BIN="$WORK_DIR/web_probe"
PROBE_SRC="$ROOT_DIR/scripts/lib/web_probe.swift"
AUDIT_PY="$ROOT_DIR/scripts/lib/web_audit.py"

ITERS=5
JSON_OUT=""
SHOT_DIR=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --iters) ITERS="$2"; shift 2 ;;
    --json) JSON_OUT="$2"; shift 2 ;;
    --shots) SHOT_DIR="$2"; shift 2 ;;
    *) echo "Unknown arg: $1" >&2; exit 2 ;;
  esac
done

mkdir -p "$WORK_DIR"
if [[ ! -x "$PROBE_BIN" || "$PROBE_SRC" -nt "$PROBE_BIN" ]]; then
  swiftc -O -framework AppKit -framework WebKit -framework Foundation "$PROBE_SRC" -o "$PROBE_BIN"
fi

# Start local static HTTP server serving docs/ with gzip-aware / clean Content-Type headers
PORT_FILE="$WORK_DIR/port_$$"
rm -f "$PORT_FILE"
python3 - "$DOCS_DIR" "$PORT_FILE" <<'PY' >/dev/null 2>&1 &
import functools, http.server, os, sys
docs_dir, port_file = sys.argv[1], sys.argv[2]
class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, fmt, *args): pass
    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()
handler = functools.partial(QuietHandler, directory=docs_dir)
srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
with open(port_file, "w") as f:
    f.write(str(srv.server_port))
srv.serve_forever()
PY
SRV_PID=$!
trap '{ kill "$SRV_PID" 2>/dev/null; wait "$SRV_PID" 2>/dev/null; rm -f "$PORT_FILE"; } >/dev/null 2>&1 || true' EXIT

for _ in $(seq 1 50); do
  [[ -s "$PORT_FILE" ]] && break
  sleep 0.02
done
PORT="$(cat "$PORT_FILE")"
BASE_URL="http://127.0.0.1:$PORT"

echo "=== Perch Website Benchmark Suite (iters=$ITERS) ==="
echo "Commit: $(git rev-parse --short HEAD) ($(git branch --show-current))"
echo "[1/3] Running static payload, HTML/CSS/JSON-LD, and SEO/AEO audit..."
AUDIT_JSON="$(python3 "$AUDIT_PY" "$DOCS_DIR")"

echo "[2/3] Running cold-cache real-WebKit benchmark (warmup + $ITERS desktop runs + mobile run)..."
"$PROBE_BIN" --url "$BASE_URL/" --width 1440 --height 900 --settle 1200 >/dev/null 2>&1 || true

RUNS_FILE="$WORK_DIR/runs_$$.jsonl"
rm -f "$RUNS_FILE"
for idx in $(seq 1 "$ITERS"); do
  if [[ -n "$SHOT_DIR" && "$idx" -eq 1 ]]; then
    mkdir -p "$SHOT_DIR"
    "$PROBE_BIN" --url "$BASE_URL/" --width 1440 --height 900 --settle 1400 --early-shot "$SHOT_DIR/home_early_140ms.png" --shot "$SHOT_DIR/home_desktop.png" >> "$RUNS_FILE"
  else
    "$PROBE_BIN" --url "$BASE_URL/" --width 1440 --height 900 --settle 1400 >> "$RUNS_FILE"
  fi
done

if [[ -n "$SHOT_DIR" ]]; then
  MOBILE_JSON="$("$PROBE_BIN" --url "$BASE_URL/" --width 390 --height 844 --settle 1400 --shot "$SHOT_DIR/home_mobile.png")"
else
  MOBILE_JSON="$("$PROBE_BIN" --url "$BASE_URL/" --width 390 --height 844 --settle 1400)"
fi

echo "[3/3] Checking subpage load (blog post + install guide)..."
BLOG_JSON="$("$PROBE_BIN" --url "$BASE_URL/blog/gemini-4-neon-347x-faster/" --width 1440 --height 900 --settle 900)"

python3 - "$AUDIT_JSON" "$RUNS_FILE" "$MOBILE_JSON" "$BLOG_JSON" "$JSON_OUT" <<'PY'
import json, sys

audit = json.loads(sys.argv[1])
runs = [json.loads(line) for line in open(sys.argv[2]) if line.strip()]
mobile = json.loads(sys.argv[3])
blog = json.loads(sys.argv[4])
json_out = sys.argv[5]

def med(key):
    vals = sorted(r.get(key, 0) for r in runs)
    n = len(vals)
    if not n: return 0
    return vals[n // 2] if n % 2 else (vals[n // 2 - 1] + vals[n // 2]) / 2

def p95(key):
    vals = sorted(r.get(key, 0) for r in runs)
    if not vals: return 0
    return vals[min(len(vals) - 1, int((len(vals) - 1) * 0.95 + 0.5))]

def worst(key):
    vals = [r.get(key, 0) for r in runs]
    return max(vals) if vals else 0

all_js_errs = sum(len(r.get("js_errors", [])) for r in runs) + len(mobile.get("js_errors", [])) + len(blog.get("js_errors", []))

summary = {
    "desktop_fcp_med_ms": round(med("fcp_ms"), 2),
    "desktop_fcp_p95_ms": round(p95("fcp_ms"), 2),
    "desktop_lcp_med_ms": round(med("lcp_ms"), 2),
    "desktop_lcp_p95_ms": round(p95("lcp_ms"), 2),
    "desktop_dcl_med_ms": round(med("dcl_ms"), 2),
    "desktop_load_med_ms": round(med("load_ms"), 2),
    "desktop_fonts_ready_med_ms": round(med("fonts_ready_ms"), 2),
    "desktop_first_hero_med_ms": round(med("first_hero_ms"), 2),
    "desktop_cls_worst": round(worst("cls"), 4),
    "desktop_dom_dcl": int(med("dom_dcl")),
    "desktop_dom_load": int(med("dom_load")),
    "desktop_local_requests": int(med("local_requests")),
    "desktop_total_kb": round(med("total_bytes") / 1024.0, 1),
    "desktop_font_kb": round(med("font_bytes") / 1024.0, 1),
    "desktop_img_kb": round(med("img_bytes") / 1024.0, 1),
    "reveal_flickers_worst": int(worst("reveal_flickers")),
    "hero_wipes_worst": int(worst("hero_wipes")),
    "ver_flashes_worst": int(worst("ver_flashes")),
    "h1_opacity_min": round(min((r.get("h1_opacity", 1.0) for r in runs), default=1.0), 3),
    "shot_opacity_min": round(min((r.get("shot_opacity", 1.0) for r in runs), default=1.0), 3),
    "active_animations": int(med("active_animations")),
    "mobile_fcp_ms": mobile.get("fcp_ms", 0),
    "mobile_lcp_ms": mobile.get("lcp_ms", 0),
    "mobile_cls": mobile.get("cls", 0),
    "mobile_reveal_flickers": mobile.get("reveal_flickers", 0),
    "blog_fcp_ms": blog.get("fcp_ms", 0),
    "blog_total_kb": round(blog.get("total_bytes", 0) / 1024.0, 1),
    "js_errors": all_js_errs,
    **audit,
}

print("")
print("=" * 80)
print("                    PERCH WEBSITE BENCHMARK SUMMARY")
print("=" * 80)
print(f"{'Metric':<44} {'Median / Value':>16} {'P95 / Detail':>16}")
print("-" * 80)
print(f"{'Home FCP (desktop 1440x900)':<44} {summary['desktop_fcp_med_ms']:>13.2f} ms {summary['desktop_fcp_p95_ms']:>13.2f} ms")
print(f"{'Home LCP (desktop 1440x900)':<44} {summary['desktop_lcp_med_ms']:>13.2f} ms {summary['desktop_lcp_p95_ms']:>13.2f} ms")
print(f"{'Home DOMContentLoaded / Load':<44} {summary['desktop_dcl_med_ms']:>13.2f} ms {summary['desktop_load_med_ms']:>13.2f} ms")
print(f"{'Home Fonts Ready / Hero App Mounted':<44} {summary['desktop_fonts_ready_med_ms']:>13.2f} ms {summary['desktop_first_hero_med_ms']:>13.2f} ms")
print(f"{'Home CLS (desktop / mobile)':<44} {summary['desktop_cls_worst']:>16.4f} {summary['mobile_cls']:>16.4f}")
print(f"{'Mobile FCP / LCP (390x844)':<44} {summary['mobile_fcp_ms']:>13.2f} ms {summary['mobile_lcp_ms']:>13.2f} ms")
print(f"{'Reveal Flickers / Hero Wipes / Ver Flashes':<44} {str(summary['reveal_flickers_worst']) + ' / ' + str(summary['hero_wipes_worst']) + ' / ' + str(summary['ver_flashes_worst']):>16} {'mob:' + str(summary['mobile_reveal_flickers']):>16}")
print(f"{'Initial DOM Nodes (DCL / Load)':<44} {summary['desktop_dom_dcl']:>16} {summary['desktop_dom_load']:>16}")
print(f"{'Home Payload Loaded (KB / local reqs)':<44} {summary['desktop_total_kb']:>13.1f} KB {str(summary['desktop_local_requests']) + ' reqs':>16}")
print(f"{'Fonts Loaded / Images Loaded (Home)':<44} {summary['desktop_font_kb']:>13.1f} KB {summary['desktop_img_kb']:>13.1f} KB")
print(f"{'index.html Size (raw / gzip)':<44} {summary['home_html_bytes']/1024:>13.1f} KB {summary['home_html_gz_bytes']/1024:>13.1f} KB")
print(f"{'index.html Inline CSS / site.css':<44} {summary['home_css_bytes']/1024:>13.1f} KB {summary['site_css_bytes']/1024:>13.1f} KB")
print(f"{'Blog Post FCP / Loaded Payload':<44} {summary['blog_fcp_ms']:>13.2f} ms {summary['blog_total_kb']:>13.1f} KB")
print(f"{'CSS Syntax Errors / JSON-LD / JS Errors':<44} {str(summary['css_syntax_errors']) + ' / ' + str(summary['jsonld_errors']) + ' / ' + str(summary['js_errors']):>16} {'links:' + str(len(summary['broken_links'])) + ' imgs:' + str(len(summary['broken_imgs'])):>16}")
print(f"{'Home FAQ Visible / Schema / Stale Ver':<44} {str(summary['home_faq_visible']) + ' / ' + str(summary['home_faq_schema']):>16} {'stale:' + str(summary['home_ver_stale']):>16}")
print(f"{'Heading Skips / Missing img dims':<44} {summary['heading_skips_count']:>16} {summary['missing_img_dims']:>16}")
print(f"{'AEO: llms-full / AI bots / feed.xml':<44} {('yes' if summary['llms_full_exists'] else 'no') + ' / ' + ('yes' if summary['ai_bots_allowed'] else 'no') + ' / ' + ('yes' if summary['feed_xml_exists'] else 'no'):>16} {str(summary['pages_with_llms_link']) + '/' + str(summary['pages_total']-1) + ' head':>16}")
print(f"{'SEO + AEO Audit Score':<44} {str(summary['seo_aeo_score']) + ' / 100':>16} {str(len(summary['schema_types'])) + ' schemas':>16}")
print("=" * 80)

if json_out:
    with open(json_out, "w") as f:
        json.dump(summary, f, indent=2)
PY
rm -f "$RUNS_FILE"
