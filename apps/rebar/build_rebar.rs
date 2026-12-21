//! Rebar-only build steps for `rebar.exe`, kept out of larp's `build.rs` (which only calls `run`):
//!
//! * the Rebar icon and version-info resource linked into the exe (`build_winres.rs`);
//! * the launcher (`launcher/`, a WPF / PowerShell program) plus larp's own recommendation files
//!   (`docs/launchers/*.bat`, `docs/environment-variables.md`) packed into `$OUT_DIR/launcher_files.rs`
//!   as `include_bytes!` entries, so `src/launcher_ui.rs` can extract and start it. The recommendation
//!   files are larp's, synced with its code, so the launcher's startup flags follow larp's.
//!
//! No crate is needed: the table is plain Rust.

#[path = "build_winres.rs"]
mod winres;

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::{env, fs, io};

/// Files the launcher cannot run without.
const REQUIRED: &[&str] = &["Rebar.ps1", "ui/Rebar.ico"];

/// Reference files packed under `reference/` (path in the repository, name in the pack).
const REFERENCE: &[(&str, &str)] = &[
    (
        "docs/environment-variables.md",
        "reference/environment-variables.md",
    ),
    ("docs/frame-warp.md", "reference/frame-warp.md"),
    ("docs/frame-generation.md", "reference/frame-generation.md"),
];
/// Whole folders of reference files packed under `reference/`.
const REFERENCE_DIRS: &[(&str, &str, &[&str])] = &[("docs/launchers", "reference", &["bat", "md"])];

pub fn run() -> io::Result<()> {
    let manifest = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    let root = manifest.join("../..");
    let out = PathBuf::from(env::var("OUT_DIR").unwrap());
    println!("cargo:rerun-if-changed=build_rebar.rs");
    println!("cargo:rerun-if-changed=build_winres.rs");

    embed_windows_resources(&root, &out)?;
    pack_launcher(&root, &out)
}

fn embed_windows_resources(root: &Path, out: &Path) -> io::Result<()> {
    let icon = root.join("launcher/ui/Rebar.ico");
    println!("cargo:rerun-if-changed={}", icon.display());
    if env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows")
        || env::var("CARGO_CFG_TARGET_ENV").as_deref() != Ok("msvc")
    {
        return Ok(());
    }
    let version = env::var("CARGO_PKG_VERSION").unwrap_or_else(|_| "0".into());
    let res = out.join("rebar.res");
    winres::write_res(
        &icon,
        &winres::Identity {
            product_name: "Rebar",
            file_description: "Rebar",
            internal_name: "rebar",
            original_filename: "rebar.exe",
            company_name: "Rebar contributors",
            legal_copyright: "Rebar contributors. GPL-3.0-or-later",
            version: &version,
        },
        &res,
    )?;
    println!("cargo:rustc-link-arg-bins={}", res.display());
    Ok(())
}

/// Paths under launcher/ that are not packed into rebar.exe (dev/test/bake-only files).
/// `Set-RebarContainment.ps1` is packed: the launcher's network block runs it from beside Rebar.ps1.
fn skip(rel: &str) -> bool {
    rel == "launcher-folders.json"
        || rel.ends_with(".exe")
        || rel == ".gitignore"
        || rel == "README.md"
        || rel == "Build-Exe.ps1"
        || rel == "Install-Rebar.ps1"
        || rel == "ui/intro/README.txt"
        || rel == "ui/intro/Rebar.png" // bake source for the wordmark layers; not used at run time
        || rel.starts_with("tests/")
}

fn pack_launcher(root: &Path, out: &Path) -> io::Result<()> {
    let launcher = root.join("launcher");
    println!("cargo:rerun-if-changed={}", launcher.display());
    let mut files: BTreeMap<String, PathBuf> = BTreeMap::new();
    for path in walk(&launcher)? {
        let rel = path
            .strip_prefix(&launcher)
            .unwrap()
            .to_string_lossy()
            .replace('\\', "/");
        if !skip(&rel) {
            println!("cargo:rerun-if-changed={}", path.display());
            files.insert(rel, path);
        }
    }
    for rel in REQUIRED {
        if !files.contains_key(*rel) {
            return Err(io::Error::new(
                io::ErrorKind::NotFound,
                format!("launcher pack is missing {rel}"),
            ));
        }
    }
    for (from, to) in REFERENCE {
        let path = root.join(from);
        println!("cargo:rerun-if-changed={}", path.display());
        if path.is_file() {
            files.insert((*to).to_owned(), path);
        }
    }
    for (dir, to, exts) in REFERENCE_DIRS {
        let dir_path = root.join(dir);
        println!("cargo:rerun-if-changed={}", dir_path.display());
        if !dir_path.is_dir() {
            continue;
        }
        for path in walk(&dir_path)? {
            let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("");
            if exts.contains(&ext) {
                let name = path.file_name().unwrap().to_string_lossy().into_owned();
                files.insert(format!("{to}/{name}"), path);
            }
        }
    }
    let license = root.join("LICENSE");
    if license.is_file() {
        files.insert("LICENSE".to_owned(), license);
    }
    // The runtime fetch scripts (scripts/get/get-*.ps1) ride in the pack, flat at its root, where the
    // launcher looks for get-runtimes.ps1 (`Find-RuntimesScript`), so a release is the exe alone.
    let get_dir = root.join("scripts/get");
    println!("cargo:rerun-if-changed={}", get_dir.display());
    if get_dir.is_dir() {
        for entry in fs::read_dir(&get_dir)? {
            let path = entry?.path();
            let name = path.file_name().unwrap().to_string_lossy().into_owned();
            if path.is_file()
                && name.starts_with("get-")
                && name.ends_with(".ps1")
                && !name.ends_with(".Tests.ps1")
            {
                println!("cargo:rerun-if-changed={}", path.display());
                files.insert(name, path);
            }
        }
    }

    // The compiled replacement shaders (`target/shader-replace`, written by larp's `build.rs` just
    // before this runs). They are a separate table: `main` extracts them on demand to
    // `%LOCALAPPDATA%\rebar\shader-replace\<stamp>` when no `shader-replace` folder sits beside the exe.
    let shader_dir = root.join("target/shader-replace");
    println!("cargo:rerun-if-changed={}", shader_dir.display());
    let mut shaders: BTreeMap<String, PathBuf> = BTreeMap::new();
    if shader_dir.is_dir() {
        // Subfolders (`heap-2097152`, `nvidia-od`, ...) hold variants: keep the relative paths.
        for path in walk(&shader_dir)? {
            let rel = path
                .strip_prefix(&shader_dir)
                .unwrap()
                .to_string_lossy()
                .replace('\\', "/");
            println!("cargo:rerun-if-changed={}", path.display());
            shaders.insert(rel, path);
        }
    }
    if shaders.is_empty() {
        println!(
            "cargo:warning=no compiled replacement shaders under target/shader-replace: rebar.exe carries none"
        );
    }

    // The stamp: the version plus a hash of every packed file, so any change re-extracts.
    let version = env::var("CARGO_PKG_VERSION").unwrap_or_else(|_| "0".into());
    let mut table = String::new();
    push_table(
        &mut table,
        "FILES",
        "Every file of the launcher pack: its relative path and its bytes.",
        &files,
    )?;
    table.push_str(&format!(
        "/// `version+hash` of the pack.\npub const STAMP: &str = {:?};\n",
        format!("{version}+{}", digest(&files)?)
    ));
    push_table(
        &mut table,
        "SHADERS",
        "Every compiled replacement shader: its path below the folder (with `/`) and its bytes.",
        &shaders,
    )?;
    table.push_str(&format!(
        "/// Hash of the replacement shaders (the name of their extract folder).\npub const SHADER_STAMP: &str = {:?};\n",
        digest(&shaders)?
    ));
    fs::write(out.join("launcher_files.rs"), table)
}

/// A hash of every name and content, in name order.
fn digest(files: &BTreeMap<String, PathBuf>) -> io::Result<String> {
    use std::hash::{DefaultHasher, Hash, Hasher};
    let mut h = DefaultHasher::new();
    for (rel, path) in files {
        rel.hash(&mut h);
        fs::read(path)?.hash(&mut h);
    }
    Ok(format!("{:016x}", h.finish()))
}

/// One `pub static NAME: &[(&str, &[u8])]` of `include_bytes!` entries.
fn push_table(
    table: &mut String,
    name: &str,
    doc: &str,
    files: &BTreeMap<String, PathBuf>,
) -> io::Result<()> {
    table.push_str(&format!(
        "/// {doc}\npub static {name}: &[(&str, &[u8])] = &[\n"
    ));
    for (rel, path) in files {
        let abs = fs::canonicalize(path)?;
        let abs = abs.to_string_lossy().trim_start_matches(r"\\?\").to_owned();
        table.push_str(&format!("    ({rel:?}, include_bytes!({abs:?})),\n"));
    }
    table.push_str("];\n");
    Ok(())
}

fn walk(dir: &Path) -> io::Result<Vec<PathBuf>> {
    let mut out = Vec::new();
    for entry in fs::read_dir(dir)? {
        let path = entry?.path();
        if path.is_dir() {
            out.extend(walk(&path)?);
        } else {
            out.push(path);
        }
    }
    Ok(out)
}
