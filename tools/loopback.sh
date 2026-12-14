#!/bin/sh
set -eu
bin=zig-out/bin/echo
tmp=$(mktemp -d)
pid=
cleanup() {
    if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; wait "$pid" || true; fi
    rm -rf "$tmp"
}
trap cleanup EXIT
"$bin" server 17901 &
pid=$!
sleep 1
kill -0 "$pid"
"$bin" client 17901
kill "$pid"
wait "$pid" || true
pid=
for name in localhost other; do
    openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=$name" \
        -addext "subjectAltName=DNS:$name" -keyout "$tmp/$name.key" -out "$tmp/$name.pem" 2>/dev/null
done
"$bin" server 17902 "$tmp/localhost.pem" "$tmp/localhost.key" &
pid=$!
sleep 1
kill -0 "$pid"
"$bin" client 17902 "$tmp/localhost.pem"
if "$bin" client 17902 "$tmp/other.pem"; then exit 1; fi
"$bin" client 17902 "$tmp/localhost.pem"
echo 'WS and WSS echo passed, untrusted certificate rejected'
