#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
echo 'Running isolated behavioral regression tests (not UI acceptance).'
swift test --scratch-path "$ROOT/.build-review" --jobs "${SWIFT_JOBS:-2}" --disable-xctest --enable-swift-testing
if [[ $# -gt 0 ]]; then
  python3 "$ROOT/Scripts/verify_artifact.py" "$1"
fi
echo 'Automated checks completed. UI focus, gestures and Dock visibility require separate acceptance.'
