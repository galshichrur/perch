#!/usr/bin/env bash
# Fast incremental native-arch Swift compiler driver for Perch.
# Compiles directly with `swiftc -incremental` (bypassing SwiftPM's single-threaded -wmo bottleneck).
# Usage:
#   ./scripts/fast_build.sh [--debug|--release] [--arch arm64|x86_64] [--clean] [--out <path>]
set -euo pipefail
# One build at a time. Several agents build this folder at once; two compilers writing the same incremental
# objects link a Perch made of two versions of the code, which crashes on launch with random bad memory.
if [[ -z "${PERCH_BUILD_LOCKED:-}" ]]; then
  mkdir -p "$(dirname "$0")/../.build"
  export PERCH_BUILD_LOCKED=1
  exec /usr/bin/lockf -k "$(dirname "$0")/../.build/perch-build.lock" "$0" "$@"
fi

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

MODE="release"
ARCH="$(uname -m)"
CLEAN=0
OUT_BIN=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug) MODE="debug"; shift ;;
    --release) MODE="release"; shift ;;
    --arch) ARCH="$2"; shift 2 ;;
    --clean) CLEAN=1; shift ;;
    --out) OUT_BIN="$2"; shift 2 ;;
    *) echo "Unknown arg: $1" >&2; exit 2 ;;
  esac
done

BUILD_DIR="$ROOT_DIR/.build/fast-${MODE}-${ARCH}"
OBJ_DIR="$BUILD_DIR/obj"
[[ "$CLEAN" -eq 1 ]] && rm -rf "$BUILD_DIR"
mkdir -p "$OBJ_DIR"

BIN="${OUT_BIN:-$BUILD_DIR/Perch}"
SDK="$(xcrun --show-sdk-path)"
JOBS="${PERCH_BUILD_JOBS:-4}"

OPT_FLAGS=("-O")
if [[ "$MODE" == "debug" ]]; then
  OPT_FLAGS=("-Onone" "-g")
fi

python3 - "$ROOT_DIR/Sources/Perch" "$BUILD_DIR" "$OBJ_DIR" "$BIN" "$SDK" "$ARCH" "$JOBS" "${OPT_FLAGS[@]}" <<'PY'
import glob, json, os, subprocess, sys

src_dir, build_dir, obj_dir, out_bin, sdk, arch, jobs = sys.argv[1:8]
opt_flags = sys.argv[8:]
sources = sorted(glob.glob(os.path.join(src_dir, "*.swift")))
ofm = {"": {"swift-dependencies": os.path.join(build_dir, "master.swiftdeps")}}
for s in sources:
    base = os.path.splitext(os.path.basename(s))[0]
    ofm[s] = {
        "object": os.path.join(obj_dir, f"{base}.o"),
        "swift-dependencies": os.path.join(obj_dir, f"{base}.swiftdeps"),
    }
ofm_path = os.path.join(build_dir, "output-file-map.json")
with open(ofm_path, "w") as f:
    json.dump(ofm, f)

cmd = [
    "swiftc",
    "-incremental",
    *opt_flags,
    "-j", jobs,
    "-target", f"{arch}-apple-macos14.0",
    "-sdk", sdk,
    "-module-name", "Perch",
    "-output-file-map", ofm_path,
    "-o", out_bin,
    "-lsqlite3",
] + sources

rc = subprocess.run(cmd).returncode
sys.exit(rc)
PY
echo "$BIN"
