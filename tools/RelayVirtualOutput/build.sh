#!/bin/bash
# Local prototype only. Never installs a HAL driver or changes an output route.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD="$ROOT/.build"
BUNDLE="$BUILD/RelayVirtualOutput.driver"
mkdir -p "$BUILD" "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
COMMON=(-std=c11 -O2 -Wall -Wextra -Werror -mmacosx-version-min=14.0 -I"$ROOT/Shared")
xcrun clang "${COMMON[@]}" "$ROOT/Probe/main.c" -framework CoreAudio -framework CoreFoundation -lm -o "$BUILD/relay-output-probe"
codesign --force --sign - --identifier mdat.Relay.VirtualOutputProbe "$BUILD/relay-output-probe"
codesign -d --verbose=4 "$BUILD/relay-output-probe" 2> "$BUILD/probe-signature.txt"
python3 - "$BUILD" <<'PY'
import json, pathlib, re, sys
build = pathlib.Path(sys.argv[1])
match = re.search(r'^CDHash=([0-9a-fA-F]{40})$', (build/'probe-signature.txt').read_text(), re.M)
if not match:
    raise SystemExit('Cannot determine the exact signed probe hash; refusing an unrestricted driver build.')
requirement = 'identifier "mdat.Relay.VirtualOutputProbe" and cdhash H"' + match[1] + '"'
(build/'RelayProbeRequirement.h').write_text('#define RELAY_PROBE_REQUIREMENT ' + json.dumps(requirement) + '\n')
(build/'probe-requirement.txt').write_text(requirement + '\n')
PY
xcrun clang "${COMMON[@]}" -I"$BUILD" -fvisibility=hidden -bundle \
    "$ROOT/Driver/RelayVirtualOutput.c" "$ROOT/Driver/RelayVirtualOutputClientAuth.c" \
    -framework CoreAudio -framework CoreFoundation -framework Security -framework SystemConfiguration \
    -o "$BUNDLE/Contents/MacOS/RelayVirtualOutput"
cp "$ROOT/Driver/Info.plist" "$BUNDLE/Contents/Info.plist"
cp "$ROOT/APPLE-SAMPLE-LICENSE.txt" "$BUNDLE/Contents/Resources/APPLE-SAMPLE-LICENSE.txt"
plutil -lint "$BUNDLE/Contents/Info.plist"
codesign --force --sign - "$BUNDLE"
codesign --verify --deep --strict "$BUNDLE"
codesign --verify --strict "$BUILD/relay-output-probe"
"$ROOT/test-auth.sh"
"$ROOT/test-driver.sh"
xcrun clang "${COMMON[@]}" "$ROOT/Tests/BundleTests.c" -framework CoreFoundation -lm -o "$BUILD/bundle-tests"
# Keep expected failure messages and simulated route changes out of the live console.
if ! "$BUILD/bundle-tests" "$BUNDLE" "$BUILD/relay-output-probe" > "$BUILD/bundle-tests.log" 2>&1; then
    cat "$BUILD/bundle-tests.log" >&2
    exit 1
fi
tail -n 1 "$BUILD/bundle-tests.log"
(
    cd "$BUILD"
    shasum -a 256 RelayVirtualOutput.driver/Contents/{Info.plist,MacOS/RelayVirtualOutput,Resources/APPLE-SAMPLE-LICENSE.txt,_CodeSignature/CodeResources} relay-output-probe > SHA256SUMS
)
"$ROOT/review.sh"
printf 'Built and tested locally. No driver was installed.\nDriver: %s\nProbe: %s\n' "$BUNDLE" "$BUILD/relay-output-probe"
