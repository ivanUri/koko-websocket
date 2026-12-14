#!/bin/sh
set -eu
mkdir -p zig-out/bin
zig build-exe -O ReleaseFast --dep websocket -Mroot=tools/bench.zig -Mwebsocket=src/root.zig -femit-bin=zig-out/bin/bench
zig-out/bin/bench 2>&1
