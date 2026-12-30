-- wezterm-media: System-wide Now Playing status bar and media controls
-- https://github.com/KevinTCoughlin/wezterm-media
-- SPDX-License-Identifier: MIT

local wezterm = require("wezterm")

-- WezTerm's Lua state has no `debug` library. require(), which
-- wezterm.plugin.require uses, passes this file's path as the second chunk
-- argument; debug.getinfo is only a fallback for loaders that pass nothing.
local source = select(2, ...)
if type(source) ~= "string" and type(debug) == "table" then
  source = debug.getinfo(1, "S").source:gsub("^@", "")
end
local plugin_dir = assert(type(source) == "string" and source:match("^(.*[/\\])"),
  "unable to determine plugin directory")
local utils = dofile(plugin_dir .. "lib.lua")

local M = {}

-- Default configuration
local defaults = {
  scroll_speed = 3,
  scroll_width = 35,
  scroll_padding = "  ·  ",
  update_interval = 500,   -- ms between status redraws (animation speed)
  refresh_interval = 1,    -- seconds between Now Playing queries
  helper_mode = "watch",   -- "watch": one long-lived helper; "oneshot": run per refresh
  eq_style = "wave",
  skip_handler = false,    -- true: don't register update-status (compose it yourself)
  show_app_icon = true,
  show_controls = false,
  show_volume = false,
  show_date = false,
  date_format = "%a %b %-d %H:%M",
  separator = "  │  ",
  apps = {},               -- bundle ID (Linux: player name) -> { icon = ..., color = ... }
  players = nil,           -- Linux: MPRIS player names, most preferred first ("spotify", "%any")
  ignore_players = nil,    -- Linux: MPRIS player names never to show
  colors = {
    eq = nil,              -- nil: use the app's color
    track = "#c0caf5",
    controls = "#7dcfff",
    play = "#9ece6a",
    pause = "#f7768e",
    volume = "#bb9af7",
    date = "#565f89",
  },
  keys = {
    mods = "OPT|SHIFT",
    play_pause = "Space",
    next_track = "n",
    prev_track = "p",
    vol_up = "=",
    vol_down = "-",
  },
}

-- Equalizer animation frames
local eq_styles = {
  wave = { "∿∿∿", "∾∿∿", "∿∾∿", "∿∿∾" },
  thin = { "▏▎▍", "▎▍▌", "▍▌▋", "▌▋▊", "▋▊▉", "▊▉▊", "▉▊▋", "▊▋▌", "▋▌▍", "▌▍▎", "▍▎▏", "▎▏▎" },
  classic = { "▁▃▅", "▂▅▃", "▃▂▅", "▅▃▂", "▃▅▃", "▂▃▅" },
  dots = { "●○●", "○●○", "●●○", "○●●", "●○○", "○○●" },
  mini = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" },
}

local icons = {
  prev = "󰒮",
  play = "󰐊",
  pause = "󰏤",
  next = "󰒭",
  vol_mute = "󰖁",
  vol_low = "󰕿",
  vol_med = "󰖀",
  vol_high = "󰕾",
}

-- App bundle ID to icon/color mapping
local app_icons = {
  ["com.apple.Music"] = { icon = "󰎆", color = "#7aa2f7" },
  ["com.apple.TV"] = { icon = "󰕼", color = "#f7768e" },
  ["com.apple.podcasts"] = { icon = "󰦔", color = "#e0af68" },
  ["com.spotify.client"] = { icon = "󰓇", color = "#1DB954" },
  ["com.google.Chrome"] = { icon = "󰖟", color = "#9ece6a" },
  ["org.mozilla.firefox"] = { icon = "󰖟", color = "#9ece6a" },
  ["com.apple.Safari"] = { icon = "󰖟", color = "#9ece6a" },
  ["com.microsoft.edgemac"] = { icon = "󰖟", color = "#9ece6a" },
  ["com.brave.Browser"] = { icon = "󰖟", color = "#9ece6a" },
  ["company.thebrowser.Browser"] = { icon = "󰖟", color = "#9ece6a" }, -- Arc
  ["org.chromium.Chromium"] = { icon = "󰖟", color = "#9ece6a" },
  ["com.google.Chrome.canary"] = { icon = "󰖟", color = "#9ece6a" },
  ["org.mozilla.firefoxdeveloperedition"] = { icon = "󰖟", color = "#9ece6a" },
  ["com.apple.SafariTechnologyPreview"] = { icon = "󰖟", color = "#9ece6a" },
  ["com.vivaldi.Vivaldi"] = { icon = "󰖟", color = "#9ece6a" },
  ["com.operasoftware.Opera"] = { icon = "󰖟", color = "#9ece6a" },
  ["app.zen-browser.zen"] = { icon = "󰖟", color = "#9ece6a" },
  ["com.kagi.kagimacOS"] = { icon = "󰖟", color = "#9ece6a" }, -- Orion
  -- Linux: MPRIS player names, without any ".instance…" suffix.
  ["spotify"] = { icon = "󰓇", color = "#1DB954" },
  ["firefox"] = { icon = "󰖟", color = "#9ece6a" },
  ["chromium"] = { icon = "󰖟", color = "#9ece6a" },
  ["chrome"] = { icon = "󰖟", color = "#9ece6a" },
  ["brave"] = { icon = "󰖟", color = "#9ece6a" },
  ["vivaldi"] = { icon = "󰖟", color = "#9ece6a" },
  ["opera"] = { icon = "󰖟", color = "#9ece6a" },
  ["edge"] = { icon = "󰖟", color = "#9ece6a" },
  ["zen"] = { icon = "󰖟", color = "#9ece6a" },
  ["vlc"] = { icon = "󰕼", color = "#e0af68" },
  ["mpv"] = { icon = "󰕼", color = "#bb9af7" },
  ["rhythmbox"] = { icon = "󰎆", color = "#7aa2f7" },
  ["elisa"] = { icon = "󰎆", color = "#7aa2f7" },
  ["strawberry"] = { icon = "󰎆", color = "#7aa2f7" },
  ["audacious"] = { icon = "󰎆", color = "#7aa2f7" },
  ["org.gnome.Music"] = { icon = "󰎆", color = "#7aa2f7" },
  ["io.bassi.Amberol"] = { icon = "󰎆", color = "#7aa2f7" },
}

local default_icon = { icon = "󰝚", color = "#bb9af7" }

-- Internal state
local state = {
  last_track = "",
  scroll_since = nil,      -- ms clock when the current track started scrolling
  eq_since = nil,          -- ms clock the equalizer animation counts from
  marquee_key = nil,
  track_cells = 0,
  units = nil,
  now_playing = nil,
  queried_at = nil,
  heartbeat_at = nil,
  spawned_at = nil,
  volume = nil,
  volume_at = nil,
}
local warned_unsupported = false
local helper_error_reported = false

local function default_helper_dir()
  return plugin_dir .. "../helpers"
end

local function is_macos()
  return type(wezterm.target_triple) == "string"
    and wezterm.target_triple:find("apple%-darwin") ~= nil
end

local function is_linux()
  return type(wezterm.target_triple) == "string"
    and wezterm.target_triple:find("linux") ~= nil
end

-- Must match CACHE_ROOT in helpers/nowplaying on macOS. On Linux the
-- watcher creates the directory it is given.
local function default_cache_dir()
  local base = os.getenv("XDG_CACHE_HOME")
  if not base or base == "" then
    base = (os.getenv("HOME") or "") .. (is_linux() and "/.cache" or "/Library/Caches")
  end
  return base .. "/wezterm-media"
end

-- MPRIS player names as `playerctl -l` prints them, or "%any".
local function valid_player_name(name)
  return type(name) == "string" and (name == "%any" or name:match("^[%w_][%w_.%-]*$") ~= nil)
end

-- `players` / `ignore_players`: a list or a comma-separated string, to the
-- comma-separated form the helper takes. Invalid names are dropped; nil when
-- nothing is left.
local function player_list(value)
  if type(value) == "string" then
    local list = {}
    for name in value:gmatch("[^,%s]+") do table.insert(list, name) end
    value = list
  end
  if type(value) ~= "table" then return nil end
  local names = {}
  for _, name in ipairs(value) do
    if valid_player_name(name) then
      table.insert(names, name)
    else
      wezterm.log_error("wezterm-media: ignoring invalid player name " .. string.format("%q", tostring(name)))
    end
  end
  return #names > 0 and table.concat(names, ",") or nil
end

-- Terminal cells a character takes. WezTerm's column_width knows wide (East
-- Asian, emoji) and zero-width (combining) characters; without it, one each.
local function char_cells(ch)
  if type(wezterm.column_width) == "function" then
    local ok, width = pcall(wezterm.column_width, ch)
    if ok and type(width) == "number" then return math.max(0, width) end
  end
  return 1
end

-- Split text into display units, each a character plus any zero-width
-- modifiers (combining marks, variation selectors), skin-tone modifiers,
-- paired Regional Indicator flags, and ZWJ-joined components, so the marquee
-- never detaches a modifier or splits a multi-scalar emoji and measures each
-- cluster's combined cell width (e.g. "❤️", "👍🏽", "🇺🇸" are 2 cells).
-- Returns the units and their total width in cells.
local function display_units(value)
  local has_column_width = type(wezterm.column_width) == "function"
  local units, total = {}, 0
  local pending_ri = false
  for ch in value:gmatch("[\0-\127\194-\244][\128-\191]*") do
    local width = char_cells(ch)
    -- Skin-tone modifiers can occupy cells on their own but modify the preceding emoji.
    local skin_tone = ch:match("^\240\159\143[\187-\191]$")  -- U+1F3FB..U+1F3FF
    -- Regional Indicators pair in twos for country/region flags (U+1F1E6..U+1F1FF).
    local ri = has_column_width and ch:match("^\240\159\135[\166-\191]$") ~= nil
    -- ASCII cannot continue an emoji ZWJ sequence, including the artist separator space.
    local joined = #units > 0 and ch:byte() >= 128 and units[#units].text:sub(-3) == "\226\128\141"
    if #units > 0 and (width == 0 or (has_column_width and
        (skin_tone or (ri and pending_ri) or joined))) then
      local unit = units[#units]
      unit.text = unit.text .. ch
      local combined = char_cells(unit.text)
      total = total - unit.width + combined
      unit.width = combined
      pending_ri = false
    else
      table.insert(units, { text = ch, width = width })
      total = total + width
      pending_ri = ri
    end
  end
  return units, total
end

-- The `width` cells of the repeating `units` that start at unit `position`,
-- padded with spaces when a wide character does not fit at the end.
local function marquee_window(units, position, width)
  local parts, used = {}, 0
  for i = 0, #units - 1 do
    local unit = units[(position + i) % #units + 1]
    if used + unit.width > width then break end
    table.insert(parts, unit.text)
    used = used + unit.width
  end
  return table.concat(parts) .. string.rep(" ", width - used)
end

-- Wall clock in milliseconds. wezterm.time gives sub-second precision;
-- os.time() (whole seconds) is the fallback for WezTerm builds without it.
local function now_ms()
  local time = wezterm.time
  if type(time) == "table" and type(time.now) == "function" then
    local ok, stamp = pcall(function() return time.now():format("%s%.3f") end)
    local seconds = ok and tonumber(stamp)
    if seconds then return seconds * 1000 end
  end
  return os.time() * 1000
end

-- Animation frames since `since`, one per `interval` ms. Every window's
-- update-status handler renders the status (and a composed bar may render it
-- more often), so counting renders would animate N times too fast with N
-- windows. Frames come from the clock instead. Returns the frame
-- count and the anchor, reset if the clock went backwards.
local function frames_since(since, now, interval)
  if not since or now < since then return 0, now end
  return math.floor((now - since) / interval), since
end

-- A whole number in [low, high]; `default` for anything that is not a number.
local function whole(value, default, low, high)
  value = tonumber(value)
  if not value or value ~= value then return default end
  return math.tointeger(math.floor(math.min(math.max(value, low), high)))
end

local function copy(tbl)
  local out = {}
  for k, v in pairs(tbl) do out[k] = v end
  return out
end

-- Merge user options over defaults. `colors` and `keys` merge per field;
-- `keys = false` disables the default bindings.
local function merge_opts(opts)
  opts = opts or {}
  local merged = copy(defaults)
  for k, v in pairs(opts) do merged[k] = v end

  merged.colors = copy(defaults.colors)
  if type(opts.colors) == "table" then
    for k, v in pairs(opts.colors) do merged.colors[k] = v end
  end

  -- `apps` entries may set just icon or just color; the rest comes from the
  -- built-in entry for that bundle ID, or the default icon.
  merged.apps = {}
  if type(opts.apps) == "table" then
    for bundle_id, app in pairs(opts.apps) do
      if type(bundle_id) == "string" and type(app) == "table" then
        local base = app_icons[bundle_id] or default_icon
        merged.apps[bundle_id] = {
          icon = type(app.icon) == "string" and app.icon or base.icon,
          color = type(app.color) == "string" and app.color or base.color,
        }
      end
    end
  end

  if opts.keys == false then
    merged.keys = false
  else
    merged.keys = copy(defaults.keys)
    if type(opts.keys) == "table" then
      for k, v in pairs(opts.keys) do merged.keys[k] = v end
    end
  end

  -- config.status_update_interval must be an integer: WezTerm rejects the
  -- whole config for a float, even 500.0.
  local update_interval = math.tointeger(
    math.floor(tonumber(merged.update_interval) or defaults.update_interval))
  merged.update_interval = math.max(250, update_interval or defaults.update_interval)
  merged.scroll_width = whole(merged.scroll_width, defaults.scroll_width, 1, 1000)
  merged.scroll_speed = whole(merged.scroll_speed, defaults.scroll_speed, 1, 1000)
  if type(merged.scroll_padding) ~= "string" then merged.scroll_padding = defaults.scroll_padding end
  merged.refresh_interval = math.max(0, tonumber(merged.refresh_interval) or defaults.refresh_interval)
  merged.players = player_list(merged.players)
  merged.ignore_players = player_list(merged.ignore_players)
  -- On Linux the media keys are opt-in: only an explicit `keys` table binds them.
  merged.keys_explicit = type(opts.keys) == "table"
  merged.helper_dir = merged.helper_dir or default_helper_dir()
  merged.cache_dir = merged.cache_dir or default_cache_dir()
  merged._wezterm_media_merged = true
  return merged
end

-- Replace each byte that is not part of a valid UTF-8 sequence with U+FFFD.
-- WezTerm only accepts valid UTF-8 status text and raises on anything else,
-- which would take the whole bar (date, other plugins) down with it.
local function valid_utf8(value)
  if utf8.len(value) then return value end
  local parts, i = {}, 1
  while i <= #value do
    local ok, bad = utf8.len(value, i)
    if ok then
      table.insert(parts, value:sub(i))
      break
    end
    table.insert(parts, value:sub(i, bad - 1))
    table.insert(parts, "\239\191\189")
    i = bad + 1
  end
  return table.concat(parts)
end

-- Track metadata is untrusted (any app or web page can set it) and the
-- status bar interprets escape sequences, so blank out C0/C1 controls, after
-- repairing the UTF-8 so an overlong or stray byte cannot hide one. Bidi
-- embeddings, overrides and isolates are dropped too: unterminated, they
-- would reorder the rest of the bar.
local function clean_text(value)
  return (valid_utf8(value)
    :gsub("[\0-\31\127]", " ")
    :gsub("\194[\128-\159]", " ")
    :gsub("\226\128[\170-\174]", "")
    :gsub("\226\129[\166-\169]", ""))
end

local function parse_now_playing(output)
  local result = clean_text(output or "")
    :gsub("^%s*(.-)%s*$", "%1")
  if result == "" then return nil end

  local title, artist, playing, bundle_id = result:match("^([^|]*)|([^|]*)|([^|]*)|(.*)$")
  if not title or title == "" then return nil end

  local track = artist ~= "" and (title .. " — " .. artist) or title
  return { track = track, is_playing = playing == "true", bundle_id = bundle_id }
end

-- True when `interval` seconds have passed since `since`, or it never ran.
-- A clock that stepped back (NTP, a restored VM) also counts as due: the
-- difference would otherwise stay negative, and "not yet", until the clock
-- caught up again.
local function due(since, now, interval)
  return not since or now < since or now - since >= interval
end

-- The Now Playing helper for this platform, with `extra` arguments after the
-- options. macOS: nowplaying (MediaRemote); Linux: nowplaying-mpris (MPRIS).
local function helper_command(cfg, extra)
  local command
  if is_linux() then
    command = { cfg.helper_dir .. "/nowplaying-mpris" }
    if cfg.players then
      table.insert(command, "--players")
      table.insert(command, cfg.players)
    end
    if cfg.ignore_players then
      table.insert(command, "--ignore")
      table.insert(command, cfg.ignore_players)
    end
  else
    command = { cfg.helper_dir .. "/nowplaying" }
  end
  for _, arg in ipairs(extra or {}) do table.insert(command, arg) end
  return command
end

-- One-shot mode: run the helper at most once per refresh_interval.
local function query_oneshot(cfg, now)
  if not due(state.queried_at, now, cfg.refresh_interval) then
    return state.now_playing
  end
  state.queried_at = now

  local success, output, stderr = utils.safe_run(helper_command(cfg))
  if not success or not output then
    if not helper_error_reported and stderr and stderr ~= "" then
      wezterm.log_error("nowplaying helper failed: " .. stderr)
      helper_error_reported = true
    end
    state.now_playing = nil
    return nil
  end
  helper_error_reported = false
  state.now_playing = parse_now_playing(output)
  return state.now_playing
end

-- Watch mode: a single `nowplaying --watch` process keeps a cache file
-- fresh; each tick only reads that file. The heartbeat file tells the
-- watcher WezTerm is still around; it exits on its own once we stop touching it.
local function query_watch(cfg, now)
  local interval = math.max(0.25, cfg.refresh_interval)
  local output_path = cfg.cache_dir .. "/nowplaying.out"
  local heartbeat_path = cfg.cache_dir .. "/nowplaying.heartbeat"

  if due(state.heartbeat_at, now, 5) then
    local beat = io.open(heartbeat_path, "w")
    if beat then
      beat:write(tostring(now))
      beat:close()
      state.heartbeat_at = now
    end
  end

  local stamp, payload
  local file = io.open(output_path, "r")
  if file then
    stamp = tonumber(file:read("l"))
    -- The rest of the file: a line break that slipped into the metadata is
    -- blanked by parse_now_playing instead of cutting the record short.
    payload = file:read("a")
    file:close()
  end

  -- A stamp from the future (the clock stepped back) is as suspect as an old one.
  if stamp and math.abs(now - stamp) <= math.max(5, interval * 3) then
    return parse_now_playing(payload)
  end

  -- Missing or stale: (re)start the watcher, at most every 10 seconds.
  if due(state.spawned_at, now, 10) then
    state.spawned_at = now
    local command = helper_command(cfg, { "--watch", output_path, heartbeat_path, tostring(interval) })
    local helper = command[1]
    -- Raises when the helper is missing or not executable.
    local ok, err = pcall(wezterm.background_child_process, command)
    if ok then
      helper_error_reported = false
    elseif not helper_error_reported then
      wezterm.log_error("nowplaying helper failed: " .. helper .. ": "
        .. tostring(err):match("^[^\n]*"))
      helper_error_reported = true
    end
  end
  return nil
end

-- Logs once that this platform is unsupported; true on macOS and Linux.
local function supported()
  if is_macos() or is_linux() then return true end
  if not warned_unsupported then
    wezterm.log_error("wezterm-media is only supported on macOS and Linux")
    warned_unsupported = true
  end
  return false
end

local function get_now_playing(cfg)
  if not supported() then return nil end

  local now = os.time()
  if cfg.helper_mode == "oneshot" then
    state.shown = query_oneshot(cfg, now)
  else
    state.shown = query_watch(cfg, now)
  end
  return state.shown
end

-- System output volume (0-100), refreshed at most every 5 seconds. macOS only.
local function get_volume(cfg)
  if not is_macos() then return nil end
  local now = os.time()
  if not due(state.volume_at, now, math.max(5, cfg.refresh_interval)) then
    return state.volume
  end
  state.volume_at = now
  local ok, out = utils.safe_run({
    "osascript",
    "-e", "set s to get volume settings",
    "-e", "if output muted of s then return 0",
    "-e", "return output volume of s",
  })
  state.volume = ok and tonumber((out or ""):match("%d+")) or nil
  return state.volume
end

local function volume_icon(volume)
  if volume == 0 then return icons.vol_mute end
  if volume <= 33 then return icons.vol_low end
  if volume <= 66 then return icons.vol_med end
  return icons.vol_high
end

-- On Linux the ID is an MPRIS player instance ("chromium.instance42"); the
-- player name without the instance suffix also matches.
local function get_app_icon(bundle_id, cfg)
  local app = cfg.apps[bundle_id] or app_icons[bundle_id]
  if app or type(bundle_id) ~= "string" then return app or default_icon end
  local player = bundle_id:gsub("%.instance[%w_]*$", "")
  return cfg.apps[player] or app_icons[player] or default_icon
end

local function run_command(command, label)
  local ok, _, err = utils.safe_run(command)
  if not ok then
    wezterm.log_error(label .. " failed: " .. (err or "unknown error"))
  end
end

-- playerctl for the media keys on Linux. It targets the player on show (the
-- helper's last answer), else the `players` preference, else playerctl's
-- own choice (playerctld's most recent player when it runs), honoring
-- `ignore_players` whenever falling back from a specific shown player.
local function playerctl_command(cfg, verb)
  local command = { "playerctl" }
  local shown = state.shown and state.shown.bundle_id
  if valid_player_name(shown) and shown ~= "%any" then
    table.insert(command, "--player=" .. shown)
  else
    if cfg and cfg.players then
      table.insert(command, "--player=" .. cfg.players)
    end
    if cfg and cfg.ignore_players then
      table.insert(command, "--ignore-player=" .. cfg.ignore_players)
    end
  end
  table.insert(command, verb)
  return command
end

local function volume_command(delta)
  return {
    "osascript", "-e",
    string.format("set volume output volume ((output volume of (get volume settings)) %s %d)",
      delta < 0 and "-" or "+", math.abs(delta)),
  }
end

-- Build status bar elements.
-- Accepts the table returned by apply_to_config(), a plain options table,
-- or the older { config = ..., helper_dir = ... } form.
function M.get_status_elements(opts)
  opts = opts or {}
  local cfg = opts.config or opts
  if not cfg._wezterm_media_merged then
    cfg = merge_opts(cfg)
  end
  if opts.config and opts.helper_dir then
    cfg = copy(cfg)
    cfg.helper_dir = opts.helper_dir
  end

  local colors = cfg.colors
  local elements = {}
  local now_playing = get_now_playing(cfg)

  if now_playing then
    local track = now_playing.track
    local is_playing = now_playing.is_playing
    local app = get_app_icon(now_playing.bundle_id, cfg)
    local eq_frames = eq_styles[cfg.eq_style] or eq_styles.wave

    -- Animation is driven by the clock, not by render count (see frames_since).
    local now = now_ms()
    if track ~= state.last_track then
      state.last_track = track
      state.scroll_since = now
    end

    -- Scrolling marquee, sized in terminal cells. Units are cached per track.
    local display = track
    local key = track .. "\0" .. cfg.scroll_padding
    if key ~= state.marquee_key then
      state.marquee_key = key
      -- Keep padding separate so a trailing ZWJ cannot absorb its first cell.
      state.units, state.track_cells = display_units(track)
      local padding = display_units(cfg.scroll_padding)
      for _, unit in ipairs(padding) do table.insert(state.units, unit) end
    end
    if state.track_cells > cfg.scroll_width then
      local frames
      frames, state.scroll_since = frames_since(state.scroll_since, now, cfg.update_interval)
      local position = (frames % #state.units) * cfg.scroll_speed % #state.units
      display = marquee_window(state.units, position, cfg.scroll_width)
    end

    -- Animate equalizer
    local eq_count
    eq_count, state.eq_since = frames_since(state.eq_since, now, cfg.update_interval)
    local eq = is_playing and eq_frames[eq_count % #eq_frames + 1] or "⏸"

    if cfg.show_app_icon then
      table.insert(elements, { Foreground = { Color = app.color } })
      table.insert(elements, { Text = app.icon .. " " })
    end

    table.insert(elements, { Foreground = { Color = colors.eq or app.color } })
    table.insert(elements, { Text = eq .. "  " })

    if cfg.show_controls then
      table.insert(elements, { Foreground = { Color = colors.controls } })
      table.insert(elements, { Text = icons.prev .. " " })
      table.insert(elements, { Foreground = { Color = is_playing and colors.pause or colors.play } })
      table.insert(elements, { Text = (is_playing and icons.pause or icons.play) .. " " })
      table.insert(elements, { Foreground = { Color = colors.controls } })
      table.insert(elements, { Text = icons.next .. "  " })
    end

    table.insert(elements, { Foreground = { Color = colors.track } })
    table.insert(elements, { Text = display })

    if cfg.show_volume then
      local volume = get_volume(cfg)
      if volume then
        table.insert(elements, { Foreground = { Color = colors.volume } })
        table.insert(elements, { Text = "  " .. volume_icon(volume) })
      end
    end

    if cfg.show_date then
      table.insert(elements, { Foreground = { Color = colors.date } })
      table.insert(elements, { Text = cfg.separator })
    end
  end

  if cfg.show_date then
    table.insert(elements, { Foreground = { Color = colors.date } })
    table.insert(elements, { Text = wezterm.strftime(cfg.date_format) })
  end

  return elements
end

-- Alias for configs migrating from wezterm-apple-music.
M.get_elements = M.get_status_elements

-- Apply configuration to wezterm config
function M.apply_to_config(config, opts)
  local merged = merge_opts(opts)

  config.status_update_interval = merged.update_interval

  if not merged.skip_handler then
    wezterm.on("update-status", function(window, pane)
      local elements = M.get_status_elements(merged)
      window:set_right_status(#elements > 0 and wezterm.format(elements) or "")
    end)
  end

  -- macOS binds the keys by default. On Linux they run playerctl and are
  -- opt-in (an explicit `keys` table), so a config shared with other
  -- machines keeps those chords; volume stays with the desktop's own keys.
  -- Elsewhere nothing can run, and the bindings would only swallow keys.
  local bind_keys = merged.keys and supported() and (is_macos() or merged.keys_explicit)
  if bind_keys then
    config.keys = config.keys or {}
    local helper_dir = merged.helper_dir
    local k = merged.keys

    local bindings
    if is_macos() then
      bindings = {
        { key = k.play_pause, cmd = { helper_dir .. "/mediactl", "togglePlayPause" }, label = "play/pause" },
        { key = k.next_track, cmd = { helper_dir .. "/mediactl", "next" }, label = "next track" },
        { key = k.prev_track, cmd = { helper_dir .. "/mediactl", "previous" }, label = "previous track" },
        { key = k.vol_up, cmd = volume_command(10), label = "volume up" },
        { key = k.vol_down, cmd = volume_command(-10), label = "volume down" },
      }
    else
      bindings = {
        { key = k.play_pause, verb = "play-pause", label = "play/pause" },
        { key = k.next_track, verb = "next", label = "next track" },
        { key = k.prev_track, verb = "previous", label = "previous track" },
      }
    end
    for _, b in ipairs(bindings) do
      if b.key then
        table.insert(config.keys, {
          key = b.key,
          mods = k.mods,
          action = wezterm.action_callback(function()
            run_command(b.cmd or playerctl_command(merged, b.verb), b.label)
          end),
        })
      end
    end
  end

  return merged
end

-- Leader-style bindings matching wezterm-apple-music:
-- <mods> m play/pause, > next, < previous, + volume up, _ volume down.
-- `opts` may be the table returned by apply_to_config().
-- On Linux (an explicit call, so opt-in) the first three run playerctl.
function M.setup_keys(config, mods, opts)
  if not supported() then return end
  mods = mods or "LEADER"
  local helper_dir = (opts and opts.helper_dir) or default_helper_dir()
  config.keys = config.keys or {}

  local bindings
  if is_macos() then
    bindings = {
      { key = "m", cmd = { helper_dir .. "/mediactl", "togglePlayPause" }, label = "play/pause" },
      { key = ">", shift = true, cmd = { helper_dir .. "/mediactl", "next" }, label = "next track" },
      { key = "<", shift = true, cmd = { helper_dir .. "/mediactl", "previous" }, label = "previous track" },
      { key = "+", shift = true, cmd = volume_command(10), label = "volume up" },
      { key = "_", shift = true, cmd = volume_command(-10), label = "volume down" },
    }
  else
    local cfg = opts and opts._wezterm_media_merged and opts or merge_opts(opts)
    bindings = {
      { key = "m", verb = "play-pause", label = "play/pause" },
      { key = ">", shift = true, verb = "next", label = "next track" },
      { key = "<", shift = true, verb = "previous", label = "previous track" },
    }
    for _, b in ipairs(bindings) do
      local verb = b.verb
      b.cmd = function() return playerctl_command(cfg, verb) end
    end
  end
  for _, b in ipairs(bindings) do
    table.insert(config.keys, {
      key = b.key,
      mods = b.shift and (mods .. "|SHIFT") or mods,
      action = wezterm.action_callback(function()
        run_command(type(b.cmd) == "function" and b.cmd() or b.cmd, b.label)
      end),
    })
  end
end

return M
