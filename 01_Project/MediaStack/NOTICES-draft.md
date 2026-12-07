# Media stack notices — DRAFT for licence review E1

**Status: draft, not a licence decision.** Prepared with task 1.1 so review E1 has the material in one
place. Nothing here has been approved; the obligations listed are what E1 must confirm or reject.
Licence texts for the built revisions are copied by `build.sh dist` into
`build/mediastack-current/licenses/`.

## Components shipped in `Contents/Frameworks` (arm64, separate replaceable dylibs)

| Component | Version | Dylibs | Licence (as built) | Modified? |
|---|---|---|---|---|
| FFmpeg | 9.1 | libavformat.63, libavcodec.63, libavutil.61, libswscale.10, libswresample.7, libavfilter.12 | LGPL-2.1-or-later (no `--enable-gpl`, `--enable-version3` or `--enable-nonfree`; `config.h` CONFIG_GPL/VERSION3/NONFREE 0; runtime licence strings "LGPL version 2.1 or later") | No |
| mpv (libmpv) | 0.42.0, client API 2.6 | libmpv.2 | LGPL-2.1-or-later as configured (`-Dgpl=false`, `HAVE_GPL 0`); public headers ISC | **Yes**: `patches/mpv-0.42.0-drawn-frame-info.patch`, dated 2026-12-07 |
| libplacebo | 7.387.0 | libplacebo.387 | LGPL-2.1-or-later; compiled in: glad-generated GL loader (`(WTFPL OR CC0-1.0) AND Apache-2.0`), fast_float 9.0.0 (`Apache-2.0 OR MIT OR BSL-1.0`) | No |
| libass | 0.17.5 | libass.9 | ISC | No |
| FreeType | 2.15.0 | libfreetype.6 | FTL (chosen of FTL / GPL-2.0); gzip module zlib licence; BDF/PCF parts X11-style | No |
| HarfBuzz | 15.2.0 | libharfbuzz.0 | "Old MIT" | No |
| GNU FriBidi | 1.0.18 | libfribidi.0 | LGPL-2.1-or-later | No |

Build-time only (not shipped): glad2 2.0.8 (MIT), jinja2 3.1.6 and markupsafe 3.0.4 (BSD-3-Clause),
Vulkan-Headers 1.4.363.0 (`Apache-2.0 OR MIT`).

## Proposed acknowledgements text (About / Acknowledgements)

> Stills From Video plays and reads MKV files with libmpv and FFmpeg, which are licensed under the
> GNU Lesser General Public License, version 2.1 or later. The included libmpv is modified (a
> local patch that reports which video frame was drawn); the patch and the corresponding source code
> are available at <LOCATION TO BE DECIDED IN E1>. You may replace these libraries, which ship as
> separate files in the app's Frameworks folder, with your own modified versions.
>
> This software also includes libplacebo and GNU FriBidi (LGPL-2.1-or-later), libass (ISC),
> HarfBuzz (MIT), and fast_float (MIT / Apache-2.0 / BSL-1.0).
>
> Portions of this software are copyright © <year> The FreeType Project (https://freetype.org).
> All rights reserved.

(The FreeType sentence is the FTL's required credit, verbatim apart from the year placeholder.)

## Obligations for E1 to confirm

1. **Modified libmpv, LGPL-2.1 §2(b):** both modified files carry a prominent dated notice
   (`include/mpv/render.h`, `video/out/vo_libmpv.c`, "modified on 2026-12-07 by Luces Umbrarum"). Done in
   the patch; E1 confirms the wording.
2. **Corresponding source (§6):** the exact archives in `sources.lock` plus the patch and
   `build.sh`. Decide: ship alongside the release (GitHub release asset) or a written offer.
3. **mpv file-level review:** mpv's `Copyright` says `-Dgpl=false` alone does not create an LGPL grant
   and files carry their own headers. Review the compiled source list (Ninja targets in
   `RUN/build/mpv`) under `-Dgpl=false`.
4. **Licence texts in the app:** LGPL-2.1 text, ISC, MIT, FTL credit, Apache-2.0 for the glad/fast_float
   parts as applicable. Decide where (Acknowledgements window, bundled text file, website).
5. **Relinking:** the libraries are separate `@rpath` dylibs in `Contents/Frameworks`. Replacing one
   breaks the app's signature and Release enforces library validation, so a user must re-sign the app
   (for example ad hoc) to run a replaced library. E1 decides whether that meets the relinking terms.
6. **Security updates:** name an owner for FFmpeg/libmpv security releases and the rebuild path
   (`build.sh` with new pins in `sources.lock`).
