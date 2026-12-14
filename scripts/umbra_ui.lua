-- umbra_ui.lua
-- Shared design tokens, settings persistence, accent switching, and hierarchy track coloring for Umbra.

local M = {}

M.EXT_SECTION = "Umbra_Theme"

M.DEFAULTS = {
  overlay_enabled  = "1",
  show_lufs        = "1",
  clip_lufs        = "1",        -- loudness line on clips (audio: from the file; instruments: recorded while playing)
  clip_wave        = "1",        -- recorded waveform on instrument (MIDI) clips
  overlay_scope    = "all",      -- "all", "selected", "buses"
  overlay_opacity  = "0.88",
  loudness_meters  = "0",        -- switch every track's meter to LUFS so loudness values are exact
  lufs_mode        = "M",        -- "M" (Momentary 400ms) or "S" (Short-term 3s)
  env_hover_points = "1",        -- hide unselected automation handle circles until mouse hovers an envelope
  color_mode       = "shade",    -- "shade", "gradient", "inherit"
  color_rules      = "1",
  auto_color       = "0",
}

function M.get(key)
  local v = reaper.GetExtState(M.EXT_SECTION, key)
  if v == nil or v == "" then return M.DEFAULTS[key] or "" end
  return v
end

function M.get_bool(key)
  return M.get(key) == "1"
end

function M.get_num(key, fallback)
  return tonumber(M.get(key)) or fallback or 0
end

function M.set(key, val)
  reaper.SetExtState(M.EXT_SECTION, key, tostring(val), true)
end

function M.set_bool(key, b)
  M.set(key, b and "1" or "0")
end

-- Load ReaImGui shim cleanly
function M.load_imgui()
  local api_path = reaper.GetResourcePath() .. "/Scripts/ReaTeam Extensions/API/imgui.lua"
  if not reaper.file_exists(api_path) then
    return nil, "ReaImGui is required (install 'ReaImGui' via Extensions > ReaPack > Browse packages)."
  end
  local ok, fn = pcall(dofile, api_path)
  if not ok or type(fn) ~= "function" then
    return nil, "Failed to load ReaImGui shim: " .. tostring(fn)
  end
  return fn("0.9.3"), nil
end

local os_name = reaper.GetOS()
M.IS_WIN   = os_name:find("^Win") ~= nil
M.IS_MAC   = (os_name:find("^OSX") or os_name:find("^macOS")) ~= nil
M.IS_LINUX = not (M.IS_WIN or M.IS_MAC)
M.MOD_PRIMARY = M.IS_MAC and "Cmd" or "Ctrl"

-- Create an Umbra UI font: IBM Plex Sans for UI text, Fira Mono for keycaps / LUFS / numerical badges
function M.create_font(ImGui, mono, size, bold)
  local flags = bold and ImGui.FontFlags_Bold or 0
  local fdir = reaper.GetResourcePath() .. "/Fonts/"
  if mono then
    local fpath = fdir .. (bold and "FiraMono-Bold.otf" or "FiraMono-Medium.otf")
    if reaper.file_exists(fpath) then
      local ok, f = pcall(ImGui.CreateFont, fpath, size)
      if ok and f then return f end
    end
    return ImGui.CreateFont("Fira Mono", size, flags)
  end
  -- On Windows (before OS font install), load directly from REAPER/Fonts/IBMPlexSans.ttf;
  -- on macOS/Linux (installed to ~/Library/Fonts or ~/.local/share/fonts), family lookup also gives bold synthesis
  local plex = fdir .. "IBMPlexSans.ttf"
  if M.IS_WIN and reaper.file_exists(plex) then
    local ok, f = pcall(ImGui.CreateFont, plex, size, flags)
    if ok and f then return f end
    ok, f = pcall(ImGui.CreateFont, plex, size)
    if ok and f then return f end
  end
  local ok_fam, fam = pcall(ImGui.CreateFont, "IBM Plex Sans", size, flags)
  if ok_fam and fam then return fam end
  if reaper.file_exists(plex) then
    local ok, f = pcall(ImGui.CreateFont, plex, size)
    if ok and f then return f end
  end
  return ImGui.CreateFont("sans-serif", size, flags)
end

-- ---------------------------------------------------------------------------------------------
-- Accent color
-- The theme ships one set of accent-colored images and colors per accent choice, in
-- ColorThemes/Umbra/accents/<name>/ (the list itself is accents/accents.txt, written by the build).
-- Applying an accent copies that set over the active images, rewrites the accent keys in
-- Umbra.ReaperTheme (and the Linux menu theme), sets the WALTER accent parameters and reloads the theme.
-- ---------------------------------------------------------------------------------------------
M.DEFAULT_ACCENT = "blue"
local DEFAULT_ACCENT_RGB = { 125, 177, 243 }

-- Returns the active theme file and its image folder when the active theme is Umbra installed as a folder
function M.theme_paths()
  local theme_file = reaper.GetLastColorThemeFile() or ""
  local dir = theme_file:match("^(.*)[/\\]Umbra%.ReaperTheme$")
  if not dir then return nil end
  local img = dir .. "/Umbra"
  if not reaper.file_exists(img .. "/accents/accents.txt") then return nil end
  return theme_file, img
end

local accent_cache = nil
-- { {name=, label=, r=, g=, b=}, ... } in display order
function M.accents()
  if accent_cache then return accent_cache end
  local list = {}
  local _, img = M.theme_paths()
  local f = img and io.open(img .. "/accents/accents.txt", "r")
  if f then
    for line in f:lines() do
      local name, label, r, g, b = line:match("^([%w_]+)|([^|]+)|(%d+) (%d+) (%d+)")
      if name then
        list[#list + 1] = { name = name, label = label, r = tonumber(r), g = tonumber(g), b = tonumber(b) }
      end
    end
    f:close()
  end
  accent_cache = list
  return list
end

function M.accent_name()
  local n = reaper.GetExtState(M.EXT_SECTION, "accent")
  return (n ~= "" and n) or M.DEFAULT_ACCENT
end

function M.accent_rgb()
  local name = M.accent_name()
  for _, a in ipairs(M.accents()) do
    if a.name == name then return a.r, a.g, a.b end
  end
  return DEFAULT_ACCENT_RGB[1], DEFAULT_ACCENT_RGB[2], DEFAULT_ACCENT_RGB[3]
end

-- Accent as 0xRRGGBBAA, optionally mixed toward a base color: t = share of accent (1 = pure accent)
function M.accent_u32(alpha, t, base_r, base_g, base_b)
  local r, g, b = M.accent_rgb()
  t = t or 1.0
  base_r, base_g, base_b = base_r or 255, base_g or 255, base_b or 255
  return M.rgba_u32(r * t + base_r * (1 - t), g * t + base_g * (1 - t), b * t + base_b * (1 - t), alpha or 255)
end

local function read_all(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local d = f:read("a")
  f:close()
  return d
end

local function write_all(path, data)
  local f = io.open(path, "wb")
  if not f then return false end
  f:write(data)
  f:close()
  return true
end

-- Replaces the values of the given keys in a "key<sep>value" text file, leaving every other line alone
local function rewrite_keys(path, values, sep)
  local text = read_all(path)
  if not text then return false end
  local out = {}
  for line in (text .. "\n"):gmatch("(.-)\r?\n") do
    local key = line:match("^([%w_]+)" .. sep)
    if key and values[key] then
      line = key .. sep .. values[key]
    end
    out[#out + 1] = line
  end
  while out[#out] == "" do out[#out] = nil end
  return write_all(path, table.concat(out, "\n") .. "\n")
end

local function read_keys(path, pattern)
  local values = {}
  local text = read_all(path) or ""
  for line in text:gmatch("[^\r\n]+") do
    local k, v = line:match(pattern)
    if k then values[k] = v end
  end
  return values
end

function M.set_theme_param(name, value)
  local i = 0
  while i < 400 do
    local pname = reaper.ThemeLayout_GetParameter(i)
    if not pname then return false end
    if pname == name then
      reaper.ThemeLayout_SetParameter(i, value, true)
      return true
    end
    i = i + 1
  end
  return false
end

-- Returns true, or false and a message for the user
function M.apply_accent(name)
  local theme_file, img = M.theme_paths()
  if not theme_file then
    return false, "Accent colors need the Umbra theme installed as a folder: run Umbra Setup.lua."
  end
  local src = img .. "/accents/" .. name
  if not reaper.file_exists(src .. "/theme_colors.txt") then
    return false, "Unknown accent: " .. tostring(name)
  end

  -- 1. Accent-colored images, at every scale
  for _, sub in ipairs({ "", "/150", "/200" }) do
    reaper.EnumerateFiles(src .. sub, -1) -- refresh the directory listing
    local i = 0
    while true do
      local fn = reaper.EnumerateFiles(src .. sub, i)
      if not fn then break end
      if fn:match("%.png$") then
        local data = read_all(src .. sub .. "/" .. fn)
        if data then write_all(img .. sub .. "/" .. fn, data) end
      end
      i = i + 1
    end
  end

  -- 2. Accent colors in Umbra.ReaperTheme (every other color, including your own tweaks, is kept)
  rewrite_keys(theme_file, read_keys(src .. "/theme_colors.txt", "^([%w_]+)=(.+)$"), "=")

  -- 3. Linux menus and dialogs (takes effect the next time REAPER starts)
  local swell = reaper.GetResourcePath() .. "/libSwell-user.colortheme"
  local head = (read_all(swell) or ""):sub(1, 200)
  if head:find("Umbra", 1, true) then
    rewrite_keys(swell, read_keys(src .. "/swell.txt", "^([%w_]+) (.+)$"), " ")
  end

  -- 4. Accent parameters used by the layout (selected-track bar, master track)
  local r, g, b
  for _, a in ipairs(M.accents()) do
    if a.name == name then r, g, b = a.r, a.g, a.b end
  end
  if r then
    M.set_theme_param("umbra_acc_r", r)
    M.set_theme_param("umbra_acc_g", g)
    M.set_theme_param("umbra_acc_b", b)
  end

  reaper.SetExtState(M.EXT_SECTION, "accent", name, true)
  reaper.PreventUIRefresh(1)
  local stub = img .. "/accents/_reload.ReaperTheme"
  if not reaper.file_exists(stub) then
    write_all(stub, "[color theme]\n[REAPER]\nui_img=\n")
  end
  reaper.OpenColorThemeFile(stub)
  reaper.OpenColorThemeFile(theme_file)
  if r then
    M.set_theme_param("umbra_acc_r", r)
    M.set_theme_param("umbra_acc_g", g)
    M.set_theme_param("umbra_acc_b", b)
  end
  reaper.ThemeLayout_RefreshAll()
  reaper.PreventUIRefresh(-1)
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()
  return true
end

-- Keeps a floating ReaImGui window attached to REAPER's main window on Linux.
-- There, ReaImGui creates floating windows as unowned popups, so the window manager leaves them
-- behind when REAPER is moved to another workspace. If OS decoration is allowed at the moment the
-- window is created, SWELL registers it as owned by REAPER's main window (WM_TRANSIENT_FOR) instead.
-- Decoration is switched off again two frames later; the ownership stays.
-- Call submitting() on every frame the window is submitted, skipped() on every frame it is not.
function M.window_owner(ImGui, ctx)
  local o = { alive = false, age = 0 }
  function o.submitting()
    if not M.IS_LINUX then return end
    if not o.alive then
      o.alive, o.age = true, 0
      ImGui.SetConfigVar(ctx, ImGui.ConfigVar_ViewportsNoDecoration, 0)
      return
    end
    o.age = o.age + 1
    if o.age == 2 then
      ImGui.SetConfigVar(ctx, ImGui.ConfigVar_ViewportsNoDecoration, 1)
    end
  end
  function o.skipped()
    if o.alive and o.age < 2 then
      ImGui.SetConfigVar(ctx, ImGui.ConfigVar_ViewportsNoDecoration, 1)
    end
    o.alive = false
  end
  return o
end

-- Push the Umbra studio-gray style onto an ImGui context
function M.push_style(ImGui, ctx)
  local vars = 0
  local cols = 0
  local function sv(v, a, b)
    if b ~= nil then ImGui.PushStyleVar(ctx, v, a, b) else ImGui.PushStyleVar(ctx, v, a) end
    vars = vars + 1
  end
  local function sc(c, rgba)
    ImGui.PushStyleColor(ctx, c, rgba)
    cols = cols + 1
  end

  sv(ImGui.StyleVar_WindowRounding,   8.0)
  sv(ImGui.StyleVar_ChildRounding,    6.0)
  sv(ImGui.StyleVar_FrameRounding,    5.0)
  sv(ImGui.StyleVar_PopupRounding,    6.0)
  sv(ImGui.StyleVar_GrabRounding,     4.0)
  sv(ImGui.StyleVar_TabRounding,      5.0)
  sv(ImGui.StyleVar_WindowBorderSize, 1.0)
  sv(ImGui.StyleVar_FrameBorderSize,  1.0)
  sv(ImGui.StyleVar_WindowPadding,    14.0, 12.0)
  sv(ImGui.StyleVar_FramePadding,     8.0,  5.0)
  sv(ImGui.StyleVar_ItemSpacing,      8.0,  6.0)

  sc(ImGui.Col_WindowBg,             0x232427F8)
  sc(ImGui.Col_ChildBg,              0x292A2DFF)
  sc(ImGui.Col_PopupBg,              0x252629FA)
  sc(ImGui.Col_Border,               0x3E4046FF)
  sc(ImGui.Col_Text,                 0xF4F5F8FF)
  sc(ImGui.Col_TextDisabled,         0xA0A4AEFF)
  sc(ImGui.Col_TitleBg,              0x1B1C1FFF)
  sc(ImGui.Col_TitleBgActive,        0x232427FF)
  sc(ImGui.Col_FrameBg,              0x18191BFF)
  sc(ImGui.Col_FrameBgHovered,       0x303236FF)
  sc(ImGui.Col_FrameBgActive,        0x393B40FF)
  sc(ImGui.Col_Button,               0x333539FF)
  sc(ImGui.Col_ButtonHovered,        0x41444AFF)
  sc(ImGui.Col_ButtonActive,         0x282A2EFF)
  -- Accent-driven (same accent as the theme's buttons)
  sc(ImGui.Col_Header,               M.accent_u32(255, 0.38, 42, 43, 47))
  sc(ImGui.Col_HeaderHovered,        M.accent_u32(255, 0.48, 42, 43, 47))
  sc(ImGui.Col_HeaderActive,         M.accent_u32(255, 0.58, 42, 43, 47))
  sc(ImGui.Col_SliderGrab,           M.accent_u32(255))
  sc(ImGui.Col_SliderGrabActive,     M.accent_u32(255, 0.65))
  sc(ImGui.Col_CheckMark,            M.accent_u32(255))
  sc(ImGui.Col_Tab,                  0x292B2FFF)
  sc(ImGui.Col_TabHovered,           0x3C3E45FF)
  sc(ImGui.Col_TabSelected,          M.accent_u32(255, 0.40, 36, 37, 40))
  sc(ImGui.Col_Separator,            0x3A3C42FF)

  return vars, cols
end

function M.pop_style(ImGui, ctx, vars, cols)
  if cols > 0 then ImGui.PopStyleColor(ctx, cols) end
  if vars > 0 then ImGui.PopStyleVar(ctx, vars) end
end

-- Convert REAPER native track color -> (r, g, b) 0..255
function M.track_rgb(track, default_r, default_g, default_b)
  local c = reaper.GetTrackColor(track)
  if not c or c == 0 then
    return default_r or 96, default_g or 165, default_b or 250
  end
  local r, g, b = reaper.ColorFromNative(c)
  return r, g, b
end

function M.rgba_u32(r, g, b, a)
  r = math.max(0, math.min(255, math.floor(r + 0.5)))
  g = math.max(0, math.min(255, math.floor(g + 0.5)))
  b = math.max(0, math.min(255, math.floor(b + 0.5)))
  a = math.max(0, math.min(255, math.floor(a + 0.5)))
  return (r << 24) | (g << 16) | (b << 8) | a
end

-- Compact Top Ruler & Main Toolbar (40 px vs REAPER 7.8x default 86 px with empty Region/Marker lanes).
-- Requires rulerlayout bits 0x4000 (16384: allow 40px compact ruler floor) and 0x8000 (32768: collapse
-- empty ruler lanes when ruler is small); without bit 0x4000 REAPER clamps RULER_HEIGHT at 68 px.
function M.is_compact_ruler()
  local rh = reaper.GetSetProjectInfo(0, "RULER_HEIGHT", 0, false) or 86
  return rh <= 46
end

function M.set_compact_ruler(compact)
  if reaper.APIExists("SNM_GetIntConfigVar") and reaper.APIExists("SNM_SetIntConfigVar") then
    local rl = reaper.SNM_GetIntConfigVar("rulerlayout", 2048)
    reaper.SNM_SetIntConfigVar("rulerlayout", rl | 0x4000 | 0x8000)
  end
  if reaper.GetToggleCommandState(43716) == 0 then
    reaper.Main_OnCommand(43716, 0) -- hide tempo/timesig area when project has no changes
  end
  if compact then
    reaper.GetSetProjectInfo(0, "RULER_HEIGHT", 40, true)
    reaper.Main_OnCommand(42321, 0) -- Ruler: Set to minimum height (40 px)
  else
    reaper.Main_OnCommand(42320, 0) -- Ruler: Set to default height (86 px)
  end
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateTimeline()
  reaper.UpdateArrange()
end

-- Hierarchy & role-based track coloring.
-- Hues are lighter and softer than a light theme would use, so they read clearly on gray without glare.
local ROLE_PALETTE = {
  { patterns = {"kick", "bd", "808"},                          rgb = {242, 146, 153} },
  { patterns = {"snare", "clap", "rim", "snap"},               rgb = {244, 182, 132} },
  { patterns = {"hat", "hh", "cymb", "crash", "ride", "drum", "perc", "tom"}, rgb = {240, 215, 140} },
  { patterns = {"bass", "sub", "reese"},                       rgb = {220, 166, 234} },
  { patterns = {"chord", "pad", "str", "brass", "choir"},      rgb = {142, 222, 192} },
  { patterns = {"piano", "key", "rhodes", "organ", "pluck", "gtr", "guitar"}, rgb = {140, 210, 240} },
  { patterns = {"lead", "arp", "synth", "hook"},               rgb = {158, 186, 244} },
  { patterns = {"vox", "vocal", "voice", "harm"},              rgb = {198, 176, 242} },
  { patterns = {"fx", "riser", "sweep", "impact", "foil"},     rgb = {172, 222, 154} },
  { patterns = {"bus", "mix", "master", "group", "stem"},      rgb = {184, 194, 210} },
}

local FOLDER_HUES = {
  {242, 148, 156}, {244, 184, 134}, {238, 216, 142}, {152, 222, 172},
  {136, 218, 222}, {150, 190, 244}, {194, 174, 242}, {236, 162, 206},
}

local function match_role_rgb(name)
  local low = (name or ""):lower()
  if low == "" then return nil end
  for _, rule in ipairs(ROLE_PALETTE) do
    for _, pat in ipairs(rule.patterns) do
      if low:find(pat, 1, true) then
        return rule.rgb[1], rule.rgb[2], rule.rgb[3]
      end
    end
  end
  return nil
end

function M.apply_hierarchy_colors()
  local count = reaper.CountTracks(0)
  if count == 0 then return end
  local child_mode = M.get("color_mode")
  local use_rules  = M.get_bool("color_rules")

  reaper.Undo_BeginBlock()
  reaper.PreventUIRefresh(1)

  local depth = 0
  local folder_idx = 0
  local stack = {}

  for i = 0, count - 1 do
    local tr = reaper.GetTrack(0, i)
    local _, name = reaper.GetSetMediaTrackInfo_String(tr, "P_NAME", "", false)
    local d_change = math.floor(reaper.GetMediaTrackInfo_Value(tr, "I_FOLDERDEPTH") or 0)
    local is_folder = d_change == 1

    local r, g, b
    if use_rules then
      r, g, b = match_role_rgb(name)
    end

    if is_folder then
      folder_idx = folder_idx + 1
      if not r then
        local c = FOLDER_HUES[((folder_idx - 1) % #FOLDER_HUES) + 1]
        r, g, b = c[1], c[2], c[3]
      end
      stack[depth + 1] = { r = r, g = g, b = b, child_i = 0 }
    elseif depth > 0 and stack[depth] then
      local parent = stack[depth]
      parent.child_i = parent.child_i + 1
      if not r then
        if child_mode == "inherit" then
          r, g, b = parent.r, parent.g, parent.b
        elseif child_mode == "gradient" then
          local nxt = FOLDER_HUES[(folder_idx % #FOLDER_HUES) + 1]
          local t = math.min(0.65, parent.child_i * 0.14)
          r = parent.r * (1 - t) + nxt[1] * t
          g = parent.g * (1 - t) + nxt[2] * t
          b = parent.b * (1 - t) + nxt[3] * t
        else -- "shade": children step gently toward gray by depth & index, staying clearly visible
          local fade = math.max(0.74, 0.94 - (depth - 1) * 0.08 - math.min(0.14, (parent.child_i - 1) * 0.025))
          r = parent.r * fade + 150 * (1 - fade)
          g = parent.g * fade + 156 * (1 - fade)
          b = parent.b * fade + 168 * (1 - fade)
        end
      end
    else
      if not r then
        folder_idx = folder_idx + 1
        local c = FOLDER_HUES[((folder_idx - 1) % #FOLDER_HUES) + 1]
        r, g, b = c[1], c[2], c[3]
      end
    end

    reaper.SetTrackColor(tr, reaper.ColorToNative(
      math.max(0, math.min(255, math.floor(r + 0.5))),
      math.max(0, math.min(255, math.floor(g + 0.5))),
      math.max(0, math.min(255, math.floor(b + 0.5)))
    ))

    depth = math.max(0, depth + d_change)
  end

  reaper.PreventUIRefresh(-1)
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()
  reaper.Undo_EndBlock("Umbra: Apply Hierarchy & Role Track Colors", -1)
end

return M
