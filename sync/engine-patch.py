#!/usr/bin/env python3
"""engine-patch: keep Rebar's changes to vodka's engine files in sync/patches.

    python sync/engine-patch.py --check
    python sync/engine-patch.py <name> <path-prefix>... [--ref <vodka-ref>] [--vodka <clone>]

The sync rebuilds every vodka-owned file from vodka's commit, so a change made to one
directly, outside sync/patches, is lost or conflicts at the next sync. This compares what
the sync would write (vodka's files in Rebar names, with sync/patches applied) against the
files committed here:

  --check   lists the engine files that differ, and exits 1 if any does.
  <name>    writes sync/patches/NNNN-<name>.patch from the differences under the given
            path prefixes (as in the tree, e.g. crates/rebar-overlay), in vodka's own names
            (larp, vodka) so the sync applies it before it renames. Run it once per
            feature, then --check: it prints nothing left over.

Files Rebar owns (launcher/, scripts/build/, ... see sync/README.md), the hook lines in
apps/rebar/build.rs and main.rs, Cargo.lock and the pinned-hash tests (take-vodka.ps1
repins those) are left out. Only committed files are compared.
"""
import difflib
import importlib.util
import pathlib
import re
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True  # no __pycache__ in sync/ from loading vodka-sync.py

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parent
DEFAULT_VODKA = r"D:\GTA 6\sources\vodka"

_spec = importlib.util.spec_from_file_location("vodka_sync", HERE / "vodka-sync.py")
vs = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(vs)

OWNED = re.compile(
    r"^(launcher/|bat/|scripts/build/|scripts/get/|sync/|docs/launchers/|docs/images/|\.github/"
    r"|docs/environment-variables\.md$|README\.md$|AGENTS\.md$"
    r"|apps/rebar/build_rebar\.rs$|apps/rebar/build_winres\.rs$|apps/rebar/src/launcher_ui\.rs$)"
)
# Not patched: Rebar's hook lines, the lock file, and the pins take-vodka.ps1 repins.
LEFT_OUT = {
    "Cargo.lock",
    "apps/rebar/build.rs",
    "apps/rebar/src/main.rs",
    "crates/rebar-gpu/tests/v072_cache_compat.rs",
    "crates/rebar-formats/src/bcpack/parity.rs",
    "crates/rebar-gpu/src/shader_cache.rs",
    "crates/rebar-gpu/src/pipeline/inline_v2.rs",
}


def git(*args, cwd=REPO, check=True, text=True):
    return subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=text, check=check)


def left_out(rel: str) -> bool:
    if rel in LEFT_OUT:
        return True
    if rel in vs.KEEP_FILES or any(rel.startswith(p) for p in vs.KEEP_PREFIXES):
        return False
    return bool(OWNED.match(rel))


def last_synced_ref() -> str:
    body = git("log", "--all", "--grep=^Vodka-Upstream: ", "--format=%B", "-n", "1").stdout
    m = re.search(r"^Vodka-Upstream: ([0-9a-f]{40})", body, re.M)
    if not m:
        raise SystemExit("engine-patch: no commit with a Vodka-Upstream trailer; pass --ref")
    return m.group(1)


def committed(rel: str):
    """The file as it is in the working tree (LF for text), if it is tracked and there."""
    path = REPO / rel
    if not path.is_file():
        return None
    data = path.read_bytes()
    return data if b"\0" in data[:8192] else data.replace(b"\r\n", b"\n")


def prelike(pre: bytes, post: bytes) -> bytes:
    """`post` written the way vodka would have: lines the change left alone keep vodka's own
    names, so the patch's context matches vodka's text and only the change is new."""
    pre_text = pre.decode("utf-8")
    pre_lines = pre_text.splitlines(keepends=True)
    renamed = vs.rename_text(pre_text).splitlines(keepends=True)
    if len(renamed) != len(pre_lines):
        raise SystemExit("engine-patch: renaming changed a file's line count")
    post_lines = post.decode("utf-8").splitlines(keepends=True)
    out = []
    for tag, i1, i2, j1, j2 in difflib.SequenceMatcher(None, renamed, post_lines, autojunk=False).get_opcodes():
        out += pre_lines[i1:i2] if tag == "equal" else post_lines[j1:j2]
    return "".join(out).encode("utf-8")


def differences(clone: str, ref: str):
    """(sha, [(post path, pre path or None, pre bytes or None, post bytes)]) for the engine files
    whose committed text is not what the sync would write."""
    sha, raw, _ = vs.prepare(clone, ref)
    by_post = {vs.rename_path(k): k for k in raw}
    tracked = git("ls-files").stdout.splitlines()
    found = []
    for rel in tracked:
        if left_out(rel):
            continue
        post = committed(rel)
        if post is None:
            continue
        key = by_post.get(rel)
        if key is None:
            found.append((rel, None, None, post))
            continue
        pre = raw[key]
        if b"\0" not in pre[:8192]:
            # vodka's files can come out of `git archive` with CRLF; the sync patches them as LF.
            pre = pre.replace(b"\r\n", b"\n")
        want = pre if b"\0" in pre[:8192] else vs.convert(key, pre)
        if want != post:
            found.append((rel, key, pre, post))
    return sha, found


def next_number() -> int:
    numbers = [int(p.name[:4]) for p in vs.PATCHES.glob("[0-9][0-9][0-9][0-9]-*.patch")]
    return max(numbers, default=0) + 1


def write_patch(name: str, found) -> pathlib.Path:
    with tempfile.TemporaryDirectory(prefix="engine-patch-") as tmp:
        root = pathlib.Path(tmp)
        cfg = ["-c", "core.autocrlf=false", "-c", "core.safecrlf=false", "-c", "user.email=rebar@local", "-c", "user.name=rebar"]
        subprocess.run(["git", *cfg, "init", "-q"], cwd=root, check=True, capture_output=True)
        for rel, key, pre, _ in found:
            if key is not None:
                (root / key).parent.mkdir(parents=True, exist_ok=True)
                (root / key).write_bytes(pre)
        subprocess.run(["git", *cfg, "add", "-A"], cwd=root, check=True, capture_output=True)
        subprocess.run(["git", *cfg, "commit", "-q", "-m", "vodka", "--allow-empty"], cwd=root, check=True, capture_output=True)
        for rel, key, pre, post in found:
            path = rel if key is None else key
            data = post if key is None or b"\0" in post[:8192] else prelike(pre, post)
            (root / path).parent.mkdir(parents=True, exist_ok=True)
            (root / path).write_bytes(data)
        subprocess.run(["git", *cfg, "add", "-A"], cwd=root, check=True, capture_output=True)
        diff = subprocess.run(
            ["git", *cfg, "diff", "--cached", "--binary", "--no-color", "--no-ext-diff", "-U3"],
            cwd=root, check=True, capture_output=True,
        ).stdout
    out = vs.PATCHES / f"{next_number():04d}-{name}.patch"
    out.write_bytes(diff.replace(b"\r\n", b"\n"))
    return out


def main(argv) -> int:
    args = list(argv)

    def option(flag, default):
        if flag in args:
            i = args.index(flag)
            value = args[i + 1]
            del args[i:i + 2]
            return value
        return default

    ref = option("--ref", "")
    clone = option("--vodka", DEFAULT_VODKA)
    check = "--check" in args
    if check:
        args.remove("--check")
    if not check and len(args) < 2:
        print(__doc__)
        return 2
    sha, found = differences(clone, ref or last_synced_ref())
    if check:
        for rel, key, _, _ in found:
            print(("new   " if key is None else "differs ") + rel)
        print(f"engine-patch: {len(found)} engine file(s) differ from vodka {sha[:9]} plus sync/patches")
        return 1 if found else 0
    name, prefixes = args[0], tuple(args[1:])
    chosen = [f for f in found if f[0].startswith(prefixes)]
    if not chosen:
        print("engine-patch: nothing differs under those prefixes")
        return 1
    out = write_patch(name, chosen)
    print(f"engine-patch: {out.name}: {len(chosen)} file(s)")
    for f in chosen:
        print("  " + f[0])
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
