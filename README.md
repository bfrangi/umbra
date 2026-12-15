# Umbra — Minimal Coal-Gray Theme & Mixing Visualisers for REAPER 7

**Umbra** is an open-source, general-purpose coal-gray theme and lightweight workflow suite for **REAPER 7+** on Windows, macOS, and Linux.

![Umbra Arrange View — Coal-gray surfaces, live track LUFS badges, per-clip loudness lines, nested folders, inline FX & sends, and smooth automation](assets/screenshots/arrange.png)

| Audio Align & Non-Linear Speed Warp (`F4`) | Mixer & Live Theme Customiser |
| :---: | :---: |
| ![Umbra Audio Align](assets/screenshots/audio-align.png) | ![Umbra Mixer and Settings](assets/screenshots/mixer-and-settings.png) |

<p align="center">
  <img src="assets/screenshots/pianoroll.png" alt="Umbra Piano Roll MIDI Editor" width="100%">
</p>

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

- **Audio Align & Non-Linear Time Warp (`Umbra Audio Align.lua`, `F4`)** — Logic Flex / Studio One–style audio timing & curve warper powered by REAPER's native **élastique 3 Pro** stretch engine:
  - **Transient Detection:** High-pass log-energy onset detector finds attacks across guitars, bass, drums, keys, and vocals even over sustained notes (`Sensitivity` and `Min Transient Gap`), with an optional **Preserve Transient Attack (35 ms)** toggle so attacks stay at `1.00×` natural speed while only the sustain stretches.
  - **1-Step Tempo & Track-to-Track Reference Alignment:** Pick a **`Beat Grid`** (`1/4`–`1/32`, Triplets, or `Project Grid`, plus `Swing` and `Capture Window`) — or Shift-select two audio clips (or pin a **`Guide Clip`**) to tighten double-tracked guitars or backing vocals directly to another clip's transients (`Tighten to Guide`).
  - **Dedicated Non-Linear `SPEED` Lane:** Clean two-lane macOS editor separates horizontal timing markers (in the **Waveform** lane) from non-linear speed ramps (in the **`SPEED`** lane below) — tilt all segments with **`Speed Tilt`** or drag the left/right side of any segment up or down for quicker start vs. quicker end, with per-clip persistence and 64-step **Undo / Redo** (`Ctrl+Z` / `Cmd+Z`).

- **Non-Destructive Clip Gain Rider (`Umbra Gain Rider.lua`)** — plugin-free vocal, bass, and phrase leveler:
  - Analyses phrase loudness (`Fast`, `Medium`, or `Phrase` zero-lag response) and writes directly to REAPER's pre-FX **Take Volume envelope**, keeping breaths and silent gaps gated at `0.0 dB` unity gain while displaying both the original shadow and post-rider leveled waveform live.

- **Quick FX & Instrument Adder (`Umbra Quick FX.lua`, `Ctrl+F` / `Cmd+F`)** — Spotlight-style plugin launcher:
  - Fuzzy-searches all installed `CLAP`, `VST3`, `AU`, `VST`, `LV2`, and `JSFX` plugins with `All / Effects / Instruments / JSFX` filters and a top `RECENT` list (`Enter` adds & opens UI, `Shift+Enter` adds silently, `Alt+Enter` adds as clip FX, `Ctrl+Enter` / `Cmd+Enter` stays open).

- **Zero-Overlay Live MIDI Chord Lane (`Umbra Chord Stamper.lua`, Piano Roll `CHD` toolbar button)** — auto-updating native chord annotator:
  - Identifies polyphonic triads, 7ths, 9ths/11ths/13ths, suspended/altered chords, and slash inversions (`Fm9`, `Dbmaj7`, `Ab/C`), stamping them directly into the Piano Roll's bottom **Text Events Annotation Lane**, onto Playlist MIDI clips as **Take Markers**, and into REAPER's Notation view — and automatically updates chords in real time as you add, move, delete, or undo notes while **`CHD`** is active.

- **Native Adaptive Zoom Grid (`Umbra Adaptive Grid.lua`, Main Toolbar toggle next to Grid & Snap)**
  - Active by default (zero overlays): automatically scales both visual grid lines and snap across `8 Bars → 4 Bars → 1 Bar → 1/4 → 1/8 → 1/16 → 1/32 → 1/64` as you zoom horizontally.

- **Live Theme & Visualiser Settings (`Umbra Settings.lua`)**
  - Click the **gear button** on the right side of the Transport (or run `Options: Show theme adjuster`) to live-tune accent colors, Adaptive Zoom Grid, track tinting, nested folder indent, hierarchy track coloring, inline FX/Sends width, and track overlays. Right-click any slider to reset its default.

- **Command Palette & Live Shortcut Cheat-Sheet (`Umbra Command Palette.lua`, `Ctrl+K` / `Cmd+K`)**
  - Press **`Ctrl+K`** (`Cmd+K` on macOS) anywhere to fuzzy-search visualiser toggles, theme settings, or any of REAPER's 4,000+ actions, or press **`Tab`** to view a live searchable cheat-sheet of your active shortcuts and mouse habits.

## Installation

1. Ensure **REAPER 7.0+**, **SWS Extension**, and **ReaImGui** (via [ReaPack](https://reapack.com)) are installed.
2. *(Windows only)* Open the `fonts/` folder, select the four `.ttf` / `.otf` files, right-click, and choose **Install** so REAPER's track and transport labels use **IBM Plex Sans** and **Fira Mono**. *(On macOS and Linux, `Umbra Setup.lua` installs the fonts automatically.)*
3. In REAPER, open **Actions > Show action list > New action > Load ReaScript...**, choose `Umbra Setup.lua`, and click **Run**.
4. During setup, choose **Yes** if you also want Umbra's optional keyboard shortcuts and mousewheel/Piano Roll workflow (your existing `reaper-kb.ini` and `reaper-mouse.ini` are backed up automatically to `*.umbra.bak`), or **No** to install only the theme, fonts, and scripts.
5. Restart REAPER once if you enabled the optional shortcuts (or on Linux, to activate `libSwell-user.colortheme`).

> **Linux (GNOME / Ubuntu / Pop!_OS) tip:** If `Alt + Click` to delete inline FX or sends doesn't reach REAPER, GNOME is capturing `Alt + Drag` for moving windows. Switch GNOME's window-drag key to `Super` with `gsettings set org.gnome.desktop.wm.preferences mouse-button-modifier '<Super>'`.

### Launching the Loudness Overlay

`Umbra Track Overlay.lua` is plugin-free and runs on demand (nothing runs in the background unless you start it):
- Toggle it anytime from **`Ctrl+K` / `Cmd+K`** (`Visualiser: Toggle All Track Overlays`), from **Umbra Settings** (`Show Loudness Overlay`), or from REAPER's **Action List** (`Umbra Track Overlay`).
- If you want it active automatically every time REAPER starts, copy its Command ID in the Action List and set it via **Extensions > Startup actions > Set global startup action** (SWS).

## Optional Shortcuts & Mouse Workflow

If you choose **Yes** when `Umbra Setup.lua` asks to apply workflow bindings:

| Input | Scope | Action |
| :--- | :--- | :--- |
| `Ctrl+K` (`Cmd+K` on macOS) | Global & Piano Roll | Open / close Umbra Command Palette & Live Cheat-Sheet |
| `F1` | Global & Piano Roll | Focus Playlist (Arrange timeline) — also closes Piano Roll |
| `F2` | Global & Piano Roll | Open / close Piano Roll on selected MIDI clip |
| `F3` | Global & Piano Roll | Show / hide Mixer |
| `Shift+F3` | Global & Piano Roll | Dock / float Mixer rack |
| `F4` | Global & Piano Roll | Open / close Audio Align & Non-Linear Time Warp |
| `Ctrl+H` | Global & Piano Roll | MIDI Panic — immediately stop all stuck synth notes |
| `Scroll` | Playlist & Piano Roll | Scroll vertically (tracks or pitch rows) |
| `Ctrl+Scroll` (`Cmd+Scroll`) | Playlist & Piano Roll | Zoom horizontally (time scale) |
| `Shift+Scroll` | Playlist & Piano Roll | Scroll horizontally in time |
| `Ctrl+Shift+Scroll` (`Cmd+Shift+Scroll`) | Playlist & Piano Roll | Zoom vertically (track heights or note rows) |
| `Alt+Scroll` | Piano Roll | Adjust velocity / CC value for events |
| `Left-click` / `Right-drag` | Piano Roll | Insert note immediately / sweep across notes to delete |
| `Ctrl+Drag` (`Cmd+Drag`) | Playlist | Duplicate MIDI clip as a linked pattern copy |

## Uninstalling / Restoring Previous Settings

1. Switch back to another theme under **Options > Themes**.
2. In REAPER's resource folder (**Options > Show REAPER resource path in explorer/finder**):
   - Remove `ColorThemes/Umbra.ReaperTheme`, `ColorThemes/Umbra/`, `Scripts/Umbra/`, and `Scripts/Cockos/Umbra Settings.lua`.
   - If you applied the optional shortcuts, mouse modifiers, or Linux menu theme, restore your original configs by renaming `reaper-kb.ini.umbra.bak`, `reaper-mouse.ini.umbra.bak`, and (on Linux) `libSwell-user.colortheme.umbra.bak` back to their original filenames while REAPER is closed.

## Building From Source

Requires Python 3.10+ and Pillow (`PIL`):

```sh
python3 tools/build_theme.py
```

Outputs the folder theme in `dist/ColorThemes/` (with one accent set per accent choice in `Umbra/accents/`) and the Linux menu theme `dist/libSwell-user.colortheme`.

## License & Trademarks

- **Code & theme assets:** MIT License — see [LICENSE](LICENSE).
- **Bundled fonts:** **IBM Plex Sans** and **Fira Mono** are licensed under the SIL Open Font License 1.1 — see [`fonts/OFL-ATTRIBUTION.txt`](fonts/OFL-ATTRIBUTION.txt).
- **Trademarks:** REAPER is a trademark of Cockos Incorporated. Umbra is an independent community project and is not affiliated with or endorsed by Cockos.
