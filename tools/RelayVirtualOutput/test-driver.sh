#!/bin/bash
# Exercise the driver interface directly, without asking Core Audio to load it.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
FLAGS=(-std=c11 -O2 -Wall -Wextra -Werror -mmacosx-version-min=14.0 -IShared)
if [[ "${1:-}" == --sanitize ]]; then
    FLAGS+=(-g -O1 -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer)
fi
xcrun clang "${FLAGS[@]}" Tests/DriverTests.c Driver/RelayVirtualOutput.c \
    -framework CoreAudio -framework CoreFoundation -lm -o .build/driver-tests
.build/driver-tests
