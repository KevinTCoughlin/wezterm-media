local root = arg[1] or "."
local handlers = {}
local calls = {}
local background = {}
local helper_output = "Café 東京|Björk|true|com.spotify.client"
-- Fake wall clock (ms) behind wezterm.time.now(); tests advance it by hand.
local clock_ms = 1765900000000

local wezterm = {
  target_triple = "aarch64-apple-darwin",
  action_callback = function(callback) return callback end,
  format = function(elements) return elements end,
  log_error = function() end,
  strftime = function() return "Wed Nov 4 21:00" end,
  time = {
    now = function()
      return {
        format = function(_, fmt)
          assert(fmt == "%s%.3f", "unexpected time format " .. tostring(fmt))
          return string.format("%d.%03d", clock_ms // 1000, clock_ms % 1000)
        end,
      }
    end,
  },
  on = function(name, callback) handlers[name] = callback end,
  run_child_process = function(command)
    table.insert(calls, command)
    if command[1] == "osascript" then
      return true, "42\n", ""
    end
    return true, helper_output, ""
  end,
  background_child_process = function(command)
    table.insert(background, command)
  end,
}

package.preload.wezterm = function() return wezterm end
package.path = "/nonexistent/?.lua"

-- require() passes the module name and the file path to the chunk.
local function load_plugin()
  handlers = {}
  local path = root .. "/plugin/init.lua"
  return assert(loadfile(path))("wezterm-media", path)
end

local function texts(elements)
  local out = {}
  for _, element in ipairs(elements) do
    if type(element) == "table" and element.Text then
      assert(utf8.len(element.Text), "status contains invalid UTF-8")
      table.insert(out, element.Text)
    end
  end
  return table.concat(out)
end

-- WezTerm's Lua state has no debug library; require() passes the module name
-- and this file's path to the chunk, which is all the plugin may rely on.
do
  local saved_debug = debug
  debug = nil -- luacheck: ignore
  local path = root .. "/plugin/init.lua"
  local ok, loaded = pcall(function()
    return assert(loadfile(path))("wezterm-media", path)
  end)
  debug = saved_debug -- luacheck: ignore
  assert(ok, "plugin must load without the debug library: " .. tostring(loaded))
  local resolved = loaded.apply_to_config({}, { skip_handler = true, keys = false })
  assert(resolved.helper_dir == root .. "/plugin/../helpers",
    "helper directory must be derived from the path require() passes")

  -- Loaders that pass nothing (dofile) still work where debug exists.
  if saved_debug then
    assert(type(assert(loadfile(path))()) == "table", "plugin must load without chunk arguments")
  end
end

local status
local window = {
  set_right_status = function(_, value) status = value end,
}

-- Oneshot mode: helper runs every refresh (0 = every tick).
local media = load_plugin()
local config = {}
local merged = media.apply_to_config(config, {
  helper_dir = "/fixture",
  helper_mode = "oneshot",
  refresh_interval = 0,
  scroll_width = 5,
  keys = false,
})
assert(merged.update_interval == 500, "unexpected default update interval")
assert(config.keys == nil, "keys=false must disable media bindings")

handlers["update-status"](window, {})
assert(calls[1][1] == "/fixture/nowplaying", "custom helper directory was ignored")
assert(type(status) == "table" and #status > 0, "expected formatted media status")
texts(status)

helper_output = ""
handlers["update-status"](window, {})
assert(status == "", "empty helper output must clear stale status")

wezterm.target_triple = "x86_64-pc-windows-msvc"
local process_count = #calls
handlers["update-status"](window, {})
assert(status == "", "unsupported platforms must keep status empty")
assert(#calls == process_count, "unsupported platforms must not run helpers")
wezterm.target_triple = "aarch64-apple-darwin"

-- Oneshot mode throttles to refresh_interval.
media = load_plugin()
calls = {}
helper_output = "Song|Artist|true|com.apple.Music"
local throttled = media.apply_to_config({}, {
  helper_dir = "/fixture", helper_mode = "oneshot", refresh_interval = 60, keys = false,
})
media.get_status_elements(throttled)
media.get_status_elements(throttled)
assert(#calls == 1, "oneshot mode must not query more than once per refresh_interval")

-- Watch mode: reads the cache file and spawns one watcher when it is stale.
local cache_dir = os.tmpname()
os.remove(cache_dir)
assert(os.execute("mkdir -p '" .. cache_dir .. "'"))
local out_path = cache_dir .. "/nowplaying.out"

media = load_plugin()
calls = {}
background = {}
local watch = media.apply_to_config({}, {
  helper_dir = "/fixture", cache_dir = cache_dir, skip_handler = true, keys = false,
})
assert(handlers["update-status"] == nil, "skip_handler must not register update-status")

local first = media.get_status_elements(watch)
assert(#first == 0, "no cache file yet: status must be empty")
assert(#background == 1, "missing cache must start the watcher")
assert(background[1][1] == "/fixture/nowplaying" and background[1][2] == "--watch",
  "watcher must be started with --watch")
assert(background[1][3] == out_path, "watcher output path mismatch")
media.get_status_elements(watch)
assert(#background == 1, "watcher must not be respawned every tick")
local beat = io.open(cache_dir .. "/nowplaying.heartbeat", "r")
assert(beat, "heartbeat file must be written")
beat:close()

local file = assert(io.open(out_path, "w"))
file:write(os.time() .. "\nTrack|Band|false|com.apple.Music\n")
file:close()
local fresh = texts(media.get_status_elements(watch))
assert(fresh:find("Track — Band", 1, true), "fresh cache must be displayed")
assert(fresh:find("⏸", 1, true), "paused state must show ⏸")
assert(#calls == 0, "watch mode must not run the helper synchronously")

file = assert(io.open(out_path, "w"))
file:write((os.time() - 600) .. "\nOld|Song|true|x\n")
file:close()
assert(#media.get_status_elements(watch) == 0, "stale cache must not be displayed")

-- apple-music parity options.
media = load_plugin()
calls = {}
helper_output = "Long Title|Artist|true|com.apple.Music"
local full = media.apply_to_config({}, {
  helper_dir = "/fixture", helper_mode = "oneshot", refresh_interval = 0,
  skip_handler = true, keys = false,
  show_controls = true, show_volume = true, show_date = true, show_app_icon = false,
  colors = { track = "#ffffff" },
})
assert(full.colors.track == "#ffffff" and full.colors.date == "#565f89", "colors must merge per field")
local rendered = media.get_elements(full)
local text = texts(rendered)
assert(not text:find("󰎆", 1, true), "show_app_icon=false must hide the app icon")
assert(text:find("󰒮", 1, true) and text:find("󰏤", 1, true), "show_controls must render controls")
assert(text:find("󰖀", 1, true), "show_volume must render the volume icon for 42%")
assert(text:find("  │  Wed Nov 4 21:00", 1, true), "show_date must render separator and date")

helper_output = ""
assert(texts(media.get_status_elements(full)) == "Wed Nov 4 21:00",
  "date must still render when nothing is playing")

-- Plain options table (not from apply_to_config) is accepted too.
assert(type(media.get_status_elements({ helper_dir = "/fixture", helper_mode = "oneshot" })) == "table")

-- Keys.
media = load_plugin()
local keyed = {}
media.apply_to_config(keyed, { helper_dir = "/fixture", skip_handler = true })
assert(#keyed.keys == 5, "default keys must add five bindings")
assert(keyed.keys[1].key == "Space" and keyed.keys[1].mods == "OPT|SHIFT", "default play/pause binding")

local leader = {}
media.setup_keys(leader, "LEADER", { helper_dir = "/fixture" })
assert(#leader.keys == 5, "setup_keys must add five bindings")
assert(leader.keys[1].key == "m" and leader.keys[1].mods == "LEADER", "leader play/pause binding")
assert(leader.keys[2].key == ">" and leader.keys[2].mods == "LEADER|SHIFT", "leader next binding")
calls = {}
leader.keys[1].action()
assert(calls[1][1] == "/fixture/mediactl" and calls[1][2] == "togglePlayPause", "play/pause must call mediactl")

-- Control characters in track metadata must not reach the status bar, where
-- they would be read as escape sequences. Both query modes are covered.
do
  local hostile = "Evil\27[31m\27]0;x\7Tr\0ack\rB\tC\194\155D|Art\127ist\194\133|true|com.spotify.client"
  local expected = "Evil [31m ]0;x Tr ack B C D — Art ist"
  local function has_controls(value)
    return value:find("[\0-\31\127]") ~= nil or value:find("\194[\128-\159]") ~= nil
  end

  media = load_plugin()
  helper_output = hostile .. "\r\n"
  local sanitized = texts(media.get_status_elements({
    helper_dir = "/fixture", helper_mode = "oneshot", refresh_interval = 0, scroll_width = 200,
  }))
  assert(not has_controls(sanitized), "oneshot status must not contain control characters")
  assert(sanitized:find(expected, 1, true), "control characters must become spaces: " .. sanitized)

  media = load_plugin()
  file = assert(io.open(out_path, "w"))
  file:write(os.time() .. "\n" .. hostile .. "\n")
  file:close()
  sanitized = texts(media.get_status_elements({
    helper_dir = "/fixture", cache_dir = cache_dir, scroll_width = 200,
  }))
  assert(not has_controls(sanitized), "watch status must not contain control characters")
  assert(sanitized:find(expected, 1, true), "watch mode must sanitize too: " .. sanitized)
  os.remove(out_path)
end

-- status_update_interval must stay an integer; WezTerm refuses to load a
-- config where it is a float.
for _, case in ipairs({
  { 1000 / 2, 500 }, { 333.3, 333 }, { "750.5", 750 }, { 100.5, 250 }, { math.huge, 500 }, { 1000, 1000 },
}) do
  local interval_config = {}
  media.apply_to_config(interval_config, { update_interval = case[1], skip_handler = true, keys = false })
  assert(math.type(interval_config.status_update_interval) == "integer",
    "status_update_interval must be an integer for update_interval=" .. tostring(case[1]))
  assert(interval_config.status_update_interval == case[2],
    "unexpected status_update_interval for update_interval=" .. tostring(case[1]))
end

-- A missing or non-executable helper makes WezTerm's process functions raise.
-- That must not escape into update-status or a key binding: the rest of the
-- status bar still renders and the failure is logged once.
do
  local saved_run, saved_background, saved_log =
    wezterm.run_child_process, wezterm.background_child_process, wezterm.log_error
  local logged = {}
  wezterm.log_error = function(message) table.insert(logged, message) end
  wezterm.run_child_process = function()
    error("No such file or directory (os error 2)\nstack traceback:\n\t[C]: in ?", 0)
  end
  wezterm.background_child_process = wezterm.run_child_process

  media = load_plugin()
  local broken = media.apply_to_config({}, {
    helper_dir = "/missing", helper_mode = "oneshot", refresh_interval = 0,
    skip_handler = true, keys = false, show_date = true,
  })
  for _ = 1, 3 do
    local ok, elements = pcall(media.get_status_elements, broken)
    assert(ok, "missing helper must not raise in oneshot mode: " .. tostring(elements))
    assert(texts(elements) == "Wed Nov 4 21:00", "date must still render when the helper is missing")
  end
  assert(#logged == 1, "missing helper must be logged once, got " .. #logged)
  assert(logged[1] == "nowplaying helper failed: /missing/nowplaying: No such file or directory (os error 2)",
    "unexpected oneshot log message: " .. logged[1])

  media = load_plugin()
  logged = {}
  local broken_watch = media.apply_to_config({}, {
    helper_dir = "/missing", cache_dir = cache_dir .. "/unstarted", skip_handler = true, keys = false,
    show_date = true,
  })
  local ok, elements = pcall(media.get_status_elements, broken_watch)
  assert(ok, "missing helper must not raise in watch mode: " .. tostring(elements))
  assert(texts(elements) == "Wed Nov 4 21:00", "date must still render when the watcher cannot start")
  assert(#logged == 1 and logged[1]:find("/missing/nowplaying: No such file", 1, true),
    "watcher start failure must be logged")

  local broken_keys = {}
  media.setup_keys(broken_keys, "LEADER", { helper_dir = "/missing" })
  logged = {}
  ok = pcall(broken_keys.keys[1].action)
  assert(ok, "missing mediactl must not raise from the key binding")
  assert(#logged == 1 and logged[1]:find("play/pause failed: /missing/mediactl", 1, true),
    "missing mediactl must be logged")

  wezterm.run_child_process, wezterm.background_child_process, wezterm.log_error =
    saved_run, saved_background, saved_log
end

-- Track text: the marquee window is sized in terminal cells (wezterm.column_width),
-- never splits a combining mark from its base, and survives odd fields.
do
  -- Cell widths like WezTerm's: East Asian wide and emoji 2, combining marks 0.
  local function cells(value)
    local total = 0
    for _, cp in utf8.codes(value) do
      if (cp >= 0x0300 and cp <= 0x036F) or cp == 0x200D or (cp >= 0xFE00 and cp <= 0xFE0F) then
        total = total + 0
      elseif (cp >= 0x1100 and cp <= 0x115F) or (cp >= 0x2E80 and cp <= 0xA4CF)
        or (cp >= 0xAC00 and cp <= 0xD7A3) or (cp >= 0xF900 and cp <= 0xFAFF)
        or (cp >= 0xFF00 and cp <= 0xFF60) or (cp >= 0x1F300 and cp <= 0x1FAFF) then
        total = total + 2
      else
        total = total + 1
      end
    end
    return total
  end
  wezterm.column_width = cells

  local function track_text(opts, ticks)
    media = load_plugin()
    local cfg = media.apply_to_config({}, opts)
    local out = {}
    for _ = 1, ticks do
      clock_ms = clock_ms + cfg.update_interval
      local elements = media.get_status_elements(cfg)
      local text = ""
      for i, element in ipairs(elements) do
        if element.Foreground and element.Foreground.Color == "#000001" then
          text = elements[i + 1].Text
        end
      end
      assert(utf8.len(text), "track text must stay valid UTF-8")
      table.insert(out, text)
    end
    return out
  end
  local base = {
    helper_dir = "/fixture", helper_mode = "oneshot", refresh_interval = 0,
    skip_handler = true, keys = false, show_app_icon = false, colors = { track = "#000001" },
  }
  local function with(extra)
    local merged_opts = {}
    for k, v in pairs(base) do merged_opts[k] = v end
    for k, v in pairs(extra) do merged_opts[k] = v end
    return merged_opts
  end

  -- Wide characters: 10 cells, not 10 characters (20 cells).
  helper_output = string.rep("東京事変", 6) .. "|椎名林檎|true|com.apple.Music"
  for i, text in ipairs(track_text(with({ scroll_width = 10, scroll_speed = 1 }), 40)) do
    assert(cells(text) == 10, "tick " .. i .. ": wide title must fill 10 cells, got " .. cells(text) .. ": " .. text)
  end

  -- A title that fits in cells but not in bytes or code points does not scroll.
  helper_output = "東京|椎名|true|com.apple.Music"
  local still = track_text(with({ scroll_width = 11 }), 3)
  assert(still[1] == "東京 — 椎名" and still[3] == still[1], "a fitting wide title must not scroll: " .. still[1])

  -- Decomposed accents (e + U+0301) stay on their letter.
  helper_output = string.rep("e\204\129", 30) .. "|Artist|true|x"
  for i, text in ipairs(track_text(with({ scroll_width = 10, scroll_speed = 1 }), 60)) do
    assert(text:sub(1, 2) ~= "\204\129", "tick " .. i .. ": window starts with a detached combining mark")
    assert(cells(text) == 10, "tick " .. i .. ": accented title must fill 10 cells, got " .. cells(text))
  end

  -- Variation-selector emoji (❤ + U+FE0F -> 2 cells), ZWJ emoji clusters
  -- (👩‍👩‍👧 -> 2 cells), skin-tone modifiers (👍🏽 -> 2 cells), and Regional
  -- Indicator flag pairs (🇺🇸, 🇬🇧 -> 2 cells) must measure cluster width and
  -- stay intact while scrolling.
  do
    local function cluster_cells(value)
      -- Model WezTerm's column_width for multi-scalar emoji clusters.
      local s = value
        :gsub("👩‍👩‍👧", "XX")
        :gsub("❤️", "XX")
        :gsub("👍🏽", "XX")
        :gsub("🇺🇸", "XX")
        :gsub("🇬🇧", "XX")
        :gsub("\240\159\135[\166-\191]", "XX")
      return cells(s)
    end
    wezterm.column_width = cluster_cells

    helper_output = "👍🏽👍🏽||true|x"
    local toned = track_text(with({ scroll_width = 4 }), 1)[1]
    assert(toned == "👍🏽👍🏽", "fitting skin-tone emoji title must not scroll: " .. toned)

    helper_output = "🇺🇸🇬🇧ab||true|x"
    local flag_still = track_text(with({ scroll_width = 6 }), 3)
    assert(flag_still[1] == "🇺🇸🇬🇧ab" and flag_still[3] == flag_still[1],
      "fitting flag emoji title (6 cells) must not scroll: " .. flag_still[1])

    helper_output = "🇺🇸🇬🇧abcde||true|x"
    for i, text in ipairs(track_text(with({ scroll_width = 4, scroll_speed = 1, scroll_padding = "  " }), 20)) do
      assert(cluster_cells(text) == 4,
        "tick " .. i .. ": flag title must fill 4 cells, got " .. cluster_cells(text) .. ": " .. text)
      local stripped = text:gsub("🇺🇸", ""):gsub("🇬🇧", "")
      assert(not stripped:find("\240\159\135[\166-\191]"),
        "tick " .. i .. ": flag emoji was split across marquee window: " .. text)
    end

    helper_output = string.rep("❤️", 6) .. "||true|x"
    local heart_ticks = track_text(with({ scroll_width = 10, scroll_speed = 1, scroll_padding = "  " }), 12)
    assert(heart_ticks[1] ~= string.rep("❤️", 6), "6 VS16 hearts (12 cells) must scroll at width 10")
    for i, text in ipairs(heart_ticks) do
      assert(cluster_cells(text) == 10,
        "tick " .. i .. ": VS16 emoji title must fill 10 cells, got " .. cluster_cells(text) .. ": " .. text)
    end

    helper_output = "👩‍👩‍👧ab||true|x"
    local zwj_still = track_text(with({ scroll_width = 4 }), 3)
    assert(zwj_still[1] == "👩‍👩‍👧ab" and zwj_still[3] == zwj_still[1],
      "fitting ZWJ emoji title (4 cells) must not scroll: " .. zwj_still[1])

    helper_output = "👩‍👩‍👧abcde||true|x"
    for i, text in ipairs(track_text(with({ scroll_width = 4, scroll_speed = 1, scroll_padding = "  " }), 20)) do
      assert(cluster_cells(text) == 4,
        "tick " .. i .. ": ZWJ title must fill 4 cells, got " .. cluster_cells(text) .. ": " .. text)
      local stripped = text:gsub("👩‍👩‍👧", "")
      assert(not stripped:find("\226\128\141", 1, true)
        and not stripped:find("👩", 1, true)
        and not stripped:find("👧", 1, true),
        "tick " .. i .. ": ZWJ emoji was split across marquee window: " .. text)
    end

    wezterm.column_width = cells
  end

  -- Very long titles stay bounded to the configured width and do not raise.
  helper_output = string.rep("Lorem ipsum 東京 ", 5000) .. "|A|true|x"
  for _, text in ipairs(track_text(with({ scroll_width = 35, scroll_speed = 5 }), 20)) do
    assert(cells(text) <= 35 and cells(text) >= 34, "long title must stay within 35 cells")
  end

  -- Odd option values must not raise on later ticks.
  helper_output = string.rep("x", 80) .. "|A|true|x"
  for _, extra in ipairs({
    { scroll_speed = math.huge }, { scroll_speed = 1e300 }, { scroll_width = math.huge },
    { scroll_speed = 0 / 0 }, { scroll_width = 2.7, scroll_speed = 1.5 }, { scroll_padding = 7 },
  }) do
    local ok, err = pcall(track_text, with(extra), 5)
    assert(ok, "option values must not break the status bar: " .. tostring(err))
  end

  -- Non-finite refresh_interval values must fall back to the default (1s) so
  -- watch mode never treats stale caches as permanently fresh or passes "inf"
  -- to the watcher, and NaN does not turn into 0.
  for _, bad_refresh in ipairs({ math.huge, -math.huge, 0 / 0, "inf", "nan" }) do
    local resolved = media.apply_to_config({}, {
      refresh_interval = bad_refresh, skip_handler = true, keys = false,
    })
    assert(resolved.refresh_interval == 1,
      "non-finite refresh_interval=" .. tostring(bad_refresh) .. " must fall back to 1, got "
      .. tostring(resolved.refresh_interval))
  end
  do
    local stale_media = load_plugin()
    background = {}
    local stale_file = assert(io.open(out_path, "w"))
    stale_file:write((os.time() - 600) .. "\nOld|Song|true|com.apple.Music\n")
    stale_file:close()
    local watch_inf = stale_media.apply_to_config({}, {
      helper_dir = "/fixture", cache_dir = cache_dir, refresh_interval = math.huge,
      skip_handler = true, keys = false,
    })
    assert(#stale_media.get_status_elements(watch_inf) == 0,
      "watch mode with refresh_interval=math.huge must not display a stale cache")
    assert(#background == 1 and background[1][5] == "1",
      "watcher must receive fallback interval 1, got " .. tostring(background[1] and background[1][5]))
    os.remove(out_path)
  end

  -- Empty fields and separators.
  local function parsed(line)
    helper_output = line
    local text = track_text(with({ scroll_width = 200 }), 1)[1]
    return text
  end
  assert(parsed("|Artist|true|x") == "", "no title: nothing to show")
  assert(parsed("Title||false|") == "Title", "no artist: title alone, no dash")
  assert(parsed("Title|Artist") == "", "a truncated line is not shown")
  assert(parsed("A-B|C|true|com.x|y") == "A-B — C", "extra separators stay in the bundle id")
  assert(parsed("   \n") == "", "blank output: nothing to show")
  wezterm.column_width = nil

  -- Without column_width (older WezTerm) the marquee still counts characters.
  helper_output = string.rep("é", 30) .. "|A|true|x"
  for _, text in ipairs(track_text(with({ scroll_width = 10 }), 5)) do
    assert(utf8.len(text) == 10, "fallback must count characters: " .. text)
  end
end

-- Several windows: each window's update-status handler renders the status,
-- but the title and equalizer advance with the clock, once per
-- update_interval, however many windows render and however irregularly.
do
  local function window_status()
    local win = { status = nil }
    function win.set_right_status(_, value) win.status = value end
    return win
  end
  local function parts(elements)
    local eq, track
    for i, element in ipairs(elements) do
      if element.Foreground and element.Foreground.Color == "#000002" then eq = elements[i + 1].Text end
      if element.Foreground and element.Foreground.Color == "#000001" then track = elements[i + 1].Text end
    end
    return eq, track
  end

  local units = "abcdefghij---"
  local wave = { "∿∿∿", "∾∿∿", "∿∾∿", "∿∿∾" }
  local function expected_track(frame, speed)
    local start = frame * speed % #units
    return (units .. units):sub(start + 1, start + 5)
  end

  for _, window_count in ipairs({ 1, 2, 3 }) do
    for _, speed in ipairs({ 1, 3 }) do
      media = load_plugin()
      helper_output = "abcdefghij||true|com.apple.Music"
      media.apply_to_config({}, {
        helper_dir = "/fixture", helper_mode = "oneshot", refresh_interval = 0, keys = false,
        show_app_icon = false, scroll_width = 5, scroll_speed = speed, scroll_padding = "---",
        colors = { track = "#000001", eq = "#000002" },
      })
      local windows = {}
      for i = 1, window_count do windows[i] = window_status() end
      local start = clock_ms
      for frame = 0, 30 do
        for i, win in ipairs(windows) do
          -- Each window ticks at its own offset within the frame.
          clock_ms = start + frame * 500 + (i - 1) * 150
          handlers["update-status"](win, {})
          local eq, track = parts(win.status)
          assert(track == expected_track(frame, speed), string.format(
            "%d windows, speed %d, frame %d, window %d: title %q, want %q",
            window_count, speed, frame, i, tostring(track), expected_track(frame, speed)))
          assert(eq == wave[frame % #wave + 1] .. "  ", string.format(
            "%d windows, frame %d, window %d: equalizer %q, want %q",
            window_count, frame, i, tostring(eq), wave[frame % #wave + 1]))
        end
      end
    end
  end

  -- Extra renders within a frame (focus or tab changes) do not advance it,
  -- a late tick catches up, and a clock that steps back does not raise.
  media = load_plugin()
  local cfg = media.apply_to_config({}, {
    helper_dir = "/fixture", helper_mode = "oneshot", refresh_interval = 0, keys = false,
    skip_handler = true, show_app_icon = false, scroll_width = 5, scroll_speed = 1,
    scroll_padding = "---", colors = { track = "#000001", eq = "#000002" },
  })
  local _, first_track = parts(media.get_status_elements(cfg))
  for _ = 1, 10 do
    local _, again = parts(media.get_status_elements(cfg))
    assert(again == first_track, "renders within one update_interval must not scroll")
  end
  clock_ms = clock_ms + 1600 -- a slow tick: three frames have passed
  local _, late = parts(media.get_status_elements(cfg))
  assert(late == expected_track(3, 1), "a late tick must catch up: " .. tostring(late))
  clock_ms = clock_ms - 60000
  local ok, err = pcall(media.get_status_elements, cfg)
  assert(ok, "a clock that steps back must not raise: " .. tostring(err))
  local _, reset = parts(err)
  assert(reset == expected_track(0, 1), "a clock that steps back restarts the scroll: " .. tostring(reset))
  clock_ms = clock_ms + 60000
end

-- Watch mode: a line break that reached the cache file must not hide the track.
do
  media = load_plugin()
  local file_out = assert(io.open(out_path, "w"))
  file_out:write(os.time() .. "\nTitle\r\nPart|Band|true|com.apple.Music\n")
  file_out:close()
  local shown = texts(media.get_status_elements({
    helper_dir = "/fixture", cache_dir = cache_dir, scroll_width = 200, show_app_icon = false,
  }))
  assert(shown:find("Title  Part — Band", 1, true), "split cache line must still be displayed: " .. shown)
  os.remove(out_path)
end

-- Nothing playing in watch mode: an empty, fresh cache shows nothing and does
-- not restart the watcher.
do
  media = load_plugin()
  background = {}
  local file_out = assert(io.open(out_path, "w"))
  file_out:write(os.time() .. "\n\n")
  file_out:close()
  local idle = { helper_dir = "/fixture", cache_dir = cache_dir }
  for _ = 1, 3 do assert(#media.get_status_elements(idle) == 0, "nothing playing: empty status") end
  assert(#background == 0, "a fresh empty cache must not restart the watcher")
  os.remove(out_path)
end

-- Track text never reaches a shell: every process is an argument array and no
-- command line carries metadata.
do
  calls, background = {}, {}
  media = load_plugin()
  helper_output = "$(touch /tmp/pwned)`id`;rm -rf ~|'\"|true|x"
  local cfg = media.apply_to_config({}, {
    helper_dir = "/fixture", helper_mode = "oneshot", refresh_interval = 0, show_volume = true,
    skip_handler = true,
  })
  media.get_status_elements(cfg)
  local keyed_cfg = {}
  media.apply_to_config(keyed_cfg, { helper_dir = "/fixture", skip_handler = true })
  for _, binding in ipairs(keyed_cfg.keys) do binding.action() end
  for _, command in ipairs(calls) do
    assert(type(command) == "table", "processes must be argument arrays")
    for _, argument in ipairs(command) do
      assert(not argument:find("pwned", 1, true), "metadata must not reach a command line")
    end
  end
  local source = assert(io.open(root .. "/plugin/init.lua")):read("a")
    .. assert(io.open(root .. "/plugin/lib.lua")):read("a")
  assert(not source:find("io%.popen") and not source:find("os%.execute"), "the plugin must not use a shell")
end

-- Invalid UTF-8 and bidi controls in track metadata. WezTerm raises on a
-- status that is not valid UTF-8, which blanks the whole bar; an overlong
-- encoding of ESC must not survive as anything but U+FFFD; an unterminated
-- right-to-left override would reverse the rest of the bar.
do
  local function track_of(line, width)
    media = load_plugin()
    helper_output = line
    local cfg = media.apply_to_config({}, {
      helper_dir = "/fixture", helper_mode = "oneshot", refresh_interval = 0, skip_handler = true,
      keys = false, show_app_icon = false, scroll_width = width or 200, colors = { track = "#000001" },
    })
    local elements = media.get_status_elements(cfg)
    for i, element in ipairs(elements) do
      if element.Foreground and element.Foreground.Color == "#000001" then return elements[i + 1].Text end
    end
  end
  local cases = {
    { "a\255b|c|true|x", "a\239\191\189b — c" },
    { "\192\155[31m|c|true|x", "\239\191\189\239\191\189[31m — c" },
    { "\237\160\128|c|true|x", "\239\191\189\239\191\189\239\191\189 — c" },
    { "abc\226\128\174def\226\129\166g\226\129\169|c|true|x", "abcdefg — c" },
    { "שלום עולם|אמן|true|x", "שלום עולם — אמן" },
  }
  for _, case in ipairs(cases) do
    local shown = track_of(case[1])
    assert(shown == case[2], string.format("track %q: got %q, want %q", case[1], tostring(shown), case[2]))
  end
  -- The marquee too: a stray continuation byte after ASCII made an invalid unit.
  for _, line in ipairs({ "a\128\128bcdefgh|c|true|x", string.rep("\255", 40) .. "|c|true|x" }) do
    local shown = track_of(line, 3)
    assert(utf8.len(shown), string.format("scrolled %q: invalid UTF-8 %q", line, shown))
  end
end

-- Seeded property test: whatever bytes the helper prints, the status never
-- raises, stays valid UTF-8, carries no C0/C1 control or bidi override, and
-- the title stays within scroll_width cells. TEST_SEED reproduces a failure.
do
  local seed = tonumber(os.getenv("TEST_SEED")) or 20261216
  math.randomseed(seed)
  local pieces = {
    "a", "Z", " ", "|", "true", "false", "com.apple.Music", "\27", "\27[", "\27]52;c;", "\7", "\27\\",
    "\0", "\r\n", "\t", "\127", "\194\155", "\194\157", "\194", "\192\155", "\224\128", "\255", "\128",
    "\237\160\128", "\244\144\128\128", "\226\128\174", "\226\129\166", "é", "e\204\129", "東京", "🎵",
    "👩‍👩‍👧", "שלום", "مرحبا", "%", "%1", "\n", "spotify", "chromium.instance42", ".instance", "playerctld",
  }
  local function cells(value)
    local total = 0
    for _ in value:gmatch("[\0-\127\194-\244][\128-\191]*") do total = total + 1 end
    return total
  end
  local function random_bytes(count)
    local parts = {}
    for _ = 1, math.random(0, count) do parts[#parts + 1] = pieces[math.random(#pieces)] end
    return table.concat(parts)
  end
  -- Mostly well-formed records with hostile fields, sometimes raw bytes.
  local function random_line()
    if math.random() < 0.15 then return random_bytes(24) end
    return table.concat({
      random_bytes(16), random_bytes(8), math.random() < 0.5 and "true" or "false", random_bytes(3),
    }, "|")
  end
  for iteration = 1, 400 do
    -- Both backends print the same record; Linux adds player-name icons.
    wezterm.target_triple = math.random() < 0.5 and "x86_64-unknown-linux-gnu" or "aarch64-apple-darwin"
    media = load_plugin()
    helper_output = random_line()
    local width = math.random(1, 12)
    local cfg = media.apply_to_config({}, {
      helper_dir = "/fixture", helper_mode = "oneshot", refresh_interval = 0, skip_handler = true,
      keys = false, show_app_icon = math.random() < 0.5, scroll_width = width, scroll_speed = math.random(1, 4),
      colors = { track = "#000001" },
    })
    for _ = 1, 3 do
      clock_ms = clock_ms + cfg.update_interval
      local ok, elements = pcall(media.get_status_elements, cfg)
      local where = string.format("seed %d, iteration %d, output %q", seed, iteration, helper_output)
      assert(ok, where .. ": raised " .. tostring(elements))
      for i, element in ipairs(elements) do
        local text = element.Text
        if text then
          assert(utf8.len(text), where .. ": invalid UTF-8 " .. string.format("%q", text))
          assert(not text:find("[\0-\31\127]") and not text:find("\194[\128-\159]"),
            where .. ": control character in " .. string.format("%q", text))
          assert(not text:find("\226\128[\170-\174]") and not text:find("\226\129[\166-\169]"),
            where .. ": bidi control in " .. string.format("%q", text))
          if elements[i - 1] and elements[i - 1].Foreground and elements[i - 1].Foreground.Color == "#000001" then
            -- Without column_width the plugin counts one cell per character.
            assert(cells(text) <= width, where .. ": title wider than scroll_width")
          end
        end
      end
    end
  end
  wezterm.target_triple = "aarch64-apple-darwin"
end

-- A wall clock that steps back (NTP, a restored VM) must not freeze the
-- helper schedule until it catches up: one-shot queries, the heartbeat and
-- watcher restarts all go on, and a cache stamped in the future is not shown.
do
  local real_time = os.time
  local fake_now = real_time()
  os.time = function(t) if t then return real_time(t) end return fake_now end -- luacheck: ignore

  media = load_plugin()
  calls = {}
  helper_output = "Song|Artist|true|com.apple.Music"
  local cfg = media.apply_to_config({}, {
    helper_dir = "/fixture", helper_mode = "oneshot", refresh_interval = 60, skip_handler = true, keys = false,
  })
  media.get_status_elements(cfg)
  fake_now = fake_now - 3600
  helper_output = "Next|Artist|true|com.apple.Music"
  local shown = texts(media.get_status_elements(cfg))
  assert(#calls == 2, "a clock step back must not stop one-shot queries, got " .. #calls)
  assert(shown:find("Next", 1, true), "one-shot must show the current track after a clock step back")

  media = load_plugin()
  background = {}
  local dir = cache_dir .. "/clock"
  assert(os.execute("mkdir -p '" .. dir .. "'"))
  local watch_cfg = media.apply_to_config({}, {
    helper_dir = "/fixture", cache_dir = dir, skip_handler = true, keys = false,
  })
  media.get_status_elements(watch_cfg)
  assert(#background == 1, "watcher must start")
  fake_now = fake_now - 3600
  os.remove(dir .. "/nowplaying.heartbeat")
  media.get_status_elements(watch_cfg)
  assert(#background == 2, "a clock step back must not stop watcher restarts")
  local beat_file = io.open(dir .. "/nowplaying.heartbeat")
  assert(beat_file, "a clock step back must not stop the heartbeat")
  beat_file:close()

  local out = assert(io.open(dir .. "/nowplaying.out", "w"))
  out:write((fake_now + 3600) .. "\nGhost|Band|true|com.apple.Music\n")
  out:close()
  assert(#media.get_status_elements(watch_cfg) == 0, "a cache stamped an hour ahead must not be shown")

  os.time = real_time -- luacheck: ignore
end

-- `apps` adds or overrides the icon and color per bundle ID; a partial entry
-- keeps the rest from the built-in map or the default.
do
  local function app_of(bundle_id, apps)
    media = load_plugin()
    helper_output = "Song||true|" .. bundle_id
    local elements = media.get_status_elements(media.apply_to_config({}, {
      helper_dir = "/fixture", helper_mode = "oneshot", refresh_interval = 0, skip_handler = true,
      keys = false, apps = apps,
    }))
    return elements[2].Text, elements[1].Foreground.Color
  end
  local icon, color = app_of("com.tidal.desktop")
  assert(icon == "󰝚 " and color == "#bb9af7", "unknown app: default icon")
  icon, color = app_of("com.tidal.desktop", { ["com.tidal.desktop"] = { icon = "T", color = "#000003" } })
  assert(icon == "T " and color == "#000003", "apps adds an app")
  icon, color = app_of("com.spotify.client", { ["com.spotify.client"] = { color = "#000004" } })
  assert(icon == "󰓇 " and color == "#000004", "a partial entry keeps the built-in icon")
  icon = app_of("org.videolan.vlc", { ["org.videolan.vlc"] = { color = 5 }, [1] = "x", bad = "x" })
  assert(icon == "󰝚 ", "odd apps entries fall back instead of raising")
  icon, color = app_of("app.zen-browser.zen")
  assert(icon == "󰖟 " and color == "#9ece6a", "more browsers get the browser icon")
end

-- Where no helper can run (Windows), no keys are bound: a shared config
-- keeps those chords for other things.
do
  wezterm.target_triple = "x86_64-pc-windows-msvc"
  media = load_plugin()
  local windows_config = {}
  local opts = media.apply_to_config(windows_config, { helper_dir = "/fixture", skip_handler = true, keys = {} })
  assert(windows_config.keys == nil, "no media keys where nothing can run")
  media.setup_keys(windows_config, "LEADER", opts)
  assert(windows_config.keys == nil, "setup_keys must not bind keys where nothing can run")
  wezterm.target_triple = "aarch64-apple-darwin"
end

-- Linux: Now Playing from MPRIS through helpers/nowplaying-mpris.
do
  wezterm.target_triple = "x86_64-unknown-linux-gnu"
  local function linux_status(opts, output)
    media = load_plugin()
    calls = {}
    helper_output = output
    local cfg = media.apply_to_config({}, opts)
    return media, cfg, texts(media.get_status_elements(cfg))
  end

  local _, _, shown = linux_status({ helper_dir = "/fixture", helper_mode = "oneshot", skip_handler = true,
    show_app_icon = false, scroll_width = 100 }, "Song|Artist|true|spotify")
  assert(calls[1][1] == "/fixture/nowplaying-mpris" and #calls[1] == 1, "Linux runs nowplaying-mpris")
  assert(shown:find("Song — Artist", 1, true), "Linux track shown: " .. shown)

  -- players / ignore_players reach the helper as one argument each; bad
  -- names are dropped, strings and lists both work.
  linux_status({ helper_dir = "/fixture", helper_mode = "oneshot", skip_handler = true,
    players = { "spotify", "%any", "bad name", "-x;rm", 5 }, ignore_players = "firefox, chromium" }, "")
  assert(table.concat(calls[1], " ") ==
    "/fixture/nowplaying-mpris --players spotify,%any --ignore firefox,chromium",
    "player options: " .. table.concat(calls[1], " "))
  linux_status({ helper_dir = "/fixture", helper_mode = "oneshot", skip_handler = true,
    players = { "-bad" }, ignore_players = {} }, "")
  assert(#calls[1] == 1, "no valid names: no player options")

  -- Player instances map to icons by name; `apps` works with player names.
  local function icon_of(player, apps)
    local _, _, text = linux_status({ helper_dir = "/fixture", helper_mode = "oneshot", skip_handler = true,
      apps = apps, scroll_width = 100 }, "Song|Artist|true|" .. player)
    return text:match("^(.-) ")
  end
  assert(icon_of("spotify") == "󰓇", "spotify icon")
  assert(icon_of("chromium.instance4242") == "󰖟", "instance suffix stripped for the icon")
  assert(icon_of("firefox.instance_1_92") == "󰖟", "firefox instance")
  assert(icon_of("org.gnome.Music") == "󰎆", "dotted player names are not cut")
  assert(icon_of("mystery") == "󰝚", "unknown players get the default icon")
  assert(icon_of("mpv", { mpv = { icon = "M" } }) == "M", "apps entries use player names")

  -- Watch mode: the Linux helper with the watch arguments after the options,
  -- and the cache under XDG_CACHE_HOME or ~/.cache.
  media = load_plugin()
  background = {}
  local linux_watch = media.apply_to_config({}, { helper_dir = "/fixture", cache_dir = cache_dir,
    skip_handler = true, keys = false, players = "spotify" })
  media.get_status_elements(linux_watch)
  assert(table.concat(background[1], " ") == "/fixture/nowplaying-mpris --players spotify --watch "
    .. cache_dir .. "/nowplaying.out " .. cache_dir .. "/nowplaying.heartbeat 1",
    "Linux watcher command: " .. table.concat(background[1] or {}, " "))
  local default_cache = media.apply_to_config({}, { skip_handler = true, keys = false }).cache_dir
  local xdg = os.getenv("XDG_CACHE_HOME")
  local expected_cache = (xdg and xdg ~= "" and xdg or os.getenv("HOME") .. "/.cache") .. "/wezterm-media"
  assert(default_cache == expected_cache, "Linux cache dir: " .. default_cache)

  -- No volume on Linux: osascript is never run.
  calls = {}
  linux_status({ helper_dir = "/fixture", helper_mode = "oneshot", skip_handler = true, show_volume = true },
    "Song|Artist|true|spotify")
  for _, command in ipairs(calls) do assert(command[1] ~= "osascript", "no osascript on Linux") end

  -- Keys are opt-in on Linux: the default options bind nothing.
  media = load_plugin()
  local linux_config = {}
  local opts = media.apply_to_config(linux_config, { helper_dir = "/fixture", skip_handler = true })
  assert(linux_config.keys == nil, "no media keys on Linux by default")

  -- An explicit keys table binds play/pause, next and previous to playerctl,
  -- aimed at the player on show; no volume keys.
  media = load_plugin()
  helper_output = "Song|Artist|true|chromium.instance42"
  linux_config = {}
  opts = media.apply_to_config(linux_config, { helper_dir = "/fixture", skip_handler = true,
    helper_mode = "oneshot", refresh_interval = 0, keys = {}, players = { "spotify", "%any" } })
  assert(#linux_config.keys == 3, "three playerctl bindings")
  assert(linux_config.keys[1].key == "Space" and linux_config.keys[1].mods == "OPT|SHIFT", "default chord")
  calls = {}
  linux_config.keys[1].action()
  assert(table.concat(calls[1], " ") == "playerctl --player=spotify,%any play-pause",
    "before anything is shown, keys follow `players`: " .. table.concat(calls[1], " "))
  media.get_status_elements(opts)
  calls = {}
  linux_config.keys[1].action()
  linux_config.keys[2].action()
  linux_config.keys[3].action()
  assert(table.concat(calls[1], " ") == "playerctl --player=chromium.instance42 play-pause", "play/pause")
  assert(table.concat(calls[2], " ") == "playerctl --player=chromium.instance42 next", "next")
  assert(table.concat(calls[3], " ") == "playerctl --player=chromium.instance42 previous", "previous")

  -- A hostile player ID never becomes a playerctl option.
  helper_output = "Song|Artist|true|--player=evil x"
  media.get_status_elements(opts)
  calls = {}
  linux_config.keys[1].action()
  assert(table.concat(calls[1], " ") == "playerctl --player=spotify,%any play-pause", "invalid ID ignored")

  -- setup_keys is an explicit call, so it binds on Linux too.
  media = load_plugin()
  local leader_linux = {}
  media.setup_keys(leader_linux, "LEADER", { helper_dir = "/fixture" })
  assert(#leader_linux.keys == 3, "setup_keys binds three keys on Linux")
  calls = {}
  leader_linux.keys[2].action()
  assert(table.concat(calls[1], " ") == "playerctl next", "leader next runs playerctl")

  -- When falling back from the shown player, Linux media keys honor
  -- ignore_players via --ignore-player so ignored players are not controlled.
  media = load_plugin()
  local ignored_cfg = {}
  local ignored_opts = media.apply_to_config(ignored_cfg, {
    helper_dir = "/fixture", skip_handler = true, helper_mode = "oneshot", refresh_interval = 0,
    keys = {}, players = { "spotify", "%any" }, ignore_players = { "kdeconnect", "firefox" },
  })
  calls = {}
  ignored_cfg.keys[1].action()
  assert(table.concat(calls[1], " ") == "playerctl --player=spotify,%any --ignore-player=kdeconnect,firefox play-pause",
    "fallback keys must pass --ignore-player: " .. table.concat(calls[1], " "))
  helper_output = "Song|Artist|true|spotify"
  media.get_status_elements(ignored_opts)
  calls = {}
  ignored_cfg.keys[1].action()
  assert(table.concat(calls[1], " ") == "playerctl --player=spotify play-pause",
    "explicit shown player needs no --ignore-player: " .. table.concat(calls[1], " "))

  media = load_plugin()
  local ignored_leader = {}
  media.setup_keys(ignored_leader, "LEADER", { helper_dir = "/fixture", ignore_players = "kdeconnect" })
  calls = {}
  ignored_leader.keys[1].action()
  assert(table.concat(calls[1], " ") == "playerctl --ignore-player=kdeconnect play-pause",
    "setup_keys fallback must pass --ignore-player: " .. table.concat(calls[1], " "))
  wezterm.target_triple = "aarch64-apple-darwin"
end

os.execute("rm -rf '" .. cache_dir .. "'")
print("ok")
