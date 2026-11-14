#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
exec python3 scripts/tests/release-fixtures/test_release.py
