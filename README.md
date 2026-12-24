<p align="center"><img src="docs/images/readme/hero.png?v=3" alt="Rebar" width="100%"></p>

<div align="center">

[![Latest Release](https://img.shields.io/github/v/release/UncleTyrone/Rebar-Desktop?include_prereleases&filter=Rebar-*&label=latest%20Rebar)](https://github.com/UncleTyrone/Rebar-Desktop/releases)
[![Engine: vodka 0.9.0](https://img.shields.io/badge/engine-vodka%200.9.0-blue)](https://git.gtahub.st/github/skuza-oss--vodka)
[![License: GPL-3.0-or-later](https://img.shields.io/badge/license-GPL--3.0--or--later-blue.svg)](LICENSE)

**[💬 Join Rebar on Fluxer](https://fluxer.gg/ujtj7ikc)** · **[⬇️ Latest release](https://github.com/UncleTyrone/Rebar-Desktop/releases)** · **[🐞 Report a bug](https://github.com/UncleTyrone/Rebar-Desktop/issues)**

</div>

**Rebar** is an independent project built on the [**vodka**](https://git.gtahub.st/github/skuza-oss--vodka) engine (`v0.9.0`). It runs an Xbox Series title natively on Windows from files the user supplies. It maps the title into a host process, binds its console imports, and translates its RDNA2 shaders to PC DXIL. It carries vodka's entire performance-tuned engine with Rebar's small engine patches layered on top (unlimited frame rate, the overlay logo and theme, the upscaler mode and resolution names, frame generation up to 6x, and the DLSS Enabler and F9 frame counts) and bundles Rebar's own single-file WPF launcher. The focus is pushing rendered frame rates, VRAM stability, and effortless PC setup.

**This repository and its release zip contain no original game files, game code, game assets, saves, caches, or proprietary SDK binaries.** Supply your own copy of the Xbox Series title. Rebar is independent of the game's developer and publisher. The layer uses replacement HLSL written by hand or adapted from the layer's own shader translation output.

## Community & support

- Chat, help and news: [Rebar on Fluxer](https://fluxer.gg/ujtj7ikc)
- Questions: [GitHub Discussions](https://github.com/UncleTyrone/Rebar-Desktop/discussions). Bug reports: [GitHub Issues](https://github.com/UncleTyrone/Rebar-Desktop/issues). The launcher's **What's New** page lists what changed in each release.
- The engine is [vodka](https://git.gtahub.st/github/skuza-oss--vodka) by **skuza**. You can support the engine's author on [Ko-fi](https://ko-fi.com/skuza).

## Requirements

- **Minimum GPU** is **NVIDIA RTX** or **AMD Radeon RX 6000+ (RDNA 2+)**, with **8 GB or more of VRAM** on either family. NVIDIA RTX is the tested Windows configuration. GPUs without mesh shaders may show missing objects.
- ⚠️ AMD Radeon support is experimental (RDNA 2 or newer). Even high-end GPUs may crash, show missing textures or fail to start. Start with FSR and frame generation off.
- Selected Radeon RX 7000 cards enable the car glass shader by default. RX 6000, RX 9000 and unrecognized Radeon devices skip it because some drivers hang or crash during compilation. Car windows may appear dark or flicker when it is skipped. Set `REBAR_AMD_GLASS_PREPASS=0` before starting the launcher to disable the shader on other Radeon cards.
- Windows 10 or 11 x64 and an x86-64-v3 CPU with AVX2, 16 GB+ RAM, and 20 GB free on the cache drive.
- A Direct3D 12 GPU and driver with enhanced barriers, Shader Model 6.6, Resource Binding Tier 3 for direct descriptor indexing, and support for 32-lane waves. Hardware ray tracing requires DXR (ray tracing 1.1, mesh shaders and barycentrics). [Direct3D 12 descriptor indexing requirements](https://microsoft.github.io/DirectX-Specs/d3d/HLSL_SM_6_6_DynamicResources.html#device-capability).
- Microsoft Direct3D 12 Agility SDK beside `rebar.exe`. The launcher also offers DLSS, FidelityFX, Streamline, and the MFG Unlocker for the features you use.
- The [Visual C&#43;&#43; 2015-2022 x64 Redistributable](https://aka.ms/vs/17/release/vc_redist.x64.exe), which most PCs already have. Install it if `rebar.exe` does not start.

<a name="releases"></a><a name="one-file-rebarexe"></a>
<p align="center"><img src="docs/images/readme/banner-release.png?v=3" alt="Releases" width="100%"></p>

A Rebar release is a zip named like the build, for example **`rebar-0.9.0-release.zip`**, written to `packages\`. The zip contains one folder, `rebar-0.9.0-release`, and that folder holds `INSTALL.bat`, `rebar.exe`, and a plain `README.txt` with the changelog. The normal build stays in `builds\rebar-0.9.0-release\` with the same three files. Run `INSTALL.bat` from inside the release folder to copy that build into `C:\Rebar\builds\rebar-0.9.0-release` and, if you answer Yes in the Windows popup, add a desktop shortcut named **Rebar**. A shortcut that is already on the desktop is updated to the new build, and the popup tells you so. The in-launcher updater asks the same way. Double-click the shortcut or `rebar.exe`: the launcher opens, and it gets everything else the game needs.

**GitHub tag scheme.** Product releases are tagged **`Rebar-v` + vodka's version** (for example `Rebar-v0.9.0`). The launcher checks `Rebar-v*` releases on start and prefers the matching `rebar-*-release.zip` asset. Only `Rebar-v*` tags are product downloads. The GTAHub mirror gets branches and tags on every push, and a release only on a release push: a pushed `Rebar-v*` tag creates the mirror release, and publishing the GitHub release copies its notes and assets.

| What | Where |
|---|---|
| **Release tag** | `Rebar-v` + version (e.g. `Rebar-v0.9.0`). |
| **In the release** | `rebar-<version>-release.zip` containing `rebar-<version>-release\` with `INSTALL.bat`, `rebar.exe`, and `README.txt`. The same folder is the normal build. |
| **Packed inside `rebar.exe`** | The WPF launcher, the compiled replacement shaders, the reference launch profiles and switch catalog (matching vodka's defaults), and the runtime download scripts (`scripts/get/`). |
| **Unpacked at first start** | The launcher into `%LOCALAPPDATA%\rebar\launcher`, the shaders into `%LOCALAPPDATA%\rebar\shader-replace\`. Nothing is written beside `rebar.exe` for this. |
| **Downloaded by the launcher** | Only when you agree, each from its vendor, and verified before use: the **D3D12 Agility SDK** (`D3D12\` beside `rebar.exe`), **NVIDIA DLSS and Streamline** (`%LOCALAPPDATA%\rebar\dlss`), **AMD FSR** (`%LOCALAPPDATA%\rebar\fsr`) and the **MFG Unlocker** (`%LOCALAPPDATA%\rebar\mfg`). **Build & Tools > Runtimes > Fetch missing** gets the rest at any time. |
| **Your data** | `C:\Rebar` by default (**Settings > Folders** moves it): `data\` (saves and `settings.ini`, under `data\7952987A\`), `cache\`, `mods\` (managed mods that stay across version folders), `options.ini`, `controls.ini`, and `rebar-launcher-settings.json`. Run `rebar.exe config` to see the active data and cache paths. |
| **Updating** | The launcher checks `UncleTyrone/Rebar-Desktop` when it starts. When a newer `Rebar-v*` release is out, it asks to install it. **Install update** downloads that release zip, extracts it, and installs it into `C:\Rebar\builds` the same way `INSTALL.bat` does, and an existing desktop shortcut is pointed at the new build. You can also run `INSTALL.bat` from a newer zip. Saves, settings, the shader cache, downloaded runtimes, and managed mods in `mods\` stay where they are. |

Keep the shader cache when updating. A new build can reuse unchanged translations when your GPU profile and settings match the verified shader table. The first launch after an update can take longer while Rebar refreshes the pipeline manifest.

<a name="the-launcher"></a>
<p align="center"><img src="docs/images/readme/banner-launcher.png?v=3" alt="The Launcher" width="100%"></p>

The WPF launcher packs everything into `rebar.exe`: launching with vodka's exact defaults (`--console series-s`, auto subrender workers, `-- -skipToIIS`, `REBAR_RT=hardware`), configuration, runtimes, NVIDIA shader heap setup (`rebar.exe nv-profile`), game-file checks, mods, add-on ownership, logs, photos, and save backups. The dusk intro plays when it starts, and every page opens at once and fills in as its content is ready.

<!-- launcher-gallery:start -->
<table>
<tr><td width="50%" valign="top"><a href="docs/images/readme/launcher-play.jpg"><img src="docs/images/readme/launcher-play.jpg" alt="Play" width="100%"></a><br><b>Play</b><br><sub>Pick a build and your game folder, check firewall containment, choose a console preset and launch. Run time, memory, free RAM and FPS are live beside it.</sub></td><td width="50%" valign="top"><a href="docs/images/readme/launcher-setup.jpg"><img src="docs/images/readme/launcher-setup.jpg" alt="PC Setup" width="100%"></a><br><b>PC Setup</b><br><sub>Automatic checks for the GPU, driver, pagefile, GPU scheduling, game files, controller remappers and overlays, with one-click fixes.</sub></td></tr>
<tr><td width="50%" valign="top"><a href="docs/images/readme/launcher-saves.jpg"><img src="docs/images/readme/launcher-saves.jpg" alt="Saves" width="100%"></a><br><b>Saves</b><br><sub>Back up, lock and restore story saves, with automatic backups before every launch. A library and importer sit on the other tabs.</sub></td><td width="50%" valign="top"><a href="docs/images/readme/launcher-mods.jpg"><img src="docs/images/readme/launcher-mods.jpg" alt="Mods" width="100%"></a><br><b>Mods</b><br><sub>One-click installs for VISE-based mods and a searchable community catalog, next to a manager for what is installed.</sub></td></tr>
<tr><td width="50%" valign="top"><a href="docs/images/readme/launcher-portwatch.jpg"><img src="docs/images/readme/launcher-portwatch.jpg" alt="Port Status" width="100%"></a><br><b>Port Status</b><br><sub>Live community compatibility rankings from PortWatch, with tester and report counts for every build.</sub></td><td width="50%" valign="top"><a href="docs/images/readme/launcher-game-settings.jpg"><img src="docs/images/readme/launcher-game-settings.jpg" alt="Game Settings" width="100%"></a><br><b>Game Settings</b><br><sub>A display picker with an HDR probe, saved profiles, a VRAM Fit estimate and a category for every part of the game.</sub></td></tr>
<tr><td width="50%" valign="top"><a href="docs/images/readme/launcher-upscaling.jpg"><img src="docs/images/readme/launcher-upscaling.jpg" alt="Upscaling" width="100%"></a><br><b>Upscaling</b><br><sub>DLSS, FSR and XeSS upscalers, plus one-click downloads for DLSS 5 Neural Rendering, Ray Reconstruction and INT8.</sub></td><td width="50%" valign="top"><a href="docs/images/readme/launcher-frame-generation.jpg"><img src="docs/images/readme/launcher-frame-generation.jpg" alt="Frame generation" width="100%"></a><br><b>Frame generation</b><br><sub>Frame generation up to 6x, with Streamline, the MFG Unlocker, Reflex 2 Frame Warp, XeSS FG and OptiScaler add-ons.</sub></td></tr>
<tr><td width="50%" valign="top"><a href="docs/images/readme/launcher-game-files.jpg"><img src="docs/images/readme/launcher-game-files.jpg" alt="Game Files" width="100%"></a><br><b>Game Files</b><br><sub>A read-only SHA-256 check of your game files against the known-good list. Nothing is modified.</sub></td><td width="50%" valign="top"><a href="docs/images/readme/launcher-tools.jpg"><img src="docs/images/readme/launcher-tools.jpg" alt="Build &amp; Tools" width="100%"></a><br><b>Build &amp; Tools</b><br><sub>Compile Rebar from source, preload shader pipelines and manage every GPU runtime from one list.</sub></td></tr>
</table>

<sub>Click a picture for the full size. Folder paths and hardware on the machine that took them are blurred.</sub>
<!-- launcher-gallery:end -->

The launcher pages:

| Page | What it does |
|---|---|
| **Play** | **Build** (`rebar.exe`), **Game** (folder containing `game_scarlett_master.exe`), **Block (admin)** firewall containment, **Presets & player** (**Series S** default matching vodka, or **Series X** for 16 GB+ VRAM), **Logging**, **During play** (FPS overlay, F9 panel, skip intro `-skipToIIS`, minimise), **Launch** (**Preload pipelines**, **LAUNCH**, **STOP**, live FPS readout), and **Command** (**Copy argv**). |
| **PC Setup** | Checks pagefile, GPU/VRAM, NVIDIA driver age, console preset, NVIDIA shader heap (`rebar.exe nv-profile`), Windows High Performance GPU assignment, HAGS, game files, key remappers, overlays, RAM/disk headroom, CPU AVX2, and foreign shader packs. **Apply all fixes** applies eligible ones together. |
| **Saves** | Imports saves from other installs, automatically backs up saves before launch when changed (keeping 1 to 50 backups), and restores selected backups. |
| **DLC Unlocker** | Composes owned Xbox add-on flags into `REBAR_OWNED` at launch (no DLC files are downloaded). |
| **Mods** | Manages VISE, GTA VI Rich Presence, and `.dll` / `.asi` mods in `C:\Rebar\mods`. **Installed** lists managed installs such as VISE, not VISE's own plugin files. Each installed mod can be turned off or on, configured from the `.ini` files that belong to it, and updated on its own or with **Update all** after **Check for updates**. **Disable all native mods** (`REBAR_NO_MODS=1`) still pauses every native mod for the next launch. Saving a config writes it at once and copies it into the selected build. Those files stay in place when you switch builds, and every build folder gets its own copy of them. |
| **Game Settings** | Named settings for vodka's `REBAR_*` switches plus in-game `settings.ini` options (**In-game** and **Quality**, generated directly from `crates/rebar-game/src/settings.rs`), including overlay position, menu size, opacity, Neural Rendering, and the VRAM and streaming budgets. Also Profile and VRAM Fit, NVIDIA shader heap apply, OptiScaler / MFG Unlocker / Streamline helpers, and a `bindings.ini` picker. |
| **Port Status** | Community port status from PortWatch: which builds are playable, with tester and evidence counts. Only vodka is marked as Rebar's upstream. |
| **Game Files** | Read-only SHA-256 verification of the files in your game folder. |
| **Build & Tools** | Compiles `rebar.exe` from source, runs offline shader/pipeline preparation (`prepare-shaders`), manages runtimes (**Fetch missing** / **Re-check**), and provides a command console for `rebar.exe` subcommands. |
| **Logs** | Run history, live run stats (time, memory, FPS), logs and save-backups folders, screenshots, and redacted log archive export. |
| **Photos** | Browse in-game phone photos and Photo Mode screenshots, export them as PNG, and delete the selected one after you confirm. |
| **What's New** | The release notes for each version, filterable by New, Improved and Fixed. |
| **Settings** | **Check for updates** and **Install update** (`Rebar-v*` zips on `UncleTyrone/Rebar-Desktop`). A newer release also opens an install popup when the launcher starts. Folder paths, remembered window size, automatic runtime installs, shader replacement folder, Discord Rich Presence, memory guard, raw `REBAR_*` switch overrides, and machine locks. |

`rebar.exe <command>` (`run`, `prepare-shaders`, `config`, `nv-profile`, `translate`, `inspect`, `census`, `shader-info`, `lib-exports`, `shader-manifest`) also works directly from a terminal: see [`docs/environment-variables.md`](docs/environment-variables.md).

<a name="documentation-hub"></a>
<p align="center"><img src="docs/images/readme/banner-docs.png?v=3" alt="Documentation Hub" width="100%"></p>

| Guide | What It Covers |
|---|---|
| **[Releases](#releases)** | Zip package, `INSTALL.bat`, embedded launcher/shaders, runtime downloads, data paths |
| **[The Launcher](#the-launcher)** | The WPF launcher pages and `bat/` guided batch launchers |
| **[Quick Start](#5-step-quick-start)** | From download to first launch in six steps |
| **[In-Game Settings & Features](#in-game-settings-and-performance)** | F9/F10, overlays, HDR, upscaling, frame generation, mods, ultrawide, mouse and keyboard, photo mode, effects |
| **[Performance](#performance)** | Benchmarks of the vodka engine Rebar runs, offline shader prewarming, long-frame diagnosis |
| **[Fast Self-Diagnosis](#fast-self-diagnosis-most-common-issues)** | The most common exit codes and fixes |
| **[What's Added in Rebar](#whats-added-in-rebar)** | Vodka `v0.9.0` engine backend + Rebar launcher + Rebar's engine patches |
| **[The Sync Program](#the-sync-program)** | How `sync\take-vodka.ps1` takes each new vodka engine release into Rebar |
| **[CLI & Environment Variables Reference](docs/environment-variables.md)** | `rebar.exe` commands and vodka's `REBAR_*` environment switches |
| **[Frame Warp (Reflex 2)](docs/frame-warp.md)** | Async reprojection / Frame Warp details and toggles |
| **[CPU Replay](docs/cpu-replay.md)** & **[GPU Replay](docs/gpu-replay.md)** | Offline replay & visual regression guides ([visual-regression.md](docs/visual-regression.md)) |
| **[Sync Internals](sync/README.md)** | Pure-vodka sync pipeline, ownership rules, and the engine patches in `sync/patches` |

<a name="5-step-quick-start"></a>
<p align="center"><img src="docs/images/readme/banner-quick-start.png?v=3" alt="Quick Start" width="100%"></p>

**You need:** Windows 10 or 11 x64, a CPU with AVX2 (x86-64-v3), a GPU with DirectX 12 ray tracing 1.1, mesh shaders and barycentrics, 16 GB+ RAM, 20 GB free on the cache drive, and your own copy of the game.

1. **Download `rebar-<version>-release.zip`** from the newest [**`Rebar-v*` release**](https://github.com/UncleTyrone/Rebar-Desktop/releases), unpack it, and run **`INSTALL.bat`** inside the release folder.
2. **Double-click the Rebar shortcut.** The WPF launcher opens.
3. **On Play, set your game folder** (**Browse...**: the unpacked folder containing `game_scarlett_master.exe` and the `.rpf` files). Console defaults to **Series S** (matching vodka; switch to **Series X** on 16 GB+ VRAM cards if desired).
4. **Open PC Setup.** Fix any yellow or red checks (**Apply all fixes**). On NVIDIA, run the shader heap fix (`rebar.exe nv-profile`, elevated once). On laptops / dual-GPU PCs, set `rebar.exe` to **High Performance** GPU.
5. **Accept the runtime downloads** your settings need (D3D12 Agility SDK, DLSS / Streamline, FSR, MFG Unlocker). Turn on **Install runtimes automatically** in **Settings** to skip the prompts, or manage them yourself under **Build & Tools > Runtimes**.
6. **Press Block (admin), then LAUNCH.** Wait for the shader compilation bar at the top of the game window to reach 100% (or run **Preload pipelines** ahead of time).

To watch the opening videos, turn off skip intro (`-skipToIIS`) on Play before starting the game.

**Controllers.** With multiple controllers connected, Auto checks for duplicate input from remapping software. This can delay PlayStation buttons and triggers by about 16 ms. If a PlayStation controller does not respond, install **SDL3** under **Build & Tools > Runtimes** and choose SDL as the PlayStation controller input in `F10 > Controls`. Restart the game. If the mouse pointer stays visible while you use a controller, set `REBAR_HIDE_PAD_CURSOR=1`. You can edit `bindings.ini` during play; the game reloads saved changes automatically.

<a name="in-game-settings-and-performance"></a>
### In-game settings and performance

- **F9** is the default performance overlay key. It cycles through the compact overlay, the full overlay and off. Both show the running Rebar version, FPS and frame time. The full view plots the last 120 frames and marks hitches with a dot and their duration.
- **F10** opens **Graphics**, **Display**, **Controls**, **Key bindings** and **Advanced**. Click a tab, scroll the list and drag sliders, or use Tab and the arrow keys. On a controller, use the shoulder buttons and D-pad. The info panel shows when each change takes effect. Set the resolution in the launcher before starting the game.
- To restore one setting, choose **Reset to default**, press Delete or use X on a controller. An orange dot marks a saved value that differs from the default.

**Rain fix** is on by default on game version 1.0.2.1. It restores missing rain in free roam and leaves mission and cutscene weather alone. Turn it off under **Game Settings > Fixes** in the launcher or set `REBAR_RAIN_FIX=0` for direct launches. **F10 > Graphics > Effects > Rain fix** overrides that choice immediately. Reset it to default to follow the launcher or environment again.

**Smooth frame pacing** keeps frames evenly spaced when the game runs below the frame rate limit. It is on by default and may add a little input delay. Change it under **F10 > Graphics > Smoothness and response** or in **Game Settings > Display** in the launcher. Direct `rebar.exe` launches also accept `REBAR_FRAME_PACING=0`, which overrides `frame_pacing` in `settings.ini`. On Windows, the launcher clears this variable.

Find these under **F10 > Display > Overlays**. The launcher also offers the overlay key, size and alerts in **Game Settings**.

- **Performance overlay key** changes the shortcut immediately. Choose **Off** to disable the shortcut while keeping the launch setting independent. The overlay takes priority over other shortcuts on the same key, including the **F11** alert control. **F10** stays reserved for settings. In `settings.ini`, set `panel_key = f12` or `panel_key = off` under `[picture]`. For direct launches, `REBAR_PANEL_KEY` overrides this setting.
- **Performance overlay size** scales the panel from 75% to 200% (default 100%). Enable **Performance overlay** in the launcher to see the size control there. The panel shrinks to fit. `REBAR_PANEL_SCALE` overrides the saved size.
- **Performance overlay position** moves the panel to any corner. The default is top left. Set `REBAR_PANEL_POSITION` to `top-left`, `top-right`, `bottom-left` or `bottom-right` to override `panel_position`.
- **Settings menu size** scales F10 from 75% to 115% (default 100%). `REBAR_MENU_SCALE` overrides `menu_scale`.
- **Overlay opacity** sets the background of the performance overlay, settings menu and notices from 40% to 100% (default 80%). `REBAR_OVERLAY_OPACITY` overrides `overlay_opacity`. Both percentage overrides accept `85`, `85%` or `0.85`. F10 saves these choices in `settings.ini`.
- Open **F10 > Display > Performance alerts** to change the default **Auto** mode. Press **F11** during a warning to dismiss alerts until you restart the game. **Always** shows what limits FPS at the top of the screen. In this mode, **F11** hides or shows the bar. Choose **Off** to stop alerts.

### First-person camera

On game version 1.0.2.1, turn on **First-person view** under **F10 > Display > Camera** or in **Game Settings** in the launcher (`REBAR_FIRST_PERSON=1`). **F7** switches views. **First-person field of view** sets the horizontal angle at 16:9 from 70° to 120°. Zoom and camera effects can change the visible angle. Use **Reset to default** in F10 to restore the original angle.

### HDR

Turn on HDR in Windows, enable **HDR** under **Game Settings > Display**, then restart the game. Adjust the four sliders there or under **F10 > Display > Brightness and HDR** while playing. Each slider overrides the game's HDR menu until you reset it to default.

- **Peak brightness** (`hdr_peak_brightness`) sets the brightest highlights. Match your display's peak brightness. Choose 400 to 2000 nits in steps of 100, or 2500, 3000 or 4000. The game defaults to 1000.
- **Black level** (`hdr_black_level`) controls shadow depth. Lower values give deeper blacks.
- **Picture brightness** (`hdr_brightness`) controls overall brightness within the peak limit. Both brightness and black level range from 0 to 100 in steps of 5 and default to 50.
- **HUD brightness** (`hdr_paper_white`) sets the brightness of the HUD, menus and overlays. Choose 80, 100, 120, 150 (default), 180, 203, 250, 300, 400 or 500 nits. Direct `rebar.exe` launches also accept `REBAR_HDR_PAPER_WHITE` from 80 to 500. The launcher clears this variable, so use the slider when launching from there.

If the picture starts dim, change **Picture brightness** under **F10 > Display** and change it back. The game normally gets a one-frame black level adjustment shortly after the world appears to refresh its HDR settings. Set `REBAR_HDR_REFRESH=0` to disable this startup workaround for troubleshooting.

### Command line

Open PowerShell in the folder that holds `rebar.exe`. This example downloads the Direct3D runtime, DLSS, Streamline, MFG-Unlocker (for RTX 20/30/40 DLSS Frame Generation), and FidelityFX. Use `-Fetch d3d12` for the Direct3D runtime alone, or `-Status` to see what is present. The downloader verifies pinned SHA-256 digests and saves upstream license terms beside them.

```powershell
.\scripts\get\get-runtimes.ps1 -Fetch d3d12,dlss,streamline,fsr,mfg
$env:REBAR_DLSS_PATH = Join-Path $PWD.Path 'dlss'
$env:REBAR_STREAMLINE_DIR = Join-Path $PWD.Path 'streamline'
$env:REBAR_MFG_UNLOCKER = Join-Path $PWD.Path 'mfg\MFGUnlocker.dll'
$env:REBAR_FSR_PATH = Join-Path $PWD.Path 'fsr'
$env:REBAR_RESOLUTION = '1920x1080'
$env:REBAR_FRAME_RATE = '60'
.\rebar.exe run 'F:\Games\Xbox Series Title\game_scarlett_master.exe' --execute --console series-s
```

Run `rebar.exe config` to see the active data and cache paths. Set `REBAR_DATA_DIR` and `REBAR_CACHE_DIR` to use other locations. The full list is in [`docs/environment-variables.md`](docs/environment-variables.md).

### DLSS 5 Neural Rendering

Neural Rendering is experimental and off by default. It requires native Windows, an active upscaler and a current NVIDIA driver. Install the model under **Build & Tools > Runtimes** and turn it on under **Game Settings > Upscaling** (`neural_rendering`, with its resolution in `neural_rendering_scale`). GeForce RTX 50 and recognized RTX PRO Blackwell workstation and laptop GPUs require a signed NVIDIA model and confirmation from NGX. GeForce RTX 20/30/40 and recognized RTX A-series and RTX Ada workstation and laptop GPUs prefer the signed model and can use the SHA-256-verified openNR fallback with driver 610.88 or newer. A model number alone, such as RTX 5000, does not identify the architecture.

### Native DLSS Frame Generation on RTX 20/30/40/50 (built-in MFG Unlocker)

On NVIDIA RTX GPUs (including RTX 20/30/40 series), the launcher integrates [Universal MFG-Unlocker](https://github.com/dashdogy/MFG-Unlocker) directly alongside NVIDIA Streamline so you get **native DLSS Frame Generation (2×–4×) + NVIDIA Reflex** with much higher visual quality than FSR Frame Generation:

```ini
upscaler = dlss
upscaler_mode = quality
frame_generator = dlss
frame_generation = 2x
reflex = on
```

Game Default (TAAU) uses the game's own upscaler. At 1920×1080 it renders at 1280×720. Existing `upscaler = off` settings keep this behavior.

`upscaler_mode` takes `native` (DLAA with DLSS), `ultra quality`, `quality`, `balanced`, `performance` or `ultra performance`.

For Series S DLAA, select an output resolution up to 2560×1440, then choose DLSS and Native / DLAA. Auto works if it selects DLSS. Native mode is experimental on Series S and falls back to Quality if the memory checks fail.

With DLSS, FSR or XeSS, Auto selects Quality on Series S and Performance on Series X. Scaled render sizes round to whole 16-pixel tiles to keep reflection buffers aligned: at 1920×1080, Quality renders at 1280×720 and Performance renders at 960×544 on either profile (1920×1088 for Series X Performance at 3840×2160). DLAA uses the exact output resolution. The launcher shows the expected input size beside each mode. Open the performance overlay to see the game's actual render and output sizes. The separate DLSS model preset changes how DLSS processes the image.

**XeSS frame generation** requires **Intel XeSS** from **Build & Tools > Runtimes**. Set **Frame generation** to **2x**, then select **XeSS** under **Frame generator** on NVIDIA or AMD. Restart the game. You can keep DLSS as your upscaler. This selects Intel's swap chain and skips MFG Unlocker. It does not load a separate XeSS engine from an external SM86 pack.

FSR is also available for both upscaler and frame generator (`frame_generator = fsr`, `frame_generation = 2x`). Experimental Reflex 2 Frame Warp is covered in [`docs/frame-warp.md`](docs/frame-warp.md).

### PC recommendations and save imports

Open **PC Setup** to check the page file, GPU selection, driver, NVIDIA shader cache profile, hardware-accelerated GPU scheduling, game files, controller remappers, overlays, RAM, disk space and VRAM settings. **Apply all fixes** applies eligible fixes together. Page file and GPU scheduling changes require administrator approval and a restart. **Game Settings > VRAM Fit** estimates whether your settings fit your card and can trim them.

To import saves from another install, open **Saves**. The launcher backs up your current Rebar saves before importing.

### Mods

Open **Mods > Folders** in the launcher and select **Open folder**. Copy trusted `.dll` or `.asi` files directly into `C:\Rebar\mods`. Return to the launcher to refresh the list. Mods can access your files and run code on your PC. Mods in `C:\Rebar\mods` stay in place when you install a new version.

Close the game before switching mods on or off. The next launch uses the enabled files. Check **Logs** for load errors. The optional extra folder is searched first. Duplicate names can be skipped, and ViceHook manages nearby ASI files.

**Native mods** and **VISE** are separate. Disabling native mods leaves VISE active. If VISE is installed, manage its loader, plugins and scripts in its own section. Luau scripts need `vise-luau.asi`. The launcher leaves conflicting files alone. **GTA VI Rich Presence** installs in one click from **Mods > Catalog** or **Settings** and brings VISE with it. If the mod is not installed, Rebar's own Discord application id is the fallback.

For command-line use, `REBAR_MODS_DIR` adds a search folder and `REBAR_NO_MODS=1` disables native mods.

### Ultrawide (built-in VI-Ultrawide)

Turn on **Ultrawide** under **Game Settings > Display** (or set `REBAR_ULTRAWIDE=1`) to play at your monitor's own resolution: 21:9, 32:9 or any other shape, with the HUD and menus laid out for it and the loading art fitted. It is [VI-Ultrawide](https://github.com/outcome/VI-Ultrawide) by **outcome**, built into `rebar.exe` (no `dxgi.dll` needed). Its options (a fixed `res_x`/`res_y` instead of the monitor's, `fov_scale`, `hud_scale`, `disable_upscaling`, ...) are in `ultrawide\uw-options.ini` beside `rebar.exe`, created on the first start with it on. Off by default; 16:9 players need nothing.

**Resolution list.** **Game Settings > Display > Resolution** offers 24 verified output sizes. The 21:9, 32:9, 16:10, 3:2 and 4:3 sizes carry their aspect ratio in the label, so you can find your monitor's shape at a glance.

An explicit **Resolution** (or `REBAR_RESOLUTION`, for example `3440x1440`) takes precedence over `uw-options.ini`. Rebar applies the required aspect and UI fixes automatically using [VI-Ultrawide](https://github.com/outcome/VI-Ultrawide) by **outcome**, built into `rebar.exe` without a separate `dxgi.dll`.

For native display sizing and custom FOV or HUD settings, leave **Resolution** on the game's own size and turn on **Ultrawide** (or set `REBAR_ULTRAWIDE=1` without an explicit resolution). The first launch with this option enabled creates `ultrawide\uw-options.ini` beside `rebar.exe`. Set `res_x` and `res_y` there to override the detected size, or adjust `fov_scale`, `hud_scale` and `disable_upscaling`. The option is off by default.

**Ultrawide and 16:10 monitors:** choose **3440×1440** or a 16:10 size under **Resolution**, or set `REBAR_RESOLUTION` to a preset such as `3440x1440`. These presets use VI-Ultrawide's resolution, aspect ratio and UI fixes automatically, even with the Ultrawide toggle off. They ignore `uw-options.ini`. With **Auto** resolution and Ultrawide on, Rebar keeps the display's native resolution. To return to a standard mode, turn off Ultrawide and choose Default or a 16:9 resolution.

### Mouse and keyboard

Use **F10 > Controls** for aim sensitivity, driving, **Extra PC keys** and **Button icons**. Open **F10 > Key bindings** to remap an action. Select its key, then press a new key or mouse button. Esc cancels and Delete clears the binding. The launcher's keybindings editor shows the same mouse and keyboard switches.

Extra PC keys include **H** for headlights, **G** for quick throw or detonation, **X** to switch shoulders, **Ctrl** to dive and the right mouse button to aim from a vehicle without braking. Controls are adapted from `CNF-Mouse-Keyboard`, `Night6767/NativeKeyboardandMouse`, `Darner` and `larpcity/larp` (GPL-3.0-or-later).

Keep your current controller scheme. With the default keyboard bindings, use **Shift** to run, **Space** to jump or use the handbrake, **Ctrl** to crouch or lean, **N** for the horn, and **Enter** to confirm menus. For automatic repeated taps, bind **Shift** to **Auto-sprint** under **F10 > Key bindings** and choose **Tap** under **F10 > Controls > Sprint input**. To mute controller feedback, set **Vibration & Haptics Strength** to **0** in the game's controller settings.

**Partial trigger pressure:** for a minigame that needs a steady trigger, hold **U** for LT or **O** for RT. Each starts at 50%. For a single-trigger prompt, a vehicle interaction, or a minigame that doesn't detect these keys, hold **Alt** as well (the default **RightStickMouse** modifier).

| Hold | Decrease | Increase |
| --- | --- | --- |
| **U** for LT | **7** | **8** |
| **O** for RT | **9** | **0** |

Use the top row of number keys. Release the number to keep that pressure, then release **U** or **O** to let go of the trigger. You can hold both triggers at different levels. For example, to steady engine RPM, hold **Alt + O**, tap **9** or **0** until the gauge is in range, then keep holding **Alt + O**. Existing key assignments take priority. In detected two-trigger minigames, the mouse buttons also raise pressure gradually while held and lower it on release.

**Slow walk:** Walk is unbound by default. Add `Walk = LAlt` to `bindings.ini` (or bind **Slow Walk** in the launcher's keybindings editor) and hold **Left Alt** while moving on foot. Set `WalkScale` to a fraction (0.1-1.0) or percentage (10%-100%) of full stick travel. The default is 0.3. Values outside the range are clamped. Vehicles, menus, minigames and the radio keep normal movement. With this example and the default `RightStickMouse = Alt`, use **Right Alt** for mouse stick control and partial triggers.

With **Keyboard vehicle controls** on, pilots use **W/S** for throttle, **Shift/Ctrl** for pitch, **Q/E** for yaw and **G** for landing gear. Throttle follows the forward and back bindings. Choose two non-conflicting pitch keys under **F10 > Key bindings > Aircraft** or **Vehicles and aircraft** to keep those keys on throttle. If either direction has no usable key, forward and back control pitch instead.

For a classic PC flight layout, enable **Aircraft bumper yaw** under **F10 > Controls > Aircraft**. Edit the active `bindings.ini`, use **F10 > Key bindings > Aircraft**, or open the vehicle and aircraft keys in the launcher's keybindings editor:

```ini
AircraftYawLeft = A
AircraftYawRight = D
AircraftPitchForward = Num8
AircraftPitchBack = Num5
AircraftRollLeft = Num4
AircraftRollRight = Num6
AircraftFire = Space
AircraftGear = G
```

Yaw, pitch and landing gear bindings apply even when **Aircraft bumper yaw** is off. The switch enables separate roll and fire bindings, the tenkeyless option and controller remapping. Save the file to reload valid changes during play. `Num4` means the numeric keypad, while `4` means the top number row; enable Num Lock for the keypad. Throttle continues to follow `MoveUp` / `MoveDown` (W/S by default), so changing those shared bindings also changes movement and ground-vehicle controls.

`AircraftRollLeft`, `AircraftRollRight` and `AircraftFire` are unbound by default in the launcher. Roll directions accept multiple keys; `AircraftFire` accepts one key. Clear the bindings to keep the original shared roll axis and fire mapping.

Set both roll directions to usable, non-conflicting keys to replace the shared left/right movement axis **only while piloting**. A/D can then supply yaw without also banking. `AircraftFire` sends aircraft weapon fire independently of the yaw keys. On foot, in ground vehicles, as a passenger and in menus, the ordinary bindings remain active. Quick Navigation keeps its menu buttons, and manual right-stick / forced on-foot modes keep their existing behavior.

With **NativeActions** enabled on supported retail build 1.0.2.1, yaw uses dedicated native flight inputs once both directions are connected. Holding the yaw key then no longer sends the virtual X/B buttons shared with phone actions; the explicit cancel binding still works. Until those routes are available, or with native actions disabled, yaw keeps the virtual-pad fallback and can still overlap phone actions.

Leaving the optional roll/fire bindings unassigned preserves the shared roll axis and fire fallback. An incomplete or conflicting roll pair falls back to the shared movement axis. Existing files and the default layout are not rewritten. Keyboard driving must be enabled; some aircraft do not have weapons or retractable landing gear.

**Other shortcuts:** `F5` temporarily use on-foot controls · `F6` lock or unlock the cursor · `F7` switch views · `F8` cycle vehicle camera auto-center · `[` / `]` adjust aim sensitivity · `Alt+Enter` toggle borderless fullscreen.

**Classic PC flight layout on controllers:** enable **Aircraft bumper yaw** in **F10 > Controls** or the launcher's keybindings editor. It is off by default. With **Extra PC keys** enabled and both native yaw routes connected on supported build 1.0.2.1, Xbox **LB/RB** or DualSense **L1/R1** turn the nose. Hold **X** or **Square** for the weapon wheel, and release to close it. **A** or **Cross** fires and confirms. **B** or **Circle** keeps its usual cancel action. Drone races keep the default controls. For a keyboard without a number pad, also enable **Aircraft tenkeyless** to use the keyboard look keys for pitch and roll.

### Photo mode export

Use the game's capture action in photo mode to save a full-size SDR PNG. The file is in the `screenshots` folder under Rebar's active data directory. Run `rebar.exe config` to see the directory, or set `REBAR_DATA_DIR` to choose it. HDR10 captures are converted to SDR for the PNG. The **Photos** page lists these screenshots and your in-game phone photos, exports them, and deletes the one you select.

### Effects

Find these settings under **Game Settings** in the launcher and **F10 > Graphics > Effects** in game. You can also edit `settings.ini`.

- **Motion blur** (`motion_blur`) blurs camera and object movement.
- **Depth of field** (`depth_of_field` / `REBAR_DEPTH_OF_FIELD=0`) keeps everything in focus when off.
- **Colour filter** (`color_filter` in `[picture]`) reduces the yellow cast in the rendered picture. **F10 > Graphics > Effects** and the launcher offer 0% (default, unchanged), 25%, 50%, 75% and 100% (strongest correction). `REBAR_COLOR_FILTER=0..100` overrides the saved choice. Changes take effect live without rebuilding game shaders. The filter also affects UI drawn into the scene. Separately drawn UI stays unchanged.
- **Vignette** (`vignette` / `REBAR_VIGNETTE=0`) darkens the corners. Turning it off rebuilds about 13 shaders at the next launch.
- **Aim and speed vignette** (`aim_vignette` / `REBAR_AIM_VIGNETTE=0`) darkens the corners and changes exposure while aiming or driving fast. Requires version 1.0.2.1.
- **Dark screen edges** (`dark_edges` / `REBAR_DARK_EDGES=0`) darkens the borders. Turn it back on if you see blocky edges.
- **Heat haze** (`heat_haze` / `REBAR_HEAT_HAZE=0`) adds a shimmer above hot surfaces. Turning it off leaves the sky and atmosphere intact.

The five effects below **Motion blur** are experimental and default to **On**.

<a name="performance"></a>
## Performance

Rebar runs vodka's engine, so these are the engine's measured numbers from the vodka project. Measured on an **RTX 3070 8 GB** + **Ryzen 5 7600 (6C/12T)**, Xbox Series S preset, **1920×1080**, **DLSS Quality (Preset K)**, **Hardware Ray Tracing ON**, **Native / Frame Generation OFF**, 8 subrender workers, warm caches:

### vodka v0.4.0 vs LarpCity `v1.2.6-rc.2` (back-to-back warm runs, `-NoCardTimes`)

| Benchmark | **vodka v0.4.0** | LarpCity `v1.2.6-rc.2` (`06c7b857`) | Gain |
| --- | ---: | ---: | ---: |
| **City: Median (120 s open world)** | **`30.4 fps`** (`33.0 ms`) | `25.4 fps` (`39.4 ms`) | **+19.7%** (`+5.0 fps` / `-6.4 ms`) |
| **City: Matched Draws (`8.4k–9.1k`)** | **`29.8 fps`** | `26.0 fps` | **+14.6%** (`+3.8 fps`) |
| **City: 1% Low (p99 frametime)** | **`23.4 fps`** (`42.8 ms`) | `20.4 fps` (`49.1 ms`) | **+14.7%** (`+3.0 fps`) |
| **City: CPU Frame Prep** | **`3.9 ms`** | `6.3 ms` | **-38.1%** (`-2.4 ms`) |
| **Prologue: Median (best of 2 `rc.2`)** | **`47.0 fps`** | `43.2 fps` | **+8.8%** (`+3.8 fps`) |
| **Prologue: 1% Low (p99 frametime)** | **`36.2 fps`** | `33.0 fps` | **+9.7%** (`+3.2 fps`) |
| **Prologue: Peak VRAM** | **`6,122 MB`** | `6,414 MB` | **-292 MB** |

### Deterministic prologue cutscene (historical progression, `-NoCardTimes`)

| Metric / Draw Band | Original `cnf` v2 (`ce75e9b`) | **vodka v0.2.2** | **vodka v0.3.0 (Fat LTO + PGO)** | Gain vs `cnf` v2 |
| --- | --- | --- | --- | --- |
| **Overall Median FPS** | `40.20 fps` (`25.60 ms`) | `49.70 fps` (`20.10 ms`) | **`49.70 fps`** (`20.10 ms`) | **+23.6%** (`-5.50 ms`) |
| **Overall Mean FPS** | `36.34 fps` | `45.59 fps` | **`47.11 fps`** | **+29.6%** |
| **500–2000 draws** (interior / close-ups) | `43.80 fps` (`23.90 ms`) | `52.50 fps` (`19.10 ms`) | **`55.20 fps`** (`18.10 ms`) | **+26.0%** (`-5.80 ms`) |
| **3000–4500 draws** (heavy outdoor / water) | `27.60 fps` (`36.20 ms`) | `35.90 fps` (`27.80 ms`) | **`38.60 fps`** | **+39.9%** |
| **4500–7000 draws** (peak complexity) | `31.50 fps` (`31.70 ms`) | `35.90 fps` (`27.80 ms`) | **`36.90 fps`** | **+17.1%** |
| **Time to World Entry** | `60.5 s` | `52.4 s` | **`42.4 s`** | **-29.9%** (`-18.1 s`) |
| **Peak VRAM** | `7511 MB` | `7428 MB` | **`6415 MB`** | **-1096 MB** |

### Open-world city stress test (`v0.3.0`, 15 s warmup + 120 s measurement, `-NoCardTimes`, 7000+ draws)

- **Overall:** **`33.00 fps` median** (`30.30 ms`), **`32.96 fps` mean**, **`48.4 s` world entry**, **`5867 MB` peak VRAM** (with the NVIDIA DXCache trimmer reclaiming up to **~3.0 GB** of system RAM working set and `sendprep` gaining up to **1.29 ms/frame** of CPU/GPU overlap).
- **By draw band:** `3000–4500`: **`37.70 fps`** · `4500–7000`: **`33.10 fps`** · `7000+`: **`32.00 fps`** (`31.30 ms`).

These figures came from sprints that cut D3D12 command-list submissions from **152.5 to 78 lists/frame** and stripped more than 28,000 static DXIL instructions, then added Fat LTO and Prologue/City PGO (`x86-64-v3`), RT shader flag changes across 81 compute shaders, VRAM `LiveSlab` and `PREFER_FAST_TRACE` DXR acceleration, lock-free descriptor and region hot paths, size-segregated heaps for 8 GB cards, split `sendprep` submissions, and the audio-crackling and RAM/VRAM leak fix pack. See the [vodka changelog](https://github.com/skuza-oss/vodka/blob/main/CHANGELOG.md) for the full list.

### Offline shader prewarming

To pre-translate shaders into the active `REBAR_CACHE_DIR\shaders` cache before launching (also available as **Build & Tools > Prepare shaders** in the launcher):

```powershell
.\rebar.exe prepare-shaders 'F:\Games\Xbox Series Title' --pipelines
```

**Full** prepares every pipeline. **Balanced** prepares compute shaders and graphics shaders used in previous draws. **Fast** translates shaders without preparing pipelines. On the command line, use `--prepare-mode full`, `--prepare-mode balanced` or `--prepare-mode fast`. The CLI defaults to Fast. The existing `--pipelines` flag selects Full and cannot be combined with `--prepare-mode`. Offline preparation also accepts `--console` so Series S prepares the same pipelines it uses in game.

### Diagnosing long frames

For a repeatable GPU crash, set `REBAR_D3D12_DRED=hw` for hardware breadcrumbs on supported devices. This adds diagnostic overhead, so turn it off after collecting the log.

The log reports frame intervals of 65 ms or more after startup. Search for `hitch: frame interval` and `DLSS frame generation: paused`. Times are in milliseconds. The preparation, wait and presentation counters can overlap, so adding them can overstate the delay.

Each hitch report shows the time and volume of data copied from the game's memory during preparation (`copies_ms`, `copies_mb`). `copyback_ms` measures time spent comparing and copying results back, and `copyback_mb` counts the data that changed. Both pairs measure activity between consecutive presents. Worker activity can cross frame boundaries, so compare several reports from the same view before attributing a slowdown to copying or streaming.

Optional environment variables for troubleshooting are listed below. Restart the game after changing one.

| Variable | Effect |
| --- | --- |
| `REBAR_HITCH_MS=100` | Log frames of 100 ms or longer. Set to `0` to disable these reports. |
| `REBAR_LOG_HITCH_DETAIL=1` | Add a `submission detail for long frame` line to each hitch report. The three parts of `prep_ms` cover initial uploads and write tracking (`prep_setup_ms`), list refreshes and snapshots (`prep_refresh_ms`), then remaining uploads and finalization (`prep_send_ms`). `submit_lock_ms` measures acquiring the submission lock. `async_submit_ms` covers CPU work after preparation through the asynchronous queue call. `sync_submit_ms` and `relay_wait_ms` separate synchronous CPU time from relay waits. The top relay reason ranks accumulated time. Work can overlap and cross frame boundaries. |
| `REBAR_HOST_RAM_FLOOR_MB=768` | Skip new optional GPU copies when free system memory drops below 768 MiB. Off by default. Host copies may take more memory and run slower. |
| `REBAR_THIN_PRIORITY=normal` | Restore the previous translator thread priority and Windows power policy. |
| `REBAR_THIN_PRIORITY=normal-unthrottled` | Keep translator threads at normal priority while requesting the same Windows power policy as the default demand mode. Use this to test priority inheritance separately from power throttling. |
| `REBAR_REFLEX_CPU_SLEEP=always` | Let Reflex delay every game tick when it runs directly through the NVIDIA driver. By default (`auto`), Rebar skips that delay and pauses the driver's low latency mode while the processor limits the frame rate and the driver reports idle GPU time, and restores both when the GPU becomes the limit or the driver gives no report. `never` also skips it when the GPU is the limit. Frame generation keeps the delay in every mode. Has no effect when Reflex runs through Streamline. See [which Reflex setting applies](#which-reflex-setting-applies). |
| `REBAR_BG_ECORES=0` | Disable background efficiency-core placement on hybrid CPUs. |
| `REBAR_ADAPTIVE_MIP_LIMITS=1` | Experimental. Allow up to four times as many texture requests per frame after two slow frames. Keeps the game's page budget and returns to normal under RAM or VRAM pressure. Off by default. |
| `REBAR_IN_WORLD_PIPELINE_WORKERS=2` | Limit pipeline workers after startup to two, capped by the startup worker count. |
| `REBAR_D3D12_BG_MODE=no-work` | For NVIDIA crash #1176 on Windows with Developer Mode already enabled, set this before starting the launcher. After startup pipelines drain, look for `D3D12 background processing mode applied` in the log. This stops new D3D12 background shader recompiles and may reduce performance. Remove the variable and restart the launcher to undo it. |
| `REBAR_LAZY_PIPELINES=1` | Skip replay of the full pipeline list. Compute, bake, cull and previously used graphics pipelines still load at startup. Leave Lazy Pipeline Compilation off for the smoothest first visit to a scene. |
| `REBAR_PIPELINE_BANNER=startup` | Show compilation progress only during startup. The hide option still takes precedence. |
| `REBAR_KEEP_GRAPHICS_PIPELINES=base` | Keep extra base pipelines in RAM. `all` adds quad variants. Both can increase startup time and memory use. Extra retention stops below 4 GiB of physical or commit headroom. Leave unset for selective preloading. |
| `REBAR_RR_PREWARM_SR=0` | Skip early creation of the fallback upscaler on high-memory GPUs. |
| `REBAR_ANISO_16=0` | Use the game's own anisotropic filtering instead of 16x, which is on by default. Some pipelines are prepared again at the next start after a change. Same as **16x anisotropic filtering** in F10 and the launcher. While set, the variable wins, but the Windows launcher clears it. |
| `REBAR_FULL_REFLECTIONS=1` | Trace reflections at full detail at every quality level, as the game's own Ultra level does. Off by default. Costs some FPS. Does not rebuild shaders. Same as **Full-detail reflections** in F10 and the launcher. While set, the variable wins, but the Windows launcher clears it. |
| `REBAR_SECONDARY_MIP_BIAS=soft` | Softer textures with upscaling, for less shimmer on fine patterns such as metal grating and fabric. The default, `sharp`, uses the sharpness the game sets for its upscaler. `off` ignores it, which looks blurrier. Does not rebuild shaders. Same as **Texture sharpness** in F10 and the launcher. While set, the variable wins, but the Windows launcher clears it. |
| `REBAR_DLSS_KEEP_SR=1` | Keep Super Resolution resident alongside Ray Reconstruction on all GPUs. By default, idle Super Resolution is released after 3 s of clean Ray Reconstruction to avoid duplicate VRAM use, with a bounded 60 s to 10 min hold backoff if the game alternates rapidly (shortened under severe VRAM pressure). Set `=0` to always release on any GPU. |

<a name="which-reflex-setting-applies"></a>
### Which Reflex setting applies

Before each game tick, the first rule that matches decides whether Reflex may delay it. Frame markers continue whenever Reflex is on.

1. **Reflex is off:** there is no delay and there are no markers. DLSS Frame Generation turns Reflex on when it is set to off. XeSS Frame Generation pauses Reflex unless `REBAR_REFLEX_WITH_XEFG=1` is set.
2. **Reflex runs through Streamline:** the log shows `Reflex: through Streamline`. `REBAR_REFLEX_CPU_SLEEP` has no effect.
   1. `REBAR_SL_REFLEX_SLEEP=1` always allows the delay and `REBAR_SL_REFLEX_SLEEP=0` always skips it.
   2. A frame limit set by `REBAR_SL_REFLEX_LIMIT` keeps the delay.
   3. The delay is skipped while DLSS Frame Generation runs with MFG Unlocker or DLSS INT8. It stays on in all other cases, including native DLSS Frame Generation.
3. **Reflex runs directly through the NVIDIA driver:** frame generation that is requested or running keeps the delay, whatever `REBAR_REFLEX_CPU_SLEEP` says. Otherwise `always`, `never` or `auto` decides. `REBAR_SL_REFLEX_SLEEP` and `REBAR_SL_REFLEX_LIMIT` have no effect.

Scheduling, pipeline retention and long-frame diagnostics incorporate work from [recompdev/Tequila v0.1.0](https://github.com/recompdev/tequila/tree/b1bafc74a939a183e36f98b175cb277c15a50b1f) under the GNU GPL.

<a name="fast-self-diagnosis-most-common-issues"></a>
<p align="center"><img src="docs/images/readme/banner-diagnosis.png?v=3" alt="Fast Self-Diagnosis (Most Common Issues)" width="100%"></p>

| Symptom / Error | Cause & Fix |
|---|---|
| **`exit -2005270523`** (`0x887A0005` after loading screen) | **GPU Device Removed.** On NVIDIA, run **PC Setup / Game Settings > Shader heap** (`rebar.exe nv-profile` as admin). On 8-12 GB VRAM cards, use **Series S** and lower `--stream-budget` if needed. |
| **`exit -1073741819`** (`0xC0000005` on AMD during shader compile) | Update your AMD driver and clear the shader cache (**Build & Tools > Open cache**). |
| **`exit -1073740791`** (`WaterTarget: no host copy`) | **Wrong GPU or out of VRAM.** Assign `rebar.exe` to **High Performance** in Windows Graphics Settings and use **Series S**. |
| **`Error: no replacement shaders`** | Check free disk space for `%LOCALAPPDATA%\rebar\shader-replace\` or clear any stale `REBAR_SHADER_REPLACE` override in **Settings**. |
| **Input doesn't respond at startup** | Wait for the shader/pipeline compilation bar to finish; for DualSense, close Steam and DS4Windows. |

<a name="whats-added-in-rebar"></a>
<p align="center"><img src="docs/images/readme/banner-added.png?v=3" alt="What's Added in Rebar" width="100%"></p>

Rebar runs **vodka (`v0.9.0`)** as its engine backend (zero dual-upstream merge compromises), plus Rebar's own launcher, packaging, and seven small engine patches:

### Vodka `v0.9.0` engine backend (unmodified except the patches below)
- **v0.9.0 engine:** smooth frame pacing (adaptive, on by default) with the high-resolution frame timer and triple-buffered swap chains, Reflex auto-sleep changes, DirectStorage zlib cache limits and streaming fixes for driving, live DLSS 5 Neural Rendering tuning (style, strength, detail, local tone, skin detail, auto mask, preset, up to 3 passes), texture sharpness, 16x anisotropic filtering, full-detail reflections, a colour filter, a configurable overlay key, the new aspect ratios and sizes, and the lighting and shader fixes in its changelog.
- **v0.8.0 / v0.8.1 engine:** CPU and VRAM work, AMD RDNA 4 ray-query guards, RCAS/CAS/NIS sharpening, redesigned F9/F10 overlays, the calibrated `vram-model.json` advisor, and the 0.8.1 Auto+Ultrawide native-resolution fix. Rebar keeps the engine files `launcher/src/theme.css`, `launcher/src/vram-model.json` and `scripts/evidence/` that vodka 0.8 compiles or tests against.
- **GPU, VRAM & PGO Wave 1-3 performance:** isolated 16 MiB Geometry tile heaps and 32 MiB small-card heaps, 4 MiB producer-segregated copy slabs, batched texture descriptor remakes with private SRV dedup, L1 StagedMemo & FlatBundleCache, ordered mixed barrier coalescing, async-compute overlap, lock-free MIPS deferral, zero-`vzeroupper` safecopy, SplitMix64 texture-reader sharding, and opt-in `pgo-flush` support.
- **Shaders & cache:** 5-profile checked translation digest tables (25,904 programs across NVIDIA / AMD / RDNA2 / RDNA4 / Wine), unified `TranslatorPolicy` + `EffectiveSettings`, per-profile output-digest keying, offline/lazy PSO crash journal, Wave32 lane mask, native AMD glass rule, water lighting replacement, and release fat-LTO `x86-64-v3` builds.
- **Audio & Storage:** AVX2+FMA DSP convolver/FFT, release RTCD/AVX2 `rebar-opus`, 64-bit XMA bit reservoir + SIMD `to_i16`, persistent plain-ZLIB DirectStorage store with 8 GiB cap and off-lock inflate eviction.
- **Upscaling, Frame Generation & Display:** DLSS (presets, mip bias, Ray Reconstruction, INT8 on RTX 20/30, Streamline DLSS-G 2x-6x with MFG Unlocker), FSR 3.1/4, Intel XeSS & XeFG, NVIDIA Reflex & experimental Reflex 2 Frame Warp, HDR10, Photo Mode PNG export, built-in ultrawide, per-stick sensitivity & curves, raw-thread MnK, native DualSense HID & optional SDL3, and F9/F10 in-game overlay & menu.

### Engine patches carried on every sync (`sync/patches/`)
Every Rebar change to a vodka file is a numbered patch that the sync applies to each new vodka commit, and `python sync\engine-patch.py --check` reports any vodka file that differs from what the sync would write:
- **`0001-unlimited-fps.patch`:** the frame generation output ceiling and release-build figures below.
- **`0002-rebar-overlay-logo-and-theme.patch`:** the Rebar logo and the Rebar theme (the launcher's colours, now the default) in the F9 and F10 overlay.
- **`0003-frame-generation-5x-6x.patch`:** the F10 menu takes `5x` and `6x` frame generation. `0006` supersedes it.
- **`0004-upscaler-mode-names.patch`:** the F10 menu reads the launcher's upscaler mode names (`native`, `quality`, ...) as well as scales.
- **`0005-resolution-names.patch`:** the game reads the resolution names the launcher sends (`1440p`, `4k`, ...), so 1440p no longer boots as 4K.
- **`0006-frame-generation-up-to-6x.patch`:** DLSS frame generation goes up to 6x (five generated pictures to each of the title's frames), stepping down to what the card and driver take. XeSS keeps 4x and FSR 2x.
- **`0007-dlss-enabler-and-f9-counts.patch`:** the DLSS Enabler frame generation row (1x-6x through nvngx.ini), OptiScaler 1x-6x, and an F9 panel that counts the add-on's frames from the swap chain.

Vodka's `REBAR_FRAME_RATE` already accepts `1..=1000`. Patch `0001` spans three files (`frame.rs`, `dlssfg.rs`, `host.rs`):
- **Frame generation 1000/s output ceiling (`frame.rs`):** lengthens the base frame interval only when `base_fps * (1 + generated)` would exceed `OUTPUT_CEILING_FPS = 1000`, preventing 2000-4000 FPS menu runaways under uncapped frame generation.
- **Release-build FG figures (`dlssfg.rs`, `host.rs`):** emits the per-second frame generation summary at `info` level in release builds (not only `diagnostics` builds) so the launcher's live FPS readout works in release builds.

### Rebar's launcher & packaging
- **Single-file `rebar.exe`:** embeds the WPF launcher (`launcher/`), Rebar's vodka-matched reference profiles (`docs/launchers/`, `docs/environment-variables.md`), runtime fetch scripts (`scripts/get/`), and compiled replacement shaders (`target/shader-replace/`).
- **Release zips with `INSTALL.bat`:** one `scripts\build\build.ps1` run writes `builds\rebar-<version>-release\` and `packages\rebar-<version>-release.zip`, each folder holding `INSTALL.bat`, `rebar.exe` and a plain `README.txt` that carries the changelog. The launcher updates itself from the `Rebar-v*` zip.
- **Managed mods that survive updates:** VISE, GTA VI Rich Presence and other managed installs live in `C:\Rebar\mods`, so a new version folder keeps them. VISE's files sit in the root of that folder, as they do beside `rebar.exe`, and Rebar does not load them from there a second time. A build folder holds its own copy of Rebar\mods, laid out the same way: plugins, profiles, scripts, the loose mod files, and each mod's own folder sit directly in the build (real folders, not links), and VISE's xinput1_4.dll and the other runtime files sit beside `rebar.exe`. A mod package is installed from the top down: its own plugins, scripts, profiles and mods folders are kept, and a bare .asi still lands in plugins. A loose .asi in C:\Rebar\mods is moved there. Rebar refreshes the copy at launch and when you open Mods: a mod removed from C:\Rebar\mods is removed from the build, and a file you add to the build's own folder is taken into C:\Rebar\mods.
- **Responsive launcher:** the dusk intro is the first paint and plays smoothly, every page opens at once and fills in as content is ready, and heavy checks run in the background.
- **Vodka 0.8 launcher features folded into the WPF launcher:** NIS sharpening, the 0.8 overlay themes and overlay options, `--console` on offline shader preparation, profile import names and validation, Auto+Ultrawide native resolution, PS5 Pro as Series X plus the Pro detail set, Neural Rendering, remembered window size, automatic runtime installs, and the calibrated VRAM fit model.
- **Launcher settings that match the game:** the launcher sends the sizes and words the engine reads (`ConvertTo-EngineResolution`, the game's own resolution list, preset letters, density caps), leaves off the Game Settings rows for switches nothing in the engine reads, and a test (`launcher\tests\Engine.Tests.ps1`) scans the engine's sources so neither list goes stale.
- **Launcher features since the first Rebar build:** the Mods Manager, Port Status, saves manager with backups, Photos gallery with Delete, Discord Rich Presence with a one-click GTA VI Rich Presence install, PC Setup, What's New, 19 languages, the dusk intro, and the **Borderless: keep compositing** option.
- **Guided batch launchers (`bat/`):** `Rebar.bat` and `Runtimes.bat` with Xbox/PlayStation detection and a silent `choice` helper.

<a name="the-sync-program"></a>
<p align="center"><img src="docs/images/readme/banner-sync.png?v=3" alt="The Sync Program" width="100%"></p>

New vodka engine releases, taken from the [vodka mirror](https://git.gtahub.st/github/skuza-oss--vodka), enter Rebar in one command:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File sync\take-vodka.ps1
```

- **Pulls fresh vodka** from the mirror into `D:\GTA 6\sources\vodka` and fetches `upstream` (that local clone) into `src\rebar`.
- **Always up to date with vodka:** builds each renamed commit in a temp worktree after `git merge -s ours --no-commit <vodka-sha>` so vodka's real commit SHA is always a direct ancestor of `main` (`git rev-list --left-right --count upstream/main...main` prints `0` on the left).
- **Mechanical rename only:** `sync\vodka-sync.py` drops colliding vodka-only directories (`launcher/`, `scripts/`, `.github/`, `.agents/`, `evals/`, `README.md`, `CHANGELOG.md`, `CLAUDE.md`, `CONTRIBUTING.md`, `AGENTS.md`) except `launcher/src/theme.css`, `launcher/src/vram-model.json` and `scripts/evidence/`, applies the engine patches in `sync\patches` (every Rebar change to a vodka file lives there; `python sync\engine-patch.py --check` lists any that does not), and renames `larp` + `vodka` to `rebar` with zero scrub overhead.
- **Auto-repins `v072_cache_compat.rs`:** updates renamed Rust source BLAKE3 pins automatically after merge so `cargo test` stays green on every sync.
- **Keeps What's New current:** `sync\update-relnotes.ps1` writes launcher release notes for each new version and regenerates `launcher\relnotes\CHANGELOG.txt`, the plain changelog that ships in each package `README.txt`.

Details: [`sync/README.md`](sync/README.md).

<a name="building-from-source"></a>
<p align="center"><img src="docs/images/readme/banner-building.png?v=3" alt="Building from Source" width="100%"></p>

Requirements: Windows 10/11 x64, Rust (`stable`, pinned by `rust-toolchain.toml`), Visual Studio 2022 C&#43;&#43; Build Tools, and Windows 10/11 SDK (`dxc.exe`). Set `DXC` to select a specific compiler.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build\verify.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build\build.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File launcher\Rebar.ps1 -SelfTest
```

`scripts\build\build.ps1` builds and packages in one run: `builds\rebar-0.9.0-release\rebar.exe` (single file with launcher, reference files, fetch scripts, and compiled replacement shaders embedded) and `packages\rebar-0.9.0-release.zip`. `launcher\Rebar.ps1 -SelfTest` runs the launcher's own test suite and does not need game files.

The launcher gallery is rendered from the launcher itself, headless, with folder paths and hardware blurred and each picture at its own gradient phase. To refresh it after a UI change (needs Python with Pillow):

```powershell
powershell -Sta -NoProfile -ExecutionPolicy Bypass -File scripts\build\launcher-shots.ps1 -Out $env:TEMP\rebar-shots
python -I scripts\build\launcher-gallery.py . $env:TEMP\rebar-shots
```

Keep `shader-replace` beside `rebar.exe` when moving a build. If you use a custom Cargo target directory, build with that directory selected to stage the matching shaders. You can also point `REBAR_SHADER_REPLACE` to an existing compiled shader folder. Keep Cargo build outputs separate for each checkout: sharing a target directory between checkouts can reuse stale binaries. Replacement shaders compile with up to four DXC workers. Use `cargo build -j 1` to compile them serially.

A launch from the repository root in PowerShell (matching vodka's defaults):

```powershell
& .\target\release\rebar.exe run "C:\path\to\game_scarlett_master.exe" --execute --console series-s -- -skipToIIS
```

<a name="credits-contributors--license"></a>
<p align="center"><img src="docs/images/readme/banner-credits.png?v=3" alt="Credits, Contributors & License" width="100%"></p>

Rebar is built directly on [**vodka**](https://git.gtahub.st/github/skuza-oss--vodka) by **SKUZA (`@skuza-oss`)** and all vodka and upstream Xbox Series compatibility-layer contributors (including **Marvisak**, **ivall**, **ZiZc3**, **outcome**, **dashdogy**, **SpaYco**, **RicerBoy**, **Androtim**, **CaullenOmdahl**, and the wider community).

Licensed under **GPL-3.0-or-later**. Third-party source retains its upstream notices. Publish each binary release alongside equivalent access to the complete corresponding source for that exact build at no additional charge, including its build scripts, shader sources, and launcher sources. See [LICENSE](LICENSE) and [GPLv3 section 6](https://www.gnu.org/licenses/gpl-3.0.html#section6).

- **VIctory**, by Marvisak and contributors, provides the original Xbox Series compatibility layer. [VIctory](https://github.com/Marvisak/VIctory).
- **XCL**, by ivall and contributors, served as a reference for title behavior. The resulting fixes were written in VIctory's code. [XCL](https://github.com/ivall/xcl).
- **[@frizzynero](https://github.com/nerofrizzy)** (GitHub nerofrizzy) contributed the ideas and implementation behind the shader cache write fallback and opt-in sun-shadow tile packing adapted from [Whiskey v0.1.1](https://github.com/nerofrizzy/Whiskey/releases/tag/v0.1.1).
- **[oVolkra](https://github.com/skuza-oss/vodka/pull/991)** corrected the layout of 3D texture mip levels across depth blocks in vodka and [LarpCity](https://github.com/larpcity/larp/pull/4123).
- **[wh0am-i](https://github.com/skuza-oss/vodka/pull/1314)** contributed the design for retaining warm pipeline lists across configurations.
- **[borxR](https://github.com/skuza-oss/vodka/pull/1324)** contributed save read size checks.
- **[YCX81](https://github.com/skuza-oss/vodka/pull/1327)** contributed launcher diagnostics for fatal missing imports.
- **[CreativeNa](https://github.com/skuza-oss/vodka/issues/1323)** reported a compiler compatibility problem in two replacement shaders.
- **[VGLALALA](https://github.com/VGLALALA/vodka-rdna/pull/63)** identified five pixel shaders for the optional Radeon discard workaround.
- **[joshdude/PengVIn](https://git.gtahub.st/joshdude/PengVIn)** (GPL-3.0-or-later) provided the basis for Linux PCIe and Resizable BAR diagnostics, log search that ignores ANSI escape sequences, and the sharded texture layout cache.
- **[larp-more-better](https://github.com/larp-more-better/larp-more-better)** (GPL-3.0-or-later): **EmanuelErnesto** provided single-pass mip-0 detiling and direct plain-file DirectStorage reads (larp-more-better PR #219).
- **[geektechniquestudios](https://github.com/larpcity/larp/pull/2998)** developed the fog tile bounds fix, ported to vodka by **[rinsrevenge](https://github.com/skuza-oss/vodka/pull/404)**.
- **Darner**, by TrustNo1 and contributors, provided mouse and keyboard bindings, 1:1 mouse look, map and menu hooks, and post-processing shader/hook strips (`depth_of_field`, `vignette`, `aim_vignette`, `dark_edges`, originally by way of VIda and ZiZc3's VI-Patch) ported from `v2026.12.04.01`. Darner also provided the benchmark baseline. [Darner](https://git.gtahub.st/TrustNo1/Darner).
- **larp (CNF build)** and its contributors provided the direct source base for vodka. [CNF-larp-GTA-6](https://github.com/roystonfernz21/CNF-larp-GTA-6).
- **Community Enhanced larp** (`gamingwithhomie/larp`) and its contributors provided several ported correctness, stability, performance, and screen-effect toggles (save recovery, indirect-record validation, BC7 dictionary decoding, GPU buffer sync/readback, `Wait32BitValueX` mask, Chapter 1 hang fix, upload deduplication, VRAM/RT/query optimizations, and PR #591 screen-effect wiring). [gamingwithhomie/larp](https://github.com/gamingwithhomie/larp).
- **VI-Ultrawide**, by outcome, provides ultrawide and any-resolution support with a scaled HUD (v0.1.9, built in as `crates/rebar-ultrawide`). [outcome/VI-Ultrawide](https://github.com/outcome/VI-Ultrawide).
- **Universal MFG-Unlocker** (`dashdogy/MFG-Unlocker`), downloaded on demand with pinned SHA-256 verification by the launcher and `scripts/get/get-runtimes.ps1`, unlocks native Streamline DLSS Frame Generation on RTX 20/30/40 GPUs. [dashdogy/MFG-Unlocker](https://github.com/dashdogy/MFG-Unlocker).
- **OceanDrive**, by SpaYco and contributors (GPL-3.0), provided async depth-tested geometry / depth-only / shadow / quad-mask PSO compilation, slow PSO stall diagnostics, Series S native TAAU upscaler fallback, and automatic NVIDIA shader-heap profile setup. [OceanDrive](https://oceanport.site/SpaYco/OceanDrive).
- **Upstream `larpcity/larp`** contributors (GPL-3.0-or-later) provided dozens of ported CPU/GPU/DXR/shader/correctness improvements integrated across vodka `v0.3.0`–`v0.4.0`. [larpcity/larp](https://github.com/larpcity/larp).
- **GIMZZY** (`GimzzyLarpSrcV3.0.0`, GPL-3.0-or-later) provided the audio crackling fix suite, RAM/VRAM leak and settle-hitch cures, GPU overlap/RT improvements (`sendprep`, `placeline`, `REBAR_RT_FAST_TRACE`), and `rebar-shader` passes (`meshexact`, `interphigh`, `f16native`).
- **DropItLikeItsHot** (`RicerBoy/DropItLikeItsHot`, GPL-3.0-or-later), **MiniXS** (`Androtim/MiniXS`, GPL-3.0-or-later), and **Boxon** (`CaullenOmdahl/Boxon`, GPL-3.0-or-later) provided `REBAR_FILLED_LEVELS`, `DILIH_CULL_FIRST` (`cullwatch`, ported as `cullfirst` / `REBAR_CULL_FIRST` to wait for depth-pyramid and culling pipelines), the `descriptor::remake` / `with_host_or_pending` fixes, 64-way address-striped `watch.rs` + 4 KiB dirty tracking + 2 MiB `cold_skip` + hybrid `frame.rs` spin-sleep + dynamic MMCSS `"Games"` worker boost.
