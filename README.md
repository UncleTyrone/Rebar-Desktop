<p align="center"><img src="docs/images/readme/hero.png?v=3" alt="Rebar" width="100%"></p>

<div align="center">

[![Latest Release](https://img.shields.io/github/v/release/UncleTyrone/rebar-main?include_prereleases&filter=Rebar-*&label=latest%20Rebar)](https://github.com/UncleTyrone/rebar-main/releases)
[![Upstream: skuza-oss/vodka](https://img.shields.io/badge/upstream-skuza--oss%2Fvodka-blue)](https://github.com/skuza-oss/vodka)
[![License: GPL-3.0-or-later](https://img.shields.io/badge/license-GPL--3.0--or--later-blue.svg)](LICENSE)

</div>

**Rebar** is a fork of [**vodka**](https://github.com/skuza-oss/vodka) (`v0.8.1`) that runs an Xbox Series title natively on Windows from files the user supplies. It maps the title into a host process, binds its console imports, and translates its RDNA2 shaders to PC DXIL — carrying vodka's entire performance-tuned engine unchanged (with only Rebar's unlimited-FPS patch layered on top) and bundling Rebar's own single-file WPF launcher.

**This repository contains no game files, code or assets.** You need your own copy of the game. It is not affiliated with or endorsed by the game's developer or publisher.

<a name="releases"></a><a name="one-file-rebarexe"></a>
<p align="center"><img src="docs/images/readme/banner-release.png?v=3" alt="Releases: One File" width="100%"></p>

A Rebar release is **one file: `rebar.exe`**. There is no zip, no `.cmd` launcher, and no `bin\`, `dlss\`, `fsr\`, `D3D12\` or `shader-replace\` folder to unpack. Put `rebar.exe` in any folder you like and double-click it: the launcher opens, and it gets everything else the game needs.

**GitHub tag scheme.** Product releases are tagged **`Rebar-v` + vodka's version** (for example `Rebar-v0.8.1`). The launcher's **Check for updates** only considers `Rebar-v*` releases and prefers a `rebar.exe` asset. Plain `v*` tags on this repo mirror upstream `skuza-oss/vodka` history, not product downloads.

| What | Where |
|---|---|
| **Release tag** | `Rebar-v` + version (e.g. `Rebar-v0.8.1`). |
| **In the release** | `rebar.exe`, nothing else. |
| **Packed inside `rebar.exe`** | The WPF launcher, the compiled replacement shaders, the reference launch profiles and switch catalog (matching vodka's defaults), and the runtime download scripts (`scripts/get/`). |
| **Unpacked at first start** | The launcher into `%LOCALAPPDATA%\rebar\launcher`, the shaders into `%LOCALAPPDATA%\rebar\shader-replace\`. Nothing is written beside `rebar.exe` for this. |
| **Downloaded by the launcher** | Only when you agree, each from its vendor, and verified before use: the **D3D12 Agility SDK** (`D3D12\` beside `rebar.exe`), **NVIDIA DLSS and Streamline** (`%LOCALAPPDATA%\rebar\dlss`), **AMD FSR** (`%LOCALAPPDATA%\rebar\fsr`) and the **MFG Unlocker** (`%LOCALAPPDATA%\rebar\mfg`). **Build & Tools > Runtimes > Fetch missing** gets the rest at any time. |
| **Your data** | `C:\Rebar` by default (**Settings > Folders** moves it): `data\` (saves and `settings.ini`, under `data\7952987A\`), `cache\`, `options.ini`, `controls.ini`, and `rebar-launcher-settings.json`. |
| **Updating** | Download the new `rebar.exe` from the newest `Rebar-v*` release (or use **Check for updates** in the launcher) and replace the old one. Saves, settings, the shader cache and the downloaded runtimes stay where they are. |

`rebar.exe` needs the [Visual C&#43;&#43; 2015-2022 x64 Redistributable](https://aka.ms/vs/17/release/vc_redist.x64.exe), which most PCs already have; install it if `rebar.exe` does not start.

<a name="the-launcher"></a>
<p align="center"><img src="docs/images/readme/banner-launcher.png?v=3" alt="The Launcher" width="100%"></p>

The WPF launcher packs everything into `rebar.exe`: launching with vodka's exact defaults (`--console series-s`, auto subrender workers, `-- -skipToIIS`, `REBAR_RT=hardware`), configuration, runtimes, NVIDIA shader heap setup (`rebar.exe nv-profile`), game-file checks, mods, add-on ownership, logs, and save backups.

<p align="center">
  <img src="docs/images/readme/launcher-play.png" alt="The launcher: Play" width="49%">
  <img src="docs/images/readme/launcher-game-settings.png" alt="The launcher: Game Settings" width="49%">
</p>

The launcher has ten pages:

| Page | What it does |
|---|---|
| **Play** | **Build** (`rebar.exe`), **Game** (folder containing `game_scarlett_master.exe`), **Block (admin)** firewall containment, **Presets & player** (**Series S** default matching vodka, or **Series X** for 16 GB+ VRAM), **Logging**, **During play** (FPS overlay, F9 panel, skip intro `-skipToIIS`, minimise), **Launch** (**Preload pipelines**, **LAUNCH**, **STOP**, live FPS readout), and **Command** (**Copy argv**). |
| **PC Setup** | Checks pagefile, GPU/VRAM, NVIDIA driver age, console preset, NVIDIA shader heap (`rebar.exe nv-profile`), Windows High Performance GPU assignment, HAGS, game files, key remappers, overlays, RAM/disk headroom, CPU AVX2, and foreign shader packs. |
| **Saves** | Imports saves from other installs, automatically backs up saves before launch when changed (keeping 1 to 50 backups), and restores selected backups. |
| **DLC Unlocker** | Composes owned Xbox add-on flags into `REBAR_OWNED` at launch (no DLC files are downloaded). |
| **Mods** | Manages `.dll` / `.asi` mods in `%LOCALAPPDATA%\rebar\mods` with per-mod toggle and **Disable all native mods** (`REBAR_NO_MODS=1`). |
| **Game Settings** | Named settings for vodka's `REBAR_*` switches plus in-game `settings.ini` options (**In-game** and **Quality**, generated directly from `crates/rebar-game/src/settings.rs`), NVIDIA shader heap apply, OptiScaler / MFG Unlocker / Streamline helpers, and `bindings.ini` picker. |
| **Hash Check** | Read-only SHA-256 verification of the files in your game folder. |
| **Build & Tools** | Compiles `rebar.exe` from source, runs offline shader/pipeline preparation (`prepare-shaders`), manages runtimes (**Fetch missing** / **Re-check**), and provides a command console for `rebar.exe` subcommands. |
| **Logs** | Run history, live run stats (time, memory, FPS), logs and save-backups folders, screenshots, and redacted log archive export. |
| **Settings** | **Check for updates** (`Rebar-v*` releases on `UncleTyrone/rebar-main`), folder paths, memory guard, raw `REBAR_*` switch overrides, and machine locks. |

`rebar.exe <command>` (`run`, `prepare-shaders`, `config`, `nv-profile`, `translate`, `inspect`, `census`, `shader-info`, `lib-exports`, `shader-manifest`) also works directly from a terminal: see [`docs/environment-variables.md`](docs/environment-variables.md).

<a name="documentation-hub"></a>
<p align="center"><img src="docs/images/readme/banner-docs.png?v=3" alt="Documentation Hub" width="100%"></p>

| Guide | What It Covers |
|---|---|
| **[Releases: One File](#releases)** | Single-file `rebar.exe`, embedded launcher/shaders, runtime downloads, data paths |
| **[The Launcher](#the-launcher)** | The ten WPF launcher pages and `bat/` guided batch launchers |
| **[What's Added in Rebar](#whats-added-in-rebar)** | Vodka `v0.8.1` engine backend + Rebar launcher + unlimited-FPS patch |
| **[The Sync Program](#the-sync-program)** | How `sync\take-vodka.ps1` tracks `skuza-oss/vodka` with 0 commits behind upstream |
| **[CLI & Environment Variables Reference](docs/environment-variables.md)** | `rebar.exe` commands and vodka's `REBAR_*` environment switches |
| **[Frame Warp (Reflex 2)](docs/frame-warp.md)** | Async reprojection / Frame Warp details and toggles |
| **[CPU Replay](docs/cpu-replay.md)** & **[GPU Replay](docs/gpu-replay.md)** | Offline replay & visual regression guides ([visual-regression.md](docs/visual-regression.md)) |
| **[Sync Internals](sync/README.md)** | Pure-vodka sync pipeline, ownership rules, and `0001-unlimited-fps.patch` |

<a name="5-step-quick-start"></a>
<p align="center"><img src="docs/images/readme/banner-quick-start.png?v=3" alt="Quick Start" width="100%"></p>

**You need:** Windows 10 or 11 x64, a CPU with AVX2 (x86-64-v3), a GPU with DirectX 12 ray tracing 1.1, mesh shaders and barycentrics, 16 GB+ RAM, 20 GB free on the cache drive, and your own copy of the game.

1. **Download `rebar.exe`** from the newest [**`Rebar-v*` release**](https://github.com/UncleTyrone/rebar-main/releases) and put it in any folder you like.
2. **Double-click `rebar.exe`.** The WPF launcher opens.
3. **On Play, set your game folder** (**Browse...**: the unpacked folder containing `game_scarlett_master.exe` and the `.rpf` files). Console defaults to **Series S** (matching vodka; switch to **Series X** on 16 GB+ VRAM cards if desired).
4. **Open PC Setup.** Fix any yellow or red checks (**Apply all fixes**). On NVIDIA, run the shader heap fix (`rebar.exe nv-profile`, elevated once). On laptops / dual-GPU PCs, set `rebar.exe` to **High Performance** GPU.
5. **Accept the runtime downloads** your settings need (D3D12 Agility SDK, DLSS / Streamline, FSR, MFG Unlocker).
6. **Press Block (admin), then LAUNCH.** Wait for the shader compilation bar at the top of the game window to reach 100% (or run **Preload pipelines** ahead of time).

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

Rebar runs **pure vodka (`v0.8.1`)** as its engine backend — zero dual-upstream merge compromises — plus Rebar's own launcher, packaging, and one surgical engine patch:

### Vodka `v0.8.1` engine backend (unmodified except patch 0001)
- **v0.8.0 / v0.8.1 engine:** CPU and VRAM work, AMD RDNA 4 ray-query guards, RCAS/CAS/NIS sharpening, redesigned F9/F10 overlays, the calibrated `vram-model.json` advisor, and the 0.8.1 Auto+Ultrawide native-resolution fix. Rebar keeps the engine files `launcher/src/theme.css`, `launcher/src/vram-model.json` and `scripts/evidence/` that vodka 0.8 compiles or tests against.
- **GPU, VRAM & PGO Wave 1-3 performance:** isolated 16 MiB Geometry tile heaps and 32 MiB small-card heaps, 4 MiB producer-segregated copy slabs, batched texture descriptor remakes with private SRV dedup, L1 StagedMemo & FlatBundleCache, ordered mixed barrier coalescing, async-compute overlap, lock-free MIPS deferral, zero-`vzeroupper` safecopy, SplitMix64 texture-reader sharding, and opt-in `pgo-flush` support.
- **Shaders & cache:** 5-profile checked translation digest tables (25,904 programs across NVIDIA / AMD / RDNA2 / RDNA4 / Wine), unified `TranslatorPolicy` + `EffectiveSettings`, per-profile output-digest keying, offline/lazy PSO crash journal, Wave32 lane mask, native AMD glass rule, water lighting replacement, and release fat-LTO `x86-64-v3` builds.
- **Audio & Storage:** AVX2+FMA DSP convolver/FFT, release RTCD/AVX2 `rebar-opus`, 64-bit XMA bit reservoir + SIMD `to_i16`, persistent plain-ZLIB DirectStorage store with 8 GiB cap and off-lock inflate eviction.
- **Upscaling, Frame Generation & Display:** DLSS (presets, mip bias, Ray Reconstruction, INT8 on RTX 20/30, Streamline DLSS-G 2x-6x with MFG Unlocker), FSR 3.1/4, Intel XeSS & XeFG, NVIDIA Reflex & experimental Reflex 2 Frame Warp, HDR10, Photo Mode PNG export, built-in ultrawide, per-stick sensitivity & curves, raw-thread MnK, native DualSense HID & optional SDL3, and F9/F10 in-game overlay & menu.

### Engine patch carried on every sync (`sync/patches/0001-unlimited-fps.patch`)
Vodka's `REBAR_FRAME_RATE` already accepts `1..=1000`. Rebar carries one minimal patch (`0001-unlimited-fps.patch`) across three files (`frame.rs`, `dlssfg.rs`, `host.rs`):
- **Frame generation 1000/s output ceiling (`frame.rs`):** lengthens the base frame interval only when `base_fps * (1 + generated)` would exceed `OUTPUT_CEILING_FPS = 1000`, preventing 2000-4000 FPS menu runaways under uncapped frame generation.
- **Release-build FG figures (`dlssfg.rs`, `host.rs`):** emits the per-second frame generation summary at `info` level in release builds (not only `diagnostics` builds) so the launcher's live FPS readout works in release builds.

### Rebar's launcher & packaging
- **Single-file `rebar.exe`:** embeds the WPF launcher (`launcher/`), Rebar's vodka-matched reference profiles (`docs/launchers/`, `docs/environment-variables.md`), runtime fetch scripts (`scripts/get/`), and compiled replacement shaders (`target/shader-replace/`).
- **Vodka 0.8 launcher features folded into the WPF launcher:** NIS sharpening, the 0.8 overlay themes, `--console` on offline shader preparation, profile import names and validation, Auto+Ultrawide native resolution, PS5 Pro as Series X plus the Pro detail set, and the calibrated VRAM fit model.
- **Guided batch launchers (`bat/`):** `Rebar.bat` and `Runtimes.bat` with Xbox/PlayStation detection and a silent `choice` helper.

<a name="the-sync-program"></a>
<p align="center"><img src="docs/images/readme/banner-sync.png?v=3" alt="The Sync Program" width="100%"></p>

Upstream engine updates from [`skuza-oss/vodka`](https://github.com/skuza-oss/vodka) enter Rebar in one command:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File sync\take-vodka.ps1
```

- **Pulls fresh vodka** into `D:\GTA 6\sources\vodka` and fetches `upstream` into `src\rebar`.
- **0 commits behind upstream:** builds each renamed commit in a temp worktree after `git merge -s ours --no-commit <vodka-sha>` so `skuza-oss/vodka`'s real commit SHA is always a direct ancestor of `main` (`git rev-list --left-right --count upstream/main...main` prints `0` on the left).
- **Mechanical rename only:** `sync\vodka-sync.py` drops colliding vodka-only directories (`launcher/`, `scripts/`, `.github/`, `.agents/`, `evals/`, `README.md`, `CHANGELOG.md`, `CLAUDE.md`, `CONTRIBUTING.md`, `AGENTS.md`) except `launcher/src/theme.css`, `launcher/src/vram-model.json` and `scripts/evidence/`, applies `sync\patches\0001-unlimited-fps.patch`, and renames `larp` + `vodka` to `rebar` with zero scrub overhead.
- **Auto-repins `v072_cache_compat.rs`:** updates renamed Rust source BLAKE3 pins automatically after merge so `cargo test` stays green on every sync.

Details: [`sync/README.md`](sync/README.md).

<a name="building-from-source"></a>
<p align="center"><img src="docs/images/readme/banner-building.png?v=3" alt="Building from Source" width="100%"></p>

Requirements: Windows 10/11 x64, Rust (`stable`), Visual Studio 2022 C&#43;&#43; Build Tools, and Windows 10/11 SDK (`dxc.exe`).

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build\verify.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build\build.ps1
```

`scripts\build\build.ps1` produces `builds\rebar-0.8.1-release\rebar.exe` (single file with launcher, reference files, fetch scripts, and compiled replacement shaders embedded).

A launch from the repository root in PowerShell (matching vodka's defaults):

```powershell
& .\target\release\rebar.exe run "C:\path\to\game_scarlett_master.exe" --execute --console series-s -- -skipToIIS
```

<a name="credits-contributors--license"></a>
<p align="center"><img src="docs/images/readme/banner-credits.png?v=3" alt="Credits, Contributors & License" width="100%"></p>

Rebar is built directly on [**vodka**](https://github.com/skuza-oss/vodka) by **SKUZA (`@skuza-oss`)** and all vodka and upstream Xbox Series compatibility-layer contributors (including **Marvisak**, **ivall**, **ZiZc3**, **outcome**, **dashdogy**, **SpaYco**, **RicerBoy**, **Androtim**, **CaullenOmdahl**, and the wider community).

Licensed under **GPL-3.0-or-later**. See [LICENSE](LICENSE).
