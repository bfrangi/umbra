-- Umbra Audio Align.lua
-- Studio One-style Audio Bend / Strum Aligner & Non-Linear Time-Warp Curve Editor for REAPER 7+.
--
-- Features:
--   * High-pass transient onset detector tuned for guitar strums, bass, drums, and acoustic instruments
--     (detects new pick/strum attacks even over ringing chords, reading unwarped source audio).
--   * Live musical grid alignment: Sensitivity, Min Gap, Grid (Project, 1/4..1/32 & Triplets),
--     Swing, Max Snap Window, and continuous 0..100% Align Strength.
--   * Non-linear speed curves per stretch segment (native REAPER élastique 3 Pro Stretch Marker slopes):
--     visualize both the live warped waveform and the instantaneous playback-speed profile (e.g. faster
--     speed at the beginning of a stretch and slower toward the end), and drag either side of any
--     segment's speed line up/down directly on the interactive canvas.
--   * Optional "Protect Pick Attack (35 ms)" guard anchors so guitar pick transients stay at 1.00x speed
--     while only the chord ring/tail stretches.

local script_dir = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)[/\\]") or "."
local UI = dofile(script_dir .. "/umbra_ui.lua")

local ImGui, err = UI.load_imgui()
if not ImGui then
  reaper.MB(err, "Umbra Audio Align", 0)
  return
end

local _, _, section_id, cmd_id = reaper.get_action_context()
if cmd_id and cmd_id > 0 then
  reaper.SetToggleCommandState(section_id, cmd_id, 1)
  reaper.RefreshToolbar2(section_id, cmd_id)
end

local ctx = ImGui.CreateContext("Umbra Audio Align", ImGui.ConfigFlags_NavEnableKeyboard)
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
-- Constants & Musical Grid Definitions
-- ---------------------------------------------------------------------------------------------
local ANALYSIS_SR = 12000
local HOP_SAMPLES = 60          -- 5 ms analysis hop at 12 kHz
local HOP_SEC     = HOP_SAMPLES / ANALYSIS_SR
local WAVE_BINS   = 1800        -- high-resolution min/max waveform envelope bins
local MAX_SLOPE   = 0.92        -- keeps minimum endpoint speed >= 0.08x avg speed (no zero-rate stall)
local MIN_SEG_SEC = 0.012       -- minimum 12 ms gap between adjacent stretch markers

local GRIDS = {
  { id = "proj",  label = "Project Grid", qn = nil },
  { id = "1/4",   label = "1/4 Note",     qn = 1.0 },
  { id = "1/8",   label = "1/8 Note",     qn = 0.5 },
  { id = "1/8T",  label = "1/8 Triplet",  qn = 1.0 / 3.0 },
  { id = "1/16",  label = "1/16 Note",    qn = 0.25 },
  { id = "1/16T", label = "1/16 Triplet", qn = 1.0 / 6.0 },
  { id = "1/32",  label = "1/32 Note",    qn = 0.125 },
  { id = "guide", label = "Guide Clip",   qn = nil, is_guide = true },
}
local GUIDE_GRID_IDX = 8

local function clamp(x, lo, hi)
  if x < lo then return lo elseif x > hi then return hi end
  return x
end

-- Discover available élastique 3 Pro modes dynamically from REAPER so pitchmode IDs are always exact
local PITCH_PRESETS = {
  { label = "Project Default (élastique 3 Pro)", mode = -1 },
}
do
  if reaper.EnumPitchShiftModes then
    local m = 0
    while m < 32 do
      local ok, mname = reaper.EnumPitchShiftModes(m)
      if not ok then break end
      if mname and mname:lower():find("lastique") and mname:find("3") and mname:lower():find("pro") then
        -- Submodes: look for Normal, Transient / Synchronized, Soloist
        local sub = 0
        while sub < 32 do
          local sname = reaper.EnumPitchShiftSubModes(m, sub)
          if not sname then break end
          local low = sname:lower()
          if sname == "Normal" or low:find("synchron") or low:find("transient") or low:find("soloist (monophonic)") then
            PITCH_PRESETS[#PITCH_PRESETS + 1] = {
              label = "élastique 3 Pro — " .. sname,
              mode  = (m << 16) | sub,
            }
          end
          sub = sub + 1
        end
        break
      end
      m = m + 1
    end
  end
end

-- ---------------------------------------------------------------------------------------------
-- Active Clip & Unwarped Audio Analysis State
-- ---------------------------------------------------------------------------------------------
local ui_cfg = {
  sensitivity   = 62,     -- 0..100 %
  min_gap_ms    = 90,     -- 40..400 ms
  grid_idx      = 5,      -- default: 1/16 Note (8 = Reference Track)
  ref_guid      = "",     -- GUID of chosen Reference Track when grid_idx == GUIDE_GRID_IDX
  strength      = 0,      -- 0..100 % quantize pull
  max_window_ms = 140,    -- 30..350 ms max snap capture window
  swing         = 0,      -- 0..75 %
  global_curve  = 0,      -- -90..+90 % (+ = Faster Start / Slower End; - = Slower Start / Faster End)
  protect_atk   = false,  -- lock first 35 ms after each transient at 1.00x unstretched speed
  snap_drag     = false,  -- snap manual marker drag to grid (Shift inverts)
  show_speed    = true,
}

local clip = nil
-- clip = {
--   item, take, key, name,
--   item_pos, item_len, start_offs, playrate, span,
--   wmin = {}, wmax = {},        -- 1..WAVE_BINS unwarped audio peaks
--   candidates = {},             -- sorted candidate onsets: { rel_t (0..item_len), norm_score (0..1) }
--   markers = {},                -- active logical markers when applied:
--                                --   { pos, orig_pos, src_pos, slope, base_slope, is_edge, is_guard }
--   active = false,              -- true once stretch markers exist on the take
--   view_u0 = 0.0, view_u1 = 1.0 -- horizontal zoom viewport in [0, 1]
-- }

local drag_state = nil
-- drag_state = { kind = "marker" | "slope" | "pan", idx = i, side = "start"|"end", start_mx, start_my, start_val, dirty_undo }

local P_EXT_KEY = "P_EXT:Umbra_AudioAlign"

local function reset_ui_cfg_defaults()
  ui_cfg.sensitivity   = 62
  ui_cfg.min_gap_ms    = 90
  ui_cfg.grid_idx      = 5
  ui_cfg.ref_guid      = ""
  ui_cfg.strength      = 0
  ui_cfg.max_window_ms = 140
  ui_cfg.swing         = 0
  ui_cfg.global_curve  = 0
  ui_cfg.protect_atk   = false
end

-- Persist per-clip alignment settings & marker roles directly on the REAPER take (saved inside .rpp & Undo!)
local function save_take_meta(take, list)
  if not take or not reaper.ValidatePtr2(0, take, "MediaItem_Take*") then return end
  list = list or {}
  local guards, bslopes = {}, {}
  for i = 1, #list do
    guards[i]  = list[i].is_guard and "1" or "0"
    bslopes[i] = string.format("%.4f", list[i].base_slope or 0.0)
  end
  local payload = string.format(
    "v=1;sens=%d;gap=%d;grid=%d;ref=%s;str=%d;win=%d;swg=%d;crv=%d;atk=%d;n=%d;g=%s;bs=%s",
    ui_cfg.sensitivity, ui_cfg.min_gap_ms, ui_cfg.grid_idx, tostring(ui_cfg.ref_guid or ""), ui_cfg.strength,
    ui_cfg.max_window_ms, ui_cfg.swing, ui_cfg.global_curve, ui_cfg.protect_atk and 1 or 0,
    #list, table.concat(guards, ","), table.concat(bslopes, ",")
  )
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
  if not ok or not raw or raw == "" or not raw:find("v=1;", 1, true) then return nil end
  local kv = {}
  for k, v in raw:gmatch("([%w_]+)=([^;]+)") do kv[k] = v end
  local meta = {
    sensitivity   = clamp(tonumber(kv.sens) or 62,  0, 100),
    min_gap_ms    = clamp(tonumber(kv.gap)  or 90,  40, 400),
    grid_idx      = clamp(tonumber(kv.grid) or 5,   1, #GRIDS),
    ref_guid      = kv.ref or "",
    strength      = clamp(tonumber(kv.str)  or 0,   0, 100),
    max_window_ms = clamp(tonumber(kv.win)  or 140, 30, 350),
    swing         = clamp(tonumber(kv.swg)  or 0,   0, 75),
    global_curve  = clamp(tonumber(kv.crv)  or 0,  -90, 90),
    protect_atk   = (kv.atk == "1"),
    n             = tonumber(kv.n) or 0,
    guards        = {},
    bslopes       = {},
  }
  if kv.g then
    local idx = 1
    for tok in kv.g:gmatch("[^,]+") do
      meta.guards[idx] = (tok == "1")
      idx = idx + 1
    end
  end
  if kv.bs then
    local idx = 1
    for tok in kv.bs:gmatch("[^,]+") do
      meta.bslopes[idx] = tonumber(tok) or 0.0
      idx = idx + 1
    end
  end
  return meta
end

-- Read existing REAPER stretch markers from a take
local function read_take_markers(take)
  local out = {}
  local n = reaper.GetTakeNumStretchMarkers(take)
  for i = 0, n - 1 do
    local rv, pos, srcpos = reaper.GetTakeStretchMarker(take, i)
    if rv >= 0 then
      local slope = reaper.GetTakeStretchMarkerSlope(take, i) or 0.0
      out[#out + 1] = { pos = pos, src_pos = srcpos, slope = slope }
    end
  end
  return out
end

-- Write a sorted list of markers + slopes (+ persistent UI metadata) cleanly onto a take
local function write_take_markers(item, take, list)
  reaper.PreventUIRefresh(1)
  local old_n = reaper.GetTakeNumStretchMarkers(take)
  if old_n > 0 then
    reaper.DeleteTakeStretchMarkers(take, 0, old_n)
  end
  local inserted_indices = {}
  for i = 1, #list do
    local m = list[i]
    local idx = reaper.SetTakeStretchMarker(take, -1, m.pos, m.src_pos)
    inserted_indices[i] = idx
  end
  for i = 1, #list - 1 do
    local idx = inserted_indices[i]
    if idx and idx >= 0 then
      reaper.SetTakeStretchMarkerSlope(take, idx, clamp(list[i].slope or 0.0, -MAX_SLOPE, MAX_SLOPE))
    end
  end
  save_take_meta(take, list)
  reaper.PreventUIRefresh(-1)
  reaper.UpdateItemInProject(item)
  reaper.UpdateArrange()
end

-- Unwarped high-pass transient onset & waveform analyser (runs once when a clip is selected)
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
  local key = string.format("%s|%s|%.5f|%.5f|%.5f", tostring(guid), src_fn, start_offs, item_len, playrate)

  -- Snapshot & temporarily clear any active stretch markers so AudioAccessor reads true unwarped audio
  local saved_sm = read_take_markers(take)
  local nch = src and math.max(1, math.min(2, reaper.GetMediaSourceNumChannels(src))) or 1

  local wmin, wmax = {}, {}
  for b = 1, WAVE_BINS do wmin[b], wmax[b] = 0.0, 0.0 end
  local hp_energy = {}

  reaper.PreventUIRefresh(1)
  if #saved_sm > 0 then
    reaper.DeleteTakeStretchMarkers(take, 0, #saved_sm)
  end

  local acc = reaper.CreateTakeAudioAccessor(take)
  local total_frames = math.max(1, math.floor(item_len * ANALYSIS_SR))
  local chunk_frames = 6000 -- 0.5 s per call
  local buf = reaper.new_array(chunk_frames * nch)
  local frame_cursor = 0
  local prev_x = 0.0
  local hop_hp_acc, hop_cnt = 0.0, 0

  while frame_cursor < total_frames do
    local to_read = math.min(chunk_frames, total_frames - frame_cursor)
    buf.clear()
    reaper.GetAudioAccessorSamples(acc, ANALYSIS_SR, nch, frame_cursor / ANALYSIS_SR, to_read, buf)
    local d = buf.table()
    for i = 0, to_read - 1 do
      local x = d[i * nch + 1] or 0.0
      if nch == 2 then
        x = 0.5 * (x + (d[i * 2 + 2] or 0.0))
      end
      local gframe = frame_cursor + i
      local bin = math.min(WAVE_BINS, math.floor((gframe / total_frames) * WAVE_BINS) + 1)
      if x < wmin[bin] then wmin[bin] = x end
      if x > wmax[bin] then wmax[bin] = x end

      -- 1st-difference high-pass emphasizes guitar pick/string attacks over sustained low chord ring
      local dx = x - prev_x
      prev_x = x
      hop_hp_acc = hop_hp_acc + dx * dx
      hop_cnt    = hop_cnt + 1
      if hop_cnt == HOP_SAMPLES then
        hp_energy[#hp_energy + 1] = hop_hp_acc / HOP_SAMPLES
        hop_hp_acc, hop_cnt = 0.0, 0
      end
    end
    frame_cursor = frame_cursor + to_read
  end
  reaper.DestroyAudioAccessor(acc)

  -- Restore existing stretch markers untouched
  if #saved_sm > 0 then
    local ins = {}
    for i = 1, #saved_sm do
      ins[i] = reaper.SetTakeStretchMarker(take, -1, saved_sm[i].pos, saved_sm[i].src_pos)
    end
    for i = 1, #saved_sm - 1 do
      if ins[i] and ins[i] >= 0 then
        reaper.SetTakeStretchMarkerSlope(take, ins[i], saved_sm[i].slope)
      end
    end
  end
  reaper.PreventUIRefresh(-1)

  -- Onset novelty: rise of the log-compressed high-pass energy over 10 ms.
  -- log(1 + 100 * e / e_ref), with e_ref = the clip's 95th-percentile hop energy, keeps quiet ringing
  -- tails near zero and bounds the jump when sound starts from digital silence (a plain log ratio
  -- explodes there and drowns every real strum).
  local nh = #hp_energy
  local sorted_e = {}
  for h = 1, nh do sorted_e[h] = hp_energy[h] end
  table.sort(sorted_e)
  local e_ref = math.max(1e-12, sorted_e[math.max(1, math.floor(nh * 0.95))] or 1e-12)
  local logc = {}
  for h = 1, nh do
    logc[h] = math.log(1.0 + 100.0 * hp_energy[h] / e_ref)
  end
  local smooth = {}
  for h = 1, nh do -- 15 ms moving average
    local lo, hi = math.max(1, h - 1), math.min(nh, h + 1)
    local s = 0.0
    for k = lo, hi do s = s + logc[k] end
    smooth[h] = s / (hi - lo + 1)
  end
  local novelty = {}
  for h = 1, nh do
    novelty[h] = (h > 2) and math.max(0.0, smooth[h] - smooth[h - 2]) or 0.0
  end

  -- Local adaptive mean subtraction (+/- 30 hops = +/- 150 ms)
  local clean_nov = {}
  local win = 30
  for h = 1, nh do
    local lo = math.max(1, h - win)
    local hi = math.min(nh, h + win)
    local s = 0.0
    for k = lo, hi do s = s + novelty[k] end
    clean_nov[h] = math.max(0.0, novelty[h] - (s / (hi - lo + 1)) * 1.15)
  end

  -- Local maxima, scored against a robust reference (97th percentile of all peaks, not the single largest)
  local peak_h, peak_v = {}, {}
  for h = 2, nh - 1 do
    local v = clean_nov[h]
    if v > 0 and v >= clean_nov[h - 1] and v > clean_nov[h + 1] then
      peak_h[#peak_h + 1] = h
      peak_v[#peak_v + 1] = v
    end
  end
  local sorted_p = {}
  for i = 1, #peak_v do sorted_p[i] = peak_v[i] end
  table.sort(sorted_p)
  local ref_peak = math.max(1e-6, sorted_p[math.max(1, math.floor(#sorted_p * 0.97))] or 1e-6)

  -- Candidates with onset-foot backtracking (lands right at the start of the pick attack)
  local candidates = {}
  for i = 1, #peak_h do
    local h, v = peak_h[i], peak_v[i]
    local norm_v = math.min(1.0, v / ref_peak) ^ 0.65 -- perceptual compression so 0..100% feels even
    if norm_v >= 0.04 then
      -- Backtrack up to 3 hops (15 ms) to the foot of the transient rise (22% of peak)
      local foot = h
      for back = 1, 3 do
        if h - back >= 1 and clean_nov[h - back] > v * 0.22 then
          foot = h - back
        else
          break
        end
      end
      local rel_t = clamp((foot - 1) * HOP_SEC, 0.0, item_len)
      if rel_t > 0.018 and rel_t < item_len - 0.025 then
        candidates[#candidates + 1] = { rel_t = rel_t, score = norm_v }
      end
    end
  end

  local c = {
    item       = item,
    take       = take,
    key        = key,
    name       = tk_name,
    item_pos   = item_pos,
    item_len   = item_len,
    start_offs = start_offs,
    playrate   = playrate,
    span       = span,
    wmin       = wmin,
    wmax       = wmax,
    candidates = candidates,
    markers    = {},
    active     = (#saved_sm > 0),
    view_u0    = 0.0,
    view_u1    = 1.0,
  }

  -- Restore per-clip UI settings (Tighten %, Beat Grid, Speed Tilt, Sensitivity, Options) if saved on this take
  local meta = load_take_meta(take)
  if meta then
    ui_cfg.sensitivity   = meta.sensitivity
    ui_cfg.min_gap_ms    = meta.min_gap_ms
    ui_cfg.grid_idx      = meta.grid_idx
    ui_cfg.ref_guid      = meta.ref_guid or ""
    ui_cfg.strength      = (#saved_sm > 0) and meta.strength or 0
    ui_cfg.max_window_ms = meta.max_window_ms
    ui_cfg.swing         = meta.swing
    ui_cfg.global_curve  = (#saved_sm > 0) and meta.global_curve or 0
    ui_cfg.protect_atk   = meta.protect_atk
  else
    reset_ui_cfg_defaults()
  end

  if #saved_sm > 0 then
    local same_n = meta and (meta.n == #saved_sm)
    local tilt   = -(ui_cfg.global_curve / 100.0) * MAX_SLOPE
    for i = 1, #saved_sm do
      local sm = saved_sm[i]
      local orig_p  = clamp(sm.src_pos - start_offs, 0.0, span)
      local is_edge = (i == 1 and sm.pos <= 0.002 * playrate) or (i == #saved_sm and sm.pos >= span - 0.002 * playrate)
      local slp     = clamp(sm.slope, -MAX_SLOPE, MAX_SLOPE)
      local bslp    = same_n and (meta.bslopes[i] or clamp(slp - tilt, -MAX_SLOPE, MAX_SLOPE)) or clamp(slp - tilt, -MAX_SLOPE, MAX_SLOPE)
      c.markers[#c.markers + 1] = {
        pos        = clamp(sm.pos, 0.0, span),
        orig_pos   = orig_p,
        src_pos    = sm.src_pos,
        slope      = slp,
        base_slope = clamp(bslp, -MAX_SLOPE, MAX_SLOPE),
        is_edge    = is_edge,
        is_guard   = (same_n and meta.guards[i] == true) or false,
      }
    end
  end

  c.history  = {}
  c.hist_idx = 0
  return c
end

-- ---------------------------------------------------------------------------------------------
-- Deterministic Undo / Redo Stack (syncs both REAPER Stretch Markers AND UI sliders!)
-- ---------------------------------------------------------------------------------------------
local function clone_markers(list)
  local out = {}
  for i = 1, #list do
    local m = list[i]
    out[i] = {
      pos        = m.pos,
      orig_pos   = m.orig_pos,
      src_pos    = m.src_pos,
      slope      = m.slope,
      base_slope = m.base_slope,
      is_edge    = m.is_edge,
      is_guard   = m.is_guard,
    }
  end
  return out
end

local function capture_snapshot(c, label)
  return {
    label       = label or "Edit",
    active      = c.active,
    markers     = clone_markers(c.markers),
    pitchmode   = math.floor(reaper.GetMediaItemTakeInfo_Value(c.take, "I_PITCHMODE")),
    cfg = {
      sensitivity   = ui_cfg.sensitivity,
      min_gap_ms    = ui_cfg.min_gap_ms,
      grid_idx      = ui_cfg.grid_idx,
      ref_guid      = ui_cfg.ref_guid,
      strength      = ui_cfg.strength,
      max_window_ms = ui_cfg.max_window_ms,
      swing         = ui_cfg.swing,
      global_curve  = ui_cfg.global_curve,
      protect_atk   = ui_cfg.protect_atk,
    },
  }
end

local function ensure_initial_history(c)
  if c and #c.history == 0 then
    c.history[1] = capture_snapshot(c, "Initial State")
    c.hist_idx   = 1
  end
end

local function commit_undo(c, label)
  if not c then return end
  ensure_initial_history(c)
  while #c.history > c.hist_idx do
    table.remove(c.history)
  end
  c.history[#c.history + 1] = capture_snapshot(c, label)
  if #c.history > 64 then
    table.remove(c.history, 1)
  end
  c.hist_idx = #c.history
  reaper.Undo_OnStateChange_Item(0, "Umbra Audio Align: " .. tostring(label), c.item)
end

local function apply_snapshot(c, snap, undo_tag)
  if not c or not snap then return end
  c.active  = snap.active
  c.markers = clone_markers(snap.markers)
  for k, v in pairs(snap.cfg) do
    ui_cfg[k] = v
  end
  reaper.SetMediaItemTakeInfo_Value(c.take, "I_PITCHMODE", snap.pitchmode)
  if c.active and #c.markers > 0 then
    write_take_markers(c.item, c.take, c.markers)
  else
    reaper.PreventUIRefresh(1)
    local n = reaper.GetTakeNumStretchMarkers(c.take)
    if n > 0 then reaper.DeleteTakeStretchMarkers(c.take, 0, n) end
    clear_take_meta(c.take)
    reaper.PreventUIRefresh(-1)
    reaper.UpdateItemInProject(c.item)
    reaper.UpdateArrange()
  end
  reaper.Undo_OnStateChange_Item(0, "Umbra Audio Align: " .. undo_tag, c.item)
end

local function can_undo(c)
  return c ~= nil and c.hist_idx and c.hist_idx > 1
end

local function can_redo(c)
  return c ~= nil and c.hist_idx and c.history and c.hist_idx < #c.history
end

local function perform_undo(c)
  if not can_undo(c) then return end
  local undone_lbl = c.history[c.hist_idx].label
  c.hist_idx = c.hist_idx - 1
  apply_snapshot(c, c.history[c.hist_idx], "Undo " .. tostring(undone_lbl))
end

local function perform_redo(c)
  if not can_redo(c) then return end
  c.hist_idx = c.hist_idx + 1
  local snap = c.history[c.hist_idx]
  apply_snapshot(c, snap, "Redo " .. tostring(snap.label))
end

-- Filter candidate onsets using current Sensitivity (0..100%) and Min Gap (ms)
local function pick_detected_onsets(c)
  if not c then return {} end
  -- sensitivity 100% -> threshold 0.05; sensitivity 0% -> threshold 0.96
  local thresh = 0.96 - (ui_cfg.sensitivity / 100.0) * 0.91
  local min_gap = (ui_cfg.min_gap_ms / 1000.0)
  local picked = {}
  for i = 1, #c.candidates do
    local cand = c.candidates[i]
    if cand.score >= thresh then
      local prev = picked[#picked]
      if not prev or (cand.rel_t - prev.rel_t) >= min_gap then
        picked[#picked + 1] = cand
      elseif cand.score > prev.score then
        -- Keep the stronger peak within the same guitar strum window
        picked[#picked] = cand
      end
    end
  end
  return picked
end

local guide_ref    = nil -- active reference guide: { key, name, times = { proj_t1, proj_t2, ... } }
local pinned_guide = nil -- explicitly pinned guide clip (persists across single-clip selection changes)

-- Musical tempo-grid OR Reference Guide Clip snapping
local function nearest_musical_grid_time(proj_t)
  local g = GRIDS[ui_cfg.grid_idx] or GRIDS[5]
  if g.is_guide and guide_ref and #guide_ref.times > 0 then
    local ts = guide_ref.times
    local lo, hi = 1, #ts
    while lo < hi do
      local mid = (lo + hi) // 2
      if ts[mid] < proj_t then lo = mid + 1 else hi = mid end
    end
    local best_t = ts[lo]
    if lo > 1 and math.abs(ts[lo - 1] - proj_t) < math.abs(best_t - proj_t) then
      best_t = ts[lo - 1]
    end
    return best_t
  end
  if not g.qn then
    return reaper.SnapToGrid(0, proj_t)
  end
  local div_qn = g.qn
  local _, measures = reaper.TimeMap2_timeToBeats(0, proj_t)
  local _, qn_meas_start = reaper.TimeMap_GetMeasureInfo(0, measures)
  local qn = reaper.TimeMap2_timeToQN(0, proj_t)
  local local_qn = qn - qn_meas_start

  local sw = (ui_cfg.swing / 100.0) * 0.34 -- 0..75% maps smoothly up to classic 2:1 triplet swing
  local base_idx = math.floor(local_qn / div_qn + 0.5)
  local best_t = proj_t
  local best_d = 1e9
  for step = base_idx - 1, base_idx + 1 do
    local sqn = step * div_qn
    if (step % 2) ~= 0 and sw > 0 then
      sqn = sqn + sw * div_qn
    end
    local cand_t = reaper.TimeMap2_QNToTime(0, qn_meas_start + sqn)
    local d = math.abs(cand_t - proj_t)
    if d < best_d then
      best_d = d
      best_t = cand_t
    end
  end
  return best_t
end

-- Recompute marker timeline positions & slopes from Align Strength, Grid, Window, and Global Speed Tilt
local function apply_alignment_to_markers(c, write_to_reaper)
  if not c or #c.markers == 0 then return end
  local strength  = ui_cfg.strength / 100.0
  local max_win   = ui_cfg.max_window_ms / 1000.0
  local tilt      = -(ui_cfg.global_curve / 100.0) * MAX_SLOPE -- +global_curve = Faster Start = negative REAPER slope!
  local min_dp    = MIN_SEG_SEC * c.playrate
  local atk_dp    = 0.035 * c.playrate

  -- 1. Compute desired timeline position for all primary (non-guard) markers
  for i = 1, #c.markers do
    local m = c.markers[i]
    if m.is_edge then
      m.pos = m.orig_pos
    elseif not m.is_guard then
      local orig_proj_t = c.item_pos + (m.orig_pos / c.playrate)
      local grid_t = nearest_musical_grid_time(orig_proj_t)
      local diff = grid_t - orig_proj_t
      local target_proj_t = orig_proj_t
      if math.abs(diff) <= max_win then
        target_proj_t = orig_proj_t + strength * diff
      end
      local new_p = (target_proj_t - c.item_pos) * c.playrate
      m.pos = clamp(new_p, min_dp, c.span - min_dp)
    end
  end

  -- 2. Position guard markers 35 ms after their parent strum (locked at 1.00x pick-attack speed)
  for i = 2, #c.markers - 1 do
    local m = c.markers[i]
    if m.is_guard then
      local prev = c.markers[i - 1]
      local doff = m.orig_pos - prev.orig_pos
      m.pos = prev.pos + doff -- exact 1.00x speed across the pick attack!
    end
  end

  -- 3. Enforce strict monotonic ordering so no two markers ever cross
  for i = 2, #c.markers - 1 do
    local lo = c.markers[i - 1].pos + min_dp
    local hi = c.span - (#c.markers - i) * min_dp
    c.markers[i].pos = clamp(c.markers[i].pos, lo, math.max(lo, hi))
  end

  -- 4. Apply global speed tilt + per-segment manual slope offset
  for i = 1, #c.markers - 1 do
    local m = c.markers[i]
    local nxt = c.markers[i + 1]
    if nxt.is_guard then
      -- Pick-attack guard zone stays flat 1.00x
      m.slope = 0.0
    else
      m.slope = clamp((m.base_slope or 0.0) + tilt, -MAX_SLOPE, MAX_SLOPE)
    end
  end

  if write_to_reaper then
    c.active = true
    write_take_markers(c.item, c.take, c.markers)
  end
end

-- Build fresh marker table from detected strum onsets and immediately apply to REAPER take
local function rebuild_markers_from_detection(c, write_to_reaper)
  if not c then return end
  local onsets = pick_detected_onsets(c)
  local list = {}

  -- Start boundary anchor
  list[#list + 1] = {
    pos = 0.0, orig_pos = 0.0, src_pos = c.start_offs,
    slope = 0.0, base_slope = 0.0, is_edge = true, is_guard = false,
  }

  local atk_sec = 0.035
  for i = 1, #onsets do
    local rel_t = onsets[i].rel_t
    local orig_p = rel_t * c.playrate
    list[#list + 1] = {
      pos = orig_p, orig_pos = orig_p, src_pos = c.start_offs + orig_p,
      slope = 0.0, base_slope = 0.0, is_edge = false, is_guard = false,
    }
    -- Optional 35 ms pick-attack guard anchor before next onset
    if ui_cfg.protect_atk then
      local next_t = (i < #onsets) and onsets[i + 1].rel_t or c.item_len
      if (next_t - rel_t) > (atk_sec + 0.045) then
        local gp = (rel_t + atk_sec) * c.playrate
        list[#list + 1] = {
          pos = gp, orig_pos = gp, src_pos = c.start_offs + gp,
          slope = 0.0, base_slope = 0.0, is_edge = false, is_guard = true,
        }
      end
    end
  end

  -- End boundary anchor
  list[#list + 1] = {
    pos = c.span, orig_pos = c.span, src_pos = c.start_offs + c.span,
    slope = 0.0, base_slope = 0.0, is_edge = true, is_guard = false,
  }

  c.markers = list
  apply_alignment_to_markers(c, write_to_reaper)
end

-- Reset clip completely back to original unstretched recording
local function reset_clip(c)
  if not c then return end
  ensure_initial_history(c)
  reaper.PreventUIRefresh(1)
  local n = reaper.GetTakeNumStretchMarkers(c.take)
  if n > 0 then
    reaper.DeleteTakeStretchMarkers(c.take, 0, n)
  end
  clear_take_meta(c.take)
  reaper.PreventUIRefresh(-1)
  reaper.UpdateItemInProject(c.item)
  reaper.UpdateArrange()
  c.markers = {}
  c.active = false
  ui_cfg.strength = 0
  ui_cfg.global_curve = 0
  commit_undo(c, "Reset Clip")
end

-- ---------------------------------------------------------------------------------------------
-- Reference Track Scanner & Waveform / Transient Reader (for "Align To -> Track ▾")
-- ---------------------------------------------------------------------------------------------
-- Lists every other track in the project that has audio overlapping the edited clip's time range
local function list_reference_tracks(c)
  if not c or not reaper.ValidatePtr2(0, c.item, "MediaItem*") then return {} end
  local own_tr = reaper.GetMediaItem_Track(c.item)
  local t0, t1 = c.item_pos, c.item_pos + c.item_len
  local out = {}
  local n_tr = reaper.CountTracks(0)
  for i = 0, n_tr - 1 do
    local tr = reaper.GetTrack(0, i)
    if tr ~= own_tr then
      local has_audio = false
      for j = 0, reaper.CountTrackMediaItems(tr) - 1 do
        local it = reaper.GetTrackMediaItem(tr, j)
        local ip = reaper.GetMediaItemInfo_Value(it, "D_POSITION")
        local il = reaper.GetMediaItemInfo_Value(it, "D_LENGTH")
        if ip < t1 - 0.005 and (ip + il) > t0 + 0.005 then
          local tk = reaper.GetActiveTake(it)
          if tk and not reaper.TakeIsMIDI(tk) then
            has_audio = true
            break
          end
        end
      end
      if has_audio then
        local _, nm = reaper.GetSetMediaTrackInfo_String(tr, "P_NAME", "", false)
        nm = (nm and nm ~= "") and nm or ("Track " .. (i + 1))
        local short = (#nm > 8) and (nm:sub(1, 7) .. "..") or nm
        local r, g, b = UI.track_rgb(tr, 230, 184, 101)
        out[#out + 1] = {
          track       = tr,
          guid        = reaper.GetTrackGUID(tr),
          idx         = i + 1,
          name        = nm,
          label       = string.format("%d · %s", i + 1, nm),
          short_label = string.format("T%d · %s", i + 1, short),
          r = r, g = g, b = b,
        }
      end
    end
  end
  return out
end

-- Reads a Reference Track's pre-FX audio across [c.item_pos, c.item_pos + c.item_len] so its mini-waveform
-- and detected transients line up 1:1 above the edited clip (even across multiple chopped clips on that track!)
local function analyze_reference_track(c, ref_info)
  local tr = ref_info.track
  local wmin, wmax = {}, {}
  for b = 1, WAVE_BINS do wmin[b], wmax[b] = 0.0, 0.0 end
  local hp_energy = {}

  local acc = reaper.CreateTrackAudioAccessor(tr)
  local total_frames = math.max(1, math.floor(c.item_len * ANALYSIS_SR))
  local chunk_frames = 6000
  local nch = 2
  local buf = reaper.new_array(chunk_frames * nch)
  local cursor = 0
  local prev_x = 0.0
  local hop_hp_acc, hop_cnt = 0.0, 0

  while cursor < total_frames do
    local to_read = math.min(chunk_frames, total_frames - cursor)
    buf.clear()
    reaper.GetAudioAccessorSamples(acc, ANALYSIS_SR, nch, c.item_pos + (cursor / ANALYSIS_SR), to_read, buf)
    local d = buf.table()
    for i = 0, to_read - 1 do
      local x = 0.5 * ((d[i * 2 + 1] or 0.0) + (d[i * 2 + 2] or 0.0))
      local gf  = cursor + i
      local bin = math.min(WAVE_BINS, math.floor((gf / total_frames) * WAVE_BINS) + 1)
      if x < wmin[bin] then wmin[bin] = x end
      if x > wmax[bin] then wmax[bin] = x end

      local dx = x - prev_x
      prev_x = x
      hop_hp_acc = hop_hp_acc + dx * dx
      hop_cnt    = hop_cnt + 1
      if hop_cnt == HOP_SAMPLES then
        hp_energy[#hp_energy + 1] = hop_hp_acc / HOP_SAMPLES
        hop_hp_acc, hop_cnt = 0.0, 0
      end
    end
    cursor = cursor + to_read
  end
  reaper.DestroyAudioAccessor(acc)

  -- Same log-compressed high-pass transient detector used on the edited clip
  local nh = #hp_energy
  local candidates = {}
  if nh > 4 then
    local sorted_e = {}
    for h = 1, nh do sorted_e[h] = hp_energy[h] end
    table.sort(sorted_e)
    local e_ref = math.max(1e-12, sorted_e[math.max(1, math.floor(nh * 0.95))] or 1e-12)
    local logc, smooth, novelty, clean_nov = {}, {}, {}, {}
    for h = 1, nh do logc[h] = math.log(1.0 + 100.0 * hp_energy[h] / e_ref) end
    for h = 1, nh do
      local lo, hi = math.max(1, h - 1), math.min(nh, h + 1)
      local s = 0.0
      for k = lo, hi do s = s + logc[k] end
      smooth[h] = s / (hi - lo + 1)
    end
    for h = 1, nh do novelty[h] = (h > 2) and math.max(0.0, smooth[h] - smooth[h - 2]) or 0.0 end
    local win = 30
    for h = 1, nh do
      local lo, hi = math.max(1, h - win), math.min(nh, h + win)
      local s = 0.0
      for k = lo, hi do s = s + novelty[k] end
      clean_nov[h] = math.max(0.0, novelty[h] - (s / (hi - lo + 1)) * 1.15)
    end
    local peak_h, peak_v = {}, {}
    for h = 2, nh - 1 do
      local v = clean_nov[h]
      if v > 0 and v >= clean_nov[h - 1] and v > clean_nov[h + 1] then
        peak_h[#peak_h + 1] = h; peak_v[#peak_v + 1] = v
      end
    end
    local sorted_p = {}
    for i = 1, #peak_v do sorted_p[i] = peak_v[i] end
    table.sort(sorted_p)
    local ref_peak = math.max(1e-6, sorted_p[math.max(1, math.floor(#sorted_p * 0.97))] or 1e-6)
    for i = 1, #peak_h do
      local h, v = peak_h[i], peak_v[i]
      local norm_v = math.min(1.0, v / ref_peak) ^ 0.65
      if norm_v >= 0.04 then
        local foot = h
        for back = 1, 3 do
          if h - back >= 1 and clean_nov[h - back] > v * 0.22 then foot = h - back else break end
        end
        local rel_t = clamp((foot - 1) * HOP_SEC, 0.0, c.item_len)
        candidates[#candidates + 1] = { rel_t = rel_t, score = norm_v }
      end
    end
  end

  local g = {
    guid        = ref_info.guid,
    cache_key   = string.format("%s|%.4f|%.4f", ref_info.guid, c.item_pos, c.item_len),
    label       = ref_info.label,
    short_label = ref_info.short_label,
    r = ref_info.r, g = ref_info.g, b = ref_info.b,
    wmin = wmin, wmax = wmax,
    candidates = candidates,
    times = {},
  }
  local onsets = pick_detected_onsets(g)
  for i = 1, #onsets do g.times[i] = c.item_pos + onsets[i].rel_t end
  return g
end

local function sync_reference_track(c)
  if not c or ui_cfg.grid_idx ~= GUIDE_GRID_IDX or not ui_cfg.ref_guid or ui_cfg.ref_guid == "" then
    guide_ref = nil
    return
  end
  local refs = list_reference_tracks(c)
  local found = nil
  for _, ri in ipairs(refs) do
    if ri.guid == ui_cfg.ref_guid then found = ri; break end
  end
  if not found then
    guide_ref = nil
    ui_cfg.grid_idx = 5
    ui_cfg.ref_guid = ""
    return
  end
  local want_key = string.format("%s|%.4f|%.4f", found.guid, c.item_pos, c.item_len)
  if not guide_ref or guide_ref.cache_key ~= want_key then
    guide_ref = analyze_reference_track(c, found)
  else
    guide_ref.label       = found.label
    guide_ref.short_label = found.short_label
    guide_ref.r, guide_ref.g, guide_ref.b = found.r, found.g, found.b
    local onsets = pick_detected_onsets(guide_ref)
    local ts = {}
    for i = 1, #onsets do ts[i] = c.item_pos + onsets[i].rel_t end
    guide_ref.times = ts
  end
end

-- Always edits the ONE selected audio clip (never switches clips confusingly on multi-select!)
local function sync_selected_clip()
  local item = reaper.GetSelectedMediaItem(0, 0)
  if not item or not reaper.ValidatePtr2(0, item, "MediaItem*") then
    clip = nil
    guide_ref = nil
    return
  end
  local take = reaper.GetActiveTake(item)
  if not take or not reaper.ValidatePtr2(0, take, "MediaItem_Take*") or reaper.TakeIsMIDI(take) then
    clip = nil
    guide_ref = nil
    return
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
    sync_reference_track(clip)
    ensure_initial_history(clip)
  else
    ensure_initial_history(clip)
    clip.item_pos = item_pos
    sync_reference_track(clip)
    -- If the user dragged markers directly on REAPER's Playlist clip while not dragging inside our canvas,
    -- pull their live marker positions & slopes so both views stay 100% in sync!
    if not drag_state then
      local n_now = reaper.GetTakeNumStretchMarkers(take)
      if n_now > 0 and n_now == #clip.markers then
        for i = 1, n_now do
          local rv, pos, srcpos = reaper.GetTakeStretchMarker(take, i - 1)
          if rv >= 0 then
            clip.markers[i].pos     = pos
            clip.markers[i].src_pos = srcpos
            clip.markers[i].slope   = reaper.GetTakeStretchMarkerSlope(take, i - 1) or 0.0
          end
        end
      elseif n_now ~= #clip.markers and (n_now > 0 or clip.active) then
        clip = analyze_clip(item, take)
      end
    end
  end
end

-- ---------------------------------------------------------------------------------------------
-- Interactive Warped Waveform & Non-Linear Speed Curve Canvas
-- ---------------------------------------------------------------------------------------------
-- Map playback speed r (e.g. 0.25x .. 2.5x) symmetrically around 1.00x on a log2 vertical axis
local function speed_to_y(r, cy, half_h)
  local lr = math.log(clamp(r, 0.25, 4.0), 2) -- -2 .. +2 octaves of speed
  return clamp(cy - (lr / 1.35) * half_h, cy - half_h + 4, cy + half_h - 4)
end

local function y_to_speed(y, cy, half_h)
  local lr = ((cy - y) / half_h) * 1.35
  return 2.0 ^ clamp(lr, -2.0, 2.0)
end

-- Given warped take-rate position p in [0, span], evaluate unstretched source position o in [0, span]
local function warped_to_orig_pos(c, p)
  local ms = c.markers
  if not c.active or #ms < 2 then return p end
  -- Binary search segment containing p
  local lo, hi = 1, #ms - 1
  while lo < hi do
    local mid = (lo + hi + 1) // 2
    if ms[mid].pos <= p then lo = mid else hi = mid - 1 end
  end
  local m0, m1 = ms[lo], ms[lo + 1]
  local dp = m1.pos - m0.pos
  if dp <= 1e-7 then return m0.orig_pos end
  local u = clamp((p - m0.pos) / dp, 0.0, 1.0)
  local s = m0.slope or 0.0
  local do_ = m1.orig_pos - m0.orig_pos
  -- Exact integral of REAPER's linear speed ramp r(u) = avg * ((1 - s) + 2*s*u):
  local w = (1.0 - s) * u + s * u * u
  return m0.orig_pos + do_ * w
end

local function draw_canvas(c, avail_w, avail_h)
  local cw = math.max(360, avail_w)
  local ch = math.max(240, avail_h)
  local x1, y1 = ImGui.GetCursorScreenPos(ctx)
  local x2, y2 = x1 + cw, y1 + ch

  local has_ref   = (ui_cfg.grid_idx == GUIDE_GRID_IDX) and (guide_ref ~= nil)
  local zoomed    = (c.view_u1 - c.view_u0) < 0.995
  local ruler_h   = 24
  local ref_h     = has_ref and 56 or 0
  local sbar_h    = zoomed and 12 or 0
  local inner_h   = ch - ruler_h - ref_h - sbar_h
  local speed_h   = clamp(math.floor(inner_h * 0.34), 80, 145)
  local ref_y1    = y1 + ruler_h
  local ref_y2    = ref_y1 + ref_h
  local wave_y1   = ref_y2
  local wave_y2   = y2 - sbar_h - speed_h
  local wave_cy   = 0.5 * (wave_y1 + wave_y2)
  local wave_hh   = (wave_y2 - wave_y1) * 0.43
  local speed_y1  = wave_y2
  local speed_y2  = y2 - sbar_h
  local speed_cy  = speed_y1 + 10 + (speed_y2 - speed_y1 - 10) * 0.5
  local speed_hh  = (speed_y2 - speed_y1 - 14) * 0.44

  ImGui.InvisibleButton(ctx, "##umbra_align_canvas", cw, ch)
  local hovered = ImGui.IsItemHovered(ctx)
  local mx, my  = ImGui.GetMousePos(ctx)
  local mods    = ImGui.GetKeyMods(ctx)
  local ctrl_dn = (mods & (UI.IS_MAC and ImGui.Mod_Super or ImGui.Mod_Ctrl)) ~= 0
  local shft_dn = (mods & ImGui.Mod_Shift) ~= 0
  local alt_dn  = (mods & ImGui.Mod_Alt) ~= 0

  -- Smooth mousewheel zoom (centered on cursor) & Shift+Scroll / touchpad horizontal pan
  if hovered then
    local wv, wh = ImGui.GetMouseWheel(ctx)
    wh = wh or 0.0
    local span_u = c.view_u1 - c.view_u0
    if (ctrl_dn or not shft_dn) and math.abs(wv) > 0.001 then
      local anchor   = clamp((mx - x1) / cw, 0.0, 1.0)
      local u_mouse  = c.view_u0 + anchor * span_u
      local factor   = (wv > 0) and 0.82 or (1.0 / 0.82)
      local new_span = clamp(span_u * factor, 0.025, 1.0)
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
  local function pos_to_x(p)
    return x1 + (((p / c.span) - u0) / du) * cw
  end
  local function x_to_pos(px)
    return clamp((u0 + ((px - x1) / cw) * du) * c.span, 0.0, c.span)
  end

  -- Helper: materialize previewed strum markers on first direct canvas interaction (1-step editing!)
  local function ensure_live_markers()
    if not c.active or #c.markers < 2 then
      rebuild_markers_from_detection(c, true)
    end
  end

  local dl = ImGui.GetWindowDrawList(ctx)
  local acc_r, acc_g, acc_b = UI.accent_rgb()

  -- Outer container & distinct coal lane surfaces (Ruler #212226, optional Reference Strip, Waveform #16171A, Speed #1B1C20)
  ImGui.DrawList_AddRectFilled(dl, x1, y1, x2, y2, 0x16171AFF, 8.0)
  ImGui.DrawList_AddRectFilled(dl, x1, y1, x2, ref_y1, 0x212226FF, 8.0)
  if has_ref then
    ImGui.DrawList_AddRectFilled(dl, x1, ref_y1, x2, ref_y2, UI.rgba_u32(guide_ref.r, guide_ref.g, guide_ref.b, 22), 0.0)
    ImGui.DrawList_AddLine(dl, x1, ref_y1, x2, ref_y1, 0x313339FF, 1.0)
  end
  ImGui.DrawList_AddRectFilled(dl, x1, speed_y1, x2, speed_y2, 0x1B1C20FF, 0.0)
  ImGui.DrawList_AddLine(dl, x1, wave_y1, x2, wave_y1, 0x343740FF, 1.0)
  ImGui.DrawList_AddLine(dl, x1, speed_y1, x2, speed_y1, 0x2F3138FF, 1.0)
  ImGui.DrawList_PushClipRect(dl, x1 + 1, y1 + 1, x2 - 1, y2 - 1, true)

  -- 1. Musical Tempo Grid Lines & Bar.Beat Timeline Ruler
  local g = GRIDS[ui_cfg.grid_idx] or GRIDS[5]
  local div_qn = g.qn
  if not div_qn then
    local _, pdiv = reaper.GetSetProjectGrid(0, false)
    div_qn = (pdiv and pdiv > 0) and (pdiv * 4.0) or 0.25
  end
  local t_vis0 = c.item_pos + u0 * c.item_len
  local t_vis1 = c.item_pos + u1 * c.item_len
  local qn0    = reaper.TimeMap2_timeToQN(0, t_vis0)
  local qn1    = reaper.TimeMap2_timeToQN(0, t_vis1)
  local n_steps = (qn1 - qn0) / div_qn
  local step_stride = (n_steps > 130) and math.ceil(n_steps / 75) or 1
  local eff_qn  = div_qn * step_stride
  local first_q = math.floor(qn0 / eff_qn) * eff_qn

  ImGui.PushFont(ctx, font_mono)
  local last_lbl_x = -200
  local q = first_q
  while q <= qn1 + eff_qn do
    local gt = reaper.TimeMap2_QNToTime(0, q)
    if gt >= t_vis0 - 0.001 and gt <= t_vis1 + 0.001 then
      local gx = x1 + (((gt - c.item_pos) / c.item_len - u0) / du) * cw
      local beats, meas = reaper.TimeMap2_timeToBeats(0, gt + 1e-5)
      local is_bar  = math.abs(beats) < 0.01
      local is_beat = math.abs(beats - math.floor(beats + 0.5)) < 0.01
      local col = is_bar and 0x4D515BCC or (is_beat and 0x33363DAA or 0x25272C88)
      ImGui.DrawList_AddLine(dl, gx, ref_y1, gx, speed_y2, col, is_bar and 1.2 or 1.0)
      if (is_bar or (is_beat and cw / math.max(1, qn1 - qn0) > 52)) and (gx - last_lbl_x >= 48) then
        local lbl = string.format("%d.%d", (meas or 0) + 1, math.floor(beats + 0.5) + 1)
        ImGui.DrawList_AddText(dl, gx + 4, y1 + 5, is_bar and 0xE2E5ECFF or 0x8A8E98FF, lbl)
        last_lbl_x = gx
      end
    end
    q = q + eff_qn
  end
  ImGui.PopFont(ctx)

  -- 1b. Stacked Reference Track Mini-Waveform Strip (shown right above your clip when matching another track!)
  if has_ref then
    local ref_cy = 0.5 * (ref_y1 + ref_y2) + 3
    local ref_hh = (ref_y2 - ref_y1) * 0.36
    local rw_col = UI.rgba_u32(guide_ref.r, guide_ref.g, guide_ref.b, 210)
    for px = 0, math.floor(cw) - 1, 2 do
      local ua = clamp(u0 + (px / cw) * du, 0.0, 1.0)
      local ub = clamp(u0 + ((px + 2) / cw) * du, 0.0, 1.0)
      local b0 = clamp(math.floor(ua * WAVE_BINS) + 1, 1, WAVE_BINS)
      local b1 = clamp(math.floor(ub * WAVE_BINS) + 1, 1, WAVE_BINS)
      local lo_v, hi_v = 0.0, 0.0
      for b = b0, b1 do
        if guide_ref.wmin[b] < lo_v then lo_v = guide_ref.wmin[b] end
        if guide_ref.wmax[b] > hi_v then hi_v = guide_ref.wmax[b] end
      end
      if hi_v - lo_v > 0.003 then
        ImGui.DrawList_AddLine(dl, x1 + px + 0.5, ref_cy - hi_v * ref_hh, x1 + px + 0.5, ref_cy - lo_v * ref_hh, rw_col, 2)
      end
    end

    -- Reference transient ticks extending gently down into your waveform so alignment is visually unmistakable
    local tick_top = UI.rgba_u32(guide_ref.r, guide_ref.g, guide_ref.b, 235)
    local tick_sub = UI.rgba_u32(guide_ref.r, guide_ref.g, guide_ref.b, 76)
    for _, gt in ipairs(guide_ref.times) do
      if gt >= t_vis0 and gt <= t_vis1 then
        local gx = x1 + (((gt - c.item_pos) / c.item_len - u0) / du) * cw
        ImGui.DrawList_AddLine(dl, gx, ref_y1 + 2, gx, ref_y2, tick_top, 1.4)
        ImGui.DrawList_AddLine(dl, gx, wave_y1, gx, wave_y2, tick_sub, 1.0)
        ImGui.DrawList_AddTriangleFilled(dl, gx - 3.5, ref_y2, gx + 3.5, ref_y2, gx, ref_y2 - 5.5, tick_top)
      end
    end

    -- Crisp Reference Strip Badge (with 1-click '×' dismiss to return to Beat Grid)
    ImGui.PushFont(ctx, font_mono)
    local badge_txt = "REFERENCE  ·  " .. guide_ref.label .. "   ×"
    local btw, bth  = ImGui.CalcTextSize(ctx, badge_txt)
    local bx1, by1  = x1 + 6, ref_y1 + 4
    local bx2, by2  = bx1 + btw + 14, by1 + bth + 5
    local hov_ref_x = hovered and mx >= bx1 and mx <= bx2 and my >= by1 and my <= by2
    if hov_ref_x then
      ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_Hand)
      if ImGui.IsMouseClicked(ctx, 0) then
        ui_cfg.grid_idx = 5
        ui_cfg.ref_guid = ""
        guide_ref = nil
        if c.active then
          apply_alignment_to_markers(c, true)
          commit_undo(c, "Switch to Beat Grid")
        else
          save_take_meta(c.take, c.markers)
        end
      end
    end
    ImGui.DrawList_AddRectFilled(dl, bx1, by1, bx2, by2, hov_ref_x and 0x26282FFF or 0x15161AE8, 4.0)
    ImGui.DrawList_AddRect(dl, bx1, by1, bx2, by2, UI.rgba_u32(guide_ref.r, guide_ref.g, guide_ref.b, 180), 4.0, 0, 1.0)
    ImGui.DrawList_AddText(dl, bx1 + 7, by1 + 2.5, 0xF2F4F8FF, badge_txt)

    local ed_txt = "EDITING  ·  " .. c.name
    local etw, eth = ImGui.CalcTextSize(ctx, ed_txt)
    local ey1 = wave_y2 - eth - 8
    ImGui.DrawList_AddRectFilled(dl, x1 + 6, ey1, x1 + etw + 20, ey1 + eth + 5, 0x15161AD8, 4.0)
    ImGui.DrawList_AddText(dl, x1 + 13, ey1 + 2.5, 0xA4AAB8FF, ed_txt)
    ImGui.PopFont(ctx)
  end

  -- 2. Subtle Waveform Stretch Tint & Center Zero-Crossing Hairline
  if c.active and #c.markers >= 2 then
    for i = 1, #c.markers - 1 do
      local m0, m1 = c.markers[i], c.markers[i + 1]
      local sx0, sx1 = math.max(x1, pos_to_x(m0.pos)), math.min(x2, pos_to_x(m1.pos))
      if sx1 > sx0 + 1 then
        local dp = math.max(1e-6, m1.pos - m0.pos)
        local r_avg = (m1.orig_pos - m0.orig_pos) / dp
        if math.abs(r_avg - 1.0) > 0.025 then
          local alpha = clamp(math.floor(math.abs(r_avg - 1.0) * 85), 8, 34)
          local tint  = (r_avg >= 1.0)
            and UI.rgba_u32(232, 184, 98, alpha)
            or  UI.rgba_u32(acc_r, acc_g, acc_b, alpha)
          ImGui.DrawList_AddRectFilled(dl, sx0, wave_y1, sx1, wave_y2, tint)
        end
      end
    end
  end
  ImGui.DrawList_AddLine(dl, x1, wave_cy, x2, wave_cy, 0x30333A77, 1.0)

  -- 3. Clean Uncluttered Live Warped Audio Waveform (upper lane)
  local wave_col  = UI.rgba_u32(204, 210, 222, 192)
  local wave_fill = UI.rgba_u32(148, 156, 170, 78)
  local col_step  = 2
  local prev_b    = nil
  for px = 0, math.floor(cw) - 1, col_step do
    local p_left  = x_to_pos(x1 + px)
    local p_right = x_to_pos(x1 + px + col_step)
    local o0 = warped_to_orig_pos(c, p_left)
    local o1 = warped_to_orig_pos(c, p_right)
    local b0 = clamp(math.floor((math.min(o0, o1) / c.span) * WAVE_BINS) + 1, 1, WAVE_BINS)
    local b1 = clamp(math.floor((math.max(o0, o1) / c.span) * WAVE_BINS) + 1, 1, WAVE_BINS)
    if prev_b and b0 > prev_b + 1 then b0 = prev_b + 1 end
    prev_b = b1
    local lo_v, hi_v = 0.0, 0.0
    for b = b0, b1 do
      if c.wmin[b] < lo_v then lo_v = c.wmin[b] end
      if c.wmax[b] > hi_v then hi_v = c.wmax[b] end
    end
    if hi_v - lo_v > 0.002 then
      local wy1 = wave_cy - hi_v * wave_hh
      local wy2 = wave_cy - lo_v * wave_hh
      local sx  = x1 + px + 0.5
      ImGui.DrawList_AddLine(dl, sx, wy1, sx, wy2, (hi_v - lo_v > 0.07) and wave_col or wave_fill, col_step)
    end
  end

  -- 4. Hit-Testing Separated Cleanly by Lane (Zero Marker vs. Speed-Dot Collisions!)
  local in_ruler = hovered and (my >= y1 and my < wave_y1)
  local in_wave  = hovered and (my >= wave_y1 and my < wave_y2)
  local in_speed = hovered and (my >= speed_y1 and my < speed_y2)
  local in_sbar  = hovered and zoomed and (my >= speed_y2 and my <= y2)

  local hov_marker  = nil
  local hov_preview = nil
  local hov_seg     = nil -- { idx = i, side = "start" | "end", u = 0.20 | 0.80, r_avg = ... }
  local preview_onsets = (not c.active or #c.markers < 2) and pick_detected_onsets(c) or nil

  if not drag_state then
    if in_ruler then
      ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_Hand)
      if ImGui.IsMouseClicked(ctx, 0) then
        drag_state = { kind = "scrub" }
      end
    elseif in_sbar then
      ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_Hand)
      if ImGui.IsMouseDoubleClicked(ctx, 0) then
        c.view_u0, c.view_u1 = 0.0, 1.0
      elseif ImGui.IsMouseClicked(ctx, 0) then
        drag_state = { kind = "sbar", start_mx = mx, start_u0 = c.view_u0 }
      end
    elseif in_wave then
      -- Hit-test active markers OR previewed strum lines (1-step grab right from preview!)
      if c.active and #c.markers >= 2 then
        local best_dx = 9.0
        for i = 1, #c.markers do
          local m = c.markers[i]
          if not m.is_edge and not m.is_guard then
            local dx = math.abs(mx - pos_to_x(m.pos))
            if dx < best_dx then best_dx, hov_marker = dx, i end
          end
        end
      elseif preview_onsets then
        local best_dx = 9.0
        for i = 1, #preview_onsets do
          local sx = pos_to_x(preview_onsets[i].rel_t * c.playrate)
          local dx = math.abs(mx - sx)
          if dx < best_dx then best_dx, hov_preview = dx, i end
        end
      end

      if hov_marker or hov_preview then
        ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeEW)
        if hov_marker and (ImGui.IsMouseClicked(ctx, 1) or (alt_dn and ImGui.IsMouseClicked(ctx, 0))) then
          table.remove(c.markers, hov_marker)
          write_take_markers(c.item, c.take, c.markers)
          commit_undo(c, "Delete Marker")
          hov_marker = nil
        elseif ImGui.IsMouseClicked(ctx, 0) then
          if hov_preview then
            -- Materialize previewed strums on the spot and grab the clicked strum seamlessly!
            local target_p = preview_onsets[hov_preview].rel_t * c.playrate
            ensure_live_markers()
            local best_i, best_d = nil, 1e9
            for i = 2, #c.markers - 1 do
              if not c.markers[i].is_guard then
                local d = math.abs(c.markers[i].orig_pos - target_p)
                if d < best_d then best_d, best_i = d, i end
              end
            end
            hov_marker = best_i
          end
          if hov_marker and c.markers[hov_marker] then
            drag_state = {
              kind = "marker", idx = hov_marker, dirty = false,
              grab = x_to_pos(mx) - c.markers[hov_marker].pos,
            }
          end
        end
      elseif ImGui.IsMouseDoubleClicked(ctx, 0) then
        ensure_live_markers()
        local click_p = x_to_pos(mx)
        local click_o = warped_to_orig_pos(c, click_p)
        local min_dp  = MIN_SEG_SEC * c.playrate
        local ins_at  = nil
        for i = 1, #c.markers - 1 do
          if click_p > c.markers[i].pos + min_dp and click_p < c.markers[i + 1].pos - min_dp then
            ins_at = i + 1
            break
          end
        end
        if ins_at then
          table.insert(c.markers, ins_at, {
            pos = click_p, orig_pos = click_o, src_pos = c.start_offs + click_o,
            slope = 0.0, base_slope = 0.0, is_edge = false, is_guard = false,
          })
          write_take_markers(c.item, c.take, c.markers)
          commit_undo(c, "Add Marker")
        end
      elseif ImGui.IsMouseClicked(ctx, 2) or (alt_dn and ImGui.IsMouseClicked(ctx, 0)) then
        drag_state = { kind = "pan", start_mx = mx, start_u0 = c.view_u0 }
      end
    elseif in_speed then
      -- Dedicated Speed Lane: hover ANY segment -> drag left half for Start Speed, right half for End Speed!
      local seg_list = (c.active and #c.markers >= 2) and c.markers or nil
      if seg_list then
        for i = 1, #seg_list - 1 do
          local m0, m1 = seg_list[i], seg_list[i + 1]
          if not m1.is_guard then
            local sx0, sx1 = pos_to_x(m0.pos), pos_to_x(m1.pos)
            if mx >= sx0 and mx <= sx1 and (sx1 - sx0) >= 8 then
              local dp = math.max(1e-6, m1.pos - m0.pos)
              local r_avg = (m1.orig_pos - m0.orig_pos) / dp
              local u_rel = (mx - sx0) / (sx1 - sx0)
              local is_left = (u_rel < 0.5)
              local u_anchor = is_left and 0.22 or 0.78
              local s = m0.slope or 0.0
              local r_at_anchor = r_avg * ((1.0 - s) + 2.0 * s * u_anchor)
              local anchor_y = speed_to_y(r_at_anchor, speed_cy, speed_hh)
              hov_seg = {
                idx = i, side = is_left and "start" or "end",
                u = u_anchor, r_avg = r_avg, anchor_y = anchor_y,
                sx0 = sx0, sx1 = sx1,
              }
              break
            end
          end
        end
      elseif preview_onsets and #preview_onsets > 0 then
        -- Allow dragging directly in the Speed lane even before markers were placed!
        ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeNS)
        if ImGui.IsMouseClicked(ctx, 0) then
          ensure_live_markers()
        end
      end

      if hov_seg then
        ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeNS)
        if ImGui.IsMouseClicked(ctx, 1) or ImGui.IsMouseDoubleClicked(ctx, 0) then
          local m = c.markers[hov_seg.idx]
          if math.abs(m.slope or 0.0) > 1e-5 then
            m.slope, m.base_slope = 0.0, 0.0
            write_take_markers(c.item, c.take, c.markers)
            commit_undo(c, "Flatten Speed Curve")
          end
        elseif ImGui.IsMouseClicked(ctx, 0) then
          drag_state = {
            kind = "slope", idx = hov_seg.idx, side = hov_seg.side,
            u = hov_seg.u, r_avg = hov_seg.r_avg, dirty = false,
            grab_dy = my - hov_seg.anchor_y,
          }
        end
      elseif ImGui.IsMouseClicked(ctx, 2) then
        drag_state = { kind = "pan", start_mx = mx, start_u0 = c.view_u0 }
      end
    end
  end

  -- 5. Process Active Drag Gestures
  if drag_state then
    if drag_state.kind == "scrub" then
      if ImGui.IsMouseDown(ctx, 0) then
        reaper.SetEditCurPos(c.item_pos + (x_to_pos(mx) / c.playrate), true, false)
      else
        reaper.SetEditCurPos(c.item_pos + (x_to_pos(mx) / c.playrate), true, true)
        drag_state = nil
      end
    elseif drag_state.kind == "pan" then
      if ImGui.IsMouseDown(ctx, 2) or (alt_dn and ImGui.IsMouseDown(ctx, 0)) then
        local span_u = c.view_u1 - c.view_u0
        local delta  = -((mx - drag_state.start_mx) / cw) * span_u
        c.view_u0 = clamp(drag_state.start_u0 + delta, 0.0, 1.0 - span_u)
        c.view_u1 = c.view_u0 + span_u
      else
        drag_state = nil
      end
    elseif drag_state.kind == "sbar" then
      if ImGui.IsMouseDown(ctx, 0) then
        local span_u = c.view_u1 - c.view_u0
        local delta  = ((mx - drag_state.start_mx) / cw)
        c.view_u0 = clamp(drag_state.start_u0 + delta, 0.0, 1.0 - span_u)
        c.view_u1 = c.view_u0 + span_u
      else
        drag_state = nil
      end
    elseif drag_state.kind == "marker" then
      ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeEW)
      if ImGui.IsMouseDown(ctx, 0) and c.markers[drag_state.idx] then
        local i = drag_state.idx
        local m = c.markers[i]
        local min_dp = MIN_SEG_SEC * c.playrate
        local lo = c.markers[i - 1].pos + min_dp
        local hi = c.markers[i + 1].pos - min_dp
        local want_p  = x_to_pos(mx) - (drag_state.grab or 0.0)
        local do_snap = (ui_cfg.snap_drag and not shft_dn) or (not ui_cfg.snap_drag and shft_dn)
        if do_snap then
          local gt = nearest_musical_grid_time(c.item_pos + want_p / c.playrate)
          want_p = (gt - c.item_pos) * c.playrate
        end
        local new_p = clamp(want_p, lo, math.max(lo, hi))
        if math.abs(new_p - m.pos) > 1e-7 then
          m.pos = new_p
          -- Keep adjacent 35 ms pick-attack guard locked to this strum if enabled
          if c.markers[i + 1] and c.markers[i + 1].is_guard then
            local g_next = c.markers[i + 1]
            local g_hi   = (c.markers[i + 2] and (c.markers[i + 2].pos - min_dp)) or (c.span - min_dp)
            g_next.pos   = clamp(m.pos + (g_next.orig_pos - m.orig_pos), m.pos + min_dp, math.max(m.pos + min_dp, g_hi))
          end
          write_take_markers(c.item, c.take, c.markers)
          drag_state.dirty = true
        end
      else
        if drag_state.dirty then commit_undo(c, "Move Marker") end
        drag_state = nil
      end
    elseif drag_state.kind == "slope" then
      ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeNS)
      if ImGui.IsMouseDown(ctx, 0) and c.markers[drag_state.idx] then
        local m      = c.markers[drag_state.idx]
        local r_want = y_to_speed(my - (drag_state.grab_dy or 0.0), speed_cy, speed_hh)
        local ratio  = r_want / math.max(0.05, drag_state.r_avg)
        local denom  = 2.0 * drag_state.u - 1.0
        local new_s  = clamp((ratio - 1.0) / denom, -MAX_SLOPE, MAX_SLOPE)
        if math.abs(new_s - (m.slope or 0.0)) > 1e-5 then
          local tilt   = -(ui_cfg.global_curve / 100.0) * MAX_SLOPE
          m.slope      = new_s
          m.base_slope = clamp(new_s - tilt, -MAX_SLOPE, MAX_SLOPE)
          write_take_markers(c.item, c.take, c.markers)
          drag_state.dirty = true
        end
      else
        if drag_state.dirty then commit_undo(c, "Adjust Speed Curve") end
        drag_state = nil
      end
    end
  end

  -- 6. Draw Strum Markers in Upper Waveform Lane (with original-position ghost ticks & rounded flag tabs)
  local function draw_marker_flag(sx, is_sel, is_preview, orig_sx)
    if orig_sx and math.abs(sx - orig_sx) >= 2.5 then
      -- Subtle Logic Flex-style ghost tick showing original unaligned strum timing
      ImGui.DrawList_AddLine(dl, orig_sx, wave_y1 + 4, orig_sx, wave_y2 - 4, 0x8A909E38, 1.0)
      ImGui.DrawList_AddLine(dl, orig_sx, wave_y1 + 9, sx, wave_y1 + 9, UI.accent_u32(115), 1.2)
    end
    local line_a = is_sel and 255 or (is_preview and 165 or 220)
    local mcol   = is_sel and 0xFFFFFFFF or UI.accent_u32(line_a)
    ImGui.DrawList_AddLine(dl, sx, wave_y1, sx, speed_y2, mcol, is_sel and 2.0 or 1.3)
    -- Rounded macOS capsule flag tab at top of waveform
    local fw, fh = 5.0, 12.0
    ImGui.DrawList_AddRectFilled(dl, sx - fw, wave_y1 + 2, sx + fw, wave_y1 + 2 + fh, mcol, 3.5)
  end

  if preview_onsets then
    for i, onset in ipairs(preview_onsets) do
      local sx = pos_to_x(onset.rel_t * c.playrate)
      if sx >= x1 - 8 and sx <= x2 + 8 then
        draw_marker_flag(sx, hov_preview == i, true, nil)
      end
    end
  else
    for i = 1, #c.markers do
      local m = c.markers[i]
      if not m.is_edge then
        local sx = pos_to_x(m.pos)
        if sx >= x1 - 8 and sx <= x2 + 8 then
          if m.is_guard then
            ImGui.DrawList_AddLine(dl, sx, wave_y1 + 14, sx, wave_y2 - 6, 0x8E94A044, 1.0)
          else
            local is_sel = (hov_marker == i) or (drag_state and drag_state.kind == "marker" and drag_state.idx == i)
            draw_marker_flag(sx, is_sel, false, pos_to_x(m.orig_pos))
          end
        end
      end
    end
  end

  -- 7. Draw Dedicated Lower `SPEED` Lane (Clean, Clutter-Free Non-Linear Speed Ramps!)
  ImGui.DrawList_AddLine(dl, x1, speed_cy, x2, speed_cy, 0x4E525E77, 1.0)
  ImGui.PushFont(ctx, font_mono)
  ImGui.DrawList_AddText(dl, x1 + 7, speed_y1 + 4, 0x8E939FFF, "SPEED")
  ImGui.DrawList_AddText(dl, x1 + 7, speed_cy - 6, 0x6E737ECC, "1.0x")
  ImGui.PopFont(ctx)

  local active_seg_idx = (drag_state and drag_state.kind == "slope" and drag_state.idx)
                      or (hov_seg and hov_seg.idx)

  if c.active and #c.markers >= 2 then
    for i = 1, #c.markers - 1 do
      local m0, m1 = c.markers[i], c.markers[i + 1]
      local sx0, sx1 = pos_to_x(m0.pos), pos_to_x(m1.pos)
      local sw = sx1 - sx0
      if sx1 >= x1 and sx0 <= x2 and sw >= 4 then
        local is_focus = (active_seg_idx == i)
        if is_focus then
          ImGui.DrawList_AddRectFilled(dl, math.max(x1, sx0), speed_y1 + 1, math.min(x2, sx1), speed_y2 - 1, 0xFFFFFF0B)
        end

        local dp    = math.max(1e-6, m1.pos - m0.pos)
        local r_avg = (m1.orig_pos - m0.orig_pos) / dp
        local s     = m0.slope or 0.0
        local r0    = r_avg * (1.0 - s)
        local r1    = r_avg * (1.0 + s)
        local curved = (math.abs(s) > 0.015) or (math.abs(r_avg - 1.0) > 0.015)

        local line_col = is_focus and 0xFFFFFFFF or (curved and UI.accent_u32(242) or 0x7E8492AA)
        local fill_col = UI.accent_u32(is_focus and 62 or 38)

        local steps = math.max(2, math.min(18, math.floor(sw / 8)))
        local pts   = reaper.new_array((steps + 1) * 2)
        for k = 0, steps do
          local u   = k / steps
          local px  = sx0 + sw * u
          local r_u = r_avg * ((1.0 - s) + 2.0 * s * u)
          local py  = speed_to_y(r_u, speed_cy, speed_hh)
          pts[k * 2 + 1] = px
          pts[k * 2 + 2] = py
          if k > 0 and (curved or is_focus) then
            local px_p = pts[(k - 1) * 2 + 1]
            local py_p = pts[(k - 1) * 2 + 2]
            ImGui.DrawList_AddQuadFilled(dl, px_p, speed_cy, px, speed_cy, px, py, px_p, py_p, fill_col)
          end
        end
        ImGui.DrawList_AddPolyline(dl, pts, 0x00000088, 0, 2.8)
        ImGui.DrawList_AddPolyline(dl, pts, line_col, 0, is_focus and 2.2 or 1.7)

        -- Progressive disclosure: show start/end grip dots ONLY on the hovered/dragged segment
        -- (plus a subtle center pivot ring & compact readout on curved segments so there is zero dot clutter!)
        if is_focus and not m1.is_guard and sw >= 18 then
          for _, side_u in ipairs({ { "start", 0.22 }, { "end", 0.78 } }) do
            local hx = sx0 + sw * side_u[2]
            local hy = speed_to_y(r_avg * ((1.0 - s) + 2.0 * s * side_u[2]), speed_cy, speed_hh)
            local side_on = (drag_state and drag_state.side == side_u[1]) or (hov_seg and hov_seg.side == side_u[1])
            local rad = side_on and 5.5 or 4.0
            ImGui.DrawList_AddCircleFilled(dl, hx, hy, rad + 1.5, 0x121316EE, 16)
            ImGui.DrawList_AddCircleFilled(dl, hx, hy, rad, side_on and 0xFFFFFFFF or UI.accent_u32(255), 16)
          end
          ImGui.DrawList_AddCircle(dl, sx0 + sw * 0.5, speed_to_y(r_avg, speed_cy, speed_hh), 2.8, 0xE2E6F0BB, 12, 1.1)
        elseif math.abs(s) > 0.04 and sw >= 68 then
          ImGui.PushFont(ctx, font_mono)
          local tag = string.format("%.1fx->%.1fx", r0, r1)
          local tw  = ImGui.CalcTextSize(ctx, tag)
          if tw + 10 < sw then
            ImGui.DrawList_AddText(dl, sx0 + (sw - tw) * 0.5, speed_y1 + 4, UI.accent_u32(220), tag)
          end
          ImGui.PopFont(ctx)
        end
      end
    end
  else
    ImGui.PushFont(ctx, font_body)
    local hint = "Drag Tighten above, drag any marker, or drag up/down here to shape non-linear stretch speed"
    local hw = ImGui.CalcTextSize(ctx, hint)
    if cw > hw + 80 then
      ImGui.DrawList_AddText(dl, x1 + (cw - hw) * 0.5, speed_cy - 7, 0x7D828ECC, hint)
    end
    ImGui.PopFont(ctx)
  end

  -- 8. Live Playhead Line Across Both Lanes
  local play_st = reaper.GetPlayState()
  local cur_t   = ((play_st & 1) == 1) and reaper.GetPlayPosition() or reaper.GetCursorPosition()
  if cur_t >= c.item_pos and cur_t <= c.item_pos + c.item_len then
    local cx = x1 + (((cur_t - c.item_pos) / c.item_len - u0) / du) * cw
    if cx >= x1 and cx <= x2 then
      ImGui.DrawList_AddLine(dl, cx, y1, cx, speed_y2, 0xF8FAFCDE, 1.5)
      ImGui.DrawList_AddTriangleFilled(dl, cx - 4.5, y1 + 1, cx + 4.5, y1 + 1, cx, y1 + 7, 0xF8FAFCFF)
    end
  end

  -- 9. Crisp macOS Floating Pill Readout When Sculpting a Speed Segment or Moving a Marker
  if active_seg_idx and c.markers[active_seg_idx] and c.markers[active_seg_idx + 1] then
    local m0, m1 = c.markers[active_seg_idx], c.markers[active_seg_idx + 1]
    local dp     = math.max(1e-6, m1.pos - m0.pos)
    local r_avg  = (m1.orig_pos - m0.orig_pos) / dp
    local s      = m0.slope or 0.0
    local r0, r1 = r_avg * (1.0 - s), r_avg * (1.0 + s)
    local desc   = (s < -0.03 and "Quicker at start")
                or (s >  0.03 and "Quicker at end")
                or "Constant speed"
    local info = string.format("Start %.2fx  ->  End %.2fx   ·   %s", r0, r1, desc)
    ImGui.PushFont(ctx, font_mono)
    local tw, th = ImGui.CalcTextSize(ctx, info)
    local bx = clamp(0.5 * (pos_to_x(m0.pos) + pos_to_x(m1.pos)) - tw * 0.5 - 10, x1 + 64, x2 - tw - 26)
    local by = speed_y1 + 5
    ImGui.DrawList_AddRectFilled(dl, bx, by, bx + tw + 20, by + th + 8, 0x131417F2, (th + 8) * 0.5)
    ImGui.DrawList_AddRect(dl, bx, by, bx + tw + 20, by + th + 8, UI.accent_u32(210), (th + 8) * 0.5, 0, 1.0)
    ImGui.DrawList_AddText(dl, bx + 10, by + 4, 0xF5F7FAFF, info)
    ImGui.PopFont(ctx)
  end

  -- 10. Bottom macOS Floating Capsule Scrollbar (shown automatically when zoomed in)
  if zoomed then
    ImGui.DrawList_AddRectFilled(dl, x1, speed_y2, x2, y2, 0x141518FF, 0.0)
    local tx1 = x1 + 4 + u0 * (cw - 8)
    local tx2 = x1 + 4 + u1 * (cw - 8)
    local act_sb = drag_state and drag_state.kind == "sbar"
    local sb_col = act_sb and UI.accent_u32(235) or (in_sbar and 0x90949EEE or 0x666972BB)
    ImGui.DrawList_AddRectFilled(dl, tx1, speed_y2 + 2.5, math.max(tx1 + 18, tx2), y2 - 2.5, sb_col, 3.5)
  end

  ImGui.DrawList_PopClipRect(dl)
  ImGui.DrawList_AddRect(dl, x1, y1, x2, y2, 0x33353CFF, 8.0, 0, 1.0)
end

-- Quick musical grid pills shown directly on the toolbar (full list remains in Options popover too)
local QUICK_GRIDS = {
  { 2, "1/4" },
  { 3, "1/8" },
  { 5, "1/16" },
  { 4, "1/8T" },
  { 1, "Grid" },
}

-- ---------------------------------------------------------------------------------------------
-- Main Window Loop (macOS Logic Flex-style Single-Row Toolbar + Two-Lane Waveform/Speed Editor)
-- ---------------------------------------------------------------------------------------------
local MOD_KEY = UI.MOD_PRIMARY or "Ctrl"

local function loop()
  sync_selected_clip()

  ImGui.PushFont(ctx, font_body)
  local sv, sc = UI.push_style(ImGui, ctx)

  ImGui.SetNextWindowSize(ctx, 900, 560, ImGui.Cond_FirstUseEver)
  ImGui.SetNextWindowSizeConstraints(ctx, 760, 420, 4000, 4000)
  owner.submitting()
  local visible, open = ImGui.Begin(ctx, "Umbra — Audio Align & Non-Linear Time Warp", true,
    UI.dialog_flags(ImGui, ImGui.WindowFlags_NoScrollbar | ImGui.WindowFlags_NoScrollWithMouse))

  if visible then
    if ImGui.IsWindowFocused(ctx, ImGui.FocusedFlags_RootAndChildWindows) then
      if ImGui.IsKeyPressed(ctx, ImGui.Key_Escape) then
        open = false
      elseif ImGui.IsKeyPressed(ctx, ImGui.Key_Space) then
        reaper.Main_OnCommand(40044, 0) -- Transport: Play/stop
      end
    end
    local uact = UI.check_undo_keys(ImGui, ctx)
    if uact == "undo" and clip then
      perform_undo(clip)
    elseif uact == "redo" and clip then
      perform_redo(clip)
    end

    local sub = "Select an audio clip in the Playlist"
    if clip then
      local n_strums = 0
      if clip.active then
        for _, m in ipairs(clip.markers) do
          if not m.is_edge and not m.is_guard then n_strums = n_strums + 1 end
        end
      else
        n_strums = #pick_detected_onsets(clip)
      end
      sub = string.format("%s  ·  %d %s",
        clip.name, n_strums, clip.active and "markers" or "transients")
      if guide_ref and ui_cfg.grid_idx == GUIDE_GRID_IDX then
        sub = sub .. "  ->  " .. guide_ref.label
      end
    end

    local closed = UI.header_bar(ImGui, ctx, font_title, "AUDIO ALIGN", sub, clip and 212 or 0, clip and function()
      -- Compact macOS Undo / Redo pills
      local u_ok = can_undo(clip)
      ImGui.BeginDisabled(ctx, not u_ok)
      if ImGui.Button(ctx, "↶##undo", 32, 24) then
        perform_undo(clip)
      end
      ImGui.EndDisabled(ctx)
      if can_undo(clip) and ImGui.IsItemHovered(ctx) then
        ImGui.SetTooltip(ctx, "Undo: " .. tostring(clip.history[clip.hist_idx].label) .. "  (" .. MOD_KEY .. "+Z)")
      end

      ImGui.SameLine(ctx, 0, 4)
      local r_ok = can_redo(clip)
      ImGui.BeginDisabled(ctx, not r_ok)
      if ImGui.Button(ctx, "↷##redo", 32, 24) then
        perform_redo(clip)
      end
      ImGui.EndDisabled(ctx)
      if can_redo(clip) and ImGui.IsItemHovered(ctx) then
        ImGui.SetTooltip(ctx, "Redo: " .. tostring(clip.history[clip.hist_idx + 1].label) .. "  (" .. MOD_KEY .. "+Shift+Z)")
      end

      ImGui.SameLine(ctx, 0, 10)
      local is_playing = (reaper.GetPlayState() & 1) == 1
      if UI.pill_button(ImGui, ctx, is_playing and "Stop" or "Play", is_playing, 68, 24) then
        reaper.Main_OnCommand(40044, 0)
      end
      if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "Play / Stop  (Space)") end

      ImGui.SameLine(ctx, 0, 6)
      ImGui.BeginDisabled(ctx, not clip.active)
      if ImGui.Button(ctx, "Reset", 64, 24) then
        reset_clip(clip)
      end
      ImGui.EndDisabled(ctx)
    end or nil)
    if closed then open = false end

    if not clip then
      ImGui.Spacing(ctx)
      if UI.card_begin(ImGui, ctx, "empty", font_sec, "SELECT AN AUDIO CLIP") then
        ImGui.TextDisabled(ctx, "Click any recorded guitar, bass, vocal, or drum audio clip in the Playlist to detect")
        ImGui.TextDisabled(ctx, "transients, tighten timing to the tempo grid, and sculpt non-linear stretch speed.")
      end
      UI.card_end(ImGui, ctx)
    else
      ImGui.Spacing(ctx)

      -- Single Clean macOS Control Bar (only the core musical gestures; secondary settings live in Options popover)
      if UI.card_begin(ImGui, ctx, "mac_toolbar", font_sec, nil) then
        local card_x0 = ImGui.GetCursorPosX(ctx)
        local bar_w   = ImGui.GetContentRegionAvail(ctx)
        local dl_tb   = ImGui.GetWindowDrawList(ctx)

        -- 1. Sensitivity (how many strums/transients to catch)
        local ch_sens, nv_sens, rel_sens = UI.mac_slider(
          ImGui, ctx, "sens", "Sensitivity", ui_cfg.sensitivity, 0, 100,
          ui_cfg.sensitivity .. "%", 132, 62, false, font_mono)
        if ch_sens then
          ui_cfg.sensitivity = nv_sens
          rebuild_markers_from_detection(clip, true)
        end
        if rel_sens then
          commit_undo(clip, "Sensitivity (" .. ui_cfg.sensitivity .. "%)")
        end

        -- Subtle vertical separator
        ImGui.SameLine(ctx, 0, 14)
        local sx1, sy1 = ImGui.GetCursorScreenPos(ctx)
        ImGui.DrawList_AddLine(dl_tb, sx1, sy1 + 3, sx1, sy1 + 30, 0x353840FF, 1.0)
        ImGui.Dummy(ctx, 8, 33)
        ImGui.SameLine(ctx, 0, 4)

        -- 2. Align To: Beat Grid [ 1/4 | 1/8 | 1/16 | 1/8T ]  OR  [ Track... ] dropdown!
        local beat_pills = { { 2, "1/4" }, { 3, "1/8" }, { 5, "1/16" }, { 4, "1/8T" } }
        local is_ref_mode = (ui_cfg.grid_idx == GUIDE_GRID_IDX) and (guide_ref ~= nil)
        ImGui.BeginGroup(ctx)
        local gx0, gy0 = ImGui.GetCursorScreenPos(ctx)
        ImGui.DrawList_AddText(dl_tb, gx0 + 2, gy0, 0xC8CCD6FF, "Align To")
        ImGui.Dummy(ctx, 1, 10)
        local ch_qg, nv_qg = UI.segmented(ImGui, ctx, "qgrid", is_ref_mode and -1 or ui_cfg.grid_idx, beat_pills, 36, 22)
        if ch_qg then
          ui_cfg.grid_idx = nv_qg
          ui_cfg.ref_guid = ""
          guide_ref = nil
          if clip.active then
            apply_alignment_to_markers(clip, true)
            commit_undo(clip, "Align To (" .. (GRIDS[nv_qg] and GRIDS[nv_qg].label or "") .. ")")
          else
            save_take_meta(clip.take, clip.markers)
          end
        end
        ImGui.SameLine(ctx, 0, 5)
        local trk_btn_lbl = is_ref_mode and guide_ref.short_label or "Track..."
        if UI.pill_button(ImGui, ctx, trk_btn_lbl .. "##ref_trk_btn", is_ref_mode, 92, 22) then
          ImGui.OpenPopup(ctx, "##umbra_ref_track_popup")
        end
        if ImGui.IsItemHovered(ctx) then
          ImGui.SetTooltip(ctx, "Align this clip's transients to another audio track (drums, lead guitar, lead vocal)")
        end
        ImGui.EndGroup(ctx)

        if ImGui.BeginPopup(ctx, "##umbra_ref_track_popup") then
          ImGui.PushFont(ctx, font_sec)
          ImGui.PushStyleColor(ctx, ImGui.Col_Text, UI.accent_u32(255, 0.85))
          ImGui.Text(ctx, "ALIGN TO ANOTHER AUDIO TRACK")
          ImGui.PopStyleColor(ctx)
          ImGui.PopFont(ctx)
          ImGui.Separator(ctx)

          local ref_tracks = list_reference_tracks(clip)
          if #ref_tracks == 0 then
            ImGui.TextDisabled(ctx, "No other tracks have audio clips overlapping this clip.")
          else
            for _, rt in ipairs(ref_tracks) do
              local is_cur = is_ref_mode and (ui_cfg.ref_guid == rt.guid)
              if ImGui.Selectable(ctx, rt.label, is_cur) then
                ui_cfg.grid_idx = GUIDE_GRID_IDX
                ui_cfg.ref_guid = rt.guid
                sync_reference_track(clip)
                if clip.active then
                  apply_alignment_to_markers(clip, true)
                  commit_undo(clip, "Align To Track (" .. rt.label .. ")")
                else
                  save_take_meta(clip.take, clip.markers)
                end
              end
            end
          end

          ImGui.Spacing(ctx)
          ImGui.Separator(ctx)
          if ImGui.Selectable(ctx, "Use Tempo Beat Grid (1/16 Note)", not is_ref_mode and ui_cfg.grid_idx == 5) then
            ui_cfg.grid_idx = 5
            ui_cfg.ref_guid = ""
            guide_ref = nil
            if clip.active then
              apply_alignment_to_markers(clip, true)
              commit_undo(clip, "Align To Beat Grid")
            else
              save_take_meta(clip.take, clip.markers)
            end
          end
          if ImGui.Selectable(ctx, "Use REAPER Project Grid", not is_ref_mode and ui_cfg.grid_idx == 1) then
            ui_cfg.grid_idx = 1
            ui_cfg.ref_guid = ""
            guide_ref = nil
            if clip.active then
              apply_alignment_to_markers(clip, true)
              commit_undo(clip, "Align To Project Grid")
            else
              save_take_meta(clip.take, clip.markers)
            end
          end
          ImGui.EndPopup(ctx)
        end

        -- 3. Tighten (0..100% 1-step pull toward Beat Grid OR chosen Reference Track!)
        ImGui.SameLine(ctx, 0, 14)
        local tighten_lbl = is_ref_mode and "Tighten to Track" or "Tighten"
        local ch_str, nv_str, rel_str = UI.mac_slider(
          ImGui, ctx, "tighten", tighten_lbl, ui_cfg.strength, 0, 100,
          ui_cfg.strength .. "%", 136, 0, false, font_mono)
        if ch_str then
          ui_cfg.strength = nv_str
          if not clip.active or #clip.markers < 2 then
            rebuild_markers_from_detection(clip, true)
          else
            apply_alignment_to_markers(clip, true)
          end
        end
        if rel_str and clip.active then
          commit_undo(clip, "Tighten (" .. ui_cfg.strength .. "%)")
        end

        -- Subtle vertical separator
        ImGui.SameLine(ctx, 0, 14)
        local sx2, sy2 = ImGui.GetCursorScreenPos(ctx)
        ImGui.DrawList_AddLine(dl_tb, sx2, sy2 + 3, sx2, sy2 + 30, 0x353840FF, 1.0)
        ImGui.Dummy(ctx, 8, 33)
        ImGui.SameLine(ctx, 0, 4)

        -- 4. All-Segments Non-Linear Speed Bias (bipolar macOS slider: Linear <-> Fast Start / Fast End)
        local crv_txt = (ui_cfg.global_curve > 0 and string.format("+%d%% Start", ui_cfg.global_curve))
                     or (ui_cfg.global_curve < 0 and string.format("%d%% End", ui_cfg.global_curve))
                     or "Linear"
        local crv_w = math.max(126, math.min(168, bar_w - 635))
        local ch_crv, nv_crv, rel_crv = UI.mac_slider(
          ImGui, ctx, "gcurve", "Speed Tilt", ui_cfg.global_curve, -90, 90,
          crv_txt, crv_w, 0, true, font_mono)
        if ch_crv then
          ui_cfg.global_curve = nv_crv
          if not clip.active or #clip.markers < 2 then
            rebuild_markers_from_detection(clip, true)
          else
            apply_alignment_to_markers(clip, true)
          end
        end
        if rel_crv and clip.active then
          commit_undo(clip, "Speed Tilt (" .. crv_txt .. ")")
        end

        -- 5. Clean macOS "Options" Popover Pill pinned flush-right inside the toolbar card
        local opt_w = 80
        ImGui.SameLine(ctx, math.max(648, card_x0 + bar_w - opt_w))
        ImGui.BeginGroup(ctx)
        ImGui.Dummy(ctx, 1, 5)
        local has_opts = ui_cfg.protect_atk or ui_cfg.snap_drag or (ui_cfg.swing > 0)
        if UI.pill_button(ImGui, ctx, "Options...", has_opts, opt_w, 24) then
          ImGui.OpenPopup(ctx, "##umbra_align_opts")
        end
        ImGui.EndGroup(ctx)

        if ImGui.BeginPopup(ctx, "##umbra_align_opts") then
          ImGui.PushFont(ctx, font_sec)
          ImGui.PushStyleColor(ctx, ImGui.Col_Text, UI.accent_u32(255, 0.85))
          ImGui.Text(ctx, "TRANSIENT & STRETCH OPTIONS")
          ImGui.PopStyleColor(ctx)
          ImGui.PopFont(ctx)
          ImGui.Separator(ctx)
          ImGui.Spacing(ctx)

          local ch_atk, nv_atk = UI.mac_toggle(ImGui, ctx, "lock_atk", "Preserve Transient Attack (lock first 35 ms at 1.0x)", ui_cfg.protect_atk)
          if ch_atk then
            ui_cfg.protect_atk = nv_atk
            rebuild_markers_from_detection(clip, true)
            commit_undo(clip, nv_atk and "Preserve Transient Attack On" or "Preserve Transient Attack Off")
          end

          local ch_snp, nv_snp = UI.mac_toggle(ImGui, ctx, "snap_drg", "Snap Manual Marker Drags to Grid (Shift inverts)", ui_cfg.snap_drag)
          if ch_snp then ui_cfg.snap_drag = nv_snp end

          ImGui.Spacing(ctx)
          local ch_sw, nv_sw, rel_sw = UI.mac_row_slider(ImGui, ctx, "swing", "Grid Swing", ui_cfg.swing, 0, 75, ui_cfg.swing .. " %", 150, 0, font_mono)
          if ch_sw then
            ui_cfg.swing = nv_sw
            if clip.active then apply_alignment_to_markers(clip, true) end
          end
          if rel_sw and clip.active then commit_undo(clip, "Swing (" .. ui_cfg.swing .. "%)") end

          local ch_win, nv_win, rel_win = UI.mac_row_slider(ImGui, ctx, "win", "Capture Window", ui_cfg.max_window_ms, 30, 350, ui_cfg.max_window_ms .. " ms", 150, 140, font_mono)
          if ch_win then
            ui_cfg.max_window_ms = nv_win
            if clip.active then apply_alignment_to_markers(clip, true) end
          end
          if rel_win and clip.active then commit_undo(clip, "Capture Window (" .. ui_cfg.max_window_ms .. " ms)") end

          local ch_gap, nv_gap, rel_gap = UI.mac_row_slider(ImGui, ctx, "gap", "Min Transient Gap", ui_cfg.min_gap_ms, 40, 400, ui_cfg.min_gap_ms .. " ms", 150, 90, font_mono)
          if ch_gap then
            ui_cfg.min_gap_ms = nv_gap
            rebuild_markers_from_detection(clip, true)
          end
          if rel_gap then commit_undo(clip, "Min Transient Gap (" .. ui_cfg.min_gap_ms .. " ms)") end

          ImGui.Spacing(ctx)
          ImGui.Text(ctx, "Fine Grid:")
          ImGui.SameLine(ctx, 90)
          ImGui.SetNextItemWidth(ctx, 180)
          local cur_g = GRIDS[ui_cfg.grid_idx] or GRIDS[5]
          if ImGui.BeginCombo(ctx, "##full_grid", cur_g.label) then
            for gi, g in ipairs(GRIDS) do
              if ImGui.Selectable(ctx, g.label, gi == ui_cfg.grid_idx) then
                ui_cfg.grid_idx = gi
                if clip.active then
                  apply_alignment_to_markers(clip, true)
                  commit_undo(clip, "Grid (" .. g.label .. ")")
                end
              end
            end
            ImGui.EndCombo(ctx)
          end

          ImGui.Text(ctx, "Engine:")
          ImGui.SameLine(ctx, 90)
          local cur_pm = math.floor(reaper.GetMediaItemTakeInfo_Value(clip.take, "I_PITCHMODE"))
          local cur_pm_lbl = "Custom Algorithm"
          for _, pp in ipairs(PITCH_PRESETS) do
            if pp.mode == cur_pm then cur_pm_lbl = pp.label break end
          end
          ImGui.SetNextItemWidth(ctx, 250)
          if ImGui.BeginCombo(ctx, "##pitchmode_pop", cur_pm_lbl) then
            for _, pp in ipairs(PITCH_PRESETS) do
              if ImGui.Selectable(ctx, pp.label, pp.mode == cur_pm) then
                reaper.SetMediaItemTakeInfo_Value(clip.take, "I_PITCHMODE", pp.mode)
                reaper.UpdateItemInProject(clip.item)
                commit_undo(clip, "Engine (" .. pp.label .. ")")
              end
            end
            ImGui.EndCombo(ctx)
          end

          ImGui.Spacing(ctx)
          if ImGui.Button(ctx, "Re-Detect Transients from Source Audio", -1, 24) then
            rebuild_markers_from_detection(clip, true)
            commit_undo(clip, "Re-Detect Transients")
            ImGui.CloseCurrentPopup(ctx)
          end
          ImGui.EndPopup(ctx)
        end
      end
      UI.card_end(ImGui, ctx)

      -- Spacious Two-Lane Canvas (Waveform & Timing on top, Non-Linear Speed below)
      local aw, ah = ImGui.GetContentRegionAvail(ctx)
      draw_canvas(clip, aw, math.max(210, ah - ImGui.GetTextLineHeightWithSpacing(ctx) - 2))

      ImGui.TextDisabled(ctx,
        "Waveform: drag markers to move  ·  double-click to add  ·  right-click to remove     Speed lane: drag left or right side up/down  ·  right-click to flatten")
    end
    ImGui.End(ctx)
  end

  UI.pop_style(ImGui, ctx, sv, sc)
  ImGui.PopFont(ctx)

  if open then
    reaper.defer(loop)
  end
end

reaper.atexit(function()
  if cmd_id and cmd_id > 0 then
    reaper.SetToggleCommandState(section_id, cmd_id, 0)
    reaper.RefreshToolbar2(section_id, cmd_id)
  end
end)

reaper.defer(loop)
