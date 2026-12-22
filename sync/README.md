# Rebar Vodka Sync (`sync/`)

Rebar is built on the [vodka](https://git.gtahub.st/github/skuza-oss--vodka) engine (Rebar is its own repository, not a fork), mechanically renamed to **Rebar** with Rebar's own launcher, build tooling, and Rebar's engine patches (`sync\patches`) layered cleanly on top.

## How it works

1. `sync\take-vodka.ps1` pulls fresh commits from the vodka mirror (`https://git.gtahub.st/github/skuza-oss--vodka`) into `D:\GTA 6\sources\vodka` and fetches `upstream` into `src\rebar`.
2. In a temporary worktree under `%TEMP%`, it checks out the previous renamed upstream commit and runs `git merge -s ours --no-commit <vodka-sha>`, recording vodka's real commit SHA as an ancestor so `git rev-list --left-right --count upstream/main...main` always prints **0** on the left.
3. `sync\vodka-sync.py` extracts `<vodka-sha>` via `git archive`, drops vodka-only colliding directories (`launcher/`, `scripts/`, `.github/`, `.agents/`, `evals/`, `README.md`, `CHANGELOG.md`, `CLAUDE.md`, `CONTRIBUTING.md`, `AGENTS.md`) except the engine data files `launcher/src/theme.css` and `launcher/src/vram-model.json` and the engine evidence helpers in `scripts/evidence/`, applies every `sync\patches\*.patch` (in vodka's own names, before the rename), and mechanically renames `larp` and `vodka` to `rebar`.
4. `take-vodka.ps1` merges the renamed commit into `main`, automatically repins `crates\rebar-gpu\tests\v072_cache_compat.rs` if renamed Rust source text shifted a BLAKE3 pin, runs `sync\update-relnotes.ps1` so launcher What's New has a note for the new version and `launcher\relnotes\CHANGELOG.txt` matches those notes, and verifies `git rev-list --left-right --count upstream/main...main` is `0` on the left.

## Commands

```powershell
# Pull fresh vodka and sync into main
powershell -NoProfile -ExecutionPolicy Bypass -File sync\take-vodka.ps1

# Preview without changing main
powershell -NoProfile -ExecutionPolicy Bypass -File sync\take-vodka.ps1 -DryRun

# Sync from already-pulled sources\vodka without pulling the mirror first
powershell -NoProfile -ExecutionPolicy Bypass -File sync\take-vodka.ps1 -NoPull
```

## Ownership

- **Rebar-owned files** (never overwritten by sync): `launcher\`, `bat\`, `scripts\build\`, `scripts\get\`, `sync\`, `docs\launchers\`, `docs\environment-variables.md`, `docs\images\`, `README.md`, `AGENTS.md`, `.github\workflows\rebar-mirror.yml`, `apps\rebar\build_rebar.rs`, `apps\rebar\build_winres.rs`, `apps\rebar\src\launcher_ui.rs`, and the marked hook lines in `apps\rebar\build.rs` and `apps\rebar\src\main.rs`. Engine crates still compile against vodka's `launcher/src/theme.css` and `launcher/src/vram-model.json`, and engine tests import `scripts/evidence/`; the sync keeps those paths.
- **Engine patches (`sync\patches\`)**: every change Rebar makes to a vodka file lives in a patch, never only in the tree. The sync rebuilds each vodka-owned file from vodka's commit, so a change made straight to one is lost or conflicts at the next sync.
  - `0001-unlimited-fps.patch`: frame-generation 1000/s output ceiling in `frame.rs` and release-build FG figures in `dlssfg.rs` / `host.rs`.
  - `0002-rebar-overlay-logo-and-theme.patch`: the F9 / F10 overlay's Rebar logo (`rebar-logo.rgba`, `make-logo.py`), the Rebar theme as the default, and its block in `launcher/src/theme.css`.
  - `0003-frame-generation-5x-6x.patch`: the F10 menu takes `REBAR_FRAME_GENERATION=5x` and `6x` (superseded by `0006`).
  - `0004-upscaler-mode-names.patch`: the F10 menu reads the launcher's upscaler mode names (`native`, `quality`, ...) in `REBAR_UPSCALER_SCALE`.
  - `0005-resolution-names.patch`: the game reads resolution names (`1440p`, `4k`, ...) in `REBAR_RESOLUTION`.
  - `0006-frame-generation-up-to-6x.patch`: DLSS frame generation goes up to 6x, stepping down to what the card and driver take; XeSS keeps 4x and FSR 2x.
  - `0007-dlss-enabler-and-f9-counts.patch`: the DLSS Enabler frame generation row (1x-6x, `nvngx.ini`), OptiScaler 1x-6x, the F9 panel's add-on frame counts from the swap chain, and `docs/frame-generation.md`.

## Changing a vodka file

1. Make and commit the change in the tree, with its tests, as usual.
2. `python sync\engine-patch.py <name> <path-prefix>...` writes `sync\patches\NNNN-<name>.patch` from the differences under those prefixes, in vodka's names (`larp`, `vodka`) so the sync can apply it before it renames. Binary files are carried too.
3. `python sync\engine-patch.py --check` must print `0 engine file(s) differ`. It lists any vodka file whose committed text is not what the sync would write. Rebar-owned files, the hook lines in `apps\rebar\build.rs` and `main.rs`, `Cargo.lock` and the hashes `take-vodka.ps1` repins are left out.
4. Commit the patch with the change. A patch that stops applying after a new vodka commit makes `vodka-sync.py` stop and name it: refresh it against the new vodka text.
