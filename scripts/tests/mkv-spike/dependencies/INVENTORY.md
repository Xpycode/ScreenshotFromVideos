# Task 1.2 dependency inventory — pinned libmpv + FFmpeg stack (libmpv patched in task 2.3)

Experiment-only library set for the direct-MKV spike. Not a release decision. Sources, builds and
binaries live in the run directory (`build/mkv-spike/run-1.2-<stamp>/`, git-ignored); this folder holds
only the recipe, probe source, lock file and checker.

| File | Purpose |
|---|---|
| `sources.lock` | Every downloaded archive: name, version, URL, SHA-256, declared license; every source patch (`patch` rows): file, SHA-256, purpose |
| `patches/mpv-0.42.0-drawn-frame-info.patch` | Task 2.3 libmpv patch: `MPV_RENDER_PARAM_DRAWN_FRAME_INFO` (see below) |
| `build.sh RUN [stages]` | Fetch + verify, build arm64 and x86_64, lipo, rewrite install names, build probe, sign |
| `probe/mkv_probe.c`, `probe/Info.plist` | Headless loader probe (both API clients in one process) |
| `check.sh RUN` | Per-slice `lipo`/`vtool`/`otool`/`codesign` checks, arm64 run, loaded-image receipt, library-validation control, size; patch hash, patched header per slice, drawn-frame receipt |

## Rebuild

```bash
run="$PWD/build/mkv-spike/run-2.3-$(date +%Y%m%d-%H%M)"
bash scripts/tests/mkv-spike/dependencies/build.sh "$run"     # ~10 min on M1 Max, needs network for fetch
bash scripts/tests/mkv-spike/dependencies/check.sh "$run"     # exit 0 = pass
```

`check.sh` runs the probe on task 1.1's Fixture A (`build/mkv-spike/run-1.1-*/Prüfung clips/Fixture A – VFR
hold.mkv`, first picture pts 0); override with `PROBE_MKV=/path.mkv DRAWN_FIRST_PTS=<seconds>`.

Host tools: Xcode clang (SDK 27.2 used, deployment target 15.0) and Homebrew `meson ninja pkgconf nasm`
(installed for this task). `PKG_CONFIG_LIBDIR` is confined to the run's own prefix and every optional
feature is disabled unless listed, so no Homebrew library can be picked up; `check.sh` re-verifies this.
Each component is built twice (arm64 natively, x86_64 cross-compiled; a Meson cross file is used for
both so nothing is executed at configure time), then `lipo`-merged. Signing uses the first
"Developer ID Application … (FDMSRXXN73)" identity found in the keychain (override with `SIGN_ID`).

## Components shipped in `Contents/Frameworks` (12 dylibs, universal)

| Component | Version | Shipped images | License (actual build) |
|---|---|---|---|
| FFmpeg | 9.1 | libavcodec.63, libavformat.63, libavutil.61, libavfilter.12, libswscale.10, libswresample.7 | LGPL-2.1-or-later. `config.h`: CONFIG_GPL 0, CONFIG_VERSION3 0, CONFIG_NONFREE 0; configure and runtime `avformat_license()` report "LGPL version 2.1 or later". `--disable-autodetect`, so no external codec libs; uses Apple VideoToolbox/AudioToolbox and system zlib. |
| mpv (libmpv) | 0.42.0, client API 2.6, **plus local patch** | libmpv.2 | **Modified** by `patches/mpv-0.42.0-drawn-frame-info.patch` (task 2.3). Built with `-Dgpl=false`; 0 of mpv's listed GPL-only sources compiled (checked against the Ninja target list for both arches). mpv's `Copyright` file says the switch alone does not create an LGPLv2.1+ grant and that files carry their own headers, so file-level review of the compiled sources is still open. |
| libplacebo | 7.387.0 | libplacebo.387 | LGPL-2.1-or-later. Compiled in: glad-generated GL loader (`(WTFPL OR CC0-1.0) AND Apache-2.0`), fast_float 9.0.0 (`Apache-2.0 OR MIT OR BSL-1.0`). Build-time only: jinja2 3.1.6 and markupsafe 3.0.4 (BSD-3-Clause), glad2 2.0.8 generator (MIT), Vulkan-Headers 1.4.363.0 (`Apache-2.0 OR MIT`). |
| libass | 0.17.5 | libass.9 | ISC |
| FreeType | 2.15.0 | libfreetype.6 | Dual FTL / GPL-2.0; FTL is the compatible choice here (BSD-style with a documentation credit clause). BDF/PCF parts X11-style, gzip module zlib license (per `LICENSE.TXT`). |
| HarfBuzz | 15.2.0 | libharfbuzz.0 | "Old MIT" (per `COPYING`; `src/ms-use` has its own COPYING) |
| GNU FriBidi | 1.0.18 | libfribidi.0 | LGPL-2.1-or-later (library; `bin/` tools not built) |

System libraries only from the OS: libSystem, libc++, libz, libiconv, CoreFoundation, CoreText,
ApplicationServices, CoreAudio, AudioUnit, AudioToolbox, VideoToolbox, CoreMedia, CoreVideo,
CoreServices, Security, OpenGL (probe only).

**License of the distributed set (reported, not decided).** Four LGPL-2.1-or-later components
(FFmpeg, libmpv, libplacebo, FriBidi) plus permissive ISC/MIT/FTL/zlib/Apache/CC0 code. Since task 2.3
the shipped libmpv is **modified LGPL code** (one local patch to `include/mpv/render.h` and
`video/out/vo_libmpv.c`). The patch marks its additions "local patch" in both files, but LGPL-2.1 §2(b)
asks for prominent notices with the date of change, and the patch must ship with the corresponding source;
the open licence review must cover the modified libmpv. No GPL or
nonfree component is enabled in any shipped image. Shipping them as separate, replaceable dylibs is
consistent with LGPL relinking; notices (incl. the FreeType credit), corresponding source for the exact
revisions above and the mpv file-level review remain release obligations.

## Configure flags (authoritative copy: `build.sh`)

- **FFmpeg**: `--enable-shared --disable-static --disable-programs --disable-doc --disable-debug
  --disable-autodetect --enable-videotoolbox --enable-audiotoolbox --enable-zlib --disable-network
  --disable-devices --disable-indevs --disable-outdevs --disable-encoders --enable-encoder=png,mjpeg
  --disable-muxers --install-name-dir=@rpath`, x86_64 adds `--enable-cross-compile --arch=x86_64
  --target-os=darwin`; `-mmacosx-version-min=15.0`. All decoders/demuxers/parsers/filters left on
  (not size-minimized): Matroska demuxer, H.264, HEVC, AAC decoders present; VideoToolbox hwaccels for
  H.264/HEVC/AV1/VP9/ProRes/MPEG. libavdevice is built but not shipped (not in libmpv's closure).
- **mpv**: `-Dauto_features=disabled -Dlibmpv=true -Dcplayer=false -Dgpl=false -Dbuild-date=false
  -Dlua=disabled -Djavascript=disabled -Dlibarchive=disabled -Dlibbluray=disabled -Dcoreaudio=enabled
  -Dgl=enabled -Dplain-gl=enabled -Dcocoa=disabled -Dgl-cocoa=disabled -Dvideotoolbox-gl=disabled
  -Dswift-build=disabled -Dvulkan=disabled -Diconv=enabled -Dzlib=enabled` (enabled feature list:
  bsd-fstatfs coreaudio darwin ffmpeg gl glob iconv libass libdl libplacebo mac-thread-name posix
  posix-shm zlib).
- **libplacebo**: `-Dauto_features=disabled -Dopengl=enabled -Dgl-proc-addr=enabled -Dvulkan=disabled
  -Dshaderc=disabled -Dglslang=disabled -Dlcms=disabled -Ddovi=disabled -Dlibdovi=disabled
  -Dxxhash=disabled -Dunwind=disabled`, demos/tests off.
- **libass**: autotools `--enable-shared --disable-static --disable-fontconfig --enable-coretext
  --disable-libunibreak --disable-require-system-font-provider` (NASM asm for x86_64).
- **HarfBuzz**: `-Dauto_features=disabled -Dfreetype=enabled`, tests/docs/utilities/introspection off.
- **FreeType**: `-Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled -Dpng=disabled -Dzlib=system
  -Dhvf=disabled` (HVF is auto-enabled by the macOS 27 SDK and weak-links `/usr/lib/libhvf.dylib`,
  which macOS 15 lacks; `check.sh` now fails on any system dependency outside its allowlist).
- **FriBidi**: `-Ddocs=false -Dbin=false -Dtests=false`.

## Patches and post-processing

- **One source patch (task 2.3):** `patches/mpv-0.42.0-drawn-frame-info.patch`, SHA-256
  `175845657c48ee723e1e1ce85d4081b911c5cb90ceab376fa06d10150633c4eb` (pinned in `sources.lock`). The
  `extract` stage verifies the hash and applies it with `patch -p1 -F0 -N` to `src/<arch>/mpv` for every
  architecture after unpacking; a dry run first, and any fuzz, offset, failed, skipped or already-applied
  hunk stops the build. Applied patches are logged in `RUN/logs/patches-applied.tsv`, which `check.sh`
  verifies. No other component is patched. libplacebo's release archive lacks its git submodules; `build.sh` stages the
  pinned glad2, jinja2, markupsafe, fast_float and Vulkan-Headers archives into `3rdparty/` (same
  approach as Homebrew's formula). Vulkan-Headers are required even with `-Dvulkan=disabled` because
  `src/vulkan/stubs.c` includes `libplacebo/vulkan.h`.
- After `lipo`, every dylib id is set to `@rpath/<file>`, absolute prefix references are rewritten to
  `@rpath/<file>` and all `LC_RPATH` entries in dylibs are removed; only the executable carries
  `@executable_path/../Frameworks`.
- Signing: each dylib, then the app, with `codesign --force --options runtime --timestamp=none`
  (Developer ID Application, team FDMSRXXN73); no entitlements, so library validation stays on.

## Known limitations found while building

- **No VideoToolbox→OpenGL zero-copy interop.** mpv 0.42.0 ties its macOS `cocoa` feature to the Swift
  sources, and `video/out/mac/view.swift` references `MetalLayer` (Vulkan-only) unconditionally, so
  `cocoa`+`swift` without Vulkan does not compile. `cocoa` is therefore off, which also removes
  `gl-cocoa` and `videotoolbox-gl`. The render API uses `plain-gl`; VideoToolbox remains usable as a
  copy-back hwdec through FFmpeg. Restoring zero-copy needs a small Swift patch or a MoltenVK/Vulkan
  build (more dependencies, more licenses).
- **Build paths embedded as strings** (not load commands): FFmpeg's configuration string and mpv's
  Meson configuration string contain the run directory; libmpv also has the run's `prefix/etc/mpv`
  compiled in as its global config directory. The probe uses `config=no`. A release build should use a
  neutral build path and an explicit `--sysconfdir`.
- `load-scripts`/`ytdl` options do not exist in this build (scripting compiled out) — desirable for
  the direct-file restrictions in task 3.1.
- Size is not minimized: all FFmpeg decoders and demuxers are on.

## Drawn-frame patch (task 2.3)

Unpatched libmpv 0.42 cannot say which frame a render call drew (task 2.1). The patch adds one render
parameter and changes nothing else: no existing parameter, flag or struct is touched, the client API
version stays 2.6, and a call without the new parameter runs the same code path as before (the only
extra work is storing one `uint64_t` under the lock that is already held).

- `MPV_RENDER_PARAM_DRAWN_FRAME_INFO = 23` (one past `MPV_RENDER_PARAM_D3D11_FBO = 22`), valid for
  `mpv_render_context_render()`, data `mpv_render_drawn_frame_info *`, an output owned by the caller
  (the only render parameter mpv writes to). `#define MPV_RENDER_HAS_DRAWN_FRAME_INFO 1` marks the
  patched header.
- `mpv_render_drawn_frame_info { uint64_t flags; uint64_t frame_id; double pts; }`, flags:
  `FILLED` (always set by a patched library; zero-initialize and test it, because an unpatched libmpv
  silently ignores unknown parameters), `PICTURE` (a video picture was selected; unset = "no picture",
  `frame_id` and `pts` 0), `PTS` (`pts` valid; unset when the picture has no timestamp, i.e.
  `MP_NOPTS_VALUE`, rather than a fake number), `REDRAW` (mpv's own redraw flag), `SAME_PICTURE` (same
  `frame_id` as the previous render call on this context), `SKIPPED` (`MPV_RENDER_PARAM_SKIP_RENDERING`).
- `frame_id` is `vo_frame.frame_id`; `pts` is `frame->current->pts` in seconds on the player timeline
  (`time-pos`); with `rebase-start-time=no` and a plain file it is the container timestamp.

**Why the tag names the drawn frame by construction.** `mpv_render_context_render()` chooses the frame
to draw under `ctx->lock` (take `next_frame`, else re-reference `cur_frame` and mark it redraw, else a
blank dummy). The patch fills the output struct from that same `frame` pointer inside the same critical
section, before the lock is released, and that pointer is what is then passed to the renderer; no other
thread can swap the frame between the read and the draw, because the draw uses the local `frame`, not
the shared fields. So the tag and the pixels come from one object. Redraws report the frame they
re-use (`REDRAW`, and `SAME_PICTURE` with the unchanged `frame_id`). A frame that mpv promotes in
`flip_page()` after its 200 ms timeout (render thread too slow) is drawn for the first time by the next
call through the redraw path: that call reports `REDRAW` but a new `frame_id` without `SAME_PICTURE`,
so the host must judge identity by `frame_id`/`SAME_PICTURE`, not by `REDRAW`. Frames that never reach a
render call at all leave a gap in `frame_id` (gaps also occur on seeks and resets, so a gap alone is
not proof of a drop; mpv's drop counters stay authoritative). "No picture" is reported when the call
draws only the background: before the first frame, after a reset/reconfig dropped the current frame, and
after the video output is torn down (frame IDs restart with a new output, so the previous-ID memory is
cleared then too). With `interpolation=yes` the output can blend neighbouring frames; the tag then names
only the main picture, so interpolation must stay off (mpv's default).

The probe exercises the parameter on a software render context (`DRAWN` receipt lines): before any file
it must report `FILLED` only; with Fixture A loaded paused, the first picture with `PICTURE|PTS`, pts
0 and a nonzero `frame_id`; a second call `REDRAW|SAME_PICTURE` with the same `frame_id`; a call
without the parameter followed by one with it still reports `SAME_PICTURE`. After `stop`, "no picture"
is reported again (informational).

