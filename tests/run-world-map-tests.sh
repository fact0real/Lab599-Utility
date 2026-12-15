#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build validation
clang -O1 -g -Wall -Wextra -Werror -Wno-unused-parameter -fobjc-arc -mmacosx-version-min=12.0 \
 -framework Cocoa -IHeaders -ISources tests/WorldMapTests.m Sources/TX500WorldMapView.m -o build/WorldMapTests
./build/WorldMapTests
