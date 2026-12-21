# Frame generation add-ons: setup guide

This is the guide behind **Game Settings > Frame generation > Setup guide**. It covers the add-ons a
user puts beside `rebar.exe`: MFG Unlocker, Streamline, Intel XeSS frame generation and OptiScaler.
You do not need any of them for the built-in options (FSR frame generation, or DLSS frame generation
on an RTX 50 card). Pick the path that matches your card.

Close the game before you add or remove anything: Windows holds the DLLs while it runs, and the game
reads them at start only. The launcher refuses to change add-ons while the game is open.

Select a build on **Play** first. The add-ons go beside that build's `rebar.exe`.

## Which path do I want?

| Your card | What to use |
| --- | --- |
| RTX 50 | DLSS frame generation: Streamline (Download). MFG Unlocker is not needed. |
| RTX 20 / 30 / 40 | DLSS frame generation through the MFG Unlocker: Streamline and MFG Unlocker (Download both). |
| Any card | FSR frame generation (nothing to install), or Intel XeSS frame generation (XeSS from Download). |
| Any card, want OptiScaler's menu and options | OptiScaler (below), with Streamline and MFG Unlocker for DLSS-G's inputs. |

In every case the choices themselves are made under **Frame generation** on the same page (or in the
in-game F10 menu): Upscaler, Frame generator, Frame generation (2x to 6x) and Reflex.

## MFG Unlocker and Streamline (the Download buttons)

1. In the **Options** panel, click **Download** beside **Streamline** and, on an RTX 20/30/40, beside
   **Universal MFG-Unlocker**. Each is fetched from its vendor and verified before use.
2. Click **Re-check**. The rows then say where each was found.
3. Set **Upscaler** to DLSS, **Frame generator** to DLSS, **Frame generation** to 2x (or more) and
   **Reflex** to on. Start the game.

`rebar.exe` finds MFG Unlocker by itself, beside `rebar.exe`, in `mfg\`, in `mfg\` of the parent
folder or in `%LOCALAPPDATA%\rebar\mfg`; there is no F10 switch for it. **Remove** deletes every copy
it would find.

## Intel XeSS frame generation

1. Click **Download** beside **Intel XeSS 3.0.2 FG**.
2. Set **Frame generation** to 2x and **Frame generator** to XeSS. DLSS can stay your upscaler.
3. Start the game. This uses Intel's swap chain and skips MFG Unlocker.

## OptiScaler (optional)

OptiScaler is a separate project (GPL-3.0), for people who want its menu and extra options. Use version
**0.9.5 or newer**.

**One click:** in **Options**, click **Download OptiScaler**. The launcher finds the newest release on
<https://github.com/optiscaler/OptiScaler/releases>, downloads it, checks it against the SHA-256 GitHub lists for that
file, installs it (below), writes the OptiScaler.ini lines for Rebar and fetches Streamline, which its DLSS-G output
needs. The button reads **Update OptiScaler** once it is installed.

To install a copy you downloaded yourself instead:

1. Download an OptiScaler release from the page above. It is a `.7z` archive: unpack it with 7-Zip (or
   Windows 11's Extract All). You can also pick a `.zip`.
2. In **Options**, click **Install from folder...** and pick the folder the release unpacked to. It
   holds `OptiScaler.dll` and `OptiScaler.ini`.
3. Either way the launcher copies everything into the build's folder, with `OptiScaler.dll` as `dxgi.dll`. Its own
   setup scripts are left out. An `OptiScaler.ini` that is already there is kept. It records what it
   copied in `rebar-optiscaler-files.txt` so **Remove** can take exactly that out again.
4. When asked, click **Set up OptiScaler.ini**, or later click **Configure OptiScaler** after choosing
   the multiplier (2x to 6x). That writes the lines Rebar needs and keeps the old file as
   `OptiScaler.ini.before-rebar` the first time:

   ```ini
   [Upscalers]
   Dx12Upscaler = dlss

   [FrameGen]
   Enabled = true
   FGInput = dlssg
   FGOutput = dlssg

   [DLSSG]
   InterpolationCount = 1

   [DLSS]
   RenderPresetOverride = auto
   ```

   InterpolationCount is the multiplier minus 1 (2x = 1, 6x = 5). OptiScaler takes DLSS-G's inputs from Rebar's
   Streamline backend and makes the frames with its own DLSS-G output. For 5x and 6x Configure OptiScaler also
   writes `FGNvngxReplacement = Arturs` under `[FrameGen]`.
   Streamline (and MFG Unlocker on an RTX 20/30/40) must be installed too: Configure OptiScaler starts their download if
   they are missing.
5. In the game's F10 menu set Upscaler to DLSS, Frame generator to DLSS, Frame generation to 2x and
   Reflex on. Press **Insert** in the game to open OptiScaler's own menu.

The OptiScaler row reports what it found. If it says OptiScaler makes frames from its own inputs, or
that its frame generation is off in `OptiScaler.ini`, run **Configure OptiScaler** again.

### DLSS Enabler and OptiScaler: one or the other

DLSS Enabler includes its own build of OptiScaler (`dlss-enabler-upscaler.dll`, configured in `nvngx.ini`, with its `version.dll`
as the loader). A separate OptiScaler beside it (`dxgi.dll`, `OptiScaler.ini`) is a second copy, and the two fight: frame
generation can stop altogether. Rebar refuses to install or configure OptiScaler while DLSS Enabler is installed, and warns if
both are already there. Pick one; to switch, remove the other first (DLSS Enabler has an `unins000.exe`; **Remove** takes out OptiScaler).

Configure OptiScaler turns on OptiScaler's own log (`OptiScaler.log` beside `rebar.exe`), which is the file to read when frame
generation does nothing. Without that setting OptiScaler writes no log at all.

### DLSS Enabler in the launcher

Under the OptiScaler row, Options > Frame generation has a DLSS Enabler row with the same controls. It edits DLSS Enabler's `nvngx.ini` (beside `rebar.exe`, the same keys as `OptiScaler.ini`) with the same recommended lines, and offers **1x (off) to 6x**. Standalone OptiScaler offers **1x (off) to 4x**: 5x and 6x are DLSS Enabler's, through its `dlss-enabler-headless.dll`. The first change keeps `nvngx.ini.before-rebar`. The row is enabled once DLSS Enabler is installed; **Get DLSS Enabler** opens its releases page, since its installer is yours to run.

### The F9 panel with OptiScaler or DLSS Enabler

The F9 panel shows the title's own frame rate and frame time as the headline (the graph is labelled "Real frame time"), and a badge with the generator and the pictures shown, such as `OptiScaler 4x` or `DLSS Enabler 6x`, with the total picture rate. Rebar counts the pictures from Streamline's report first. OptiScaler and DLSS Enabler make their frames below the title's Present, where that report can stay at one picture a frame, so when it does and frame generation is on, Rebar reads the swap chain's own present count (DXGI frame statistics) and shows the pictures from that. The badge carries the name of the add-on that is loaded (`OptiScaler`, or `DLSS Enabler`, which wins since it carries its own OptiScaler).

### What the DLSS-G output needs

OptiScaler's DLSS-G output is its own and reads these beside `rebar.exe` (from OptiScaler's own notes in
OptiScaler.ini). The launcher looks for every one and warns before you play when one is missing:

| File | Where | What the launcher does |
| --- | --- | --- |
| `sl.interposer.dll`, `sl.common.dll`, `sl.dlss_g.dll` and the other Streamline DLLs | `streamline\` | Downloads Streamline (SHA-256 pinned) and copies it there. |
| `nvngx_dlssg.dll` | `streamline\` | Downloaded with the DLSS runtime and copied there. |
| `MFGUnlocker.dll` | RTX 20/30/40 only | Downloads it. |
| `dlss-enabler-headless.dll` | beside `rebar.exe`, 5x and 6x only | **You supply it.** It ships inside DLSS Enabler's installer (<https://github.com/artur-graniszewski/DLSS-Enabler>), there is no separate download Rebar can check, so Configure warns instead. Without it OptiScaler stays at 4x. |

If you would rather not use them, Rebar's own DLSS frame generation (Frame generator DLSS and Frame generation up to 6x in
F10, with OptiScaler's frame generation off) needs only Streamline and, on an RTX 20/30/40, MFG Unlocker.

## Trouble

- **"dxgi.dll is already there and is not OptiScaler"**: another mod uses that proxy name beside
  `rebar.exe`. Take that one out first, then install again. The row shows such a proxy as another mod's.
- **"No OptiScaler.dll"**: pick the folder that holds `OptiScaler.dll`, not the archive's parent.
- **Shimmering surfaces**: OptiScaler is overriding the DLSS preset. **Configure OptiScaler** puts
  `RenderPresetOverride = auto` back.
- **Nothing changes in the game**: the add-ons are read at start. Close the game fully and start it again.
- **Remove**: deletes OptiScaler's proxy (only when it really is OptiScaler), its ini, Intel's XeSS
  files and what the launcher copied in. MFG Unlocker and Streamline stay.
