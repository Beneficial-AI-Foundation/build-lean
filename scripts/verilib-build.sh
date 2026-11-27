#!/usr/bin/env bash
# Verilib shared build script (ENG-1017).
#
# Builds one lean_exe target of a Lean project the same way on every machine, so that
# the user's CI and Verilib's build-runner produce byte-identical executables.
#
#   verilib-build.sh <source-dir> <target> <out-dir>
#
# Writes <out-dir>/<target> (the executable) and <out-dir>/<target>.json (metadata).
set -euo pipefail

SCRIPT_VERSION="0.2.0"
BUILD_DIR="/tmp/verilib-build"

die() { echo "verilib-build: $*" >&2; exit 1; }

[ $# -eq 3 ] || die "usage: verilib-build.sh <source-dir> <target> <out-dir>"
SRC="$(cd "$1" && pwd)"
TARGET="$2"
mkdir -p "$3"
OUT="$(cd "$3" && pwd)"   # absolute: the build below runs in $BUILD_DIR

[[ "$TARGET" =~ ^[A-Za-z0-9_.-]{1,100}$ ]] || die "invalid target name: $TARGET"
[ -f "$SRC/lean-toolchain" ] || die "lean-toolchain is missing"
[ -f "$SRC/lake-manifest.json" ] || die "lake-manifest.json is missing; commit it (never run lake update here)"

COMMIT="$(git -C "$SRC" rev-parse HEAD)"
SOURCE_DATE_EPOCH="$(git -C "$SRC" log -1 --format=%ct)"
export SOURCE_DATE_EPOCH

# Optional .verilib/build.toml: system_packages and env only are used here.
CONFIG="$SRC/.verilib/build.toml"
if [ -f "$CONFIG" ]; then
  python3 - "$CONFIG" > /tmp/verilib-config.env <<'PY'
import sys, tomllib, shlex, re
cfg = tomllib.load(open(sys.argv[1], "rb"))
allowed = {"repo_id", "targets", "system_packages", "env"}
unknown = set(cfg) - allowed
if unknown:
    sys.exit(f"unknown keys in .verilib/build.toml: {sorted(unknown)}")
pkgs = cfg.get("system_packages", [])
for p in pkgs:
    if not re.fullmatch(r"[a-z0-9][a-z0-9+.-]*", p):
        sys.exit(f"invalid package name: {p}")
print("VERILIB_PKGS=" + shlex.quote(" ".join(pkgs)))
for k, v in cfg.get("env", {}).items():
    if not re.fullmatch(r"[A-Z_][A-Z0-9_]*", k):
        sys.exit(f"invalid env name: {k}")
    print(f"export {k}={shlex.quote(str(v))}")
PY
  # shellcheck disable=SC1091
  source /tmp/verilib-config.env
  if [ -n "${VERILIB_PKGS:-}" ]; then
    sudo apt-get update -qq
    # shellcheck disable=SC2086
    sudo apt-get install -y -qq $VERILIB_PKGS
  fi
fi

# Toolchain exactly as lean-toolchain pins it.
if ! command -v elan >/dev/null 2>&1; then
  curl -sSfL https://raw.githubusercontent.com/leanprover/elan/master/elan-init.sh \
    | sh -s -- -y --default-toolchain none
  export PATH="$HOME/.elan/bin:$PATH"
fi

# Build at a fixed path so paths embedded in the executable match across machines.
# The build dir is a tmpfs when possible: its readdir order follows creation order,
# while ext4 orders entries by a per-filesystem hash seed. Lakefiles that link the
# files of a readDir in listing order (e.g. UnicodeBasic's C library) otherwise link
# in a machine-dependent order and produce different binaries.
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
BUILD_FS=disk
if sudo -n true 2>/dev/null; then
  sudo mount -t tmpfs -o "size=12g,uid=$(id -u),gid=$(id -g),mode=0755" tmpfs "$BUILD_DIR"
  BUILD_FS=tmpfs
fi
tar -C "$SRC" --sort=name --exclude=./.lake -cf - . | tar -C "$BUILD_DIR" -xf -
cd "$BUILD_DIR"

TOOLCHAIN="$(tr -d '[:space:]' < lean-toolchain)"
MANIFEST_SHA256="$(sha256sum lake-manifest.json | cut -d' ' -f1)"
LEAN_VERSION="$(lean --version)"

MATHLIB_CACHE=false
if grep -q '"name": *"mathlib"' lake-manifest.json; then
  lake exe cache get
  MATHLIB_CACHE=true
fi

lake build "$TARGET"

EXE=".lake/build/bin/$TARGET"
[ -f "$EXE" ] || die "executable not found at $EXE (does the lean_exe set exeName?)"

mkdir -p "$OUT"
cp "$EXE" "$OUT/$TARGET"
SHA256="$(sha256sum "$EXE" | cut -d' ' -f1)"
SIZE="$(stat -c %s "$EXE")"

python3 - "$OUT/$TARGET.json" <<PY
import json, sys
json.dump({
  "target": "$TARGET",
  "commit": "$COMMIT",
  "platform": "linux-x86_64",
  "sha256": "$SHA256",
  "size": int("$SIZE"),
  "toolchain": "$TOOLCHAIN",
  "lean_version": """$LEAN_VERSION""",
  "manifest_sha256": "$MANIFEST_SHA256",
  "runner_image_version": "${ImageVersion:-unknown}",
  "runner_os": "${ImageOS:-unknown}",
  "script_version": "$SCRIPT_VERSION",
  "mathlib_cache": $([ "$MATHLIB_CACHE" = true ] && echo True || echo False),
  "build_fs": "$BUILD_FS",
  "source_date_epoch": int("$SOURCE_DATE_EPOCH"),
}, open(sys.argv[1], "w"), indent=2)
PY

echo "verilib-build: $TARGET sha256=$SHA256 size=$SIZE"
