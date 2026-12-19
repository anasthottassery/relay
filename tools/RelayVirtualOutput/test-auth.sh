#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD="$ROOT/.build/auth-tests"
mkdir -p "$BUILD"
COMMON=(-std=c11 -O2 -Wall -Wextra -Werror -mmacosx-version-min=14.0 -I"$ROOT/Shared")
for variant in 1 2; do
    xcrun clang "${COMMON[@]}" -DRELAY_AUTH_FIXTURE_VARIANT="$variant" "$ROOT/Tests/AuthFixture.c" -o "$BUILD/fixture-$variant"
    codesign --force --sign - --identifier mdat.Relay.VirtualOutputProbe "$BUILD/fixture-$variant"
done
codesign -d --verbose=4 "$BUILD/fixture-1" 2> "$BUILD/fixture-signature.txt"
python3 - "$BUILD" <<'PY'
import json, pathlib, re, sys
build = pathlib.Path(sys.argv[1])
match = re.search(r'^CDHash=([0-9a-fA-F]{40})$', (build/'fixture-signature.txt').read_text(), re.M)
if not match: raise SystemExit('Missing fixture hash')
requirement = 'identifier "mdat.Relay.VirtualOutputProbe" and cdhash H"' + match[1] + '"'
(build/'RelayProbeRequirement.h').write_text('#define RELAY_PROBE_REQUIREMENT ' + json.dumps(requirement) + '\n')
PY
xcrun clang "${COMMON[@]}" -I"$BUILD" "$ROOT/Tests/AuthTests.c" "$ROOT/Driver/RelayVirtualOutputClientAuth.c" \
    -framework CoreFoundation -framework Security -framework SystemConfiguration -o "$BUILD/auth-tests"
"$BUILD/auth-tests" "$BUILD/fixture-1" "$BUILD/fixture-2"
