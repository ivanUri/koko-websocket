#!/bin/sh
set -eu
rm -f zig-out/autobahn-client/index.json
wstest -m fuzzingserver -u 0 -s tools/fuzzingserver.json &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
sleep 3
kill -0 "$pid"
i=1
while [ "$i" -le 301 ]; do
    # Some cases intentionally trigger a protocol error. Judge the full report.
    zig-out/bin/echo test-client 17904 "/runCase?case=$i&agent=koko" || {
        [ "$?" -eq 1 ] || exit 1
        kill -0 "$pid"
    }
    i=$((i+1))
done
zig-out/bin/echo test-client 17904 "/updateReports?agent=koko"
python3 tools/check-report.py zig-out/autobahn-client
