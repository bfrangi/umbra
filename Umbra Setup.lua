-- Umbra Setup.lua
-- Cross-platform installer for Umbra (Windows, macOS, Linux).
-- Run inside REAPER: Actions > Show action list > New action > Load ReaScript... -> Umbra Setup.lua

local TITLE = "Umbra Setup"
local HERE = debug.getinfo(1, "S").source:sub(2):match("^(.*)[/\\]") or "."
local RES = reaper.GetResourcePath()
local OS = reaper.GetOS()

local function read_bin(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local d = f:read("a")
  f:close()
  return d
end

local function write_bin(path, data)
  local f = assert(io.open(path, "wb"))
  f:write(data)
  f:close()
end

local function copy_file(src, dst)
  local d = read_bin(src)
  if not d then return false, "Missing file: " .. src end
  write_bin(dst, d)
  return true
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
os.remove(themes .. "/Umbra.ReaperThemeZip") -- older single-file Umbra build, replaced by the folder theme
if ok_theme then
  reaper.OpenColorThemeFile(themes .. "/Umbra.ReaperTheme")
  done[#done + 1] = "- Installed and loaded the Umbra theme"
else
  done[#done + 1] = "- Could not copy theme: " .. tostring(err_t)
end

-- 2. Install bundled SIL OFL fonts (IBM Plex Sans + Fira Mono) into REAPER/Fonts and user font folder
local font_files = {"IBMPlexSans.ttf", "FiraMono-Regular.otf", "FiraMono-Medium.otf", "FiraMono-Bold.otf", "OFL-ATTRIBUTION.txt"}
reaper.RecursiveCreateDirectory(RES .. "/Fonts", 0)
for _, fn in ipairs(font_files) do
  copy_file(HERE .. "/fonts/" .. fn, RES .. "/Fonts/" .. fn)
end
local home_dir = os.getenv("HOME")
if home_dir and home_dir ~= "" and not OS:find("Win") then
  local usr_fonts = (OS:find("OSX") or OS:find("macOS"))
    and (home_dir .. "/Library/Fonts")
    or  (home_dir .. "/.local/share/fonts/Umbra")
  reaper.RecursiveCreateDirectory(usr_fonts, 0)
  for _, fn in ipairs(font_files) do
    if not fn:find("%.txt$") then copy_file(HERE .. "/fonts/" .. fn, usr_fonts .. "/" .. fn) end
  end
  done[#done + 1] = "- Installed IBM Plex Sans and Fira Mono fonts"
end

-- 3. On Linux, install the matching native UI theme (menus, FX browser, dialogs)
if not OS:find("Win") and not OS:find("OSX") and not OS:find("macOS") then
  if copy_file(HERE .. "/dist/libSwell-user.colortheme", RES .. "/libSwell-user.colortheme") then
    done[#done + 1] = "- Installed the Linux menu/dialog theme (libSwell-user.colortheme)"
  end
end

-- 3. Install Umbra Scripts (both Scripts/Umbra/ and Scripts/Cockos/Umbra Settings.lua so adjuster_script finds it)
reaper.RecursiveCreateDirectory(RES .. "/Scripts/Umbra", 0)
reaper.RecursiveCreateDirectory(RES .. "/Scripts/Cockos", 0)
for _, fn in ipairs({"umbra_ui.lua", "umbra_clips.lua", "Umbra Settings.lua", "Umbra Track Overlay.lua", "Umbra Command Palette.lua"}) do
  copy_file(HERE .. "/scripts/" .. fn, RES .. "/Scripts/Umbra/" .. fn)
end
copy_file(HERE .. "/scripts/umbra_ui.lua", RES .. "/Scripts/Cockos/umbra_ui.lua")
copy_file(HERE .. "/scripts/Umbra Settings.lua", RES .. "/Scripts/Cockos/Umbra Settings.lua")

-- Register actions
reaper.AddRemoveReaScript(true, 0, RES .. "/Scripts/Umbra/Umbra Settings.lua", false)
reaper.AddRemoveReaScript(true, 0, RES .. "/Scripts/Umbra/Umbra Track Overlay.lua", false)
local cmd_pal_main = reaper.AddRemoveReaScript(true, 0, RES .. "/Scripts/Umbra/Umbra Command Palette.lua", false)
local cmd_pal_midi = reaper.AddRemoveReaScript(true, 32060, RES .. "/Scripts/Umbra/Umbra Command Palette.lua", true)
done[#done + 1] = "- Installed Umbra Settings, Track Overlay, and Command Palette scripts"

-- Keep the accent color chosen in Umbra Settings when reinstalling or updating
local accent = reaper.GetExtState("Umbra_Theme", "accent")
if accent ~= "" and accent ~= "blue" then
  local UI = dofile(RES .. "/Scripts/Umbra/umbra_ui.lua")
  if UI.apply_accent(accent) then
    done[#done + 1] = "- Re-applied your accent color (" .. accent .. ")"
  end
end

-- 4. Enable Inline FX Inserts, Inline Sends, and '+' Add Slots on TCP
for _, act in ipairs({40302, 40677, 40147}) do
  if reaper.GetToggleCommandState(act) == 0 then
    reaper.Main_OnCommand(act, 0)
  end
end
done[#done + 1] = "- Enabled inline FX inserts and inline Sends on track headers"

-- 5. Apply FL Piano Roll mouse habits, Pattern-linked MIDI copies, fader wheel protection, and clean new-project template
reaper.SetMouseModifier("MIDI piano roll left click", 0, "Insert note")
reaper.SetMouseModifier("MIDI editor right drag", 0, "Delete notes/CC immediately (suppress right-click context menu)")
reaper.SetMouseModifier("Media item left drag", 2, "Copy item, pooling MIDI source data")
if reaper.GetToggleCommandState(41071) == 0 then reaper.Main_OnCommand(41071, 0) end
reaper.set_config_var_string("newprojtmpl", "", 3)
if reaper.APIExists("SNM_GetIntConfigVar") and reaper.APIExists("SNM_SetIntConfigVar") then
  local mw = reaper.SNM_GetIntConfigVar("mousewheelmode", 2)
  reaper.SNM_SetIntConfigVar("mousewheelmode", mw | 6) -- bit 2: ignore wheel on all faders; bit 4: ignore wheel on TCP controls
  local mt = reaper.SNM_GetIntConfigVar("multitouch", 7)
  reaper.SNM_SetIntConfigVar("multitouch", mt | 1024)  -- bit 1024 (0x400): natural horizontal touchpad scroll direction
  local rl = reaper.SNM_GetIntConfigVar("rulerlayout", 2048)
  reaper.SNM_SetIntConfigVar("rulerlayout", rl | 0x4000 | 0x8000) -- allow compact 40px ruler & collapse empty ruler lanes
end
if reaper.GetToggleCommandState(43716) == 0 then reaper.Main_OnCommand(43716, 0) end
reaper.GetSetProjectInfo(0, "RULER_HEIGHT", 40, true)
reaper.Main_OnCommand(42321, 0)
done[#done + 1] = "- Configured FL Piano Roll mouse, linked Pattern MIDI copies, fader wheel protection, and clean empty new projects"

-- 6. Write approved shortcuts & mousewheel scroll/zoom bindings into reaper-kb.ini
local rs_main = cmd_pal_main and reaper.ReverseNamedCommandLookup(cmd_pal_main)
local rs_midi = cmd_pal_midi and reaper.ReverseNamedCommandLookup(cmd_pal_midi)
local kb_path = RES .. "/reaper-kb.ini"
local kb = read_bin(kb_path) or ""

-- Set terminate-on-reinvoke flag (260) on Command Palette & Overlay so Ctrl+K toggles cleanly without dialog
for _, rs in ipairs({rs_main, rs_midi}) do
  if rs then
    kb = kb:gsub("SCR (%d+) (%d+) " .. rs, function(flags, sec)
      return "SCR " .. (tonumber(flags) | 256) .. " " .. sec .. " " .. rs
    end)
  end
end

-- Remove old F5-F9 or previous F1-F3/Ctrl+K/Ctrl+H/Mousewheel KEY lines before writing clean approved set
local filtered = {}
for line in kb:gmatch("[^\r\n]+") do
  local fl, vk = line:match("^KEY (%d+) (%d+) ")
  fl, vk = tonumber(fl), tonumber(vk)
  local drop = false
  if fl == 1 and vk and ((vk >= 112 and vk <= 114) or (vk >= 116 and vk <= 120)) then drop = true end
  if fl == 5 and vk == 114 then drop = true end
  if fl == 9 and (vk == 75 or vk == 72) then drop = true end
  if fl == 255 and vk and vk >= 248 and vk <= 253 then drop = true end
  if not drop then filtered[#filtered + 1] = line end
end

-- Approved bindings ONLY:
--   F1 (112)       = Playlist / Arrange (and closes Piano Roll back to Playlist)
--   F2 (113)       = Piano Roll toggle (removes old F2 Item Properties)
--   F3 (114)       = Mixer toggle (passes through from Piano Roll too)
--   Shift+F3 (5,114) = Dock / float Mixer rack (passes through from Piano Roll too)
--   Ctrl+H (9, 72) = MIDI Panic (Main + Piano Roll)
--   Ctrl+K (9, 75) = Umbra Command Palette & Cheat-Sheet (Main + Piano Roll)
--   Mousewheel (255, 248..253) in Playlist (0) & Piano Roll (32060):
--     Plain (248)      = Scroll vertically (up/down)
--     Ctrl (249)       = Zoom horizontally (time scale)
--     Shift (252)      = Scroll horizontally (wheel down = forward in time)
--     Ctrl+Shift (253) = Zoom vertically
--     Alt (250)        = Piano Roll: Adjust value for events (999)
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
filtered[#filtered + 1] = "KEY 9 72 40345 0"
filtered[#filtered + 1] = "KEY 9 72 40435 32060"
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
done[#done + 1] = "- Configured shortcuts & wheel: Ctrl+K, F1/F2/F3, Shift+F3, Ctrl+H, Scroll (up/down), Ctrl+Scroll (zoom time), Shift+Scroll (scroll time), Ctrl+Shift+Scroll (zoom vertical)"

if not UMBRA_SETUP_NO_DIALOG then
  reaper.MB(table.concat(done, "\n") .. "\n\nRestart REAPER once to activate the updated keyboard shortcuts and menu colors.", TITLE, 0)
end
