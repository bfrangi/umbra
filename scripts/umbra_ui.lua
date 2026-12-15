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

-- Push the Umbra coal-gray & borderless-pill design system onto an ImGui context
-- (matches tools/build_theme.py: #1F2023 base, #26272B rounded cards, #151619 recessed wells,
--  borderless #313338 matte pills, macOS floating capsule scrollbars, and A_FILL accent states).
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

  sv(ImGui.StyleVar_WindowRounding,    9.0)
  sv(ImGui.StyleVar_ChildRounding,     7.0)
  sv(ImGui.StyleVar_FrameRounding,     6.0)
  sv(ImGui.StyleVar_PopupRounding,     7.0)
  sv(ImGui.StyleVar_GrabRounding,      6.0)
  sv(ImGui.StyleVar_GrabMinSize,      12.0)
  sv(ImGui.StyleVar_TabRounding,       6.0)
  sv(ImGui.StyleVar_ScrollbarSize,    10.0)
  sv(ImGui.StyleVar_ScrollbarRounding, 5.0)
  sv(ImGui.StyleVar_WindowBorderSize,  1.0)
  sv(ImGui.StyleVar_ChildBorderSize,   1.0)
  sv(ImGui.StyleVar_PopupBorderSize,   1.0)
  sv(ImGui.StyleVar_FrameBorderSize,   0.0) -- borderless rounded pills, matching Umbra's native controls
  sv(ImGui.StyleVar_WindowPadding,    14.0, 12.0)
  sv(ImGui.StyleVar_FramePadding,      9.0,  5.0)
  sv(ImGui.StyleVar_ItemSpacing,       8.0,  6.0)

  sc(ImGui.Col_WindowBg,             0x1F2023FA)
  sc(ImGui.Col_ChildBg,              0x26272BFF)
  sc(ImGui.Col_PopupBg,              0x242529FC)
  sc(ImGui.Col_Border,               0x33353BFF)
  sc(ImGui.Col_Text,                 0xF2F4F8FF)
  sc(ImGui.Col_TextDisabled,         0x9296A0FF)
  sc(ImGui.Col_TitleBg,              0x1B1C1FFF)
  sc(ImGui.Col_TitleBgActive,        0x1F2023FF)
  sc(ImGui.Col_FrameBg,              0x151619FF)
  sc(ImGui.Col_FrameBgHovered,       0x1C1E22FF)
  sc(ImGui.Col_FrameBgActive,        0x22242AFF)
  sc(ImGui.Col_Button,               0x313338FF)
  sc(ImGui.Col_ButtonHovered,        0x3E4047FF)
  sc(ImGui.Col_ButtonActive,         0x27292DFF)
  sc(ImGui.Col_ScrollbarBg,          0x00000000)
  sc(ImGui.Col_ScrollbarGrab,        0x666972BB)
  sc(ImGui.Col_ScrollbarGrabHovered, 0x90949EEE)
  sc(ImGui.Col_ScrollbarGrabActive,  M.accent_u32(255, 0.85))
  -- Bottom-right resize grip: visible but quiet (frameless windows have no OS border to drag)
  sc(ImGui.Col_ResizeGrip,           0x6A6D7670)
  sc(ImGui.Col_ResizeGripHovered,    0x9AA0ACC8)
  sc(ImGui.Col_ResizeGripActive,     M.accent_u32(235))
  -- Accent-driven states (exact A_FILL mix into coal BASE_DARK (36, 37, 40))
  sc(ImGui.Col_Header,               M.accent_u32(255, 0.38, 42, 43, 47))
  sc(ImGui.Col_HeaderHovered,        M.accent_u32(255, 0.48, 42, 43, 47))
  sc(ImGui.Col_HeaderActive,         M.accent_u32(255, 0.58, 42, 43, 47))
  sc(ImGui.Col_SliderGrab,           M.accent_u32(255))
  sc(ImGui.Col_SliderGrabActive,     M.accent_u32(255, 0.72))
  sc(ImGui.Col_CheckMark,            M.accent_u32(255))
  sc(ImGui.Col_Tab,                  0x28292EFF)
  sc(ImGui.Col_TabHovered,           0x3A3D44FF)
  sc(ImGui.Col_TabSelected,          M.accent_u32(255, 0.46, 36, 37, 40))
  sc(ImGui.Col_Separator,            0x313339FF)

  return vars, cols
end

function M.pop_style(ImGui, ctx, vars, cols)
  if cols > 0 then ImGui.PopStyleColor(ctx, cols) end
  if vars > 0 then ImGui.PopStyleVar(ctx, vars) end
end

-- Shared frameless window flags across Umbra tools (eliminates stock Dear ImGui collapse bar)
function M.dialog_flags(ImGui, extra)
  local fl = ImGui.WindowFlags_NoTitleBar
           | ImGui.WindowFlags_NoCollapse
           | ImGui.WindowFlags_NoSavedSettings
  if rawget(ImGui, "WindowFlags_NoDocking") then
    fl = fl | ImGui.WindowFlags_NoDocking
  end
  if extra then fl = fl | extra end
  return fl
end

-- Borderless rounded pill button: lights up in Umbra's A_FILL accent when active == true
function M.pill_button(ImGui, ctx, label, active, w, h)
  w, h = w or 0, h or 0
  local pushed_pad = false
  if h > 0 then
    local _, th = ImGui.CalcTextSize(ctx, (label:gsub("##.*$", "")))
    ImGui.PushStyleVar(ctx, ImGui.StyleVar_FramePadding, 7.0, math.max(1.0, math.floor((h - th) * 0.5)))
    pushed_pad = true
  end
  if active then
    ImGui.PushStyleColor(ctx, ImGui.Col_Button,        M.accent_u32(255, 0.54, 36, 37, 40))
    ImGui.PushStyleColor(ctx, ImGui.Col_ButtonHovered, M.accent_u32(255, 0.66, 36, 37, 40))
    ImGui.PushStyleColor(ctx, ImGui.Col_ButtonActive,  M.accent_u32(255, 0.42, 36, 37, 40))
    ImGui.PushStyleColor(ctx, ImGui.Col_Text,          0xFFFFFFFF)
  end
  local clicked = ImGui.Button(ctx, label, w, h)
  if active then
    ImGui.PopStyleColor(ctx, 4)
  end
  if pushed_pad then
    ImGui.PopStyleVar(ctx, 1)
  end
  return clicked
end

-- Genuine macOS NSSegmentedControl capsule: options = { { value1, "Label 1" }, ... }
-- Draws a unified recessed coal capsule container with exact pixel-centered labels and an elevated accent thumb.
function M.segmented(ImGui, ctx, id, cur_val, options, item_w, item_h)
  local changed, picked = false, cur_val
  local h   = math.max(22, item_h or 24)
  local pad = 2.0
  local segs = {}
  local total_w = pad * 2

  for i, opt in ipairs(options) do
    local tw, th = ImGui.CalcTextSize(ctx, opt[2])
    local sw = math.max(item_w or 0, math.floor(tw + 18 + 0.5))
    segs[i] = { val = opt[1], lbl = opt[2], tw = tw, th = th, w = sw, x_off = total_w - pad }
    total_w = total_w + sw
  end

  local x0, y0 = ImGui.GetCursorScreenPos(ctx)
  ImGui.InvisibleButton(ctx, "##macseg_" .. id, total_w, h)
  local hov = ImGui.IsItemHovered(ctx)
  local mx  = ImGui.GetMousePos(ctx)
  if hov then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_Hand) end

  local dl = ImGui.GetWindowDrawList(ctx)
  -- Unified recessed coal track container
  ImGui.DrawList_AddRectFilled(dl, x0, y0, x0 + total_w, y0 + h, 0x141518FF, 6.0)
  ImGui.DrawList_AddRect(dl, x0, y0, x0 + total_w, y0 + h, 0x34374099, 6.0, 0, 1.0)

  local hov_idx = nil
  if hov then
    for i, sg in ipairs(segs) do
      local sx = x0 + pad + sg.x_off
      if mx >= sx and mx < sx + sg.w then
        hov_idx = i
        break
      end
    end
    if hov_idx and ImGui.IsMouseClicked(ctx, 0) then
      local v = segs[hov_idx].val
      if v ~= cur_val then
        changed = true
        picked  = v
        cur_val = v
      end
    end
  end

  for i, sg in ipairs(segs) do
    local sx = x0 + pad + sg.x_off
    local is_on  = (sg.val == cur_val)
    local is_hov = (hov_idx == i)

    if is_on then
      local fill = M.accent_u32(255, is_hov and 0.64 or 0.56, 36, 37, 40)
      ImGui.DrawList_AddRectFilled(dl, sx, y0 + pad, sx + sg.w, y0 + h - pad, fill, 4.5)
    elseif is_hov then
      ImGui.DrawList_AddRectFilled(dl, sx, y0 + pad, sx + sg.w, y0 + h - pad, 0x26282FFF, 4.5)
    end

    -- Subtle divider between adjacent inactive segments
    if i < #segs and not is_on and (segs[i + 1].val ~= cur_val) then
      ImGui.DrawList_AddLine(dl, sx + sg.w, y0 + 5, sx + sg.w, y0 + h - 5, 0x2D3038CC, 1.0)
    end

    -- Exact horizontal & vertical centering inside the segment pill
    local tx = math.floor(sx + (sg.w - sg.tw) * 0.5 + 0.5)
    local ty = math.floor(y0 + (h - sg.th) * 0.5 - 0.5)
    ImGui.DrawList_AddText(dl, tx, ty, is_on and 0xFFFFFFFF or (is_hov and 0xECEFF5FF or 0xBFC4CEFF), sg.lbl)
  end

  return changed, picked
end

-- Unified top header bar across Umbra windows (3px left accent strip, title, subtitle, optional right widgets, and flush-right '×' close pill)
function M.header_bar(ImGui, ctx, font_title, title, subtitle, right_width, right_fn)
  local dl = ImGui.GetWindowDrawList(ctx)
  local sx, sy  = ImGui.GetCursorScreenPos(ctx)
  local start_x = ImGui.GetCursorPosX(ctx)
  local avail_w = ImGui.GetContentRegionAvail(ctx)
  local close_w = 28
  local close_x = start_x + avail_w - close_w
  local right_x = (right_fn and right_width and right_width > 0)
    and math.max(180, close_x - right_width - 8)
    or  close_x

  -- Signature 3 px vertical accent bar (matches Master TCP / Selected Track bar in rtconfig.txt)
  ImGui.DrawList_AddRectFilled(dl, sx, sy + 3, sx + 3.5, sy + 21, M.accent_u32(255), 2.0)
  ImGui.Dummy(ctx, 8, 24)
  ImGui.SameLine(ctx)

  ImGui.PushFont(ctx, font_title)
  ImGui.Text(ctx, title)
  ImGui.PopFont(ctx)

  if subtitle and subtitle ~= "" then
    ImGui.SameLine(ctx)
    -- Shorten the subtitle with "..." so it never runs under the right-hand buttons
    local max_w = right_x - ImGui.GetCursorPosX(ctx) - 14
    local text = "·  " .. subtitle
    if max_w > 24 and ImGui.CalcTextSize(ctx, text) > max_w then
      local cut = #text
      while cut > 4 and ImGui.CalcTextSize(ctx, text:sub(1, cut) .. "...") > max_w do
        cut = cut - 1
      end
      while cut > 1 and (text:byte(cut + 1) or 0) >= 0x80 and (text:byte(cut + 1) or 0) < 0xC0 do
        cut = cut - 1
      end
      text = text:sub(1, cut) .. "..."
    end
    if max_w > 24 then ImGui.TextDisabled(ctx, text) end
  end

  if right_fn then
    ImGui.SameLine(ctx, right_x)
    right_fn()
  end

  ImGui.SameLine(ctx, close_x)
  local closed = M.pill_button(ImGui, ctx, "×##umbra_win_close", false, close_w, 24)
  ImGui.Separator(ctx)
  return closed
end

-- Rounded coal-gray section card (#26272B on #1F2023 base, matching TCP track card geometry).
-- ReaImGui rule: EndChild() may only be called when BeginChild() returned true (a card scrolled out of
-- view returns false and is already closed), so each card remembers its result for card_end().
local card_stack = {}

function M.card_begin(ImGui, ctx, id, font_sec, title)
  local bflag = rawget(ImGui, "ChildFlags_Borders") or rawget(ImGui, "ChildFlags_Border") or 1
  local cflags = bflag | ImGui.ChildFlags_AutoResizeY | ImGui.ChildFlags_AlwaysUseWindowPadding
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_WindowPadding, 12.0, 10.0)
  local vis = ImGui.BeginChild(ctx, "##card_" .. id, -1, 0, cflags)
  card_stack[#card_stack + 1] = vis
  if vis and title and title ~= "" then
    ImGui.PushFont(ctx, font_sec)
    ImGui.PushStyleColor(ctx, ImGui.Col_Text, M.accent_u32(255, 0.80))
    ImGui.Text(ctx, title)
    ImGui.PopStyleColor(ctx)
    ImGui.PopFont(ctx)
    ImGui.Spacing(ctx)
  end
  return vis
end

function M.card_end(ImGui, ctx)
  local vis = table.remove(card_stack)
  if vis then ImGui.EndChild(ctx) end
  ImGui.PopStyleVar(ctx)
  ImGui.Spacing(ctx)
end

-- Detect Ctrl+Z / Cmd+Z ("undo") and Ctrl+Shift+Z / Ctrl+Y ("redo") inside any focused Umbra window
function M.check_undo_keys(ImGui, ctx)
  if not ImGui.IsWindowFocused(ctx, ImGui.FocusedFlags_RootAndChildWindows) then
    return nil
  end
  local mods = ImGui.GetKeyMods(ctx)
  local primary = (mods & (M.IS_MAC and ImGui.Mod_Super or ImGui.Mod_Ctrl)) ~= 0
  if not primary then return nil end
  local shift = (mods & ImGui.Mod_Shift) ~= 0
  if ImGui.IsKeyPressed(ctx, ImGui.Key_Z) then
    return shift and "redo" or "undo"
  elseif not M.IS_MAC and ImGui.IsKeyPressed(ctx, ImGui.Key_Y) then
    return "redo"
  end
  return nil
end

-- Internal helper to draw & interact with a macOS slim 4px capsule track + round white knob
local slider_active_ids = {}

local function draw_mac_track(ImGui, ctx, id, x1, y1, w, h, val, min_v, max_v, default_val, bipolar)
  ImGui.SetCursorScreenPos(ctx, x1, y1)
  ImGui.InvisibleButton(ctx, "##mactrk_" .. id, w, h)
  local hov = ImGui.IsItemHovered(ctx)
  local act = ImGui.IsItemActive(ctx)
  local mx  = ImGui.GetMousePos(ctx)

  local pad = 7.0
  local tx1, tx2 = x1 + pad, x1 + w - pad
  local tw = math.max(8.0, tx2 - tx1)
  local cy = y1 + h * 0.5

  local changed, released = false, false
  local new_v = val

  if hov then
    ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_Hand)
  end

  if hov and default_val ~= nil and (ImGui.IsMouseClicked(ctx, 1) or ImGui.IsMouseDoubleClicked(ctx, 0)) then
    if val ~= default_val then
      new_v = default_val
      changed = true
      released = true
    end
  elseif act and ImGui.IsMouseDown(ctx, 0) then
    slider_active_ids[id] = true
    local u = math.max(0.0, math.min(1.0, (mx - tx1) / tw))
    local cand = math.floor(min_v + u * (max_v - min_v) + 0.5)
    if cand ~= val then
      new_v = cand
      changed = true
    end
  elseif slider_active_ids[id] and not act then
    slider_active_ids[id] = nil
    released = true
  end

  local dl = ImGui.GetWindowDrawList(ctx)
  local frac = (max_v > min_v) and math.max(0.0, math.min(1.0, (new_v - min_v) / (max_v - min_v))) or 0.0
  local kx = tx1 + frac * tw

  -- 4 px recessed capsule groove
  ImGui.DrawList_AddRectFilled(dl, tx1, cy - 2.2, tx2, cy + 2.2, hov and 0x181A1EFF or 0x131417FF, 2.2)
  ImGui.DrawList_AddRect(dl, tx1, cy - 2.2, tx2, cy + 2.2, 0x35384088, 2.2, 0, 1.0)

  -- Accent fill bar (from 0 center when bipolar, else from left)
  if bipolar and min_v < 0 and max_v > 0 then
    local zfrac = (0.0 - min_v) / (max_v - min_v)
    local zx = tx1 + zfrac * tw
    ImGui.DrawList_AddLine(dl, zx, cy - 5.0, zx, cy + 5.0, 0x565A66AA, 1.0)
    if math.abs(kx - zx) > 1.0 then
      ImGui.DrawList_AddRectFilled(dl, math.min(zx, kx), cy - 2.2, math.max(zx, kx), cy + 2.2, M.accent_u32(238), 2.2)
    end
  elseif kx > tx1 + 1.0 then
    ImGui.DrawList_AddRectFilled(dl, tx1, cy - 2.2, kx, cy + 2.2, M.accent_u32(238), 2.2)
  end

  -- Round porcelain-white macOS knob with soft shadow
  local rad = act and 7.0 or (hov and 6.6 or 6.0)
  if act then
    ImGui.DrawList_AddCircleFilled(dl, kx, cy, rad + 3.0, M.accent_u32(68), 20)
  end
  ImGui.DrawList_AddCircleFilled(dl, kx, cy + 1.2, rad + 0.6, 0x00000088, 20)
  ImGui.DrawList_AddCircleFilled(dl, kx, cy, rad, (act or hov) and 0xFFFFFFFF or 0xEEF0F5FF, 20)

  return changed, new_v, released
end

-- Stacked macOS toolbar slider (label on top-left, value on top-right, slim 4px track + round white knob below)
function M.mac_slider(ImGui, ctx, id, label, val, min_v, max_v, val_text, width, default_val, bipolar, font_mono)
  local x0, y0 = ImGui.GetCursorScreenPos(ctx)
  local dl = ImGui.GetWindowDrawList(ctx)
  ImGui.BeginGroup(ctx)
  ImGui.DrawList_AddText(dl, x0 + 2, y0, 0xC8CCD6FF, label)
  if val_text and val_text ~= "" then
    if font_mono then ImGui.PushFont(ctx, font_mono) end
    local tw = ImGui.CalcTextSize(ctx, val_text)
    ImGui.DrawList_AddText(dl, x0 + width - tw - 2, y0, 0xF2F4F8FF, val_text)
    if font_mono then ImGui.PopFont(ctx) end
  end
  local ch, nv, rel = draw_mac_track(ImGui, ctx, id, x0, y0 + 15, width, 18, val, min_v, max_v, default_val, bipolar)
  ImGui.EndGroup(ctx)
  return ch, nv, rel
end

-- Horizontal macOS form row slider (slim 4px track + round white knob, mono readout, and label)
function M.mac_row_slider(ImGui, ctx, id, label, val, min_v, max_v, val_text, track_w, default_val, font_mono)
  local x0, y0 = ImGui.GetCursorScreenPos(ctx)
  local dl = ImGui.GetWindowDrawList(ctx)
  local h = 22
  ImGui.BeginGroup(ctx)
  local ch, nv, rel = draw_mac_track(ImGui, ctx, id, x0, y0, track_w, h, val, min_v, max_v, default_val, false)
  local tx = x0 + track_w + 8
  if val_text and val_text ~= "" then
    if font_mono then ImGui.PushFont(ctx, font_mono) end
    ImGui.DrawList_AddText(dl, tx, y0 + 3, 0xE6E9F0FF, val_text)
    if font_mono then ImGui.PopFont(ctx) end
    tx = tx + 54
  end
  if label and label ~= "" then
    ImGui.DrawList_AddText(dl, tx, y0 + 3, 0xD4D8E0FF, label)
    ImGui.SetCursorScreenPos(ctx, tx + ImGui.CalcTextSize(ctx, label), y0)
    ImGui.Dummy(ctx, 1, h)
  end
  ImGui.EndGroup(ctx)
  return ch, nv, rel
end

-- macOS Sequoia pill toggle switch (28x16 rounded capsule + sliding white circle + label)
function M.mac_toggle(ImGui, ctx, id, label, state)
  local x0, y0 = ImGui.GetCursorScreenPos(ctx)
  local sw_w, sw_h = 28.0, 16.0
  local lbl_w = (label and label ~= "") and (8.0 + ImGui.CalcTextSize(ctx, label)) or 0.0
  local total_h = 20.0
  ImGui.InvisibleButton(ctx, "##mactog_" .. id, sw_w + lbl_w + 2.0, total_h)
  local hov = ImGui.IsItemHovered(ctx)
  if hov then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_Hand) end
  local clicked = ImGui.IsItemClicked(ctx, 0)
  local new_st = clicked and (not state) or state

  local dl = ImGui.GetWindowDrawList(ctx)
  local sy = y0 + (total_h - sw_h) * 0.5
  local bg = new_st
    and M.accent_u32(hov and 255 or 236)
    or  (hov and 0x3C3F47FF or 0x2F3138FF)
  ImGui.DrawList_AddRectFilled(dl, x0, sy, x0 + sw_w, sy + sw_h, bg, sw_h * 0.5)
  if not new_st then
    ImGui.DrawList_AddRect(dl, x0, sy, x0 + sw_w, sy + sw_h, 0x454852AA, sw_h * 0.5, 0, 1.0)
  end
  local cx = new_st and (x0 + sw_w - 8.0) or (x0 + 8.0)
  local cy = sy + sw_h * 0.5
  ImGui.DrawList_AddCircleFilled(dl, cx, cy + 0.8, 6.2, 0x00000066, 18)
  ImGui.DrawList_AddCircleFilled(dl, cx, cy, 5.8, 0xFFFFFFFF, 18)

  if label and label ~= "" then
    ImGui.DrawList_AddText(dl, x0 + sw_w + 8.0, y0 + 2.0, new_st and 0xF2F4F8FF or 0xC8CCD6FF, label)
  end
  return clicked, new_st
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

-- Native Adaptive Zoom Grid (100% C++ REAPER, zero overlays, zero background scripts):
-- Active by default. Sets REAPER's base grid to 1/64 with 32 px minimum line/snap spacing and
-- "Snap follows grid visibility" enabled, so both grid lines and snap scale across the full range
-- (8 Bars -> 4 Bars -> 2 Bars -> 1 Bar -> 1/2 -> 1/4 -> 1/8 -> 1/16 -> 1/32 -> 1/64) as you zoom!
function M.is_adaptive_grid()
  local v = reaper.GetExtState(M.EXT_SECTION, "adaptive_grid")
  if v == "0" then return false end
  if v == "1" then return true end
  -- Default: active (true)
  return true
end

function M.sync_adaptive_grid_toolbar(on)
  local p = reaper.GetResourcePath() .. "/Scripts/Umbra/Umbra Adaptive Grid.lua"
  if reaper.file_exists(p) then
    local id = reaper.AddRemoveReaScript(true, 0, p, false)
    if id and id > 0 then
      reaper.SetToggleCommandState(0, id, on and 1 or 0)
      reaper.RefreshToolbar2(0, id)
    end
  end
end

function M.set_adaptive_grid(on)
  reaper.SetExtState(M.EXT_SECTION, "adaptive_grid", on and "1" or "0", true)
  local cmd = reaper.NamedCommandLookup("_BR_OPTIONS_SNAP_FOLLOW_GRID_VIS")
  if on then
    -- Save current non-1/64 fixed grid division so turning Adaptive Grid OFF restores it cleanly
    local _, cur_div = reaper.GetSetProjectGrid(0, false)
    if cur_div and cur_div > (1.0 / 64.0 + 1e-4) then
      reaper.SetExtState(M.EXT_SECTION, "fixed_grid_div", tostring(cur_div), true)
    end
    reaper.GetSetProjectGrid(0, true, 1.0 / 64.0)
    if reaper.APIExists("SNM_GetIntConfigVar") and reaper.APIExists("SNM_SetIntConfigVar") then
      if cmd > 0 and reaper.GetToggleCommandState(cmd) == 0 then
        reaper.Main_OnCommand(cmd, 0)
      else
        local sg = reaper.SNM_GetIntConfigVar("projshowgrid", 3327)
        reaper.SNM_SetIntConfigVar("projshowgrid", sg | 256)
      end
      reaper.SNM_SetIntConfigVar("projgridmin", 32)
      reaper.SNM_SetIntConfigVar("projgridsnapmin", 32)
    end
  else
    local saved = tonumber(reaper.GetExtState(M.EXT_SECTION, "fixed_grid_div")) or (1.0 / 16.0)
    if saved <= 1.0 / 64.0 + 1e-4 then saved = 1.0 / 16.0 end
    reaper.GetSetProjectGrid(0, true, saved)
    if reaper.APIExists("SNM_SetIntConfigVar") then
      reaper.SNM_SetIntConfigVar("projgridmin", 8)
      reaper.SNM_SetIntConfigVar("projgridsnapmin", 8)
    end
  end
  M.sync_adaptive_grid_toolbar(on)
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
