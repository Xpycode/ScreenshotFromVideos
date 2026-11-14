#!/usr/bin/env python3
"""Fail-closed release metadata checks. Never reads private keys or publishes."""
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import sys
import xml.etree.ElementTree as ET

BUNDLE = 'com.lucesumbrarum.ScreenshotFromVideos'
KEY = 'eH6joIk0G+i5Hur25e/9B4hF3jN8q5lBqXzMxuOfcxw='
NS = 'http://www.andymatuschak.org/xml-namespaces/sparkle'

def require(condition, message):
    if not condition:
        raise ValueError(message)

def draft(path):
    return ET.fromstring('<rss xmlns:sparkle="' + NS + '">' + Path(path).read_text() + '</rss>').find('item/enclosure')

def main():
    mode, *args = sys.argv[1:]
    if mode == 'config':
        text = Path(args[0]).read_text()
        result = []
        for field in ['MARKETING_VERSION', 'CURRENT_PROJECT_VERSION', 'PRODUCT_BUNDLE_IDENTIFIER', 'SUPublicEDKey']:
            values = re.findall(r'^\s*' + field + r':\s*([^\n]+)', text, re.M)
            require(len(values) == 1, 'Expected exactly one configured ' + field)
            result.append(values[0].strip().strip('"\''))
        version, build, bundle, key = result
        require(re.fullmatch(r'[0-9]+(?:\.[0-9]+)*', version), 'Invalid marketing version')
        require(re.fullmatch(r'[0-9]+', build), 'Invalid build number')
        require(bundle == BUNDLE and key == KEY, 'Configured bundle/Sparkle identity mismatch')
        require(not args[1] or args[1] == version, 'Version argument does not match configured marketing version')
        print(version + ' ' + build)
    elif mode == 'app':
        with Path(args[0], 'Contents/Info.plist').open('rb') as f:
            info = plistlib.load(f)
        expected = dict(CFBundleShortVersionString=args[1], CFBundleVersion=args[2], CFBundleIdentifier=BUNDLE, SUPublicEDKey=KEY)
        for key, value in expected.items():
            require(info.get(key) == value, str(args[0]) + ': mismatch for ' + key)
    elif mode == 'notary':
        require(json.loads(Path(args[0]).read_text()).get('status') == 'Accepted', 'Notarization was not Accepted')
    elif mode == 'signature':
        signature = Path(args[0]).read_text().strip()
        match = re.fullmatch(r'sparkle:edSignature="([A-Za-z0-9+/]+={0,2})"\s+length="([0-9]+)"', signature)
        require(match is not None, 'Malformed Sparkle signature output')
        require(len(base64.b64decode(match[1], validate=True)) == 64, 'Invalid Ed25519 signature size')
        require(int(match[2]) == Path(args[1]).stat().st_size, 'Signed length differs from DMG length')
    elif mode == 'promote':
        # Atomic exclusive publication on this filesystem: existing files or symlinks fail.
        # Staging and releases are both under the repo; cross-device failure is safe.
        os.link(args[0], args[1])
    elif mode == 'url':
        enclosure = draft(args[0]); require(enclosure is not None, 'Missing enclosure')
        url = enclosure.get('url', '')
        require(url.startswith('https://github.com/Xpycode/ScreenshotFromVideos/releases/download/'), 'Unexpected public asset URL')
        print(url)
    elif mode == 'download':
        local, downloaded, item = map(Path, args)
        enclosure = draft(item); require(enclosure is not None, 'Missing enclosure')
        expected = int(enclosure.get('length', '-1'))
        require(expected > 0 and local.stat().st_size == downloaded.stat().st_size == expected, 'Public download byte count mismatch')
        def digest(path):
            with path.open('rb') as f:
                hash_value = hashlib.sha256()
                for chunk in iter(lambda: f.read(1024 * 1024), b''):
                    hash_value.update(chunk)
                return hash_value.hexdigest()
        require(digest(local) == digest(downloaded), 'Public download SHA-256 mismatch')
        print('Verified public asset: length=' + str(expected) + ' sha256=' + digest(local))
    else:
        raise ValueError('Unknown mode')

if __name__ == '__main__':
    try:
        main()
    except (ValueError, OSError, KeyError, ET.ParseError) as error:
        print('Release verification failed: ' + str(error), file=sys.stderr)
        sys.exit(1)
