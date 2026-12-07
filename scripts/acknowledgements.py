#!/usr/bin/env python3
"""Generate the app's Acknowledgements page (decision 25, E1 licence review).

Reads the licence texts the release ships with and writes one self-contained HTML file that the
About panel links to (AppCitizenshipKit `acknowledgementsURL`). The output is committed, so a fresh
checkout builds without running this; rerun it whenever a pin changes.

Usage:
  python3 -I scripts/acknowledgements.py MEDIASTACK_DIST CHECKOUTS [--check]

  MEDIASTACK_DIST  build/mediastack-current (needs licenses/ and sources.lock from build.sh)
  CHECKOUTS        the SourcePackages/checkouts folder of the build being shipped
  --check          do not write; exit 1 if the committed page differs from a fresh generation

Every licence file listed below must exist: a missing one is an error, never a silent omission.
"""
import html
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "01_Project/ScreenshotFromVideos/Acknowledgements/Acknowledgements.html"
RESOLVED = ROOT / "01_Project/ScreenshotFromVideos.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
RELEASES = "https://github.com/Xpycode/ScreenshotFromVideos/releases"

# (display name, sources.lock name, licence summary, licence files under dist/licenses)
MEDIA = [
    ("FFmpeg (libavformat, libavcodec, libavutil, libswscale, libswresample, libavfilter)", "ffmpeg",
     "LGPL-2.1-or-later", ["ffmpeg/LICENSE.md", "ffmpeg/COPYING.LGPLv2.1"]),
    ("mpv (libmpv), modified", "mpv",
     "LGPL-2.1-or-later; client API headers ISC; two files MIT",
     ["mpv/Copyright", "mpv/LICENSE.LGPL", "mpv/NOTICES-permissive.txt"]),
    ("libplacebo", "libplacebo", "LGPL-2.1-or-later", ["libplacebo/LICENSE"]),
    ("glad (OpenGL loader, compiled into libplacebo)", "glad2",
     "MIT; generated code (WTFPL or CC0-1.0) and Apache-2.0", ["libplacebo/3rdparty/glad/LICENSE"]),
    ("fast_float (compiled into libplacebo)", "fast_float", "Apache-2.0 or MIT or BSL-1.0",
     ["libplacebo/3rdparty/fast_float/LICENSE-MIT", "libplacebo/3rdparty/fast_float/LICENSE-APACHE",
      "libplacebo/3rdparty/fast_float/LICENSE-BOOST"]),
    ("GNU FriBidi", "fribidi", "LGPL-2.1-or-later", ["fribidi/COPYING"]),
    ("libass", "libass", "ISC", ["libass/COPYING"]),
    ("HarfBuzz", "harfbuzz", "MIT (\"Old MIT\")", ["harfbuzz/COPYING"]),
    ("FreeType", "freetype", "FreeType License (FTL)", ["freetype/LICENSE.TXT", "freetype/docs/FTL.TXT"]),
]

# (display name, Package.resolved identity, licence summary, licence files under CHECKOUTS)
PACKAGES = [
    ("Sparkle", "sparkle", "MIT, with notices for bundled parts", ["Sparkle/LICENSE"]),
    ("SDWebImage", "sdwebimage", "MIT", ["SDWebImage/LICENSE"]),
    ("SDWebImageWebPCoder", "sdwebimagewebpcoder", "MIT", ["SDWebImageWebPCoder/LICENSE"]),
    ("libwebp (via libwebp-Xcode)", "libwebp-xcode", "BSD-3-Clause, with patent grant",
     ["libwebp-Xcode/libwebp/COPYING", "libwebp-Xcode/libwebp/PATENTS"]),
    ("MarkdownUI", "swift-markdown-ui", "MIT", ["swift-markdown-ui/LICENSE"]),
    ("NetworkImage", "networkimage", "MIT", ["NetworkImage/LICENSE"]),
    ("swift-cmark (cmark-gfm)", "swift-cmark", "BSD-2-Clause and others", ["swift-cmark/COPYING"]),
]

CSS = """
:root { color-scheme: light dark; --fg:#1d1d1f; --muted:#6e6e73; --bg:#fff; --card:#f5f5f7; --line:#d2d2d7; }
@media (prefers-color-scheme: dark) { :root { --fg:#f5f5f7; --muted:#a1a1a6; --bg:#1d1d1f; --card:#2c2c2e; --line:#3a3a3c; } }
body { font: 14px/1.5 -apple-system, BlinkMacSystemFont, sans-serif; color:var(--fg); background:var(--bg);
       max-width: 860px; margin: 2rem auto; padding: 0 1.5rem; }
h1 { font-size: 1.6rem; margin-bottom: .2rem; } h2 { font-size: 1.15rem; margin-top: 2rem; }
.muted { color: var(--muted); }
table { border-collapse: collapse; width: 100%; } th, td { text-align: left; padding: .35rem .5rem; border-bottom: 1px solid var(--line); vertical-align: top; }
th { font-weight: 600; }
code, pre { font: 12px/1.45 ui-monospace, SFMono-Regular, Menlo, monospace; }
pre { background: var(--card); padding: .8rem 1rem; border-radius: 8px; overflow-x: auto; white-space: pre-wrap; }
ol li { margin: .3rem 0; }
details { margin: .4rem 0; } summary { cursor: pointer; font-weight: 600; }
"""


def die(msg):
    sys.exit(f"acknowledgements: {msg}")


def lock_versions(dist):
    lock = dist / "sources.lock"
    if not lock.is_file():
        die(f"missing {lock}")
    versions = {}
    for line in lock.read_text().splitlines():
        if line and not line.startswith("#"):
            cols = line.split("\t")
            if cols[0] != "patch":
                versions[cols[0]] = cols[1]
    return versions


def resolved_versions():
    pins = json.loads(RESOLVED.read_text())["pins"]
    return {p["identity"]: p["state"].get("version") or p["state"].get("revision", "")[:12] for p in pins}


def read(base, rel):
    path = base / rel
    if not path.is_file():
        die(f"missing licence file {path}")
    return path.read_text(errors="replace").rstrip()


def texts(base, files):
    return "".join(
        f"<details><summary>{html.escape(f)}</summary><pre>{html.escape(read(base, f))}</pre></details>\n"
        for f in files
    )


def generate(dist, checkouts):
    lock = lock_versions(dist)
    pins = resolved_versions()
    lic = dist / "licenses"
    e = html.escape
    rows, blocks = [], []
    for name, key, summary, files in MEDIA:
        if key not in lock:
            die(f"{key} not in sources.lock")
        rows.append(f"<tr><td>{e(name)}</td><td>{e(lock[key])}</td><td>{e(summary)}</td></tr>")
        blocks.append(f"<h3>{e(name)} {e(lock[key])}</h3>\n{texts(lic, files)}")
    prow, pblocks = [], []
    for name, key, summary, files in PACKAGES:
        if key not in pins:
            die(f"{key} not in Package.resolved")
        prow.append(f"<tr><td>{e(name)}</td><td>{e(pins[key])}</td><td>{e(summary)}</td></tr>")
        pblocks.append(f"<h3>{e(name)} {e(pins[key])}</h3>\n{texts(checkouts, files)}")
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>Stills From Video: Acknowledgements</title>
<style>{CSS}</style>
</head>
<body>
<h1>Acknowledgements</h1>
<p class="muted">Stills From Video includes the open-source software listed below. Thank you to everyone who builds it.</p>

<h2>Video libraries</h2>
<p>Stills From Video plays and reads MKV files with <strong>libmpv</strong> and <strong>FFmpeg</strong>, which are
licensed under the GNU Lesser General Public License, version 2.1 or later (LGPL). libplacebo and GNU FriBidi are
under the same licence. The included libmpv is <strong>modified</strong>: a small local patch that reports which
video frame was drawn. Each changed file carries a dated notice.</p>
<p><strong>Source code.</strong> The complete corresponding source is attached to each release on GitHub as
<code>StillsFromVideo-&lt;version&gt;-media-source.tar</code>, next to the app's disk image:
<a href="{RELEASES}">{RELEASES}</a>. It holds the exact upstream source archives, the patch and the build script.</p>
<p><strong>Using your own version of a library.</strong> The libraries are separate files in the app, so you can
replace them with versions you have changed and built (arm64, macOS 15 or later, install name
<code>@rpath/&lt;file name&gt;</code>):</p>
<ol>
<li>Quit Stills From Video, then in Finder Control-click the app and choose Show Package Contents.</li>
<li>Replace the library in <code>Contents/Frameworks</code>, for example <code>libmpv.2.dylib</code>.</li>
<li>The app's signature no longer matches, so re-sign it for your Mac in Terminal:<br>
<code>codesign --force --deep -s - "/Applications/Stills From Video.app"</code></li>
<li>Open the app. macOS may ask you to confirm the first time.</li>
</ol>

<table>
<tr><th>Component</th><th>Version</th><th>Licence</th></tr>
{chr(10).join(rows)}
</table>

<p>Portions of this software are copyright © 2026 The FreeType Project (<a href="https://freetype.org">https://freetype.org</a>).
All rights reserved.</p>

<h2>Other components</h2>
<table>
<tr><th>Component</th><th>Version</th><th>Licence</th></tr>
{chr(10).join(prow)}
</table>

<h2>Licence texts</h2>
{chr(10).join(blocks)}
{chr(10).join(pblocks)}
</body>
</html>
"""


def main(argv):
    args = [a for a in argv if not a.startswith("--")]
    if len(args) != 2:
        die(__doc__.strip().split("\n\n")[1])
    dist, checkouts = (pathlib.Path(a).resolve() for a in args)
    page = generate(dist, checkouts)
    if "--check" in argv:
        if not OUT.is_file() or OUT.read_text() != page:
            die(f"{OUT} is out of date; rerun without --check")
        print(f"up to date: {OUT}")
        return
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(page)
    print(f"wrote {OUT} ({len(page.encode())} bytes)")


if __name__ == "__main__":
    main(sys.argv[1:])
