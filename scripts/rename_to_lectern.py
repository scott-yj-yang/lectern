#!/usr/bin/env python3
"""Rename Academic TTS to Lectern in a git working tree: move files, rewrite names.

    python3 scripts/rename_to_lectern.py            # rename, and stage what it changed
    python3 scripts/rename_to_lectern.py --dry-run  # list what it would change; change nothing
    python3 scripts/rename_to_lectern.py --check    # exit 1 if anything is left to rename

Idempotent: the rules only match the old names, so a renamed tree is left as it is (`--check`
exits 0). Rules, not a file list: files the script has never seen (new modules, new Swift files
on other branches) are moved and rewritten the same way. Standard library only.

Names (in this order):
  AcademicTTS (Swift package, targets, executable, AcademicTTSKit…)  -> Lectern
  ATTSProjectRoot (Info.plist key), ACADEMIC_TTS*, ATTS_* (env vars)  -> LecternProjectRoot, LECTERN*, LECTERN_*
  academic_tts (Python package, logger names)                        -> lectern
  Academic TTS (the product name)                                    -> Lectern
  .venv/bin/academic-tts (the service's process name)                -> .venv/bin/lectern-service
  academic-tts in prose ("the academic-tts service")                 -> Lectern
  academic-tts elsewhere (paths, labels, ids, bundle id, model id)   -> lectern
  atts as a word (the command), attsX (camelCase)                    -> lectern, lecternX
Paths: every component with AcademicTTS / academic_tts / academic-tts is renamed the same way
(git mv for tracked files, a plain rename for untracked ones).

Kept on purpose (never rewritten):
  results/, any _archive/      measured history and superseded outputs: data, dated
  docs/superpowers/            dated design specs and plans, written with the names of their day
                               (the rename design itself among them)
  CHANGELOG*                   history
  this script                  it names the old names
  src/lectern/legacy.py        the old names the code still needs: the `academic-tts` model-id
                               alias, old data/log/cache paths, launchd labels, defaults domain
  src/lectern/migrate.py, tests/test_migrate.py, tests/test_legacy.py
                               the migration from the old layout and its tests
  docs/UPGRADING.md            the upgrade guide names the old install
  x-atts-* / X-ATTS-* headers  wire contract with clients (not matched by the rules)
  atts-enricher                the LM Studio instance the Studio owns (invariant 2: renaming it
                               would orphan a loaded instance next to Drama 3)
  lines with `lectern-rename: keep`, and lines between `lectern-rename: off` and
  `lectern-rename: on`         deliberate mentions of an old name (the `atts` alias, for example)

Rebasing a branch built on the old names (e.g. feature/reader-service) onto the rename:
    git switch feature/reader-service
    python3 <rename-branch checkout>/scripts/rename_to_lectern.py   # or: git show feature/rename-lectern:scripts/rename_to_lectern.py > /tmp/r.py
    git commit -m "Rename to Lectern (scripts/rename_to_lectern.py)"
    git merge feature/rename-lectern      # both sides made the same renames: conflicts only where
                                          # the branch's own changes meet the hand fixes
    python3 scripts/rename_to_lectern.py --check   # must report nothing to do
(A plain `git rebase` replays the old-name commits one by one and conflicts on every renamed line
they touch; merging after the scripted commit avoids that. Squash later if you want linear history.)
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

# ---- what is never touched --------------------------------------------------------------------

EXCLUDED_PREFIXES = (
    "results/",
    "docs/superpowers/",
    ".git/",
)
EXCLUDED_FILES = {
    "scripts/rename_to_lectern.py",
    "src/lectern/legacy.py",
    "src/lectern/migrate.py",
    "tests/test_migrate.py",
    "tests/test_legacy.py",
    "docs/UPGRADING.md",
}
KEEP_LINE = "lectern-rename: keep"
BLOCK_OFF = "lectern-rename: off"
BLOCK_ON = "lectern-rename: on"


def excluded(rel: str) -> bool:
    parts = rel.split("/")
    return (rel.startswith(EXCLUDED_PREFIXES) or rel in EXCLUDED_FILES or "_archive" in parts[:-1]
            or parts[-1].startswith("CHANGELOG"))


# ---- the rules --------------------------------------------------------------------------------

# "academic-tts" used as a word in a sentence ("the academic-tts service", "updating academic-tts.")
# becomes the product name; glued to a path, label or quote it is an identifier.
_PROSE = r"(?<![\w./\-`'~@\\])academic-tts(?=\s|[,;:!?)\]]|\.(?:\s|$)|$)"

RULES: list[tuple[re.Pattern, str]] = [
    (re.compile(r"AcademicTTS"), "Lectern"),
    (re.compile(r"ATTSProjectRoot"), "LecternProjectRoot"),
    (re.compile(r"ACADEMIC_TTS"), "LECTERN"),
    (re.compile(r"\bATTS_(?=[A-Z])"), "LECTERN_"),
    (re.compile(r"academic_tts"), "lectern"),
    (re.compile(r"Academic TTS"), "Lectern"),
    # The service runs as a copy of the venv's python named after the project; `lectern` itself is
    # the CLI's entry point in the same folder, so the service copy is lectern-service.
    (re.compile(r"(?<=bin/)academic-tts(?![\w-])"), "lectern-service"),
    (re.compile(_PROSE), "Lectern"),
    (re.compile(r"academic-tts"), "lectern"),
    # The command: `atts …`, .venv/bin/atts, ~/.local/bin/atts; not x-atts-* headers, atts-enricher,
    # $atts or other words that contain it.
    (re.compile(r"(?<![\w.\-/$@])atts(?![\w\-])|(?<=bin/)atts(?![\w\-])"), "lectern"),
    (re.compile(r"(?<![\w\-/$@])atts(?=[A-Z])"), "lectern"),   # attsExecutable -> lecternExecutable
]

PATH_RULES = [("AcademicTTS", "Lectern"), ("academic_tts", "lectern"), ("academic-tts", "lectern")]

# Characters of ASCII-art boxes: a renamed line that ends at a box's right border keeps its width.
_BOX = re.compile(r"[─-╿]")


def rewrite_line(line: str) -> tuple[str, int]:
    new, count = line, 0
    for pattern, repl in RULES:
        new, n = pattern.subn(repl, new)
        count += n
    body = line.rstrip()
    if count and body and _BOX.match(body[-1]) and len(new) != len(line):
        new = _keep_box_width(line, new)
    return new, count


def _keep_box_width(old: str, new: str) -> str:
    """Pad (or trim spaces) before the line's last box character so the box stays aligned."""
    ends = [m.start() for m in _BOX.finditer(new)]
    if not ends:
        return new
    i, delta = ends[-1], len(old.rstrip("\n")) - len(new.rstrip("\n"))
    if delta > 0:
        return new[:i] + " " * delta + new[i:]
    j = i
    while j > 0 and i - j < -delta and new[j - 1] == " ":
        j -= 1
    return new[:j] + new[i:]


def rewrite_text(text: str) -> tuple[str, int]:
    """Apply the rules line by line, honouring the keep/off/on markers."""
    out, total, off = [], 0, False
    for line in text.splitlines(keepends=True):
        if BLOCK_OFF in line:
            off = True
        elif BLOCK_ON in line:
            off = False
        if off or KEEP_LINE in line or BLOCK_ON in line:
            out.append(line)
            continue
        new, n = rewrite_line(line)
        out.append(new)
        total += n
    return "".join(out), total


def rename_path(rel: str) -> str:
    parts = rel.split("/")
    for i, part in enumerate(parts):
        for old, new in PATH_RULES:
            part = part.replace(old, new)
        parts[i] = part
    return "/".join(parts)


# Left for a person to look at: old names the rules don't rewrite (reported, never changed).
_LEFTOVER = re.compile(r"(?i)academic[\s_-]?tts|(?<![\w.\-/$@])atts(?![\w-])")
_LEFTOVER_OK = re.compile(r"(?i)x-atts-|atts-enricher|academic[- ]tts (?:benchmark|gateway)")


# ---- the working tree -------------------------------------------------------------------------

def git(root: Path, *args: str, check: bool = True) -> str:
    return subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True, check=check).stdout


def list_files(root: Path) -> tuple[list[str], list[str]]:
    tracked = [p for p in git(root, "ls-files", "-z", "--cached").split("\0") if p]
    untracked = [p for p in git(root, "ls-files", "-z", "--others", "--exclude-standard").split("\0") if p]
    exists = lambda p: (root / p).is_file() or (root / p).is_symlink()
    return sorted({p for p in tracked if exists(p)}), sorted(p for p in untracked if exists(p))


def read_text(path: Path) -> str | None:
    if path.is_symlink():
        return None
    data = path.read_bytes()
    if b"\0" in data[:8192]:
        return None
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        return None


def plan(root: Path) -> tuple[list[tuple[str, str, bool]], list[tuple[str, int, bool]], list[str], list[str]]:
    """(moves [(old, new, tracked)], rewrites [(new path, replacements, tracked)], conflicts, leftovers)."""
    tracked, untracked = list_files(root)
    every = set(tracked) | set(untracked)
    moves, rewrites, conflicts, leftovers = [], [], [], []
    for rel, is_tracked in [(p, True) for p in tracked] + [(p, False) for p in untracked]:
        if excluded(rel):
            continue
        dst = rename_path(rel)
        if dst != rel:
            if dst in every or (root / dst).exists():
                conflicts.append(f"{rel} -> {dst}: the target exists")
                continue
            moves.append((rel, dst, is_tracked))
        text = read_text(root / rel)
        if text is None:
            continue
        new, n = rewrite_text(text)
        if n:
            rewrites.append((dst, n, is_tracked))
        off = False
        for no, line in enumerate(new.splitlines(), 1):
            if BLOCK_OFF in line:
                off = True
            elif BLOCK_ON in line:
                off = False
            if off or KEEP_LINE in line:
                continue
            if _LEFTOVER.search(_LEFTOVER_OK.sub("", line)):
                leftovers.append(f"{dst}:{no}: {line.strip()[:110]}")
    return moves, rewrites, conflicts, leftovers


def apply(root: Path, moves, rewrites) -> None:
    for src, dst, is_tracked in moves:
        (root / dst).parent.mkdir(parents=True, exist_ok=True)
        if is_tracked:
            git(root, "mv", "--", src, dst)
        else:
            os.rename(root / src, root / dst)
        parent = (root / src).parent
        while parent != root and parent.is_dir() and not any(parent.iterdir()):
            parent.rmdir()
            parent = parent.parent
    staged = []
    for rel, _, is_tracked in rewrites:
        path = root / rel
        text = read_text(path)
        new, _ = rewrite_text(text)
        mode = path.stat().st_mode
        tmp = path.with_name(path.name + ".rename-tmp")
        tmp.write_text(new, encoding="utf-8")
        os.chmod(tmp, mode & 0o7777)
        os.replace(tmp, path)
        if is_tracked:
            staged.append(rel)
    for i in range(0, len(staged), 200):
        git(root, "add", "--", *staged[i:i + 200])


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--root", type=Path, help="working tree (default: the git top level of the current directory)")
    mode = p.add_mutually_exclusive_group()
    mode.add_argument("--dry-run", action="store_true", help="print what would change; change nothing")
    mode.add_argument("--check", action="store_true", help="like --dry-run, but exit 1 if anything would change")
    p.add_argument("-q", "--quiet", action="store_true", help="only the summary")
    a = p.parse_args(argv)
    root = (a.root or Path(git(Path.cwd(), "rev-parse", "--show-toplevel").strip())).resolve()

    moves, rewrites, conflicts, leftovers = plan(root)
    if not a.quiet:
        for src, dst, is_tracked in moves:
            print(f"move     {src} -> {dst}{'' if is_tracked else '  (untracked)'}")
        for rel, n, is_tracked in rewrites:
            print(f"rewrite  {rel}  ({n} name{'s' if n != 1 else ''}){'' if is_tracked else '  (untracked)'}")
        for line in leftovers:
            print(f"review   {line}")
    for c in conflicts:
        print(f"CONFLICT {c}", file=sys.stderr)
    replaced = sum(n for _, n, _ in rewrites)
    summary = f"{len(moves)} files to move, {len(rewrites)} files to rewrite ({replaced} names)"
    if not moves and not rewrites:
        print("nothing to rename: the tree already uses the Lectern names"
              + (f" ({len(leftovers)} lines left for review)" if leftovers else ""))
        return 1 if conflicts else 0
    if a.dry_run or a.check:
        print(f"{summary} (dry run: nothing changed)")
        return 1 if (a.check or conflicts) else 0
    apply(root, moves, rewrites)
    print(f"moved {len(moves)} files, rewrote {len(rewrites)} files ({replaced} names)"
          + ("" if not conflicts else f"; {len(conflicts)} conflicts left alone"))
    return 1 if conflicts else 0


if __name__ == "__main__":
    sys.exit(main())
