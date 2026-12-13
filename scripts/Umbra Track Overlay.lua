-- Umbra Track Overlay.lua
-- Click-through overlay on top of the Playlist (arrange view):
--   * a loudness badge (LUFS) + peak light on each track row
--   * loudness lines on clips, and recorded waveforms on instrument clips (see umbra_clips.lua)
-- Uses only REAPER's own data (track meters, clip audio): it adds nothing to your tracks.

local script_dir = debug.getinfo(1, "S").source:sub(2):match("^(.*)[/\\]") or "."
local UI = dofile(script_dir .. "/umbra_ui.lua")
local CL = dofile(script_dir .. "/umbra_clips.lua")

local ImGui, err = UI.load_imgui()
if not ImGui then
  reaper.MB(err, "Umbra Track Overlay", 0)
  return
end

local _, _, section_id, cmd_id = reaper.get_action_context()
if cmd_id and cmd_id > 0 then
  reaper.SetToggleCommandState(section_id, cmd_id, 1)
  reaper.RefreshToolbar2(section_id, cmd_id)
end

-- Earlier Umbra versions put a meter plugin (Umbra Track Tap) on tracks; remove any that are left
UI.remove_all_taps()

local ctx = ImGui.CreateContext("Umbra Track Overlay", ImGui.ConfigFlags_NoSavedSettings)
local font_sm = UI.create_font(ImGui, true, 11, true)
ImGui.Attach(ctx, font_sm)

-- The overlay's OS window title (not shown; it names the window for the window manager)
local OVERLAY_TITLE = "Umbra Track Overlay"

-- Peak hold per track, for the badge's light
local hold = {} -- MediaTrack* -> { db, t }

local function peak_hold(tr, peak, now)
  local h = hold[tr]
  if not h then
    h = { db = -120.0, t = 0.0 }
    hold[tr] = h
  end
  local db = peak > 0.00001 and 20.0 * math.log(peak, 10) or -120.0
  if db >= h.db then
    h.db, h.t = db, now
  elseif now - h.t > 1.8 then
    h.db = math.max(-120.0, h.db - 0.6)
  end
  return h.db
end

-- Cross-platform Arrange / Playlist canvas ("trackview") locator for Windows, macOS, and Linux SWELL
local function find_trackview_hwnd(main_hwnd)
  if not reaper.APIExists("BR_Win32_FindWindowEx") or not reaper.APIExists("BR_Win32_HwndToString") then
    return nil
  end
  local m_str = reaper.BR_Win32_HwndToString(main_hwnd)

  -- 1. Try class name REAPERTrackListWindow (Win32 / SWELL)
  local by_cls = reaper.BR_Win32_FindWindowEx(m_str, "0", "REAPERTrackListWindow", "", true, false)
  if by_cls then return by_cls end

  -- 2. Try title "trackview"
  local by_ttl = reaper.BR_Win32_FindWindowEx(m_str, "0", "", "trackview", false, true)
  if by_ttl then return by_ttl end

  -- 3. Geometric scan of direct child panes of GetMainHwnd():
  --    The Playlist/Arrange canvas is the widest non-dock/non-transport child pane!
  local best_hwnd = nil
  local best_area = 0
  local prev = "0"
  for _ = 1, 48 do
    local c = reaper.BR_Win32_FindWindowEx(m_str, prev, "", "", false, false)
    if not c then break end
    prev = reaper.BR_Win32_HwndToString(c)
    local _, txt = reaper.BR_Win32_GetWindowText(c)
    txt = txt or ""
    if txt ~= "REAPER_dock" and txt ~= "Transport" and txt ~= "Main toolbar" and not txt:find("^Track ") then
      local ok, l, t, r, b = reaper.BR_Win32_GetWindowRect(c)
      if ok and l then
        local w = math.abs(r - l)
        local h = math.abs(b - t)
        if w > 240 and h > 110 and (w * h) > best_area then
          best_area = w * h
          best_hwnd = c
        end
      end
    end
  end
  return best_hwnd
end

-- Returns (should_show, floating_blocker_hwnd_or_nil)
local function check_foreground_state(main_hwnd)
  if not reaper.APIExists("BR_Win32_GetForegroundWindow") then return true, nil end
  local fg = reaper.BR_Win32_GetForegroundWindow()
  -- In headless Xvfb (no window manager), fg can be nil; allow drawing
  if not fg then return true, nil end
  if fg == main_hwnd then return true, nil end

  -- Clicks pass through the overlay, so it never needs keyboard focus. The window manager can still
  -- give it focus (when it appears, or when another window closes); if it keeps it, keys such as
  -- Super+M act on the overlay instead of REAPER. So focus is handed straight back.
  local _, fg_text = reaper.BR_Win32_GetWindowText(fg)
  if fg_text == OVERLAY_TITLE then
    if reaper.APIExists("BR_Win32_SetForegroundWindow") then
      reaper.BR_Win32_SetForegroundWindow(main_hwnd)
    end
    return true, nil
  end


  -- If fg is a direct child control inside main_hwnd (e.g. trackview, TCP, Transport, Docked Mixer),
  -- REAPER's main window IS active and no floating popup blocks trackview!
  if reaper.APIExists("BR_Win32_GetParent") then
    local p1 = reaper.BR_Win32_GetParent(fg)
    if p1 == main_hwnd then
      return true, nil
    end
    -- Walk further up: if owned by main_hwnd (e.g. a floating FX window or dialog), exclude its rect!
    local cur = p1
    for _ = 1, 5 do
      if not cur then break end
      local pn = reaper.BR_Win32_GetParent(cur)
      if pn == main_hwnd then
        return true, fg
      end
      cur = pn
    end
  end

  -- Another desktop application (e.g. browser or terminal) has focus: hide the overlay cleanly!
  return false, nil
end

local function native_rect_to_imgui(hwnd)
  if not hwnd or not reaper.APIExists("BR_Win32_GetWindowRect") then return nil end
  local ok, l, t, r, b = reaper.BR_Win32_GetWindowRect(hwnd)
  if not ok or not l then return nil end
  local x1, y1 = ImGui.PointConvertNative(ctx, l, t, false)
  local x2, y2 = ImGui.PointConvertNative(ctx, r, b, false)
  local left, right = math.min(x1, x2), math.max(x1, x2)
  local top, bot    = math.min(y1, y2), math.max(y1, y2)
  if right - left < 8 or bot - top < 8 then return nil end
  return { x1 = left, y1 = top, x2 = right, y2 = bot, w = right - left, h = bot - top }
end

local function rects_overlap(ax1, ay1, ax2, ay2, bx1, by1, bx2, by2)
  return ax1 < bx2 and ax2 > bx1 and ay1 < by2 and ay2 > by1
end

local function should_draw_track(tr, scope)
  if scope == "selected" then
    return reaper.IsTrackSelected(tr)
  elseif scope == "buses" then
    local fd = reaper.GetMediaTrackInfo_Value(tr, "I_FOLDERDEPTH") or 0
    if fd == 1 then return true end
    local rcv = reaper.GetTrackNumSends(tr, -1)
    return rcv and rcv > 0
  end
  return true
end

-- Lift a track color to a light, soft tone so the badge's border stays
-- clearly visible over gray lanes, even when the track color itself is dark or very saturated.
local function display_rgb(r, g, b)
  local peak = math.max(r, g, b, 1)
  if peak < 225 then
    local gain = 225.0 / peak
    r, g, b = r * gain, g * gain, b * gain
  end
  -- Blend 22% toward a light neutral to soften saturation
  r = math.floor(r * 0.78 + 236 * 0.22)
  g = math.floor(g * 0.78 + 240 * 0.22)
  b = math.floor(b * 0.78 + 246 * 0.22)
  return math.min(255, r), math.min(255, g), math.min(255, b)
end

-- Loudness badge + peak light, top-right of a track row
local function draw_badge(dl, tr, lv, hold_db, x1, y1, x2, y2, opts)
  local h = y2 - y1
  if x2 - x1 < 80 or h < 15 or not lv then return end
  local alpha = opts.opacity
  local acc_r, acc_g, acc_b = UI.accent_rgb()
  local tr_r, tr_g, tr_b = display_rgb(UI.track_rgb(tr, acc_r, acc_g, acc_b))

  local has_signal = lv.db > -72.0 or hold_db > -72.0
  local value = lv.db > -72.0 and string.format("%.1f LUFS", lv.db) or "-inf LUFS"
  -- An estimate from the peak meter is marked with "~"; exact values come from REAPER's loudness meter
  local label = (lv.exact and "" or "~ ") .. value

  ImGui.PushFont(ctx, font_sm)
  local tw, th = ImGui.CalcTextSize(ctx, label)
  local pill_w = tw + 26
  local pill_h = math.min(h - 2, math.max(16, th + 4))
  local px2 = x2 - 14
  local px1 = px2 - pill_w
  local py1 = y1 + math.max(1, math.min(4, (h - pill_h) * 0.5))
  local py2 = py1 + pill_h

  local bg_a = has_signal and math.floor(228 * alpha) or math.floor(165 * alpha)
  ImGui.DrawList_AddRectFilled(dl, px1, py1, px2, py2, UI.rgba_u32(40, 43, 50, bg_a), pill_h * 0.5)
  ImGui.DrawList_AddRect(dl, px1, py1, px2, py2, UI.rgba_u32(tr_r, tr_g, tr_b, math.floor((has_signal and 235 or 130) * alpha)), pill_h * 0.5, 0, 1.2)

  local dr, dg, db = acc_r, acc_g, acc_b
  if not has_signal then
    dr, dg, db = 150, 158, 172
  elseif hold_db >= -0.1 then
    dr, dg, db = 238, 118, 124
  elseif hold_db >= -2.0 or lv.db >= -7.0 then
    dr, dg, db = 236, 198, 116
  end
  ImGui.DrawList_AddCircleFilled(dl, px1 + 9, (py1 + py2) * 0.5, 3.2, UI.rgba_u32(dr, dg, db, math.floor(250 * alpha)))

  local txt_col = has_signal and UI.rgba_u32(250, 252, 255, math.floor(255 * alpha))
                              or UI.rgba_u32(182, 190, 204, math.floor(215 * alpha))
  ImGui.DrawList_AddText(dl, px1 + 17, py1 + (pill_h - th) * 0.5, txt_col, label)
  ImGui.PopFont(ctx)
end

local last_color_proj_state = -1
-- The overlay window stays alive while the overlay is enabled (it just draws nothing when REAPER is
-- not in front), so it stays owned by REAPER's main window and moves between workspaces with it.
local owner = UI.window_owner(ImGui, ctx)
local last_rect = nil
-- On Linux the window manager focuses the overlay when it first appears; for its first seconds,
-- focus is handed back to REAPER's main window (only if REAPER had focus at that moment).
local reaper_had_focus = false

local instrument = {}      -- tracks with instrument (MIDI) clips
local last_inst_scan = 0
local last_item_check = 0
local was_playing = false
local last_t = reaper.time_precise()
local meters_applied = nil -- last value of the "loudness meters" setting that was applied
local last_meters_apply = 0
local last_env_poll = 0
local last_env_hover = -10
local cur_env_pt_scale = nil

local function sync_envelope_point_visibility(now)
  if not reaper.APIExists("SNM_SetDoubleConfigVar") then return end
  if not UI.get_bool("env_hover_points") then
    if cur_env_pt_scale ~= nil and cur_env_pt_scale ~= 1.0 then
      cur_env_pt_scale = 1.0
      reaper.SNM_SetDoubleConfigVar("env_pt_scale2", 1.0)
      reaper.UpdateArrange()
    end
    return
  end
  if now - last_env_poll < 0.05 then return end
  last_env_poll = now
  if reaper.APIExists("BR_GetMouseCursorContext") then
    local _, seg, det = reaper.BR_GetMouseCursorContext()
    local env = reaper.BR_GetMouseCursorContext_Envelope()
    if env ~= nil or seg == "envelope" or (det and det:find("env")) then
      last_env_hover = now
    end
  end
  local want = (now - last_env_hover < 0.45) and 1.0 or 0.0
  if want ~= cur_env_pt_scale then
    cur_env_pt_scale = want
    reaper.SNM_SetDoubleConfigVar("env_pt_scale2", want)
    reaper.UpdateArrange()
  end
end

local function loop()
  if reaper.GetExtState(UI.EXT_SECTION, "quit_overlay") == "1" then
    reaper.SetExtState(UI.EXT_SECTION, "quit_overlay", "0", false)
    if reaper.APIExists("SNM_SetDoubleConfigVar") then
      reaper.SNM_SetDoubleConfigVar("env_pt_scale2", 1.0)
      reaper.UpdateArrange()
    end
    CL.save()
    return
  end

  if UI.get_bool("auto_color") then
    local st = reaper.GetProjectStateChangeCount(0)
    if st ~= last_color_proj_state then
      last_color_proj_state = st
      UI.apply_hierarchy_colors()
    end
  end

  local now = reaper.time_precise()
  local dt = now - last_t
  last_t = now
  sync_envelope_point_visibility(now)

  local enabled   = UI.get_bool("overlay_enabled")
  local show_lufs = UI.get_bool("show_lufs")
  local clip_lufs = UI.get_bool("clip_lufs")
  local clip_wave = UI.get_bool("clip_wave")
  local clips_on  = clip_lufs or clip_wave
  local lufs_mode = UI.get("lufs_mode")

  if enabled and (show_lufs or clips_on) then
    local is_playing = (reaper.GetPlayState() & 1) == 1
    local n_tracks = reaper.CountTracks(0)

    -- Track levels from REAPER's meters (exact loudness where a meter shows loudness)
    CL.meter_tick(dt, lufs_mode)

    -- Optional: switch every track's meter to show loudness, so all values are exact
    local want_meters = UI.get_bool("loudness_meters")
    -- (re-applied every few seconds while on, so new tracks follow; switched back to peaks once when turned off)
    if want_meters ~= meters_applied or (want_meters and now - last_meters_apply > 2.0) then
      if want_meters or meters_applied then CL.set_loudness_meters(want_meters, lufs_mode) end
      meters_applied, last_meters_apply = want_meters, now
    end

    -- Clip loudness: recordings follow the open project, are taken while playing, are cleared where
    -- a clip changed, and are saved when playback stops; audio clips are analysed in the background
    if now - last_inst_scan > 1.5 then
      last_inst_scan = now
      instrument = clips_on and CL.instrument_tracks() or {}
      if clip_lufs then CL.scan_audio() end
    end
    CL.follow_project()
    if reaper.GetExtState(UI.EXT_SECTION, "clip_clear") == "1" then
      reaper.SetExtState(UI.EXT_SECTION, "clip_clear", "0", false)
      CL.clear_recordings()
    end
    if clips_on then
      CL.record(instrument, is_playing)
      if now - last_item_check > 0.5 then
        last_item_check = now
        CL.check_items(instrument)
      end
    end
    if clip_lufs then CL.analysis_step(now + 0.006) end
    if was_playing and not is_playing then CL.save() end
    was_playing = is_playing

    local main_hwnd = reaper.GetMainHwnd()
    local in_front, blocker_fg = check_foreground_state(main_hwnd)
    local tv_hwnd = in_front and find_trackview_hwnd(main_hwnd) or nil
    local tv_rect = tv_hwnd and native_rect_to_imgui(tv_hwnd) or nil

    local has_rect = tv_rect ~= nil and tv_rect.w > 80 and tv_rect.h > 40
    if has_rect then last_rect = tv_rect end
    local frame_rect = has_rect and tv_rect or last_rect

    if frame_rect then
      local blocker_rect = blocker_fg and native_rect_to_imgui(blocker_fg) or nil
      local midi_ed = reaper.MIDIEditor_GetActive()
      local midi_rect = midi_ed and native_rect_to_imgui(midi_ed) or nil

      ImGui.SetNextWindowPos(ctx, frame_rect.x1, frame_rect.y1)
      ImGui.SetNextWindowSize(ctx, frame_rect.w, frame_rect.h)
      local flags = ImGui.WindowFlags_NoDecoration
                  | ImGui.WindowFlags_NoBackground
                  | ImGui.WindowFlags_NoInputs
                  | ImGui.WindowFlags_NoFocusOnAppearing
                  | ImGui.WindowFlags_NoNav
                  | ImGui.WindowFlags_NoSavedSettings
      if ImGui.WindowFlags_NoDocking then
        flags = flags | ImGui.WindowFlags_NoDocking
      end

      owner.submitting()
      if UI.IS_LINUX then
        if owner.age == 0 then
          reaper_had_focus = reaper.APIExists("BR_Win32_GetForegroundWindow") and reaper.BR_Win32_GetForegroundWindow() ~= nil
        elseif reaper_had_focus and (owner.age == 6 or owner.age == 30 or owner.age == 90)
            and reaper.APIExists("BR_Win32_SetForegroundWindow") then
          reaper.BR_Win32_SetForegroundWindow(main_hwnd)
        end
      end
      local visible, _ = ImGui.Begin(ctx, OVERLAY_TITLE .. "##UmbraTrackOverlay", true, flags)
      if visible and has_rect then
        local dl = ImGui.GetWindowDrawList(ctx)
        local opts = {
          opacity   = math.max(0.15, math.min(1.0, UI.get_num("overlay_opacity", 0.88))),
          lufs_mode = lufs_mode,
          clip_lufs = clip_lufs,
          clip_wave = clip_wave,
        }
        local scope = UI.get("overlay_scope")
        local view = nil
        if clips_on then
          local t0 = reaper.GetSet_ArrangeView2(0, false, 0, 0)
          -- (the arrange view's vertical scrollbar takes the rightmost ~16 px)
          view = { t0 = t0, zoom = reaper.GetHZoomLevel(), x1 = tv_rect.x1, x2 = tv_rect.x2 - 16 }
        end
        local modal_open = reaper.GetExtState(UI.EXT_SECTION, "modal_open") == "1"

        for i = 0, n_tracks - 1 do
          local tr = reaper.GetTrack(0, i)
          local lv = CL.level[tr]
          local hold_db = peak_hold(tr, lv and lv.peak or 0.0, now)
          if reaper.IsTrackVisible(tr, false) and should_draw_track(tr, scope) then
            local tcpy = reaper.GetMediaTrackInfo_Value(tr, "I_TCPY") or 0
            local tcph = reaper.GetMediaTrackInfo_Value(tr, "I_TCPH") or 0
            local ry1 = tv_rect.y1 + tcpy
            local ry2 = ry1 + tcph
            local cy1 = math.max(tv_rect.y1, ry1)
            local cy2 = math.min(tv_rect.y2, ry2)
            if cy2 - cy1 >= 4 then
              local blocked = modal_open
              if blocker_rect and rects_overlap(tv_rect.x1, cy1, tv_rect.x2, cy2, blocker_rect.x1, blocker_rect.y1, blocker_rect.x2, blocker_rect.y2) then
                blocked = true
              end
              if midi_rect and rects_overlap(tv_rect.x1, cy1, tv_rect.x2, cy2, midi_rect.x1, midi_rect.y1, midi_rect.x2, midi_rect.y2) then
                blocked = true
              end
              if not blocked then
                -- Loudness lines and recorded waveforms on the clips, under the badge
                if view then CL.draw_track(ImGui, dl, tr, view, ry1, cy1, cy2, opts) end
                if show_lufs and cy2 - cy1 >= 18 and (cy2 - cy1) >= tcph * 0.55 then
                  draw_badge(dl, tr, lv, hold_db, tv_rect.x1, cy1, tv_rect.x2, cy2, opts)
                end
              end
            end
          end
        end
      end
      ImGui.End(ctx)
    else
      owner.skipped()
    end
  else
    owner.skipped()
  end

  reaper.defer(loop)
end

reaper.atexit(function()
  if reaper.APIExists("SNM_SetDoubleConfigVar") then
    reaper.SNM_SetDoubleConfigVar("env_pt_scale2", 1.0)
    reaper.UpdateArrange()
  end
  CL.save()
  if cmd_id and cmd_id > 0 then
    reaper.SetToggleCommandState(section_id, cmd_id, 0)
    reaper.RefreshToolbar2(section_id, cmd_id)
  end
end)

reaper.defer(loop)
