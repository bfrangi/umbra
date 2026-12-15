-- Umbra Quick FX.lua
-- Spotlight-style macOS Quick FX & Instrument Adder Popup for REAPER 7+.
--
-- Fuzzy-searches all installed CLAP, VST3, AU, VST, LV2, and JSFX plugins via EnumInstalledFX,
-- remembers recent plugins at the top, and inserts directly onto selected tracks (or selected clips
-- with Alt+Enter) without opening REAPER's legacy FX Browser window.

local script_dir = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)[/\\]") or "."
local UI = dofile(script_dir .. "/umbra_ui.lua")

local ImGui, err = UI.load_imgui()
if not ImGui then
  reaper.MB(err, "Umbra Quick FX", 0)
  return
end

reaper.SetExtState(UI.EXT_SECTION, "modal_open", "1", false)

local ctx = ImGui.CreateContext("Umbra Quick FX", ImGui.ConfigFlags_NoSavedSettings)
local font_body  = UI.create_font(ImGui, false, 13, false)
local font_input = UI.create_font(ImGui, false, 15, false)
local font_title = UI.create_font(ImGui, false, 14, true)
local font_pill  = UI.create_font(ImGui, true,  10, true)
ImGui.Attach(ctx, font_body)
ImGui.Attach(ctx, font_input)
ImGui.Attach(ctx, font_title)
ImGui.Attach(ctx, font_pill)

local MOD_KEY = UI.MOD_PRIMARY or "Ctrl"

-- ---------------------------------------------------------------------------------------------
-- Recent Plugins Persistence & Installed FX Catalog
-- ---------------------------------------------------------------------------------------------
local function load_recent_map()
  local raw = reaper.GetExtState(UI.EXT_SECTION, "recent_fx") or ""
  local list, rank = {}, {}
  for line in raw:gmatch("[^\n]+") do
    if line ~= "" and not rank[line] then
      list[#list + 1] = line
      rank[line] = #list
    end
  end
  return list, rank
end

local function record_recent_fx(raw_name)
  local list = load_recent_map()
  local out = { raw_name }
  for i = 1, #list do
    if list[i] ~= raw_name and #out < 14 then
      out[#out + 1] = list[i]
    end
  end
  reaper.SetExtState(UI.EXT_SECTION, "recent_fx", table.concat(out, "\n"), true)
end

local recent_list, recent_rank = load_recent_map()
local catalog = {}

local function parse_fx_entry(raw_name)
  local prefix, rest = raw_name:match("^([A-Za-z0-9]+i?):%s*(.+)$")
  local fmt = "FX"
  local is_inst = false
  local body = raw_name

  if prefix and rest then
    local up = prefix:upper()
    is_inst = (prefix:sub(-1):lower() == "i") and (up ~= "AUI" or true)
    if up:sub(1, 2) == "JS" then
      fmt = "JSFX"
      is_inst = false
    else
      fmt = is_inst and (up:sub(1, -2) .. "i") or up
    end
    body = rest
  elseif raw_name == "Container" or raw_name == "Video processor" then
    fmt = "REAPER"
  end

  -- Extract trailing "(Developer)" if present
  local clean_title, vendor = body:match("^(.-)%s*%(([^%(%)]+)%)%s*$")
  if not clean_title or clean_title == "" then
    clean_title = body
    vendor = (fmt == "JSFX") and "JSFX" or ""
  end

  return {
    raw_name  = raw_name,
    title     = clean_title,
    title_low = clean_title:lower(),
    vendor    = vendor,
    fmt       = fmt,
    is_inst   = is_inst,
    search    = (clean_title .. " " .. vendor .. " " .. fmt .. " " .. raw_name):lower(),
  }
end

local function scan_installed_fx()
  catalog = {}
  if not reaper.EnumInstalledFX then return end
  local i = 0
  while i < 20000 do
    local ok, nm = reaper.EnumInstalledFX(i)
    if not ok then break end
    if nm and nm ~= "" then
      catalog[#catalog + 1] = parse_fx_entry(nm)
    end
    i = i + 1
  end
end

scan_installed_fx()

-- ---------------------------------------------------------------------------------------------
-- Search, Filtering & Insertion
-- ---------------------------------------------------------------------------------------------
local filter_cat   = "all" -- "all", "fx", "inst", "jsfx"
local query        = ""
local sel_idx      = 1
local focus_search = true

local FILTER_TABS = {
  { "all",  "All" },
  { "fx",   "Effects" },
  { "inst", "Instruments" },
  { "jsfx", "JSFX" },
}

local function split_words(s)
  local out = {}
  for w in (s or ""):lower():gmatch("%S+") do out[#out + 1] = w end
  return out
end

local function matches_cat(item, cat)
  if cat == "all" then return true
  elseif cat == "inst" then return item.is_inst
  elseif cat == "jsfx" then return item.fmt == "JSFX"
  elseif cat == "fx" then return (not item.is_inst) and (item.fmt ~= "JSFX") end
  return true
end

local function filtered_fx(words)
  local matches = {}
  local first_w = words[1]

  for i = 1, #catalog do
    local it = catalog[i]
    if matches_cat(it, filter_cat) then
      local ok = true
      for w = 1, #words do
        if not it.search:find(words[w], 1, true) then ok = false; break end
      end
      if ok then
        local score = 0
        local r_idx = recent_rank[it.raw_name]
        local fmt_bonus = (it.fmt == "CLAP" or it.fmt == "CLAPi") and 24
                       or ((it.fmt == "VST3" or it.fmt == "VST3i") and 20)
                       or ((it.fmt == "AU" or it.fmt == "AUi" or it.fmt == "VST" or it.fmt == "VSTi") and 14)
                       or 0
        if #words == 0 then
          score = (r_idx and (1000 - r_idx * 10) or 0) + fmt_bonus
        else
          if it.title_low == first_w then score = score + 500
          elseif it.title_low:sub(1, #first_w) == first_w then score = score + 300
          elseif it.title_low:find(first_w, 1, true) then score = score + 160 end
          score = score + fmt_bonus
          if r_idx then score = score + (60 - r_idx * 2) end
        end
        matches[#matches + 1] = { item = it, score = score, recent = r_idx ~= nil }
      end
    end
  end

  table.sort(matches, function(a, b)
    if a.score ~= b.score then return a.score > b.score end
    return a.item.title_low < b.item.title_low
  end)

  local out = {}
  local limit = math.min(140, #matches)
  for i = 1, limit do out[i] = matches[i] end
  return out
end

local function insert_fx(entry, mode_take, float_ui)
  local it = entry.item
  reaper.Undo_BeginBlock()

  if mode_take then
    local n_items = reaper.CountSelectedMediaItems(0)
    for i = 0, n_items - 1 do
      local item = reaper.GetSelectedMediaItem(0, i)
      local tk = item and reaper.GetActiveTake(item)
      if tk then
        local idx = reaper.TakeFX_AddByName(tk, it.raw_name, -1)
        if float_ui and i == 0 and idx >= 0 then
          reaper.TakeFX_Show(tk, idx, 3)
        end
      end
    end
  else
    local targets = {}
    local n_sel = reaper.CountSelectedTracks(0)
    for i = 0, n_sel - 1 do
      targets[#targets + 1] = reaper.GetSelectedTrack(0, i)
    end
    if #targets == 0 then
      if reaper.IsTrackSelected(reaper.GetMasterTrack(0)) then
        targets[1] = reaper.GetMasterTrack(0)
      else
        -- Create a new track cleanly when inserting an instrument/FX into an empty selection!
        local n_tr = reaper.CountTracks(0)
        reaper.InsertTrackAtIndex(n_tr, true)
        local ntr = reaper.GetTrack(0, n_tr)
        reaper.GetSetMediaTrackInfo_String(ntr, "P_NAME", it.title, true)
        reaper.SetOnlyTrackSelected(ntr)
        if it.is_inst then
          reaper.SetMediaTrackInfo_Value(ntr, "I_RECARM", 1)
          reaper.SetMediaTrackInfo_Value(ntr, "I_RECMON", 1)
        end
        targets[1] = ntr
      end
    end

    for i = 1, #targets do
      local tr = targets[i]
      local idx = reaper.TrackFX_AddByName(tr, it.raw_name, false, -1)
      if float_ui and i == 1 and idx >= 0 then
        reaper.TrackFX_Show(tr, idx, 3)
      end
    end
  end

  record_recent_fx(it.raw_name)
  recent_list, recent_rank = load_recent_map()
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()
  reaper.Undo_EndBlock("Umbra Quick FX: Add " .. it.title, -1)
end

-- ---------------------------------------------------------------------------------------------
-- UI Rendering
-- ---------------------------------------------------------------------------------------------
local function draw_badge(dl, x, y, text, bg_u32, fg_u32)
  ImGui.PushFont(ctx, font_pill)
  local tw, th = ImGui.CalcTextSize(ctx, text)
  local pw, ph = tw + 12, th + 5
  ImGui.DrawList_AddRectFilled(dl, x, y, x + pw, y + ph, bg_u32, 4.0)
  ImGui.DrawList_AddText(dl, x + 6, y + 2.5, fg_u32 or 0xF2F4F8FF, text)
  ImGui.PopFont(ctx)
  return pw
end

local pending_add = nil

local function loop()
  ImGui.PushFont(ctx, font_body)
  local sv, sc = UI.push_style(ImGui, ctx)

  local vp = ImGui.GetMainViewport(ctx)
  local vx, vy = ImGui.Viewport_GetPos(vp)
  local vw, vh = ImGui.Viewport_GetSize(vp)
  local win_w, win_h = 660, 470
  ImGui.SetNextWindowPos(ctx, vx + (vw - win_w) * 0.5, vy + (vh - win_h) * 0.32, ImGui.Cond_Appearing)
  ImGui.SetNextWindowSize(ctx, win_w, win_h, ImGui.Cond_Always)

  local wflags = UI.dialog_flags(ImGui, ImGui.WindowFlags_NoResize)
  local bflag  = rawget(ImGui, "ChildFlags_Borders") or rawget(ImGui, "ChildFlags_Border") or 1

  local visible, open = ImGui.Begin(ctx, "##UmbraQuickFX", true, wflags)

  if visible then
    if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then open = false end
    if ImGui.IsKeyPressed(ctx, ImGui.Key_Tab) then
      local idx = 1
      for i, t in ipairs(FILTER_TABS) do if t[1] == filter_cat then idx = i; break end end
      filter_cat = FILTER_TABS[(idx % #FILTER_TABS) + 1][1]
      sel_idx = 1
      focus_search = true
    end

    local n_tr = reaper.CountSelectedTracks(0)
    local sub = (n_tr > 0) and string.format("%d track%s selected", n_tr, n_tr == 1 and "" or "s") or "New track"
    if UI.header_bar(ImGui, ctx, font_title, "QUICK FX", sub, 304, function()
      local ch_f, nv_f = UI.segmented(ImGui, ctx, "fx_cat", filter_cat, FILTER_TABS, 54, 22)
      if ch_f then filter_cat = nv_f; sel_idx = 1; focus_search = true end
    end) then
      open = false
    end

    -- Search Input
    ImGui.PushFont(ctx, font_input)
    ImGui.SetNextItemWidth(ctx, -1)
    if focus_search then
      ImGui.SetKeyboardFocusHere(ctx)
      focus_search = false
    end
    local ch_q, nq = ImGui.InputTextWithHint(ctx, "##qfx_search",
      "Search plugins by name, developer, or format (CLAP, VST3, JSFX)...", query)
    if ch_q then
      query = nq
      sel_idx = 1
    end
    ImGui.PopFont(ctx)

    local words = split_words(query)
    local items = filtered_fx(words)
    if sel_idx > #items then sel_idx = math.max(1, #items) end

    local mods    = ImGui.GetKeyMods(ctx)
    local shft_dn = (mods & ImGui.Mod_Shift) ~= 0
    local alt_dn  = (mods & ImGui.Mod_Alt) ~= 0
    local ctrl_dn = (mods & (UI.IS_MAC and ImGui.Mod_Super or ImGui.Mod_Ctrl)) ~= 0

    if ImGui.IsKeyPressed(ctx, ImGui.Key_DownArrow) and #items > 0 then
      sel_idx = math.min(#items, sel_idx + 1)
    elseif ImGui.IsKeyPressed(ctx, ImGui.Key_UpArrow) and #items > 0 then
      sel_idx = math.max(1, sel_idx - 1)
    elseif ImGui.IsKeyPressed(ctx, ImGui.Key_Enter) and items[sel_idx] then
      pending_add = { entry = items[sel_idx], take = alt_dn, float = not shft_dn, stay = ctrl_dn }
    end

    ImGui.Spacing(ctx)
    local list_h = win_h - 122
    if ImGui.BeginChild(ctx, "##qfx_list", -1, list_h, bflag) then
      local dl = ImGui.GetWindowDrawList(ctx)
      for i = 1, #items do
        local row   = items[i]
        local it    = row.item
        local is_s  = (i == sel_idx)
        local rx, ry = ImGui.GetCursorScreenPos(ctx)
        local aw     = ImGui.GetContentRegionAvail(ctx)

        if ImGui.Selectable(ctx, "##fxrow_" .. i, is_s, 0, aw, 26) then
          pending_add = { entry = row, take = alt_dn, float = not shft_dn, stay = ctrl_dn }
        end
        if is_s and (ImGui.IsKeyPressed(ctx, ImGui.Key_DownArrow) or ImGui.IsKeyPressed(ctx, ImGui.Key_UpArrow)) then
          ImGui.SetScrollHereY(ctx, 0.5)
        end

        ImGui.DrawList_AddText(dl, rx + 8, ry + 5, 0xF2F4F8FF, it.title)
        if it.vendor ~= "" then
          local tw = ImGui.CalcTextSize(ctx, it.title)
          ImGui.DrawList_AddText(dl, rx + 16 + tw, ry + 5, 0x8A8E99FF, it.vendor)
        end

        -- Right badges: RECENT + Format (CLAP / VST3 /VST3i / JSFX)
        local right_x = rx + aw - 8
        local fmt_bg = it.is_inst and UI.accent_u32(255, 0.44, 36, 37, 40) or 0x33363EFF
        ImGui.PushFont(ctx, font_pill)
        local fw = ImGui.CalcTextSize(ctx, it.fmt) + 12
        ImGui.PopFont(ctx)
        right_x = right_x - fw
        draw_badge(dl, right_x, ry + 4, it.fmt, fmt_bg)

        if row.recent and #words == 0 then
          ImGui.PushFont(ctx, font_pill)
          local rw = ImGui.CalcTextSize(ctx, "RECENT") + 12
          ImGui.PopFont(ctx)
          right_x = right_x - rw - 6
          draw_badge(dl, right_x, ry + 4, "RECENT", 0x292C33FF, 0xA8AEBAFF)
        end
      end
      if #items == 0 then
        ImGui.TextDisabled(ctx, "No matching plugins installed.")
      end
      ImGui.EndChild(ctx)
    end

    ImGui.TextDisabled(ctx,
      "Enter: add  ·  Shift+Enter: silent  ·  Alt+Enter: clip FX  ·  " .. MOD_KEY .. "+Enter: stay open  ·  Tab: category")
    ImGui.End(ctx)
  end

  UI.pop_style(ImGui, ctx, sv, sc)
  ImGui.PopFont(ctx)

  if pending_add then
    local p = pending_add
    pending_add = nil
    insert_fx(p.entry, p.take, p.float)
    if not p.stay then open = false end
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
