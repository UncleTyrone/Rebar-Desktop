# AGENTS.md — Contributor & AI Agent Rules for `UncleTyrone/rebar-main`

Keep work focused, verified, and lightweight.

## 0. How upstream vodka changes are taken (sync)

Rebar is a fork of [`skuza-oss/vodka`](https://github.com/skuza-oss/vodka), mechanically renamed to Rebar via `sync/vodka-sync.py` so every vodka update merges without conflicts and GitHub always shows **0 commits behind `skuza-oss/vodka:main`**. Full details: `sync/README.md`.

- **Never edit vodka-owned engine files by hand** on `main`. Engine changes Rebar carries live as `sync/patches/NNNN-*.patch` (unified diffs against vodka in vodka/larp names, applied before renaming). Currently there is only one patch: `sync/patches/0001-unlimited-fps.patch`.
- **Rebar-owned files** (never overwritten by sync): `launcher/` except the kept engine files `launcher/src/theme.css` and `launcher/src/vram-model.json`, `bat/`, `scripts/build/`, `scripts/get/`, `scripts/evidence/` (kept from vodka; engine tests import it), `sync/`, `docs/launchers/`, `docs/environment-variables.md`, `docs/images/`, `README.md`, `AGENTS.md`, `.github/workflows/rebar-mirror.yml`, `apps/rebar/build_rebar.rs`, `apps/rebar/build_winres.rs`, `apps/rebar/src/launcher_ui.rs`, and the marked hook lines in `apps/rebar/build.rs` and `apps/rebar/src/main.rs`.
- **Remotes:** `origin` = `https://github.com/UncleTyrone/rebar-main.git`, `upstream` = `D:\GTA 6\sources\vodka` (which pulls fresh from `https://github.com/skuza-oss/vodka.git`).
- **Take new vodka commits:** run `powershell -NoProfile -ExecutionPolicy Bypass -File sync\take-vodka.ps1` on a clean `main`. It pulls fresh `sources\vodka`, fetches `upstream`, builds the renamed commit in `%TEMP%` with `git merge -s ours --no-commit <vodka-sha>`, merges into `main`, auto-repins `crates/rebar-gpu/tests/v072_cache_compat.rs`, updates launcher What's New (`launcher/relnotes`) and `launcher/relnotes/CHANGELOG.txt` for the new version, and verifies `git rev-list --left-right --count upstream/main...main` prints `0` on the left.
- **No scrub rules:** Rebar performs a clean mechanical rename (`larp`/`vodka` -> `rebar`) with no `scrub.json` or name-guard checks.
- **Versioning & tags:** Rebar follows vodka's version in `apps/rebar/Cargo.toml` (e.g. `0.8.1`). Product releases are tagged `Rebar-v<version>` and ship `rebar-<version>-release.zip` containing that folder with `INSTALL.bat`, `rebar.exe`, and plain `README.txt`; plain `v*` tags mirror upstream vodka tags.
- **GTAHub mirror:** `.github/workflows/rebar-mirror.yml` force-pushes `main` and tags to `https://git.gtahub.st/UncleTyrone/rebar-main.git` on every push. It needs the `GTAHUB_TOKEN` repository secret.
- **Model: always the Auto model.** Never pick a model for a subagent or task: omit the `model` parameter of the Task tool so it runs on Auto.
- **No game files ever:** never commit, redistribute, or copy game assets, executable bytes, disassembly, shader dumps, screenshots, or keys.
- **Git hygiene:** commit by path (`git add -- <paths>`), never `git add -A` in a shared tree, no `git stash`, no `git reset --hard` over others' work. Never push `main` or post to GitHub without explicit owner approval (the one standing exception is `sync\take-vodka.ps1` pushing upstream `v*` tags that `origin` lacks).
- **PowerShell & formatting:** scripts are Windows PowerShell 5.1 (ASCII only, CRLF for `.ps1`/`.cmd`). Never run `cargo fmt` on `apps/rebar`. No beeps: put `%LOCALAPPDATA%\rebar\silent` first on `PATH` before piping keys into `.bat` / `choice`, and never run `bat\tests\Test-Bat.ps1` twice at once.
- **Verification ladder:** `scripts\build\verify.ps1`, `scripts\build\build.ps1` (standing instruction after code changes), `launcher\Rebar.ps1 -SelfTest`, `bat\tests\Test-Bat.ps1`, `scripts\get\tests\get-runtimes.Tests.ps1`.
