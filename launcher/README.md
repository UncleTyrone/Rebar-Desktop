# Rebar launcher (source)

WPF / Windows PowerShell 5.1 front end for `rebar.exe`. **Players do not need this folder:**
`rebar.exe` embeds it at build time (`apps/rebar/build_rebar.rs`) and unpacks it under
`%LOCALAPPDATA%\rebar\launcher` (`apps/rebar/src/launcher_ui.rs`), then starts
`powershell -STA ... Rebar.ps1 -RebarExe <rebar.exe>`. Keep this tree in the repository so builds can
embed it.

Every launch is `rebar.exe run <game exe> --console <series-x|series-s> --execute ...` with the
environment of the chosen profile. There is no `rebar play`, `launcher-catalog`, `rig`, `shaders` or
`warm` any more, and the launcher does not call them.

## Which rebar.exe

`Resolve-RebarExe` takes the first that exists: `-RebarExe <path>`, the environment variable
`REBAR_LAUNCHER_EXE` (also `REBAR_BUILD_EXE`), a `rebar.exe` beside the launcher or in its parent
folders (a repository checkout with `target\release`, or `bin\` of the package). The old "AppRoot is
the extract tree" rule (`REBAR_EMBEDDED_LAUNCHER=1`, or a folder under `%LOCALAPPDATA%\rebar\launcher`)
still decides where the launcher keeps its files.

## What larp recommends is read live

Nothing about larp's flags or environment variables is hard-coded in the launcher. At start it parses
larp's own files (`lib/Reference.ps1`, cached until a file changes):

| File | Used for |
|---|---|
| `docs/launchers/<n>-Play-Series{S,X}-*.bat` | **Profiles.** Any batch file with a `rebar.exe run ...` line is a profile, found by name. Each `set "REBAR_X=value"` is that profile's recommended environment (`%REBAR_ROOT%` / `%REBAR_GAME_DIR%` resolved at launch; a path that does not exist is left out). The run line gives the arguments (`run <game exe> --console series-x --execute`, plus any flag with a value such as `--stream-budget N`); `--console` is replaced when the user picks the other console. The `title` line gives the label (the input mode is read from it). |
| `docs/launchers/2-Fix-NVIDIA-ShaderHeap-RunAsAdmin.bat` | The shader heap choices (`nv-profile --mb 2048` / `1024`) and which RAM they suit. |
| `docs/environment-variables.md` | The catalog: every switch (values, default, description) under the document's own section headings, and the CLI command table (the Tools page picker). |
| `docs/setup-and-quickstart.md` | Only the sentence on running without `shader-replace\` (the Runtimes panel). Optional. |

Where they are looked for: `launcher\reference\` (the payload the build embeds: all `*.bat` and `*.md`
flat in one folder; `REBAR_LAUNCHER_REFERENCE=<folder>` overrides this for trying a changed copy), else
the repository layout, `..\docs\launchers` and `..\docs`. The embedded payload comes from
`docs/launchers/*.bat|md` and `docs/environment-variables.md`; add `docs/setup-and-quickstart.md` to
`REFERENCE` in `build_rebar.rs` if the quickstart's shader-replace sentence should show in the packaged
launcher.

A `.bat` line the launcher does not understand (anything other than `set`, the run line, `rem`, `echo`,
`@echo off`, `setlocal`, `cd`, `pause`, ...) is kept and shown as a warning in the UI; a conditional
`set` (inside `if`) is reported too. Nothing is dropped silently.

### Settings are deltas

`rebar-launcher-settings.json` stores only the user's differences from the profile: `Preset` (profile
id = file name without `.bat`), `Console` (empty = the profile's), `Overrides` (name -> value), `Unset`
(recommended switches removed) and the launcher's own choices (memory guard, run logs, F9 panel, ...).
`Read-RebarSettings` rebuilds the effective switch list from the profile **as it is now**, so a changed
`.bat` reaches the next launch with no launcher edit while the user's choices stay. `DefaultsVersion`
is stamped in the file; a file of another version resets the game choices (a `.bak-<stamp>` copy is
written, the launcher's own choices are kept). The old `launcher-settings.json` is read once.

## Pages

* **Play**: build, game folder, profile (the .bat files, with a recommendation for this PC from the
  hardware probe: Series X on a card of 15 GB or more, else Series S, the input mode kept), console,
  memory guard, run logs. Launch checks the build, containment and locks, then runs the command line.
  **NVIDIA shader heap:** on an NVIDIA card the launcher reads the driver shader heap with
  `rebar.exe nv-profile` (no admin needed). Its recommendation (below) raises it to the size the shader
  heap `.bat` gives this card (2048 MiB from 12 GB of VRAM, else 1024) with `nv-profile --mb N`, elevated
  (one Windows prompt), then reads it back.
  **Before-launch warnings:** Launch works out, afresh each time, what to warn of and shows each as its
  own dialog, back to back: the shader heap below the size for this card (the driver's 512 MiB default
  fills once the ray-tracing pipelines load and ends the run with `0x887A0005`), then the missing
  runtimes this launch uses (`Get-RuntimeLaunchWarnings`: the replacement shaders and D3D12 always, DLSS /
  Streamline / FSR / MFG only when the settings use them). Each says what can go wrong and where the fix
  is; Skip (the gradient button) goes on to the next, Cancel (plain) stops the launch and the rest, so the
  next launch shows whatever still holds.
* **Game**: the catalog's switches in the launcher's categories (`Get-GameGroups`: Display, Upscaling,
  Frame gen, Picture, Controls, DualSense, Startup, Shaders, Performance, Fixes, Debug; a switch in
  none goes to Other), each in a fixed order; "Recommended / default" sends nothing of its own.
  **Shaders** starts with the NVIDIA shader heap (not a switch: the driver's heap for rebar.exe now,
  the recommendation for this card, and a picker of every size `nv-profile --mb` takes, or the driver
  default via `--remove`, with Apply, elevated and read back, and Re-check), then preload threads and
  the other compilation switches. The frame-rate cap also offers 90 to 240 and Unlimited (1000), which
  the engine honours (its frame clock takes a cap from 1 to 1000).
  The in-game F10 menu has its own file (`<data>\7952987A\settings.ini`); the launcher does not write it.
* **Recommendations for this PC** (`Get-SystemRecommendations`, from the GPU's name, RAM and logical
  processors): Unlimited frame rate; preload threads `full` with 8+ threads and enough RAM (32 GB
  and 16 GB plus 0.5 GB a thread), `medium` under 16 GB; DLSS upscaling and DLSS frame generation on
  an RTX card, 3x on RTX 50, 2x on RTX 40; FSR on AMD. They replace the profile's value of the same
  switch and lose to what the user sets.
* **Recommendations queue** (`Get-UiRecommendations`, `Invoke-UiRecommendationQueue`), as the before-launch
  warnings: one dialog each, numbered, back to back: the profile that suits this PC, the NVIDIA shader
  heap, each missing runtime (DLSS, Streamline, FSR, D3D12, the replacement shaders; DLSS and Streamline
  only on NVIDIA, MFG Unlocker only when used), then each recommendation above the settings hold
  otherwise. Apply (the gradient button: Use it, Raise it, Fetch it, Apply) does it, the runtimes fetched
  together at the end; Skip leaves it; Ask later stops and asks the rest next time. Shown once a run at
  start, with only what was never answered: each recommendation has an Id of what it recommends
  (`switch:REBAR_PRELOAD_THREADS=full`, `heap:2048`, `runtime:dlss`, kept in `SeenRecommendations`), so a
  setting changed to one's own liking is not asked about again, and a new or different recommendation
  (other hardware, a newer launcher) is. The "Use recommended" buttons on Play and Game Settings run the
  same queue over everything still open, answered or not, starting with putting every game setting back.
* Segment pills slide whenever the choice changes on screen, whoever changed it (a click, Reset,
  Reset all, Use recommended, Reload, a profile switch); they snap only when first placed or resized.
* **Tools**: larp's tool commands (`config`, `zip-logs`, `nv-profile --mb N` / `--remove`, ...; the
  admin ones elevate), the preload (one run with `REBAR_PRELOAD=1`), the **Runtimes** panel, backups,
  logs and the machine locks.
* **Settings**, **Logs**: folders, backups of saves, run history.

## Runtimes

`rebar.exe` fetches nothing (`get-dlss`, `get-d3d12`, `get-fsr`, `get-mfg` are gone). The Tools page shows,
for the selected `rebar.exe`, where each runtime is looked for and whether it is there, and offers to fetch
the missing ones (below):

| Runtime | rebar.exe finds it | The launcher also looks in (and then sets) |
|---|---|---|
| D3D12 Agility SDK (`D3D12\D3D12Core.dll`, 1.620.x) | only beside `rebar.exe`; `REBAR_AGILITY=0` forces Windows' own D3D12 | nowhere (there is no switch) |
| DLSS (`nvngx_dlss.dll`, `nvngx_dlssg.dll`, Streamline `sl.*.dll`) | `REBAR_DLSS_PATH`, else `<exe>\dlss`; Streamline also `<exe>\streamline` / `REBAR_STREAMLINE_DIR` | `%LOCALAPPDATA%\rebar\dlss`, `<Rebar folder>\bin\dlss` -> `REBAR_DLSS_PATH` |
| FSR (`amd_fidelityfx*.dll`) | `REBAR_FSR_PATH`, else `<exe>\fsr` | the FSR folder in Settings, `%LOCALAPPDATA%\rebar\fsr`, `bin\fsr` -> `REBAR_FSR_PATH` |
| Replacement shaders | `REBAR_SHADER_REPLACE`, else `<exe>\shader-replace` (without them rebar.exe stops at start; `REBAR_SHADER_REPLACE=0` runs without) | `%LOCALAPPDATA%\rebar\shader-replace`, `bin\shader-replace` -> `REBAR_SHADER_REPLACE` |
| MFG Unlocker | `<exe>\mfg`, `%LOCALAPPDATA%\rebar\{mfg,mfg-unlocker}` | nowhere (`REBAR_MFG_UNLOCKER=1` is the user's choice) |

A missing one shows what it costs in the catalog document's own words. A folder found outside
rebar.exe's search sets its switch **for the launch only** (a switch already set in the grid or the
process environment is never replaced). When `scripts\get\get-runtimes.ps1` exists next to or above the
launcher, Re-check also runs it with `-Status` and shows its `id <TAB> state <TAB> where <TAB> detail`
lines under each runtime (`shaders` = replacement shaders); the launcher's own check stays the one that
decides. The automatic check never fetches.

**Fetch.** With that script present (it is packed into `rebar.exe`, flat beside `Rebar.ps1`), **Fetch
missing** and each missing row's **Fetch** run `get-runtimes.ps1 -Fetch <id> -Exe <rebar.exe> [-To <dir>]`
in a PowerShell window of their own (downloads take a while and print progress, then what the exit code
means); when that window is closed the panel checks again. Where things go (`Get-RuntimeFetchPlan`):
DLSS (with Streamline), FSR and MFG into `%LOCALAPPDATA%ebar\{dlss,fsr,mfg}` (Streamline alone:
`...\streamline`), which the launcher searches and hands to the launch through its switch; beside a
build's `rebar.exe` they would be deleted by the next `scripts\build\build.ps1`. D3D12 goes to
`D3D12\` beside `rebar.exe`, the only place it is read (so a rebuild removes it). The replacement
shaders cannot be fetched: they are built by cargo and packed into `rebar.exe`.

## Test hooks

| Variable | Effect |
|---|---|
| `REBAR_LAUNCHER_EXE`, `-RebarExe` | the rebar.exe |
| `REBAR_LAUNCHER_REFERENCE` | read the reference files from this folder |
| `REBAR_LAUNCHER_HOME` | replaces `%LOCALAPPDATA%\rebar` (runtime folders, tests) |
| `REBAR_LAUNCHER_RUNTIMES_SCRIPT` | another `get-runtimes.ps1` (a missing path means none) |
| `REBAR_EMBEDDED_LAUNCHER=1` | treat this folder as the extract tree |

## Self-test and dev run

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File launcher\Rebar.ps1 -SelfTest   # headless, never starts the game
powershell -NoProfile -ExecutionPolicy Bypass -STA -File launcher\Rebar.ps1 -RebarExe target\release\rebar.exe
```

The self-test writes `launcher-folders.json` into the working directory: it is a test artifact,
git-ignored, never committed. `tests\Reference.Tests.ps1` parses the real files, checks every
recommended name against the catalog or the Rust source, and runs a fixture with a modified `.bat`,
a new switch row, a new profile and an unrecognised line. Scripts here are ASCII only with CRLF line
ends (`Lib\Intro.ps1` predates that rule).

`Build-Exe.ps1` / `Install-Rebar.ps1` are unchanged dev helpers and stay out of the pack. `Set-RebarContainment.ps1` is packed: the Tools page's network block runs it, elevated, from beside `Rebar.ps1`.
