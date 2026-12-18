# Rebar.bat - the one-file launcher

`Rebar.bat` replaces the numbered `.bat` files of larp (`reference\`) with a
single menu and a guided flow. Plain `cmd` plus a few small PowerShell helpers
(Windows PowerShell 5.1, already on Windows). Nothing is installed.

## Files

| Path | What |
|---|---|
| `Rebar.bat` | the launcher: menu, guided flow, steps 1, 2, 2b, Play |
| `Runtimes.bat` | status and download of D3D12, DLSS (+ Streamline), FSR, MFG; called by key 4 |
| `lib\locate.ps1` | finds rebar.exe, the game folder, the GPU, the runtimes script |
| `lib\pick-folder.ps1` | step 1 folder dialog (or typed path) and validation |
| `lib\nvstatus.ps1`, `lib\elevate.ps1`, `lib\defender.ps1` | step 2 / 2b helpers (admin ones run elevated) |
| `lib\detect-gamepad.ps1` | gamepad detection (see exit codes below) |
| `lib\profile.ps1` | reads the live flags from `reference\*.bat` |
| `lib\run-game.ps1` | starts rebar.exe, logs to `logs\`, passes the exit code on |
| `lib\silent-choice.ps1` | builds the silent `choice.exe` (see below) |
| `lib\runtimes-run.ps1`, `lib\common.ps1` | glue for Runtimes.bat / shared helpers |
| `reference\` | larp's original launchers, **read only**; the source of all flags |
| `tests\Test-Bat.ps1` | tests (no game, no gamepad, no admin needed) |

## Layout

Put `Rebar.bat` (with `lib\`, `reference\`, `Runtimes.bat`) **beside
`rebar.exe`**, beside `bin\rebar.exe`, or leave it in the repo's `bat\` folder
(then `..\target\release` or the newest `..\builds\rebar-*-release` is used).
`REBAR_EXE` overrides. Next to the `.bat` it creates `cache\`, `data\`, `logs\`,
`mods\`, `game-dir.txt` and `launch-choice.txt` (all git-ignored). The root is
the `.bat` folder unless `REBAR_ROOT` is set. Paths with spaces, `&`, `( )`,
`^`, `!` and non-ASCII are fine; run it from any folder.

## The menu

| Key | Step | Does |
|---|---|---|
| 1 | step 1 | choose the folder with `game_scarlett_master.exe`, saved in `game-dir.txt` (a moved folder is checked again each time) |
| 2 | step 2 | NVIDIA only, needs administrator: shader heap 2048 MiB (1024 MiB on cards with little VRAM) via `rebar.exe nv-profile`; shows the current status; skipped politely on other GPUs |
| B | step 2b | optional, administrator: add or remove a Windows Defender exclusion for the pipeline cache |
| 3 | Play | guided: no game folder yet -> step 1 first; NVIDIA without the heap setting -> step 2 offered once; then Series S or X, then keyboard + mouse or gamepad |
| 4 | Runtimes | `Runtimes.bat` |
| Q | | quit |

Admin steps restart themselves through UAC (`Start-Process -Verb RunAs`); if you
decline, you land back in the menu.

Play remembers the last choice in `launch-choice.txt` and offers "same as last
time". Gamepad: the pad is detected (Sony 054C, Microsoft 045E / Xbox names;
headsets, keyboards, mice, hubs and virtual pads are ignored). No pad found: a
warning, you pick Xbox or PlayStation by hand or go back to keyboard + mouse.

## Where the flags come from

Read at run time from `reference\` by `lib\profile.ps1`, never copied here:

| Series | Keyboard + mouse | Xbox pad | PlayStation pad |
|---|---|---|---|
| S | `3-Play-SeriesS-KBM.bat` | `4-Play-SeriesS-Gamepad-Xbox.bat` | `5-Play-SeriesS-Gamepad-PS.bat` |
| X | `3-Play-SeriesX-KBM.bat` | `4-Play-SeriesX-Gamepad-Xbox.bat` | `5-Play-SeriesX-Gamepad-PS.bat` |

Step 1 = `1-Select-Game-Folder.bat`, step 2 = `2-Fix-NVIDIA-ShaderHeap-RunAsAdmin.bat`,
step 2b = `2b-Optional-Defender-Exclusion-RunAsAdmin.bat`. The `set` lines become
the environment, the last `rebar.exe` line gives the arguments. The lines that
compute `REBAR_ROOT`, `REBAR_GAME_DIR` and `REBAR_GAME_EXE` are skipped (the .bat
sets them); a line it does not understand is reported, not dropped. If
`reference\` is missing it stops. `REBAR_DLSS_PATH`, `REBAR_FSR_PATH` and
`REBAR_SHADER_REPLACE` point only at folders that exist, otherwise they are unset.

Every run is logged to `logs\rebar-<profile>-<time>.log`; the exit code of the
game is the exit code of the `.bat`, and the window stays open on failure.

## No beeps (silent choice)

The real `choice.exe` beeps for every key it does not offer and at the end of redirected input. So `Rebar.bat` and `Runtimes.bat` first run `lib\silent-choice.ps1`, which builds a silent replacement once (about a second) into `%LOCALAPPDATA%\rebar\silent\choice.exe` (outside the repo; `RBAT_SILENT_DIR` overrides) and puts that folder first on `PATH` for the rest of the batch, so every `choice` they run is silent. Keys still work at the keyboard; `/T` and `/D` are honoured. If the build fails the real `choice` is used. To remove it, delete that folder; it is rebuilt on the next start (also when `silent-choice.ps1` is newer than the exe).

## Helper exit codes

`detect-gamepad.ps1`: 0 none, 10 Xbox, 11 PlayStation, 12 both, 13 other or unknown.
`runtimes` (from `scripts\get\get-runtimes.ps1`): 0 ok, 1 bad arguments, 3 network,
4 verification, 5 not writable, 6 disk space (Runtimes.bat explains them).

## Tests

```
powershell -NoProfile -ExecutionPolicy Bypass -File bat\tests\Test-Bat.ps1
```

Options: `-Only profile|detect|locate|pick|bat|runtimes|silent`, `-Keep`. Exit code =
number of failures. The tests use a fake `rebar.exe` and a fake
`get-runtimes.ps1` outside the repo (`REBAR_RUNTIMES_SCRIPT`).
