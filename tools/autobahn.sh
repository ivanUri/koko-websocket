#!/bin/sh
set -eu
zig-out/bin/echo server 17903 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
sleep 1
kill -0 "$pid"
rm -f zig-out/autobahn/index.json
wstest -m fuzzingclient -s tools/fuzzingclient.json
python3 tools/check-report.py
