#!/usr/bin/env python3
"""vodka-sync: turn a vodka commit into the same tree with Rebar names.

    python sync/vodka-sync.py <vodka-clone> <ref> <dest>

Extracts `git archive <ref>` of the vodka clone, drops vodka-only non-engine paths that
Rebar owns or does not ship, applies Rebar's engine patch(es) in sync/patches/*.patch
(in vodka/larp names), renames paths and text from larp/vodka to rebar, and makes <dest>
match the result exactly (`.git` is never touched).

No scrub rules, no dual-upstream merging: pure vodka renamed cleanly to Rebar.
"""
import io
import os
import pathlib
import shutil
import subprocess
import sys
import tarfile
import tempfile

# Fixed text rules, applied in order. Specific literals and URLs first so general rules
# cannot mangle them. Fixed-size byte slices keep identical byte lengths.
TEXT_RULES = [
    ('b"larp dstorage\\0\\0\\0"', 'b"rebar dstorage\\0\\0"'),
    ('id[..4].copy_from_slice(b"larp")', 'id[..4].copy_from_slice(b"rbar")'),
    ("https://github.com/skuza-oss/vodka", "https://github.com/UncleTyrone/rebar-main"),
    ("skuza-oss/vodka", "UncleTyrone/rebar-main"),
    ("https://github.com/larpcity/larp", "https://github.com/UncleTyrone/rebar-main"),
    ("https://git.larpcity.xyz/larpcity/larp", "https://github.com/UncleTyrone/rebar-main"),
    ("https://github.com/gamingwithhomie/larp", "https://github.com/UncleTyrone/rebar-main"),
    ("larpcity/larp", "UncleTyrone/rebar-main"),
    ("gamingwithhomie/larp", "UncleTyrone/rebar-main"),
    ("LarpCity", "Rebar"),
    ("larp           build", "rebar          build"),
    ("larp", "rebar"),
    ("LARP", "REBAR"),
    ("Larp", "Rebar"),
    ("vodka", "rebar"),
    ("VODKA", "REBAR"),
    ("Vodka", "Rebar"),
]

PATH_RULES = [
    ("larp", "rebar"),
    ("LARP", "REBAR"),
    ("Larp", "Rebar"),
    ("vodka", "rebar"),
    ("VODKA", "REBAR"),
    ("Vodka", "Rebar"),
]

# Binary or pre-hashed files copied verbatim.
BINARY_SUFFIXES = {
    ".png", ".ico", ".jpg", ".jpeg", ".gif", ".bin", ".dll", ".exe", ".pdb",
    ".zip", ".7z", ".dxil", ".dxbc", ".spv", ".ttf", ".otf", ".woff", ".woff2",
    ".wav", ".ogg", ".mp3", ".digests",
}

# Exact vodka files Rebar drops so Rebar's own files never conflict on merge.
DROP_FILES = {
    "README.md",
    "CHANGELOG.md",
    "CLAUDE.md",
    "CONTRIBUTING.md",
    "AGENTS.md",
}

# Whole vodka directories Rebar drops (replaced by Rebar's own launcher/, scripts/, .github/, etc.,
# plus upstream's pre-signed larp shader translation digests which do not match renamed REBAR_* keys).
DROP_PREFIXES = (
    "launcher/",
    "scripts/",
    ".github/",
    ".agents/",
    "evals/",
    "crates/larp-shader/translation/",
)

# Engine crates include these vodka launcher files at compile time. Keep them even
# though Rebar replaces the rest of vodka's launcher.
KEEP_FILES = {
    "launcher/src/theme.css",
    "launcher/src/vram-model.json",
}

# Engine tests import vodka's evidence helpers. Keep that folder; Rebar's own
# scripts live under scripts/build and scripts/get.
KEEP_PREFIXES = (
    "scripts/evidence/",
)

PATCHES = pathlib.Path(__file__).resolve().parent / "patches"


def is_dropped(rel: str) -> bool:
    if rel in KEEP_FILES or any(rel.startswith(p) for p in KEEP_PREFIXES):
        return False
    if rel in DROP_FILES:
        return True
    return any(rel.startswith(p) for p in DROP_PREFIXES)


def rename_text(s: str) -> str:
    for a, b in TEXT_RULES:
        s = s.replace(a, b)
    return s


def rename_path(p: str) -> str:
    for a, b in PATH_RULES:
        p = p.replace(a, b)
    return p


def patch_targets(text: str) -> list:
    out = []
    for line in text.splitlines():
        if line.startswith("diff --git ") and " b/" in line:
            # The only line a binary file's entry has with its name (no +++ line).
            name = line.rsplit(" b/", 1)[1].strip()
            if name not in out:
                out.append(name)
        elif line.startswith("+++ "):
            name = line[4:].split("\t")[0].strip()
            if name == "/dev/null":
                continue
            if name.startswith("b/"):
                name = name[2:]
            if name not in out:
                out.append(name)
    return out


def _git_objects_dir(clone: str) -> str:
    r = subprocess.run(
        ["git", "-C", clone, "rev-parse", "--git-path", "objects"],
        capture_output=True, text=True,
    )
    if r.returncode != 0:
        return ""
    p = pathlib.Path(r.stdout.strip())
    if not p.is_absolute():
        p = pathlib.Path(clone) / p
    return str(p)


def apply_patches(files: dict, clone: str = "") -> list:
    applied = []
    objects = _git_objects_dir(clone) if clone else ""
    if not PATCHES.is_dir():
        return applied
    for patch in sorted(PATCHES.glob("*.patch")):
        text = patch.read_bytes().decode("utf-8").replace("\r\n", "\n")
        targets = patch_targets(text)
        with tempfile.TemporaryDirectory(prefix="vodka-sync-") as tmp:
            root = pathlib.Path(tmp)
            crlf = {}
            for t in targets:
                if t in files:
                    crlf[t] = b"\r\n" in files[t]
                    out = root / t
                    out.parent.mkdir(parents=True, exist_ok=True)
                    out.write_bytes(files[t].replace(b"\r\n", b"\n"))
            (root / ".patch").write_bytes(text.encode("utf-8"))
            r = subprocess.run(
                ["git", "apply", "--whitespace=nowarn", "-p1", ".patch"],
                cwd=root, capture_output=True, text=True,
            )
            if r.returncode != 0 and objects:
                subprocess.run(["git", "init", "-q"], cwd=root, check=True, capture_output=True)
                subprocess.run(["git", "add", "-A"], cwd=root, check=True, capture_output=True)
                subprocess.run(
                    ["git", "-c", "user.email=rebar@local", "-c", "user.name=rebar",
                     "commit", "-q", "-m", "base", "--allow-empty"],
                    cwd=root, check=True, capture_output=True,
                )
                env = dict(os.environ)
                env["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = objects
                r = subprocess.run(
                    ["git", "apply", "--3way", "--whitespace=nowarn", "-p1", ".patch"],
                    cwd=root, capture_output=True, text=True, env=env,
                )
            if r.returncode != 0:
                raise SystemExit(
                    f"vodka-sync: {patch.name} does not apply cleanly to this vodka commit:\n"
                    f"{r.stderr.strip()}"
                )
            for t in targets:
                out = root / t
                if not out.exists():
                    files.pop(t, None)
                    continue
                data = out.read_bytes()
                if b"\0" in data[:8192]:
                    # A binary file the patch adds or changes: kept byte for byte.
                    files[t] = data
                    continue
                data = data.replace(b"\r\n", b"\n")
                files[t] = data.replace(b"\n", b"\r\n") if crlf.get(t) else data
        applied.append(patch.name)
    return applied


def convert(rel: str, data: bytes) -> bytes:
    if pathlib.PurePosixPath(rel).suffix.lower() in BINARY_SUFFIXES or b"\0" in data[:8192]:
        return data
    try:
        s = data.decode("utf-8")
    except UnicodeDecodeError:
        return data
    return rename_text(s).encode("utf-8")


def prepare(clone: str, ref: str):
    """vodka's files at `ref` in vodka's own names, minus what Rebar drops and with
    sync/patches applied: (sha, {path: bytes}, [patch names]). engine-patch.py starts here too."""
    sha = subprocess.run(
        ["git", "-C", clone, "rev-parse", ref],
        capture_output=True, text=True, check=True,
    ).stdout.strip()
    tar = subprocess.run(
        ["git", "-C", clone, "archive", "--format=tar", sha],
        capture_output=True, check=True,
    ).stdout

    raw = {}
    with tarfile.open(fileobj=io.BytesIO(tar)) as t:
        for m in t.getmembers():
            if not m.isfile():
                continue
            rel = m.name[2:] if m.name.startswith("./") else m.name
            if is_dropped(rel):
                continue
            raw[rel] = t.extractfile(m).read()

    applied = apply_patches(raw, clone=clone)
    return sha, raw, applied


def main() -> int:
    if len(sys.argv) != 4:
        print(__doc__)
        return 2
    clone, ref, dest = sys.argv[1], sys.argv[2], pathlib.Path(sys.argv[3])
    sha, raw, applied = prepare(clone, ref)

    want = {}
    for rel, data in raw.items():
        want[rename_path(rel)] = convert(rel, data)

    dest.mkdir(parents=True, exist_ok=True)
    # Remove tracked/untracked files in dest that are no longer in want (preserve .git).
    for dirpath, dirnames, filenames in os.walk(dest, topdown=False):
        rel_dir = pathlib.Path(dirpath).relative_to(dest)
        if rel_dir.parts and rel_dir.parts[0] == ".git":
            continue
        for fn in filenames:
            if rel_dir == pathlib.Path(".") and fn == ".git":
                continue
            rel_posix = (rel_dir / fn).as_posix()
            if rel_posix not in want:
                os.remove(pathlib.Path(dirpath) / fn)
        for dn in dirnames:
            if rel_dir == pathlib.Path(".") and dn == ".git":
                continue
            sub = pathlib.Path(dirpath) / dn
            try:
                sub.rmdir()
            except OSError:
                pass

    written = 0
    for rel_posix, data in want.items():
        out = dest / pathlib.PurePosixPath(rel_posix)
        if out.exists() and out.read_bytes() == data:
            continue
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_bytes(data)
        written += 1

    print(
        f"vodka-sync: {sha[:12]} -> {dest} "
        f"({len(want)} files, {written} updated, patches: {', '.join(applied) or 'none'})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
