#!/usr/bin/env bash
# Build the pinned libmpv + FFmpeg stack for the direct-MKV spike (task 1.2; task 2.3 adds
# the libmpv drawn-frame patch).
#
# Usage: build.sh RUN_DIR [stage ...]
#   stages (default: all, in order):
#     fetch      download every archive in sources.lock into RUN/downloads and verify SHA-256
#     extract    unpack sources into RUN/src (fresh copy per arch: RUN/src/<arch>/<name>), then
#                apply every `patch` row of sources.lock (SHA-256 checked, must apply exactly:
#                no fuzz, no offset, no failed or skipped hunk; otherwise the build stops)
#     ffmpeg freetype fribidi harfbuzz libass libplacebo mpv
#                build + install each component for arm64 and x86_64 into RUN/prefix/<arch>
#     universal  lipo the per-arch dylibs into RUN/universal/lib, rewrite install names to @rpath
#     probe      compile the probe (universal), assemble RUN/bundle/MKVSpikeProbe.app
#     sign       sign every embedded dylib, then the app, with Developer ID + hardened runtime
#
# Host tools (Homebrew): meson ninja pkgconf nasm (cmake/autoconf not needed). Xcode clang.
# Everything happens inside RUN; the repo only holds this recipe.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
RUN="${1:?usage: build.sh RUN_DIR [stage ...]}"
shift || true
RUN="$(mkdir -p "$RUN" && cd "$RUN" && pwd)"
STAGES=("$@")
[ ${#STAGES[@]} -eq 0 ] && STAGES=(fetch extract ffmpeg freetype fribidi harfbuzz libass libplacebo mpv universal probe sign)

ARCHS=(arm64 x86_64)
MINOS=15.0
export MACOSX_DEPLOYMENT_TARGET=$MINOS
SDK="$(xcrun --sdk macosx --show-sdk-path)"
JOBS="$(sysctl -n hw.ncpu)"
# Developer ID Application identity for team FDMSRXXN73, resolved by SHA-1 (the certificate
# name contains a non-ASCII letter whose Unicode normalization differs from typed text).
SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning | awk '/"Developer ID Application: .*\(FDMSRXXN73\)"/{print $2; exit}')}"
APP="$RUN/bundle/MKVSpikeProbe.app"

# Keep Homebrew libraries and headers out of every configure step.
unset CPATH LIBRARY_PATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH PKG_CONFIG_PATH CMAKE_PREFIX_PATH
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"   # tools only (meson, ninja, pkgconf, nasm)

log() { printf '\n==> %s\n' "$*"; }

all_rows() { grep -v '^#' "$HERE/sources.lock" | grep -v '^[[:space:]]*$'; }
lock_rows() { all_rows | awk -F'\t' '$1 != "patch"'; }   # downloadable archives
patch_rows() { all_rows | awk -F'\t' '$1 == "patch"'; } # patch<TAB>component<TAB>file<TAB>sha256<TAB>purpose
lock_field() { lock_rows | awk -F'\t' -v n="$1" -v f="$2" '$1==n {print $f}'; }

stage_fetch() {
  mkdir -p "$RUN/downloads"
  lock_rows | while IFS=$'\t' read -r name ver file url sha lic; do
    local dst="$RUN/downloads/$file"
    if [ ! -f "$dst" ]; then
      log "download $name $ver"
      curl -fL --retry 3 -o "$dst.part" "$url"
      mv "$dst.part" "$dst"
    fi
    echo "$sha  $dst" | shasum -a 256 -c -
  done
}

# unpack archive NAME into DIR (strip the single top-level folder)
unpack() {
  local name="$1" dir="$2" file
  file="$RUN/downloads/$(lock_field "$name" 3)"
  rm -rf "$dir"; mkdir -p "$dir"
  tar -xf "$file" -C "$dir" --strip-components 1
}

stage_extract() {
  rm -f "$RUN/logs/patches-applied.tsv"
  for arch in "${ARCHS[@]}"; do
    for name in ffmpeg mpv libplacebo libass freetype harfbuzz fribidi; do
      unpack "$name" "$RUN/src/$arch/$name"
    done
    # libplacebo's git submodules are not in the release archive; stage them like Homebrew does.
    local pl="$RUN/src/$arch/libplacebo/3rdparty"
    unpack glad2 "$pl/glad"
    unpack jinja2 "$pl/jinja"
    unpack markupsafe "$pl/markupsafe"
    unpack fast_float "$pl/fast_float"
    unpack vulkan-headers "$pl/Vulkan-Headers"   # needed even with -Dvulkan=disabled (src/vulkan/stubs.c)
    apply_patches "$arch"
  done
}

# Apply the pinned source patches to RUN/src/ARCH. Any deviation from an exact apply fails.
apply_patches() {
  local arch="$1" kind comp file sha purpose pf dir out
  mkdir -p "$RUN/logs"
  while IFS=$'\t' read -r kind comp file sha purpose; do
    pf="$HERE/$file"; dir="$RUN/src/$arch/$comp"
    log "patch $comp ($arch): $file"
    echo "$sha  $pf" | shasum -a 256 -c - || { echo "patch hash mismatch: $pf" >&2; return 1; }
    [ -d "$dir" ] || { echo "patch target missing: $dir" >&2; return 1; }
    out="$RUN/logs/patch-$comp-$arch-$(basename "$file").log"
    if ! (cd "$dir" && /usr/bin/patch -p1 -F0 -N --dry-run -i "$pf") > "$out.dry" 2>&1 \
       || grep -qiE 'fuzz|offset|fail|ignor|reject|skip' "$out.dry"; then
      cat "$out.dry" >&2; echo "patch does not apply cleanly: $file ($arch)" >&2; return 1
    fi
    (cd "$dir" && /usr/bin/patch -p1 -F0 -N -i "$pf") > "$out" 2>&1 || { cat "$out" >&2; return 1; }
    if grep -qiE 'fuzz|offset|fail|ignor|reject|skip' "$out"; then cat "$out" >&2; return 1; fi
    cat "$out"
    printf '%s\t%s\t%s\t%s\n' "$arch" "$comp" "$file" "$sha" >> "$RUN/logs/patches-applied.tsv"
  done < <(patch_rows)
}

prefix_of() { echo "$RUN/prefix/$1"; }

# Meson cross file per arch (used for arm64 too so nothing is executed at configure time
# and the pkg-config search is confined to our own prefix).
cross_file() {
  local arch="$1" f="$RUN/build/cross-$1.ini" p
  p="$(prefix_of "$arch")"
  mkdir -p "$RUN/build"
  local cpu="$arch"; [ "$arch" = arm64 ] && cpu=aarch64
  cat > "$f" <<EOF
[binaries]
c = ['clang', '-arch', '$arch']
cpp = ['clang++', '-arch', '$arch']
objc = ['clang', '-arch', '$arch']
objcpp = ['clang++', '-arch', '$arch']
ar = 'ar'
strip = 'strip'
pkg-config = '/opt/homebrew/bin/pkg-config'
nasm = '/opt/homebrew/bin/nasm'

[built-in options]
c_args = ['-mmacosx-version-min=$MINOS', '-isysroot', '$SDK']
cpp_args = ['-mmacosx-version-min=$MINOS', '-isysroot', '$SDK']
objc_args = ['-mmacosx-version-min=$MINOS', '-isysroot', '$SDK']
objcpp_args = ['-mmacosx-version-min=$MINOS', '-isysroot', '$SDK']
c_link_args = ['-mmacosx-version-min=$MINOS', '-isysroot', '$SDK', '-Wl,-headerpad_max_install_names']
cpp_link_args = ['-mmacosx-version-min=$MINOS', '-isysroot', '$SDK', '-Wl,-headerpad_max_install_names']
objc_link_args = ['-mmacosx-version-min=$MINOS', '-isysroot', '$SDK', '-Wl,-headerpad_max_install_names']
objcpp_link_args = ['-mmacosx-version-min=$MINOS', '-isysroot', '$SDK', '-Wl,-headerpad_max_install_names']

[properties]
needs_exe_wrapper = true
pkg_config_libdir = ['$p/lib/pkgconfig']
sys_root = ''

[host_machine]
system = 'darwin'
subsystem = 'macos'
kernel = 'xnu'
cpu_family = '$cpu'
cpu = '$cpu'
endian = 'little'
EOF
  echo "$f"
}

# meson_build NAME ARCH [meson options...]
meson_build() {
  local name="$1" arch="$2"; shift 2
  local src="$RUN/src/$arch/$name" bdir="$RUN/build/$arch/$name" p cf
  p="$(prefix_of "$arch")"; cf="$(cross_file "$arch")"
  rm -rf "$bdir"
  log "meson $name ($arch)"
  PKG_CONFIG_LIBDIR="$p/lib/pkgconfig" PKG_CONFIG_PATH="" \
  meson setup "$bdir" "$src" --cross-file "$cf" --prefix "$p" --libdir lib \
    --buildtype release -Ddefault_library=shared -Db_ndebug=true \
    --wrap-mode nofallback "$@" 2>&1 | tee "$RUN/logs/$name-$arch-configure.log"
  ninja -C "$bdir" -j "$JOBS" 2>&1 | tail -3
  ninja -C "$bdir" install > "$RUN/logs/$name-$arch-install.log" 2>&1
}

stage_ffmpeg() {
  for arch in "${ARCHS[@]}"; do
    local src="$RUN/src/$arch/ffmpeg" bdir="$RUN/build/$arch/ffmpeg" p
    p="$(prefix_of "$arch")"
    rm -rf "$bdir"; mkdir -p "$bdir"
    log "ffmpeg ($arch)"
    local cross=()
    [ "$arch" = x86_64 ] && cross=(--enable-cross-compile --arch=x86_64 --target-os=darwin)
    (cd "$bdir" && PKG_CONFIG_LIBDIR="$p/lib/pkgconfig" "$src/configure" \
      --prefix="$p" \
      --cc="clang -arch $arch" --cxx="clang++ -arch $arch" --objcc="clang -arch $arch" \
      --x86asmexe=/opt/homebrew/bin/nasm \
      ${cross[@]+"${cross[@]}"} \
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
      ) 2>&1 | tee "$RUN/logs/ffmpeg-$arch-configure.log" | tail -15
    grep -E '^License:' "$RUN/logs/ffmpeg-$arch-configure.log"
    make -C "$bdir" -j "$JOBS" > "$RUN/logs/ffmpeg-$arch-make.log" 2>&1 || { tail -40 "$RUN/logs/ffmpeg-$arch-make.log"; return 1; }
    make -C "$bdir" install > "$RUN/logs/ffmpeg-$arch-install.log" 2>&1
  done
}

stage_freetype() {
  for arch in "${ARCHS[@]}"; do
    # hvf=disabled: otherwise FreeType weak-links /usr/lib/libhvf.dylib from the macOS 27 SDK,
    # a library that does not exist on macOS 15.
    meson_build freetype "$arch" -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled \
      -Dpng=disabled -Dzlib=system -Dhvf=disabled -Dtests=disabled
  done
}

stage_fribidi() {
  for arch in "${ARCHS[@]}"; do
    meson_build fribidi "$arch" -Ddocs=false -Dbin=false -Dtests=false
  done
}

stage_harfbuzz() {
  for arch in "${ARCHS[@]}"; do
    meson_build harfbuzz "$arch" -Dauto_features=disabled -Dfreetype=enabled \
      -Dtests=disabled -Ddocs=disabled -Dutilities=disabled -Dintrospection=disabled
  done
}

stage_libass() {
  for arch in "${ARCHS[@]}"; do
    local src="$RUN/src/$arch/libass" bdir="$RUN/build/$arch/libass" p host
    p="$(prefix_of "$arch")"
    host="$arch-apple-darwin"; [ "$arch" = arm64 ] && host=aarch64-apple-darwin
    rm -rf "$bdir"; mkdir -p "$bdir"
    log "libass ($arch)"
    (cd "$bdir" && PKG_CONFIG_LIBDIR="$p/lib/pkgconfig" PKG_CONFIG_PATH="" \
      CC="clang -arch $arch" \
      CFLAGS="-O2 -mmacosx-version-min=$MINOS -isysroot $SDK" \
      LDFLAGS="-mmacosx-version-min=$MINOS -isysroot $SDK -Wl,-headerpad_max_install_names" \
      ASFLAGS="" AS=/opt/homebrew/bin/nasm \
      "$src/configure" --host="$host" --build=aarch64-apple-darwin --prefix="$p" \
        --enable-shared --disable-static --disable-fontconfig --enable-coretext \
        --disable-libunibreak --disable-require-system-font-provider \
      ) > "$RUN/logs/libass-$arch-configure.log" 2>&1 || { tail -30 "$RUN/logs/libass-$arch-configure.log"; return 1; }
    tail -25 "$RUN/logs/libass-$arch-configure.log"
    make -C "$bdir" -j "$JOBS" > "$RUN/logs/libass-$arch-make.log" 2>&1 || { tail -40 "$RUN/logs/libass-$arch-make.log"; return 1; }
    make -C "$bdir" install > "$RUN/logs/libass-$arch-install.log" 2>&1
  done
}

stage_libplacebo() {
  for arch in "${ARCHS[@]}"; do
    # Use the staged build-time python packages (jinja2/markupsafe/glad) from 3rdparty.
    meson_build libplacebo "$arch" -Dauto_features=disabled \
      -Dopengl=enabled -Dgl-proc-addr=enabled \
      -Dvulkan=disabled -Dshaderc=disabled -Dglslang=disabled -Dlcms=disabled \
      -Dd3d11=disabled -Ddovi=disabled -Dlibdovi=disabled -Dxxhash=disabled -Dunwind=disabled \
      -Ddemos=false -Dtests=false -Dbench=false -Dfuzz=false
  done
}

stage_mpv() {
  # cocoa is off: in mpv 0.42.0 cocoa needs the Swift sources, and those reference MetalLayer
  # (Vulkan/MoltenVK only) unconditionally, so cocoa+swift without Vulkan fails to compile.
  # Consequence: no gl-cocoa / videotoolbox-gl interop; the render API uses plain-gl and
  # VideoToolbox is still reachable through FFmpeg as the copy-back hwdec.
  for arch in "${ARCHS[@]}"; do
    meson_build mpv "$arch" -Dauto_features=disabled \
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
  done
}

# Collect the per-arch dylibs into universal binaries with @rpath install names.
# Only the closure reachable from libmpv is shipped (e.g. libavdevice is built by FFmpeg's
# configure but not used, so it is left out). Each file is named after its install id basename
# (libavcodec.63.dylib, libfreetype.6.dylib, ...), so a dependency maps to @rpath/<basename>.
LIBS=()
lib_closure() {
  local pl; pl="$(prefix_of arm64)/lib"
  local queue=("$(basename "$(otool -D "$pl/libmpv.dylib" | tail -n +2 | head -1)")") seen=" " name dep
  LIBS=()
  while [ ${#queue[@]} -gt 0 ]; do
    name="${queue[0]}"; queue=("${queue[@]:1}")
    case "$seen" in *" $name "*) continue ;; esac
    seen="$seen$name "
    LIBS+=("$name")
    while IFS= read -r dep; do
      case "$dep" in "$RUN"/*|@rpath/*) queue+=("$(basename "$dep")") ;; esac
    done < <(otool -L "$pl/$name" | tail -n +3 | awk '{print $1}')
  done
}

stage_universal() {
  lib_closure
  local out="$RUN/universal/lib"
  rm -rf "$RUN/universal"; mkdir -p "$out"
  cp -R "$(prefix_of arm64)/include" "$RUN/universal/include"
  for lib in "${LIBS[@]}"; do
    local a x
    a="$(readlink -f "$(prefix_of arm64)/lib/$lib")"; x="$(readlink -f "$(prefix_of x86_64)/lib/$lib")"
    [ -f "$x" ] || { echo "missing x86_64 slice for $lib" >&2; return 1; }
    lipo -create "$a" "$x" -output "$out/$lib"
  done
  for lib in "${LIBS[@]}"; do
    local f="$out/$lib" args=() dep
    install_name_tool -id "@rpath/$lib" "$f"
    while IFS= read -r dep; do
      case "$dep" in
        "$RUN"/*) args+=(-change "$dep" "@rpath/$(basename "$dep")") ;;
      esac
    done < <( { otool -arch arm64 -L "$f" | tail -n +2; otool -arch x86_64 -L "$f" | tail -n +2; } | awk '{print $1}' | sort -u)
    if [ ${#args[@]} -gt 0 ]; then install_name_tool "${args[@]}" "$f"; fi
    # drop any LC_RPATH (none should point outside the bundle; dylibs rely on the executable's)
    while IFS= read -r rp; do
      install_name_tool -delete_rpath "$rp" "$f"
    done < <(otool -l "$f" | awk '/cmd LC_RPATH/{getline; getline; print $2}' | sort -u)
  done
  ls -la "$out"
}

stage_probe() {
  lib_closure
  rm -rf "$APP"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks"
  cp "$HERE/probe/Info.plist" "$APP/Contents/Info.plist"
  for lib in "${LIBS[@]}"; do cp "$RUN/universal/lib/$lib" "$APP/Contents/Frameworks/"; done
  local link=() l
  for l in mpv avformat avcodec avutil; do
    link+=("$(ls "$RUN"/universal/lib/lib$l.[0-9]*.dylib | head -1)")
  done
  log "probe link inputs: ${link[*]}"
  clang -arch arm64 -arch x86_64 -mmacosx-version-min=$MINOS -isysroot "$SDK" -O1 -Wall -Wextra -DGL_SILENCE_DEPRECATION \
    -I"$RUN/universal/include" \
    "$HERE/probe/mkv_probe.c" "${link[@]}" \
    -framework CoreFoundation -framework OpenGL \
    -Wl,-rpath,@executable_path/../Frameworks -Wl,-headerpad_max_install_names \
    -o "$APP/Contents/MacOS/mkv-probe"
  otool -L "$APP/Contents/MacOS/mkv-probe"
}

stage_sign() {
  [ -n "$SIGN_ID" ] || { echo "no Developer ID Application identity for FDMSRXXN73" >&2; return 1; }
  log "sign with: $SIGN_ID ($(security find-identity -v -p codesigning | grep "$SIGN_ID" | cut -d'"' -f2))"
  for f in "$APP/Contents/Frameworks/"*.dylib; do
    codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none "$f"
  done
  codesign --force --sign "$SIGN_ID" --options runtime --timestamp=none \
    --identifier com.lucesumbrarum.ScreenshotFromVideos.mkvspike.probe "$APP"
  codesign -dvv "$APP" 2>&1 | grep -E 'Authority|TeamIdentifier|flags|Identifier'
}

for s in "${STAGES[@]}"; do
  "stage_$s"
done
log "done: ${STAGES[*]}"
