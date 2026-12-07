# Release Runbook — Stills From Video

Release preparation signs and notarizes; it does not publish. Actual release work requires the release gates and authorization recorded in `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/docs/PROJECT_STATE.md` and `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/IMPLEMENTATION_PLAN.md`. Preparing the scripts or passing stub tests does not satisfy artifact or product acceptance.

## Recorded release environment

As recorded on November 14, 2026, this Mac holds the Developer ID certificate `GREGOR MÜLLER (FDMSRXXN73)` and Sparkle `eH6j…` key. The existing notarytool profile is `DiskVerdict`; `NOTARY_PROFILE` may explicitly select another configured profile. These are recorded facts, not a fresh credential inspection. Do not import, replace, or retrieve credentials as routine setup. Local development uses ad-hoc signing because this Mac has no Apple Development certificate.

Preparation needs Python 3, Xcode command-line tools, XcodeGen, the Developer ID identity, the existing notary profile and resolved Sparkle tools. The script discovers Sparkle under the current user's DerivedData; `SPARKLE_BIN` can explicitly select an already resolved tool directory. See `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/docs/sparkle-signing.md` for the public identity.

## Prepare a candidate

1. Set `MARKETING_VERSION` and increment `CURRENT_PROJECT_VERSION` in `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/01_Project/project.yml` only at the plan's version-metadata task. House scheme: 1.0 is 1000, 1.0.1 is 1010, 1.1 is 1100. No version bump is implied by this runbook.
2. From `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos`, run the explicit preparation command after release authorization:

   ```bash
   bash /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/scripts/release.sh
   ```

   An optional version argument asserts the configured version; it never overrides it. The script checks configured bundle and Sparkle identity, regenerates the project, archives and exports, then checks marketing version, build, bundle ID and Sparkle public key in both apps. It verifies the exported code signature, builds a DMG, requires notarization status `Accepted`, staples and validates the ticket, then signs the final DMG with Sparkle and validates signature shape/length.
3. Record the printed unique staging path under `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/build/release-staging/<version>-<build>-<unique>/`. It retains complete producer logs, archives, exported app, DMG and `appcast-item.xml` draft even on failure. An external command's failure stops downstream work and preserves its exit status. Existing build artifacts and previous staging remain intact.
4. Only after all steps succeed, the DMG is promoted to `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/releases/StillsFromVideo-<version>.dmg`. Promotion fails if that name already exists, including a dangling symlink. It does not overwrite accepted artifacts. Resolve an intentional replacement manually after comparing provenance; do not delete older artifacts to make a retry pass. Staging and promoted DMG share the same inode: treat both as immutable signed bytes.
5. **Media stack licences (decision 25).** Before preparing, the owner (the user) checks FFmpeg and mpv for security releases since the pins in `01_Project/MediaStack/sources.lock`; a fix is a new pin plus `build.sh`. After any pin change, regenerate the Acknowledgements page and commit it. Before every release, confirm it is current for the exact build:

   ```bash
   python3 -I /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/scripts/acknowledgements.py \
     /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/build/mediastack-current \
     '<DerivedData of the release build>/SourcePackages/checkouts' --check
   ```

   Then build the LGPL source archive for this version into the staging folder (it re-checks every SHA-256 and never overwrites):

   ```bash
   bash /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/01_Project/MediaStack/source-archive.sh \
     "$(dirname "$(readlink /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/build/mediastack-current)")" \
     <version> '/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/build/release-staging/<version>-<build>-<unique>/'
   ```
6. Complete the pending product and clean-account artifact gates against the exact candidate. Keep the live feed unchanged until public-download verification below passes.

## Publish asset, verify bytes, then publish feed

1. Tag the approved release commit and create the GitHub Release `v<version>` in `Xpycode/ScreenshotFromVideos`, using the corresponding changelog section. Upload the **exact** promoted signed DMG. Its name must match the draft enclosure. Also upload `StillsFromVideo-<version>-media-source.tar` from staging: the app's Acknowledgements promise it on every release, so a release without it is incomplete. Publish the release so that the enclosure URL is publicly downloadable. This step exposes the download; it does not yet advertise an automatic update.
2. Download and verify that public enclosure against the signed local DMG and draft length. Substitute the exact paths printed by preparation:

   ```bash
   bash /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/scripts/verify-release-download.sh \
     '/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/releases/StillsFromVideo-<version>.dmg' \
     '/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/build/release-staging/<version>-<build>-<unique>/appcast-item.xml'
   ```

   Retain the command's output and zero exit status as publication evidence. It follows HTTPS redirects, fails on HTTP errors, and requires the downloaded byte count and SHA-256 to equal the local signed DMG; byte count must also match the draft enclosure. A missing URL, wrong content, mismatched length/hash or any nonzero result **blocks live feed publication**. Diagnose and repeat this verification after correcting the asset. The helper never edits the feed.
3. **Only after verification passes**, insert that staging draft item newest first inside the channel in `/Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/appcast.xml`, review, commit and push to `main`. The live feed is served from that branch. Never publish a feed item before the referenced asset is public and verified.
4. Verify a fresh install on a clean account and the previous version's **Check for Updates…** path, including offered version, signature validation and installation. Record results against the exact asset. These manual/external checks remain open until performed.

## Headless safeguards regression

```bash
bash -n /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/scripts/release.sh
bash /Users/sim/ProgrammingProjects/1-macOS/ScreenshotFromVideos/scripts/tests/run-release-preparation-tests.sh
```

The harness copies scripts/config into unique disposable repositories and stubs build, package, code-signing, Keychain-public-key, notarization, Sparkle-signing and network tools. It never runs preparation against the working repository or accesses real credentials, network or apps. It prints retained fixture/log paths. These checks validate control flow; they do not prove Apple/Sparkle service acceptance or the real downloaded release.
