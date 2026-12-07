#!/usr/bin/env bash
# Build SideStore with any Bundle ID renewable, the iOS 16 lockdown heartbeat
# and the fixes for running without an App Group, without a Mac.
#
# The whole app is compiled with kxbuild: Bundle ID com.kxbuild.la2, empty
# entitlements (no App Group), SideBackup unsigned. Unsigned by default; sign
# the ipa afterwards (kxsign), or pass --sign to let kxbuild sign it with a
# profile for the Bundle ID from its keychain/.
#
# Usage: ./build.sh [--clean] [--sign] [-h]
#
# Environment variables (all optional):
#   BUILD_DIR   output and temporary files   (default: <repo>/build)
#   KXBUILD     kxbuild executable           (default: kxbuild in PATH)
#   CONFIG      Release or Debug             (default: Release)
#   LOG         kxbuild's log file           (default: <BUILD_DIR>/logs/build-<time>.log)

set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
BUILD_DIR=$(realpath -m "${BUILD_DIR:-$ROOT/build}")
KXBUILD=${KXBUILD:-kxbuild}
CONFIG=${CONFIG:-Release}

DERIVED_DATA="$BUILD_DIR/DerivedData"
LOGS="$BUILD_DIR/logs"
STAGE="$BUILD_DIR/stage"
OUT_IPA="$BUILD_DIR/SideStore-bundleid-$CONFIG.ipa"

CLEAN=0
SIGN=0
for arg in "$@"; do
  case "$arg" in
    --clean) CLEAN=1 ;;
    --sign) SIGN=1 ;;
    -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $arg (see --help)" >&2; exit 2 ;;
  esac
done

step() { printf '\n==> %s\n' "$*"; }
die() { printf '\nerror: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- 1. tools
step "Checking tools"
missing=()
for t in git zip python3; do command -v "$t" >/dev/null || missing+=("$t"); done
[ ${#missing[@]} -eq 0 ] || die "missing tools: ${missing[*]} (install them with your package manager)"

KXBUILD_PATH=$(command -v "$KXBUILD" || true)
[ -n "$KXBUILD_PATH" ] || die "kxbuild not found. Install it from https://kxbuild.net and make sure 'kxbuild' is in PATH, or set KXBUILD=/path/to/kxbuild."
echo "kxbuild: $KXBUILD_PATH ($("$KXBUILD_PATH" version 2>&1 | grep -o ' Version=[^ ]*' | head -1 | cut -c2- || true))"
"$KXBUILD_PATH" license status >/dev/null 2>&1 \
  || die "kxbuild has no active license ('kxbuild license status'); 'kxbuild build' needs one."

if [ "$CLEAN" = 1 ]; then
  step "Removing $DERIVED_DATA and $STAGE"
  rm -rf "$DERIVED_DATA" "$STAGE"
fi
mkdir -p "$DERIVED_DATA" "$LOGS"

# ---------------------------------------------------------------- 2. sources
step "Preparing submodules and patches"
cd "$ROOT"
git submodule update --init --recursive
for dir in "$ROOT"/patches/*/; do
  name=$(basename "$dir")
  sub="$ROOT/Dependencies/$name"
  [ -d "$sub" ] || die "patches/$name has no matching Dependencies/$name"
  for p in "$dir"*.patch; do
    if git -C "$sub" apply --check "$p" 2>/dev/null; then
      git -C "$sub" apply "$p"; echo "applied    $name/$(basename "$p")"
    elif git -C "$sub" apply --reverse --check "$p" 2>/dev/null; then
      echo "up to date $name/$(basename "$p")"
    else
      die "patches/$name/$(basename "$p") does not apply to Dependencies/$name.
Check 'git -C Dependencies/$name status'; 'git -C Dependencies/$name checkout -- .' discards local changes."
    fi
  done
done

# ---------------------------------------------------------------- 3. build
SIGNING=(-D CODE_SIGNING_ALLOWED=NO)
[ "$SIGN" = 1 ] && SIGNING=()
log=$(realpath -m "${LOG:-$LOGS/build-$(date +%Y%m%d-%H%M%S).log}")
step "Building SideStore ($CONFIG, $([ "$SIGN" = 1 ] && echo signed || echo unsigned))"
echo "log: $log"
rc=0
"$KXBUILD_PATH" build AltStore.xcodeproj -s SideStore -c "$CONFIG" \
  --derivedDataDir "$DERIVED_DATA" --no-ipa -v "${SIGNING[@]}" >"$log" 2>&1 || rc=$?
if [ "$rc" != 0 ]; then
  grep -E 'error:|ERROR' "$log" | sort -u | tail -20 >&2 || true
  if grep -q 'duplicate symbol: ' "$log"; then
    die "the linker of this kxbuild is too old for this build (duplicate symbols), see $log
Run 'kxbuild doctor' to update kxbuild's components (ld64.lld 24.0.2026120511 or later), then run again."
  fi
  die "kxbuild failed with $rc, see $log"
fi
APP=$(ls -d "$DERIVED_DATA"/AltStore-*/Build/Products/"$CONFIG"-iphoneos/SideStore.app 2>/dev/null | head -1)
[ -n "$APP" ] || die "SideStore.app not found under $DERIVED_DATA"
grep -aq 'lockdown heartbeat established' "$APP/SideStore" || die "$APP/SideStore does not contain the heartbeat code; are the patches applied?"

# ---------------------------------------------------------------- 4. package
step "Packaging $OUT_IPA"
rm -rf "$STAGE"; mkdir -p "$STAGE/Payload"
cp -R "$APP" "$STAGE/Payload/"
rm -f "$OUT_IPA"; (cd "$STAGE" && zip -qry -X "$OUT_IPA" Payload)
python3 -I - "$OUT_IPA" <<'PY'
import plistlib, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
info = plistlib.loads(z.read("Payload/SideStore.app/Info.plist"))
print("bundle ID:", info["CFBundleIdentifier"], " version:", info.get("CFBundleShortVersionString"))
PY
echo
echo "done: $OUT_IPA"
