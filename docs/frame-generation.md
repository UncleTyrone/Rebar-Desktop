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
| Any card, want OptiScaler's menu and options | OptiScaler (below): Rebar's FSR frame generation in, XeFG out. |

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

OptiScaler is a separate project (GPL-3.0), for people who want its menu and extra options.

**How it works (the setup from tpheremk/frame-generation-but-better).** Rebar's own FSR frame generation runs at 2x and
OptiScaler reads its inputs (`FGInput = fsrfg`); OptiScaler's XeFG (Intel's frame generation, which runs on any DX12 GPU)
then makes the frames (`FGOutput = xefg`, `[XeFG] InterpolationCount` = multiplier minus 1). XeFG stops at 4x; for 5x and 6x
MFG Unlocker is loaded by OptiScaler as a plugin (`OptiScaler\plugins\MFGUnlocker.asi`, `[Plugins] LoadAsiPlugins = true`),
and Rebar's own MFG Unlocker switch is off so it is not loaded twice. OptiScaler does not pose as an NVIDIA card
(`Spoofing.Dxgi = false`) and is limited to `rebar.exe` (`ProcessFilter.TargetProcessName`).

**One click:** in **Options**, click **Download OptiScaler**. The launcher downloads the pinned OptiScaler build this setup
was made with (v10.0.0-pre1, nightly 20261217; its SHA-256 is checked), installs it (below), writes the OptiScaler.ini
lines, sets Rebar to Frame generator FSR at 2x and fetches Rebar's FSR and XeSS runtimes. The button reads **Update
OptiScaler** once it is installed.

To install a copy you downloaded yourself instead:

1. Download an OptiScaler release. It is a `.7z` archive: unpack it with 7-Zip (or Windows 11's Extract All). You can
   also pick a `.zip`. Use the same nightly as above or newer.
2. In **Options**, click **Install from folder...** and pick the folder the release unpacked to. It
   holds `OptiScaler.dll` and `OptiScaler.ini`.
3. Either way the launcher copies everything into the build's folder, with `OptiScaler.dll` as `dxgi.dll`. Its own
   setup scripts are left out. An `OptiScaler.ini` that is already there is kept. It records what it
   copied in `rebar-optiscaler-files.txt` so **Remove** can take exactly that out again.
4. When asked, click **Set up OptiScaler.ini**, or later click **Configure OptiScaler** after choosing
   the multiplier (2x to 4x). That writes the lines Rebar needs and keeps the old file as
   `OptiScaler.ini.before-rebar` the first time:

   ```ini
   [FrameGen]
   Enabled = true
   FGInput = fsrfg
   FGOutput = xefg

   [XeFG]
   InterpolationCount = 1
   DynamicMFG = false

   [Spoofing]
   Dxgi = false

   [Plugins]
   LoadAsiPlugins = true

   [ProcessFilter]
   TargetProcessName = rebar.exe
   ```

   Configure OptiScaler also sets `REBAR_FRAME_GENERATOR=fsr` and `REBAR_FRAME_GENERATION=2x`, and starts the download of
   the FSR and XeSS runtimes when they are missing. Rebar does not need DLSS or Streamline for this setup.
5. In the game, leave Frame generator on FSR and Frame generation on 2x: the multiplier is OptiScaler's. Press **Insert**
   in the game to open OptiScaler's own menu.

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

Under the OptiScaler row, Options > Frame generation has a DLSS Enabler row with the same controls. It edits DLSS Enabler's `nvngx.ini` (beside `rebar.exe`, the same keys as `OptiScaler.ini`) with the same lines as above (FSR frame generation in, XeFG out), and offers **1x (off) to 6x**; standalone OptiScaler offers 1x to 4x. DLSS Enabler's own OptiScaler (0.9.4) lacks XeSS' and FidelityFX's libraries, so Configure also downloads the pinned OptiScaler release and copies its `OptiScaler\` folder (libxess_fg.dll, libxell.dll, the amd_fidelityfx_* DLLs, D3D12Core) beside `rebar.exe`, and points `[Libraries] OptiDllPath` at it. For 5x and 6x it copies MFG Unlocker to `OptiScaler\plugins\MFGUnlocker.asi`. The first change keeps `nvngx.ini.before-rebar`. The row is enabled once DLSS Enabler is installed; **Get DLSS Enabler** opens its releases page, since its installer is yours to run.

### The F9 panel with OptiScaler or DLSS Enabler

The F9 panel shows the title's own frame rate and frame time as the headline (the graph is labelled "Real frame time"), and a badge with the generator and the pictures shown, such as `OptiScaler 4x` or `DLSS Enabler 6x`, with the total picture rate. Rebar counts the pictures from Streamline's report first. OptiScaler and DLSS Enabler make their frames below the title's Present, where that report can stay at one picture a frame, so when it does and frame generation is on, Rebar reads the swap chain's own present count (DXGI frame statistics) and shows the pictures from that. The badge carries the name of the add-on that is loaded (`OptiScaler`, or `DLSS Enabler`, which wins since it carries its own OptiScaler).

### If you use OptiScaler's DLSS-G output instead

That is a different setup you write into `OptiScaler.ini` yourself (`FGInput = dlssg`, `FGOutput = dlssg`, `[DLSSG] InterpolationCount`): it needs the Streamline DLLs and `nvngx_dlssg.dll` in `streamline\` beside `rebar.exe`, MFG Unlocker on an RTX 20/30/40, and for 5x and 6x `dlss-enabler-headless.dll` (from DLSS Enabler's installer). The launcher still warns about a missing piece when it sees that output in the ini. Rebar's own DLSS frame generation (Frame generator DLSS and Frame generation up to 6x in F10, with OptiScaler's frame generation off) needs only Streamline and, on an RTX 20/30/40, MFG Unlocker.
## Trouble

- **"dxgi.dll is already there and is not OptiScaler"**: another mod uses that proxy name beside
  `rebar.exe`. Take that one out first, then install again. The row shows such a proxy as another mod's.
- **"No OptiScaler.dll"**: pick the folder that holds `OptiScaler.dll`, not the archive's parent.
- **Shimmering surfaces**: OptiScaler is overriding the DLSS preset. **Configure OptiScaler** puts
  `RenderPresetOverride = auto` back.
- **Nothing changes in the game**: the add-ons are read at start. Close the game fully and start it again.
- **Remove**: deletes OptiScaler's proxy (only when it really is OptiScaler), its ini, Intel's XeSS
  files and what the launcher copied in. MFG Unlocker and Streamline stay.
