#!/usr/bin/env python3
"""External release tools only; no network, signing, Keychain or app startup."""
import os, sys, pathlib, plistlib, json
name = pathlib.Path(sys.argv[0]).name
args = sys.argv[1:]
root = pathlib.Path(os.environ['FIXTURE_ROOT'])
mode = os.environ.get('CASE', '')
with (root / 'calls').open('a') as f: f.write(name + ' ' + ' '.join(args) + '\n')
key = 'eH6joIk0G+i5Hur25e/9B4hF3jN8q5lBqXzMxuOfcxw='
def value(flag): return args[args.index(flag)+1]
def app(where, phase):
    p = pathlib.Path(where) / 'Contents/Info.plist'; p.parent.mkdir(parents=True, exist_ok=True)
    d = dict(CFBundleShortVersionString='1.0', CFBundleVersion='1000', CFBundleIdentifier='com.lucesumbrarum.ScreenshotFromVideos', SUPublicEDKey=key)
    for field in ['CFBundleShortVersionString', 'CFBundleVersion', 'CFBundleIdentifier', 'SUPublicEDKey']:
        if mode == phase + '-' + field: d[field] = 'wrong'
    p.write_bytes(plistlib.dumps(d))
if name == 'find': print(root / 'bin')
elif name == 'generate_keys': print(key)
elif name == 'xcodebuild':
    if 'archive' in args:
        app(pathlib.Path(value('-archivePath')) / 'Products/Applications/Stills From Video.app', 'archive')
        if mode == 'archive-fail': print('unfiltered archive stderr', file=sys.stderr); sys.exit(37)
    elif '-exportArchive' in args:
        app(pathlib.Path(value('-exportPath')) / 'Stills From Video.app', 'export')
        if mode == 'export-fail': print('unfiltered export stderr', file=sys.stderr); sys.exit(38)
elif name == 'hdiutil': pathlib.Path(args[-1]).write_bytes(b'signed dmg bytes')
elif name == 'codesign':
    if mode == 'codesign-fail': sys.exit(39)
elif name == 'xcrun':
    if args[0] == 'notarytool':
        if mode == 'notary-fail': sys.exit(40)
        print(json.dumps({'status': 'Invalid' if mode == 'notary-rejected' else 'Accepted'}))
    elif mode == 'staple-fail': sys.exit(41)
elif name == 'sign_update':
    if mode == 'sign-fail': sys.exit(42)
    print('bad' if mode == 'sign-malformed' else 'sparkle:edSignature="' + 'A'*86 + '==" length="' + ('17' if mode == 'sign-length' else '16') + '"')
elif name == 'curl':
    if mode == 'download-missing': sys.exit(22)
    pathlib.Path(value('--output')).write_bytes(b'wrong dmg bytes!' if mode == 'download-wrong' else b'signed dmg bytes')
elif name != 'xcodegen': raise SystemExit('Unexpected stub: ' + name)
