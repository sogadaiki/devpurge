"""Read-only checks for paths the CLI would otherwise remove automatically."""
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import time
import unicodedata


def output(args):
    result = subprocess.run(args, capture_output=True, check=True, timeout=15)
    if result.stderr:
        raise ValueError("incomplete inventory")
    return result.stdout


def in_use(directory):
    # Include process working directories. Never log process arguments or open files.
    files = output(["/usr/sbin/lsof", "-nP", "-F0n"])
    if not files.startswith(b"p") or b"\0n/" not in files:
        raise ValueError("no open-file inventory")
    prefix = b"n" + os.fsencode(directory)
    return any(field == prefix or field.startswith(prefix + b"/") for field in files.split(b"\0"))


def app_idle(pattern):
    names = output(["/bin/ps", "-axo", "comm="]).decode(errors="replace").splitlines()
    return bool(names) and not any(re.search(pattern, name, re.I) for name in names)


def reference(repo, target):
    """Check file and directory links outside the target, including build projects."""
    data = output(["git", "-C", str(repo), "worktree", "list", "--porcelain", "-z"])
    roots = [Path(os.fsdecode(line[9:])) for line in data.split(b"\0")
             if line.startswith(b"worktree ")]
    if not roots or not data.endswith(b"\0\0"):
        raise ValueError("incomplete worktree inventory")
    pending = []
    for root in roots:
        try:
            pending.append(root.resolve(strict=True))
        except FileNotFoundError:
            if root == roots[0]:
                raise
            # A prunable registration has no files that can refer to this checkout.
    target = target.resolve(strict=True)
    seen = set()
    deadline = time.monotonic() + 12
    while pending:
        folder = pending.pop()
        if folder == target or target in folder.parents or folder in seen:
            continue
        if len(seen) >= 100000 or time.monotonic() > deadline:
            raise ValueError("link check incomplete")
        seen.add(folder)
        with os.scandir(folder) as entries:
            for entry in entries:
                if entry.is_symlink():
                    link = Path(entry.path)
                    # Keep both the immediate hop and final destination. Removing
                    # an intermediate checkout can also break a chain of links.
                    direct = Path(os.path.abspath(link.parent / os.readlink(link)))
                    resolved = link.resolve()
                    if any(p == target or target in p.parents for p in (direct, resolved)):
                        return link
                elif entry.name not in {".git", "node_modules", ".venv", "venv",
                                        ".godot", ".next", "__pycache__"} and entry.is_dir(follow_symlinks=False):
                    pending.append(Path(entry.path))
    return None


def gradle_transforms(folder, protected=()):
    """Only derived transform entries from a locally installed Gradle version."""
    base = Path.home() / ".gradle"
    version = folder.parent.name
    if (not re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", version)
            or folder != base / "caches" / version / "transforms"
            or folder.resolve(strict=True) != folder):
        return False
    tag = base / "caches/CACHEDIR.TAG"
    if tag.is_symlink() or not tag.is_file():
        return False
    with tag.open("rb") as source:
        if source.readline(80).strip() != b"Signature: 8a477f597d28d172789f06886806bc55":
            return False
    inputs = base / "caches/modules-2/files-2.1"
    if not inputs.is_dir() or inputs.resolve() != inputs:
        return False
    if not any(p.is_file() and p.resolve() == p and p.stat().st_size > 0
               for p in inputs.glob("*/*/*/*/*") if p.suffix in {".jar", ".aar"}):
        return False
    pattern = f"gradle-{version}-*/*/gradle-{version}/bin/gradle"
    if not any(p.is_file() and p.resolve() == p and os.access(p, os.X_OK)
               for p in (base / "wrapper/dists").glob(pattern)):
        return False
    entries = 0
    for item in folder.iterdir():
        if item.is_symlink():
            return False
        if item.name == "gc.properties" and item.is_file():
            continue
        if item.name == ".internal" and item.is_dir():
            for p in item.iterdir():
                if p.name == "gc.properties" and p.is_file():
                    continue
                if (p.name != "locks" or p.is_symlink() or not p.is_dir()
                        or any(not x.is_file() or not re.fullmatch(r"[0-9a-f]{32}\.lock", x.name)
                               for x in p.iterdir())):
                    return False
            continue
        if (not re.fullmatch("[0-9a-f]{32}", item.name)
                or not (item / "transformed").is_dir()
                or not (item / "metadata.bin").is_file()
                or not (item / "results.bin").is_file()
                or {p.name for p in item.iterdir()} != {"transformed", "metadata.bin", "results.bin"}):
            return False
        entries += 1
    if not entries:
        return False
    # Do not accept links, device crossings, private or user-maintained files.
    device = folder.stat().st_dev
    stack = [folder]
    while stack:
        with os.scandir(stack.pop()) as children:
            for child in children:
                name = child.name.lower()
                info = child.stat(follow_symlinks=False)
                if (info.st_dev != device or name.startswith(".env")
                        or any(text in unicodedata.normalize("NFC", child.path) for text in protected)
                        or name in {".git", ".devpurge-keep", "export_credentials.cfg"}
                        or (stat.S_ISREG(info.st_mode) and name.endswith((".sqlite", ".sqlite3", ".db")))
                        or name.endswith((".ipa", ".pck", ".xcarchive", ".dsym", ".keystore",
                                          ".jks", ".p12", ".pem", ".key", ".pfx"))):
                    return False
                if stat.S_ISDIR(info.st_mode):
                    stack.append(child.path)
                elif not stat.S_ISREG(info.st_mode):
                    return False
    return app_idle(r"gradle|java$|kotlin|android studio") and not in_use(base)


def main():
    action, *args = sys.argv[1:]
    if action == "link":
        link = reference(Path(args[0]), Path(args[1]))
        if link:
            print(str(link).replace("|", "_").replace("\n", "_").replace("\r", "_"))
        return 0
    if action == "gradle":
        return 0 if gradle_transforms(Path(args[0]), args[1:]) else 1
    if action == "idle":
        root = Path(args[0]).resolve(strict=True)
        if root == Path.home() / ".npm/_npx" and not app_idle(r"(^|/)(npm|npx)( |$)"):
            return 1
        if root == Path.home() / "Library/Caches/Google/Chrome" and not app_idle(r"Google Chrome"):
            return 1
        return 1 if in_use(root) else 0
    return 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError):
        sys.exit(1)
