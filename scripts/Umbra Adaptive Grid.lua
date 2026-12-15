-- Umbra Adaptive Grid.lua
-- One-shot native toggle action for Adaptive Zoom Grid (Main Toolbar button next to Grid & Snap).
-- Zero overlays, zero windows, zero background loops.

local script_dir = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)[/\\]") or "."
local UI = dofile(script_dir .. "/umbra_ui.lua")

local next_on = not UI.is_adaptive_grid()
UI.set_adaptive_grid(next_on)
