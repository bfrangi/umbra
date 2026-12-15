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
local font_mono  = UI.create_font(ImGui, true,  11, true)
ImGui.Attach(ctx, font_body)
ImGui.Attach(ctx, font_title)
ImGui.Attach(ctx, font_sec)
ImGui.Attach(ctx, font_mono)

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

local function param_slider(name, label, suffix)
  local p = param_map[name]
  if not p then return end
  local vtxt = suffix and string.format("%d %s", p.val, suffix) or tostring(p.val)
  local changed, nv = UI.mac_row_slider(ImGui, ctx, name, label, p.val, p.minv, p.maxv, vtxt, 175, p.defv, font_mono)
  if changed then set_theme_param(name, nv) end
end

local function param_checkbox(name, label)
  local p = param_map[name]
  if not p then return end
  local changed, nv = UI.mac_toggle(ImGui, ctx, name, label, p.val ~= 0)
  if changed then set_theme_param(name, nv and 1 or 0) end
end

local function action_toggle(cmd_id, label)
  local on = reaper.GetToggleCommandState(cmd_id) == 1
  local changed, nv = UI.mac_toggle(ImGui, ctx, "act_" .. cmd_id, label, on)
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
local active_preset = 1

local function loop()
  ImGui.PushFont(ctx, font_body)
  local sv, sc = UI.push_style(ImGui, ctx)

  ImGui.SetNextWindowSize(ctx, 590, 690, ImGui.Cond_FirstUseEver)
  ImGui.SetNextWindowSizeConstraints(ctx, 575, 360, 4000, 4000)
  owner.submitting()
  local visible, open = ImGui.Begin(ctx, "Umbra — Theme & Visualiser Settings", true, UI.dialog_flags(ImGui))

  if visible then
    if ImGui.IsWindowFocused(ctx, ImGui.FocusedFlags_RootAndChildWindows) and ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
      open = false
    end
    local uact = UI.check_undo_keys(ImGui, ctx)
    if uact == "undo" then
      reaper.Main_OnCommand(40029, 0)
    elseif uact == "redo" then
      reaper.Main_OnCommand(40030, 0)
    end

    if UI.header_bar(ImGui, ctx, font_title, "UMBRA SETTINGS", "Theme, accent & visualisers  ·  right-click slider to reset", 0, nil) then
      open = false
    end

    refresh_theme_params()
    ImGui.Spacing(ctx)

    if ImGui.BeginChild(ctx, "##settings_scroll", -1, -1, 0) then
      if UI.card_begin(ImGui, ctx, "accent", font_sec, "ACCENT COLOR & LAYOUT PRESETS") then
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
              ImGui.DrawList_AddRect(dl, x - 2, y - 2, x + 32, y + 24, 0xFFFFFFFF, 6.0, 0, 2.0)
            end
          end
          ImGui.SameLine(ctx, 0, 12)
          ImGui.TextDisabled(ctx, cur_label)
          if accent_msg ~= "" then ImGui.TextColored(ctx, 0xF2A0A6FF, accent_msg) end
        end

        ImGui.Spacing(ctx)
        for idx, pr in ipairs(PRESETS) do
          if idx > 1 then ImGui.SameLine(ctx) end
          if UI.pill_button(ImGui, ctx, pr.label, active_preset == idx) then
            active_preset = idx
            apply_preset(pr)
          end
        end
      end
      UI.card_end(ImGui, ctx)

      -- 1. LOUDNESS ON TRACKS AND CLIPS
      if UI.card_begin(ImGui, ctx, "loudness", font_sec, "1. LOUDNESS ON TRACKS & CLIPS") then
        local ov_on = UI.get_bool("overlay_enabled")
        local ch_ov, nv_ov = UI.mac_toggle(ImGui, ctx, "ov_en", "Show Loudness Overlay", ov_on)
        if ch_ov then
          UI.set_bool("overlay_enabled", nv_ov)
          if nv_ov then ensure_overlay_running() end
        end
        ImGui.SameLine(ctx, 245)
        local lmode = UI.get("lufs_mode")
        local ch_lm_win, new_lm_win = UI.segmented(ImGui, ctx, "lufs_win", lmode, {
          { "M", "Momentary (400 ms)" },
          { "S", "Short-Term (3 s)" },
        })
        if ch_lm_win then UI.set("lufs_mode", new_lm_win) end

        local s_lufs = UI.get_bool("show_lufs")
        local ch_l, nv_l = UI.mac_toggle(ImGui, ctx, "show_lufs", "LUFS Badge on Tracks", s_lufs)
        if ch_l then
          UI.set_bool("show_lufs", nv_l)
          if nv_l and UI.get_bool("overlay_enabled") then ensure_overlay_running() end
        end
        ImGui.SameLine(ctx, 245)
        local c_l = UI.get_bool("clip_lufs")
        local ch_cl, nv_cl = UI.mac_toggle(ImGui, ctx, "clip_lufs", "Loudness Line on Clips", c_l)
        if ch_cl then
          UI.set_bool("clip_lufs", nv_cl)
          if nv_cl and UI.get_bool("overlay_enabled") then ensure_overlay_running() end
        end

        local c_w = UI.get_bool("clip_wave")
        local ch_cw, nv_cw = UI.mac_toggle(ImGui, ctx, "clip_wave", "Waveform on Instrument Clips", c_w)
        if ch_cw then
          UI.set_bool("clip_wave", nv_cw)
          if nv_cw and UI.get_bool("overlay_enabled") then ensure_overlay_running() end
        end
        ImGui.SameLine(ctx, 245)
        if ImGui.Button(ctx, "Clear Recorded Instrument Clips") then
          reaper.SetExtState(UI.EXT_SECTION, "clip_clear", "1", false)
        end

        local lm = UI.get_bool("loudness_meters")
        local ch_lm, nv_lm = UI.mac_toggle(ImGui, ctx, "lufs_mtr", "Exact Loudness (track meters show LUFS instead of peaks)", lm)
        if ch_lm then UI.set_bool("loudness_meters", nv_lm) end
        ImGui.TextDisabled(ctx, "Audio clips are always exact. Otherwise tracks & MIDI clips show a peak estimate (~).")

        ImGui.Spacing(ctx)
        local cur_scope = UI.get("overlay_scope")
        ImGui.Text(ctx, "Show on:")
        ImGui.SameLine(ctx, 95)
        local ch_sc, nv_sc = UI.segmented(ImGui, ctx, "ov_scope", cur_scope, {
          { "all",      "All Tracks" },
          { "selected", "Selected Only" },
          { "buses",    "Folders & Buses" },
        })
        if ch_sc then UI.set("overlay_scope", nv_sc) end

        local opac = math.floor(UI.get_num("overlay_opacity", 0.88) * 100 + 0.5)
        local ch_op, nv_op = UI.mac_row_slider(ImGui, ctx, "ov_opac", "Overlay Opacity", opac, 20, 100, opac .. " %", 175, 88, font_mono)
        if ch_op then UI.set("overlay_opacity", string.format("%.2f", nv_op / 100.0)) end
      end
      UI.card_end(ImGui, ctx)

      -- 2. NESTED TRACKS & HIERARCHY COLORING
      if UI.card_begin(ImGui, ctx, "hierarchy", font_sec, "2. NESTED TRACKS & HIERARCHY COLORING") then
        if next(param_map) == nil then
          ImGui.TextDisabled(ctx, "(Switch active REAPER theme to 'Umbra' to adjust WALTER layout sliders)")
        else
          param_slider("umbra_folder_indent", "Folder Indent Width", "px")
          param_checkbox("umbra_folder_lines", "Show Nested Hierarchy Guide Bars")

          local fmode = param_map["umbra_folder_mode"] and param_map["umbra_folder_mode"].val or 0
          ImGui.Text(ctx, "Indent Style:")
          ImGui.SameLine(ctx, 105)
          local ch_fm, nv_fm = UI.segmented(ImGui, ctx, "fmode", fmode, {
            { 0, "Stepped Tree" },
            { 1, "Flat (No Indent)" },
            { 2, "Smart Balanced" },
          })
          if ch_fm then set_theme_param("umbra_folder_mode", nv_fm) end
        end

        local cmode = UI.get("color_mode")
        ImGui.Text(ctx, "Child Tracks:")
        ImGui.SameLine(ctx, 105)
        local ch_cm, nv_cm = UI.segmented(ImGui, ctx, "cmode", cmode, {
          { "shade",    "Shade by Depth" },
          { "gradient", "Gradient" },
          { "inherit",  "Same as Folder" },
        })
        if ch_cm then UI.set("color_mode", nv_cm) end

        local crules = UI.get_bool("color_rules")
        local ch_cr, nv_cr = UI.mac_toggle(ImGui, ctx, "crules", "Color by track name (Drums, Bass, Chords, Lead, Vocal, Bus)", crules)
        if ch_cr then UI.set_bool("color_rules", nv_cr) end

        if UI.pill_button(ImGui, ctx, "Apply Track Colors Now", true) then
          UI.apply_hierarchy_colors()
        end
        ImGui.SameLine(ctx)
        local auto_c = UI.get_bool("auto_color")
        local ch_ac, nv_ac = UI.mac_toggle(ImGui, ctx, "autocol", "Auto-Color Continuously", auto_c)
        if ch_ac then UI.set_bool("auto_color", nv_ac) end
      end
      UI.card_end(ImGui, ctx)

      -- 3. TRACK PANELS, INLINE FX & AUTOMATION
      if UI.card_begin(ImGui, ctx, "tcp", font_sec, "3. TRACK PANELS (TCP), INLINE FX & AUTOMATION") then
        action_toggle(40302, "Show Inline FX Inserts on Tracks")
        ImGui.SameLine(ctx, 255)
        action_toggle(40677, "Show Inline Sends on Tracks")
        action_toggle(40147, "Show Empty '+' FX Add Slots")
        local ehp = UI.get_bool("env_hover_points")
        local ch_ehp, nv_ehp = UI.mac_toggle(ImGui, ctx, "envhp", "Hide Automation Handle Circles Until Hovered", ehp)
        if ch_ehp then
          UI.set_bool("env_hover_points", nv_ehp)
          if nv_ehp then ensure_overlay_running() end
        end

        if next(param_map) ~= nil then
          param_slider("umbra_tcp_fx_w",      "Inline FX & Sends Width", "px")
          param_slider("umbra_tcp_meter_w",   "Track Meter Width", "px")
          param_slider("umbra_tcp_tint",      "Track Panel Color Tint", "%")
          param_slider("umbra_tcp_sel_boost", "Selected Track Highlight", "%")
          param_checkbox("umbra_tcp_sel_bar", "Selected Track Accent Edge")
        end
      end
      UI.card_end(ImGui, ctx)

      -- 4. MIXER, TRANSPORT & STUDIO TOOLS
      if UI.card_begin(ImGui, ctx, "mcp", font_sec, "4. MIXER (MCP), TRANSPORT & TOOLS") then
        local mix_docked = reaper.GetToggleCommandState(40083) == 1
        local ch_md, nv_md = UI.mac_toggle(ImGui, ctx, "mixdock", "Dock Mixer in Main Window (off = floating window)", mix_docked)
        if ch_md and (nv_md ~= mix_docked) then
          if reaper.GetToggleCommandState(40078) == 0 then
            reaper.Main_OnCommand(40078, 0)
          end
          reaper.Main_OnCommand(40083, 0)
        end
        local ag_on = UI.is_adaptive_grid()
        local ch_ag, nv_ag = UI.mac_toggle(ImGui, ctx, "adap_grid", "Adaptive Zoom Grid (scale snap division automatically with zoom)", ag_on)
        if ch_ag then UI.set_adaptive_grid(nv_ag) end

        if next(param_map) ~= nil then
          param_slider("umbra_mcp_tint",       "Mixer Strip Color Tint", "%")
          param_slider("umbra_mcp_meter_w",    "Mixer Meter Width", "px")
          param_checkbox("umbra_trans_center", "Center Transport Controls")
        end

        ImGui.Spacing(ctx)
        if UI.pill_button(ImGui, ctx, "Audio Align (F4)", false) then
          local ap = script_dir .. "/Umbra Audio Align.lua"
          if reaper.file_exists(ap) then
            local id = reaper.AddRemoveReaScript(true, 0, ap, false)
            if id and id > 0 then reaper.Main_OnCommand(id, 0) end
          end
        end
        ImGui.SameLine(ctx)
        if UI.pill_button(ImGui, ctx, "Gain Rider", false) then
          local gp = script_dir .. "/Umbra Gain Rider.lua"
          if reaper.file_exists(gp) then
            local id = reaper.AddRemoveReaScript(true, 0, gp, false)
            if id and id > 0 then reaper.Main_OnCommand(id, 0) end
          end
        end
        ImGui.SameLine(ctx)
        if UI.pill_button(ImGui, ctx, "Quick FX", false) then
          local fp = script_dir .. "/Umbra Quick FX.lua"
          if reaper.file_exists(fp) then
            local id = reaper.AddRemoveReaScript(true, 0, fp, false)
            if id and id > 0 then reaper.Main_OnCommand(id, 0) end
          end
        end
        ImGui.SameLine(ctx)
        if UI.pill_button(ImGui, ctx, "Compact 40 px Ruler", UI.is_compact_ruler()) then
          UI.set_compact_ruler(not UI.is_compact_ruler())
        end
        ImGui.SameLine(ctx)
        if ImGui.Button(ctx, "Theme Tweaker...") then
          reaper.Main_OnCommand(41930, 0)
        end
      end
      UI.card_end(ImGui, ctx)

      ImGui.EndChild(ctx)
    end
    ImGui.End(ctx)
  end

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
