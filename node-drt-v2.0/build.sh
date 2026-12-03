#!/bin/bash
# =============================================================================
#  NODE_DRT — build, check and (optionally) install on macOS
#
#    ./build.sh            build the bundle + check the Metal kernel
#    ./build.sh install    ... then copy it to /Library/OFX/Plugins (asks for
#                          your password) — restart Resolve afterwards
#    ./build.sh clean      remove build/
#    TRIAL=1 ./build.sh    build the 30-day trial instead of the full plugin
#
#  Needs the Xcode Command Line Tools:  xcode-select --install
#  Python 3 is optional: the generated kernels are checked in, and are only
#  regenerated from dctl/NODE_DRT.dctl if python3 is present.
#  Full log: build/build.log
# =============================================================================
set -uo pipefail
cd "$(dirname "$0")"

if [ "${1:-}" = "clean" ]; then rm -rf build; echo "clean."; exit 0; fi

if ! xcode-select -p >/dev/null 2>&1; then
  echo "Xcode Command Line Tools missing. Run:  xcode-select --install"; exit 1
fi

mkdir -p build
LOG=build/build.log
TAG="$(date +%Y.%m.%d.%H%M)"
TRIAL="${TRIAL:-0}"
# The trial flag rides on the compiler command, so the Makefile stays as is.
TCXX="clang++"; [ "$TRIAL" = 1 ] && TCXX="clang++ -DNODEDRT_TRIAL=1"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
{
  echo "== NODE_DRT build $TAG on $(sw_vers -productVersion) $(uname -m)"
  clang++ --version | head -1
} > "$LOG"

step() { printf "\033[1m%s\033[0m\n" "$1"; echo "== $1" >> "$LOG"; }

if command -v python3 >/dev/null 2>&1; then
  step "1/4  Generating the kernels from dctl/NODE_DRT.dctl"
  python3 tools/dctl2ofx.py drt >> "$LOG" 2>&1 || { echo "generator failed:"; tail -5 "$LOG"; exit 1; }
else
  step "1/4  python3 not found — using the generated code shipped in gen/"
fi

# Objects built for another architecture (or with other flags) must never be
# reused: the linker would silently drop them and report every symbol missing.
stamp_objects() {
  local want="$1" stamp="build/obj/.buildflags"
  if [ ! -f "$stamp" ] || [ "$(cat "$stamp" 2>/dev/null)" != "$want" ]; then
    rm -rf build/obj
  fi
  mkdir -p build/obj
  printf '%s' "$want" > "$stamp"
}

step "2/4  Compiling (universal arm64 + x86_64, $JOBS jobs)"
stamp_objects "trial=$TRIAL arm64+x86_64 $(clang++ --version | head -1)"
if ! make -j"$JOBS" CXX="$TCXX" BUILD_TAG="$TAG" >> "$LOG" 2>&1; then
  # A Mac without the second architecture's SDK slice cannot build universal.
  # That is not a code problem: rebuild for this Mac only.
  echo "  universal build failed — retrying for this Mac only ($(uname -m))"
  echo "== retry: native arch only" >> "$LOG"
  rm -rf build/NodeDRT.ofx.bundle
  stamp_objects "trial=$TRIAL $(uname -m) $(clang++ --version | head -1)"
  if ! make -j"$JOBS" CXX="$TCXX" BUILD_TAG="$TAG" ARCHS="-arch $(uname -m)" >> "$LOG" 2>&1; then
    echo "BUILD FAILED — errors:"; grep -E "error" "$LOG" | head -30
    echo; echo "Full log: $LOG"; exit 1
  fi
  echo "  built for $(uname -m) only (this Mac)"
fi

step "3/4  Checking the Metal kernel on this GPU"
if [ ! -x build/metal_check ] || [ tools/metal_check.mm -nt build/metal_check ]; then
  clang++ -std=c++17 -O1 -fobjc-arc -mmacosx-version-min=11.0 tools/metal_check.mm \
          -o build/metal_check -framework Metal -framework Foundation >> "$LOG" 2>&1
fi
if ! build/metal_check gen/drt.metal gen/texture.metal gen/density.metal gen/lut.metal 2>&1 | tee -a "$LOG"; then
  echo "METAL CHECK FAILED — see $LOG"; exit 1
fi

# Node DRT v2/v3 render their looks with the parametric engine (the 1.3 film print
# tables are not shipped): drop any copy left by an earlier build.
rm -rf build/NodeDRT.ofx.bundle/Contents/Resources/Film

# NODE DRT v3: its own plugin, installed NEXT TO Node DRT 1.x and v2 (never over
# them). Own bundle, binary and identifiers, so Resolve lists all of them and
# grades made with v2 keep opening with v2.
V3=build/NodeDRT3.ofx.bundle
rm -rf "$V3"
cp -R build/NodeDRT.ofx.bundle "$V3"
rm -rf "$V3/Contents/_CodeSignature"
mv "$V3/Contents/MacOS/NodeDRT.ofx" "$V3/Contents/MacOS/NodeDRT3.ofx"
sed -i '' -e 's#>NodeDRT<#>NodeDRT3<#g' -e 's#>NodeDRT.ofx<#>NodeDRT3.ofx<#g' \
          -e 's#com.nodeone.ofx.drt<#com.nodeone.ofx.drt3<#g' "$V3/Contents/Info.plist"

step "4/4  Signing (ad-hoc)"
# The project may live on an external drive (exFAT/FAT): codesign refuses the
# AppleDouble "._" files macOS writes there. Sign a clean copy on the system
# disk (APFS), then bring it back without extended attributes.
SIGN_TMP=$(mktemp -d /tmp/nodedrt_sign.XXXXXX)
ditto --norsrc --noextattr "$V3" "$SIGN_TMP/NodeDRT3.ofx.bundle" >> "$LOG" 2>&1
find "$SIGN_TMP" -name '._*' -delete
xattr -cr "$SIGN_TMP/NodeDRT3.ofx.bundle" 2>/dev/null
if codesign --force --deep --sign - "$SIGN_TMP/NodeDRT3.ofx.bundle" >> "$LOG" 2>&1 \
   && codesign --verify --deep --strict "$SIGN_TMP/NodeDRT3.ofx.bundle" >> "$LOG" 2>&1; then
  rm -rf "$V3"
  ditto --norsrc --noextattr "$SIGN_TMP/NodeDRT3.ofx.bundle" "$V3"
  rm -rf "$SIGN_TMP"
else
  echo "codesign failed"; rm -rf "$SIGN_TMP"; exit 1
fi

echo
echo "Built:  $V3    (Node DRT V2.0, GPLv3)"

if [ "${1:-}" = "install" ]; then
  DEST="/Library/OFX/Plugins"
  echo "Installing to $DEST (administrator password required)…"
  # only Node DRT v3 is installed or replaced; Node DRT 1.x and v2 are left untouched
  sudo mkdir -p "$DEST" && \
  sudo rm -rf "$DEST/NodeDRT3.ofx.bundle" && \
  sudo ditto --norsrc --noextattr "$V3" "$DEST/NodeDRT3.ofx.bundle" && \
  sudo find "$DEST/NodeDRT3.ofx.bundle" -name '._*' -delete && \
  codesign --verify --deep --strict "$DEST/NodeDRT3.ofx.bundle" && \
  sudo chmod -R a+rX "$DEST/NodeDRT3.ofx.bundle" && \
  sudo xattr -dr com.apple.quarantine "$DEST/NodeDRT3.ofx.bundle" 2>/dev/null
  echo "Installed Node DRT V2.0 next to v2 and 1.x. Restart DaVinci Resolve: OpenFX > Node_One > Node DRT V2.0."
fi
echo "BUILD OK $TAG" >> "$LOG"
