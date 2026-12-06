#!/usr/bin/env bash
# Deterministic, repeatable performance benchmark suite for Perch.
# Usage:
#   ./scripts/bench.sh [--iters N] [--skip-build] [--json <out.json>]
#
# Runs completely isolated from ~/Applications/Perch.app, dev.perch.Perch UserDefaults,
# Keychain, and ~/Library/Application Support/Perch.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT_DIR/scripts/lib/env.sh"

ITERS=5
SKIP_BUILD=0
JSON_OUT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --iters) ITERS="$2"; shift 2 ;;
    --skip-build) SKIP_BUILD=1; shift ;;
    --json) JSON_OUT="$2"; shift 2 ;;
    *) echo "Unknown arg: $1" >&2; exit 2 ;;
  esac
done

cd "$ROOT_DIR"

now_ms() {
  python3 -c 'import time; print(int(time.monotonic_ns() // 1_000_000))'
}

time_cmd_iters() {
  # Usage: time_cmd_iters <iters> <iso_home> <cmd_args...>
  local iters="$1"
  local iso="$2"
  shift 2
  CFFIXED_USER_HOME="$iso" \
  HOME="$iso" \
  T3CODE_HOME="$BENCH_ROOT/common/t3" \
  PERCH_BARE=1 \
  python3 - "$iters" "$BENCH_BIN" "$@" <<'PY'
import subprocess, sys, time
iters = int(sys.argv[1])
cmd = sys.argv[2:]
# Warmup
subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
vals = []
for _ in range(iters):
    t0 = time.perf_counter_ns()
    subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    vals.append((time.perf_counter_ns() - t0) / 1e6)
vals.sort()
n = len(vals)
med = vals[n // 2] if n % 2 else (vals[n // 2 - 1] + vals[n // 2]) / 2
p95 = vals[min(n - 1, int((n - 1) * 0.95 + 0.5))]
print(f"{med:.2f} {p95:.2f} {vals[0]:.2f} {vals[-1]:.2f}")
PY
}

stats_py() {
  # stdin: newline-separated floats; prints "median p95 min max"
  python3 -c '
import sys
vals = sorted(float(x) for x in sys.stdin.read().split() if x.strip())
if not vals:
    print("0.00 0.00 0.00 0.00")
else:
    n = len(vals)
    med = vals[n // 2] if n % 2 else (vals[n // 2 - 1] + vals[n // 2]) / 2
    p95_idx = min(n - 1, int((n - 1) * 0.95 + 0.5))
    print(f"{med:.2f} {vals[p95_idx]:.2f} {vals[0]:.2f} {vals[-1]:.2f}")
'
}

echo "=== Perch Performance Benchmark Suite (iters=$ITERS) ==="
echo "Commit: $(git rev-parse --short HEAD) ($(git branch --show-current))"

# ---------------------------------------------------------------------------
# 1. Build Turnaround
# ---------------------------------------------------------------------------
INC_DEBUG_MS="skipped"
INC_RELEASE_MS="skipped"
BUILT_BIN=""
if [[ "$SKIP_BUILD" -eq 0 ]]; then
  echo "[1/9] Measuring build turnaround..."
  # Ensure initial build caches exist before timing incremental
  "$ROOT_DIR/scripts/fast_build.sh" --debug >/dev/null 2>&1
  BUILT_BIN="$("$ROOT_DIR/scripts/fast_build.sh" --release | tail -n 1)"

  touch Sources/Perch/Feel.swift
  t0=$(now_ms)
  "$ROOT_DIR/scripts/fast_build.sh" --debug >/dev/null 2>&1
  t1=$(now_ms)
  INC_DEBUG_MS=$((t1 - t0))

  touch Sources/Perch/Feel.swift
  t0=$(now_ms)
  BUILT_BIN="$("$ROOT_DIR/scripts/fast_build.sh" --release | tail -n 1)"
  t1=$(now_ms)
  INC_RELEASE_MS=$((t1 - t0))
else
  echo "[1/9] Building/reusing fast incremental release binary..."
  BUILT_BIN="$("$ROOT_DIR/scripts/fast_build.sh" --release | tail -n 1)"
fi

ensure_probe
wrap_bench_app "$BUILT_BIN"
setup_fixtures

ISO_DEMO="$BENCH_ROOT/demo_home"
mkdir -p "$ISO_DEMO"

# ---------------------------------------------------------------------------
# 2. Cold Launch -> First Painted Window
# ---------------------------------------------------------------------------
echo "[2/9] Measuring cold launch -> first painted window (warmup + $ITERS iters)..."
measure_launch() {
  local iso="$1"; shift
  # Warmup
  probe_iso "$iso" "--timeout 15" "$@" >/dev/null 2>&1 || true
  local out=""
  for _ in $(seq 1 "$ITERS"); do
    local line
    line="$(probe_iso "$iso" "--timeout 15" "$@")"
    local ms
    ms="$(echo "$line" | sed -n 's/.*first_window_ms=\([0-9.]*\).*/\1/p')"
    out+="$ms"$'\n'
  done
  echo "$out" | stats_py
}

read -r LAUNCH_DEMO_MED LAUNCH_DEMO_P95 _ _ <<<"$(measure_launch "$ISO_DEMO" --demo --plain)"
read -r LAUNCH_MANY_MED LAUNCH_MANY_P95 _ _ <<<"$(measure_launch "$ISO_DEMO" --demo --many --app --plain)"
read -r LAUNCH_STRESS_MED LAUNCH_STRESS_P95 _ _ <<<"$(measure_launch "$BENCH_ROOT/stress200" --app --plain)"

# ---------------------------------------------------------------------------
# 3. Quick Look Show / Hide Latency (--demo --landtest)
# ---------------------------------------------------------------------------
echo "[3/9] Measuring Quick Look show/hide latency (warmup + $ITERS iters)..."
QL_DIR="$BENCH_ROOT/ql_out"
mkdir -p "$QL_DIR"
run_iso "$ISO_DEMO" --demo --landtest "$QL_DIR" >/dev/null 2>&1 || true
QL_VALS=""
for _ in $(seq 1 "$ITERS"); do
  rm -f "$QL_DIR/log.txt"
  run_iso "$ISO_DEMO" --demo --landtest "$QL_DIR" >/dev/null 2>&1 || true
  if [[ -f "$QL_DIR/log.txt" ]]; then
    ms="$(grep -oE 'shown after [0-9.]+ ms' "$QL_DIR/log.txt" | awk '{print $3}' || true)"
    [[ -n "$ms" ]] && QL_VALS+="$ms"$'\n'
  fi
done
read -r QL_SHOW_MED QL_SHOW_P95 _ _ <<<"$(echo "$QL_VALS" | stats_py)"

# ---------------------------------------------------------------------------
# 4. PR Detail Open & Diff Scroll (Demo + 10k-line diff / 20-image stress)
# ---------------------------------------------------------------------------
echo "[4/9] Measuring PR Detail open & diff scroll (demo + 10k-line stress)..."
DET_DEMO_DIR="$BENCH_ROOT/detail_demo"
rm -rf "$DET_DEMO_DIR" && mkdir -p "$DET_DEMO_DIR"
run_iso "$ISO_DEMO" --demo --app --detailtest "$DET_DEMO_DIR" >/dev/null 2>&1 || true

read -r DEMO_DET_OPEN_MED DEMO_DET_FILES_MED DEMO_DET_COMMITS_MED DEMO_DET_BACK_MED DEMO_SCROLL_FILES_MED DEMO_SCROLL_FILES_WORST <<<"$(python3 - "$DET_DEMO_DIR/report.txt" <<'PY'
import re, sys
txt = open(sys.argv[1]).read() if len(sys.argv) > 1 else ""
opens = [float(x) for x in re.findall(r'open ([0-9.]+) ms', txt)]
files = [float(x) for x in re.findall(r'files tab ([0-9.]+) ms', txt)]
commits = [float(x) for x in re.findall(r'commits tab ([0-9.]+) /', txt)]
backs = [float(x) for x in re.findall(r'back ([0-9.]+) ms', txt)]
sm = re.search(r'scroll #\d+ Files:.*median ([0-9.]+) ms, worst ([0-9.]+) ms', txt)
def med(a):
    a = sorted(a)
    return a[len(a)//2] if a else 0.0
print(f"{med(opens):.2f} {med(files):.2f} {med(commits):.2f} {med(backs):.2f} {float(sm.group(1)) if sm else 0.0:.2f} {float(sm.group(2)) if sm else 0.0:.2f}")
PY
)"

DET_STRESS_DIR="$BENCH_ROOT/detail_stress"
rm -rf "$DET_STRESS_DIR" && mkdir -p "$DET_STRESS_DIR"
GH_COUNT_FILE="$BENCH_ROOT/gh_detail_count.txt"
rm -f "$GH_COUNT_FILE"
PERCH_GH_COUNT_FILE="$GH_COUNT_FILE" run_iso "$BENCH_ROOT/stress_detail" --app --detailtest "$DET_STRESS_DIR" >/dev/null 2>&1 || true
if [[ -f "$GH_COUNT_FILE" ]]; then GH_DETAIL_SPAWNS=$(wc -l < "$GH_COUNT_FILE" | tr -d ' '); else GH_DETAIL_SPAWNS=0; fi

read -r STRESS_READAHEAD_S STRESS_OPEN_MS STRESS_FILES_MS STRESS_BACK_MS STRESS_DIFF_SCROLL_MED STRESS_DIFF_SCROLL_WORST STRESS_DIFF_OVER16 <<<"$(python3 - "$DET_STRESS_DIR/report.txt" <<'PY'
import re, sys, os
txt = open(sys.argv[1]).read() if os.path.exists(sys.argv[1]) else ""
ra = re.search(r'read ahead: .* in ([0-9.]+)s', txt)
op = re.search(r'#1 open ([0-9.]+) ms, files tab ([0-9.]+) ms', txt)
bk = re.search(r'back ([0-9.]+) ms', txt)
sc = re.search(r'scroll #1 Files:.*median ([0-9.]+) ms, worst ([0-9.]+) ms, over 16 ms: (\d+)', txt)
print(
    f"{float(ra.group(1)) if ra else 0:.2f}",
    f"{float(op.group(1)) if op else 0:.2f}",
    f"{float(op.group(2)) if op else 0:.2f}",
    f"{float(bk.group(1)) if bk else 0:.2f}",
    f"{float(sc.group(1)) if sc else 0:.2f}",
    f"{float(sc.group(2)) if sc else 0:.2f}",
    f"{int(sc.group(3)) if sc else 0}",
)
PY
)"

# ---------------------------------------------------------------------------
# 5. Photo Viewer Open & Zoom Latency
# ---------------------------------------------------------------------------
echo "[5/9] Measuring Photo Viewer open & zoom latency..."
VIEW_PNG="$BENCH_ROOT/viewer.png"
rm -f "$VIEW_PNG" "$VIEW_PNG.txt"
run_iso "$BENCH_ROOT/stress_detail" --viewertest "$VIEW_PNG" >/dev/null 2>&1 || true
read -r VIEWER_FIRST_MS VIEWER_REOPEN_MS VIEWER_ZOOM60_MS <<<"$(python3 - "$VIEW_PNG.txt" <<'PY'
import re, sys, os
txt = open(sys.argv[1]).read() if os.path.exists(sys.argv[1]) else ""
m1 = re.search(r'first open ([0-9.]+) ms, after that ([0-9.]+) ms', txt)
m2 = re.search(r'60 steps drawn in ([0-9.]+) ms', txt)
print(f"{float(m1.group(1)) if m1 else 0:.2f} {float(m1.group(2)) if m1 else 0:.2f} {float(m2.group(1)) if m2 else 0:.2f}")
PY
)"

# ---------------------------------------------------------------------------
# 6. Large PR List Scrolling (--many & 200-PR stress fixture)
# ---------------------------------------------------------------------------
echo "[6/9] Measuring PR list scrolling (--many & 200-PR stress)..."
parse_speed() {
  python3 -c '
import re, sys
txt = sys.stdin.read()
m = re.search(r"middle ([0-9.]+) ms, slow one in twenty ([0-9.]+) ms, worst ([0-9.]+) ms", txt)
print(f"{float(m.group(1)) if m else 0:.2f} {float(m.group(2)) if m else 0:.2f} {float(m.group(3)) if m else 0:.2f}")
'
}

MANY_SCROLL_OUT="$(run_iso "$ISO_DEMO" --demo --many --app --review --speedtest 2>&1 || true)"
read -r SCROLL_MANY_MED SCROLL_MANY_P95 SCROLL_MANY_WORST <<<"$(echo "$MANY_SCROLL_OUT" | parse_speed)"

STRESS200_SCROLL_OUT="$(run_iso "$BENCH_ROOT/stress200" --app --speedtest 2>&1 || true)"
read -r SCROLL_200_MED SCROLL_200_P95 SCROLL_200_WORST <<<"$(echo "$STRESS200_SCROLL_OUT" | parse_speed)"

# ---------------------------------------------------------------------------
# 7. Markdown Parse & JSON Decode Throughput (--mdtest on 500 KB fixture)
# ---------------------------------------------------------------------------
echo "[7/9] Measuring Markdown parse + JSON decode throughput (500 KB fixture)..."
MD_FILE="$BENCH_ROOT/common/md_stress.json"
MD_BYTES=$(stat -f%z "$MD_FILE")
read -r MD_MS_MED MD_MS_P95 _ _ <<<"$(time_cmd_iters "$ITERS" "$ISO_DEMO" --mdtest "$MD_FILE" mdbench)"
MD_MBS="$(python3 -c "b=$MD_BYTES; ms=$MD_MS_MED; print(f'{(b/1e6)/(ms/1000):.2f}' if ms>0 else '0.00')")"

# ---------------------------------------------------------------------------
# 8. Local Scans & CLI Tools (--scan, --chats, --crews, --writer, --check)
# ---------------------------------------------------------------------------
echo "[8/9] Measuring local scans & CLI tools (warmup + $ITERS iters)..."
REPO1="$BENCH_ROOT/common/repos/repo-1"
read -r SCAN_MED SCAN_P95 _ _ <<<"$(time_cmd_iters "$ITERS" "$ISO_DEMO" --scan)"
read -r CHATS_MED CHATS_P95 _ _ <<<"$(time_cmd_iters "$ITERS" "$ISO_DEMO" --chats bench/stress 1:feat/bench-pr-1 2:feat/bench-pr-2 3:feat/bench-pr-3 4:feat/bench-pr-4 5:feat/bench-pr-5)"
read -r CREWS_MED CREWS_P95 _ _ <<<"$(time_cmd_iters "$ITERS" "$ISO_DEMO" --crews)"
read -r WRITER_MED WRITER_P95 _ _ <<<"$(time_cmd_iters "$ITERS" "$ISO_DEMO" --writer "$REPO1" feat/bench-pr-1)"
read -r CHECK_MED CHECK_P95 _ _ <<<"$(time_cmd_iters "$ITERS" "$ISO_DEMO" --check "$REPO1")"

# ---------------------------------------------------------------------------
# 9. Idle CPU % & Memory Footprint (Demo + 200-PR Stress)
# ---------------------------------------------------------------------------
echo "[9/9] Measuring idle CPU % & memory footprint..."
IDLE_DEMO_LINE="$(probe_iso "$ISO_DEMO" "--timeout 15 --settle 3 --idle 4" --demo --app --plain)"
IDLE_STRESS_LINE="$(probe_iso "$BENCH_ROOT/stress200" "--timeout 15 --settle 3 --idle 4" --app --plain)"

parse_kv() {
  echo "$1" | sed -n "s/.*$2=\([0-9.-]*\).*/\1/p"
}

IDLE_DEMO_CPU="$(parse_kv "$IDLE_DEMO_LINE" idle_cpu_pct)"
IDLE_DEMO_PHYS="$(parse_kv "$IDLE_DEMO_LINE" phys_mb)"
IDLE_DEMO_RSS="$(parse_kv "$IDLE_DEMO_LINE" rss_mb)"
IDLE_DEMO_PEAK="$(parse_kv "$IDLE_DEMO_LINE" peak_phys_mb)"

IDLE_STRESS_CPU="$(parse_kv "$IDLE_STRESS_LINE" idle_cpu_pct)"
IDLE_STRESS_PHYS="$(parse_kv "$IDLE_STRESS_LINE" phys_mb)"
IDLE_STRESS_RSS="$(parse_kv "$IDLE_STRESS_LINE" rss_mb)"
IDLE_STRESS_PEAK="$(parse_kv "$IDLE_STRESS_LINE" peak_phys_mb)"

echo ""
echo "================================================================================"
echo "                        PERCH BENCHMARK SUMMARY"
echo "================================================================================"
printf "%-42s %12s %12s\n" "Metric" "Median" "P95 / Worst"
echo "--------------------------------------------------------------------------------"
printf "%-42s %10s ms %10s ms\n" "Cold launch -> painted (--demo)" "$LAUNCH_DEMO_MED" "$LAUNCH_DEMO_P95"
printf "%-42s %10s ms %10s ms\n" "Cold launch -> painted (--demo --many)" "$LAUNCH_MANY_MED" "$LAUNCH_MANY_P95"
printf "%-42s %10s ms %10s ms\n" "Cold launch -> painted (200-PR stress)" "$LAUNCH_STRESS_MED" "$LAUNCH_STRESS_P95"
printf "%-42s %10s ms %10s ms\n" "Quick Look show (--landtest)" "$QL_SHOW_MED" "$QL_SHOW_P95"
printf "%-42s %10s ms %10s ms\n" "PR Detail open (demo: talk / files)" "$DEMO_DET_OPEN_MED" "$DEMO_DET_FILES_MED"
printf "%-42s %10s ms %10s ms\n" "PR Detail commits / back (demo)" "$DEMO_DET_COMMITS_MED" "$DEMO_DET_BACK_MED"
printf "%-42s %10s ms %10s ms\n" "PR Detail open (10k-diff stress: talk/files)" "$STRESS_OPEN_MS" "$STRESS_FILES_MS"
printf "%-42s %10s s  %10s gh\n" "10k-diff cache hydrate + parse (s / gh)" "$STRESS_READAHEAD_S" "$GH_DETAIL_SPAWNS"
printf "%-42s %10s ms %10s ms\n" "Photo Viewer open (first / reopen)" "$VIEWER_FIRST_MS" "$VIEWER_REOPEN_MS"
printf "%-42s %10s ms %12s\n" "Photo Viewer 60-step zoom" "$VIEWER_ZOOM60_MS" "-"
printf "%-42s %10s ms %10s ms\n" "Scroll PR list (--many med / p95)" "$SCROLL_MANY_MED" "$SCROLL_MANY_P95"
printf "%-42s %10s ms %10s ms\n" "Scroll PR list (200-PR med / p95)" "$SCROLL_200_MED" "$SCROLL_200_P95"
printf "%-42s %10s ms %10s ms\n" "Scroll 10k-line diff (med / worst)" "$STRESS_DIFF_SCROLL_MED" "$STRESS_DIFF_SCROLL_WORST"
printf "%-42s %10s    %12s\n" "Scroll 10k-line diff frames >16ms" "$STRESS_DIFF_OVER16" "-"
printf "%-42s %10s ms %10s MB/s\n" "Markdown 500KB + JSON (--mdtest)" "$MD_MS_MED" "$MD_MBS"
printf "%-42s %10s ms %10s ms\n" "CLI --scan (3 repos + 6 worktrees)" "$SCAN_MED" "$SCAN_P95"
printf "%-42s %10s ms %10s ms\n" "CLI --chats (300-thread SQLite)" "$CHATS_MED" "$CHATS_P95"
printf "%-42s %10s ms %10s ms\n" "CLI --crews (300-thread/100-agent SQLite)" "$CREWS_MED" "$CREWS_P95"
printf "%-42s %10s ms %10s ms\n" "CLI --writer (repo + branch)" "$WRITER_MED" "$WRITER_P95"
printf "%-42s %10s ms %10s ms\n" "CLI --check (repo with diff)" "$CHECK_MED" "$CHECK_P95"
printf "%-42s %10s %%  %10s MB\n" "Idle CPU % / Phys Footprint (--demo)" "$IDLE_DEMO_CPU" "$IDLE_DEMO_PHYS"
printf "%-42s %10s MB %10s MB\n" "RSS / Peak Phys (--demo)" "$IDLE_DEMO_RSS" "$IDLE_DEMO_PEAK"
printf "%-42s %10s %%  %10s MB\n" "Idle CPU % / Phys Footprint (200-PR)" "$IDLE_STRESS_CPU" "$IDLE_STRESS_PHYS"
printf "%-42s %10s MB %10s MB\n" "RSS / Peak Phys (200-PR)" "$IDLE_STRESS_RSS" "$IDLE_STRESS_PEAK"
printf "%-42s %10s ms %10s ms\n" "Incremental build (debug / release)" "$INC_DEBUG_MS" "$INC_RELEASE_MS"
echo "================================================================================"

if [[ -n "$JSON_OUT" ]]; then
  cat > "$JSON_OUT" <<JSON
{
  "commit": "$(git rev-parse --short HEAD)",
  "launch_demo_med_ms": $LAUNCH_DEMO_MED,
  "launch_demo_p95_ms": $LAUNCH_DEMO_P95,
  "launch_many_med_ms": $LAUNCH_MANY_MED,
  "launch_many_p95_ms": $LAUNCH_MANY_P95,
  "launch_stress200_med_ms": $LAUNCH_STRESS_MED,
  "launch_stress200_p95_ms": $LAUNCH_STRESS_P95,
  "quicklook_show_med_ms": $QL_SHOW_MED,
  "quicklook_show_p95_ms": $QL_SHOW_P95,
  "detail_demo_open_med_ms": $DEMO_DET_OPEN_MED,
  "detail_demo_files_med_ms": $DEMO_DET_FILES_MED,
  "detail_demo_commits_med_ms": $DEMO_DET_COMMITS_MED,
  "detail_demo_back_med_ms": $DEMO_DET_BACK_MED,
  "detail_stress10k_readahead_s": $STRESS_READAHEAD_S,
  "detail_stress10k_open_ms": $STRESS_OPEN_MS,
  "detail_stress10k_files_ms": $STRESS_FILES_MS,
  "detail_stress10k_back_ms": $STRESS_BACK_MS,
  "detail_stress10k_scroll_med_ms": $STRESS_DIFF_SCROLL_MED,
  "detail_stress10k_scroll_worst_ms": $STRESS_DIFF_SCROLL_WORST,
  "detail_stress10k_scroll_over16": $STRESS_DIFF_OVER16,
  "detail_stress10k_gh_spawns": $GH_DETAIL_SPAWNS,
  "viewer_first_ms": $VIEWER_FIRST_MS,
  "viewer_reopen_ms": $VIEWER_REOPEN_MS,
  "viewer_zoom60_ms": $VIEWER_ZOOM60_MS,
  "scroll_many_med_ms": $SCROLL_MANY_MED,
  "scroll_many_p95_ms": $SCROLL_MANY_P95,
  "scroll_many_worst_ms": $SCROLL_MANY_WORST,
  "scroll_200_med_ms": $SCROLL_200_MED,
  "scroll_200_p95_ms": $SCROLL_200_P95,
  "scroll_200_worst_ms": $SCROLL_200_WORST,
  "md_500kb_med_ms": $MD_MS_MED,
  "md_500kb_mbs": $MD_MBS,
  "scan_med_ms": $SCAN_MED,
  "scan_p95_ms": $SCAN_P95,
  "chats_med_ms": $CHATS_MED,
  "chats_p95_ms": $CHATS_P95,
  "crews_med_ms": $CREWS_MED,
  "crews_p95_ms": $CREWS_P95,
  "writer_med_ms": $WRITER_MED,
  "writer_p95_ms": $WRITER_P95,
  "check_med_ms": $CHECK_MED,
  "check_p95_ms": $CHECK_P95,
  "idle_demo_cpu_pct": $IDLE_DEMO_CPU,
  "idle_demo_phys_mb": $IDLE_DEMO_PHYS,
  "idle_demo_rss_mb": $IDLE_DEMO_RSS,
  "idle_demo_peak_phys_mb": $IDLE_DEMO_PEAK,
  "idle_stress200_cpu_pct": $IDLE_STRESS_CPU,
  "idle_stress200_phys_mb": $IDLE_STRESS_PHYS,
  "idle_stress200_rss_mb": $IDLE_STRESS_RSS,
  "idle_stress200_peak_phys_mb": $IDLE_STRESS_PEAK,
  "inc_debug_ms": "$INC_DEBUG_MS",
  "inc_release_ms": "$INC_RELEASE_MS"
}
JSON
fi
