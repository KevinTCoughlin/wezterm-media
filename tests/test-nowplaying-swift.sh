#!/bin/bash
# Tests for helpers/nowplaying.swift watch mode on macOS.
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "skipping Swift helper tests on non-macOS"
    exit 0
fi

ROOT="$(cd "${1:-.}" && pwd)"
readonly ROOT
readonly HELPER="$ROOT/helpers/nowplaying"
WORK="$(mktemp -d)"
readonly WORK
pids=()
cleanup() {
    local p
    for p in "${pids[@]:-}"; do
        [[ -n "$p" ]] && kill "$p" 2>/dev/null || :
    done
    rm -rf "$WORK"
}
trap cleanup EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

wait_for_file() {
    local path="$1"
    for _ in $(seq 1 120); do
        [[ -s "$path" ]] && return 0
        sleep 0.1
    done
    return 1
}

wait_for_exit() {
    local pid="$1"
    for _ in $(seq 1 60); do
        kill -0 "$pid" 2>/dev/null || return 0
        sleep 0.1
    done
    return 1
}

# Custom cache_dir that does not exist yet: watch mode must create it with
# mode 0700 and write the cache file rather than exiting silently on ENOENT.
out="$WORK/missing/nested/nowplaying.out"
hb="$WORK/missing/nested/nowplaying.heartbeat"
"$HELPER" --watch "$out" "$hb" 0.25 &
pid=$!
pids+=("$pid")

wait_for_file "$out" || fail "watcher did not create output in missing directory"
dir_mode="$(stat -f '%Lp' "$(dirname "$out")")"
[[ "$dir_mode" == "700" ]] || fail "created cache dir mode was $dir_mode, expected 700"
head -1 "$out" | grep -Eq '^[0-9]+$' || fail "invalid timestamp in $out"
[[ -e "$hb" ]] || fail "watcher did not create missing heartbeat file"

# Expiring the heartbeat must stop the watcher and remove its output.
touch -t 200001010000 "$hb"
wait_for_exit "$pid" || fail "watcher did not exit after stale heartbeat"
[[ ! -e "$out" ]] || fail "watcher left output behind after exit"

# A non-finite interval ("inf") must fall back to 1s instead of sleeping forever.
out_inf="$WORK/inf/nowplaying.out"
hb_inf="$WORK/inf/nowplaying.heartbeat"
"$HELPER" --watch "$out_inf" "$hb_inf" inf &
pid_inf=$!
pids+=("$pid_inf")

wait_for_file "$out_inf" || fail "watcher with interval=inf did not write output"
touch -t 200001010000 "$hb_inf"
wait_for_exit "$pid_inf" || fail "watcher with interval=inf hung instead of waking on fallback interval"
[[ ! -e "$out_inf" ]] || fail "watcher with interval=inf left output behind"

echo "nowplaying swift tests passed"
