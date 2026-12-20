# Rebar Vodka Sync (`sync/`)

Rebar is a fork of [`skuza-oss/vodka`](https://github.com/skuza-oss/vodka), mechanically renamed to **Rebar** with Rebar's own launcher, build tooling, and the minimal unlimited-FPS patch layered cleanly on top.

## How it works

1. `sync\take-vodka.ps1` pulls fresh commits from `skuza-oss/vodka` into `D:\GTA 6\sources\vodka` and fetches `upstream` into `src\rebar`.
2. In a temporary worktree under `%TEMP%`, it checks out the previous renamed upstream commit and runs `git merge -s ours --no-commit <vodka-sha>`, recording vodka's real commit SHA as an ancestor so GitHub always shows **0 commits behind `skuza-oss/vodka:main`**.
3. `sync\vodka-sync.py` extracts `<vodka-sha>` via `git archive`, drops vodka-only colliding directories (`launcher/`, `scripts/`, `.github/`, `.agents/`, `evals/`, `README.md`, `CHANGELOG.md`, `CLAUDE.md`, `CONTRIBUTING.md`, `AGENTS.md`) except the engine data files `launcher/src/theme.css` and `launcher/src/vram-model.json` and the engine evidence helpers in `scripts/evidence/`, applies `sync\patches\*.patch` (`0001-unlimited-fps.patch`), and mechanically renames `larp` and `vodka` to `rebar`.
4. `take-vodka.ps1` merges the renamed commit into `main`, automatically repins `crates\rebar-gpu\tests\v072_cache_compat.rs` if renamed Rust source text shifted a BLAKE3 pin, runs `sync\update-relnotes.ps1` so launcher What's New has a note for the new version and `launcher\relnotes\CHANGELOG.txt` matches those notes, and verifies `git rev-list --left-right --count upstream/main...main` is `0` on the left.

## Commands

```powershell
# Pull fresh vodka and sync into main
powershell -NoProfile -ExecutionPolicy Bypass -File sync\take-vodka.ps1

# Preview without changing main
powershell -NoProfile -ExecutionPolicy Bypass -File sync\take-vodka.ps1 -DryRun

# Sync from already-pulled sources\vodka without pulling GitHub first
powershell -NoProfile -ExecutionPolicy Bypass -File sync\take-vodka.ps1 -NoPull
```

## Ownership

- **Rebar-owned files** (never overwritten by sync): `launcher\`, `bat\`, `scripts\build\`, `scripts\get\`, `sync\`, `docs\launchers\`, `docs\environment-variables.md`, `docs\images\`, `README.md`, `AGENTS.md`, `.github\workflows\rebar-mirror.yml`, `apps\rebar\build_rebar.rs`, `apps\rebar\build_winres.rs`, `apps\rebar\src\launcher_ui.rs`, and the marked hook lines in `apps\rebar\build.rs` and `apps\rebar\src\main.rs`. Engine crates still compile against vodka's `launcher/src/theme.css` and `launcher/src/vram-model.json`, and engine tests import `scripts/evidence/`; the sync keeps those paths.
- **Engine patch (`sync\patches\0001-unlimited-fps.patch`)**: Frame-generation 1000/s output ceiling in `frame.rs` and release-build FG figures in `dlssfg.rs` / `host.rs`. Never hand-edit engine files directly — update the patch instead.
