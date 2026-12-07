# E1 — Licence review of the distributed media stack

*Prepared December 7, 2026 by Claude for the user's decision. Not legal advice; this is an engineering
check against the licence texts. Source material: [`NOTICES-draft.md`](../../../../01_Project/MediaStack/NOTICES-draft.md).*

**Status:** done December 7, 2026. The user took all four recommendations ([§25](../../../decisions.md)),
and the notices, source archive and release steps are in place (see "Implemented" at the end). Inputs: media stack `build/mediastack-20261207-0920` (the one in the U2 candidate),
Release candidate `build/dd-wave5-u2` (executable SHA-256 `6335b332…94ffb5bc`).

## Findings

### 1. libmpv contains no GPL-only code — confirmed
- Build options: `gpl=false`, `cplayer=false`, `libmpv=true`, Lua, JavaScript and Cocoa off;
  `config.h` has `HAVE_GPL 0`.
- Every mpv file that ends up in `libmpv.2.dylib` was listed from the Ninja build (216 compiled sources
  plus 169 project headers they include, 385 files) and classified by its licence header
  ([list](mpv-compiled-files.txt)): **266 LGPL-2.1+, 10 ISC, 2 MIT, 107 without a header, 0 GPL.**
- None of the GPL-only files in mpv's `Copyright` list (ao_jack, ao_oss, dvb, cdda, dvdnav, caca,
  direct3d, vaapi, vdpau, x11, xv) is compiled.
- The 107 header-less files are mpv-era code (filters/, gpu/ra, placebo/, libmpv render paths). mpv's
  `Copyright` says such files are "usually licensed as LGPLv2.1+", and all contributions since the
  relicensing must be LGPLv2.1+. Its caution that `-Dgpl=false` "does not in itself create a LGPLv2.1+
  licence grant" is answered by the file-level check above. **Result: the shipped libmpv is
  LGPL-2.1-or-later.**
- MIT parts compiled in, which need their notice: `misc/codepoint_width.c` (table generated from
  Microsoft Terminal, © Microsoft, MIT) and `osdep/timer-darwin.c` (© 2003-2004 Dan Villiom Podlaski
  Christiansen, MIT). The public headers `client.h` and `render.h` are ISC.

### 2. FFmpeg is LGPL-2.1+ — confirmed
`config.h`: `CONFIG_GPL 0`, `CONFIG_GPLV3 0`, `CONFIG_VERSION3 0`, `CONFIG_NONFREE 0`, no x264 or x265.
The app's self-check reads "LGPL version 2.1 or later" from avformat, avcodec, avutil and swscale at
runtime ([log](3-replaced-adhoc-resign.log)).

### 3. Change notice on the modified libmpv — present, wording fine
Both modified files (`include/mpv/render.h`, `video/out/vo_libmpv.c`) open with "Change notice
(LGPL-2.1 section 2(b)): this file was modified on 2026-12-07 by Luces Umbrarum for the Stills From
Video app…", naming what changed. That meets §2(b) (prominent notices that the files were changed, and
the date). The patch adds no new licence terms.

### 4. Relinking (LGPL §6) — works, tested
The libraries ship as separate `@rpath` dylibs in `Contents/Frameworks`. Tested on a scratch copy of the
U2 candidate with the headless self-check (no window, no `main()`):

| Step | Result |
|---|---|
| Unchanged app | exit 0 ([log](1-baseline.log)) |
| libmpv replaced by a differently signed copy, app not re-signed | **refused**: "different Team IDs" (library validation), exit 134 ([log](2-replaced-no-resign.log)) |
| Same, then `codesign --force --deep -s - "Stills From Video.app"` | exit 0, the replaced `Frameworks/libmpv.2.dylib` is the one loaded, every check passes ([log](3-replaced-adhoc-resign.log)) |

So a user can run their own build of any of these libraries with one documented command. The ad-hoc
re-sign drops the hardened runtime and therefore library validation, and the app is not sandboxed, so
nothing else breaks. Gatekeeper may ask once before opening the re-signed copy. **Recommendation: this
meets the relinking terms if the notice states the command.**

### 5. Gaps to fix before E2 (no decision needed)
1. **The app shows no notices at all today.** No Acknowledgements, Credits or licence files are in the
   bundle. This predates MKV: the existing Swift packages (Sparkle, SDWebImage and its WebP coder with
   libwebp, MarkdownUI, NetworkImage, cmark-gfm) also need their MIT/BSD notices shown.
2. **`build.sh dist` misses some licence texts:** mpv's ISC text (headers) and the two MIT notices
   above, and libplacebo's glad loader (`3rdparty/glad/LICENSE`, Apache-2.0 for the Khronos parts).
   FFmpeg, FreeType (FTL), FriBidi, HarfBuzz, libass, libplacebo, fast_float and mpv's LGPL are there.
3. **The draft notice text** should add the MIT parts of mpv and glad, and fill in the source location
   and the FreeType year (2026).

## Decisions for the user

1. **Where the source is offered (LGPL §6).** *Recommended:* attach `StillsFromVideo-<version>-media-source.tar`
   (the 12 pinned archives from `sources.lock`, the patch, `build.sh`, ~48 MB) to each GitHub Release
   next to the DMG. Offering it from the same place as the download meets the source requirement
   outright, and nothing has to be kept for three years. *Alternative:* a written offer valid three
   years (you must then answer requests).
2. **Where the notices appear in the app.** *Recommended:* a `Credits.rtf` in the standard About window
   (no new UI to build) with the acknowledgements text and the relink command, plus the full licence
   texts in `Contents/Resources/Licenses/`. *Alternative:* a separate Acknowledgements window from the Help
   menu. Either is a UI change, so the exact location is confirmed before it's built.
3. **Relinking method.** *Recommended:* accept the tested one-command re-sign (finding 4) and state it
   in the notice.
4. **Owner for security updates.** *Recommended:* you. Check FFmpeg and mpv security releases at each
   app release, and rebuild by changing the pins in `sources.lock` and running `build.sh`.

After the answers: one task puts the notices and licence files into the bundle, adds the source archive
to the release steps in `docs/RELEASE.md`, fixes `build.sh dist`, and checks it all from a built app.
That closes E1.

## Implemented (December 7, 2026)

| Piece | Where | Checked |
|---|---|---|
| Acknowledgements link in About | AppCitizenshipKit 0.1.3 (`acknowledgementsURL`, default nil); the app passes the bundled page | package tests 5/5; Atlas: About shows the link ([screenshot](atlas-about-panel.png)), clicking it opens the page ([screenshot](atlas-acknowledgements-page.png)) |
| Acknowledgements page | `01_Project/ScreenshotFromVideos/Acknowledgements/Acknowledgements.html`, generated by `scripts/acknowledgements.py` from the stack's licence folder and the package checkouts | 9 media components and 7 packages, 23 licence texts; `--check` passes; bundled in `Contents/Resources` of the Debug build `build/dd-e1` |
| Complete licence texts | `build.sh` stage `licenses` (also called by `dist`): adds glad and mpv's ISC/MIT notices, fails on a missing file | rerun on `build/mediastack-20261207-0920`; the signed dylibs' SHA-256 unchanged |
| Source archive | `01_Project/MediaStack/source-archive.sh` | 50.8 MB tar, every SHA-256 re-checked; refuses to overwrite; `fetch extract` from the archive alone applies the patch with both change notices |
| Release steps | `docs/RELEASE.md` Prepare step 5 and Publish step 1 | read-through |

**Open before E2:** AppCitizenshipKit 0.1.3 is committed in `/Users/sim/ProgrammingProjects/zPackages/AppCitizenshipKit`
but not yet tagged or pushed, so `project.yml` points at the local package with a TEMP comment. After the
push, switch it back to the GitHub URL with `from: "0.1.3"`.
