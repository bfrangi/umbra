-- Umbra Settings.lua
-- Live theme customisation, nested track & hierarchy coloring, and track overlay settings.
-- Linked as `adjuster_script` in Umbra's rtconfig.txt (Transport gear button / Action 42234).

local script_dir = debug.getinfo(1, "S").source:sub(2):match("^(.*)[/\\]") or "."
local UI = dofile(script_dir .. "/umbra_ui.lua")

local ImGui, err = UI.load_imgui()
if not ImGui then
  reaper.MB(err, "Umbra Settings", 0)
  return
end

local ctx = ImGui.CreateContext("Umbra Settings", ImGui.ConfigFlags_NavEnableKeyboard)
local font_body  = UI.create_font(ImGui, false, 13, false)
local font_title = UI.create_font(ImGui, false, 15, true)
local font_sec   = UI.create_font(ImGui, false, 12, true)
ImGui.Attach(ctx, font_body)
ImGui.Attach(ctx, font_title)
ImGui.Attach(ctx, font_sec)

-- Map theme parameter names -> index & metadata from active Umbra rtconfig.txt
local param_map = {}
local function refresh_theme_params()
  param_map = {}
  local i = 0
  while i < 200 do
    local name, desc, val, defv, minv, maxv = reaper.ThemeLayout_GetParameter(i)
    if not name then break end
    param_map[name] = { idx = i, desc = desc, val = val, defv = defv, minv = minv, maxv = maxv }
    i = i + 1
  end
end

local function set_theme_param(name, new_val)
  local p = param_map[name]
  if not p then return end
  new_val = math.max(p.minv, math.min(p.maxv, math.floor(new_val + 0.5)))
  if new_val ~= p.val then
    p.val = new_val
    reaper.ThemeLayout_SetParameter(p.idx, new_val, true)
    reaper.ThemeLayout_RefreshAll()
  end
end

local PRESETS = {
  {
    label = "Coal Gray (Default)",
    params = {
      umbra_folder_indent = 16, umbra_folder_mode = 0, umbra_folder_lines = 0,
      umbra_tcp_tint = 75, umbra_tcp_sel_boost = 18, umbra_tcp_sel_bar = 1,
      umbra_tcp_meter_w = 12, umbra_tcp_fx_w = 148,
      umbra_tcp_show_sends = 1, umbra_mcp_tint = 75, umbra_mcp_meter_w = 16,
      umbra_trans_center = 1,
    },
  },
  {
    label = "Vivid Color",
    params = {
      umbra_folder_indent = 18, umbra_folder_mode = 0, umbra_folder_lines = 0,
      umbra_tcp_tint = 90, umbra_tcp_sel_boost = 22, umbra_tcp_sel_bar = 1,
      umbra_tcp_meter_w = 14, umbra_tcp_fx_w = 160,
      umbra_tcp_show_sends = 1, umbra_mcp_tint = 90, umbra_mcp_meter_w = 18,
      umbra_trans_center = 1,
    },
  },
  {
    label = "Neutral Minimal",
    params = {
      umbra_folder_indent = 14, umbra_folder_mode = 0, umbra_folder_lines = 0,
      umbra_tcp_tint = 35, umbra_tcp_sel_boost = 14, umbra_tcp_sel_bar = 1,
      umbra_tcp_meter_w = 10, umbra_tcp_fx_w = 136,
      umbra_tcp_show_sends = 1, umbra_mcp_tint = 35, umbra_mcp_meter_w = 14,
      umbra_trans_center = 1,
    },
  },
  {
    label = "High Contrast",
    params = {
      umbra_folder_indent = 20, umbra_folder_mode = 0, umbra_folder_lines = 0,
      umbra_tcp_tint = 80, umbra_tcp_sel_boost = 30, umbra_tcp_sel_bar = 1,
      umbra_tcp_meter_w = 16, umbra_tcp_fx_w = 160,
      umbra_tcp_show_sends = 1, umbra_mcp_tint = 80, umbra_mcp_meter_w = 20,
      umbra_trans_center = 1,
    },
  },
}

local function apply_preset(preset)
  refresh_theme_params()
  for k, v in pairs(preset.params) do
    local p = param_map[k]
    if p then
      p.val = v
      reaper.ThemeLayout_SetParameter(p.idx, v, true)
    end
  end
  reaper.ThemeLayout_RefreshAll()
end

local function section_heading(title)
  ImGui.Spacing(ctx)
  ImGui.PushFont(ctx, font_sec)
  ImGui.PushStyleColor(ctx, ImGui.Col_Text, UI.accent_u32(255, 0.75))
  ImGui.Text(ctx, title)
  ImGui.PopStyleColor(ctx)
  ImGui.PopFont(ctx)
  ImGui.Separator(ctx)
end

local function param_slider(name, label, suffix)
  local p = param_map[name]
  if not p then return end
  ImGui.SetNextItemWidth(ctx, 210)
  local fmt = suffix and ("%d " .. suffix) or "%d"
  local changed, nv = ImGui.SliderInt(ctx, label .. "##" .. name, p.val, p.minv, p.maxv, fmt)
  if changed then set_theme_param(name, nv) end
  if ImGui.IsItemClicked(ctx, ImGui.MouseButton_Right) then
    set_theme_param(name, p.defv)
  end
end

local function param_checkbox(name, label)
  local p = param_map[name]
  if not p then return end
  local changed, nv = ImGui.Checkbox(ctx, label .. "##" .. name, p.val ~= 0)
  if changed then set_theme_param(name, nv and 1 or 0) end
end

local function action_toggle(cmd_id, label)
  local on = reaper.GetToggleCommandState(cmd_id) == 1
  local changed, nv = ImGui.Checkbox(ctx, label .. "##act" .. cmd_id, on)
  if changed and (nv ~= on) then
    reaper.Main_OnCommand(cmd_id, 0)
    reaper.TrackList_AdjustWindows(false)
  end
end

refresh_theme_params()

-- Keeps the window with REAPER when REAPER moves to another workspace (Linux)
local owner = UI.window_owner(ImGui, ctx)

local function ensure_overlay_running()
  local ov_path = script_dir .. "/Umbra Track Overlay.lua"
  if reaper.file_exists(ov_path) then
    local id = reaper.AddRemoveReaScript(true, 0, ov_path, false)
    if id and id > 0 and reaper.GetToggleCommandStateEx(0, id) ~= 1 then
      reaper.Main_OnCommand(id, 0)
    end
  end
end

-- An accent click is applied after the frame (it reloads the theme)
local pending_accent = nil
local accent_msg = ""

local function loop()
  ImGui.PushFont(ctx, font_body)
  local sv, sc = UI.push_style(ImGui, ctx)

  ImGui.SetNextWindowSize(ctx, 565, 660, ImGui.Cond_FirstUseEver)
  -- Never narrower than the widest row, even if a smaller size was saved earlier
  ImGui.SetNextWindowSizeConstraints(ctx, 565, 320, 4000, 4000)
  owner.submitting()
  local visible, open = ImGui.Begin(ctx, "Umbra — Theme & Visualiser Settings", true)

  if visible then
    if ImGui.IsWindowFocused(ctx, ImGui.FocusedFlags_RootAndChildWindows) and ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
      open = false
    end

    refresh_theme_params()

    ImGui.PushFont(ctx, font_title)
    ImGui.Text(ctx, "UMBRA")
    ImGui.PopFont(ctx)
    ImGui.SameLine(ctx)
    ImGui.TextDisabled(ctx, "Theme & mixing visualisers  ·  right-click a slider to reset it")

    -- Preset row
    ImGui.Spacing(ctx)
    for idx, pr in ipairs(PRESETS) do
      if idx > 1 then ImGui.SameLine(ctx) end
      if ImGui.Button(ctx, pr.label) then
        apply_preset(pr)
      end
    end

    -- Accent color: one color for every "on" button, selection and highlight
    section_heading("ACCENT COLOR")
    local accents = UI.accents()
    if #accents == 0 then
      ImGui.TextDisabled(ctx, "(Install Umbra with Umbra Setup.lua to choose an accent color)")
    else
      local cur = UI.accent_name()
      local dl = ImGui.GetWindowDrawList(ctx)
      local cur_label = ""
      for i, a in ipairs(accents) do
        if i > 1 then ImGui.SameLine(ctx) end
        local x, y = ImGui.GetCursorScreenPos(ctx)
        if ImGui.ColorButton(ctx, a.label .. "##accent_" .. a.name, UI.rgba_u32(a.r, a.g, a.b, 255),
                             ImGui.ColorEditFlags_NoTooltip, 30, 22) then
          pending_accent = a.name
        end
        if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, a.label) end
        if a.name == cur then
          cur_label = a.label
          ImGui.DrawList_AddRect(dl, x - 3, y - 3, x + 33, y + 25, 0xFFFFFFFF, 5.0, 0, 2.0)
        end
      end
      ImGui.SameLine(ctx, 0, 14)
      ImGui.TextDisabled(ctx, cur_label)
      if accent_msg ~= "" then ImGui.TextColored(ctx, 0xF2A0A6FF, accent_msg) end
    end

    -- 1. LOUDNESS ON TRACKS AND CLIPS
    section_heading("1. LOUDNESS ON TRACKS AND CLIPS")

    local ov_on = UI.get_bool("overlay_enabled")
    local ch_ov, nv_ov = ImGui.Checkbox(ctx, "Show Loudness Overlay", ov_on)
    if ch_ov then
      UI.set_bool("overlay_enabled", nv_ov)
      if nv_ov then ensure_overlay_running() end
    end
    ImGui.SameLine(ctx, 270)
    local lmode = UI.get("lufs_mode")
    if ImGui.Button(ctx, "LUFS Window: " .. (lmode == "S" and "Short-Term (3s)" or "Momentary (400ms)")) then
      UI.set("lufs_mode", lmode == "S" and "M" or "S")
    end

    local s_lufs = UI.get_bool("show_lufs")
    local ch_l, nv_l = ImGui.Checkbox(ctx, "LUFS Badge on Tracks", s_lufs)
    if ch_l then
      UI.set_bool("show_lufs", nv_l)
      if nv_l and UI.get_bool("overlay_enabled") then ensure_overlay_running() end
    end
    ImGui.SameLine(ctx, 270)
    local c_l = UI.get_bool("clip_lufs")
    local ch_cl, nv_cl = ImGui.Checkbox(ctx, "Loudness Line on Clips", c_l)
    if ch_cl then
      UI.set_bool("clip_lufs", nv_cl)
      if nv_cl and UI.get_bool("overlay_enabled") then ensure_overlay_running() end
    end

    local c_w = UI.get_bool("clip_wave")
    local ch_cw, nv_cw = ImGui.Checkbox(ctx, "Waveform on Instrument Clips", c_w)
    if ch_cw then
      UI.set_bool("clip_wave", nv_cw)
      if nv_cw and UI.get_bool("overlay_enabled") then ensure_overlay_running() end
    end
    ImGui.SameLine(ctx, 270)
    if ImGui.Button(ctx, "Clear Recorded Instrument Clips") then
      reaper.SetExtState(UI.EXT_SECTION, "clip_clear", "1", false)
    end

    local lm = UI.get_bool("loudness_meters")
    local ch_lm, nv_lm = ImGui.Checkbox(ctx, "Exact Loudness (track meters show LUFS instead of peaks)", lm)
    if ch_lm then UI.set_bool("loudness_meters", nv_lm) end
    ImGui.TextDisabled(ctx, "Audio clips are always exact. Otherwise tracks and instrument clips show an")
    ImGui.TextDisabled(ctx, "estimate from peak meters (~). Instrument clips fill in while playing.")

    local cur_scope = UI.get("overlay_scope")
    ImGui.Text(ctx, "Show on:")
    ImGui.SameLine(ctx, 95)
    for _, opt in ipairs({{"all", "All Tracks"}, {"selected", "Selected Only"}, {"buses", "Folders & Buses"}}) do
      if ImGui.RadioButton(ctx, opt[2], cur_scope == opt[1]) then UI.set("overlay_scope", opt[1]) end
      ImGui.SameLine(ctx)
    end
    ImGui.NewLine(ctx)

    local opac = math.floor(UI.get_num("overlay_opacity", 0.88) * 100 + 0.5)
    ImGui.SetNextItemWidth(ctx, 210)
    local ch_op, nv_op = ImGui.SliderInt(ctx, "Overlay Opacity", opac, 20, 100, "%d %%")
    if ch_op then UI.set("overlay_opacity", string.format("%.2f", nv_op / 100.0)) end
    if ImGui.IsItemClicked(ctx, ImGui.MouseButton_Right) then UI.set("overlay_opacity", "0.88") end

    -- 2. NESTED TRACKS & HIERARCHY COLORING
    section_heading("2. NESTED TRACKS & HIERARCHY COLORING")
    if next(param_map) == nil then
      ImGui.TextDisabled(ctx, "(Switch active REAPER theme to 'Umbra' to adjust WALTER layout sliders)")
    else
      param_slider("umbra_folder_indent", "Folder Indent Width", "px")
      param_checkbox("umbra_folder_lines", "Show Nested Hierarchy Guide Bars")

      local fmode = param_map["umbra_folder_mode"] and param_map["umbra_folder_mode"].val or 0
      ImGui.Text(ctx, "Indent Style:")
      ImGui.SameLine(ctx, 105)
      for _, m in ipairs({{0, "Stepped Tree"}, {1, "Flat (No Indent)"}, {2, "Smart Balanced"}}) do
        if ImGui.RadioButton(ctx, m[2], fmode == m[1]) then set_theme_param("umbra_folder_mode", m[1]) end
        ImGui.SameLine(ctx)
      end
      ImGui.NewLine(ctx)
    end

    local cmode = UI.get("color_mode")
    ImGui.Text(ctx, "Child Tracks:")
    ImGui.SameLine(ctx, 105)
    for _, m in ipairs({{"shade", "Shade by Depth"}, {"gradient", "Gradient"}, {"inherit", "Same as Folder"}}) do
      if ImGui.RadioButton(ctx, m[2] .. "##cm", cmode == m[1]) then UI.set("color_mode", m[1]) end
      ImGui.SameLine(ctx)
    end
    ImGui.NewLine(ctx)

    local crules = UI.get_bool("color_rules")
    local ch_cr, nv_cr = ImGui.Checkbox(ctx, "Color by track name (Drums, Bass, Chords, Lead, Vocal, Bus)", crules)
    if ch_cr then UI.set_bool("color_rules", nv_cr) end

    if ImGui.Button(ctx, "Apply Track Colors Now") then
      UI.apply_hierarchy_colors()
    end
    ImGui.SameLine(ctx)
    local auto_c = UI.get_bool("auto_color")
    local ch_ac, nv_ac = ImGui.Checkbox(ctx, "Auto-Color Continuously", auto_c)
    if ch_ac then UI.set_bool("auto_color", nv_ac) end

    -- 3. TRACK PANELS, INLINE FX & SENDS
    section_heading("3. TRACK PANELS (TCP), INLINE FX & AUTOMATION")
    action_toggle(40302, "Show Inline FX Inserts on Tracks")
    ImGui.SameLine(ctx, 255)
    action_toggle(40677, "Show Inline Sends on Tracks")
    action_toggle(40147, "Show Empty '+' FX Add Slots")
    local ehp = UI.get_bool("env_hover_points")
    local ch_ehp, nv_ehp = ImGui.Checkbox(ctx, "Hide Automation Handle Circles Until Hovered", ehp)
    if ch_ehp then
      UI.set_bool("env_hover_points", nv_ehp)
      if nv_ehp then ensure_overlay_running() end
    end

    if next(param_map) ~= nil then
      param_slider("umbra_tcp_fx_w",       "Inline FX & Sends Width", "px")
      param_slider("umbra_tcp_meter_w",    "Track Meter Width", "px")
      param_slider("umbra_tcp_tint",       "Track Panel Color Tint", "%")
      param_slider("umbra_tcp_sel_boost",  "Selected Track Highlight", "%")
      param_checkbox("umbra_tcp_sel_bar",  "Selected Track Accent Edge")

      -- 4. MIXER & TRANSPORT
      section_heading("4. MIXER (MCP) & TRANSPORT")
      local mix_docked = reaper.GetToggleCommandState(40083) == 1
      local ch_md, nv_md = ImGui.Checkbox(ctx, "Dock Mixer in Main Window (uncheck to detach / float)##mixdock", mix_docked)
      if ch_md and (nv_md ~= mix_docked) then
        if reaper.GetToggleCommandState(40078) == 0 then
          reaper.Main_OnCommand(40078, 0) -- show Mixer if hidden
        end
        reaper.Main_OnCommand(40083, 0)   -- Mixer: Toggle docking in docker
      end
      param_slider("umbra_mcp_tint",       "Mixer Strip Color Tint", "%")
      param_slider("umbra_mcp_meter_w",    "Mixer Meter Width", "px")
      param_checkbox("umbra_trans_center", "Center Transport Controls")
    end

    ImGui.Spacing(ctx)
    ImGui.Separator(ctx)
    if ImGui.Button(ctx, "Toggle Compact Top Ruler & Toolbar") then
      UI.set_compact_ruler(not UI.is_compact_ruler())
    end
    ImGui.SameLine(ctx)
    if ImGui.Button(ctx, "Open Native REAPER Theme Tweaker...") then
      reaper.Main_OnCommand(41930, 0)
    end
  end

  ImGui.End(ctx)
  UI.pop_style(ImGui, ctx, sv, sc)
  ImGui.PopFont(ctx)

  if pending_accent then
    local ok, msg = UI.apply_accent(pending_accent)
    accent_msg = ok and "" or (msg or "")
    pending_accent = nil
  end

  if open then
    reaper.defer(loop)
  end
end

reaper.defer(loop)
