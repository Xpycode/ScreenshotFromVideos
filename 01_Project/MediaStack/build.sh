#!/usr/bin/env bash
# Build the production media stack for Stills From Video (direct-MKV plan, task 1.1):
# pinned FFmpeg 9.1 + libmpv 0.42.0 (with the drawn-frame patch) and libmpv's dependencies,
# arm64 only, minimum macOS 15.0, as @rpath dylibs plus headers for the MediaStackC module.
# Ported from scripts/tests/mkv-spike/dependencies/build.sh (which stays as experiment evidence).
#
# Usage: build.sh RUN_DIR [stage ...]
#   stages (default: all, in order):
#     fetch      download every archive in sources.lock into RUN/downloads, verify SHA-256
#                (MEDIASTACK_DOWNLOAD_CACHE=DIR: copy a file from DIR first; the hash still decides)
#     extract    unpack into RUN/src/<name>, then apply every `patch` row of sources.lock
#                (SHA-256 checked; must apply exactly: no fuzz, offset, failed or skipped hunk)
#     ffmpeg freetype fribidi harfbuzz libass libplacebo mpv
#                configure with the NEUTRAL prefix /opt/sfv-mediastack and --sysconfdir /var/empty,
#                build, install with DESTDIR=RUN/stage
#     dist       copy libmpv's closure plus the directly used FFmpeg libraries into RUN/dist/lib with
#                @rpath install names and no LC_RPATH; MediaStackC headers into RUN/dist/include;
#                licence texts into RUN/dist/licenses (via `licenses`); RUN/dist/MANIFEST.tsv
#     licenses   (re)write only RUN/dist/licenses: every licence text the Acknowledgements need
#     sign       sign every RUN/dist/lib dylib: Developer ID Application (FDMSRXXN73), hardened
#                runtime, no entitlements (Xcode re-signs on embed and preserves the runtime flag)
#     publish    point build/mediastack-current at RUN/dist (what project.yml links and embeds)
#
# Why a neutral prefix: FFmpeg's configuration string, mpv's Meson option string and mpv's global
# config directory are compiled into the libraries. The spike configured with the run directory as
# prefix, so the shipped binaries named /Users/<name>/... paths. Here every configure step sees
# only /opt/sfv-mediastack (a label that never exists on any Mac) and the files are installed into
# RUN/stage via DESTDIR; pkg-config resolves them through PKG_CONFIG_SYSROOT_DIR. mpv's global
# config dir becomes /var/empty/mpv: root-owned and always empty, and libmpv loads no config by
# default anyway (the app's player also sets config=no).
#
# Host tools: Xcode clang, Homebrew meson ninja pkgconf (nasm only for libass's configure check).
# PKG_CONFIG_LIBDIR is confined to RUN/stage and every optional feature is disabled unless listed,
# so no Homebrew library can be picked up; check.sh re-verifies the load commands.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
RUN="${1:?usage: build.sh RUN_DIR [stage ...]}"
shift || true
RUN="$(mkdir -p "$RUN" && cd "$RUN" && pwd)"
STAGES=("$@")
[ ${#STAGES[@]} -eq 0 ] && STAGES=(fetch extract ffmpeg freetype fribidi harfbuzz libass libplacebo mpv dist sign publish)

ARCH=arm64
MINOS=15.0
PREFIX=/opt/sfv-mediastack
SYSCONFDIR=/var/empty
STAGE="$RUN/stage"
SP="$STAGE$PREFIX"
export MACOSX_DEPLOYMENT_TARGET=$MINOS
SDK="$(xcrun --sdk macosx --show-sdk-path)"
JOBS="$(sysctl -n hw.ncpu)"
# Developer ID Application identity for team FDMSRXXN73, resolved by SHA-1 (the certificate
# name contains a non-ASCII letter whose Unicode normalization differs from typed text).
SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning | awk '/"Developer ID Application: .*\(FDMSRXXN73\)"/{print $2; exit}')}"

# Libraries the app links directly (MediaStackC); dist adds libmpv's whole closure.
ROOT_LIBS=(libmpv libavformat libavcodec libavutil libswscale)
# Header folders exposed through MediaStackC.
HEADER_DIRS=(mpv libavformat libavcodec libavutil libswscale)

# Keep Homebrew libraries and headers out of every configure step.
unset CPATH LIBRARY_PATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH PKG_CONFIG_PATH CMAKE_PREFIX_PATH
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"   # tools only (meson, ninja, pkgconf, nasm)
export PKG_CONFIG_LIBDIR="$SP/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$STAGE"
export PKG_CONFIG_PATH=""

CFLAGS_COMMON="-arch $ARCH -mmacosx-version-min=$MINOS -isysroot $SDK"
LDFLAGS_COMMON="-arch $ARCH -mmacosx-version-min=$MINOS -isysroot $SDK -Wl,-headerpad_max_install_names"

log() { printf '\n==> %s\n' "$*"; }

all_rows() { grep -v '^#' "$HERE/sources.lock" | grep -v '^[[:space:]]*$'; }
lock_rows() { all_rows | awk -F'\t' '$1 != "patch"'; }   # downloadable archives
patch_rows() { all_rows | awk -F'\t' '$1 == "patch"'; } # patch<TAB>component<TAB>file<TAB>sha256<TAB>purpose
lock_field() { lock_rows | awk -F'\t' -v n="$1" -v f="$2" '$1==n {print $f}'; }

stage_fetch() {
  mkdir -p "$RUN/downloads"
  local name ver file url sha lic dst
  while IFS=$'\t' read -r name ver file url sha lic; do
    dst="$RUN/downloads/$file"
    if [ ! -f "$dst" ] && [ -n "${MEDIASTACK_DOWNLOAD_CACHE:-}" ] && [ -f "$MEDIASTACK_DOWNLOAD_CACHE/$file" ]; then
      cp "$MEDIASTACK_DOWNLOAD_CACHE/$file" "$dst"
    fi
    if [ ! -f "$dst" ]; then
      log "download $name $ver"
      curl -fL --retry 3 -o "$dst.part" "$url"
      mv "$dst.part" "$dst"
    fi
    echo "$sha  $dst" | shasum -a 256 -c -
  done < <(lock_rows)
}

# unpack archive NAME into DIR (strip the single top-level folder)
unpack() {
  local name="$1" dir="$2" file
  file="$RUN/downloads/$(lock_field "$name" 3)"
  rm -rf "$dir"; mkdir -p "$dir"
  tar -xf "$file" -C "$dir" --strip-components 1
}

stage_extract() {
  mkdir -p "$RUN/logs"
  rm -f "$RUN/logs/patches-applied.tsv"
  local name
  for name in ffmpeg mpv libplacebo libass freetype harfbuzz fribidi; do
    unpack "$name" "$RUN/src/$name"
  done
  # libplacebo's git submodules are not in the release archive; stage them like Homebrew does.
  local pl="$RUN/src/libplacebo/3rdparty"
  unpack glad2 "$pl/glad"
  unpack jinja2 "$pl/jinja"
  unpack markupsafe "$pl/markupsafe"
  unpack fast_float "$pl/fast_float"
  unpack vulkan-headers "$pl/Vulkan-Headers"   # needed even with -Dvulkan=disabled (src/vulkan/stubs.c)
  apply_patches
}

# Apply the pinned source patches to RUN/src. Any deviation from an exact apply fails.
apply_patches() {
  local kind comp file sha purpose pf dir out
  while IFS=$'\t' read -r kind comp file sha purpose; do
    pf="$HERE/$file"; dir="$RUN/src/$comp"
    log "patch $comp: $file"
    echo "$sha  $pf" | shasum -a 256 -c - || { echo "patch hash mismatch: $pf" >&2; return 1; }
    [ -d "$dir" ] || { echo "patch target missing: $dir" >&2; return 1; }
    out="$RUN/logs/patch-$comp-$(basename "$file").log"
    if ! (cd "$dir" && /usr/bin/patch -p1 -F0 -N --dry-run -i "$pf") > "$out.dry" 2>&1 \
       || grep -qiE 'fuzz|offset|fail|ignor|reject|skip' "$out.dry"; then
      cat "$out.dry" >&2; echo "patch does not apply cleanly: $file" >&2; return 1
    fi
    (cd "$dir" && /usr/bin/patch -p1 -F0 -N -i "$pf") > "$out" 2>&1 || { cat "$out" >&2; return 1; }
    if grep -qiE 'fuzz|offset|fail|ignor|reject|skip' "$out"; then cat "$out" >&2; return 1; fi
    cat "$out"
    printf '%s\t%s\t%s\t%s\n' "$ARCH" "$comp" "$file" "$sha" >> "$RUN/logs/patches-applied.tsv"
  done < <(patch_rows)
}

# meson_build NAME [meson options...]  (native arm64 build; flags via the environment, so no
# build-machine file path ends up in mpv's recorded option string)
meson_build() {
  local name="$1"; shift
  local src="$RUN/src/$name" bdir="$RUN/build/$name"
  rm -rf "$bdir"; mkdir -p "$RUN/logs"
  log "meson $name ($ARCH)"
  CC=clang CXX=clang++ OBJC=clang OBJCXX=clang++ \
  CFLAGS="$CFLAGS_COMMON" CXXFLAGS="$CFLAGS_COMMON" OBJCFLAGS="$CFLAGS_COMMON" OBJCXXFLAGS="$CFLAGS_COMMON" \
  LDFLAGS="$LDFLAGS_COMMON" \
  meson setup "$bdir" "$src" --prefix "$PREFIX" --sysconfdir "$SYSCONFDIR" --libdir lib \
    --buildtype release -Ddefault_library=shared -Db_ndebug=true \
    --wrap-mode nofallback "$@" 2>&1 | tee "$RUN/logs/$name-configure.log"
  ninja -C "$bdir" -j "$JOBS" > "$RUN/logs/$name-build.log" 2>&1 || { tail -40 "$RUN/logs/$name-build.log"; return 1; }
  tail -2 "$RUN/logs/$name-build.log"
  DESTDIR="$STAGE" ninja -C "$bdir" install > "$RUN/logs/$name-install.log" 2>&1 || { tail -40 "$RUN/logs/$name-install.log"; return 1; }
}

stage_ffmpeg() {
  local src="$RUN/src/ffmpeg" bdir="$RUN/build/ffmpeg"
  rm -rf "$bdir"; mkdir -p "$bdir" "$RUN/logs"
  log "ffmpeg ($ARCH)"
  (cd "$bdir" && "$src/configure" \
    --prefix="$PREFIX" \
    --cc="clang -arch $ARCH" --cxx="clang++ -arch $ARCH" --objcc="clang -arch $ARCH" \
    --extra-cflags="-mmacosx-version-min=$MINOS -isysroot $SDK" \
    --extra-ldflags="-mmacosx-version-min=$MINOS -isysroot $SDK -Wl,-headerpad_max_install_names" \
    --enable-shared --disable-static \
    --disable-programs --disable-doc --disable-debug \
    --disable-autodetect \
    --enable-videotoolbox --enable-audiotoolbox --enable-zlib \
    --disable-network --disable-devices --disable-indevs --disable-outdevs \
    --disable-encoders --enable-encoder=png,mjpeg \
    --disable-muxers \
    --install-name-dir='@rpath' \
    ) > "$RUN/logs/ffmpeg-configure.log" 2>&1 || { tail -30 "$RUN/logs/ffmpeg-configure.log"; return 1; }
  grep -E '^License:' "$RUN/logs/ffmpeg-configure.log"
  make -C "$bdir" -j "$JOBS" > "$RUN/logs/ffmpeg-make.log" 2>&1 || { tail -40 "$RUN/logs/ffmpeg-make.log"; return 1; }
  make -C "$bdir" install DESTDIR="$STAGE" > "$RUN/logs/ffmpeg-install.log" 2>&1 || { tail -40 "$RUN/logs/ffmpeg-install.log"; return 1; }
}

stage_freetype() {
  # hvf=disabled: otherwise FreeType weak-links /usr/lib/libhvf.dylib from the macOS 27 SDK,
  # a library that does not exist on macOS 15.
  meson_build freetype -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled \
    -Dpng=disabled -Dzlib=system -Dhvf=disabled -Dtests=disabled
}

stage_fribidi() {
  meson_build fribidi -Ddocs=false -Dbin=false -Dtests=false
}

stage_harfbuzz() {
  meson_build harfbuzz -Dauto_features=disabled -Dfreetype=enabled \
    -Dtests=disabled -Ddocs=disabled -Dutilities=disabled -Dintrospection=disabled
}

stage_libass() {
  local src="$RUN/src/libass" bdir="$RUN/build/libass"
  rm -rf "$bdir"; mkdir -p "$bdir" "$RUN/logs"
  log "libass ($ARCH)"
  (cd "$bdir" && \
    CC="clang -arch $ARCH" \
    CFLAGS="-O2 -mmacosx-version-min=$MINOS -isysroot $SDK" \
    LDFLAGS="-mmacosx-version-min=$MINOS -isysroot $SDK -Wl,-headerpad_max_install_names" \
    ASFLAGS="" AS=/opt/homebrew/bin/nasm \
    "$src/configure" --host=aarch64-apple-darwin --build=aarch64-apple-darwin \
      --prefix="$PREFIX" --sysconfdir="$SYSCONFDIR" \
      --enable-shared --disable-static --disable-fontconfig --enable-coretext \
      --disable-libunibreak --disable-require-system-font-provider \
    ) > "$RUN/logs/libass-configure.log" 2>&1 || { tail -30 "$RUN/logs/libass-configure.log"; return 1; }
  tail -25 "$RUN/logs/libass-configure.log"
  make -C "$bdir" -j "$JOBS" > "$RUN/logs/libass-make.log" 2>&1 || { tail -40 "$RUN/logs/libass-make.log"; return 1; }
  make -C "$bdir" install DESTDIR="$STAGE" > "$RUN/logs/libass-install.log" 2>&1 || { tail -40 "$RUN/logs/libass-install.log"; return 1; }
  rm -f "$SP"/lib/libass*.la   # libtool archives name the neutral prefix; not needed by Meson consumers
}

stage_libplacebo() {
  # Uses the staged build-time python packages (jinja2/markupsafe/glad) from 3rdparty.
  meson_build libplacebo -Dauto_features=disabled \
    -Dopengl=enabled -Dgl-proc-addr=enabled \
    -Dvulkan=disabled -Dshaderc=disabled -Dglslang=disabled -Dlcms=disabled \
    -Dd3d11=disabled -Ddovi=disabled -Dlibdovi=disabled -Dxxhash=disabled -Dunwind=disabled \
    -Ddemos=false -Dtests=false -Dbench=false -Dfuzz=false
}

stage_mpv() {
  # cocoa is off: in mpv 0.42.0 cocoa needs the Swift sources, and those reference MetalLayer
  # (Vulkan/MoltenVK only) unconditionally, so cocoa+swift without Vulkan fails to compile.
  # Consequence: no gl-cocoa / videotoolbox-gl interop; the render API uses plain-gl and
  # VideoToolbox is still reachable through FFmpeg as the copy-back hwdec.
  meson_build mpv -Dauto_features=disabled \
    -Dlibmpv=true -Dcplayer=false -Dgpl=false -Dbuild-date=false \
    -Dtests=false -Dfuzzers=false \
    -Dmanpage-build=disabled -Dhtml-build=disabled -Dpdf-build=disabled \
    -Dlua=disabled -Djavascript=disabled -Dlibarchive=disabled -Dlibbluray=disabled \
    -Dcoreaudio=enabled -Daudiounit=disabled -Davfoundation=disabled \
    -Dgl=enabled -Dplain-gl=enabled \
    -Dcocoa=disabled -Dgl-cocoa=disabled -Dvideotoolbox-gl=disabled -Dvideotoolbox-pl=disabled \
    -Dswift-build=disabled -Dmacos-cocoa-cb=disabled -Dmacos-media-player=disabled \
    -Dmacos-touchbar=disabled -Dvulkan=disabled -Dzimg=disabled -Dlcms2=disabled \
    -Duchardet=disabled -Drubberband=disabled -Diconv=enabled -Dzlib=enabled
}

# The shipped set: ROOT_LIBS plus everything they load from the stage. Each file is named after
# its install-id basename (libavcodec.63.dylib, ...), so a dependency maps to @rpath/<basename>.
LIBS=()
lib_closure() {
  local queue=() seen=" " name dep r f
  for r in "${ROOT_LIBS[@]}"; do
    f="$SP/lib/$r.dylib"
    [ -e "$f" ] || { echo "missing root library $f" >&2; return 1; }
    queue+=("$(basename "$(otool -D "$f" | tail -n +2 | head -1)")")
  done
  LIBS=()
  while [ ${#queue[@]} -gt 0 ]; do
    name="${queue[0]}"; queue=("${queue[@]:1}")
    case "$seen" in *" $name "*) continue ;; esac
    seen="$seen$name "
    LIBS+=("$name")
    while IFS= read -r dep; do
      case "$dep" in "$PREFIX"/*|"$STAGE"/*|@rpath/*) queue+=("$(basename "$dep")") ;; esac
    done < <(otool -L "$SP/lib/$name" | tail -n +2 | awk '{print $1}')
  done
}

stage_dist() {
  lib_closure
  local D="$RUN/dist" lib f dep args rp h
  rm -rf "$D"; mkdir -p "$D/lib" "$D/include" "$D/licenses"
  for h in "${HEADER_DIRS[@]}"; do cp -R "$SP/include/$h" "$D/include/$h"; done
  for lib in "${LIBS[@]}"; do
    cp "$(readlink -f "$SP/lib/$lib")" "$D/lib/$lib"
    chmod 644 "$D/lib/$lib"
  done
  for lib in "${LIBS[@]}"; do
    f="$D/lib/$lib"; args=()
    install_name_tool -id "@rpath/$lib" "$f"
    while IFS= read -r dep; do
      case "$dep" in
        "$PREFIX"/*|"$STAGE"/*) args+=(-change "$dep" "@rpath/$(basename "$dep")") ;;
      esac
    done < <(otool -L "$f" | tail -n +2 | awk '{print $1}' | sort -u)
    if [ ${#args[@]} -gt 0 ]; then install_name_tool "${args[@]}" "$f"; fi
    # Drop every LC_RPATH: the dylibs rely on the executable's @executable_path/../Frameworks.
    while IFS= read -r rp; do
      [ -n "$rp" ] && install_name_tool -delete_rpath "$rp" "$f"
    done < <(otool -l "$f" | awk '/cmd LC_RPATH/{getline; getline; print $2}' | sort -u)
  done
  stage_licenses
  cp "$HERE/sources.lock" "$D/sources.lock"
  cp "$HERE"/patches/*.patch "$D/"
  {
    printf 'file\tsha256_unsigned\tbytes\n'
    for lib in "${LIBS[@]}"; do
      printf '%s\t%s\t%s\n' "$lib" "$(shasum -a 256 "$D/lib/$lib" | awk '{print $1}')" "$(stat -f %z "$D/lib/$lib")"
    done
  } > "$D/MANIFEST.tsv"
  ls -la "$D/lib"
}

# Licence texts for the app's Acknowledgements (decision 25, E1 review in
# docs/validation/direct-mkv-prod/E1). Rewrites only RUN/dist/licenses, so it can run on its own
# after dist without touching the signed libraries. Missing files fail the build.
stage_licenses() {
  local S="$RUN/src" L="$RUN/dist/licenses" x f
  rm -rf "$L"; mkdir -p "$L"
  for x in ffmpeg/COPYING.LGPLv2.1 ffmpeg/LICENSE.md mpv/LICENSE.LGPL mpv/Copyright libplacebo/LICENSE \
           libass/COPYING freetype/LICENSE.TXT freetype/docs/FTL.TXT harfbuzz/COPYING fribidi/COPYING \
           libplacebo/3rdparty/fast_float/LICENSE-MIT libplacebo/3rdparty/fast_float/LICENSE-APACHE \
           libplacebo/3rdparty/fast_float/LICENSE-BOOST libplacebo/3rdparty/glad/LICENSE; do
    [ -f "$S/$x" ] || { echo "licence file not found: $S/$x" >&2; return 1; }
    mkdir -p "$L/$(dirname "$x")"; cp "$S/$x" "$L/$x"
  done
  # Non-LGPL notices inside the compiled libmpv: the ISC client API headers and two MIT files.
  {
    for f in include/mpv/client.h osdep/timer-darwin.c; do
      [ -f "$S/mpv/$f" ] || { echo "mpv file not found: $f" >&2; return 1; }
      printf '== mpv %s ==\n' "$f"
      awk 'NR==1 && !/^\/\*/ {exit} {print} /\*\// {exit}' "$S/mpv/$f"
      printf '\n'
    done
    printf '== mpv misc/codepoint_width.c ==\n'
    cat "$HERE/notices/microsoft-terminal-MIT.txt"
  } > "$L/mpv/NOTICES-permissive.txt"
  grep -q "Permission to use, copy, modify" "$L/mpv/NOTICES-permissive.txt" \
    && grep -q "Dan Villiom Podlaski Christiansen" "$L/mpv/NOTICES-permissive.txt" \
    || { echo "mpv permissive notices incomplete" >&2; return 1; }
}

stage_sign() {
  [ -n "$SIGN_ID" ] || { echo "no Developer ID Application identity for FDMSRXXN73" >&2; return 1; }
  log "sign with: $(security find-identity -v -p codesigning | grep "$SIGN_ID" | cut -d'"' -f2)"
  local f
  for f in "$RUN/dist/lib/"*.dylib; do
    codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none "$f"
  done
}

stage_publish() {
  [ -d "$RUN/dist/lib" ] || { echo "no dist in $RUN" >&2; return 1; }
  mkdir -p "$ROOT/build"
  ln -sfn "$RUN/dist" "$ROOT/build/mediastack-current"
  log "build/mediastack-current -> $(readlink "$ROOT/build/mediastack-current")"
}

for s in "${STAGES[@]}"; do
  "stage_$s"
done
log "done: ${STAGES[*]}"
