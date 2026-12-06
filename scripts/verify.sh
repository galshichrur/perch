#!/usr/bin/env bash
# Automated functional + visual regression verification suite for Perch.
# Completely isolated from ~/Applications/Perch.app, dev.perch.Perch UserDefaults,
# Keychain, and ~/Library/Application Support/Perch.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT_DIR/scripts/lib/env.sh"

cd "$ROOT_DIR"

echo "=== Perch Verification Suite ==="

# Record mtimes of live user files BEFORE running anything to assert zero mutation
LIVE_PLIST="$HOME/Library/Preferences/dev.perch.Perch.plist"
LIVE_SUPPORT="$HOME/Library/Application Support/Perch"
PLIST_MTIME_BEFORE="$(stat -f%m "$LIVE_PLIST" 2>/dev/null || echo 0)"
SUPPORT_MTIME_BEFORE="$(stat -f%m "$LIVE_SUPPORT" 2>/dev/null || echo 0)"

echo "[1/5] Building release binary..."
BUILT_BIN="$("$ROOT_DIR/scripts/fast_build.sh" --release | tail -n 1)"
wrap_bench_app "$BUILT_BIN"
setup_fixtures

ISO_VERIFY="$BENCH_ROOT/verify_home"
SHOT_DIR="$BENCH_ROOT/verify_shots"
rm -rf "$ISO_VERIFY" "$SHOT_DIR"
mkdir -p "$ISO_VERIFY" "$SHOT_DIR"

echo "[2/5] Running CLI functional checks..."
# --scan
SCAN_OUT="$(run_iso "$ISO_VERIFY" --scan 2>&1)"
grep -qE '[0-9]+ ms' <<<"$SCAN_OUT" || { echo "FAIL: --scan missing timing: $SCAN_OUT" >&2; exit 1; }

# --chats
CHATS_OUT="$(run_iso "$ISO_VERIFY" --chats bench/stress 1:feat/bench-pr-1 2:feat/bench-pr-2 2>&1)"
grep -q '#1:' <<<"$CHATS_OUT" || { echo "FAIL: --chats missing #1: $CHATS_OUT" >&2; exit 1; }

# --crews
CREWS_OUT="$(run_iso "$ISO_VERIFY" --crews 2>&1)"
grep -q 'chats 30' <<<"$CREWS_OUT" || { echo "FAIL: --crews unexpected output: $CREWS_OUT" >&2; exit 1; }

# --mdtest
MD_OUT_FILE="$BENCH_ROOT/verify_md.out"
run_iso "$ISO_VERIFY" --mdtest "$BENCH_ROOT/common/md_stress.json" mdbench > "$MD_OUT_FILE" 2>&1
grep -q 'H2: Performance Analysis' "$MD_OUT_FILE" || { echo "FAIL: --mdtest missing heading" >&2; exit 1; }
grep -q 'TABLE 4x2' "$MD_OUT_FILE" || { echo "FAIL: --mdtest missing table" >&2; exit 1; }
grep -q 'CODE ' "$MD_OUT_FILE" || { echo "FAIL: --mdtest missing code block" >&2; exit 1; }

# --check
CHECK_OUT="$(run_iso "$ISO_VERIFY" --check "$BENCH_ROOT/common/repos/repo-1" 2>&1)"
[[ -n "$CHECK_OUT" ]] || { echo "FAIL: --check produced empty output" >&2; exit 1; }

# --writer
WRITER_OUT="$(run_iso "$ISO_VERIFY" --writer "$BENCH_ROOT/common/repos/repo-1" feat/bench-pr-1 2>&1)"
grep -q 'folders on feat/bench-pr-1' <<<"$WRITER_OUT" || { echo "FAIL: --writer unexpected output: $WRITER_OUT" >&2; exit 1; }

echo "[3/5] Capturing visual snapshots (Main Window, Review, Quick Look, PR Detail, Diff, Photo Viewer)..."
run_iso "$ISO_VERIFY" --demo --plain --app --size 1280 860 --snapshot "$SHOT_DIR/main_mine.png"
run_iso "$ISO_VERIFY" --demo --plain --app --review --size 1280 860 --snapshot "$SHOT_DIR/main_review.png"
run_iso "$ISO_VERIFY" --demo --plain --size 680 820 --snapshot "$SHOT_DIR/quicklook.png"
run_iso "$ISO_VERIFY" --demo --plain --app --size 1280 860 --open 412 --tab Conversation --snapshot "$SHOT_DIR/detail_talk.png"
run_iso "$ISO_VERIFY" --demo --plain --app --size 1280 860 --open 412 --tab Files --snapshot "$SHOT_DIR/detail_files.png"
run_iso "$ISO_VERIFY" --demo --plain --app --size 1280 860 --open 412 --tab Files --split --snapshot "$SHOT_DIR/detail_files_split.png"
run_iso "$BENCH_ROOT/stress_detail" --viewertest "$SHOT_DIR/photo_viewer.png" >/dev/null 2>&1

echo "[4/5] Validating rendered frames (PNG header, dimensions, non-blank visual content)..."
python3 - "$SHOT_DIR" <<'PY'
import os, struct, sys, zlib

shot_dir = sys.argv[1]
expected = [
    ("main_mine.png", 800, 500),
    ("main_review.png", 800, 500),
    ("quicklook.png", 400, 400),
    ("detail_talk.png", 800, 500),
    ("detail_files.png", 800, 500),
    ("detail_files_split.png", 800, 500),
    ("photo_viewer.png", 400, 300),
]

for name, min_w, min_h in expected:
    path = os.path.join(shot_dir, name)
    if not os.path.exists(path):
        print(f"FAIL: missing snapshot {name}", file=sys.stderr)
        sys.exit(1)
    data = open(path, "rb").read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        print(f"FAIL: invalid PNG header in {name}", file=sys.stderr)
        sys.exit(1)
    w, h = struct.unpack(">II", data[16:24])
    if w < min_w or h < min_h:
        print(f"FAIL: {name} too small ({w}x{h} < {min_w}x{min_h})", file=sys.stderr)
        sys.exit(1)
    if len(data) < 4096:
        print(f"FAIL: {name} suspiciously small ({len(data)} bytes — likely blank)", file=sys.stderr)
        sys.exit(1)
    print(f"  OK {name}: {w}x{h} ({len(data)//1024} KB)")
PY

echo "[5/5] Verifying live user environment remained untouched..."
PLIST_MTIME_AFTER="$(stat -f%m "$LIVE_PLIST" 2>/dev/null || echo 0)"
SUPPORT_MTIME_AFTER="$(stat -f%m "$LIVE_SUPPORT" 2>/dev/null || echo 0)"
if [[ "$PLIST_MTIME_BEFORE" != "$PLIST_MTIME_AFTER" ]]; then
  echo "FAIL: live dev.perch.Perch.plist was modified!" >&2
  exit 1
fi
if [[ "$SUPPORT_MTIME_BEFORE" != "$SUPPORT_MTIME_AFTER" ]]; then
  echo "FAIL: live ~/Library/Application Support/Perch was modified!" >&2
  exit 1
fi

echo "=== VERIFY PASS ==="
