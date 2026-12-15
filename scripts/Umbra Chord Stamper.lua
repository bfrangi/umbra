-- Umbra Chord Stamper.lua
-- Zero-Overlay Live Auto-Updating MIDI Chord Analyzer & Native Piano Roll Annotation Lane for REAPER 7+.
--
-- Toggles live polyphonic chord detection (no floating windows, no ReaImGui overlays):
--   - Stamps chord symbols (Fm9, Dbmaj7, Ab/C, Eb6) directly into the Piano Roll's native bottom
--     Text Events Annotation Lane (VELLANE 132), Playlist Clip Take Markers, and REAPER Notation view.
--   - While toggled ON (lit 'CHD' button on the Piano Roll toolbar), watches MIDI_GetHash(take, true)
--     (notes-only hash!) with a 0.20 s drag-settle debounce so adding, moving, deleting, or undoing
--     notes updates the stamped chord names automatically in real time.

local script_dir = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)[/\\]") or "."
local UI = dofile(script_dir .. "/umbra_ui.lua")
local SELF_PATH = script_dir .. "/Umbra Chord Stamper.lua"

-- ---------------------------------------------------------------------------------------------
-- Music-Theory Pitch Spelling & Polyphonic Chord Templates
-- ---------------------------------------------------------------------------------------------
local NAMES_SHARP = { "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B" }
local NAMES_FLAT  = { "C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B" }

local function prefer_flats(pc_hist)
  local flat_w  = (pc_hist[5] or 0) * 1.1 + (pc_hist[10] or 0) * 1.5 + (pc_hist[3] or 0) * 1.4
                + (pc_hist[8] or 0) * 1.4 + (pc_hist[1]  or 0) * 1.3
  local sharp_w = (pc_hist[7] or 0) * 0.6 + (pc_hist[2]  or 0) * 0.7 + (pc_hist[9] or 0) * 0.9
                + (pc_hist[4] or 0) * 1.1 + (pc_hist[11] or 0) * 1.3 + (pc_hist[6] or 0) * 1.4
  return flat_w >= sharp_w
end

local CHORD_TEMPLATES = {
  { suffix = "",        pcs = { 0, 4, 7 },             bias = 0.10 },
  { suffix = "m",       pcs = { 0, 3, 7 },             bias = 0.10 },
  { suffix = "dim",     pcs = { 0, 3, 6 },             bias = 0.02 },
  { suffix = "aug",     pcs = { 0, 4, 8 },             bias = 0.01 },
  { suffix = "sus4",    pcs = { 0, 5, 7 },             bias = 0.03 },
  { suffix = "sus2",    pcs = { 0, 2, 7 },             bias = 0.03 },
  { suffix = "5",       pcs = { 0, 7 },                bias = -0.18 },
  { suffix = "6",       pcs = { 0, 4, 7, 9 },          bias = 0.05 },
  { suffix = "m6",      pcs = { 0, 3, 7, 9 },          bias = 0.05 },
  { suffix = "7",       pcs = { 0, 4, 7, 10 },         bias = 0.12 },
  { suffix = "maj7",    pcs = { 0, 4, 7, 11 },         bias = 0.12 },
  { suffix = "m7",      pcs = { 0, 3, 7, 10 },         bias = 0.12 },
  { suffix = "mMaj7",   pcs = { 0, 3, 7, 11 },         bias = 0.05 },
  { suffix = "dim7",    pcs = { 0, 3, 6, 9 },          bias = 0.08 },
  { suffix = "m7b5",    pcs = { 0, 3, 6, 10 },         bias = 0.09 },
  { suffix = "7sus4",   pcs = { 0, 5, 7, 10 },         bias = 0.08 },
  { suffix = "add9",    pcs = { 0, 2, 4, 7 },          bias = 0.09 },
  { suffix = "m(add9)", pcs = { 0, 2, 3, 7 },          bias = 0.09 },
  { suffix = "9",       pcs = { 0, 2, 4, 7, 10 },      bias = 0.15, opt5 = true },
  { suffix = "maj9",    pcs = { 0, 2, 4, 7, 11 },      bias = 0.15, opt5 = true },
  { suffix = "m9",      pcs = { 0, 2, 3, 7, 10 },      bias = 0.15, opt5 = true },
  { suffix = "11",      pcs = { 0, 2, 5, 7, 10 },      bias = 0.11, opt5 = true },
  { suffix = "m11",     pcs = { 0, 2, 3, 5, 7, 10 },   bias = 0.14, opt5 = true },
  { suffix = "13",      pcs = { 0, 2, 4, 7, 9, 10 },   bias = 0.13, opt5 = true },
  { suffix = "maj13",   pcs = { 0, 2, 4, 7, 9, 11 },   bias = 0.13, opt5 = true },
}

local function identify_chord(weights, bass_pc, note_names)
  local total_w, active_pcs = 0.0, 0
  for pc = 0, 11 do
    local w = weights[pc] or 0.0
    total_w = total_w + w
    if w > 0.08 then active_pcs = active_pcs + 1 end
  end
  if active_pcs < 2 or total_w <= 1e-5 then return nil end

  local norm = {}
  for pc = 0, 11 do norm[pc] = (weights[pc] or 0.0) / total_w end

  local best_score = -1e9
  local best_root, best_tmpl = nil, nil

  for root = 0, 11 do
    for _, tmpl in ipairs(CHORD_TEMPLATES) do
      local in_set = {}
      local covered, missing_penalty = 0.0, 0.0
      for _, iv in ipairs(tmpl.pcs) do
        local pc = (root + iv) % 12
        in_set[pc] = true
        local w = norm[pc]
        if w > 0.045 then
          covered = covered + w
        elseif tmpl.opt5 and iv == 7 then
          missing_penalty = missing_penalty + 0.03
        else
          missing_penalty = missing_penalty + 0.34
        end
      end
      local outside = 0.0
      for pc = 0, 11 do
        if not in_set[pc] and norm[pc] > 0.02 then
          outside = outside + norm[pc]
        end
      end
      local root_bonus = (bass_pc == root) and 0.16 or (in_set[bass_pc] and 0.04 or -0.10)
      local score = covered - 1.15 * outside - missing_penalty + root_bonus + tmpl.bias
      if score > best_score then
        best_score, best_root, best_tmpl = score, root, tmpl
      end
    end
  end

  if not best_root or best_score < 0.28 then return nil end
  local name = note_names[best_root + 1] .. best_tmpl.suffix
  if bass_pc and bass_pc ~= best_root and (norm[bass_pc] or 0) >= 0.10 then
    name = name .. "/" .. note_names[bass_pc + 1]
  end
  return name
end

-- ---------------------------------------------------------------------------------------------
-- Stamp / Clear Engine
-- ---------------------------------------------------------------------------------------------
local TEXT_TAG = " "

local function clear_umbra_stamps_on_take(item, take, hide_lane)
  local _, _, _, n_txt = reaper.MIDI_CountEvts(take)
  for idx = n_txt - 1, 0, -1 do
    local ok, _, _, _, typ, msg = reaper.MIDI_GetTextSysexEvt(take, idx, false, false, 0, 0, "")
    if ok and msg then
      if (typ == 1 and msg:sub(-1) == TEXT_TAG) or (typ == 15 and msg:find("^TRAC text ")) then
        reaper.MIDI_DeleteTextSysexEvt(take, idx)
      end
    end
  end

  local n_tm = reaper.GetNumTakeMarkers(take)
  for idx = n_tm - 1, 0, -1 do
    local pos, nm = reaper.GetTakeMarker(take, idx)
    if pos and pos >= 0 and nm and nm:sub(-1) == TEXT_TAG then
      reaper.DeleteTakeMarker(take, idx)
    end
  end

  if hide_lane and item then
    local ok, chunk = reaper.GetItemStateChunk(item, "", false)
    if ok and chunk and chunk:find("\nVELLANE 132 ") then
      local n_lanes = 0
      for _ in chunk:gmatch("\nVELLANE ") do n_lanes = n_lanes + 1 end
      if n_lanes > 1 then
        chunk = chunk:gsub("\nVELLANE 132 [^\r\n]+", "")
        reaper.SetItemStateChunk(item, chunk, false)
      end
    end
  end
end

local function ensure_text_events_lane(item)
  local ok, chunk = reaper.GetItemStateChunk(item, "", false)
  if not ok or not chunk or chunk:find("\nVELLANE 132 ") then return end
  if chunk:find("\nVELLANE ") then
    chunk = chunk:gsub("(\nVELLANE [^\r\n]+)", "\nVELLANE 132 34 0 0 1%1", 1)
  else
    chunk = chunk:gsub("(<SOURCE MIDI\r?\n)", "%1VELLANE 132 34 0 0 1\n", 1)
  end
  reaper.SetItemStateChunk(item, chunk, false)
end

local function stamp_take_chords(item, take)
  if not item or not take then return 0 end
  if not reaper.ValidatePtr2(0, item, "MediaItem*") or not reaper.ValidatePtr2(0, take, "MediaItem_Take*") then
    return 0
  end

  clear_umbra_stamps_on_take(item, take, false)

  local item_pos   = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
  local item_len   = reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
  local start_offs = reaper.GetMediaItemTakeInfo_Value(take, "D_STARTOFFS")
  local playrate   = math.max(0.05, reaper.GetMediaItemTakeInfo_Value(take, "D_PLAYRATE"))

  local _, n_notes = reaper.MIDI_CountEvts(take)
  if n_notes == 0 then
    reaper.MIDI_Sort(take)
    reaper.UpdateItemInProject(item)
    return 0
  end

  local notes, pc_hist = {}, {}
  for i = 0, n_notes - 1 do
    local ok, _, muted, ppq1, ppq2, _, pitch, vel = reaper.MIDI_GetNote(take, i)
    if ok and not muted and ppq2 > ppq1 then
      local t1 = reaper.MIDI_GetProjTimeFromPPQPos(take, ppq1)
      local t2 = reaper.MIDI_GetProjTimeFromPPQPos(take, ppq2)
      local q1 = reaper.TimeMap2_timeToQN(0, t1)
      local q2 = reaper.TimeMap2_timeToQN(0, t2)
      if q2 > q1 + 0.02 then
        notes[#notes + 1] = { q1 = q1, q2 = q2, pitch = pitch, vel = vel }
        local pc = pitch % 12
        pc_hist[pc] = (pc_hist[pc] or 0.0) + (q2 - q1)
      end
    end
  end
  if #notes == 0 then
    reaper.MIDI_Sort(take)
    reaper.UpdateItemInProject(item)
    return 0
  end

  local note_names = prefer_flats(pc_hist) and NAMES_FLAT or NAMES_SHARP
  local q_start = reaper.TimeMap2_timeToQN(0, item_pos)
  local q_end   = reaper.TimeMap2_timeToQN(0, item_pos + item_len)
  local step_qn = 1.0

  local acc_r, acc_g, acc_b = UI.accent_rgb()
  local marker_col = reaper.ColorToNative(acc_r, acc_g, acc_b) | 0x01000000

  local last_chord = nil
  local stamped = 0
  local q = math.floor(q_start / step_qn + 0.5) * step_qn

  while q < q_end - 0.05 do
    local w_end = math.min(q_end, q + step_qn)
    local active_n = {}
    local lowest_pitch = 999
    local bass_pc = nil

    for i = 1, #notes do
      local n = notes[i]
      local ov = math.min(w_end, n.q2) - math.max(q, n.q1)
      if ov > 0.08 then
        active_n[#active_n + 1] = { n = n, ov = ov }
        if (n.q2 - n.q1) >= 0.40 and n.pitch < lowest_pitch then
          lowest_pitch = n.pitch
          bass_pc = n.pitch % 12
        end
      end
    end

    table.sort(active_n, function(a, b) return a.n.pitch < b.n.pitch end)
    local weights = {}
    for idx, entry in ipairs(active_n) do
      local n   = entry.n
      local dur = n.q2 - n.q1
      local is_top_mel = (#active_n >= 4 and idx >= #active_n and (dur < 1.35 or (n.pitch - active_n[3].n.pitch) >= 9))
      local sustain_w  = is_top_mel and 0.12 or ((dur >= 0.85) and 1.45 or 0.65)
      local reg_w      = (n.pitch < 69) and 1.20 or 0.80
      local w = entry.ov * sustain_w * reg_w * (0.65 + 0.35 * (n.vel / 127.0))
      local pc = n.pitch % 12
      weights[pc] = (weights[pc] or 0.0) + w
    end

    local chord = identify_chord(weights, bass_pc, note_names)
    if chord and chord ~= last_chord then
      last_chord = chord
      local proj_t = reaper.TimeMap2_QNToTime(0, q)
      if proj_t >= item_pos - 0.001 and proj_t < item_pos + item_len - 0.01 then
        local ppq = reaper.MIDI_GetPPQPosFromProjTime(take, math.max(item_pos, proj_t))
        reaper.MIDI_InsertTextSysexEvt(take, false, false, ppq, 1, chord .. TEXT_TAG)
        reaper.MIDI_InsertTextSysexEvt(take, false, false, ppq, 15, "TRAC text " .. chord)
        local src_t = start_offs + math.max(0.0, proj_t - item_pos) * playrate
        reaper.SetTakeMarker(take, -1, chord .. TEXT_TAG, src_t, marker_col)
        stamped = stamped + 1
      end
    elseif not chord then
      last_chord = nil
    end

    q = q + step_qn
  end

  reaper.MIDI_Sort(take)
  local active_ed = reaper.MIDIEditor_GetActive()
  local ed_take   = active_ed and reaper.MIDIEditor_GetTake(active_ed) or nil
  if stamped > 0 then
    if ed_take == take then
      local add_lane = reaper.NamedCommandLookup("_BR_ME_CREATE_CC_LANE_LAST_CLICKED")
      local _, chunk = reaper.GetItemStateChunk(item, "", false)
      if not (chunk and chunk:find("\nVELLANE 132 ")) then
        if add_lane and add_lane > 0 then
          reaper.MIDIEditor_OnCommand(active_ed, add_lane)
        end
        reaper.MIDIEditor_OnCommand(active_ed, 40370) -- CC: Set CC lane to Text Events
      end
    else
      ensure_text_events_lane(item)
    end
  end
  reaper.UpdateItemInProject(item)
  return stamped
end

-- ---------------------------------------------------------------------------------------------
-- Toolbar LED Synchronization & Windowless Live Note-Change Watcher
-- ---------------------------------------------------------------------------------------------
local function set_toolbar_led(state_int)
  if reaper.file_exists(SELF_PATH) then
    for _, sec in ipairs({ 0, 32060 }) do
      local id = reaper.AddRemoveReaScript(true, sec, SELF_PATH, false)
      if id and id > 0 then
        reaper.SetToggleCommandState(sec, id, state_int)
        reaper.RefreshToolbar2(sec, id)
      end
    end
  end
end

local function collect_active_midi_targets()
  local targets, seen = {}, {}
  local ed = reaper.MIDIEditor_GetActive()
  if ed then
    local tk = reaper.MIDIEditor_GetTake(ed)
    if tk and reaper.ValidatePtr2(0, tk, "MediaItem_Take*") and reaper.TakeIsMIDI(tk) then
      targets[#targets + 1] = { item = reaper.GetMediaItemTake_Item(tk), take = tk }
      seen[tk] = true
    end
  end
  for i = 0, reaper.CountSelectedMediaItems(0) - 1 do
    local it = reaper.GetSelectedMediaItem(0, i)
    local tk = it and reaper.GetActiveTake(it)
    if tk and reaper.TakeIsMIDI(tk) and not seen[tk] then
      targets[#targets + 1] = { item = it, take = tk }
      seen[tk] = true
    end
  end
  return targets
end

-- Explicit "Clear Stamped Chords" command from Ctrl+K
if UMBRA_CHORD_CLEAR then
  reaper.SetExtState(UI.EXT_SECTION, "live_chords", "0", false)
  set_toolbar_led(0)
  local targets = collect_active_midi_targets()
  if #targets > 0 then
    reaper.Undo_BeginBlock()
    reaper.PreventUIRefresh(1)
    for _, t in ipairs(targets) do
      clear_umbra_stamps_on_take(t.item, t.take, true)
      reaper.MIDI_Sort(t.take)
      reaper.UpdateItemInProject(t.item)
    end
    reaper.PreventUIRefresh(-1)
    reaper.UpdateArrange()
    reaper.Undo_EndBlock("Umbra: Clear Stamped MIDI Chords", -1)
  end
  return
end

-- Toggle ON / OFF when invoked from the Piano Roll 'CHD' toolbar button or Ctrl+K
if reaper.GetExtState(UI.EXT_SECTION, "live_chords") == "1" then
  reaper.SetExtState(UI.EXT_SECTION, "live_chords", "0", false)
  set_toolbar_led(0)
  return
end

-- Turn ON Live Auto-Updating Chord Lane!
local my_token = tostring(reaper.time_precise())
reaper.SetExtState(UI.EXT_SECTION, "live_chords", "1", false)
reaper.SetExtState(UI.EXT_SECTION, "live_chords_tok", my_token, false)
set_toolbar_led(1)

local take_state = {} -- [guid] = { committed, pending, t_chg }

local function take_guid_key(take)
  local _, g = reaper.GetSetMediaItemTakeInfo_String(take, "GUID", "", false)
  return tostring(g or take)
end

-- Initial immediate stamp on currently active / selected MIDI clips
do
  local initial_targets = collect_active_midi_targets()
  if #initial_targets > 0 then
    reaper.Undo_BeginBlock()
    reaper.PreventUIRefresh(1)
    local total = 0
    for _, t in ipairs(initial_targets) do
      total = total + stamp_take_chords(t.item, t.take)
      local _, h = reaper.MIDI_GetHash(t.take, true, "")
      take_state[take_guid_key(t.take)] = { committed = h, pending = h, t_chg = 0 }
    end
    reaper.PreventUIRefresh(-1)
    reaper.UpdateArrange()
    reaper.Undo_EndBlock(string.format("Umbra: Enable Live Chord Lane (%d)", total), -1)
  end
end

local last_poll = 0.0

local function watch_notes_loop()
  if reaper.GetExtState(UI.EXT_SECTION, "live_chords") ~= "1"
     or reaper.GetExtState(UI.EXT_SECTION, "live_chords_tok") ~= my_token then
    return
  end

  local now = reaper.time_precise()
  if (now - last_poll) >= 0.14 then
    last_poll = now
    local tk, it = nil, nil
    local ed = reaper.MIDIEditor_GetActive()
    if ed then
      local etk = reaper.MIDIEditor_GetTake(ed)
      if etk and reaper.ValidatePtr2(0, etk, "MediaItem_Take*") and reaper.TakeIsMIDI(etk) then
        tk = etk
        it = reaper.GetMediaItemTake_Item(tk)
      end
    end
    if not tk then
      local sit = reaper.GetSelectedMediaItem(0, 0)
      local stk = sit and reaper.GetActiveTake(sit)
      if stk and reaper.TakeIsMIDI(stk) then tk, it = stk, sit end
    end

    if tk and it then
      local key = take_guid_key(tk)
      local ok, notes_hash = reaper.MIDI_GetHash(tk, true, "")
      if ok then
        local st = take_state[key]
        if not st then
          reaper.PreventUIRefresh(1)
          stamp_take_chords(it, tk)
          reaper.PreventUIRefresh(-1)
          reaper.UpdateArrange()
          local _, h2 = reaper.MIDI_GetHash(tk, true, "")
          take_state[key] = { committed = h2, pending = h2, t_chg = now }
        elseif notes_hash ~= st.committed then
          if notes_hash ~= st.pending then
            st.pending = notes_hash
            st.t_chg   = now
          elseif (now - st.t_chg) >= 0.20 then
            reaper.PreventUIRefresh(1)
            stamp_take_chords(it, tk)
            reaper.PreventUIRefresh(-1)
            reaper.UpdateArrange()
            local _, h2 = reaper.MIDI_GetHash(tk, true, "")
            st.committed = h2
            st.pending   = h2
          end
        else
          st.pending = notes_hash
        end
      end
    end
  end

  reaper.defer(watch_notes_loop)
end

reaper.atexit(function()
  if reaper.GetExtState(UI.EXT_SECTION, "live_chords_tok") == my_token then
    reaper.SetExtState(UI.EXT_SECTION, "live_chords", "0", false)
    set_toolbar_led(0)
  end
end)

reaper.defer(watch_notes_loop)
