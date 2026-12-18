# Windows Launcher Templates (KB+M, Xbox, PlayStation)

Ready-to-use, pure-ASCII `.bat` launchers for the root of a Rebar `Rebar\` runtime folder (next to `bin\`, `controls.ini`, and `data\`).

Each launcher pairs the right input mode (`REBAR_CONTROLS`) with matching on-screen button prompts (`REBAR_PROMPTS`) and writes timestamped logs under `logs\`. When the game ends with a code other than `0`, the play launchers run `bin\rebar.exe zip-logs` and print the path of the zip to attach to a report. The console window of each play launcher is titled `Rebar - Series S/X (...)`; folder, file and `REBAR_*` variable names are unchanged.

## Quick Usage

Copy the `.bat` files from this folder into the root of your `Rebar\` folder, then:

Each play launcher leaves `REBAR_CACHE_DIR` unset by default so `rebar.exe` can place derived caches beside the configured game folder (`<game-dir-name>.rebar-cache`, falling back to `%LOCALAPPDATA%\rebar\cache` when unavailable or read-only); an inherited explicit `REBAR_CACHE_DIR` still wins. Persistent data defaults to the runtime's `data\` folder, while an inherited explicit `REBAR_DATA_DIR` still wins.

1. **`1-Select-Game-Folder.bat`** — opens a folder picker for the directory containing `game_scarlett_master.exe` and writes `game-dir.txt`.
   - *Creating `game-dir.txt` by hand:* put the full path of the game folder on the first line and save the file as UTF-8 without a BOM (Notepad: **UTF-8**, not *UTF-8 with BOM* or *ANSI*), the same way the folder picker writes it. With another encoding, letters outside English (e.g. Cyrillic) can be misread, and older copies of these launchers reject any path saved with a BOM.
2. **`2-Fix-NVIDIA-ShaderHeap-RunAsAdmin.bat`** *(NVIDIA GPUs only, run once as Administrator)* — sets the NVIDIA driver shader heap (`2048 MiB` for 12 GB+ VRAM or `1024 MiB` for 8–10 GB VRAM) via `rebar.exe nv-profile`.
   - *Optional, after one successful normal launch:* **`2b-Optional-Defender-Exclusion-RunAsAdmin.bat`** *(run as Administrator)* - excludes the active pipeline cache folder resolved by `rebar.exe config --get pipelines` (honoring `REBAR_PIPELINE_CACHE_DIR`, `pipeline_cache_dir` in `settings.ini`, `REBAR_CACHE_DIR`, junctions, and read-only fallback) from Windows Defender real-time scanning, or removes that exclusion again. The first start writes about 75,000 small files there; Defender used about 4.5% of all processor time during a measured first compilation, so the gain is a few percent at most.
3. **Launch normally (NOT as Administrator)** using the file that matches your console profile and controller:

| Launcher | Profile | Input Mode | On-Screen Prompts | Notes |
|---|---|---|---|---|
| `3-Play-SeriesS-KBM.bat` / `3-Play-SeriesX-KBM.bat` | Series S / X | `REBAR_CONTROLS=mnk` | PC key caps (`REBAR_PROMPTS=keys`) | Direct 1:1 mouse (`REBAR_MOUSE_CAMERA=direct`), `REBAR_KEYBOARD_DRIVING=1`, `REBAR_VEHICLE_AUTO_CENTER=0`, uses `controls.ini` |
| `4-Play-SeriesS-Gamepad-Xbox.bat` / `4-Play-SeriesX-Gamepad-Xbox.bat` | Series S / X | `REBAR_CONTROLS=pad` | Xbox (`A/B/X/Y`, `REBAR_PROMPTS=xbox`) | Pure gamepad mode, mouse cursor stays free |
| `5-Play-SeriesS-Gamepad-PS.bat` / `5-Play-SeriesX-Gamepad-PS.bat` | Series S / X | `REBAR_CONTROLS=pad` | PlayStation (`REBAR_PROMPTS=playstation`) | Native DualSense / DualShock 4 over USB & Bluetooth (no DS4Windows needed) + `REBAR_DS_TRIGGERS=1` adaptive triggers |
| `6-Play-Safe-Mode.bat` | Series S (Safe Mode fallback) | unset (auto) | unset (auto) | Crash recovery: starts normally, then relaunches once with `REBAR_SAFE_MODE=1` if the first run exits non-zero. Prints the logs to attach to a report. Safe Mode suppresses rebar's mod/MFG loading, not every DLL Windows can load; a `winmm.dll` proxy beside `rebar.exe` can still be pulled in by NVIDIA's API. |

To check the retry behaviour without starting the game, run `pwsh -NoProfile -ExecutionPolicy Bypass -File docs/launchers/safe-mode.tests.ps1`. It copies the launcher into a temporary runtime with a mock `bin\rebar.exe` and checks a clean exit, a controlled non-zero retry, both attempt logs, and that `cache\pipelines` is unchanged.

## Optional: External MFG Unlocker (RTX 20/30)

RTX 40 (Ada) and RTX 50 (Blackwell) GPUs use `rebar`'s built-in MFG unlocker (`REBAR_MFG_UNLOCKER=1` or `F10` -> **MFG Unlocker**) without any external DLL.

If you use a third-party `MFGUnlocker.dll` or `winmm.dll` (for example on RTX 20/30 alongside NVIDIA Streamline DLLs in `bin\streamline\`):

1. **Auto-discovery (recommended):** Place `MFGUnlocker.dll` or `winmm.dll` in `Rebar\mfg\`, `Rebar\bin\mfg\`, or `%LOCALAPPDATA%\rebar\mfg-unlocker\`, and enable `REBAR_MFG_UNLOCKER=1` (or `F10` -> **MFG Unlocker**).
2. **Custom folder via `REBAR_MFG_UNLOCKER_DLL`:** If you place the DLL at `Rebar\bin\mfg-unlocker\MFGUnlocker.dll`, use a launcher-relative path rather than a hardcoded drive letter:
   - In `user.ps1` in the `Rebar` folder (copy `user.example.ps1` to make it; updates keep it, while they replace `bin\launch.ps1`):
     ```powershell
     $env:REBAR_MFG_UNLOCKER = '1'
     $env:REBAR_MFG_UNLOCKER_DLL = Join-Path $bin 'mfg-unlocker\MFGUnlocker.dll'
     ```
   - In any `.bat` launcher from this folder (before `pushd "%REBAR_ROOT%"`):
     ```bat
     set "REBAR_MFG_UNLOCKER=1"
     set "REBAR_MFG_UNLOCKER_DLL=%REBAR_ROOT%\bin\mfg-unlocker\MFGUnlocker.dll"
     ```

> [!NOTE]
> On RTX 20/30, an external unlocker's NGX detours can break DLSS SuperSampling (`0xBAD00004`, `#818`/`#1080`) while Streamline Frame Generation continues to work; see [docs/environment-variables.md](../environment-variables.md) for details.
