# Umbra — Minimal Coal-Gray Theme & Mixing Visualisers for REAPER 7

**Umbra** is an open-source, general-purpose coal-gray theme and lightweight workflow suite for **REAPER 7+** on Windows, macOS, and Linux.

![Umbra Arrange View — Coal-gray surfaces, nested folders, inline FX & sends, compact 40 px ruler, and smooth automation](assets/screenshots/arrange.png)

| Piano Roll (MIDI Editor) | Mixer & Live Theme Customiser |
| :---: | :---: |
| ![Umbra Piano Roll](assets/screenshots/pianoroll.png) | ![Umbra Mixer and Settings](assets/screenshots/mixer-and-settings.png) |

## Highlights

- **Minimal Coal-Gray Theme (`ColorThemes/Umbra.ReaperTheme` + `ColorThemes/Umbra/`)**
  - Neutral anthracite coal-gray surfaces (`#1B1C1D`–`#323336`) without blue-slate cast, light media items with dark waveforms, HiDPI assets (`100%`, `150%`, `200%`), and subtle zebra lanes so track colors stand out.
  - **One accent color, your choice:** every "on" button (FX, I/O, monitoring, automation Read, loop, toolbar toggles), rotary knob arcs, meters, scrollbars, default Piano Roll notes, default automation curves, selections, cursors, and highlights share a single accent. Pick it in Umbra Settings from nine swatches (Blue by default). Mute, Solo, Record, bypassed FX and automation write modes keep their usual warning colors.
  - **Modern Rounded Controls & Scrollbars:** Borderless rounded track cards, clips, name fields, FX/Send pills, rotary arc knobs, minimal fader handles, and macOS-style floating capsule scrollbars.
  - **Compact 40 px Top Ruler & Single-Row Toolbar:** Unlocks REAPER's compact ruler floor and auto-collapses empty Region/Marker lanes so the top toolbar and timeline stay tight until you drag them taller.
  - **Colors tuned for a dark coal background:** accents and track colors are lighter and softer than they would be on a light theme, so they read clearly without glare.
  - **Track name fields in the track color**, with dark or white text picked automatically for contrast.
  - **Studio Typography:** Bundled **IBM Plex Sans** for clean UI labels paired with **Fira Mono** for tabular dB readouts, Transport clock, LUFS badges, and shortcut pills.
  - **Responsive Track Headers (TCP):** Clean controls (index, folder chevron, title, Rec/Mute/Solo, volume slider, pan, I/O, FX) paired with **inline clickable FX & Send racks** right on the track row, collapsing or revealing secondary recording/automation controls smoothly as height and width change.
  - **Nested Folder Hierarchy:** Customisable folder indentation (`Stepped`, `Flat`, or `Smart Balanced`) and hierarchy/role-based track coloring.
  - **Modern Piano Roll:** Coal-gray key lanes, darker out-of-scale rows when Key Snap is active, clear octave lines, subtle pitch-guide highlight on keys with accent flash on press, and velocity-graded accent-colored notes with crisp white-rimmed selection.
  - **Flat Linux Native Chrome (`libSwell-user.colortheme`):** Themes REAPER's Linux menu bar, dropdowns, FX browser, Action list, and Preferences dialogs in flat coal gray without 3D bevels.

- **Loudness Overlay & Clean Automation (`Umbra Track Overlay.lua`)** — click-through, on top of the Playlist, and it adds nothing to your tracks:
  - **LUFS badge on each track** (Momentary 400 ms or Short-Term 3 s) with a peak light.
  - **Loudness lines on clips:** audio clips are measured exactly from the file in the background (ITU-R BS.1770-4, before track FX); instrument (MIDI) clips get their loudness and waveform recorded from REAPER's track meters while the song plays (after the instrument and FX), saved per project and cleared when a clip changes.
  - **Hover-only automation handles:** unselected automation handle circles stay hidden for smooth curves until your cursor hovers over an automation lane.
  - Values are exact where a track's meter shows loudness (one switch in Umbra Settings sets all meters to LUFS); otherwise they are estimated from the peak meter and marked with `~`.

- **Live Theme & Visualiser Settings (`Umbra Settings.lua`)**
  - Click the **gear button** on the right side of the Transport (or run `Options: Show theme adjuster`) to live-tune track tinting, nested folder indent, hierarchy track coloring, inline FX/Sends width, and track overlays. Right-click any slider to reset its default.

- **Command Palette & Live Shortcut Cheat-Sheet (`Umbra Command Palette.lua`, `Ctrl+K`)**
  - Press **`Ctrl+K`** anywhere to fuzzy-search visualiser toggles, theme settings, or any of REAPER's 4,000+ actions, or press **`Tab`** to view a live searchable cheat-sheet of your active shortcuts and mouse habits.

## Installation

1. Ensure **REAPER 7.0+**, **SWS Extension**, and **ReaImGui** (via [ReaPack](https://reapack.com)) are installed.
2. In REAPER, open **Actions > Show action list > New action > Load ReaScript...**, choose `Umbra Setup.lua`, and click **Run**.
3. Restart REAPER once so the updated shortcuts take effect.

## Building From Source

Requires Python 3.10+ and Pillow (`PIL`):

```sh
python3 tools/build_theme.py
```

Outputs the folder theme in `dist/ColorThemes/` (with one accent set per accent choice in `Umbra/accents/`) and the Linux menu theme `dist/libSwell-user.colortheme`.

## License

MIT License — see [LICENSE](LICENSE). Bundled fonts (**IBM Plex Sans** and **Fira Mono**) are licensed under the SIL Open Font License 1.1 (`fonts/OFL-ATTRIBUTION.txt`).
