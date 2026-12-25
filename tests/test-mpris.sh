#!/bin/bash
# Tests for helpers/nowplaying-mpris with fake playerctl and gdbus on PATH.
# No D-Bus is involved: DBUS_SESSION_BUS_ADDRESS is cleared, so nothing can
# reach a real session bus or media player. tests/test-mpris-bus.sh covers
# the real tools on a private bus. TEST_SEED fixes the property test.
set -euo pipefail

ROOT="$(cd "${1:-.}" && pwd)"
readonly ROOT
readonly HELPER="$ROOT/helpers/nowplaying-mpris"
readonly WORK="$ROOT/tests/.mpris-test"
readonly SEED="${TEST_SEED:-$RANDOM}"
trap 'kill $(jobs -p) 2>/dev/null || :; rm -rf "$WORK"' EXIT

rm -rf "$WORK"
mkdir -p "$WORK/bin" "$WORK/fake"
export FAKE="$WORK/fake"
unset DBUS_SESSION_BUS_ADDRESS DBUS_SYSTEM_BUS_ADDRESS
export DBUS_SESSION_BUS_ADDRESS="unix:path=$WORK/no-such-bus"

# playerctl: players listed in $FAKE/players; each player's status, title
# and artist in $FAKE/<player>.{status,title,artist}; $FAKE/<player>.hang
# makes it hang; $FAKE/fail makes every call fail.
cat >"$WORK/bin/playerctl" <<'EOF'
#!/bin/bash
[[ -e "$FAKE/fail" ]] && { echo "No players found" >&2; exit 1; }
case "$1" in
    --list-all|-l)
        [[ -s "$FAKE/players" ]] || { echo "No players found" >&2; exit 1; }
        cat "$FAKE/players"
        exit 0
        ;;
    --player=*)
        player="${1#--player=}"
        [[ "$2 $3" == "metadata --format" ]] || exit 3
        [[ -e "$FAKE/$player.hang" ]] && exec sleep 30
        [[ -e "$FAKE/$player.status" ]] || { echo "No player could handle this command" >&2; exit 1; }
        format="$4"
        nonce="${format%%\{\{status\}\}*}"
        [[ "$format" == "$nonce{{status}}$nonce{{xesam:title}}$nonce{{xesam:artist}}$nonce" ]] || exit 4
        printf '%s%s%s%s%s%s%s\n' "$nonce" "$(cat "$FAKE/$player.status")" "$nonce" \
            "$(cat "$FAKE/$player.title" 2>/dev/null)" "$nonce" "$(cat "$FAKE/$player.artist" 2>/dev/null)" "$nonce"
        ;;
    *) exit 3 ;;
esac
EOF

# gdbus: the same players, with metadata as GVariant text in
# $FAKE/<player>.gvariant (what `gdbus call` prints).
cat >"$WORK/bin/gdbus" <<'EOF'
#!/bin/bash
args=" $* "
[[ "$args" == *" --session "* && "$args" == *" --timeout "* ]] || exit 3
dest="" method="" prop=""
while (( $# )); do
    case "$1" in
        --dest) dest="$2"; shift 2 ;;
        --method) method="$2"; shift 2 ;;
        *) prop="$1"; shift ;;
    esac
done
if [[ "$method" == org.freedesktop.DBus.ListNames ]]; then
    printf "(['org.freedesktop.DBus', ':1.7'"
    while IFS= read -r player; do printf ", 'org.mpris.MediaPlayer2.%s'" "$player"; done <"$FAKE/players"
    printf "],)\n"
    exit 0
fi
player="${dest#org.mpris.MediaPlayer2.}"
[[ -e "$FAKE/$player.hang" ]] && exec sleep 30
case "$prop" in
    PlaybackStatus) printf "(<'%s'>,)\n" "$(cat "$FAKE/$player.status")" ;;
    Metadata) cat "$FAKE/$player.gvariant" ;;
    *) exit 3 ;;
esac
EOF
chmod +x "$WORK/bin/"*

PATH="$WORK/bin:$PATH"
export PATH

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

expect() {
    local name="$1" expected="$2" actual
    shift 2
    actual="$("$HELPER" "$@")" || fail "$name: exit status $?"
    [[ "$actual" == "$expected" ]] || fail "$name: expected $(printf %q "$expected"), got $(printf %q "$actual")"
}

reset_players() {
    rm -rf "$FAKE"
    mkdir -p "$FAKE"
    : >"$FAKE/players"
}

# player NAME STATUS TITLE [ARTIST]
player() {
    echo "$1" >>"$FAKE/players"
    printf '%s' "$2" >"$FAKE/$1.status"
    printf '%s' "$3" >"$FAKE/$1.title"
    printf '%s' "${4:-}" >"$FAKE/$1.artist"
    # The same, as gdbus prints it (no escapes needed for these values).
    printf "(<{'mpris:trackid': <objectpath '/t/1'>, 'xesam:title': <'%s'>, 'xesam:artist': <['%s']>}>,)\n" \
        "$3" "${4:-}" >"$FAKE/$1.gvariant"
}

for backend in playerctl gdbus; do
    b=(--backend "$backend")

    reset_players
    expect "$backend: no players" "" "${b[@]}"

    player spotify Playing "Song" "Artist"
    expect "$backend: one player" "Song|Artist|true|spotify" "${b[@]}"

    reset_players
    player firefox.instance_1_9 Paused "Video" "Channel"
    player spotify Playing "Song" "Artist"
    expect "$backend: Playing beats an earlier Paused" "Song|Artist|true|spotify" "${b[@]}"

    reset_players
    player firefox Paused "Video" "Channel"
    player vlc Stopped "Film" ""
    expect "$backend: Paused shown when nothing plays" "Video|Channel|false|firefox" "${b[@]}"

    reset_players
    player vlc Stopped "Film" ""
    expect "$backend: Stopped is not shown" "" "${b[@]}"

    reset_players
    player spotify Playing "" "Artist"
    expect "$backend: no title, nothing shown" "" "${b[@]}"

    reset_players
    player spotify Paused "Song" "Artist"
    player vlc Playing "Film" ""
    player chromium.instance42 Playing "Clip" "Chan"
    expect "$backend: --players is strict" "Song|Artist|false|spotify" "${b[@]}" --players spotify
    expect "$backend: --players order with %any" "Film||true|vlc" "${b[@]}" --players spotify,%any
    expect "$backend: name matches instances" "Clip|Chan|true|chromium.instance42" "${b[@]}" --players chromium
    expect "$backend: preferred Playing first" "Clip|Chan|true|chromium.instance42" "${b[@]}" \
        --players chromium,vlc
    expect "$backend: --ignore" "Clip|Chan|true|chromium.instance42" "${b[@]}" --ignore vlc
    expect "$backend: ignore beats players" "Song|Artist|false|spotify" "${b[@]}" \
        --players vlc,spotify --ignore vlc
    expect "$backend: nothing preferred is running" "" "${b[@]}" --players rhythmbox

    reset_players
    player spotify Playing "Song" "Artist"
    player playerctld Playing "Recent" "Someone"
    expect "$backend: playerctld (most recent) first" "Recent|Someone|true|playerctld" "${b[@]}"

    # A hung player costs at most QUERY_TIMEOUT per query, and a pass stops
    # after PASS_BUDGET however many hang.
    reset_players
    player aaa Playing "Hung" ""
    touch "$FAKE/aaa.hang"
    player spotify Playing "Song" "Artist"
    start=$SECONDS
    expect "$backend: a hung player is skipped" "Song|Artist|true|spotify" "${b[@]}"
    (( SECONDS - start <= 4 )) || fail "$backend: hung player took $(( SECONDS - start ))s"
    reset_players
    for name in h1 h2 h3 h4 h5; do
        player "$name" Playing "Hung" ""
        touch "$FAKE/$name.hang"
    done
    start=$SECONDS
    expect "$backend: all hung" "" "${b[@]}"
    (( SECONDS - start <= 6 )) || fail "$backend: hung players took $(( SECONDS - start ))s"
done

# playerctl failures, and player names that are not names.
reset_players
touch "$FAKE/fail"
expect "playerctl failing" "" --backend playerctl
reset_players
player --evil Playing "Evil" "Bad"
player .hidden Playing "Hidden" "Bad"
player a..b Playing "Dots" "Bad"
player a. Playing "Trailing" "Bad"
printf '%s\n' 'a b' '../x' >>"$FAKE/players"
player spotify Playing "Song" "Artist"
expect "odd player names skipped" "Song|Artist|true|spotify" --backend playerctl
expect "odd player names skipped (gdbus)" "Song|Artist|true|spotify" --backend gdbus

# Hostile metadata: the record stays one line of four fields; the plugin
# strips the control characters that remain.
reset_players
player spotify Playing $'A|B\nC\rD \e]52;c;cHduZWQ=\a\e[201~' $'X|Y\nZ'
expect "hostile playerctl metadata" $'A-B C D \e]52;c;cHduZWQ=\a\e[201~|X-Y Z|true|spotify' --backend playerctl

# gdbus escapes: the parser decodes them and is not fooled by quotes, and
# keys inside values are not keys.
reset_players
player spotify Playing "x" "y"
cat >"$FAKE/spotify.gvariant" <<'EOF'
(<{'mpris:trackid': <objectpath '/t/1'>, 'xesam:comment': <['xesam:title']>, 'xesam:title': <"it's a \"q\" \\ \u001b]52;c;eA==\u0007|x\nnext \U0001f3b5 café">, 'xesam:album': <'\'xesam:artist\': <\'fake\'>'>, 'xesam:artist': <['A', "B's", 'C\tD']>, 'xesam:url': <'https://e.x/'>}>,)
EOF
expect "gdbus escapes" $'it\'s a "q" \\  ]52;c;eA== -x next \xf0\x9f\x8e\xb5 caf\xc3\xa9|A, B\'s, C D|true|spotify' \
    --backend gdbus
printf "(<{'xesam:title': <'Solo'>, 'xesam:artist': <'Single'>}>,)\n" >"$FAKE/spotify.gvariant"
expect "gdbus artist as a string" "Solo|Single|true|spotify" --backend gdbus
printf "(<{'xesam:title': <'Solo'>, 'xesam:artist': <@as []>}>,)\n" >"$FAKE/spotify.gvariant"
expect "gdbus empty artist list" "Solo||true|spotify" --backend gdbus
cat >"$FAKE/spotify.gvariant" <<'EOF'
(<{'xesam:title': <'Song'>, 'extra': <{'xesam:title': <'Other'>, 'xesam:artist': <['Guest']>}>}>,)
EOF
expect "gdbus ignores nested metadata" "Song||true|spotify" --backend gdbus
printf "(<@a{sv} {}>,)\n" >"$FAKE/spotify.gvariant"
expect "gdbus empty metadata" "" --backend gdbus

# auto: playerctl when installed, else gdbus, else nothing.
reset_players
player spotify Playing "Song" "Artist"
expect "auto picks playerctl" "Song|Artist|true|spotify"
mkdir -p "$WORK/gdbus-only"
ln -sf "$WORK/bin/gdbus" "$WORK/gdbus-only/gdbus"
nobin="$WORK/gdbus-only"
for tool in bash cat sed grep awk od tr head timeout sleep date stat mkdir mv rm dirname flock env; do
    ln -sf "$(command -v "$tool")" "$nobin/$tool"
done
result="$(PATH="$nobin" "$HELPER")"
[[ "$result" == "Song|Artist|true|spotify" ]] || fail "auto falls back to gdbus: $result"
rm "$nobin/gdbus"
result="$(PATH="$nobin" "$HELPER")"
[[ -z "$result" ]] || fail "no backend prints an empty line: $result"

# Usage errors.
for args in "--bogus" "--players" "--backend dbus-send" "--watch out"; do
    # shellcheck disable=SC2086 # split on purpose
    if "$HELPER" $args >/dev/null 2>&1; then fail "accepted: $args"; fi
done

# Watch mode: stamp and record, one watcher per output, follows changes, and
# goes away (removing its output) once the heartbeat is stale.
reset_players
player spotify Playing "Song" "Artist"
out="$WORK/cache/sub/nowplaying.out"
hb="$WORK/hb"
touch "$hb"
"$HELPER" --backend playerctl --watch "$out" "$hb" 0.1 &
watcher=$!
for _ in $(seq 100); do [[ -s "$out" ]] && break; sleep 0.05; done
[[ -s "$out" ]] || fail "watcher wrote nothing"
[[ "$(stat -c %a "$(dirname "$out")")" == 700 ]] || fail "cache dir is not private"
stamp="$(head -1 "$out")"
if ! [[ "$stamp" =~ ^[0-9]+$ ]] || (( stamp - $(date +%s) > 1 || $(date +%s) - stamp > 2 )); then
    fail "stamp $stamp"
fi
[[ "$(sed -n 2p "$out")" == "Song|Artist|true|spotify" ]] || fail "watch record: $(sed -n 2p "$out")"
printf 'Next' >"$FAKE/spotify.title"
for _ in $(seq 100); do [[ "$(sed -n 2p "$out")" == Next* ]] && break; sleep 0.05; done
[[ "$(sed -n 2p "$out")" == "Next|Artist|true|spotify" ]] || fail "watcher did not follow the change"
"$HELPER" --backend playerctl --watch "$out" "$hb" 0.1 &
second=$!
for _ in $(seq 100); do kill -0 "$second" 2>/dev/null || break; sleep 0.05; done
kill -0 "$second" 2>/dev/null && fail "a second watcher did not exit"
touch -d '-1 hour' "$hb"
for _ in $(seq 100); do kill -0 "$watcher" 2>/dev/null || break; sleep 0.05; done
kill -0 "$watcher" 2>/dev/null && fail "watcher ignored a stale heartbeat"
[[ -e "$out" ]] && fail "watcher left its output behind"

# Missing heartbeat directory: watcher creates it privately and runs normally.
out="$WORK/cache-hb/nowplaying.out"
hb="$WORK/missing/nested/hb"
"$HELPER" --backend playerctl --watch "$out" "$hb" 0.1 &
watcher=$!
for _ in $(seq 100); do [[ -s "$out" ]] && break; sleep 0.05; done
[[ -s "$out" ]] || fail "watcher did not create output with missing heartbeat dir"
[[ -e "$hb" ]] || fail "watcher did not create missing heartbeat file"
[[ "$(stat -c %a "$(dirname "$hb")")" == 700 ]] || fail "heartbeat dir is not private"
touch -d '-1 hour' "$hb"
for _ in $(seq 100); do kill -0 "$watcher" 2>/dev/null || break; sleep 0.05; done
kill -0 "$watcher" 2>/dev/null && fail "watcher ignored stale created heartbeat"
[[ -e "$out" ]] && fail "watcher left output behind after created heartbeat expired"

# Seeded property test: whatever a player reports, one line comes back, and
# when it is not empty it has four fields, a boolean, and the player's name.
echo "TEST_SEED=$SEED"
RANDOM=$SEED
pieces=("a" "Z" " " "|" "||" $'\n' $'\r' $'\t' $'\e' $'\e]52;c;' $'\a' $'\e\\' $'\xc2\x9b' $'\xff' $'\xe2\x80\xae'
    "é" "東京" "🎵" "{{status}}" "@" "@00ff@" "%s" "\\" "'" '"' "true" "Playing")
statuses=(Playing Paused Stopped "" "Play ing" $'Playing\n')
random_text() {
    local out="" i
    for (( i = RANDOM % 12; i > 0; i-- )); do out+="${pieces[RANDOM % ${#pieces[@]}]}"; done
    printf '%s' "$out"
}
for (( iteration = 1; iteration <= 150; iteration++ )); do
    reset_players
    name="p$(( RANDOM % 3 ))"
    echo "$name" >"$FAKE/players"
    printf '%s' "${statuses[RANDOM % ${#statuses[@]}]}" >"$FAKE/$name.status"
    random_text >"$FAKE/$name.title"
    random_text >"$FAKE/$name.artist"
    where="seed $SEED, iteration $iteration"
    raw="$("$HELPER" --backend playerctl; echo x)"
    raw="${raw%x}"
    [[ "$raw" == *$'\n' && "${raw%$'\n'}" != *$'\n'* ]] || fail "$where: not one line: $(printf %q "$raw")"
    line="${raw%$'\n'}"
    [[ -z "$line" ]] && continue
    [[ "$line" != *$'\r'* ]] || fail "$where: carriage return in $(printf %q "$line")"
    IFS='|' read -r -a fields <<<"$line"
    (( ${#fields[@]} == 4 )) || fail "$where: ${#fields[@]} fields in $(printf %q "$line")"
    [[ "${fields[2]}" == true || "${fields[2]}" == false ]] || fail "$where: playing=${fields[2]}"
    [[ "${fields[3]}" == "$name" ]] || fail "$where: player ${fields[3]}"
    [[ -n "${fields[0]}" ]] || fail "$where: empty title shown"
done

echo "mpris helper tests passed"
