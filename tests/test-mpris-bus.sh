#!/bin/bash
# helpers/nowplaying-mpris and the plugin's Linux path against fake MPRIS
# players (tests/fake_mpris.py) on a private session bus, with the real
# playerctl and gdbus. Never touches the real session bus: the script
# re-runs itself under dbus-run-session and checks the bus changed.
#
# Needs dbus-run-session, gdbus, lua and Python 3 with PyGObject; playerctl
# is used when installed. Skips (exit 0) when something is missing, unless
# REQUIRE_MPRIS_BUS=1 (CI).
set -euo pipefail

ROOT="$(cd "${1:-.}" && pwd)"
readonly ROOT

skip() {
    if [[ "${REQUIRE_MPRIS_BUS:-0}" == 1 ]]; then
        echo "FAIL: $*" >&2
        exit 1
    fi
    echo "skipping private-bus MPRIS tests: $*"
    exit 0
}

python=""
for candidate in "${PYTHON:-python3}" /usr/bin/python3; do
    if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import gi' 2>/dev/null; then
        python="$candidate"
        break
    fi
done
[[ -n "$python" ]] || skip "no Python with PyGObject (python3-gi)"
for tool in dbus-run-session gdbus lua; do
    command -v "$tool" >/dev/null 2>&1 || skip "$tool not found"
done

if [[ "${WEZTERM_MEDIA_PRIVATE_BUS:-}" != 1 ]]; then
    exec env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_SYSTEM_BUS_ADDRESS \
        WEZTERM_MEDIA_PRIVATE_BUS=1 OUTER_BUS="${DBUS_SESSION_BUS_ADDRESS:-none}" \
        timeout 300 dbus-run-session -- bash "$0" "$ROOT"
fi

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

[[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" && "$DBUS_SESSION_BUS_ADDRESS" != "${OUTER_BUS:-}" ]] \
    || fail "not on a private bus"

readonly WORK="$ROOT/tests/.mpris-bus-test"
rm -rf "$WORK"
mkdir -p "$WORK"
trap 'kill $(jobs -p) 2>/dev/null || :; rm -rf "$WORK"' EXIT

readonly HOSTILE_TITLE=$'Song|with\nnewline \e]52;c;cHduZWQ=\a \e[201~‮evil'
player() {
    local name="$1"
    shift
    "$python" "$ROOT/tests/fake_mpris.py" "$name" --log "$WORK/calls.log" --ready "$WORK/$name.ready" "$@" &
}
player spotify --status Paused --title "$HOSTILE_TITLE" --artist A --artist $'B⁦'
player chromium.instance42 --status Playing --title Clip --artist Chan
player aaa --status Playing --title Hung --hang
for _ in $(seq 100); do
    [[ -e "$WORK/spotify.ready" && -e "$WORK/chromium.instance42.ready" && -e "$WORK/aaa.ready" ]] && break
    sleep 0.1
done
[[ -e "$WORK/aaa.ready" ]] || fail "fake players did not start"

# ESC and BEL as playerctl passes them; gdbus output has them as spaces.
readonly HOSTILE_LINE=$'Song-with newline \e]52;c;cHduZWQ=\a \e[201~‮evil|A, B⁦|false|spotify'
backends=(gdbus)
if command -v playerctl >/dev/null 2>&1; then
    backends+=(playerctl)
else
    [[ "${REQUIRE_MPRIS_BUS:-0}" == 1 ]] && fail "playerctl not found"
    echo "playerctl not found: testing the gdbus backend only"
fi

for backend in "${backends[@]}"; do
    start=$SECONDS
    result="$("$ROOT/helpers/nowplaying-mpris" --backend "$backend")"
    [[ "$result" == "Clip|Chan|true|chromium.instance42" ]] || fail "$backend: $(printf %q "$result")"
    (( SECONDS - start <= 4 )) || fail "$backend: the hung player stalled the query"

    result="$("$ROOT/helpers/nowplaying-mpris" --backend "$backend" --players spotify)"
    expected="$HOSTILE_LINE"
    if [[ "$backend" == gdbus ]]; then
        expected="${expected//$'\e'/ }"
        expected="${expected//$'\a'/ }"
    fi
    [[ "$result" == "$expected" ]] || fail "$backend hostile: $(printf %q "$result")"
done

# The plugin's Linux path for real: the helper through the plugin, the
# status text it renders, and a media key reaching the player.
cat >"$WORK/e2e.lua" <<'EOF'
local root = arg[1]
local function shell_quote(value) return "'" .. value:gsub("'", "'\\''") .. "'" end
local wezterm = {
  target_triple = "x86_64-unknown-linux-gnu",
  action_callback = function(callback) return callback end,
  format = function(elements) return elements end,
  log_error = function(message) io.stderr:write(message, "\n") end,
  strftime = function() return "" end,
  on = function() end,
  run_child_process = function(command)
    local quoted = {}
    for _, arg in ipairs(command) do table.insert(quoted, shell_quote(arg)) end
    local pipe = assert(io.popen(table.concat(quoted, " ")))
    local output = pipe:read("a")
    local ok = pipe:close()
    return ok, output, ""
  end,
  background_child_process = function() error("watch mode is not used here") end,
}
package.preload.wezterm = function() return wezterm end
local path = root .. "/plugin/init.lua"
local media = assert(loadfile(path))("wezterm-media", path)
local config = {}
local cfg = media.apply_to_config(config, { helper_mode = "oneshot", refresh_interval = 0, skip_handler = true,
  scroll_width = 200, players = { "spotify" }, keys = {} })
local parts = {}
for _, element in ipairs(media.get_status_elements(cfg)) do
  if element.Text then table.insert(parts, element.Text) end
end
local text = table.concat(parts)
assert(utf8.len(text), "invalid UTF-8")
assert(not text:find("[\0-\31\127]") and not text:find("\194[\128-\159]"), string.format("control in %q", text))
assert(not text:find("\226\128[\170-\174]") and not text:find("\226\129[\166-\169]"), string.format("bidi in %q", text))
assert(text:find("Song-with newline  ]52;c;cHduZWQ=   [201~evil — A, B", 1, true), string.format("text %q", text))
assert(text:find("󰓇", 1, true), "spotify icon")
config.keys[1].action() -- play/pause, aimed at the player on show
print("e2e ok")
EOF
lua "$WORK/e2e.lua" "$ROOT" >/dev/null || fail "plugin end to end"
if command -v playerctl >/dev/null 2>&1; then
    for _ in $(seq 50); do grep -q "spotify PlayPause" "$WORK/calls.log" 2>/dev/null && break; sleep 0.1; done
    grep -qx "spotify PlayPause" "$WORK/calls.log" || fail "play/pause did not reach the shown player"
    grep -v "^spotify " "$WORK/calls.log" && fail "a key reached another player"
fi

echo "private-bus MPRIS tests passed (${backends[*]})"
