//! Opens the Rebar launcher (WPF / PowerShell) on a bare double-click or `rebar launcher`.
//!
//! The launcher scripts and UI assets are packed into `rebar.exe` at build time
//! (`build_rebar.rs`), extracted under `%LOCALAPPDATA%\rebar\launcher` and started with this
//! executable as the program to launch (`REBAR_LAUNCHER_EXE`). The launcher reads larp's own
//! recommendation files (packed under `reference\`) for its startup flags.
//!
//! No crate is used: the pack is a plain table, the two Win32 calls are declared here.

use std::path::{Path, PathBuf};

include!(concat!(env!("OUT_DIR"), "/launcher_files.rs"));

/// True when the program was started to open the launcher: no arguments, `launcher`, or `--play`.
pub(crate) fn wanted() -> bool {
    let mut args = std::env::args_os().skip(1);
    match args.next() {
        None => true,
        Some(first) => first.to_str().is_some_and(|f| {
            f.eq_ignore_ascii_case("launcher") || f.eq_ignore_ascii_case("--play")
        }),
    }
}

fn home_dir() -> Option<PathBuf> {
    if let Some(home) = std::env::var_os("REBAR_HOME") {
        return Some(PathBuf::from(home));
    }
    std::env::var_os("LOCALAPPDATA").map(|base| PathBuf::from(base).join("rebar"))
}

/// Top-level user files that may sit beside the extract (kept across a re-extract).
const PRESERVE_ON_EXTRACT: &[&str] = &["rebar-folders.json", "launcher-folders.json"];

/// Extracts the pack when it is missing or its stamp differs.
fn ensure_extracted(dest: &Path) -> Result<(), String> {
    let stamp_path = dest.join("EMBED_STAMP.txt");
    if std::fs::read_to_string(&stamp_path)
        .ok()
        .is_some_and(|s| s.trim() == STAMP)
        && dest.join("Rebar.ps1").is_file()
    {
        return Ok(());
    }
    let preserved: Vec<(&str, Vec<u8>)> = PRESERVE_ON_EXTRACT
        .iter()
        .filter_map(|name| {
            std::fs::read(dest.join(name))
                .ok()
                .map(|bytes| (*name, bytes))
        })
        .collect();
    let _ = std::fs::remove_dir_all(dest);
    std::fs::create_dir_all(dest).map_err(|e| format!("create {}: {e}", dest.display()))?;
    for (rel, bytes) in FILES {
        let path = dest.join(rel);
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)
                .map_err(|e| format!("create {}: {e}", parent.display()))?;
        }
        std::fs::write(&path, bytes).map_err(|e| format!("write {}: {e}", path.display()))?;
    }
    std::fs::write(&stamp_path, format!("{STAMP}\n"))
        .map_err(|e| format!("write {}: {e}", stamp_path.display()))?;
    for (name, bytes) in preserved {
        let _ = std::fs::write(dest.join(name), bytes);
    }
    Ok(())
}

/// Makes a release of `rebar.exe` alone work: when no replacement-shader folder is named
/// (`REBAR_SHADER_REPLACE`) or found (`shader-replace` beside the exe or in the two folders above it,
/// the places `rebar_gpu::shader_replace` looks), the shaders packed into the exe are extracted once to
/// `%LOCALAPPDATA%\rebar\shader-replace\<stamp>` and `REBAR_SHADER_REPLACE` is pointed there. Called
/// first thing in `main`, while the process is still single-threaded. A failure only prints a line:
/// `shader_replace::open` then reports the missing folder as it always did.
pub(crate) fn use_embedded_shaders() {
    if SHADERS.is_empty() {
        return;
    }
    if std::env::var("REBAR_SHADER_REPLACE").is_ok_and(|v| !v.trim().is_empty()) {
        return;
    }
    let Ok(exe) = std::env::current_exe() else {
        return;
    };
    let at = exe.parent().unwrap_or(Path::new("."));
    let beside = [Some(at), at.parent(), at.parent().and_then(Path::parent)];
    if beside
        .into_iter()
        .flatten()
        .any(|d| d.join("shader-replace").is_dir())
    {
        return;
    }
    let Some(home) = home_dir() else {
        return;
    };
    match extract_shaders(&home.join("shader-replace")) {
        // SAFETY: called at the top of `main` before any thread is started, so nothing reads the
        // environment concurrently.
        Ok(dir) => unsafe { std::env::set_var("REBAR_SHADER_REPLACE", dir) },
        Err(e) => eprintln!("rebar: could not unpack the built-in replacement shaders: {e}"),
    }
}

/// `<base>\<SHADER_STAMP>`, written whole under a temporary name and renamed into place, so the
/// folder exists only when complete and two processes starting together cannot see half of it.
/// Folders of other stamps (older builds) are removed.
fn extract_shaders(base: &Path) -> Result<PathBuf, String> {
    let dir = base.join(SHADER_STAMP);
    if !dir.is_dir() {
        std::fs::create_dir_all(base).map_err(|e| format!("create {}: {e}", base.display()))?;
        let tmp = base.join(format!("{SHADER_STAMP}.tmp{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&tmp);
        std::fs::create_dir_all(&tmp).map_err(|e| format!("create {}: {e}", tmp.display()))?;
        for (name, bytes) in SHADERS {
            let path = tmp.join(name);
            if let Some(parent) = path.parent() {
                std::fs::create_dir_all(parent)
                    .map_err(|e| format!("create {}: {e}", parent.display()))?;
            }
            std::fs::write(&path, bytes).map_err(|e| format!("write {}: {e}", path.display()))?;
        }
        if let Err(e) = std::fs::rename(&tmp, &dir) {
            let _ = std::fs::remove_dir_all(&tmp);
            if !dir.is_dir() {
                return Err(format!("rename to {}: {e}", dir.display()));
            }
        }
    }
    if let Ok(entries) = std::fs::read_dir(base) {
        for entry in entries.flatten() {
            if !entry
                .file_name()
                .to_string_lossy()
                .starts_with(SHADER_STAMP)
            {
                let _ = std::fs::remove_dir_all(entry.path());
            }
        }
    }
    Ok(dir)
}

fn powershell() -> PathBuf {
    std::env::var_os("SystemRoot")
        .map(|root| PathBuf::from(root).join(r"System32\WindowsPowerShell\v1.0\powershell.exe"))
        .filter(|p| p.is_file())
        .unwrap_or_else(|| PathBuf::from("powershell.exe"))
}

/// Attaches to the parent console (a `cmd` / PowerShell that ran `rebar …`), or opens one.
/// Call only on the CLI path: the binary is linked as a Windows app so a double-click has no console.
#[cfg(windows)]
pub(crate) fn attach_console_for_cli() {
    const ATTACH_PARENT_PROCESS: u32 = 0xFFFF_FFFF;
    // SAFETY: plain Win32; attaching or allocating a console before any print.
    unsafe {
        if win32::AttachConsole(ATTACH_PARENT_PROCESS) == 0 {
            win32::AllocConsole();
        }
    }
}

#[cfg(not(windows))]
pub(crate) fn attach_console_for_cli() {}

/// Shows the launcher and waits until it closes. Returns the process exit code.
#[cfg(windows)]
pub(crate) fn run() -> anyhow::Result<()> {
    use std::os::windows::process::CommandExt;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;

    // Linked as a Windows app: no console of our own. PowerShell is started hidden with null
    // stdio so CreateProcess never inherits a missing console handle (os error 6 / 50).
    let program = std::env::current_exe()?;
    let Some(home) = home_dir() else {
        alert("Rebar: LOCALAPPDATA is not set.");
        return Ok(());
    };
    let extract_root = home.join("launcher");
    if let Err(e) = ensure_extracted(&extract_root) {
        alert(&format!(
            "Rebar: could not unpack the built-in launcher:\n{e}"
        ));
        return Ok(());
    }
    let script = extract_root.join("Rebar.ps1");
    let mut cmd = std::process::Command::new(powershell());
    cmd.args([
        "-NoProfile",
        "-NoLogo",
        "-ExecutionPolicy",
        "Bypass",
        "-STA",
        "-WindowStyle",
        "Hidden",
        "-File",
    ])
    .arg(&script);
    // Forward optional launcher shortcut flags (--play, --console <id>, --exit-on-close) to Rebar.ps1.
    let mut cli_args = std::env::args().skip(1).peekable();
    if cli_args
        .peek()
        .is_some_and(|a| a.eq_ignore_ascii_case("launcher"))
    {
        let _ = cli_args.next();
    }
    while let Some(arg) = cli_args.next() {
        if arg.eq_ignore_ascii_case("--play") {
            cmd.arg("-Play");
        } else if arg.eq_ignore_ascii_case("--exit-on-close") {
            cmd.arg("-ExitOnClose");
        } else if arg.eq_ignore_ascii_case("--console") {
            if let Some(val) = cli_args.next() {
                cmd.args(["-Console", &val]);
            }
        }
    }
    cmd.env("REBAR_LAUNCHER_EXE", &program)
    .env("REBAR_BUILD_EXE", &program)
    .env("REBAR_EMBEDDED_LAUNCHER", "1")
    .stdin(std::process::Stdio::null())
    .stdout(std::process::Stdio::null())
    .stderr(std::process::Stdio::null())
    .creation_flags(CREATE_NO_WINDOW);
    match cmd.spawn() {
        Ok(mut child) => {
            // SAFETY: plain Win32; transfers this process's foreground permission to the
            // launcher child so its WPF window opens in front of other apps on boot.
            unsafe {
                win32::AllowSetForegroundWindow(child.id());
            }
            match child.wait() {
                Ok(code) if code.success() => {}
                Ok(code) => alert(&format!("Rebar launcher exited with {code}.")),
                Err(e) => alert(&format!("Rebar launcher could not finish:\n{e}")),
            }
        }
        Err(e) => alert(&format!("Rebar launcher could not start:\n{e}")),
    }
    Ok(())
}

#[cfg(not(windows))]
pub(crate) fn run() -> anyhow::Result<()> {
    Ok(())
}

#[cfg(windows)]
mod win32 {
    #[link(name = "kernel32")]
    unsafe extern "system" {
        pub fn AttachConsole(process_id: u32) -> i32;
        pub fn AllocConsole() -> i32;
    }
    #[link(name = "user32")]
    unsafe extern "system" {
        pub fn AllowSetForegroundWindow(process_id: u32) -> i32;
        pub fn MessageBoxW(
            owner: *mut core::ffi::c_void,
            text: *const u16,
            caption: *const u16,
            kind: u32,
        ) -> i32;
    }
}

#[cfg(windows)]
fn alert(msg: &str) {
    let body: Vec<u16> = msg.encode_utf16().chain(std::iter::once(0)).collect();
    let title: Vec<u16> = "Rebar".encode_utf16().chain(std::iter::once(0)).collect();
    const MB_OK_ICONERROR: u32 = 0x10;
    // SAFETY: null owner; both strings are NUL-terminated UTF-16 that outlive the call.
    unsafe {
        win32::MessageBoxW(
            std::ptr::null_mut(),
            body.as_ptr(),
            title.as_ptr(),
            MB_OK_ICONERROR,
        );
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeSet;

    fn walk(dir: &Path, base: &Path, out: &mut BTreeSet<String>) {
        for entry in std::fs::read_dir(dir).expect("read launcher dir") {
            let path = entry.expect("dir entry").path();
            if path.is_dir() {
                walk(&path, base, out);
            } else {
                let rel = path.strip_prefix(base).unwrap().to_string_lossy();
                out.insert(rel.replace('\\', "/"));
            }
        }
    }

    fn launcher_dir() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../launcher")
    }

    #[test]
    fn the_pack_holds_every_launcher_file_but_run_time_artifacts() {
        let mut on_disk = BTreeSet::new();
        walk(&launcher_dir(), &launcher_dir(), &mut on_disk);
        let packed: BTreeSet<String> = FILES.iter().map(|(rel, _)| (*rel).to_owned()).collect();
        for rel in &on_disk {
            if rel == "launcher-folders.json"
                || rel.ends_with(".exe")
                || rel == ".gitignore"
                || rel == "README.md"
                || rel == "Build-Exe.ps1"
                || rel == "Install-Rebar.ps1"
                || rel == "ui/intro/README.txt"
                || rel == "ui/intro/Rebar.png"
                || rel.starts_with("tests/")
            {
                continue;
            }
            assert!(packed.contains(rel), "launcher/{rel} is not in the pack");
        }
        // Files the launcher runs from beside Rebar.ps1 at run time must be packed, never skipped.
        for rel in ["Rebar.ps1", "Set-RebarContainment.ps1"] {
            assert!(packed.contains(rel), "launcher/{rel} is run from the pack but is not in it");
        }
        assert!(
            !packed.contains("ui/intro/Rebar.png") && !packed.iter().any(|r| r.starts_with("tests/")),
            "bake source and tests stay out of the pack"
        );
        for rel in ["Rebar.ps1", "ui/Rebar.ico", "ui/Main.xaml", "credits.md"] {
            assert!(packed.contains(rel), "{rel} must be packed");
        }
    }

    #[test]
    fn the_pack_extracts_whole_with_the_files_unchanged() {
        let dest = std::env::temp_dir().join(format!("rebar-launcher-pack-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dest);
        ensure_extracted(&dest).expect("extract");
        for (rel, bytes) in FILES {
            let got = std::fs::read(dest.join(rel)).unwrap_or_else(|e| panic!("{rel}: {e}"));
            assert_eq!(&got, bytes, "{rel} differs after extraction");
        }
        assert!(dest.join("EMBED_STAMP.txt").is_file());
        let _ = std::fs::remove_dir_all(&dest);
    }

    #[test]
    fn the_fetch_scripts_ride_in_the_pack_and_the_tests_do_not() {
        let packed: BTreeSet<&str> = FILES.iter().map(|(rel, _)| *rel).collect();
        assert!(packed.contains("get-runtimes.ps1") && packed.contains("get-common.ps1"));
        assert!(
            !packed
                .iter()
                .any(|rel| rel.ends_with(".Tests.ps1") && rel.starts_with("get-"))
        );
    }

    #[test]
    fn the_replacement_shaders_extract_whole_once_and_old_stamps_go() {
        assert!(!SHADERS.is_empty(), "build.rs packs target/shader-replace");
        let base = std::env::temp_dir().join(format!("rebar-shader-pack-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(base.join("0000old")).unwrap();
        let dir = extract_shaders(&base).expect("extract");
        assert_eq!(dir, base.join(SHADER_STAMP));
        for (rel, bytes) in SHADERS {
            let got = std::fs::read(dir.join(rel)).unwrap_or_else(|e| panic!("{rel}: {e}"));
            assert_eq!(&got, bytes, "{rel} differs after extraction");
        }
        assert!(
            !base.join("0000old").exists(),
            "an older stamp's folder is removed"
        );
        assert_eq!(
            extract_shaders(&base).expect("again"),
            dir,
            "a second call reuses the folder"
        );
        let _ = std::fs::remove_dir_all(&base);
    }

    /// A JSON string, ASCII only (the launcher's files are ASCII): `"`, `\`, control
    /// characters and everything past ASCII as `\uXXXX` escapes.
    fn json_string(s: &str) -> String {
        let mut out = String::from("\"");
        for unit in s.encode_utf16() {
            match unit {
                0x22 => out.push_str("\\\""),
                0x5C => out.push_str("\\\\"),
                0x20..=0x7E => out.push(unit as u8 as char),
                _ => out.push_str(&format!("\\u{unit:04x}")),
            }
        }
        out.push('"');
        out
    }

    /// The in-game options (`rebar_game::settings::SETTINGS`, what F10 and `settings.ini`
    /// offer) as the launcher reads them from `launcher/lib/GameSettings.json`: in the
    /// file's order, each with its section, label, what it does, its choices as the file
    /// spells them, when a change reaches the game, and the switch that wins over it.
    fn game_settings_json() -> String {
        use rebar_game::settings::{Page, SETTINGS, When};
        let mut out = String::from("{\r\n  \"about\": \"Generated from rebar_game::settings::SETTINGS and the F10 panel options by the test the_game_settings_catalog_is_current in apps/rebar/src/launcher_ui.rs; do not edit by hand.\",\r\n  \"settings\": [\r\n");
        // Host panel options F10 also offers. Kept in step with rebar_hle settings panels.
        let panel: [(&str, &str, &str, &[&str], &str); 3] = [
            ("panel_position", "Performance overlay position", "Choose which corner of the screen shows F9.", &["top-left", "top-right", "bottom-left", "bottom-right"], "REBAR_PANEL_POSITION"),
            ("menu_scale", "Settings menu size", "Resize the F10 menu and its text. The menu stays centered.", &["75%", "80%", "85%", "90%", "95%", "100%", "105%", "110%", "115%"], "REBAR_MENU_SCALE"),
            ("overlay_opacity", "Overlay opacity", "Lower values show more of the game behind F9, F10 and notices. Text stays solid.", &["40%", "45%", "50%", "55%", "60%", "65%", "70%", "75%", "80%", "85%", "90%", "95%", "100%"], "REBAR_OVERLAY_OPACITY"),
        ];
        let total = SETTINGS.len() + panel.len();
        for (i, s) in SETTINGS.iter().enumerate() {
            let section = match s.page {
                Page::Picture => "picture",
                Page::Untested => "untested",
            };
            let when = match s.when {
                When::Now => "Takes effect at once.".to_owned(),
                When::Reset => "Takes effect at once: the game makes its renderer's resources again.".to_owned(),
                When::Start(why) => format!("Takes effect at the next start ({why})."),
            };
            let choices: Vec<String> = s.choices.iter().map(|c| json_string(c.text)).collect();
            let env = s.env.map_or("null".to_owned(), json_string);
            out.push_str(&format!(
                "    {{ \"key\": {}, \"section\": {}, \"label\": {}, \"about\": {}, \"choices\": [{}], \"when\": {}, \"env\": {} }}{}\r\n",
                json_string(s.key),
                json_string(section),
                json_string(s.label),
                json_string(s.about),
                choices.join(", "),
                json_string(&when),
                env,
                if i + 1 < total { "," } else { "" }
            ));
        }
        for (i, (key, label, about, choices, env)) in panel.iter().enumerate() {
            let choice_json: Vec<String> = choices.iter().map(|c| json_string(c)).collect();
            out.push_str(&format!(
                "    {{ \"key\": {}, \"section\": {}, \"label\": {}, \"about\": {}, \"choices\": [{}], \"when\": {}, \"env\": {} }}{}\r\n",
                json_string(key),
                json_string("picture"),
                json_string(label),
                json_string(about),
                choice_json.join(", "),
                json_string("Takes effect at once."),
                json_string(env),
                if SETTINGS.len() + i + 1 < total { "," } else { "" }
            ));
        }
        out.push_str("  ]\r\n}\r\n");
        out
    }

    /// `launcher/lib/GameSettings.json` is what `game_settings_json` makes of the options
    /// this build has. `REBAR_WRITE_GAME_SETTINGS=1 cargo test -p rebar game_settings_catalog`
    /// writes it again after a sync changed them.
    #[test]
    fn the_game_settings_catalog_is_current() {
        let path = launcher_dir().join("lib/GameSettings.json");
        let want = game_settings_json();
        if std::env::var("REBAR_WRITE_GAME_SETTINGS").is_ok_and(|v| v == "1") {
            std::fs::write(&path, &want).expect("write GameSettings.json");
        }
        let have = std::fs::read_to_string(&path).unwrap_or_default();
        assert!(
            have.replace("\r\n", "\n") == want.replace("\r\n", "\n"),
            "launcher/lib/GameSettings.json is not this build's options; run REBAR_WRITE_GAME_SETTINGS=1 cargo test -p rebar game_settings_catalog"
        );
        assert!(want.is_ascii());
    }
}
