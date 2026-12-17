# Changelog

## Unreleased

- Linux support through MPRIS. `helpers/nowplaying-mpris` reads players
  with `playerctl`, or with `gdbus` when playerctl is missing, in the same
  one-shot and watch modes as the macOS helper. It shows the first Playing
  player, else the first Paused one, with playerctld's most recent player
  first. New `players` and `ignore_players` options choose players. Every
  D-Bus query is bounded (1 s each, 2 s a pass), so a hung player cannot
  stall the bar. Track text goes through the same UTF-8 repair and control
  and bidi stripping as on macOS. Media keys are opt-in on Linux (pass a
  `keys` table or call `setup_keys`) and run `playerctl` on the player that
  is shown. There are no volume keys or volume display on Linux. `apps` and
  the built-in icons accept player names. The Linux cache is
  `~/.cache/wezterm-media`.
- Add an `apps` option that sets the icon and color per app bundle ID over the
  built-in map. Chromium, Chrome Canary, Firefox Developer Edition, Safari
  Technology Preview, Vivaldi, Opera, Zen and Orion now get the browser icon.
- Track text that is not valid UTF-8 shows U+FFFD instead of making WezTerm
  reject the status, which blanked the whole bar (date and other plugins
  included) on every tick. The repair runs before control characters are
  blanked, so an overlong encoding of ESC cannot slip through. Unterminated
  bidi embeddings, overrides and isolates (U+202A–U+202E, U+2066–U+2069) are
  dropped so a title cannot reverse the rest of the bar.
- A wall clock that steps back no longer freezes the helper schedule until it
  catches up: one-shot queries, the watch-mode heartbeat and watcher restarts
  carry on, and a cache stamped in the future counts as stale.
- Off macOS, `apply_to_config` and `setup_keys` bind no keys. The helpers
  cannot run there, so the bindings only logged errors and took chords a
  shared config may use for something else. The status bar still renders
  `show_date`.

- The title scroll and equalizer advance by elapsed time, one frame per
  `update_interval`, instead of one frame per render. Each WezTerm window
  renders the status, so with N windows they used to animate N times too fast;
  any extra `update-status` event sped them up too.
  The clock is `wezterm.time.now()` (whole seconds from `os.time()` on builds
  without it).
- The scrolling title is sized in terminal cells (`wezterm.column_width`), so
  a CJK or emoji title no longer takes twice `scroll_width`, and a combining
  accent is never split from its letter. Without `column_width` it still counts
  characters.
- Watch mode reads the whole cache record, so a line break in the metadata no
  longer hides the track. The Swift helper replaces `|` and line breaks per
  Unicode scalar, so `\r\n` or a `|` with a combining mark cannot split a record.
- Non-numeric, infinite or non-string `scroll_speed`, `scroll_width` and
  `scroll_padding` values fall back to sane values instead of raising on the
  next status update.

- Add a watch mode: one long-lived `nowplaying --watch` process refreshes a
  cache file and the status bar only reads it, so macOS 26 no longer
  interprets the Swift helper on every tick. `refresh_interval` sets how often
  it queries; `helper_mode = "oneshot"` keeps the old per-query behavior.
- Fix `mediactl` media key codes (16/17/18, per `ev_keymap.h`); the previous
  values did not map to any media key.
- Add wezterm-apple-music options: `skip_handler`, `show_controls`,
  `show_volume`, `show_app_icon`, `show_date`, `date_format`, `separator`,
  `colors`, `scroll_padding`.
- Add `setup_keys(config, mods, opts)` with the apple-music Leader bindings,
  and `get_elements` as an alias of `get_status_elements`.
- `get_status_elements` accepts the table returned by `apply_to_config`.

- Resolve internal Lua modules relative to `plugin/init.lua`, matching the
  actual WezTerm plugin loader environment.
- Run the Swift helper interpreted on macOS 26+ to retain MediaRemote access;
  cache an optimized binary on earlier supported releases.
- Preserve UTF-8 while scrolling and clear stale status output.
- Add platform guards, process error reporting, tests, and CI.
- Correct the media-control command contract.
- Fix loading under WezTerm: its Lua has no `debug` library, so finding the
  plugin directory with `debug.getinfo` failed at `wezterm.plugin.require`.
  The directory now comes from the path `require` passes to the file.
- A missing or non-executable `nowplaying` helper no longer raises on every
  status update or key press. It is logged once and the status stays empty.
- `update_interval` is rounded down to a whole number. WezTerm rejects the
  whole config when `status_update_interval` is a float.
- Control characters in track metadata are replaced with spaces before the
  text reaches the status bar.
