-- umbra_clips.lua
-- Loudness lines and waveforms drawn on clips (Playlist items), for Umbra Track Overlay.
-- No plugins are added to tracks: everything comes from REAPER's own data.
--   Audio clips: loudness is measured exactly from the clip's own audio, in the background
--   (ITU-R BS.1770-4 K-weighting; before track FX).
--   Instrument (MIDI) clips: their waveform and loudness are recorded from REAPER's track meters while
--   the song plays (after the instrument and FX), kept on disk per project, and cleared when a clip
--   changes (notes, position, length, rate, mute). The loudness is exact when the track's meter is set
--   to show loudness (LUFS); otherwise it is estimated from the peak meter, and marked as an estimate.

local C = {}

local BUCKET = 0.02                 -- recording resolution in seconds
local BLOCK = 0.1                   -- loudness block of analysed audio clips (s)
local ANALYSIS_RATE = 24000         -- sample rate audio clips are analysed at
local CHUNK = 0.25                  -- seconds of audio read per analysis step
local LUFS_FLOOR, LUFS_TOP = -48.0, 0.0 -- loudness range mapped to the clip's height
local WINDOW_BLOCKS = { M = 4, S = 30 } -- 400 ms momentary, 3 s short-term
local STEP = 2                      -- screen pixels per drawn column
-- Peak-meter loudness estimate: mean square of the meter's peaks, averaged over the window, then
-- corrected by this many dB (measured against REAPER's own LUFS meter on typical mix material)
local EST_OFFSET_DB = -8.5

-- Recorded instrument audio, per track GUID:
--   b[bucket] = packed (peak_q + loud_q * 256 + exact * 65536), bucket = floor(song time / BUCKET)
--   cols      = per-column drawing cache for the current zoom (cleared where new data arrives)
local rec = {}
local item_keys = {}   -- item GUID -> { key, pos, len }
local dirty = false
local proj_file = nil
local rec_pos = nil    -- song position recorded up to, while playing

-- Analysed audio clips: take GUID -> { key, ms = {block mean squares}, done, cols }
local audio = {}
local queue = {}
local job = nil

-- Live level of every track, from REAPER's meters: track -> { db, exact, peak }
C.level = {}
local est_ms = {}      -- track -> averaged mean square of the peak meter (for the estimate)

-- ---------------------------------------------------------------------------------------------
-- Quantisation (recordings are kept compact in memory and on disk)
-- ---------------------------------------------------------------------------------------------
local function q_peak(v)
  if v > 1.0 then v = 1.0 elseif v < 0.0 then v = 0.0 end
  return math.floor(v * 255 + 0.5)
end

local function q_loud(db) -- -90..+6 dB in 0.4 dB steps; 0 = silence / none
  if not db or db <= -90 then return 0 end
  local q = math.floor((db + 90.0) * 2.5 + 0.5)
  if q < 1 then return 1 elseif q > 240 then return 240 end
  return q
end

local function dq_loud(q)
  if q == 0 then return nil end
  return q / 2.5 - 90.0
end

local function to_lufs(mean_square)
  if mean_square <= 1e-12 then return nil end
  return -0.691 + 10.0 * math.log(mean_square, 10)
end

-- ---------------------------------------------------------------------------------------------
-- Track levels from REAPER's meters
-- ---------------------------------------------------------------------------------------------
local LOUDNESS_MODES = { [12] = true, [16] = true, [20] = true } -- I_VUMODE & 30: LUFS-M, LUFS-S max, LUFS-S

function C.meter_shows_loudness(tr)
  local mode = math.floor(reaper.GetMediaTrackInfo_Value(tr, "I_VUMODE")) & 30
  return LOUDNESS_MODES[mode] == true
end

-- Sets every track's meter to show loudness (LUFS-M or LUFS-S), or back to peaks
function C.set_loudness_meters(on, lufs_mode)
  local want = on and ((lufs_mode == "S") and 20 or 12) or 0
  for i = 0, reaper.CountTracks(0) - 1 do
    local tr = reaper.GetTrack(0, i)
    local cur = math.floor(reaper.GetMediaTrackInfo_Value(tr, "I_VUMODE"))
    local mode = cur & 30
    if (on and mode ~= want) or (not on and LOUDNESS_MODES[mode]) then
      reaper.SetMediaTrackInfo_Value(tr, "I_VUMODE", (cur & ~30) | want)
    end
  end
end

-- Reads every track's meter once per frame (dt = seconds since the last frame)
function C.meter_tick(dt, lufs_mode)
  local tau = (lufs_mode == "S") and 1.5 or 0.2
  local a = 1.0 - math.exp(-math.max(0.0, dt) / tau)
  local seen = {}
  for i = 0, reaper.CountTracks(0) - 1 do
    local tr = reaper.GetTrack(0, i)
    seen[tr] = true
    local pk = math.max(reaper.Track_GetPeakInfo(tr, 0), reaper.Track_GetPeakInfo(tr, 1))
    local m = est_ms[tr] or 0.0
    m = m + a * (pk * pk - m)
    est_ms[tr] = m
    local db, exact
    if C.meter_shows_loudness(tr) then
      local v = reaper.Track_GetPeakInfo(tr, 1024)
      db, exact = (v > 1e-6) and 20.0 * math.log(v, 10) or -120.0, true
    else
      db, exact = (m > 1e-12) and (10.0 * math.log(m, 10) + EST_OFFSET_DB) or -120.0, false
    end
    C.level[tr] = { db = db, exact = exact, peak = pk }
  end
  for tr in pairs(est_ms) do
    if not seen[tr] then est_ms[tr], C.level[tr] = nil, nil end
  end
end

-- ---------------------------------------------------------------------------------------------
-- Recorded instrument data
-- ---------------------------------------------------------------------------------------------
local function track_rec(guid)
  local r = rec[guid]
  if not r then
    r = { b = {} }
    rec[guid] = r
  end
  return r
end

local function put_bucket(r, bucket, peak, db, exact)
  r.b[bucket] = q_peak(peak) + q_loud(db) * 256 + (exact and 65536 or 0)
  if r.cols then r.cols[math.floor(bucket * BUCKET * r.czoom / STEP)] = nil end
end

local function clear_range(r, t0, t1)
  for b = math.floor(t0 / BUCKET), math.floor(t1 / BUCKET) do r.b[b] = nil end
  r.cols, r.czoom = nil, nil
end

-- Records the instrument tracks' current meter levels for the song time played since the last call
function C.record(instrument, playing)
  if not playing then
    rec_pos = nil
    return
  end
  local pos = reaper.GetPlayPosition()
  if rec_pos and pos > rec_pos and pos - rec_pos < 0.3 then
    local b0, b1 = math.floor(rec_pos / BUCKET), math.floor(pos / BUCKET) - 1
    if b1 >= b0 then
      for tr in pairs(instrument) do
        local lv = C.level[tr]
        if lv then
          local r = track_rec(reaper.GetTrackGUID(tr))
          for b = b0, b1 do put_bucket(r, b, lv.peak, lv.db, lv.exact) end
        end
      end
      dirty = true
      rec_pos = (b1 + 1) * BUCKET
    end
  else
    rec_pos = pos
  end
end

-- Tracks that have instrument (MIDI) clips
function C.instrument_tracks()
  local set = {}
  for i = 0, reaper.CountTracks(0) - 1 do
    local tr = reaper.GetTrack(0, i)
    for j = 0, reaper.CountTrackMediaItems(tr) - 1 do
      local tk = reaper.GetActiveTake(reaper.GetTrackMediaItem(tr, j))
      if tk and reaper.TakeIsMIDI(tk) then
        set[tr] = true
        break
      end
    end
  end
  return set
end

-- Clears the recording under any instrument clip whose content changed since it was recorded
function C.check_items(instrument)
  for tr in pairs(instrument) do
    local r = rec[reaper.GetTrackGUID(tr)]
    for j = 0, reaper.CountTrackMediaItems(tr) - 1 do
      local it = reaper.GetTrackMediaItem(tr, j)
      local tk = reaper.GetActiveTake(it)
      if tk and reaper.TakeIsMIDI(tk) then
        local pos = reaper.GetMediaItemInfo_Value(it, "D_POSITION")
        local len = reaper.GetMediaItemInfo_Value(it, "D_LENGTH")
        local _, hash = reaper.MIDI_GetHash(tk, false, "")
        local key = string.format("%s|%.4f|%.4f|%.5f|%.5f|%d", hash, pos, len,
          reaper.GetMediaItemTakeInfo_Value(tk, "D_PLAYRATE"),
          reaper.GetMediaItemTakeInfo_Value(tk, "D_STARTOFFS"),
          math.floor(reaper.GetMediaItemInfo_Value(it, "B_MUTE")))
        local _, ig = reaper.GetSetMediaItemInfo_String(it, "GUID", "", false)
        local old = item_keys[ig]
        if not old or old.key ~= key then
          if old and r then
            clear_range(r, old.pos, old.pos + old.len)
            clear_range(r, pos, pos + len)
            dirty = true
          end
          item_keys[ig] = { key = key, pos = pos, len = len }
        end
      end
    end
  end
end

-- ---------------------------------------------------------------------------------------------
-- Audio clip analysis (ITU-R BS.1770-4 K-weighting, 100 ms blocks), a little per frame
-- ---------------------------------------------------------------------------------------------
local function k_coeffs(sr)
  local f0, G, Q = 1681.974450955533, 3.999843853973347, 0.7071752369554196
  local K = math.tan(math.pi * f0 / sr)
  local Vh = 10.0 ^ (G / 20.0)
  local Vb = Vh ^ 0.4996667741545416
  local a0 = 1.0 + K / Q + K * K
  local pre = { (Vh + Vb * K / Q + K * K) / a0, 2.0 * (K * K - Vh) / a0, (Vh - Vb * K / Q + K * K) / a0,
                2.0 * (K * K - 1.0) / a0, (1.0 - K / Q + K * K) / a0 }
  local fh, Qh = 38.13547087602444, 0.5003270373238773
  local Kh = math.tan(math.pi * fh / sr)
  local a0h = 1.0 + Kh / Qh + Kh * Kh
  local rlb = { 1.0 / a0h, -2.0 / a0h, 1.0 / a0h, 2.0 * (Kh * Kh - 1.0) / a0h, (1.0 - Kh / Qh + Kh * Kh) / a0h }
  return pre, rlb
end

local PRE, RLB = k_coeffs(ANALYSIS_RATE)

local function audio_key(item, take)
  local src = reaper.GetMediaItemTake_Source(take)
  local fn = src and reaper.GetMediaSourceFileName(src, "") or ""
  return string.format("%s|%.5f|%.5f|%.5f|%.3f", fn,
    reaper.GetMediaItemTakeInfo_Value(take, "D_STARTOFFS"),
    reaper.GetMediaItemInfo_Value(item, "D_LENGTH"),
    reaper.GetMediaItemTakeInfo_Value(take, "D_PLAYRATE"),
    reaper.GetMediaItemTakeInfo_Value(take, "D_PITCH"))
end

-- Finds audio clips that are new or changed and queues them for analysis
function C.scan_audio()
  local seen = {}
  for i = 0, reaper.CountMediaItems(0) - 1 do
    local it = reaper.GetMediaItem(0, i)
    local tk = reaper.GetActiveTake(it)
    if tk and not reaper.TakeIsMIDI(tk) then
      local g = reaper.BR_GetMediaItemTakeGUID and reaper.BR_GetMediaItemTakeGUID(tk)
        or select(2, reaper.GetSetMediaItemTakeInfo_String(tk, "GUID", "", false))
      seen[g] = true
      local key = audio_key(it, tk)
      local e = audio[g]
      if not e or e.key ~= key then
        audio[g] = { key = key, ms = {}, done = false }
        queue[#queue + 1] = { guid = g, take = tk, item = it }
      end
    end
  end
  for g in pairs(audio) do
    if not seen[g] then audio[g] = nil end
  end
end

local function finish_job()
  if job.acc then reaper.DestroyAudioAccessor(job.acc) end
  if job.entry then job.entry.done = true end
  job = nil
end

local function start_job()
  while #queue > 0 do
    local q = table.remove(queue, 1)
    local e = audio[q.guid]
    if e and not e.done and reaper.ValidatePtr2(0, q.take, "MediaItem_Take*") then
      local src = reaper.GetMediaItemTake_Source(q.take)
      local nch = math.max(1, math.min(2, reaper.GetMediaSourceNumChannels(src)))
      local acc = reaper.CreateTakeAudioAccessor(q.take)
      local t0 = reaper.GetAudioAccessorStartTime(acc)
      local t1 = reaper.GetAudioAccessorEndTime(acc)
      local n = math.floor(CHUNK * ANALYSIS_RATE)
      job = {
        entry = e, take = q.take, acc = acc, nch = nch, t = t0, t_end = t1, n = n,
        buf = reaper.new_array(n * nch),
        blk_len = math.floor(BLOCK * ANALYSIS_RATE), acc_l = 0.0, acc_r = 0.0, cnt = 0,
        -- filter state: pre-filter z1, z2 and RLB z1, z2 for each channel
        pl1 = 0.0, pl2 = 0.0, rl1 = 0.0, rl2 = 0.0, pr1 = 0.0, pr2 = 0.0, rr1 = 0.0, rr2 = 0.0,
      }
      return true
    end
  end
  return false
end

-- Analyses queued audio clips until the deadline (reaper.time_precise() value)
function C.analysis_step(deadline)
  if not job and not start_job() then return end
  local pb0, pb1, pb2, pa1, pa2 = PRE[1], PRE[2], PRE[3], PRE[4], PRE[5]
  local rb0, rb1, rb2, ra1, ra2 = RLB[1], RLB[2], RLB[3], RLB[4], RLB[5]
  while job and reaper.time_precise() < deadline do
    if not reaper.ValidatePtr2(0, job.take, "MediaItem_Take*") then
      job.entry = nil
      finish_job()
    elseif job.t >= job.t_end then
      finish_job()
    else
      local nch, n = job.nch, job.n
      job.buf.clear()
      reaper.GetAudioAccessorSamples(job.acc, ANALYSIS_RATE, nch, job.t, n, job.buf)
      local d = job.buf.table()
      local pl1, pl2, rl1, rl2 = job.pl1, job.pl2, job.rl1, job.rl2
      local pr1, pr2, rr1, rr2 = job.pr1, job.pr2, job.rr1, job.rr2
      local acc_l, acc_r, cnt, blk_len = job.acc_l, job.acc_r, job.cnt, job.blk_len
      local ms = job.entry.ms
      local frames = math.min(n, math.floor((job.t_end - job.t) * ANALYSIS_RATE + 0.5))
      for i = 0, frames - 1 do
        local x = d[i * nch + 1]
        local y = pb0 * x + pl1
        pl1 = pb1 * x - pa1 * y + pl2
        pl2 = pb2 * x - pa2 * y
        local z = rb0 * y + rl1
        rl1 = rb1 * y - ra1 * z + rl2
        rl2 = rb2 * y - ra2 * z
        acc_l = acc_l + z * z
        if nch == 2 then
          x = d[i * 2 + 2]
          y = pb0 * x + pr1
          pr1 = pb1 * x - pa1 * y + pr2
          pr2 = pb2 * x - pa2 * y
          z = rb0 * y + rr1
          rr1 = rb1 * y - ra1 * z + rr2
          rr2 = rb2 * y - ra2 * z
          acc_r = acc_r + z * z
        end
        cnt = cnt + 1
        if cnt == blk_len then
          ms[#ms + 1] = (acc_l + acc_r) / blk_len
          acc_l, acc_r, cnt = 0.0, 0.0, 0
        end
      end
      job.pl1, job.pl2, job.rl1, job.rl2 = pl1, pl2, rl1, rl2
      job.pr1, job.pr2, job.rr1, job.rr2 = pr1, pr2, rr1, rr2
      job.acc_l, job.acc_r, job.cnt = acc_l, acc_r, cnt
      job.t = job.t + n / ANALYSIS_RATE
      job.entry.cols = nil
    end
    if not job then start_job() end
  end
end

-- ---------------------------------------------------------------------------------------------
-- Saved recordings (one file per project, in REAPER's resource folder under Umbra/recorded)
-- ---------------------------------------------------------------------------------------------
local MAGIC = "UMBRAREC2"

local function cache_path(projfn)
  if not projfn or projfn == "" then return nil end
  local h = 5381
  for i = 1, #projfn do h = (h * 33 + projfn:byte(i)) % 4294967296 end
  local name = (projfn:match("([^/\\]+)$") or "project"):gsub("[^%w%-_%.]", "_")
  local dir = reaper.GetResourcePath() .. "/Umbra/recorded"
  reaper.RecursiveCreateDirectory(dir, 0)
  return string.format("%s/%s-%08x.bin", dir, name, h)
end

local function save_to(projfn)
  local path = cache_path(projfn)
  if not path then return end
  local parts, ntr = {}, 0
  for guid, r in pairs(rec) do
    local bs, nb = {}, 0
    for b, p in pairs(r.b) do
      nb = nb + 1
      bs[nb] = string.pack("<i4I4", b, p)
    end
    if nb > 0 then
      ntr = ntr + 1
      parts[#parts + 1] = string.pack("<s2I4", guid, nb) .. table.concat(bs)
    end
  end
  local items, ni = {}, 0
  for ig, k in pairs(item_keys) do
    ni = ni + 1
    items[ni] = string.pack("<s2s2dd", ig, k.key, k.pos, k.len)
  end
  local f = io.open(path, "wb")
  if not f then return end
  f:write(MAGIC, string.pack("<I4", ntr), table.concat(parts), string.pack("<I4", ni), table.concat(items))
  f:close()
end

local function load_from(projfn)
  rec, item_keys = {}, {}
  local path = cache_path(projfn)
  local f = path and io.open(path, "rb")
  if not f then return end
  local d = f:read("a")
  f:close()
  if d:sub(1, #MAGIC) ~= MAGIC then return end
  local ok = pcall(function()
    local pos = #MAGIC + 1
    local ntr
    ntr, pos = string.unpack("<I4", d, pos)
    for _ = 1, ntr do
      local guid, nb
      guid, nb, pos = string.unpack("<s2I4", d, pos)
      local r = track_rec(guid)
      for _ = 1, nb do
        local b, p
        b, p, pos = string.unpack("<i4I4", d, pos)
        r.b[b] = p
      end
    end
    local ni
    ni, pos = string.unpack("<I4", d, pos)
    for _ = 1, ni do
      local ig, key, ip, il
      ig, key, ip, il, pos = string.unpack("<s2s2dd", d, pos)
      item_keys[ig] = { key = key, pos = ip, len = il }
    end
  end)
  if not ok then rec, item_keys = {}, {} end
end

-- Follows the open project: saves the previous project's recordings and loads this one's
function C.follow_project()
  local _, fn = reaper.EnumProjects(-1)
  fn = fn or ""
  if fn ~= proj_file then
    if proj_file and dirty then save_to(proj_file) end
    proj_file = fn
    load_from(fn)
    dirty = false
  end
end

function C.save()
  if dirty and proj_file then
    save_to(proj_file)
    dirty = false
  end
end

function C.clear_recordings()
  rec, item_keys = {}, {}
  local path = cache_path(proj_file)
  if path then os.remove(path) end
  dirty = false
end

-- ---------------------------------------------------------------------------------------------
-- Drawing
-- ---------------------------------------------------------------------------------------------
local function lufs_y(l, y1, y2)
  local f = (l - LUFS_FLOOR) / (LUFS_TOP - LUFS_FLOOR)
  if f < 0 then f = 0 elseif f > 1 then f = 1 end
  return y2 - f * (y2 - y1)
end

-- Loudness at clip time t from an analysed audio clip, or nil
local function audio_lufs(e, t, nblk)
  local k = math.floor(t / BLOCK) + 1
  local sum, n = 0.0, 0
  for kb = k - nblk + 1, k do
    local v = e.ms[kb]
    if v then
      sum = sum + v
      n = n + 1
    end
  end
  if n * 2 < nblk then return nil end
  return to_lufs(sum / n)
end

-- Draws runs of points (nil values break the line) with a dark halo underneath
local function draw_line(ImGui, dl, xs, ys, count, col)
  local i = 1
  while i <= count do
    while i <= count and not ys[i] do i = i + 1 end
    local j = i
    while j <= count and ys[j] do j = j + 1 end
    if j - i >= 2 then
      local pts = reaper.new_array((j - i) * 2)
      local p = 1
      for k = i, j - 1 do
        pts[p], pts[p + 1] = xs[k], ys[k]
        p = p + 2
      end
      ImGui.DrawList_AddPolyline(dl, pts, 0x00000070, 0, 3.2)
      ImGui.DrawList_AddPolyline(dl, pts, col, 0, 1.6)
    end
    i = j
  end
end

local LINE_COL = 0xF6F8FBEE
local WAVE_COL = 0x14161B90

local function draw_recorded(ImGui, dl, r, view, pos, len, x1, x2, y1, y2, opts)
  local zoom = view.zoom
  if r.czoom ~= zoom then r.cols, r.czoom = {}, zoom end
  local cols = r.cols
  local c0 = math.max(math.floor(((x1 - view.x1) / zoom + view.t0) * zoom / STEP), math.floor(pos * zoom / STEP))
  local c1 = math.min(math.floor(((x2 - view.x1) / zoom + view.t0) * zoom / STEP), math.floor((pos + len) * zoom / STEP))
  local mid, amp = (y1 + y2) * 0.5, (y2 - y1) * 0.46
  local xs, ys, cnt = {}, {}, 0
  for c = c0, c1 do
    local cell = cols[c]
    if cell == nil then
      local t0 = c * STEP / zoom
      local t1 = (c + 1) * STEP / zoom
      local pk, lsum, ln = -1.0, 0.0, 0
      local b0 = math.floor(t0 / BUCKET)
      for b = b0, math.max(b0, math.floor(t1 / BUCKET) - 1) do
        local p = r.b[b]
        if p then
          local v = (p % 256) / 255
          if v > pk then pk = v end
          local l = dq_loud((p // 256) % 256)
          if l then
            lsum = lsum + l
            ln = ln + 1
          end
        end
      end
      cell = (pk >= 0) and { pk, ln > 0 and lsum / ln or false } or false
      cols[c] = cell
    end
    cnt = cnt + 1
    xs[cnt] = view.x1 + ((c + 0.5) * STEP / zoom - view.t0) * zoom
    if cell then
      if opts.clip_wave and cell[1] > 0.002 then
        local h = cell[1] ^ 0.8 * amp
        ImGui.DrawList_AddLine(dl, xs[cnt], mid - h, xs[cnt], mid + h, WAVE_COL, STEP)
      end
      ys[cnt] = (opts.clip_lufs and cell[2]) and lufs_y(cell[2], y1, y2) or nil
    end
  end
  if opts.clip_lufs then draw_line(ImGui, dl, xs, ys, cnt, LINE_COL) end
end

local function draw_audio(ImGui, dl, e, view, pos, len, x1, x2, y1, y2, gain_db, opts)
  if not opts.clip_lufs or #e.ms == 0 then return end
  local zoom = view.zoom
  if e.czoom ~= zoom or e.cn ~= #e.ms or e.cmode ~= opts.lufs_mode then
    e.cols, e.czoom, e.cn, e.cmode = {}, zoom, #e.ms, opts.lufs_mode
  end
  local nblk = WINDOW_BLOCKS[opts.lufs_mode] or WINDOW_BLOCKS.M
  local c0 = math.max(math.floor(((x1 - view.x1) / zoom + view.t0) * zoom / STEP), math.floor(pos * zoom / STEP))
  local c1 = math.min(math.floor(((x2 - view.x1) / zoom + view.t0) * zoom / STEP), math.floor((pos + len) * zoom / STEP))
  local xs, ys, cnt = {}, {}, 0
  for c = c0, c1, 2 do
    local tc = (c + 0.5) * STEP / zoom
    local l = e.cols[c]
    if l == nil then
      l = audio_lufs(e, tc - pos, nblk) or false
      e.cols[c] = l
    end
    cnt = cnt + 1
    xs[cnt] = view.x1 + (tc - view.t0) * zoom
    ys[cnt] = l and lufs_y(l + gain_db, y1, y2) or nil
  end
  draw_line(ImGui, dl, xs, ys, cnt, LINE_COL)
end

-- Draws loudness lines (and recorded waveforms) on the visible clips of one track.
-- view = { t0 = song time at x1, zoom = pixels per second, x1, x2 }; lane_top = the track's top y
function C.draw_track(ImGui, dl, tr, view, lane_top, clip_y1, clip_y2, opts)
  local t_end = view.t0 + (view.x2 - view.x1) / view.zoom
  local r = rec[reaper.GetTrackGUID(tr)]
  for i = 0, reaper.CountTrackMediaItems(tr) - 1 do
    local it = reaper.GetTrackMediaItem(tr, i)
    local pos = reaper.GetMediaItemInfo_Value(it, "D_POSITION")
    if pos >= t_end then break end
    local len = reaper.GetMediaItemInfo_Value(it, "D_LENGTH")
    if pos + len > view.t0 then
      local iy = lane_top + reaper.GetMediaItemInfo_Value(it, "I_LASTY")
      local ih = reaper.GetMediaItemInfo_Value(it, "I_LASTH")
      local ix1 = view.x1 + (pos - view.t0) * view.zoom
      local ix2 = ix1 + len * view.zoom
      local cx1, cx2 = math.max(ix1, view.x1), math.min(ix2, view.x2)
      local cy1, cy2 = math.max(iy, clip_y1), math.min(iy + ih, clip_y2)
      local tk = reaper.GetActiveTake(it)
      if tk and ih >= 16 and cx2 - cx1 >= 3 and cy2 - cy1 >= 6 then
        -- Leave the clip's name band at the top free
        local y1 = iy + math.min(15, ih * 0.28)
        local y2 = iy + ih - 2
        ImGui.DrawList_PushClipRect(dl, cx1, cy1, cx2, cy2, true)
        if reaper.TakeIsMIDI(tk) then
          if r then draw_recorded(ImGui, dl, r, view, pos, len, cx1, cx2, y1, y2, opts) end
        else
          local g = reaper.BR_GetMediaItemTakeGUID and reaper.BR_GetMediaItemTakeGUID(tk)
            or select(2, reaper.GetSetMediaItemTakeInfo_String(tk, "GUID", "", false))
          local e = audio[g]
          if e then
            local vol = reaper.GetMediaItemInfo_Value(it, "D_VOL") * reaper.GetMediaItemTakeInfo_Value(tk, "D_VOL")
            local gain_db = vol > 1e-6 and 20.0 * math.log(math.abs(vol), 10) or -120.0
            draw_audio(ImGui, dl, e, view, pos, len, cx1, cx2, y1, y2, gain_db, opts)
          end
        end
        ImGui.DrawList_PopClipRect(dl)
      end
    end
  end
end

return C
