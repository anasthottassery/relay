#!/bin/bash
# Read-only inventory. This never copies files to HAL, starts audio or changes routing.
set -euo pipefail
cd "$(dirname "$0")/.build"
BUNDLE=RelayVirtualOutput.driver
python3 - <<'PY'
from pathlib import Path
import plistlib
base = Path('RelayVirtualOutput.driver')
expected = {
    'Contents', 'Contents/MacOS', 'Contents/Resources', 'Contents/_CodeSignature',
    'Contents/Info.plist', 'Contents/MacOS/RelayVirtualOutput',
    'Contents/Resources/APPLE-SAMPLE-LICENSE.txt', 'Contents/_CodeSignature/CodeResources'
}
paths = set(base.rglob('*'))
if base.is_symlink() or any(p.is_symlink() for p in paths) or {p.relative_to(base).as_posix() for p in paths} != expected:
    raise SystemExit('Unexpected bundle contents. Review the build directory before proceeding.')
info = plistlib.loads((base/'Contents/Info.plist').read_bytes())
if info.get('CFBundleIdentifier') != 'mdat.Relay.VirtualOutput.prototype' or info.get('CFBundleExecutable') != 'RelayVirtualOutput':
    raise SystemExit('Incorrect driver identity.')
print('Local driver inventory for', info['CFBundleIdentifier'])
PY
codesign --verify --deep --strict "$BUNDLE"
codesign --verify --strict -R="$(cat probe-requirement.txt)" relay-output-probe
shasum -a 256 -c SHA256SUMS
target="/Library/Audio/Plug-Ins/HAL/$BUNDLE"
if [[ -e "$target" || -L "$target" ]]; then
    echo "An item already exists at $target. Do not overwrite it."
else
    echo "Proposed system destination is currently empty: $target"
fi
