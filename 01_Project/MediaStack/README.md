# MediaStack — bundled libmpv + FFmpeg (direct-MKV task 1.1)

The production media libraries for MKV support: pinned FFmpeg 9.1 and libmpv 0.42.0 with the
drawn-frame patch ([decision 21](../../docs/decisions.md)), plus libmpv's dependencies. **arm64 only**,
minimum macOS 15.0 ([decision 22](../../docs/decisions.md)). Ported from the experiment's recipe in
`scripts/tests/mkv-spike/dependencies/` (left unchanged as evidence).

| File | Purpose |
|---|---|
| `sources.lock` | Every archive (name, version, URL, SHA-256, licence) and the one source patch (file, SHA-256) |
| `patches/mpv-0.42.0-drawn-frame-info.patch` | Adds `MPV_RENDER_PARAM_DRAWN_FRAME_INFO`; both modified files carry a dated change notice (LGPL-2.1 §2(b)) |
| `build.sh RUN [stages]` | Fetch, verify, patch, build, `dist`, sign, `publish` |
| `check.sh RUN [--debug APP] [--release APP] [--baseline APP]` | Static checks, licence/patch facts, app receipt and library-validation control in the Atlas helper, sizes |
| `module/module.modulemap`, `module/MediaStackC.h` | The `MediaStackC` Swift module (libmpv client/render/render_gl, libavformat, libavcodec, libavutil, libswscale) |
| `Debug.entitlements` | Debug-only `com.apple.security.cs.disable-library-validation` (see below) |
| `NOTICES-draft.md` | Draft acknowledgements and licence obligations for review E1 |

App-side files: `ScreenshotFromVideos/Core/MediaStack/MediaStackSelfCheck.c` (headless self-check) and
`MediaStackVersion.swift` (versions; keeps `import MediaStackC` compiled).

## Rebuild

```bash
cd /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos
run="$PWD/build/mediastack-$(date +%Y%m%d-%H%M)"
bash 01_Project/MediaStack/build.sh "$run"     # ~3 min on M1 Max; network for fetch
bash 01_Project/MediaStack/check.sh "$run"     # static part; exit 0 = pass
```

`build.sh` ends with `publish`, which points `build/mediastack-current` at `RUN/dist`. That symlink is
what the Xcode project links, embeds and reads headers from (`MEDIASTACK_DIR`). Everything under
`build/` is git-ignored, so a fresh checkout must run `build.sh` before building the app.
`MEDIASTACK_DOWNLOAD_CACHE=DIR` reuses already downloaded archives (the lock's hashes still decide).

Host tools: Xcode clang and Homebrew `meson ninja pkgconf nasm`. Signing uses the first
"Developer ID Application … (FDMSRXXN73)" identity in the keychain (`SIGN_ID` overrides). Xcode
re-signs every dylib when it embeds them (ad hoc in local Debug, Developer ID in Release), preserving
the hardened-runtime flag set here.

**Shipped set (12 dylibs, `Contents/Frameworks`):** libmpv.2, libavformat.63, libavcodec.63,
libavutil.61, libswscale.10, libavfilter.12, libswresample.7, libplacebo.387, libass.9,
libfreetype.6, libharfbuzz.0, libfribidi.0. The app links the first five; the rest are libmpv's
closure. `project.yml` lists them by name, so if a rebuild changes a file name (a major version), update
the list there; `check.sh` fails when the app and `dist` differ.

## What changed from the spike recipe

- **arm64 only.** No x86_64 build, `lipo` or Rosetta path.
- **Neutral build path.** FFmpeg's configuration string, mpv's Meson option string and mpv's global
  config directory are compiled into the libraries; the spike's carried `/Users/<name>/…/run-…`. Every
  configure step now sees only `--prefix=/opt/sfv-mediastack` (a label; nothing is installed there) and
  files are installed with `DESTDIR=RUN/stage`; pkg-config finds them through `PKG_CONFIG_SYSROOT_DIR`.
  Meson builds are native with flags from the environment, so no cross-file path is recorded either.
  `check.sh` fails if any shipped dylib contains `/Users/`, `/opt/homebrew`, `/usr/local/`,
  `/private/tmp/` or the repo/run path.
- **Explicit `--sysconfdir=/var/empty`.** libmpv's compiled-in global config dir is `/var/empty/mpv`:
  root-owned and always empty on macOS, so no file can appear there without root. libmpv loads no
  config by default anyway, and the player (task 2.2) also sets `config=no`.
- **Dated change notice** at the top of both patched files (`include/mpv/render.h`,
  `video/out/vo_libmpv.c`), inside the patch, so the patched source carries it. The code hunks are the
  spike's, byte for byte. New patch SHA-256: see `sources.lock`.
- `dist` also writes `MANIFEST.tsv`, copies the licence texts to `dist/licenses/`, and copies
  `sources.lock` and the patch next to the libraries.

Unchanged from the spike: versions and archive hashes, `-Dgpl=false`, FFmpeg without GPL, version3 or
nonfree (`check.sh` reads `config.h` and mpv's `HAVE_GPL 0`), all features disabled unless listed,
FreeType `hvf` off (macOS 15 lacks `libhvf`), mpv `cocoa` off (OpenGL render API, VideoToolbox
copy-back), all FFmpeg decoders and demuxers on (size not minimized).

## Xcode integration (`01_Project/project.yml`)

- Project: `ARCHS = arm64`.
- Target: 12 `framework:` dependencies on `../build/mediastack-current/lib/*.dylib`, `embed: true`,
  `codeSign: true`, `link: true` only for the five MediaStackC libraries.
  `MEDIASTACK_DIR = $(SRCROOT)/../build/mediastack-current`, `SYSTEM_HEADER_SEARCH_PATHS` (third-party
  header warnings stay quiet), `LIBRARY_SEARCH_PATHS`, `SWIFT_INCLUDE_PATHS = $(SRCROOT)/MediaStack/module`,
  `LD_RUNPATH_SEARCH_PATHS` includes `@executable_path/../Frameworks`.
- Debug: `CODE_SIGN_ENTITLEMENTS = MediaStack/Debug.entitlements`.
- Release: `CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO`, so a Release build carries no entitlements at all
  (no `get-task-allow`), exactly what ships.
- Swift: `import MediaStackC`.

## Debug builds and library validation

**Choice: a Debug-only entitlements file** (`Debug.entitlements`,
`com.apple.security.cs.disable-library-validation`), not Developer ID signing for Debug.

- On this Mac, Debug builds are ad hoc (`CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="-"
  DEVELOPMENT_TEAM="" PROVISIONING_PROFILE_SPECIFIER=""`): no Team ID on the app or the dylibs.
- Xcode currently signs ad-hoc builds **without** the hardened-runtime flag (Debug app shows
  `flags=0x2(adhoc)`), so library validation does not run there today and the entitlement is inert.
  Measured in the Atlas helper (`RUN/evidence/debug-runtime-experiment/`): the same Debug app re-signed
  ad hoc **with** hardened runtime loads the stack only with this entitlement; without it, dyld refuses
  even Xcode's own `Stills From Video.debug.dylib` ("mapping process and mapped file (non-platform)
  have different Team IDs"). So the entitlement keeps Debug working if Xcode or a flag turns the
  runtime on for ad-hoc builds.
- On a Mac with an Apple Development certificate, Xcode signs the app and the embedded dylibs with the
  same team, so library validation passes with or without the entitlement.
- Rejected, Developer ID for Debug: it needs the Developer ID private key on every development Mac
  (the other Mac builds with Apple Development), produces Developer-ID-signed debug builds with
  `get-task-allow`, and diverges from release.sh's automatic archive signing.
- Release is untouched: no entitlements file, hardened runtime on, library validation on.
  `check.sh --release` fails on `disable-library-validation`, `allow-dyld-environment-variables`,
  `allow-unsigned-executable-memory` or `get-task-allow`, and proves the refusal with a negative control.

## Building the app locally

From `01_Project` (after `xcodegen generate`):

```bash
# Debug, ad hoc
xcodebuild -scheme ScreenshotFromVideos -configuration Debug -derivedDataPath ../build/dd-1.1-debug \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="-" DEVELOPMENT_TEAM="" PROVISIONING_PROFILE_SPECIFIER="" build
# Release, Developer ID (this Mac has no Apple Development certificate)
xcodebuild -scheme ScreenshotFromVideos -configuration Release -derivedDataPath ../build/dd-1.1 \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM=FDMSRXXN73 \
  PROVISIONING_PROFILE_SPECIFIER="" build
```

The same Release overrides work for `xcodebuild archive`. `scripts/release.sh` (automatic signing,
developer-id export) is unchanged; Xcode's export re-signs the embedded dylibs with Developer ID.

## Headless self-check and `check.sh` with an app

`MediaStackSelfCheck.c` is a constructor in the app executable. It runs only when
`SFV_MEDIASTACK_SELFCHECK=1`, after dyld has loaded every library and before `main()`, so no
NSApplication, SwiftUI or Sparkle starts. It prints FFmpeg and libmpv versions and licences, opens
libmpv (no config, no audio device, no file), calls one software render with the drawn-frame parameter
(a patched libmpv answers `FILLED`), lists which image each FFmpeg/libmpv entry point came from and
every loaded image, then `_exit`s. Without the variable it returns immediately.

```bash
bash 01_Project/MediaStack/check.sh "$run" \
  --debug   "build/dd-1.1-debug/Build/Products/Debug/Stills From Video.app" \
  --release "build/dd-1.1/Build/Products/Release/Stills From Video.app" \
  --baseline "build/export/Stills From Video.app"
```

App checks never launch anything locally. Each app is zipped, copied into the Atlas helper with
`atlas environment` (task `mediastack-1.1`), unzipped there and its executable run as a finite
`atlas run` command; the extracted copy is deleted and the copy rolled back afterwards. The Release
negative control re-signs `libass.9.dylib` ad hoc in a copy and expects dyld's library-validation
refusal. `CHECK_EVIDENCE=DIR` keeps a second run's evidence apart (for example an archive's app).

## Results on December 7, 2026 (run `build/mediastack-20261207-0920`)

- `check.sh` with Debug, Release build and the 1.0 baseline: 308 PASS, 0 FAIL; with the Release
  archive's app: 192 PASS, 0 FAIL.
- Receipts (Debug, Release, archive): `libmpv="mpv v0.42.0" client_api=2.6`, `ffmpeg="9.1"
  libavformat=63.16.100`, licences "LGPL version 2.1 or later", every media dylib loaded once from the
  app's own `Contents/Frameworks`.
- Negative control (Release build and archive): SIGABRT, "not valid for use in process: mapping process
  and mapped file (non-platform) have different Team IDs".
- Compressed size (`ditto` zip): media dylibs 11.0 MiB; Release archive app 16.9 MiB (arm64); 1.0
  export app 7.0 MiB (universal); 1.0 DMG 7.3 MiB (7,662,843 bytes). No 1.1 build exists locally or on
  GitHub (latest release is 1.0), so 1.0 is the comparison.

## Known limitations (from the spike, unchanged)

- No VideoToolbox→OpenGL zero-copy: mpv 0.42's `cocoa` needs its Swift sources, which reference
  Metal/Vulkan, so the render API is plain OpenGL with VideoToolbox copy-back.
- Scripting is compiled out (`load-scripts`, `ytdl` do not exist), which suits the direct-file
  lockdown in task 2.2.
- Sparkle.framework stays universal (prebuilt by the package); only the app and the media stack are
  arm64-only.
- Not size-minimized: all FFmpeg decoders/demuxers/filters are built.
