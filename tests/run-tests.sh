#!/bin/bash
# Runs the WiiPair tests (no hardware needed).
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
clang -fobjc-arc -O2 -Wall -mmacosx-version-min=11.0 -framework Foundation -framework IOBluetooth \
    -o build/test-pairing tests/pairing.m WiiPair.m
build/test-pairing
