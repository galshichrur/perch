#!/usr/bin/env bash
# Shared isolated environment helpers for Perch benchmarks & verification.
# NEVER touches ~/Applications/Perch.app, ~/Library/Application Support/Perch,
# or dev.perch.Perch UserDefaults.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BENCH_ROOT="/tmp/perch-bench-env"
BENCH_BUNDLE="$BENCH_ROOT/PerchBench.app"
BENCH_BIN="$BENCH_BUNDLE/Contents/MacOS/PerchBench"
BENCH_BUNDLE_ID="dev.perch.PerchBench"
PROBE_BIN="$BENCH_ROOT/launch_probe"

ensure_probe() {
  mkdir -p "$BENCH_ROOT"
  local src="$ROOT_DIR/scripts/lib/launch_probe.swift"
  if [[ ! -x "$PROBE_BIN" || "$src" -nt "$PROBE_BIN" ]]; then
    swiftc -O -framework CoreGraphics -framework Foundation "$src" -o "$PROBE_BIN"
  fi
}

wrap_bench_app() {
  local src_bin="${1:-$ROOT_DIR/.build/release/Perch}"
  [[ -x "$src_bin" ]] || { echo "ERROR: binary not found at $src_bin" >&2; exit 1; }
  rm -rf "$BENCH_BUNDLE"
  mkdir -p "$BENCH_BUNDLE/Contents/MacOS" "$BENCH_BUNDLE/Contents/Resources"
  cp "$src_bin" "$BENCH_BIN"
  chmod +x "$BENCH_BIN"
  cat > "$BENCH_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>PerchBench</string>
  <key>CFBundleDisplayName</key><string>PerchBench</string>
  <key>CFBundleIdentifier</key><string>$BENCH_BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>PerchBench</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.2.3</string>
  <key>CFBundleVersion</key><string>2.2.3</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
  codesign --force -s - "$BENCH_BUNDLE" >/dev/null 2>&1 || true
}

configure_bench_defaults() {
  local repos_json="$1"
  defaults delete "$BENCH_BUNDLE_ID" >/dev/null 2>&1 || true
  defaults write "$BENCH_BUNDLE_ID" repo -string "bench/stress"
  defaults write "$BENCH_BUNDLE_ID" repos -array "bench/stress"
  defaults write "$BENCH_BUNDLE_ID" repoIndex -dict "bench/stress" -int 0
  defaults write "$BENCH_BUNDLE_ID" author -string "benchuser"
  defaults write "$BENCH_BUNDLE_ID" side -string "mine"
  defaults write "$BENCH_BUNDLE_ID" noticesOff -bool true
  # Populate projects JSON for --scan
  python3 - "$BENCH_BUNDLE_ID" "$repos_json" <<'PY'
import json, subprocess, sys
bid, repos_json = sys.argv[1], sys.argv[2]
repos = json.loads(repos_json)["repos"]
projects = [{"id": f"p{i}", "name": f"repo-{i}", "folder": r, "command": "echo ok"} for i, r in enumerate(repos, 1)]
raw = json.dumps(projects).encode("utf-8").hex()
subprocess.run(["defaults", "write", bid, "projects", "-data", raw], check=True)
PY
}

setup_fixtures() {
  mkdir -p "$BENCH_ROOT/common" "$BENCH_ROOT/stress200" "$BENCH_ROOT/stress_detail"
  local common_info
  common_info="$(python3 "$ROOT_DIR/scripts/lib/gen_fixtures.py" "$BENCH_ROOT/common" common)"
  python3 "$ROOT_DIR/scripts/lib/gen_fixtures.py" "$BENCH_ROOT/stress200" stress200
  python3 "$ROOT_DIR/scripts/lib/gen_fixtures.py" "$BENCH_ROOT/stress_detail" stress_detail
  configure_bench_defaults "$common_info"
}

# Run PerchBench in isolated home + T3CODE_HOME
run_iso() {
  local iso_home="$1"
  shift
  CFFIXED_USER_HOME="$iso_home" \
  HOME="$iso_home" \
  T3CODE_HOME="$BENCH_ROOT/common/t3" \
  PERCH_BARE=1 \
  "$BENCH_BIN" "$@"
}

# Run launch_probe on PerchBench in isolated home
probe_iso() {
  local iso_home="$1"
  local probe_args="$2"
  shift 2
  # shellcheck disable=SC2086
  CFFIXED_USER_HOME="$iso_home" \
  HOME="$iso_home" \
  T3CODE_HOME="$BENCH_ROOT/common/t3" \
  PERCH_BARE=1 \
  "$PROBE_BIN" $probe_args -- "$BENCH_BIN" "$@"
}
