-- Umbra Setup.lua
-- Cross-platform installer for Umbra (Windows, macOS, Linux).
-- Run inside REAPER: Actions > Show action list > New action > Load ReaScript... -> Umbra Setup.lua

local TITLE = "Umbra Setup"
local HERE = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)[/\\]") or "."
local RES = reaper.GetResourcePath()
local OS = reaper.GetOS()
local IS_WIN = OS:find("Win") ~= nil
local IS_MAC = (OS:find("OSX") or OS:find("macOS")) ~= nil
local MOD = IS_MAC and "Cmd" or "Ctrl"

local function read_bin(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local d = f:read("a")
  f:close()
  return d
end

local function write_bin(path, data)
  local f, err = io.open(path, "wb")
  if not f then return false, tostring(err) end
  local ok, werr = f:write(data)
  f:close()
  if not ok then return false, tostring(werr) end
  return true
end

local function copy_file(src, dst)
  local d = read_bin(src)
  if not d then return false, "Missing file: " .. src end
  return write_bin(dst, d)
end

-- Preserve the user's pre-Umbra config file once (never overwrite an existing .umbra.bak on reinstall)
local function backup_once(path)
  local bak = path .. ".umbra.bak"
  if reaper.file_exists(path) and not reaper.file_exists(bak) then
    copy_file(path, bak)
  end
end

local function copy_tree(src, dst)
  reaper.RecursiveCreateDirectory(dst, 0)
  reaper.EnumerateFiles(src, -1)
  local i = 0
  while true do
    local fn = reaper.EnumerateFiles(src, i)
    if not fn then break end
    copy_file(src .. "/" .. fn, dst .. "/" .. fn)
    i = i + 1
  end
  reaper.EnumerateSubdirectories(src, -1)
  i = 0
  while true do
    local sub = reaper.EnumerateSubdirectories(src, i)
    if not sub then break end
    copy_tree(src .. "/" .. sub, dst .. "/" .. sub)
    i = i + 1
  end
end

local done = {}

-- 1. Install the Umbra theme as a folder theme (Umbra.ReaperTheme + Umbra/), so accent colors can be switched
local themes = RES .. "/ColorThemes"
copy_tree(HERE .. "/dist/ColorThemes/Umbra", themes .. "/Umbra")
local ok_theme, err_t = copy_file(HERE .. "/dist/ColorThemes/Umbra.ReaperTheme", themes .. "/Umbra.ReaperTheme")
os.remove(themes .. "/Umbra.ReaperThemeZip") -- remove older single-file Umbra build if present
if ok_theme then
  reaper.OpenColorThemeFile(themes .. "/Umbra.ReaperTheme")
  done[#done + 1] = "- Installed and loaded the Umbra theme"
else
  done[#done + 1] = "- Could not copy theme: " .. tostring(err_t)
end

-- 2. Install bundled SIL OFL fonts (IBM Plex Sans + Fira Mono) into REAPER/Fonts and OS user font folder.
--    On Windows, loaded font files may be locked by the OS during a reinstall; skip locked files cleanly.
local font_files = {"IBMPlexSans.ttf", "FiraMono-Regular.otf", "FiraMono-Medium.otf", "FiraMono-Bold.otf", "OFL-ATTRIBUTION.txt"}
reaper.RecursiveCreateDirectory(RES .. "/Fonts", 0)
for _, fn in ipairs(font_files) do
  local dst = RES .. "/Fonts/" .. fn
  local ok_f = copy_file(HERE .. "/fonts/" .. fn, dst)
  if not ok_f and not reaper.file_exists(dst) then
    done[#done + 1] = "- Could not copy font: " .. fn
  end
end
local home_dir = os.getenv("HOME")
if home_dir and home_dir ~= "" and not IS_WIN then
  local usr_fonts = IS_MAC and (home_dir .. "/Library/Fonts") or (home_dir .. "/.local/share/fonts/Umbra")
  reaper.RecursiveCreateDirectory(usr_fonts, 0)
  for _, fn in ipairs(font_files) do
    if not fn:find("%.txt$") then copy_file(HERE .. "/fonts/" .. fn, usr_fonts .. "/" .. fn) end
  end
  done[#done + 1] = "- Installed IBM Plex Sans and Fira Mono fonts"
elseif IS_WIN then
  done[#done + 1] = "- Copied fonts to REAPER/Fonts (on Windows, also select the 4 font files in Umbra's fonts/ folder -> right-click -> Install)"
end

-- 3. On Linux, install the matching native UI theme (menus, FX browser, dialogs), backing up any existing one
if not IS_WIN and not IS_MAC then
  local swell_dst = RES .. "/libSwell-user.colortheme"
  backup_once(swell_dst)
  if copy_file(HERE .. "/dist/libSwell-user.colortheme", swell_dst) then
    done[#done + 1] = "- Installed Linux menu/dialog theme (libSwell-user.colortheme)"
  end
end

-- 4. Install Umbra Scripts in Scripts/Umbra/ + a 1-line forwarding stub in Scripts/Cockos/Umbra Settings.lua
reaper.RecursiveCreateDirectory(RES .. "/Scripts/Umbra", 0)
reaper.RecursiveCreateDirectory(RES .. "/Scripts/Cockos", 0)
for _, fn in ipairs({"umbra_ui.lua", "umbra_clips.lua", "Umbra Settings.lua", "Umbra Track Overlay.lua", "Umbra Command Palette.lua"}) do
  copy_file(HERE .. "/scripts/" .. fn, RES .. "/Scripts/Umbra/" .. fn)
end
os.remove(RES .. "/Scripts/Cockos/umbra_ui.lua") -- clean up older duplicate if present
write_bin(
  RES .. "/Scripts/Cockos/Umbra Settings.lua",
  "-- Forwarding stub for REAPER's theme adjuster_script hook\ndofile(reaper.GetResourcePath() .. \"/Scripts/Umbra/Umbra Settings.lua\")\n"
)

-- Register actions in REAPER's Action List
reaper.AddRemoveReaScript(true, 0, RES .. "/Scripts/Umbra/Umbra Settings.lua", false)
local ov_cmd       = reaper.AddRemoveReaScript(true, 0, RES .. "/Scripts/Umbra/Umbra Track Overlay.lua", false)
local cmd_pal_main = reaper.AddRemoveReaScript(true, 0, RES .. "/Scripts/Umbra/Umbra Command Palette.lua", false)
local cmd_pal_midi = reaper.AddRemoveReaScript(true, 32060, RES .. "/Scripts/Umbra/Umbra Command Palette.lua", true)
done[#done + 1] = "- Installed Umbra Settings, Track Overlay, and Command Palette actions"

-- Keep the accent color chosen in Umbra Settings when reinstalling or updating
local accent = reaper.GetExtState("Umbra_Theme", "accent")
if accent ~= "" and accent ~= "blue" then
  local UI = dofile(RES .. "/Scripts/Umbra/umbra_ui.lua")
  if UI.apply_accent(accent) then
    done[#done + 1] = "- Re-applied your accent color (" .. accent .. ")"
  end
end

-- 5. Enable Inline FX Inserts, Inline Sends, '+' Add Slots on TCP, and Compact 40 px Top Ruler
for _, act in ipairs({40302, 40677, 40147}) do
  if reaper.GetToggleCommandState(act) == 0 then
    reaper.Main_OnCommand(act, 0)
  end
end
if reaper.APIExists("SNM_GetIntConfigVar") and reaper.APIExists("SNM_SetIntConfigVar") then
  local rl = reaper.SNM_GetIntConfigVar("rulerlayout", 2048)
  reaper.SNM_SetIntConfigVar("rulerlayout", rl | 0x4000 | 0x8000) -- allow compact 40px ruler & collapse empty ruler lanes
end
if reaper.GetToggleCommandState(43716) == 0 then reaper.Main_OnCommand(43716, 0) end
reaper.GetSetProjectInfo(0, "RULER_HEIGHT", 40, true)
reaper.Main_OnCommand(42321, 0)
done[#done + 1] = "- Enabled inline FX/Sends on tracks and compact 40 px top ruler"

-- Set terminate-on-reinvoke flag (256) on Command Palette & Overlay so re-triggering toggles cleanly without popup dialog
local rs_ov   = ov_cmd and reaper.ReverseNamedCommandLookup(ov_cmd)
local rs_main = cmd_pal_main and reaper.ReverseNamedCommandLookup(cmd_pal_main)
local rs_midi = cmd_pal_midi and reaper.ReverseNamedCommandLookup(cmd_pal_midi)
local kb_path = RES .. "/reaper-kb.ini"
local kb = read_bin(kb_path) or ""
for _, rs in ipairs({rs_ov, rs_main, rs_midi}) do
  if rs then
    kb = kb:gsub("SCR (%d+) (%d+) " .. rs, function(flags, sec)
      return "SCR " .. (tonumber(flags) | 256) .. " " .. sec .. " " .. rs
    end)
  end
end

-- 6. Optional keyboard shortcuts & mouse workflow (prompt user; back up existing configs first)
local apply_workflow = true
if UMBRA_SETUP_NO_DIALOG then
  apply_workflow = (UMBRA_SETUP_APPLY_WORKFLOW ~= false)
else
  local prompt = table.concat({
    "Also apply Umbra's optional keyboard shortcuts and mouse workflow?",
    "",
    "  • " .. MOD .. "+K: Command Palette & Live Shortcut Cheat-Sheet",
    "  • F1 / F2 / F3 / Shift+F3: Playlist, Piano Roll, Mixer, Dock/Float Mixer",
    "  • Ctrl+H: MIDI Panic (stop all stuck synth notes)",
    "  • Scroll / " .. MOD .. "+Scroll / Shift+Scroll / " .. MOD .. "+Shift+Scroll: Scroll & Zoom",
    "  • Piano Roll: Left-click insert note, right-drag delete, " .. MOD .. "+drag linked MIDI copies",
    "",
    "Choose 'No' to keep all of your current shortcuts and mouse modifiers untouched.",
    "(If you choose 'Yes', reaper-kb.ini and reaper-mouse.ini are backed up to *.umbra.bak first.)",
  }, "\n")
  apply_workflow = (reaper.MB(prompt, TITLE, 4) == 6) -- 6 = Yes
end

if apply_workflow then
  backup_once(kb_path)
  backup_once(RES .. "/reaper-mouse.ini")

  reaper.SetMouseModifier("MIDI piano roll left click", 0, "Insert note")
  reaper.SetMouseModifier("MIDI editor right drag", 0, "Delete notes/CC immediately (suppress right-click context menu)")
  reaper.SetMouseModifier("Media item left drag", 2, "Copy item, pooling MIDI source data")
  if reaper.GetToggleCommandState(41071) == 0 then reaper.Main_OnCommand(41071, 0) end
  if reaper.APIExists("SNM_GetIntConfigVar") and reaper.APIExists("SNM_SetIntConfigVar") then
    local mw = reaper.SNM_GetIntConfigVar("mousewheelmode", 2)
    reaper.SNM_SetIntConfigVar("mousewheelmode", mw | 6) -- bit 2: ignore wheel on faders; bit 4: ignore wheel on TCP controls
    local mt = reaper.SNM_GetIntConfigVar("multitouch", 7)
    reaper.SNM_SetIntConfigVar("multitouch", mt | 1024)  -- bit 1024 (0x400): natural horizontal touchpad scroll direction
  end

  -- Only replace the specific keys Umbra binds (never touch F4..F12 or any other user shortcuts!)
  local panic_flag = IS_MAC and 33 or 9 -- 33 = physical Control+H on macOS (avoids Cmd+H Hide App); 9 = Ctrl+H on Win/Linux
  local filtered = {}
  for line in kb:gmatch("[^\r\n]+") do
    local fl, vk = line:match("^KEY (%d+) (%d+) ")
    fl, vk = tonumber(fl), tonumber(vk)
    local drop = false
    if fl == 1 and vk and (vk >= 112 and vk <= 114) then drop = true end
    if fl == 5 and vk == 114 then drop = true end
    if fl == 9 and vk == 75 then drop = true end
    if (fl == 9 or fl == 33) and vk == 72 then drop = true end
    if fl == 255 and vk and vk >= 248 and vk <= 253 then drop = true end
    if not drop then filtered[#filtered + 1] = line end
  end

  local focus_cmd = reaper.NamedCommandLookup("_BR_FOCUS_ARRANGE_WND") > 0 and "_BR_FOCUS_ARRANGE_WND" or "40911"
  filtered[#filtered + 1] = "KEY 1 112 " .. focus_cmd .. " 0"
  filtered[#filtered + 1] = "KEY 1 113 40153 0"
  filtered[#filtered + 1] = "KEY 1 114 40078 0"
  filtered[#filtered + 1] = "KEY 5 114 40083 0"
  filtered[#filtered + 1] = "KEY 1 112 2 32060"
  filtered[#filtered + 1] = "KEY 1 113 2 32060"
  filtered[#filtered + 1] = "KEY 1 114 40401 32060"
  filtered[#filtered + 1] = "KEY 5 114 40401 32060"
  filtered[#filtered + 1] = "KEY 1 114 0 32061"
  filtered[#filtered + 1] = "KEY " .. panic_flag .. " 72 40345 0"
  filtered[#filtered + 1] = "KEY " .. panic_flag .. " 72 40435 32060"
  if rs_main then filtered[#filtered + 1] = "KEY 9 75 _" .. rs_main .. " 0" end
  if rs_midi then filtered[#filtered + 1] = "KEY 9 75 _" .. rs_midi .. " 32060" end
  filtered[#filtered + 1] = "KEY 255 248 989 0"
  filtered[#filtered + 1] = "KEY 255 249 990 0"
  filtered[#filtered + 1] = "KEY 255 252 977 0"
  filtered[#filtered + 1] = "KEY 255 253 1000 0"
  filtered[#filtered + 1] = "KEY 255 250 0 0"
  filtered[#filtered + 1] = "KEY 255 251 0 0"
  filtered[#filtered + 1] = "KEY 255 248 40432 32060"
  filtered[#filtered + 1] = "KEY 255 249 40431 32060"
  filtered[#filtered + 1] = "KEY 255 252 40660 32060"
  filtered[#filtered + 1] = "KEY 255 253 40430 32060"
  filtered[#filtered + 1] = "KEY 255 250 999 32060"
  filtered[#filtered + 1] = "KEY 255 251 0 32060"

  write_bin(kb_path, table.concat(filtered, "\n") .. "\n")
  done[#done + 1] = "- Configured shortcuts & mouse workflow (backups saved to *.umbra.bak)"
else
  write_bin(kb_path, kb)
  done[#done + 1] = "- Kept your existing keyboard shortcuts and mouse modifiers untouched"
end

if not UMBRA_SETUP_NO_DIALOG then
  local tail = apply_workflow
    and "\n\nRestart REAPER once to activate the updated keyboard shortcuts."
    or  "\n\nYou can open Umbra Settings anytime from the gear button on the right side of the Transport."
  reaper.MB(table.concat(done, "\n") .. tail, TITLE, 0)
end
