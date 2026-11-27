#!/usr/bin/env bash
# Build SideStore with the iOS 16 lockdown heartbeat, without a Mac.
#
# Only the main executable is compiled (kxbuild, unsigned). It replaces the
# executable inside the official nightly ipa built from the same commit; every
# other file of that ipa is kept as is.
#
# Usage: ./build.sh [--clean] [--wait-actool] [-h]
#
# Environment variables (all optional):
#   BUILD_DIR            output and temporary files       (default: <repo>/build)
#   KXBUILD              kxbuild executable               (default: kxbuild in PATH)
#   OFFICIAL_IPA         use this local official ipa instead of downloading it
#   OFFICIAL_IPA_URL     where to download the official ipa
#   OFFICIAL_IPA_SHA256  expected sha256 of the official ipa ("skip" to only check the version)

set -euo pipefail

# The official nightly this branch is based on.
BASE_VERSION="0.7.0-20261027.1507+cd260851"
BASE_BUNDLE_ID="com.SideStore.SideStore"
DEFAULT_IPA_URL="https://github.com/SideStore/SideStore/releases/download/nightly/SideStore.ipa"
DEFAULT_IPA_SHA256="3423b6296158713d9497cd6c0816c3214e2369abf40d772e1249d7c2096316fc"
# Rust std symbols defined both in libem_proxy.a and libidevice_ffi.a
WEAK_SYMBOLS=(_rust_eh_personality __RNvNtCs6Pvmk8MDi9B_3std9panicking11EMPTY_PANIC)

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
BUILD_DIR=$(realpath -m "${BUILD_DIR:-$ROOT/build}")
KXBUILD=${KXBUILD:-kxbuild}
OFFICIAL_IPA_URL=${OFFICIAL_IPA_URL:-$DEFAULT_IPA_URL}
OFFICIAL_IPA_SHA256=${OFFICIAL_IPA_SHA256:-$DEFAULT_IPA_SHA256}

DERIVED_DATA="$BUILD_DIR/DerivedData"
DOWNLOADS="$BUILD_DIR/downloads"
LOGS="$BUILD_DIR/logs"
STAGE="$BUILD_DIR/stage"
OUT_IPA="$BUILD_DIR/SideStore-heartbeat.ipa"
APP_EXE_REL="Build/Products/Release-iphoneos/SideStore.app/SideStore"

CLEAN=0
WAIT_ACTOOL=0
for arg in "$@"; do
  case "$arg" in
    --clean) CLEAN=1 ;;
    --wait-actool) WAIT_ACTOOL=1 ;;
    -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $arg (see --help)" >&2; exit 2 ;;
  esac
done

step() { printf '\n==> %s\n' "$*"; }
die() { printf '\nerror: %s\n' "$*" >&2; exit 1; }

sha256() {
  if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

# ---------------------------------------------------------------- 1. tools
step "Checking tools"
missing=()
for t in git curl unzip zip python3 setsid; do command -v "$t" >/dev/null || missing+=("$t"); done
command -v sha256sum >/dev/null || command -v shasum >/dev/null || missing+=("sha256sum")
[ ${#missing[@]} -eq 0 ] || die "missing tools: ${missing[*]} (install them with your package manager)"

KXBUILD_PATH=$(command -v "$KXBUILD" || true)
[ -n "$KXBUILD_PATH" ] || die "kxbuild not found. Install it from https://kxbuild.net and make sure 'kxbuild' is in PATH, or set KXBUILD=/path/to/kxbuild."
echo "kxbuild: $KXBUILD_PATH ($("$KXBUILD_PATH" version 2>&1 | grep -o ' Version=[^ ]*' | head -1 | cut -c2- || true))"
"$KXBUILD_PATH" license status >/dev/null 2>&1 \
  || die "kxbuild has no active license ('kxbuild license status'); 'kxbuild build' needs one."

# llvm-objcopy: PATH first, then the toolchain that comes with kxbuild
OBJCOPY=$(command -v llvm-objcopy || true)
if [ -z "$OBJCOPY" ]; then
  kx_root=$(dirname "$(dirname "$(readlink -f "$KXBUILD_PATH")")")
  OBJCOPY=$(find "$kx_root" -maxdepth 6 -name llvm-objcopy -type f -perm -u+x 2>/dev/null | head -1 || true)
fi
[ -n "$OBJCOPY" ] || die "llvm-objcopy not found (it ships with kxbuild's toolchain; or install llvm)."
echo "llvm-objcopy: $OBJCOPY"

# kxbuild allows one build at a time per license
others=$(ps -eo pid=,comm=,args= | awk '$2=="kxbuild" && $4=="build" {print $1}' || true)
[ -z "$others" ] || die "another 'kxbuild build' is running (pid $(echo $others)). kxbuild runs one build at a time; wait for it to finish."

if [ "$CLEAN" = 1 ]; then
  step "Removing $DERIVED_DATA and $STAGE"
  rm -rf "$DERIVED_DATA" "$STAGE"
fi
mkdir -p "$DERIVED_DATA" "$DOWNLOADS" "$LOGS"

# ---------------------------------------------------------------- 2. official ipa
step "Getting the official ipa $BASE_VERSION"
if [ -n "${OFFICIAL_IPA:-}" ]; then
  [ -f "$OFFICIAL_IPA" ] || die "OFFICIAL_IPA=$OFFICIAL_IPA does not exist"
  official="$OFFICIAL_IPA"
else
  official="$DOWNLOADS/SideStore-$BASE_VERSION.ipa"
  if [ -f "$official" ] && [ "$OFFICIAL_IPA_SHA256" != skip ] && [ "$(sha256 "$official")" != "$OFFICIAL_IPA_SHA256" ]; then
    rm -f "$official"
  fi
  if [ ! -f "$official" ]; then
    echo "downloading $OFFICIAL_IPA_URL"
    curl -fL --progress-bar --retry 5 --retry-delay 3 --retry-all-errors -o "$official.part" "$OFFICIAL_IPA_URL" \
      || die "download failed: $OFFICIAL_IPA_URL"
    mv "$official.part" "$official"
  fi
fi
if [ "$OFFICIAL_IPA_SHA256" != skip ]; then
  got=$(sha256 "$official")
  [ "$got" = "$OFFICIAL_IPA_SHA256" ] || die "sha256 of $official is $got, expected $OFFICIAL_IPA_SHA256.
The 'nightly' release is overwritten by every new nightly, so the download may no longer be $BASE_VERSION.
Get the official SideStore.ipa of version $BASE_VERSION and run again with OFFICIAL_IPA=/path/to/SideStore.ipa
(add OFFICIAL_IPA_SHA256=skip if its hash differs but the version is right)."
fi
read -r ver bid < <(unzip -p "$official" Payload/SideStore.app/Info.plist | python3 -I -c '
import plistlib, sys
d = plistlib.loads(sys.stdin.buffer.read())
print(d.get("CFBundleShortVersionString"), d.get("CFBundleIdentifier"))')
[ "$ver" = "$BASE_VERSION" ] || die "official ipa is version $ver, expected $BASE_VERSION"
[ "$bid" = "$BASE_BUNDLE_ID" ] || die "official ipa has bundle ID $bid, expected $BASE_BUNDLE_ID"
echo "ok: $official ($ver, $bid)"

# ---------------------------------------------------------------- 3. sources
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

step "Resolving Swift packages"
resolve_log="$LOGS/resolve.log"
"$KXBUILD_PATH" project resolve AltStore.xcodeproj --derivedDataDir "$DERIVED_DATA" \
  --only-use-versions-from-resolved-file >"$resolve_log" 2>&1 \
  || { tail -20 "$resolve_log"; die "package resolution failed, see $resolve_log"; }
OUTDIR=$(python3 -I -c 'import json,sys; t=open(sys.argv[1]).read(); print(json.loads(t[t.rindex("\n{")+1:])["packages"])' "$resolve_log" 2>/dev/null || true)
OUTDIR=${OUTDIR%/SourcePackages}
[ -d "$OUTDIR/SourcePackages/artifacts" ] || die "cannot find the resolved packages in $resolve_log"
echo "build output: $OUTDIR"

# libem_proxy.a and libidevice_ffi.a both define two Rust std symbols; make
# em_proxy's copies weak so ld64.lld accepts them. Re-done whenever the
# artifact is extracted again (the stamp holds the hash of the patched file).
weaken_em_proxy() {
  local a stamp n=0
  while IFS= read -r a; do
    n=$((n+1)); stamp="$a.heartbeat-weak"
    if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$(sha256 "$a")" ]; then
      echo "up to date $a"; continue
    fi
    chmod u+w "$a" "$(dirname "$a")"
    local args=(); for s in "${WEAK_SYMBOLS[@]}"; do args+=(--weaken-symbol="$s"); done
    "$OBJCOPY" "${args[@]}" "$a"
    sha256 "$a" >"$stamp"
    echo "weakened   $a"
  done < <(find "$OUTDIR/SourcePackages/artifacts" -path '*ios-arm64/*' -name 'libem_proxy*.a')
  [ "$n" -gt 0 ] || die "libem_proxy.a not found under $OUTDIR/SourcePackages/artifacts"
}
weaken_em_proxy

# ---------------------------------------------------------------- 4. build
EXE="$OUTDIR/$APP_EXE_REL"
KX_PID=
cleanup() { [ -n "$KX_PID" ] && kill -0 "$KX_PID" 2>/dev/null && kill -TERM -- "-$KX_PID" 2>/dev/null || true; }
trap cleanup EXIT INT TERM

run_build() {
  local log="$1" rc=0 start last=0 now
  rm -f "$EXE"   # anything found there afterwards was linked by this run
  start=$(date +%s)
  setsid "$KXBUILD_PATH" build AltStore.xcodeproj -s SideStore -c Release \
    --derivedDataDir "$DERIVED_DATA" --only-use-versions-from-resolved-file --no-ipa -v \
    -D CODE_SIGNING_ALLOWED=NO -D LLVM_LTO=NO \
    -D LD_WARN_DUPLICATE_LIBRARIES=NO -D LD_WARN_UNUSED_DYLIBS=NO \
    >"$log" 2>&1 </dev/null &
  KX_PID=$!
  while kill -0 "$KX_PID" 2>/dev/null; do
    sleep 5
    now=$(date +%s)
    if [ $((now - last)) -ge 60 ]; then
      last=$now
      printf '  %4ss  %s\n' $((now - start)) "$(grep -E '^[A-Z][A-Za-z]+ ' "$log" | tail -1 | cut -c1-110)"
    fi
    if [ "$WAIT_ACTOOL" = 0 ] && [ -f "$EXE" ] \
       && ! ps -eo args= | grep -F "$EXE" | grep -qv grep; then
      # ld64.lld renames its output into place when done; nothing else in this
      # build writes the executable. The rest (asset catalogs on kxbuild's
      # server, storyboards...) comes from the official ipa, so stop here.
      echo "  main executable linked after $((now - start))s, stopping the rest of the build"
      kill -TERM -- "-$KX_PID" 2>/dev/null || true
      wait "$KX_PID" 2>/dev/null || true
      KX_PID=
      return 0
    fi
  done
  wait "$KX_PID" || rc=$?
  KX_PID=
  echo "  kxbuild exited with $rc after $(( $(date +%s) - start ))s"
  return $rc
}

step "Building the SideStore executable (unsigned)"
stamp=$(date +%Y%m%d-%H%M%S)
log="$LOGS/build-$stamp.log"
echo "log: $log"
rc=0; run_build "$log" || rc=$?
if [ ! -f "$EXE" ] && grep -q 'duplicate symbol: _rust_eh_personality' "$log"; then
  echo "libem_proxy.a was extracted again during the build; weakening and building once more"
  weaken_em_proxy
  log="$LOGS/build-$stamp-2.log"; echo "log: $log"
  rc=0; run_build "$log" || rc=$?
fi
if [ ! -f "$EXE" ]; then
  grep -E 'error:|ERROR' "$log" | tail -20 >&2 || true
  die "the main executable was not built (kxbuild exit $rc), see $log"
fi
if [ "$rc" != 0 ]; then
  echo "note: kxbuild exited with $rc after linking the executable; errors:"
  grep -E 'error:' "$log" | tail -5 || true
fi
grep -aq 'lockdown heartbeat established' "$EXE" || die "$EXE does not contain the heartbeat code; are the patches applied?"

# ---------------------------------------------------------------- 5. package
step "Packaging $OUT_IPA"
rm -rf "$STAGE"; mkdir -p "$STAGE/Payload/SideStore.app"
cp "$EXE" "$STAGE/Payload/SideStore.app/SideStore"
chmod 755 "$STAGE/Payload/SideStore.app/SideStore"
touch -d "@$(git -C "$ROOT" log -1 --format=%ct)" "$STAGE/Payload/SideStore.app/SideStore"
cp "$official" "$OUT_IPA.part"
(cd "$STAGE" && zip -q -X "$OUT_IPA.part" Payload/SideStore.app/SideStore)
mv "$OUT_IPA.part" "$OUT_IPA"

# ---------------------------------------------------------------- 6. verify
step "Comparing with the official ipa"
python3 -I - "$official" "$OUT_IPA" <<'PY'
import plistlib, sys, zipfile
a, b = (zipfile.ZipFile(p) for p in sys.argv[1:3])
na, nb = set(a.namelist()), set(b.namelist())
diff = sorted(n for n in na & nb if a.read(n) != b.read(n))
bid = lambda z: plistlib.loads(z.read("Payload/SideStore.app/Info.plist"))["CFBundleIdentifier"]
print(f"entries: official {len(na)}, built {len(nb)}")
print("only in official:", sorted(na - nb) or "none")
print("only in built:   ", sorted(nb - na) or "none")
print("different:       ", diff or "none")
print("bundle ID:        official", bid(a), "/ built", bid(b))
ok = na == nb and diff == ["Payload/SideStore.app/SideStore"] and bid(a) == bid(b)
sys.exit(0 if ok else 1)
PY
echo
echo "done: $OUT_IPA"
echo "sha256: $(sha256 "$OUT_IPA")"
echo "Install it with iloader (import IPA). It is unsigned; iloader signs it."
