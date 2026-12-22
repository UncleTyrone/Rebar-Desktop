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
| RTX card, want OptiScaler's menu and up to 6x | OptiScaler (below): DLSS and Streamline, with Rebar's DLSS frame generation at 2x as the request. |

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

**How it works.** OptiScaler uses DLSS and Streamline only: `Dx12Upscaler = dlss`,
`FGInput = DLSSG`, `FGOutput = DLSSG`, `FGNvngxReplacement = MFGUnlocker` (the MFG Unlocker plugin's DLSS-G provider), `InterpolationCount` = multiplier minus 1 (2x is 1, 6x is 5), and
its HUD fix off (`DisableHUDFix`); UI and HUD-less detection stay on (`DisableUI = false`, `DisableHudless = false`), because Rebar's DLSS frame generation tags both. `FGInput = DLSSG` follows the game's DLSS frame generation, so Rebar is set to **Frame generator DLSS** at **2x**: that is the request, and OptiScaler multiplies it to its own count. With Rebar's frame generation off nothing requests it and OptiScaler does nothing. 5x and 6x need the
MFG Unlocker, which is built into OptiScaler here: it is loaded by OptiScaler as a plugin (`OptiScaler\plugins\MFGUnlocker.asi`,
`[Plugins] LoadAsiPlugins = true`) and comes with OptiScaler by default, so **OptiScaler goes up to 6x with nothing else to
install**. Rebar's own MFG Unlocker switch is turned off so it is not loaded twice. OptiScaler does not pose as an NVIDIA card
(`Spoofing.Dxgi = false`) and is limited to `rebar.exe` (`ProcessFilter.TargetProcessName`).

**One click:** in **Options**, click **Download OptiScaler**. The launcher downloads the pinned OptiScaler build this setup
was made with (v10.0.0-pre1, nightly 20261217; its SHA-256 is checked), installs it (below), writes the OptiScaler.ini
lines, installs MFG Unlocker (v1.7.3, SHA-256 checked) as OptiScaler's plugin, sets Rebar to Frame generator DLSS at 2x (Upscaler DLSS) and puts Streamline's DLLs in `OptiScaler\streamline\`. Options > Runtimes lists OptiScaler, its MFG Unlocker plugin and its Streamline files (each with a Set up button that downloads it on its own). The button reads **Update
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
   the multiplier (2x to 6x). That writes the lines Rebar needs and keeps the old file as
   `OptiScaler.ini.before-rebar` the first time:

   ```ini
   [Upscalers]
   Dx12Upscaler = dlss

   [FrameGen]
   Enabled = true
   FGInput = DLSSG
   FGOutput = DLSSG
   FGNvngxReplacement = MFGUnlocker
   DisableUI = false
   DisableHudless = false

   [XeFG]
   InterpolationCount = 1

   [DLSSG]
   InterpolationCount = 1

   [OptiFG]
   DisableHUDFix = true

   [Spoofing]
   Dxgi = false

   [Plugins]
   LoadAsiPlugins = true

   [ProcessFilter]
   TargetProcessName = rebar.exe
   ```

   Configure OptiScaler also puts MFG Unlocker in `OptiScaler\plugins\` when it is not there, and sets `REBAR_FRAME_GENERATOR=dlss` and `REBAR_FRAME_GENERATION=2x` (and `REBAR_UPSCALER=dlss` when it is off or unset), and starts the download of Rebar's DLSS and Streamline runtimes when they are missing. The files this setup installs are OptiScaler, its `OptiScaler\` libraries (XeSS, FidelityFX, D3D12Core), the MFG Unlocker plugin, and in `OptiScaler\streamline\` only the Streamline files OptiScaler loads (`sl.interposer.dll`, `sl.common.dll`, `sl.dlss_g.dll`, `sl.reflex.dll`, `sl.pcl.dll` and `nvngx_dlssg.dll`), copied from Rebar's own DLSS download or fetched from NVIDIA.
5. In the game, leave Frame generator on DLSS and Frame generation on 2x: the multiplier is OptiScaler's. Press **Insert**
   in the game to open OptiScaler's own menu.

The OptiScaler row reports what it found. If it says OptiScaler's frame generation is not on DLSS and Streamline, or
that its frame generation is off in `OptiScaler.ini`, run **Configure OptiScaler** again.

Configure OptiScaler turns on OptiScaler's own log (`OptiScaler.log` beside `rebar.exe`), which is the file to read when frame
generation does nothing. Without that setting OptiScaler writes no log at all.

### The F9 panel with OptiScaler

The F9 panel shows the title's own frame rate and frame time as the headline (the graph is labelled "Real frame time": it counts only the frames the game renders), and a badge with the generator and the pictures shown, such as `OptiScaler 6x`, with the total picture rate (real plus generated). With OptiScaler beside `rebar.exe` its DLSS frame generation makes frames below the title's Present, so Rebar reads the swap chain's own present count (DXGI frame statistics) and shows the pictures from that: 2x to 6x, with MFG Unlocker loaded as OptiScaler's plugin for 5x and 6x. When the swap chain shows no more pictures than Rebar's own frame generation made (2x), the badge keeps that generator's name (`DLSS`); when it shows more, it reads `OptiScaler`. A count that does not move, or one picture a frame, shows no badge.

## Trouble

- **"dxgi.dll is already there and is not OptiScaler"**: another mod uses that proxy name beside
  `rebar.exe`. Take that one out first, then install again. The row shows such a proxy as another mod's.
- **"No OptiScaler.dll"**: pick the folder that holds `OptiScaler.dll`, not the archive's parent.
- **Shimmering surfaces**: OptiScaler is overriding the DLSS preset. **Configure OptiScaler** puts
  `RenderPresetOverride = auto` back.
- **Nothing changes in the game**: the add-ons are read at start. Close the game fully and start it again.
- **OptiScaler frame generation never starts** (``OptiScaler.log`` and ``RTXMFG-*.log`` show no frame generation created): Rebar's own frame generation is off, so nothing asks OptiScaler's DLSS-G input for frames. Set **Frame generator** to DLSS and **Frame generation** to 2x (Configure OptiScaler does this).
- **Remove**: deletes OptiScaler's proxy (only when it really is OptiScaler), its ini, Intel's XeSS
  files (with `OptiScaler\streamline\` and the plugin) and what the launcher copied in.
