#!/bin/bash
# Build just the packet, playout and render code from two local revisions.
# No checkout, branch switch, working-tree mutation or device installation.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 2 && ( $# != 3 || ${3:-} != --video-tails ) ]]; then
    echo "Usage: bash scripts/compare-playout-revisions.sh <older> <newer> [--video-tails]" >&2
    exit 64
fi
mode=${3:-}
mkdir -p .build
work=$(mktemp -d .build/playout-comparison.XXXXXXXX)
echo "Local results in $work"
compare_side() {
    local side=$1 revision src file
    revision=$(git rev-parse --verify --end-of-options "$2^{commit}")
    git merge-base --is-ancestor "$revision" HEAD
    src="$work/$side"
    mkdir "$src"
    for file in AudioFormat ClockDiscipline DeadlinePlayout LiveMediaBuffering MediaDatagram \
                Packet PartialPCM PCMRepairs PCMRenderRing; do
        git show "$revision:RelayCore/Sources/RelayCore/Relay$file.swift" > "$src/Relay$file.swift"
    done
    if git cat-file -e "$revision:RelayCore/Sources/RelayCore/RelayCompactPCM.swift" 2>/dev/null; then
        git show "$revision:RelayCore/Sources/RelayCore/RelayCompactPCM.swift" > "$src/RelayCompactPCM.swift"
    fi
    echo "$side $revision"
    local flag=RELAY_BASELINE_REPLAY
    if [[ $mode == --video-tails ]]; then flag=RELAY_VIDEO_REPLAY; fi
    swiftc -O -D "$flag" -parse-as-library -package-name RelayCore "$src"/*.swift \
        scripts/replay-playout.swift -o "$src/replay"
    "$src/replay" | tee "$src/result.txt"
}
compare_side A "$1"
compare_side B "$2"
diff -u "$work/A/result.txt" "$work/B/result.txt"
echo "Matched all render and timing digests."
