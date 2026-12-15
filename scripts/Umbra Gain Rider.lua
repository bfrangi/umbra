-- Umbra Gain Rider.lua
-- Non-Destructive Vocal, Bass & Instrument Clip Leveler for REAPER 7+.
--
-- Analyses phrase loudness on the selected audio clip and writes a clean pre-FX Take Volume envelope
-- (zero plugins added to tracks): evens out quiet and loud notes/syllables before compression while
-- keeping breaths and silent gaps gated at 0.0 dB unity gain.

local script_dir = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)[/\\]") or "."
local UI = dofile(script_dir .. "/umbra_ui.lua")

local ImGui, err = UI.load_imgui()
if not ImGui then
  reaper.MB(err, "Umbra Gain Rider", 0)
  return
end

local _, _, section_id, cmd_id = reaper.get_action_context()
if cmd_id and cmd_id > 0 then
  reaper.SetToggleCommandState(section_id, cmd_id, 1)
  reaper.RefreshToolbar2(section_id, cmd_id)
end

local ctx = ImGui.CreateContext("Umbra Gain Rider", ImGui.ConfigFlags_NavEnableKeyboard)
local font_body  = UI.create_font(ImGui, false, 13, false)
local font_title = UI.create_font(ImGui, false, 15, true)
local font_sec   = UI.create_font(ImGui, false, 11, true)
local font_mono  = UI.create_font(ImGui, true,  11, true)
ImGui.Attach(ctx, font_body)
ImGui.Attach(ctx, font_title)
ImGui.Attach(ctx, font_sec)
ImGui.Attach(ctx, font_mono)

local owner = UI.window_owner(ImGui, ctx)

-- ---------------------------------------------------------------------------------------------
-- Constants & Rider Parameters
-- ---------------------------------------------------------------------------------------------
local ANALYSIS_SR = 12000
local BLK_SEC     = 0.020                      -- 20 ms loudness block
local BLK_SAMPLES = math.floor(ANALYSIS_SR * BLK_SEC)
local WAVE_BINS   = 1600
local P_EXT_KEY   = "P_EXT:Umbra_GainRider"

local SPEEDS = {
  { 1, "Fast",   2  }, -- ~80 ms  (note / syllable riding)
  { 2, "Medium", 6  }, -- ~240 ms (natural vocal / bass phrase riding)
  { 3, "Phrase", 15 }, -- ~600 ms (gentle macro leveling)
}

local function clamp(x, lo, hi)
  if x < lo then return lo elseif x > hi then return hi end
  return x
end

local ui_cfg = {
  leveling   = 0,    -- 0..100 % leveling strength
  speed_idx  = 2,    -- 1=Fast, 2=Medium, 3=Phrase
  gate_db    = -46,  -- -65..-18 dBFS silence/breath floor (stays at 0 dB gain below gate)
  trim_db    = 0,    -- -12..+12 dB output trim
  max_boost  = 9,    -- 0..18 dB max upward boost
  max_cut    = 9,    -- 0..18 dB max downward cut
}

local function reset_cfg_defaults()
  ui_cfg.leveling  = 0
  ui_cfg.speed_idx = 2
  ui_cfg.gate_db   = -46
  ui_cfg.trim_db   = 0
  ui_cfg.max_boost = 9
  ui_cfg.max_cut   = 9
end

local clip = nil
local pan_drag = nil

-- ---------------------------------------------------------------------------------------------
-- Per-Take Persistent Metadata (P_EXT:Umbra_GainRider)
-- ---------------------------------------------------------------------------------------------
local function save_take_meta(take)
  if not take or not reaper.ValidatePtr2(0, take, "MediaItem_Take*") then return end
  local payload = string.format("v=1;lvl=%d;spd=%d;gate=%d;trim=%d;bst=%d;cut=%d",
    ui_cfg.leveling, ui_cfg.speed_idx, ui_cfg.gate_db, ui_cfg.trim_db, ui_cfg.max_boost, ui_cfg.max_cut)
  reaper.GetSetMediaItemTakeInfo_String(take, P_EXT_KEY, payload, true)
end

local function clear_take_meta(take)
  if take and reaper.ValidatePtr2(0, take, "MediaItem_Take*") then
    reaper.GetSetMediaItemTakeInfo_String(take, P_EXT_KEY, "", true)
  end
end

local function load_take_meta(take)
  if not take or not reaper.ValidatePtr2(0, take, "MediaItem_Take*") then return nil end
  local ok, raw = reaper.GetSetMediaItemTakeInfo_String(take, P_EXT_KEY, "", false)
  if not ok or not raw or not raw:find("v=1;", 1, true) then return nil end
  local kv = {}
  for k, v in raw:gmatch("([%w_]+)=([^;]+)") do kv[k] = v end
  return {
    leveling  = clamp(tonumber(kv.lvl)  or 0,   0, 100),
    speed_idx = clamp(tonumber(kv.spd)  or 2,   1, 3),
    gate_db   = clamp(tonumber(kv.gate) or -46, -65, -18),
    trim_db   = clamp(tonumber(kv.trim) or 0,   -12, 12),
    max_boost = clamp(tonumber(kv.bst)  or 9,   0, 18),
    max_cut   = clamp(tonumber(kv.cut)  or 9,   0, 18),
  }
end

-- ---------------------------------------------------------------------------------------------
-- Take Volume Envelope Access & Gain Curve Computation
-- ---------------------------------------------------------------------------------------------
local function ensure_take_vol_envelope(item, take)
  local env = reaper.GetTakeEnvelopeByName(take, "Volume")
  if env then return env end
  -- Activate Take Volume envelope on `item` while preserving selection
  reaper.PreventUIRefresh(1)
  local saved = {}
  for i = 0, reaper.CountSelectedMediaItems(0) - 1 do
    saved[i + 1] = reaper.GetSelectedMediaItem(0, i)
  end
  reaper.SelectAllMediaItems(0, false)
  reaper.SetMediaItemSelected(item, true)
  local sws_show = reaper.NamedCommandLookup("_S&M_TAKEENVSHOW1")
  if sws_show and sws_show > 0 then
    reaper.Main_OnCommand(sws_show, 0)
  else
    reaper.Main_OnCommand(40693, 0) -- Take: Toggle take volume envelope
  end
  reaper.SelectAllMediaItems(0, false)
  for i = 1, #saved do
    if reaper.ValidatePtr2(0, saved[i], "MediaItem*") then
      reaper.SetMediaItemSelected(saved[i], true)
    end
  end
  reaper.PreventUIRefresh(-1)
  return reaper.GetTakeEnvelopeByName(take, "Volume")
end

-- Recompute non-causal phrase gain curve `c.gain_db[1..nb]` from cached `c.blk_ms`
local function compute_gain_curve(c)
  if not c then return end
  local nb = #c.blk_ms
  if nb == 0 then c.gain_db = {}; return end

  local gate_lin = 10.0 ^ (ui_cfg.gate_db / 10.0)
  local knee_top = 10.0 ^ ((ui_cfg.gate_db + 7.0) / 10.0)

  -- 1. Active median loudness across gated blocks (natural phrase reference level)
  local active_e = {}
  for k = 1, nb do
    if c.blk_ms[k] >= gate_lin then
      active_e[#active_e + 1] = c.blk_ms[k]
    end
  end
  local target_db = -18.0
  if #active_e > 0 then
    table.sort(active_e)
    local med = active_e[math.max(1, math.floor(#active_e * 0.55))]
    target_db = 10.0 * math.log(math.max(1e-10, med), 10)
  end
  c.target_db = target_db

  -- 2. Symmetric zero-lag window smoothing according to chosen Speed (Fast / Medium / Phrase)
  local sp = SPEEDS[ui_cfg.speed_idx] or SPEEDS[2]
  local hw = sp[3]
  local sm_db = {}
  for k = 1, nb do
    local lo = math.max(1, k - hw)
    local hi = math.min(nb, k + hw)
    local s, wsum = 0.0, 0.0
    for j = lo, hi do
      local e = c.blk_ms[j]
      -- Down-weight silent gaps inside the window so phrase edges don't get over-boosted!
      local w = (e >= gate_lin) and 1.0 or 0.08
      s    = s + e * w
      wsum = wsum + w
    end
    local avg_e = (wsum > 0) and (s / wsum) or 1e-10
    sm_db[k] = 10.0 * math.log(math.max(1e-10, avg_e), 10)
  end

  -- 3. Apply Leveling strength, soft-knee silence gate, Max Boost/Cut clamp, and Output Trim
  local amt   = ui_cfg.leveling / 100.0
  local bst   = ui_cfg.max_boost
  local cut   = -ui_cfg.max_cut
  local trim  = ui_cfg.trim_db
  local raw_g = {}

  for k = 1, nb do
    local e = c.blk_ms[k]
    local gate_w = 0.0
    if e >= knee_top then
      gate_w = 1.0
    elseif e > gate_lin then
      local raw_db = 10.0 * math.log(e, 10)
      gate_w = clamp((raw_db - ui_cfg.gate_db) / 7.0, 0.0, 1.0)
      gate_w = gate_w * gate_w * (3.0 - 2.0 * gate_w) -- smoothstep soft knee
    end
    local delta = clamp((target_db - sm_db[k]) * amt, cut, bst) * gate_w
    raw_g[k] = delta + trim
  end

  -- 4. Gentle 5-tap Gaussian polish so envelope curves have zero zipper artifacts
  local out = {}
  local kw = { 0.12, 0.24, 0.28, 0.24, 0.12 }
  for k = 1, nb do
    local acc = 0.0
    for d = -2, 2 do
      local idx = clamp(k + d, 1, nb)
      acc = acc + raw_g[idx] * kw[d + 3]
    end
    out[k] = acc
  end
  c.gain_db = out
end

-- Write `c.gain_db` cleanly to the REAPER Take Volume envelope
local function write_gain_envelope(c)
  if not c then return end
  compute_gain_curve(c)

  local is_unity = (ui_cfg.leveling == 0 and ui_cfg.trim_db == 0)
  local env = reaper.GetTakeEnvelopeByName(c.take, "Volume")
  if is_unity and not env then
    c.active = false
    return
  end
  if not env then
    env = ensure_take_vol_envelope(c.item, c.take)
  end
  if not env then return end

  local sm   = reaper.GetEnvelopeScalingMode(env)
  local span = c.span
  local nb   = #c.gain_db

  reaper.PreventUIRefresh(1)
  reaper.DeleteEnvelopePointRange(env, -1.0, span + 10.0)

  if nb > 0 then
    local function put_pt(t_pos, db)
      local lin = 10.0 ^ (db / 20.0)
      local val = reaper.ScaleToEnvelopeMode(sm, lin)
      reaper.InsertEnvelopePoint(env, clamp(t_pos, 0.0, span), val, 0, 0.0, false, true)
    end

    put_pt(0.0, c.gain_db[1])
    local last_db = c.gain_db[1]
    local last_k  = 1
    for k = 2, nb - 1 do
      local g = c.gain_db[k]
      -- Collinearity / slope-change thinning so REAPER envelope stays light & clean
      local nxt = c.gain_db[k + 1]
      local interp = 0.5 * (last_db + nxt)
      if math.abs(g - last_db) >= 0.22 or (math.abs(g - interp) >= 0.09 and (k - last_k) >= 2) or (k - last_k) >= 12 then
        put_pt((k - 0.5) * BLK_SEC * c.playrate, g)
        last_db = g
        last_k  = k
      end
    end
    put_pt(span, c.gain_db[nb])
    reaper.Envelope_SortPoints(env)
  end

  c.active = not is_unity
  save_take_meta(c.take)
  reaper.PreventUIRefresh(-1)
  reaper.UpdateItemInProject(c.item)
  reaper.UpdateArrange()
end

-- ---------------------------------------------------------------------------------------------
-- Clip Audio Analysis & 64-Step Undo / Redo Stack
-- ---------------------------------------------------------------------------------------------
local function analyze_clip(item, take)
  local item_pos   = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
  local item_len   = math.max(0.02, reaper.GetMediaItemInfo_Value(item, "D_LENGTH"))
  local start_offs = reaper.GetMediaItemTakeInfo_Value(take, "D_STARTOFFS")
  local playrate   = math.max(0.05, reaper.GetMediaItemTakeInfo_Value(take, "D_PLAYRATE"))
  local span       = item_len * playrate
  local src        = reaper.GetMediaItemTake_Source(take)
  local src_fn     = src and reaper.GetMediaSourceFileName(src, "") or ""
  local _, tk_name = reaper.GetSetMediaItemTakeInfo_String(take, "P_NAME", "", false)
  if not tk_name or tk_name == "" then
    tk_name = src_fn:match("([^/\\]+)$") or "Audio Clip"
  end
  local _, guid = reaper.GetSetMediaItemTakeInfo_String(take, "GUID", "", false)
  local key     = string.format("%s|%s|%.5f|%.5f|%.5f", tostring(guid), src_fn, start_offs, item_len, playrate)
  local nch     = src and math.max(1, math.min(2, reaper.GetMediaSourceNumChannels(src))) or 1

  local wmin, wmax = {}, {}
  for b = 1, WAVE_BINS do wmin[b], wmax[b] = 0.0, 0.0 end
  local blk_ms = {}

  local acc = reaper.CreateTakeAudioAccessor(take)
  local total_frames = math.max(1, math.floor(item_len * ANALYSIS_SR))
  local chunk_frames = 6000
  local buf = reaper.new_array(chunk_frames * nch)
  local cursor = 0
  -- Gentle 1-pole ~120 Hz high-pass for loudness measurement so sub-rumble doesn't pull vocal/bass gain down
  local hp_prev_x, hp_prev_y = 0.0, 0.0
  local blk_acc, blk_cnt = 0.0, 0

  while cursor < total_frames do
    local to_read = math.min(chunk_frames, total_frames - cursor)
    buf.clear()
    reaper.GetAudioAccessorSamples(acc, ANALYSIS_SR, nch, cursor / ANALYSIS_SR, to_read, buf)
    local d = buf.table()
    for i = 0, to_read - 1 do
      local x = d[i * nch + 1] or 0.0
      if nch == 2 then x = 0.5 * (x + (d[i * 2 + 2] or 0.0)) end
      local gf  = cursor + i
      local bin = math.min(WAVE_BINS, math.floor((gf / total_frames) * WAVE_BINS) + 1)
      if x < wmin[bin] then wmin[bin] = x end
      if x > wmax[bin] then wmax[bin] = x end

      local y = 0.94 * (hp_prev_y + x - hp_prev_x)
      hp_prev_x, hp_prev_y = x, y
      local mix_s = 0.35 * x + 0.65 * y
      blk_acc = blk_acc + mix_s * mix_s
      blk_cnt = blk_cnt + 1
      if blk_cnt == BLK_SAMPLES then
        blk_ms[#blk_ms + 1] = blk_acc / BLK_SAMPLES
        blk_acc, blk_cnt = 0.0, 0
      end
    end
    cursor = cursor + to_read
  end
  if blk_cnt > 0 then
    blk_ms[#blk_ms + 1] = blk_acc / blk_cnt
  end
  reaper.DestroyAudioAccessor(acc)

  local meta = load_take_meta(take)
  if meta then
    for k, v in pairs(meta) do ui_cfg[k] = v end
  else
    reset_cfg_defaults()
  end

  local c = {
    item = item, take = take, key = key, name = tk_name,
    item_pos = item_pos, item_len = item_len, start_offs = start_offs,
    playrate = playrate, span = span,
    wmin = wmin, wmax = wmax, blk_ms = blk_ms, gain_db = {},
    active = (meta ~= nil and (meta.leveling > 0 or meta.trim_db ~= 0)),
    view_u0 = 0.0, view_u1 = 1.0,
    history = {}, hist_idx = 0,
  }
  compute_gain_curve(c)
  return c
end

local function capture_snapshot(label)
  return {
    label = label or "Edit",
    cfg = {
      leveling  = ui_cfg.leveling,
      speed_idx = ui_cfg.speed_idx,
      gate_db   = ui_cfg.gate_db,
      trim_db   = ui_cfg.trim_db,
      max_boost = ui_cfg.max_boost,
      max_cut   = ui_cfg.max_cut,
    },
  }
end

local function ensure_initial_history(c)
  if c and #c.history == 0 then
    c.history[1] = capture_snapshot("Initial State")
    c.hist_idx   = 1
  end
end

local function commit_undo(c, label)
  if not c then return end
  ensure_initial_history(c)
  while #c.history > c.hist_idx do table.remove(c.history) end
  c.history[#c.history + 1] = capture_snapshot(label)
  if #c.history > 64 then table.remove(c.history, 1) end
  c.hist_idx = #c.history
  reaper.Undo_OnStateChange_Item(0, "Umbra Gain Rider: " .. tostring(label), c.item)
end

local function can_undo(c) return c ~= nil and c.hist_idx and c.hist_idx > 1 end
local function can_redo(c) return c ~= nil and c.hist_idx and c.history and c.hist_idx < #c.history end

local function apply_snapshot(c, snap, tag)
  if not c or not snap then return end
  for k, v in pairs(snap.cfg) do ui_cfg[k] = v end
  write_gain_envelope(c)
  reaper.Undo_OnStateChange_Item(0, "Umbra Gain Rider: " .. tag, c.item)
end

local function perform_undo(c)
  if not can_undo(c) then return end
  local lbl = c.history[c.hist_idx].label
  c.hist_idx = c.hist_idx - 1
  apply_snapshot(c, c.history[c.hist_idx], "Undo " .. lbl)
end

local function perform_redo(c)
  if not can_redo(c) then return end
  c.hist_idx = c.hist_idx + 1
  local snap = c.history[c.hist_idx]
  apply_snapshot(c, snap, "Redo " .. snap.label)
end

local function reset_clip(c)
  if not c then return end
  ensure_initial_history(c)
  reset_cfg_defaults()
  local env = reaper.GetTakeEnvelopeByName(c.take, "Volume")
  if env then
    reaper.PreventUIRefresh(1)
    local sm = reaper.GetEnvelopeScalingMode(env)
    reaper.DeleteEnvelopePointRange(env, -1.0, c.span + 10.0)
    reaper.InsertEnvelopePoint(env, 0.0, reaper.ScaleToEnvelopeMode(sm, 1.0), 0, 0.0, false, true)
    reaper.Envelope_SortPoints(env)
    reaper.PreventUIRefresh(-1)
  end
  clear_take_meta(c.take)
  compute_gain_curve(c)
  c.active = false
  reaper.UpdateItemInProject(c.item)
  reaper.UpdateArrange()
  commit_undo(c, "Reset Gain Rider")
end

local function sync_selected_clip()
  local item = reaper.GetSelectedMediaItem(0, 0)
  if not item or not reaper.ValidatePtr2(0, item, "MediaItem*") then clip = nil; return end
  local take = reaper.GetActiveTake(item)
  if not take or not reaper.ValidatePtr2(0, take, "MediaItem_Take*") or reaper.TakeIsMIDI(take) then
    clip = nil; return
  end
  local item_pos   = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
  local item_len   = math.max(0.02, reaper.GetMediaItemInfo_Value(item, "D_LENGTH"))
  local start_offs = reaper.GetMediaItemTakeInfo_Value(take, "D_STARTOFFS")
  local playrate   = math.max(0.05, reaper.GetMediaItemTakeInfo_Value(take, "D_PLAYRATE"))
  local src        = reaper.GetMediaItemTake_Source(take)
  local src_fn     = src and reaper.GetMediaSourceFileName(src, "") or ""
  local _, guid    = reaper.GetSetMediaItemTakeInfo_String(take, "GUID", "", false)
  local key        = string.format("%s|%s|%.5f|%.5f|%.5f", tostring(guid), src_fn, start_offs, item_len, playrate)

  if not clip or clip.key ~= key then
    clip = analyze_clip(item, take)
    ensure_initial_history(clip)
  else
    clip.item_pos = item_pos
    ensure_initial_history(clip)
  end
end

-- ---------------------------------------------------------------------------------------------
-- Interactive Dual-Layer Waveform + Gain Rider Curve Canvas
-- ---------------------------------------------------------------------------------------------
local function gain_At_u(c, u)
  local nb = #c.gain_db
  if nb == 0 then return 0.0 end
  local f = clamp(u * nb + 0.5, 1.0, nb)
  local i0 = math.floor(f)
  local i1 = math.min(nb, i0 + 1)
  local t  = f - i0
  return c.gain_db[i0] * (1.0 - t) + c.gain_db[i1] * t
end

local function draw_canvas(c, avail_w, avail_h)
  local cw = math.max(360, avail_w)
  local ch = math.max(220, avail_h)
  local x1, y1 = ImGui.GetCursorScreenPos(ctx)
  local x2, y2 = x1 + cw, y1 + ch
  local zoomed  = (c.view_u1 - c.view_u0) < 0.995
  local ruler_h = 24
  local sbar_h  = zoomed and 12 or 0
  local body_y1 = y1 + ruler_h
  local body_y2 = y2 - sbar_h
  local cy      = 0.5 * (body_y1 + body_y2)
  local half_h  = (body_y2 - body_y1) * 0.44
  local db_range = 15.0 -- +/- 15 dB gain curve vertical scale

  ImGui.InvisibleButton(ctx, "##umbra_rider_canvas", cw, ch)
  local hovered = ImGui.IsItemHovered(ctx)
  local mx, my  = ImGui.GetMousePos(ctx)
  local mods    = ImGui.GetKeyMods(ctx)
  local ctrl_dn = (mods & (UI.IS_MAC and ImGui.Mod_Super or ImGui.Mod_Ctrl)) ~= 0
  local shft_dn = (mods & ImGui.Mod_Shift) ~= 0

  if hovered then
    local wv, wh = ImGui.GetMouseWheel(ctx)
    wh = wh or 0.0
    local span_u = c.view_u1 - c.view_u0
    if (ctrl_dn or not shft_dn) and math.abs(wv) > 0.001 then
      local anchor   = clamp((mx - x1) / cw, 0.0, 1.0)
      local u_mouse  = c.view_u0 + anchor * span_u
      local new_span = clamp(span_u * ((wv > 0) and 0.82 or (1.0 / 0.82)), 0.025, 1.0)
      c.view_u0 = clamp(u_mouse - anchor * new_span, 0.0, 1.0 - new_span)
      c.view_u1 = c.view_u0 + new_span
    elseif (shft_dn and math.abs(wv) > 0.001) or math.abs(wh) > 0.001 then
      local delta = ((math.abs(wh) > 0.001) and -wh or -wv) * span_u * 0.14
      c.view_u0 = clamp(c.view_u0 + delta, 0.0, 1.0 - span_u)
      c.view_u1 = c.view_u0 + span_u
    end
  end

  local u0, u1 = c.view_u0, c.view_u1
  local du     = math.max(1e-5, u1 - u0)

  if hovered and not pan_drag then
    if my < body_y1 and ImGui.IsMouseClicked(ctx, 0) then
      pan_drag = { kind = "scrub" }
    elseif zoomed and my >= body_y2 and ImGui.IsMouseDoubleClicked(ctx, 0) then
      c.view_u0, c.view_u1 = 0.0, 1.0
    elseif zoomed and my >= body_y2 and ImGui.IsMouseClicked(ctx, 0) then
      pan_drag = { kind = "sbar", start_mx = mx, start_u0 = c.view_u0 }
    elseif ImGui.IsMouseClicked(ctx, 2) then
      pan_drag = { kind = "pan", start_mx = mx, start_u0 = c.view_u0 }
    end
  end

  if pan_drag then
    if pan_drag.kind == "scrub" then
      local u_sc = clamp(u0 + ((mx - x1) / cw) * du, 0.0, 1.0)
      if ImGui.IsMouseDown(ctx, 0) then
        reaper.SetEditCurPos(c.item_pos + u_sc * c.item_len, true, false)
      else
        reaper.SetEditCurPos(c.item_pos + u_sc * c.item_len, true, true)
        pan_drag = nil
      end
    elseif pan_drag.kind == "pan" then
      if ImGui.IsMouseDown(ctx, 2) then
        local span_u = c.view_u1 - c.view_u0
        c.view_u0 = clamp(pan_drag.start_u0 - ((mx - pan_drag.start_mx) / cw) * span_u, 0.0, 1.0 - span_u)
        c.view_u1 = c.view_u0 + span_u
      else
        pan_drag = nil
      end
    elseif pan_drag.kind == "sbar" then
      if ImGui.IsMouseDown(ctx, 0) then
        local span_u = c.view_u1 - c.view_u0
        c.view_u0 = clamp(pan_drag.start_u0 + ((mx - pan_drag.start_mx) / cw), 0.0, 1.0 - span_u)
        c.view_u1 = c.view_u0 + span_u
      else
        pan_drag = nil
      end
    end
  end

  local dl = ImGui.GetWindowDrawList(ctx)
  ImGui.DrawList_AddRectFilled(dl, x1, y1, x2, y2, 0x16171AFF, 8.0)
  ImGui.DrawList_AddRectFilled(dl, x1, y1, x2, body_y1, 0x212226FF, 8.0)
  ImGui.DrawList_AddLine(dl, x1, body_y1, x2, body_y1, 0x313339FF, 1.0)
  ImGui.DrawList_PushClipRect(dl, x1 + 1, y1 + 1, x2 - 1, y2 - 1, true)

  -- 1. Bar / Beat Grid & Ruler
  local t_vis0 = c.item_pos + u0 * c.item_len
  local t_vis1 = c.item_pos + u1 * c.item_len
  local qn0 = reaper.TimeMap2_timeToQN(0, t_vis0)
  local qn1 = reaper.TimeMap2_timeToQN(0, t_vis1)
  local step_qn = ((qn1 - qn0) > 64) and 4.0 or (((qn1 - qn0) > 20) and 1.0 or 0.5)
  local q = math.floor(qn0 / step_qn) * step_qn
  ImGui.PushFont(ctx, font_mono)
  local last_lx = -200
  while q <= qn1 + step_qn do
    local gt = reaper.TimeMap2_QNToTime(0, q)
    if gt >= t_vis0 - 0.001 and gt <= t_vis1 + 0.001 then
      local gx = x1 + (((gt - c.item_pos) / c.item_len - u0) / du) * cw
      local beats, meas = reaper.TimeMap2_timeToBeats(0, gt + 1e-5)
      local is_bar = math.abs(beats) < 0.01
      ImGui.DrawList_AddLine(dl, gx, body_y1, gx, body_y2, is_bar and 0x454954BB or 0x282A3088, 1.0)
      if gx - last_lx >= 52 then
        ImGui.DrawList_AddText(dl, gx + 4, y1 + 5, is_bar and 0xE2E5ECFF or 0x8A8E98FF,
          string.format("%d.%d", (meas or 0) + 1, math.floor(beats + 0.5) + 1))
        last_lx = gx
      end
    end
    q = q + step_qn
  end

  -- +6 dB / 0 dB / -6 dB Gain Reference Guides
  for _, gdb in ipairs({ 6.0, 0.0, -6.0 }) do
    local gy = cy - (gdb / db_range) * half_h
    ImGui.DrawList_AddLine(dl, x1, gy, x2, gy, (gdb == 0.0) and 0x50546099 or 0x2D303866, 1.0)
    local lbl = (gdb > 0 and "+6 dB") or (gdb < 0 and "-6 dB") or " 0 dB"
    ImGui.DrawList_AddText(dl, x1 + 6, gy - 13, 0x7A7F8BCC, lbl)
  end
  ImGui.PopFont(ctx)

  -- 2. Original Ghost Waveform vs. Post-Rider Leveled Waveform!
  local ghost_col = 0x5E637055
  local live_col  = UI.rgba_u32(208, 214, 226, 195)
  local col_step  = 2
  local curve_pts = {}

  for px = 0, math.floor(cw) - 1, col_step do
    local ua = clamp(u0 + (px / cw) * du, 0.0, 1.0)
    local ub = clamp(u0 + ((px + col_step) / cw) * du, 0.0, 1.0)
    local b0 = clamp(math.floor(ua * WAVE_BINS) + 1, 1, WAVE_BINS)
    local b1 = clamp(math.floor(ub * WAVE_BINS) + 1, 1, WAVE_BINS)
    local lo_v, hi_v = 0.0, 0.0
    for b = b0, b1 do
      if c.wmin[b] < lo_v then lo_v = c.wmin[b] end
      if c.wmax[b] > hi_v then hi_v = c.wmax[b] end
    end
    local sx  = x1 + px + 0.5
    local gdb = gain_At_u(c, 0.5 * (ua + ub))
    local glin = 10.0 ^ (gdb / 20.0)

    if hi_v - lo_v > 0.002 then
      -- Original ghost silhouette
      ImGui.DrawList_AddLine(dl, sx, cy - hi_v * half_h, sx, cy - lo_v * half_h, ghost_col, col_step)
      -- Post-rider leveled waveform
      local l_hi = clamp(hi_v * glin, -1.05, 1.05)
      local l_lo = clamp(lo_v * glin, -1.05, 1.05)
      ImGui.DrawList_AddLine(dl, sx, cy - l_hi * half_h, sx, cy - l_lo * half_h, live_col, col_step)
    end

    local gy = clamp(cy - (gdb / db_range) * half_h, body_y1 + 3, body_y2 - 3)
    curve_pts[#curve_pts + 1] = sx
    curve_pts[#curve_pts + 1] = gy
  end

  -- 3. Smooth Accent Gain-Riding Curve Overlay
  if #curve_pts >= 4 then
    local fill_a = UI.accent_u32(34)
    for k = 1, (#curve_pts // 2) - 1 do
      local ax, ay = curve_pts[k * 2 - 1], curve_pts[k * 2]
      local bx, by = curve_pts[k * 2 + 1], curve_pts[k * 2 + 2]
      if math.abs(ay - cy) > 0.8 or math.abs(by - cy) > 0.8 then
        ImGui.DrawList_AddQuadFilled(dl, ax, cy, bx, cy, bx, by, ax, ay, fill_a)
      end
    end
    local arr = reaper.new_array(#curve_pts)
    for k = 1, #curve_pts do arr[k] = curve_pts[k] end
    ImGui.DrawList_AddPolyline(dl, arr, 0x00000099, 0, 3.2)
    ImGui.DrawList_AddPolyline(dl, arr, UI.accent_u32(248), 0, 2.0)
  end

  -- 4. Hover Gain Readout Pill
  if hovered and my >= body_y1 and my < body_y2 then
    local u_hov = clamp(u0 + ((mx - x1) / cw) * du, 0.0, 1.0)
    local gdb   = gain_At_u(c, u_hov)
    local txt   = string.format("Rider Gain: %+.1f dB", gdb)
    ImGui.PushFont(ctx, font_mono)
    local tw, th = ImGui.CalcTextSize(ctx, txt)
    local bx = clamp(mx - tw * 0.5 - 10, x1 + 58, x2 - tw - 24)
    local by = body_y1 + 6
    ImGui.DrawList_AddRectFilled(dl, bx, by, bx + tw + 20, by + th + 8, 0x131417EE, (th + 8) * 0.5)
    ImGui.DrawList_AddRect(dl, bx, by, bx + tw + 20, by + th + 8, UI.accent_u32(200), (th + 8) * 0.5, 0, 1.0)
    ImGui.DrawList_AddText(dl, bx + 10, by + 4, 0xF5F7FAFF, txt)
    ImGui.PopFont(ctx)
  end

  -- 5. Live Playhead
  local play_st = reaper.GetPlayState()
  local cur_t   = ((play_st & 1) == 1) and reaper.GetPlayPosition() or reaper.GetCursorPosition()
  if cur_t >= c.item_pos and cur_t <= c.item_pos + c.item_len then
    local cx = x1 + (((cur_t - c.item_pos) / c.item_len - u0) / du) * cw
    if cx >= x1 and cx <= x2 then
      ImGui.DrawList_AddLine(dl, cx, y1, cx, body_y2, 0xF8FAFCDE, 1.5)
    end
  end

  if zoomed then
    ImGui.DrawList_AddRectFilled(dl, x1, body_y2, x2, y2, 0x141518FF, 0.0)
    local tx1 = x1 + 4 + u0 * (cw - 8)
    local tx2 = x1 + 4 + u1 * (cw - 8)
    ImGui.DrawList_AddRectFilled(dl, tx1, body_y2 + 2.5, math.max(tx1 + 18, tx2), y2 - 2.5, 0x666972CC, 3.5)
  end

  ImGui.DrawList_PopClipRect(dl)
  ImGui.DrawList_AddRect(dl, x1, y1, x2, y2, 0x33353CFF, 8.0, 0, 1.0)
end

-- ---------------------------------------------------------------------------------------------
-- Main Window Loop
-- ---------------------------------------------------------------------------------------------
local MOD_KEY = UI.MOD_PRIMARY or "Ctrl"
local SPEED_OPTS = { { 1, "Fast" }, { 2, "Medium" }, { 3, "Phrase" } }

local function loop()
  sync_selected_clip()

  ImGui.PushFont(ctx, font_body)
  local sv, sc = UI.push_style(ImGui, ctx)

  ImGui.SetNextWindowSize(ctx, 880, 500, ImGui.Cond_FirstUseEver)
  ImGui.SetNextWindowSizeConstraints(ctx, 740, 380, 4000, 4000)
  owner.submitting()
  local visible, open = ImGui.Begin(ctx, "Umbra — Clip Gain Rider", true,
    UI.dialog_flags(ImGui, ImGui.WindowFlags_NoScrollbar | ImGui.WindowFlags_NoScrollWithMouse))

  if visible then
    if ImGui.IsWindowFocused(ctx, ImGui.FocusedFlags_RootAndChildWindows) then
      if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
        open = false
      elseif ImGui.IsKeyPressed(ctx, ImGui.Key_Space) then
        reaper.Main_OnCommand(40044, 0)
      end
    end
    local uact = UI.check_undo_keys(ImGui, ctx)
    if uact == "undo" and clip then perform_undo(clip)
    elseif uact == "redo" and clip then perform_redo(clip) end

    local sub = clip
      and string.format("%s  ·  Ref %.1f dBFS  (pre-FX clip envelope)", clip.name, clip.target_db or -18.0)
      or  "Select a vocal, bass, or instrument audio clip in the Playlist"

    local closed = UI.header_bar(ImGui, ctx, font_title, "GAIN RIDER", sub, clip and 212 or 0, clip and function()
      local u_ok = can_undo(clip)
      ImGui.BeginDisabled(ctx, not u_ok)
      if ImGui.Button(ctx, "↶##undo", 32, 24) then perform_undo(clip) end
      ImGui.EndDisabled(ctx)
      if can_undo(clip) and ImGui.IsItemHovered(ctx) then
        ImGui.SetTooltip(ctx, "Undo: " .. tostring(clip.history[clip.hist_idx].label) .. "  (" .. MOD_KEY .. "+Z)")
      end

      ImGui.SameLine(ctx, 0, 4)
      local r_ok = can_redo(clip)
      ImGui.BeginDisabled(ctx, not r_ok)
      if ImGui.Button(ctx, "↷##redo", 32, 24) then perform_redo(clip) end
      ImGui.EndDisabled(ctx)
      if can_redo(clip) and ImGui.IsItemHovered(ctx) then
        ImGui.SetTooltip(ctx, "Redo: " .. tostring(clip.history[clip.hist_idx + 1].label) .. "  (" .. MOD_KEY .. "+Shift+Z)")
      end

      ImGui.SameLine(ctx, 0, 10)
      local is_playing = (reaper.GetPlayState() & 1) == 1
      if UI.pill_button(ImGui, ctx, is_playing and "Stop" or "Play", is_playing, 68, 24) then
        reaper.Main_OnCommand(40044, 0)
      end

      ImGui.SameLine(ctx, 0, 6)
      ImGui.BeginDisabled(ctx, not clip.active)
      if ImGui.Button(ctx, "Reset", 64, 24) then reset_clip(clip) end
      ImGui.EndDisabled(ctx)
    end or nil)
    if closed then open = false end

    if not clip then
      ImGui.Spacing(ctx)
      if UI.card_begin(ImGui, ctx, "empty", font_sec, "SELECT AN AUDIO CLIP") then
        ImGui.TextDisabled(ctx, "Click any vocal, bass, dialogue, or instrument audio clip in the Playlist to level")
        ImGui.TextDisabled(ctx, "quiet and loud phrases non-destructively via REAPER's pre-FX clip volume envelope.")
      end
      UI.card_end(ImGui, ctx)
    else
      ImGui.Spacing(ctx)

      if UI.card_begin(ImGui, ctx, "rider_tb", font_sec, nil) then
        local card_x0 = ImGui.GetCursorPosX(ctx)
        local bar_w   = ImGui.GetContentRegionAvail(ctx)
        local dl_tb   = ImGui.GetWindowDrawList(ctx)

        -- 1. Leveling Strength (0..100%)
        local ch_lvl, nv_lvl, rel_lvl = UI.mac_slider(
          ImGui, ctx, "lvl", "Leveling", ui_cfg.leveling, 0, 100,
          ui_cfg.leveling .. "%", 160, 0, false, font_mono)
        if ch_lvl then
          ui_cfg.leveling = nv_lvl
          write_gain_envelope(clip)
        end
        if rel_lvl then commit_undo(clip, "Leveling (" .. ui_cfg.leveling .. "%)") end

        ImGui.SameLine(ctx, 0, 14)
        local sx1, sy1 = ImGui.GetCursorScreenPos(ctx)
        ImGui.DrawList_AddLine(dl_tb, sx1, sy1 + 3, sx1, sy1 + 30, 0x353840FF, 1.0)
        ImGui.Dummy(ctx, 8, 33)
        ImGui.SameLine(ctx, 0, 4)

        -- 2. Response Speed (Fast / Medium / Phrase)
        ImGui.BeginGroup(ctx)
        local gx0, gy0 = ImGui.GetCursorScreenPos(ctx)
        ImGui.DrawList_AddText(dl_tb, gx0 + 2, gy0, 0xC8CCD6FF, "Response")
        ImGui.SetCursorScreenPos(ctx, gx0, gy0 + 16)
        local ch_sp, nv_sp = UI.segmented(ImGui, ctx, "rspd", ui_cfg.speed_idx, SPEED_OPTS, 54, 22)
        if ch_sp then
          ui_cfg.speed_idx = nv_sp
          write_gain_envelope(clip)
          commit_undo(clip, "Response (" .. SPEED_OPTS[nv_sp][2] .. ")")
        end
        ImGui.EndGroup(ctx)

        -- 3. Silence / Breath Gate Floor (-65..-18 dBFS)
        ImGui.SameLine(ctx, 0, 16)
        local ch_gt, nv_gt, rel_gt = UI.mac_slider(
          ImGui, ctx, "gate", "Noise Gate", ui_cfg.gate_db, -65, -18,
          ui_cfg.gate_db .. " dB", 148, -46, false, font_mono)
        if ch_gt then
          ui_cfg.gate_db = nv_gt
          write_gain_envelope(clip)
        end
        if rel_gt then commit_undo(clip, "Gate (" .. ui_cfg.gate_db .. " dB)") end

        -- 4. Output Trim (-12..+12 dB bipolar)
        ImGui.SameLine(ctx, 0, 16)
        local trim_txt = (ui_cfg.trim_db == 0) and "0 dB" or string.format("%+d dB", ui_cfg.trim_db)
        local trim_w   = math.max(116, math.min(148, bar_w - 625))
        local ch_tr, nv_tr, rel_tr = UI.mac_slider(
          ImGui, ctx, "trim", "Output Trim", ui_cfg.trim_db, -12, 12,
          trim_txt, trim_w, 0, true, font_mono)
        if ch_tr then
          ui_cfg.trim_db = nv_tr
          write_gain_envelope(clip)
        end
        if rel_tr then commit_undo(clip, "Output Trim (" .. trim_txt .. ")") end

        -- 5. Flush-Right Options Popover (Max Boost / Max Cut range)
        local opt_w = 80
        ImGui.SameLine(ctx, math.max(630, card_x0 + bar_w - opt_w))
        ImGui.BeginGroup(ctx)
        ImGui.Dummy(ctx, 1, 5)
        local custom_rng = (ui_cfg.max_boost ~= 9 or ui_cfg.max_cut ~= 9)
        if UI.pill_button(ImGui, ctx, "Options...", custom_rng, opt_w, 24) then
          ImGui.OpenPopup(ctx, "##umbra_rider_opts")
        end
        ImGui.EndGroup(ctx)

        if ImGui.BeginPopup(ctx, "##umbra_rider_opts") then
          ImGui.PushFont(ctx, font_sec)
          ImGui.PushStyleColor(ctx, ImGui.Col_Text, UI.accent_u32(255, 0.85))
          ImGui.Text(ctx, "GAIN RIDER RANGE LIMITS")
          ImGui.PopStyleColor(ctx)
          ImGui.PopFont(ctx)
          ImGui.Separator(ctx)
          ImGui.Spacing(ctx)

          local ch_b, nv_b, rel_b = UI.mac_row_slider(
            ImGui, ctx, "mbst", "Max Upward Boost", ui_cfg.max_boost, 0, 18, "+" .. ui_cfg.max_boost .. " dB", 150, 9, font_mono)
          if ch_b then ui_cfg.max_boost = nv_b; write_gain_envelope(clip) end
          if rel_b then commit_undo(clip, "Max Boost (+" .. ui_cfg.max_boost .. " dB)") end

          local ch_c, nv_c, rel_c = UI.mac_row_slider(
            ImGui, ctx, "mcut", "Max Downward Cut", ui_cfg.max_cut, 0, 18, "-" .. ui_cfg.max_cut .. " dB", 150, 9, font_mono)
          if ch_c then ui_cfg.max_cut = nv_c; write_gain_envelope(clip) end
          if rel_c then commit_undo(clip, "Max Cut (-" .. ui_cfg.max_cut .. " dB)") end

          ImGui.EndPopup(ctx)
        end
      end
      UI.card_end(ImGui, ctx)

      local aw, ah = ImGui.GetContentRegionAvail(ctx)
      draw_canvas(clip, aw, math.max(180, ah - ImGui.GetTextLineHeightWithSpacing(ctx) - 2))

      ImGui.TextDisabled(ctx,
        "Bright waveform: leveled output  ·  Dark shadow: original  ·  Accent curve: pre-FX clip volume envelope  ·  Scroll: zoom  ·  Right-click slider: reset")
    end
    ImGui.End(ctx)
  end

  UI.pop_style(ImGui, ctx, sv, sc)
  ImGui.PopFont(ctx)

  if open then reaper.defer(loop) end
end

reaper.atexit(function()
  if cmd_id and cmd_id > 0 then
    reaper.SetToggleCommandState(section_id, cmd_id, 0)
    reaper.RefreshToolbar2(section_id, cmd_id)
  end
end)

reaper.defer(loop)
