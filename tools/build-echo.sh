#!/bin/sh
set -eu
mkdir -p zig-out/bin
cc -O2 -Wall -Wextra -c examples/net.c -o zig-out/net.o
zig build-exe zig-out/net.o -lc -lssl -lcrypto -O ReleaseFast --dep websocket -Mroot=examples/echo.zig -Mwebsocket=src/root.zig -femit-bin=zig-out/bin/echo
