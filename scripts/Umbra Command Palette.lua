-- Umbra Command Palette.lua
-- Spotlight-style Command Palette & Live Shortcut Cheat-Sheet (Ctrl+K).
-- Press Tab to switch between Commands and Cheat-Sheet, Up/Down + Enter to run, Esc to close.

local script_dir = debug.getinfo(1, "S").source:sub(2):match("^(.*)[/\\]") or "."
local UI = dofile(script_dir .. "/umbra_ui.lua")

local ImGui, err = UI.load_imgui()
if not ImGui then
  reaper.MB(err, "Umbra Command Palette", 0)
  return
end

reaper.SetExtState(UI.EXT_SECTION, "modal_open", "1", false)

local ctx = ImGui.CreateContext("Umbra Command Palette")
local font_body  = UI.create_font(ImGui, false, 13, false)
local font_input = UI.create_font(ImGui, false, 15, false)
local font_bold  = UI.create_font(ImGui, false, 12, true)
local font_key   = UI.create_font(ImGui, true,  11, true)
ImGui.Attach(ctx, font_body)
ImGui.Attach(ctx, font_input)
ImGui.Attach(ctx, font_bold)
ImGui.Attach(ctx, font_key)

local active_tab = 1 -- 1 = Commands, 2 = Cheat-Sheet
local query = ""
local sel_idx = 1
local focus_search = true

local function ensure_overlay_running()
  local ov_path = script_dir .. "/Umbra Track Overlay.lua"
  if reaper.file_exists(ov_path) then
    local id = reaper.AddRemoveReaScript(true, 0, ov_path, false)
    if id and id > 0 and reaper.GetToggleCommandStateEx(0, id) ~= 1 then
      reaper.Main_OnCommand(id, 0)
    end
  end
end

local function build_umbra_commands()
  local ov  = UI.get_bool("overlay_enabled")
  local luf = UI.get_bool("show_lufs")
  local cll = UI.get_bool("clip_lufs")
  local scp = UI.get("overlay_scope")

  return {
    {
      title = "Visualiser: Toggle All Track Overlays",
      badge = ov and "ON" or "OFF",
      key   = "",
      run   = function()
        UI.set_bool("overlay_enabled", not ov)
        if not ov then ensure_overlay_running() end
      end,
      stay  = true,
    },
    {
      title = "Visualiser: Show / Hide LUFS + Peak Badge on Tracks",
      badge = luf and "ON" or "OFF",
      key   = "",
      run   = function()
        UI.set_bool("show_lufs", not luf)
        UI.set_bool("overlay_enabled", true)
        ensure_overlay_running()
      end,
      stay  = true,
    },
    {
      title = "Visualiser: Show / Hide Loudness on Clips",
      badge = cll and "ON" or "OFF",
      key   = "",
      run   = function()
        UI.set_bool("clip_lufs", not cll)
        UI.set_bool("overlay_enabled", true)
        ensure_overlay_running()
      end,
      stay  = true,
    },
    {
      title = "Visualiser: Cycle Track Scope (All / Selected / Buses)",
      badge = scp:upper(),
      key   = "",
      run   = function()
        local nxt = (scp == "all" and "selected") or (scp == "selected" and "buses") or "all"
        UI.set("overlay_scope", nxt)
      end,
      stay  = true,
    },
    {
      title = "FX: Quick Add Plugin or Instrument (Spotlight FX Adder)",
      badge = "FX",
      key   = (UI.MOD_PRIMARY or "Ctrl") .. "+F",
      run   = function()
        local fp = script_dir .. "/Umbra Quick FX.lua"
        if reaper.file_exists(fp) then
          local id = reaper.AddRemoveReaScript(true, 0, fp, false)
          if id and id > 0 then reaper.Main_OnCommand(id, 0) end
        end
      end,
    },
    {
      title = "Audio: Open Audio Align & Non-Linear Time Warp",
      badge = "AUDIO",
      key   = "F4",
      run   = function()
        local ap = script_dir .. "/Umbra Audio Align.lua"
        if reaper.file_exists(ap) then
          local id = reaper.AddRemoveReaScript(true, 0, ap, false)
          if id and id > 0 then reaper.Main_OnCommand(id, 0) end
        end
      end,
    },
    {
      title = "Audio: Open Clip Gain Rider (Non-Destructive Vocal / Bass Leveler)",
      badge = "AUDIO",
      key   = "",
      run   = function()
        local gp = script_dir .. "/Umbra Gain Rider.lua"
        if reaper.file_exists(gp) then
          local id = reaper.AddRemoveReaScript(true, 0, gp, false)
          if id and id > 0 then reaper.Main_OnCommand(id, 0) end
        end
      end,
    },
    {
      title = "MIDI: Live Auto-Updating Chord Annotation Lane (Toggle)",
      badge = (reaper.GetExtState(UI.EXT_SECTION, "live_chords") == "1") and "ON" or "OFF",
      key   = "CHD",
      run   = function()
        local cp = script_dir .. "/Umbra Chord Stamper.lua"
        if reaper.file_exists(cp) then
          local id = reaper.AddRemoveReaScript(true, 0, cp, false)
          if id and id > 0 then reaper.Main_OnCommand(id, 0) end
        end
      end,
      stay  = true,
    },
    {
      title = "MIDI: Clear Stamped Chord Names from Clip",
      badge = "MIDI",
      key   = "",
      run   = function()
        local cp = script_dir .. "/Umbra Chord Stamper.lua"
        if reaper.file_exists(cp) then
          UMBRA_CHORD_CLEAR = true
          dofile(cp)
          UMBRA_CHORD_CLEAR = false
        end
      end,
    },
    {
      title = "Theme: Open Umbra Settings & Customiser",
      badge = "UMBRA",
      key   = "Gear",
      run   = function()
        reaper.Main_OnCommand(42234, 0)
      end,
    },
    {
      title = "Mixer: Detach / Dock Mixer Rack (Toggle Floating Window)",
      badge = reaper.GetToggleCommandState(40083) == 1 and "DOCKED" or "FLOATING",
      key   = "Shift+F3",
      run   = function()
        reaper.Main_OnCommand(40083, 0)
      end,
      stay  = true,
    },
    {
      title = "Layout: Compact Top Ruler & Main Toolbar (40px Single-Row Height)",
      badge = UI.is_compact_ruler() and "COMPACT" or "TALL",
      key   = "",
      run   = function()
        UI.set_compact_ruler(not UI.is_compact_ruler())
      end,
      stay  = true,
    },
    {
      title = "Layout: Adaptive Zoom Grid (Scale Snap Division Automatically with Zoom)",
      badge = UI.is_adaptive_grid() and "ON" or "OFF",
      key   = "",
      run   = function()
        UI.set_adaptive_grid(not UI.is_adaptive_grid())
      end,
      stay  = true,
    },
    {
      title = "Colors: Apply Hierarchy & Musical Role Track Colors",
      badge = "UMBRA",
      key   = "",
      run   = function()
        UI.apply_hierarchy_colors()
      end,
    },
    {
      title = "MIDI: Make Selected Clip Unique (Unlink from Shared Pattern Pool)",
      badge = "MIDI",
      key   = "",
      run   = function()
        reaper.Main_OnCommand(41613, 0)
      end,
    },
    {
      title = "Audio: MIDI Panic — Stop All Stuck Notes",
      badge = "AUDIO",
      key   = "Ctrl+H",
      run   = function()
        reaper.Main_OnCommand(40345, 0)
      end,
    },
  }
end

-- Enumerate REAPER actions + their live shortcuts once at popup open
local reaper_actions = {}
local bound_shortcuts = {}

local function scan_reaper_actions()
  reaper_actions = {}
  bound_shortcuts = {}
  local sections = {
    { id = 0,     label = "Playlist / Global" },
    { id = 32060, label = "Piano Roll" },
  }
  for _, s in ipairs(sections) do
    local sec = reaper.SectionFromUniqueID(s.id)
    local i = 0
    while true do
      local cmd_id, name = reaper.kbd_enumerateActions(sec, i)
      if not cmd_id or cmd_id <= 0 then break end
      if name and name ~= "" then
        local keys = {}
        local n_sc = reaper.CountActionShortcuts(sec, cmd_id)
        for k = 0, n_sc - 1 do
          local _, desc = reaper.GetActionShortcutDesc(sec, cmd_id, k)
          if desc and desc ~= "" then keys[#keys + 1] = desc end
        end
        local key_str = table.concat(keys, " / ")
        reaper_actions[#reaper_actions + 1] = {
          sec_id    = s.id,
          sec_label = s.label,
          cmd_id    = cmd_id,
          title     = name,
          title_low = name:lower(),
          key       = key_str,
          key_low   = key_str:lower(),
        }
        if #keys > 0 then
          bound_shortcuts[#bound_shortcuts + 1] = {
            sec_label = s.label,
            key       = key_str,
            title     = name,
            search    = (key_str .. " " .. name .. " " .. s.label):lower(),
          }
        end
      end
      i = i + 1
    end
  end
end

scan_reaper_actions()

local function split_words(s)
  local out = {}
  for w in (s or ""):lower():gmatch("%S+") do
    out[#out + 1] = w
  end
  return out
end

local function matches_all(hay, words)
  for i = 1, #words do
    if not hay:find(words[i], 1, true) then return false end
  end
  return true
end

local function filtered_commands(words)
  local out = {}
  for _, c in ipairs(build_umbra_commands()) do
    local hay = (c.title .. " " .. c.badge .. " " .. c.key):lower()
    if #words == 0 or matches_all(hay, words) then
      out[#out + 1] = {
        is_umbra = true,
        title    = c.title,
        badge    = c.badge,
        key      = c.key,
        run      = c.run,
        stay     = c.stay,
      }
    end
  end

  -- Add matching REAPER actions (capped to 120 visible rows so UI stays 60fps instant)
  local added = 0
  for i = 1, #reaper_actions do
    local a = reaper_actions[i]
    if (#words == 0 and a.key ~= "") or (#words > 0 and (matches_all(a.title_low, words) or matches_all(a.key_low, words))) then
      out[#out + 1] = {
        is_umbra = false,
        title    = a.title,
        badge    = a.sec_id == 32060 and "PIANO" or "",
        key      = a.key,
        run      = function()
          if a.sec_id == 32060 then
            local ed = reaper.MIDIEditor_GetActive()
            if ed then reaper.MIDIEditor_OnCommand(ed, a.cmd_id) end
          else
            reaper.Main_OnCommand(a.cmd_id, 0)
          end
        end,
      }
      added = added + 1
      if added >= 120 then break end
    end
  end
  return out
end

local MOD = UI.MOD_PRIMARY or "Ctrl"
local CORE_WORKFLOW = {
  { key = MOD .. "+K",                 scope = "Anywhere",   desc = "Open / close Command Palette & Shortcut Cheat-Sheet" },
  { key = "F1",                        scope = "Windows",    desc = "Focus Playlist (Arrange timeline) — also closes Piano Roll" },
  { key = "F2",                        scope = "Windows",    desc = "Open / close Piano Roll on selected MIDI clip" },
  { key = "F3",                        scope = "Windows",    desc = "Show / hide Mixer" },
  { key = "Shift+F3",                  scope = "Windows",    desc = "Dock / float Mixer rack (toggle docked vs separate window)" },
  { key = "F4",                        scope = "Windows",    desc = "Open / close Audio Align & Non-Linear Time Warp editor" },
  { key = "Ctrl+H",                    scope = "Anywhere",   desc = "MIDI Panic — immediately stop all stuck synth notes" },
  { key = "Scroll",                    scope = "Anywhere",   desc = "Scroll vertically (tracks up/down, or Piano Roll pitch rows)" },
  { key = MOD .. "+Scroll",            scope = "Anywhere",   desc = "Zoom horizontally (time scale)" },
  { key = "Shift+Scroll",              scope = "Anywhere",   desc = "Scroll horizontally in time (wheel down = forward in time)" },
  { key = MOD .. "+Shift+Scroll",      scope = "Anywhere",   desc = "Zoom vertically (track heights / Piano Roll note rows)" },
  { key = "Alt+Scroll",                scope = "Piano Roll", desc = "Adjust velocity / CC value for events" },
  { key = "Left-click",                scope = "Piano Roll", desc = "Insert note immediately (remembers last clicked/drawn note length)" },
  { key = "Right-drag",                scope = "Piano Roll", desc = "Sweep across notes to delete immediately" },
  { key = MOD .. "+Drag / " .. MOD .. "+D", scope = "Playlist", desc = "Duplicate MIDI clip as linked pattern copy (edit one -> all update)" },
}

local pending_exec = nil

local function draw_key_pill(dl, x, y, text, tint_u32)
  ImGui.PushFont(ctx, font_key)
  local tw, th = ImGui.CalcTextSize(ctx, text)
  local pw, ph = tw + 12, th + 6
  ImGui.DrawList_AddRectFilled(dl, x, y, x + pw, y + ph, tint_u32 or 0x33353AFF, 4.0)
  ImGui.DrawList_AddRect(dl, x, y, x + pw, y + ph, 0x4A4D55FF, 4.0, 0, 1.0)
  ImGui.DrawList_AddText(dl, x + 6, y + 3, 0xF5F7FAFF, text)
  ImGui.PopFont(ctx)
  return pw, ph
end

local function loop()
  ImGui.PushFont(ctx, font_body)
  local sv, sc = UI.push_style(ImGui, ctx)

  local vp = ImGui.GetMainViewport(ctx)
  local vx, vy = ImGui.Viewport_GetPos(vp)
  local vw, vh = ImGui.Viewport_GetSize(vp)
  local win_w, win_h = 660, 480
  ImGui.SetNextWindowPos(ctx, vx + (vw - win_w) * 0.5, vy + (vh - win_h) * 0.34, ImGui.Cond_Appearing)
  ImGui.SetNextWindowSize(ctx, win_w, win_h, ImGui.Cond_Always)

  local wflags = UI.dialog_flags(ImGui, ImGui.WindowFlags_NoResize)
  local bflag  = rawget(ImGui, "ChildFlags_Borders") or rawget(ImGui, "ChildFlags_Border") or 1

  local visible, open = ImGui.Begin(ctx, "##UmbraCommandPalette", true, wflags)

  if visible then
    if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
      open = false
    end
    if ImGui.IsKeyPressed(ctx, ImGui.Key_Tab) then
      active_tab = (active_tab == 1) and 2 or 1
      focus_search = true
    end

    -- Unified Umbra Top Mode Switcher Bar (3px Accent bar + segmented pill tabs + close pill)
    local hdl = ImGui.GetWindowDrawList(ctx)
    local hx, hy = ImGui.GetCursorScreenPos(ctx)
    ImGui.DrawList_AddRectFilled(hdl, hx, hy + 3, hx + 3.5, hy + 21, UI.accent_u32(255), 2.0)
    ImGui.Dummy(ctx, 8, 24)
    ImGui.SameLine(ctx)
    local ch_tab, nv_tab = UI.segmented(ImGui, ctx, "pal_tabs", active_tab, {
      { 1, "Commands" },
      { 2, "Cheat-Sheet" },
    }, 106, 24)
    if ch_tab then
      active_tab = nv_tab
      focus_search = true
    end
    ImGui.SameLine(ctx, win_w - 260)
    ImGui.TextDisabled(ctx, "Tab: switch  ·  Enter: run")
    ImGui.SameLine(ctx, win_w - 42)
    if ImGui.Button(ctx, "×##pal_close", 28, 24) then
      open = false
    end

    ImGui.Separator(ctx)

    -- Search Input
    ImGui.PushFont(ctx, font_input)
    ImGui.SetNextItemWidth(ctx, -1)
    if focus_search then
      ImGui.SetKeyboardFocusHere(ctx)
      focus_search = false
    end
    local hint = (active_tab == 1)
      and "Type a command, visualiser toggle, or REAPER action..."
      or  "Filter shortcuts by key (F1, Ctrl, Space) or action..."
    local ch_q, nq = ImGui.InputTextWithHint(ctx, "##umbra_search", hint, query)
    if ch_q then
      query = nq
      sel_idx = 1
    end
    ImGui.PopFont(ctx)

    local words = split_words(query)

    if active_tab == 1 then
      local items = filtered_commands(words)
      if sel_idx > #items then sel_idx = math.max(1, #items) end

      if ImGui.IsKeyPressed(ctx, ImGui.Key_DownArrow) and #items > 0 then
        sel_idx = math.min(#items, sel_idx + 1)
      elseif ImGui.IsKeyPressed(ctx, ImGui.Key_UpArrow) and #items > 0 then
        sel_idx = math.max(1, sel_idx - 1)
      elseif ImGui.IsKeyPressed(ctx, ImGui.Key_Enter) and items[sel_idx] then
        pending_exec = items[sel_idx]
      end

      ImGui.Spacing(ctx)
      if ImGui.BeginChild(ctx, "##cmd_list", -1, -1, bflag) then
        local dl = ImGui.GetWindowDrawList(ctx)
        for i = 1, #items do
          local it = items[i]
          local is_sel = (i == sel_idx)
          local rx, ry = ImGui.GetCursorScreenPos(ctx)
          local avail_w = ImGui.GetContentRegionAvail(ctx)
          if ImGui.Selectable(ctx, "##row" .. i, is_sel, 0, avail_w, 26) then
            pending_exec = it
          end
          if is_sel and (ImGui.IsKeyPressed(ctx, ImGui.Key_DownArrow) or ImGui.IsKeyPressed(ctx, ImGui.Key_UpArrow)) then
            ImGui.SetScrollHereY(ctx, 0.5)
          end

          -- Title
          local title_col = it.is_umbra and 0xFFFFFFFF or 0xE6ECF6FF
          ImGui.DrawList_AddText(dl, rx + 8, ry + 5, title_col, it.title)

          -- Right-side status badge + shortcut key pill
          local right_x = rx + avail_w - 6
          if it.key and it.key ~= "" then
            ImGui.PushFont(ctx, font_key)
            local kw = ImGui.CalcTextSize(ctx, it.key) + 12
            ImGui.PopFont(ctx)
            right_x = right_x - kw
            draw_key_pill(dl, right_x, ry + 3, it.key, 0x35373DFF)
            right_x = right_x - 6
          end
          if it.badge and it.badge ~= "" then
            local b_col = (it.badge == "ON" and UI.accent_u32(255, 0.42, 36, 37, 40))
                       or (it.badge == "OFF" and 0x54343BFF)
                       or 0x3A3C42FF
            ImGui.PushFont(ctx, font_key)
            local bw = ImGui.CalcTextSize(ctx, it.badge) + 12
            ImGui.PopFont(ctx)
            right_x = right_x - bw
            draw_key_pill(dl, right_x, ry + 3, it.badge, b_col)
          end
        end
        if #items == 0 then
          ImGui.TextDisabled(ctx, "No matching commands found.")
        end
        ImGui.EndChild(ctx)
      end
    else
      -- TAB 2: LIVE SHORTCUT CHEAT-SHEET
      ImGui.Spacing(ctx)
      if ImGui.BeginChild(ctx, "##cheat_list", -1, -1, bflag) then
        local dl = ImGui.GetWindowDrawList(ctx)

        ImGui.PushFont(ctx, font_bold)
        ImGui.PushStyleColor(ctx, ImGui.Col_Text, UI.accent_u32(255, 0.75))
        ImGui.Text(ctx, "UMBRA WORKFLOW & MOUSE SHORTCUTS")
        ImGui.PopStyleColor(ctx)
        ImGui.PopFont(ctx)
        ImGui.Separator(ctx)

        for _, cw in ipairs(CORE_WORKFLOW) do
          local hay = (cw.key .. " " .. cw.scope .. " " .. cw.desc):lower()
          if #words == 0 or matches_all(hay, words) then
            local rx, ry = ImGui.GetCursorScreenPos(ctx)
            ImGui.Dummy(ctx, 600, 25)
            local pw = draw_key_pill(dl, rx + 4, ry + 2, cw.key, UI.accent_u32(255, 0.32, 36, 37, 40))
            ImGui.DrawList_AddText(dl, rx + math.max(138, pw + 14), ry + 4, 0x9498A3FF, "[" .. cw.scope .. "]")
            ImGui.DrawList_AddText(dl, rx + 232, ry + 4, 0xEAECEFFF, cw.desc)
          end
        end

        ImGui.Spacing(ctx)
        ImGui.PushFont(ctx, font_bold)
        ImGui.PushStyleColor(ctx, ImGui.Col_Text, UI.accent_u32(255, 0.75))
        ImGui.Text(ctx, "ALL ACTIVE REAPER SHORTCUTS (LIVE FROM REAPER)")
        ImGui.PopStyleColor(ctx)
        ImGui.PopFont(ctx)
        ImGui.Separator(ctx)

        local shown = 0
        for i = 1, #bound_shortcuts do
          local bs = bound_shortcuts[i]
          if #words == 0 or matches_all(bs.search, words) then
            local rx, ry = ImGui.GetCursorScreenPos(ctx)
            ImGui.Dummy(ctx, 600, 24)
            local pw = draw_key_pill(dl, rx + 4, ry + 2, bs.key, 0x1C1D20FF)
            ImGui.DrawList_AddText(dl, rx + math.max(138, pw + 14), ry + 4, 0x868A94FF, bs.sec_label)
            ImGui.DrawList_AddText(dl, rx + 250, ry + 4, 0xD6D9E0FF, bs.title)
            shown = shown + 1
            if shown >= 200 then break end
          end
        end
        ImGui.EndChild(ctx)
      end
    end
    ImGui.End(ctx)
  end

  UI.pop_style(ImGui, ctx, sv, sc)
  ImGui.PopFont(ctx)

  if pending_exec then
    local item = pending_exec
    pending_exec = nil
    item.run()
    if not item.stay then
      open = false
    end
  end

  if open then
    reaper.defer(loop)
  else
    reaper.SetExtState(UI.EXT_SECTION, "modal_open", "0", false)
  end
end

reaper.atexit(function()
  reaper.SetExtState(UI.EXT_SECTION, "modal_open", "0", false)
end)

reaper.defer(loop)
