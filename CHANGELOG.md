# Changelog

## Unreleased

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
