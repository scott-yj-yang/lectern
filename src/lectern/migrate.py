"""`lectern migrate`: move a Mac set up under the old name (Academic TTS) to the Lectern names.

    lectern migrate --dry-run    print what would happen; change nothing
    lectern migrate              do it (`lectern install` runs it too when it finds the old names)
    lectern migrate --force      even while a render, take or calibration is running or waiting

Idempotent: every step looks at what is on disk and in launchd, does only what is left, and a
second run finds nothing to do. Steps, in this order (each prints one line):

  check     refuse while a job runs or waits to run (pause it, or --force: the service stops
            cleanly, a render resumes after the move, a take waits for you to resume it); stop if
            the new data folder already exists and is not empty
  stop      boot out the old launchd agents (local.academic-tts.*), wait until the service has
            exited (it saves job state on the way out), remove their plists, quit copies of the
            old app opened by hand
  data      ~/Library/Application Support/academic-tts -> .../lectern in one rename (API token,
            Studio data, the 8-bit Drama 3 build), and a symlink at the old path for one release
  paths     absolute paths into the old folder stored in the Studio's JSON and config/local.toml
            are rewritten (atomic writes, same permissions)
  logs      ~/Library/Logs/academic-tts -> .../lectern; academic-tts.log* -> lectern.log*
  cache     ~/Library/Caches/academic-tts -> .../lectern (OpenReader's clips stay cached)
  settings  the app's preferences, defaults domain local.academic-tts.app -> local.lectern.app
            (only when the new domain is still empty)
  command   ~/.local/bin/lectern next to ~/.local/bin/atts (which keeps working); the old copies
            of python the agents ran (.venv/bin/academic-tts, academic-tts-menu) are removed
  install   the new agents local.lectern.gateway and local.lectern.menubar and
            ~/Applications/Lectern.app (scripts/build-app.sh), as `lectern install` does
  app       ~/Applications/Academic TTS.app goes to the Trash (never deleted)
  verify    the service answers /health, and /v1/models lists lectern and academic-tts

Untouched: the HF model cache, ~/Audiobooks, the Tailscale Serve route (same port), the token
itself (it moves with the data folder), OpenReader's settings (the old model id is accepted).
This file names the old paths on purpose; scripts/rename_to_lectern.py leaves it alone.
"""

from __future__ import annotations

import json
import os
import plistlib
import re
import stat
import subprocess
import tempfile
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

from . import legacy

# The Lectern layout, relative to $HOME (config.py and the launchd templates use the same names).
DATA_DIR = "Library/Application Support/lectern"
LOG_DIR = "Library/Logs/lectern"
LOG_FILE = "lectern.log"
CACHE_DIR = "Library/Caches/lectern"
DEFAULTS_DOMAIN = "local.lectern.app"
LAUNCH_AGENTS = "Library/LaunchAgents"
NEW_LABELS = ("local.lectern.gateway", "local.lectern.menubar")

TERMINAL = ("done", "failed", "cancelled")
QUEUE_KINDS = ("render", "calibrate")
EXIT_FAILED, EXIT_CONFLICT, EXIT_REFUSED = 1, 2, 3


@dataclass
class Result:
    returncode: int
    stdout: bytes = b""


class System:
    """Everything the migration does outside plain files: launchd, cfprefs, processes, the Trash,
    installing and asking the service. Tests replace it."""

    def __init__(self) -> None:
        self.uid = os.getuid()

    def run(self, args: list[str], input: bytes | None = None) -> Result:
        r = subprocess.run(args, input=input, capture_output=True)
        return Result(r.returncode, r.stdout)

    def processes(self, executable: Path) -> list[int]:
        from .cli import _running_app_copies
        return _running_app_copies(executable)

    def quit(self, executable: Path) -> int:
        from .cli import _quit_app_copies
        return _quit_app_copies(executable)

    def trash(self, path: Path) -> None:
        """Finder's Trash (Put Back works); never a delete."""
        try:
            from Foundation import NSURL, NSFileManager
            ok, _, _ = NSFileManager.defaultManager().trashItemAtURL_resultingItemURL_error_(
                NSURL.fileURLWithPath_(str(path)), None, None)
            if ok:
                return
        except Exception:  # noqa: BLE001 - fall back to the system's trash command
            pass
        if subprocess.run(["/usr/bin/trash", str(path)], capture_output=True).returncode != 0:
            raise OSError(f"could not move {path} to the Trash")

    def install(self) -> int:
        from .cli import install_service
        return install_service(force=True)

    def verify(self) -> tuple[bool, str]:
        from .cli import api
        deadline = time.monotonic() + 120
        code = 0
        while time.monotonic() < deadline:
            code, _ = api("GET", "/health", timeout=5)
            if code in (200, 503):
                break
            time.sleep(1)
        if code not in (200, 503):
            return False, "the service does not answer on /health (see `lectern logs`)"
        code, body = api("GET", "/v1/models", timeout=10)
        ids = [m.get("id") for m in body.get("data", [])] if code == 200 and isinstance(body, dict) else []
        ok = "lectern" in ids and all(a in ids for a in legacy.MODEL_ALIASES)
        return ok, (f"/health answers; /v1/models: {', '.join(ids)}" if code == 200
                    else f"/health answers, but /v1/models -> {code} (token?)")

    def sleep(self, seconds: float) -> None:
        time.sleep(seconds)


def blocked_by_old_data(home: Path | None = None) -> str | None:
    """Why the service must not start: the old data folder is still there and the new one is not,
    so starting would make a second, empty data folder and a new API token. None when fine."""
    home = home or Path.home()
    old, new = home / legacy.DATA_DIR, home / DATA_DIR
    if old.is_dir() and not old.is_symlink() and not new.exists():
        return (f"Lectern: the data of {legacy.PRODUCT} is still in {old} and {new} does not exist; "
                "run `lectern migrate` (it moves the data, then starts the service).")
    return None


@dataclass
class Migration:
    home: Path
    project: Path
    system: System
    force: bool = False
    dry_run: bool = False
    out: Callable[[str], None] = print
    _did: list[str] = field(default_factory=list)

    @classmethod
    def for_this_mac(cls, **kw) -> "Migration":
        from .config import PROJECT_ROOT
        return cls(home=Path.home(), project=PROJECT_ROOT, system=System(), **kw)

    # ---- places ---------------------------------------------------------------------------------

    @property
    def old_data(self) -> Path:
        return self.home / legacy.DATA_DIR

    @property
    def new_data(self) -> Path:
        return self.home / DATA_DIR

    @property
    def agents(self) -> Path:
        return self.home / LAUNCH_AGENTS

    @property
    def old_app(self) -> Path:
        return self.home / legacy.APP

    @property
    def local_toml(self) -> Path:
        return self.project / "config/local.toml"

    def _short(self, path: Path) -> str:
        s = str(path)
        return "~" + s[len(str(self.home)):] if s.startswith(str(self.home) + "/") else s

    # ---- what is left to do (reads only) ------------------------------------------------------

    def _is_real_dir(self, path: Path) -> bool:
        return path.is_dir() and not path.is_symlink()

    def old_plists(self) -> list[Path]:
        return sorted(self.agents.glob(legacy.LAUNCHD_PREFIX + "*.plist")) if self.agents.is_dir() else []

    def old_labels(self) -> list[str]:
        found = [p.name[: -len(".plist")] for p in self.old_plists()]
        return list(dict.fromkeys([*legacy.LAUNCHD_LABELS, *found]))

    def _target(self, label: str) -> str:
        return f"gui/{self.system.uid}/{label}"

    def loaded_old_labels(self) -> list[str]:
        return [lb for lb in self.old_labels() if self.system.run(["launchctl", "print", self._target(lb)]).returncode == 0]

    def _prefs(self, domain: str) -> dict:
        r = self.system.run(["defaults", "export", domain, "-"])
        if r.returncode != 0 or not r.stdout.strip():
            return {}
        try:
            return dict(plistlib.loads(r.stdout))
        except Exception:  # noqa: BLE001 - unreadable preferences: nothing to copy
            return {}

    def prefs_to_copy(self) -> dict:
        old = self._prefs(legacy.DEFAULTS_DOMAIN)
        return old if old and not self._prefs(DEFAULTS_DOMAIN) else {}

    def _path_pattern(self) -> re.Pattern:
        olds = [str(self.home / legacy.DATA_DIR), "~/" + legacy.DATA_DIR]
        return re.compile("(" + "|".join(re.escape(o) for o in olds) + r")(?=[/\"'\s]|$)")

    def _new_path_for(self, match: re.Match) -> str:
        return str(self.home / DATA_DIR) if match.group(1).startswith("/") else "~/" + DATA_DIR

    def files_with_old_paths(self) -> list[Path]:
        data = self.old_data if self._is_real_dir(self.old_data) else self.new_data
        studio = data / "studio"
        pattern = self._path_pattern()
        files = []
        if studio.is_dir():
            for path in sorted([*studio.rglob("*.json"), *studio.rglob("*.jsonl")]):
                if path.is_file() and not path.is_symlink():
                    try:
                        if pattern.search(path.read_text(encoding="utf-8")):
                            files.append(path)
                    except (OSError, UnicodeDecodeError):
                        pass
        if self.local_toml.is_file() and pattern.search(self.local_toml.read_text(encoding="utf-8")):
            files.append(self.local_toml)
        return files

    def old_launchers(self) -> list[Path]:
        return [self.project / rel for rel in legacy.LAUNCHERS if (self.project / rel).exists()]

    def cli_link_needed(self) -> bool:
        bin_ = self.home / ".local/bin"
        return (bin_ / legacy.COMMAND).is_symlink() and not (bin_ / "lectern").exists() and not (bin_ / "lectern").is_symlink()

    def todo(self) -> list[str]:
        """Names of the steps that have something to do; empty when this Mac is migrated."""
        steps = []
        if self.loaded_old_labels() or self.old_plists():
            steps.append("stop")
        if self._is_real_dir(self.old_data):
            steps.append("data")
        if self.files_with_old_paths():
            steps.append("paths")
        if self._is_real_dir(self.home / legacy.LOG_DIR):
            steps.append("logs")
        if self._is_real_dir(self.home / legacy.CACHE_DIR):
            steps.append("cache")
        if self.prefs_to_copy():
            steps.append("settings")
        if self.cli_link_needed() or self.old_launchers():
            steps.append("command")
        if self.old_app.exists() or self.old_app.is_symlink():
            steps.append("app")
        if steps and "data" not in steps and self.new_data.is_dir() and not self.old_data.exists() \
                and not self.old_data.is_symlink():
            steps.append("data")          # moved by hand: still leave the link for old paths
        return steps

    # ---- running ------------------------------------------------------------------------------

    def say(self, step: str, text: str) -> None:
        self.out(f"  {step:<9} {text}")

    def run(self) -> int:
        todo = self.todo()
        if not todo:
            self.out(f"Nothing to migrate: no {legacy.PRODUCT} leftovers on this Mac; it already uses the Lectern names.")
            return 0
        self.out(f"Migrating {legacy.PRODUCT} -> Lectern" + ("  (dry run: nothing is changed)" if self.dry_run else ""))
        rc = self.check()
        if rc and not self.dry_run:
            return rc
        steps: list[tuple[str, Callable[[], None]]] = [
            ("stop", self.stop), ("data", self.move_data), ("paths", self.rewrite_paths), ("logs", self.move_logs),
            ("cache", self.move_cache), ("settings", self.copy_settings), ("command", self.link_command),
            ("install", self.install), ("app", self.trash_app), ("verify", self.verify),
        ]
        for name, step in steps:
            try:
                step()
            except MigrationError as e:
                self.say(name, f"FAILED: {e}")
                self.out("Stopped here. Fix that, then run `lectern migrate` again: it continues where it stopped.")
                return EXIT_FAILED
        if self.dry_run:
            self.out("Dry run: nothing was changed." + (" The migration would refuse to start (see above)." if rc else ""))
            return rc
        self.out("Done: this Mac uses the Lectern names. The old data path is a link to the new folder for one release.")
        return 0

    # ---- check ----------------------------------------------------------------------------------

    def active_jobs(self) -> list[dict]:
        data = self.old_data if self._is_real_dir(self.old_data) else self.new_data
        studio = data / "studio"
        try:
            held = bool(json.loads((studio / "queue.json").read_text()).get("held"))
        except (OSError, ValueError):
            held = False
        active = []
        for path in sorted((studio / "jobs").glob("*/state.json")) if (studio / "jobs").is_dir() else []:
            try:
                job = json.loads(path.read_text())
            except (OSError, ValueError):
                continue
            status, kind = job.get("status"), job.get("kind")
            if status in TERMINAL or job.get("cancel_requested"):
                continue
            if status in ("running", "waiting"):
                active.append(job)
            elif job.get("user_paused"):
                continue
            elif status == "queued" and not (held and kind in QUEUE_KINDS) and job.get("pause_reason") != "held":
                active.append(job)
            elif status == "paused" and job.get("pause_reason") == "take":
                active.append(job)
        return active

    def check(self) -> int:
        new = self.new_data
        if self._is_real_dir(self.old_data) and (new.is_symlink() or (new.exists() and (not new.is_dir() or any(new.iterdir())))):
            self.say("check", f"STOP: both {self._short(self.old_data)} and {self._short(new)} exist and the new one "
                              "is not empty. Lectern won't merge them: move one aside, then run `lectern migrate` again.")
            return EXIT_CONFLICT
        jobs = self.active_jobs()
        if not jobs:
            self.say("check", "no render, take or calibration is running or waiting to run")
            return 0
        listing = "; ".join(f"{j.get('id')} ({j.get('kind')}, {j.get('status')}"
                            + (f", {j.get('book_title')}" if j.get("book_title") else "") + ")" for j in jobs)
        if self.force:
            self.say("check", f"--force: going ahead with {listing}. The service saves job state when it stops; "
                              "a render resumes by itself after the move, a take waits for you to resume it.")
            return 0
        self.say("check", f"REFUSED: a job is running or waiting to run: {listing}. Pause it (Studio > Rendering: "
                          "Pause, or pause the queue) or let it finish, then run `lectern migrate` again; or run "
                          "`lectern migrate --force` (the service stops; a render resumes after the move).")
        return EXIT_REFUSED

    # ---- steps ----------------------------------------------------------------------------------

    def stop(self) -> None:
        loaded, plists = self.loaded_old_labels(), self.old_plists()
        if not loaded and not plists:
            self.say("stop", "no old launchd agents")
            return
        what = ", ".join(f"{lb} (loaded)" for lb in loaded) or "nothing loaded"
        if self.dry_run:
            self.say("stop", f"would boot out {what}; remove {len(plists)} plist(s) "
                             f"({', '.join(p.name for p in plists)}); quit hand-opened copies of the old app")
            return
        for label in loaded:
            self.system.run(["launchctl", "bootout", self._target(label)])
        # bootout returns before launchd has stopped the job (it allows ExitTimeOut, 45 s, for the
        # service to finish its frame and save job state). Wait, and never move data under it.
        for _ in range(150):
            if not self.loaded_old_labels():
                break
            self.system.sleep(0.5)
        still = self.loaded_old_labels()
        old_app_binary = self.old_app / legacy.APP_EXECUTABLE
        quit_n = self.system.quit(old_app_binary) if old_app_binary.exists() else 0
        pids = [p for rel in legacy.LAUNCHERS for p in self.system.processes(self.project / rel)]
        if still or pids:
            raise MigrationError(f"the old service is still running ({', '.join(still) or 'pids ' + ', '.join(map(str, pids))}); "
                                 "nothing was moved. Stop it (`launchctl bootout gui/$(id -u)/<label>`), then run again")
        for plist in plists:
            plist.unlink(missing_ok=True)
        self.say("stop", f"booted out {', '.join(loaded) or 'nothing (none loaded)'}; removed {len(plists)} plist(s)"
                         + (f"; quit {quit_n} copy of the old app" if quit_n else ""))
        self._did.append("stop")

    def move_data(self) -> None:
        old, new = self.old_data, self.new_data
        if self._is_real_dir(old):
            if self.dry_run:
                self.say("data", f"would move {self._short(old)} -> {self._short(new)} (one rename: token, Studio data, "
                                 f"models) and leave a link at the old path")
                return
            if new.is_dir() and not new.is_symlink() and not any(new.iterdir()):
                new.rmdir()
            os.rename(old, new)
            os.symlink(new.name, old)
            self.say("data", f"moved {self._short(old)} -> {self._short(new)}; {self._short(old)} is now a link to it")
            self._did.append("data")
        elif new.is_dir() and not old.exists() and not old.is_symlink():
            if self.dry_run:
                self.say("data", f"{self._short(new)} is in place; would leave a link at {self._short(old)}")
                return
            os.symlink(new.name, old)
            self.say("data", f"{self._short(new)} is in place; left a link at {self._short(old)}")
            self._did.append("data")
        else:
            self.say("data", f"{self._short(new)} is in place" if new.is_dir() else "no data folder yet")

    def rewrite_paths(self) -> None:
        files = self.files_with_old_paths()
        studio = [f for f in files if f != self.local_toml]
        where = " and ".join(filter(None, [f"{len(studio)} Studio file{'s' if len(studio) != 1 else ''}" if studio else "",
                                           "config/local.toml" if self.local_toml in files else ""]))
        if not files:
            self.say("paths", "no stored paths name the old folder")
            return
        if self.dry_run:
            self.say("paths", f"would rewrite stored paths into the old folder in {where}")
            return
        pattern, skipped = self._path_pattern(), []
        for path in files:
            text = path.read_text(encoding="utf-8")
            new = pattern.sub(self._new_path_for, text)
            if not _still_parses(path, new):
                skipped.append(path)
                continue
            atomic_write(path, new)
        self.say("paths", f"rewrote stored paths in {where}"
                          + (f"; left {len(skipped)} unparsable file(s) alone (the link covers them)" if skipped else ""))
        self._did.append("paths")

    def _move_dir(self, step: str, old: Path, new: Path, rename_logs: bool = False) -> None:
        if not self._is_real_dir(old):
            self.say(step, f"{self._short(new)} is in place" if new.exists() else "nothing to move")
            return
        if self.dry_run:
            self.say(step, f"would move {self._short(old)} -> {self._short(new)}"
                           + (f" ({legacy.LOG_FILE}* -> {LOG_FILE}*)" if rename_logs else ""))
            return
        left = []
        if not new.exists():
            os.rename(old, new)
        else:
            for entry in sorted(old.iterdir()):
                if (new / entry.name).exists():
                    left.append(entry.name)
                else:
                    os.rename(entry, new / entry.name)
            if not left:
                old.rmdir()
        if rename_logs:
            for log in sorted(new.glob(legacy.LOG_FILE + "*")):
                target = new / (LOG_FILE + log.name[len(legacy.LOG_FILE):])
                if not target.exists():
                    os.rename(log, target)
        self.say(step, f"moved {self._short(old)} -> {self._short(new)}"
                       + (f"; kept {len(left)} item(s) that exist in both in {self._short(old)}" if left else ""))
        self._did.append(step)

    def move_logs(self) -> None:
        self._move_dir("logs", self.home / legacy.LOG_DIR, self.home / LOG_DIR, rename_logs=True)

    def move_cache(self) -> None:
        self._move_dir("cache", self.home / legacy.CACHE_DIR, self.home / CACHE_DIR)

    def copy_settings(self) -> None:
        prefs = self.prefs_to_copy()
        if not prefs:
            self.say("settings", f"nothing to copy to {DEFAULTS_DOMAIN}")
            return
        if self.dry_run:
            self.say("settings", f"would copy {len(prefs)} preference(s) from {legacy.DEFAULTS_DOMAIN} to {DEFAULTS_DOMAIN}")
            return
        r = self.system.run(["defaults", "import", DEFAULTS_DOMAIN, "-"], input=plistlib.dumps(prefs))
        if r.returncode != 0:
            raise MigrationError(f"`defaults import {DEFAULTS_DOMAIN}` failed")
        self.say("settings", f"copied {len(prefs)} preference(s) from {legacy.DEFAULTS_DOMAIN} to {DEFAULTS_DOMAIN}")
        self._did.append("settings")

    def link_command(self) -> None:
        link, launchers = self.cli_link_needed(), self.old_launchers()
        if not link and not launchers:
            self.say("command", "nothing to do (`lectern` and `atts` both run the Lectern CLI)")
            return
        parts = ([f"link ~/.local/bin/lectern (~/.local/bin/{legacy.COMMAND} stays)"] if link else []) + \
                ([f"remove {', '.join(self._short(p) for p in launchers)}"] if launchers else [])
        if self.dry_run:
            self.say("command", "would " + "; ".join(parts))
            return
        if link:
            (self.home / ".local/bin/lectern").symlink_to(self.project / ".venv/bin/lectern")
        for launcher in launchers:
            launcher.unlink()
        self.say("command", "; ".join(p.replace("link", "linked", 1).replace("remove", "removed", 1) for p in parts))
        self._did.append("command")

    def install(self) -> None:
        if self.dry_run:
            self.say("install", f"would install {' and '.join(NEW_LABELS)} and ~/Applications/Lectern.app "
                                f"from {self.project}")
            return
        rc = self.system.install()
        if rc != 0:
            raise MigrationError(f"installing the Lectern agents and app failed (exit {rc}); the old app was left in place")
        self.say("install", f"installed {' and '.join(NEW_LABELS)} and ~/Applications/Lectern.app")
        self._did.append("install")

    def trash_app(self) -> None:
        app = self.old_app
        if not app.exists() and not app.is_symlink():
            self.say("app", f"no {self._short(app)}")
            return
        if self.dry_run:
            self.say("app", f"would move {self._short(app)} to the Trash")
            return
        binary = app / legacy.APP_EXECUTABLE
        if binary.exists():
            self.system.quit(binary)      # a copy opened by hand
        try:
            self.system.trash(app)
        except OSError as e:
            raise MigrationError(f"{e}; move it to the Trash yourself") from e
        self.say("app", f"moved {self._short(app)} to the Trash")
        self._did.append("app")

    def verify(self) -> None:
        if self.dry_run:
            self.say("verify", "would check that the service answers (/health, and /v1/models lists lectern and "
                               f"{', '.join(legacy.MODEL_ALIASES)})")
            return
        ok, detail = self.system.verify()
        if not ok:
            raise MigrationError(detail)
        self.say("verify", detail)


class MigrationError(Exception):
    pass


def _still_parses(path: Path, text: str) -> bool:
    try:
        if path.suffix == ".json":
            json.loads(text)
        elif path.suffix == ".jsonl":
            for line in text.splitlines():
                if line.strip():
                    json.loads(line)
        return True
    except ValueError:
        return False


def atomic_write(path: Path, text: str) -> None:
    """Write next to the file and rename over it, with the file's own permission bits."""
    mode = stat.S_IMODE(path.stat().st_mode)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise
