"""`lectern migrate` against a fake home: an installation made under the old name (Academic TTS)
becomes the Lectern layout. launchctl, defaults, the Trash, the installer and the health check
are fakes (FakeSystem); everything else is real files under tmp_path. This file names the old
paths on purpose (scripts/rename_to_lectern.py leaves it alone)."""

from __future__ import annotations

import json
import os
import plistlib
import stat
from pathlib import Path

import pytest

from lectern import cli, migrate, server

UID = 501
OLD_LABELS = ("local.academic-tts.gateway", "local.academic-tts.menubar")
READ_ONLY = (("launchctl", "print"), ("defaults", "export"))


class FakeSystem(migrate.System):
    """launchd, cfprefs, ps, the Trash, the installer and the service, in memory."""

    def __init__(self, home: Path, *, loaded=OLD_LABELS, old_prefs=None, new_prefs=None,
                 stuck: bool = False, install_rc: int = 0):
        self.home, self.uid = home, UID
        self.loaded = set(loaded)
        self.prefs = {"local.academic-tts.app": dict(old_prefs if old_prefs is not None else
                                                     {"NSWindow Frame studio": "0 0 1240 740"}),
                      "local.lectern.app": dict(new_prefs or {})}
        self.stuck, self.install_rc = stuck, install_rc
        self.calls: list[tuple] = []
        self.trashed: list[Path] = []
        self.installs = 0

    def run(self, args, input=None):
        self.calls.append(tuple(args))
        tool, verb = args[0], args[1]
        out, rc = b"", 0
        if tool == "launchctl" and verb == "print":
            rc = 0 if args[2].rsplit("/", 1)[1] in self.loaded else 113
        elif tool == "launchctl" and verb == "bootout":
            if not self.stuck:
                self.loaded.discard(args[2].rsplit("/", 1)[1])
        elif tool == "defaults" and verb == "export":
            out = plistlib.dumps(self.prefs.get(args[2], {}))
        elif tool == "defaults" and verb == "import":
            self.prefs[args[2]] = plistlib.loads(input)
        else:
            raise AssertionError(f"unexpected command {args}")
        return migrate.Result(rc, out)

    def processes(self, executable):
        self.calls.append(("ps", str(executable)))
        if self.stuck and executable.name == "academic-tts":
            return [4242]
        return []

    def quit(self, executable):
        self.calls.append(("quit", str(executable)))
        return 0

    def trash(self, path):
        self.calls.append(("trash", str(path)))
        bin_ = self.home / ".Trash"
        bin_.mkdir(exist_ok=True)
        os.rename(path, bin_ / path.name)
        self.trashed.append(path)

    def install(self):
        self.calls.append(("install",))
        self.installs += 1
        agents = self.home / "Library/LaunchAgents"
        for label in ("local.lectern.gateway", "local.lectern.menubar"):
            (agents / f"{label}.plist").write_text("<plist/>")
            self.loaded.add(label)
        return self.install_rc

    def verify(self):
        self.calls.append(("verify",))
        return True, "/health ok; /v1/models: lectern, academic-tts"

    def sleep(self, seconds):
        pass

    def mutations(self):
        return [c for c in self.calls if tuple(c[:2]) not in READ_ONLY and c[0] != "ps"]


# ---- the old layout ---------------------------------------------------------------------------

def make_old_install(home: Path, project: Path, *, job_status="done", job_extra=None, held=False) -> None:
    data = home / "Library/Application Support/academic-tts"
    studio = data / "studio"
    for d in (data, studio, studio / "books/b_1", studio / "jobs/j_1", studio / "takes/t_1", data / "models/drama-8bit"):
        d.mkdir(parents=True, exist_ok=True)
        d.chmod(0o700)
    token = data / "api.token"
    token.write_text("secret-token-value\n")
    token.chmod(0o600)
    tok = data / "models/drama-8bit/tokenizer.json"
    tok.write_text("{}")
    tok.chmod(0o400)
    old_abs = f"{home}/Library/Application Support/academic-tts"
    book = studio / "books/b_1/book.json"
    book.write_text(json.dumps({"id": "b_1", "source": f"{old_abs}/studio/books/b_1/source.epub",
                                "cover": "~/Library/Application Support/academic-tts/studio/books/b_1/cover.jpg",
                                "meta": {"output": {"folder": f"{home}/Audiobooks/A – B"}}}, indent=2))
    book.chmod(0o600)
    state = {"id": "j_1", "kind": "render", "status": job_status, "pause_reason": None, "user_paused": False,
             "cancel_requested": False, "output": {"folder": f"{old_abs}/studio/jobs/j_1/out"}, **(job_extra or {})}
    (studio / "jobs/j_1/state.json").write_text(json.dumps(state))
    (studio / "jobs/j_1/state.json").chmod(0o600)
    (studio / "jobs/j_1/events.jsonl").write_text(json.dumps({"text": f"wrote {old_abs}/studio/x.m4a"}) + "\n")
    (studio / "takes/t_1/take.json").write_text(json.dumps({"audio_url": "/studio/takes/t_1/audio"}))
    (studio / "settings.json").write_text(json.dumps({"enrich_holdoff_s": 300}))
    if held:
        (studio / "queue.json").write_text(json.dumps({"held": True}))

    logs = home / "Library/Logs/academic-tts"
    logs.mkdir(parents=True)
    logs.chmod(0o700)
    for name in ("academic-tts.log", "academic-tts.log.1", "launchd.err.log", "menubar.err.log"):
        (logs / name).write_text(name)
    cache = home / "Library/Caches/academic-tts/audio/ab"
    cache.mkdir(parents=True)
    (cache / "clip.mp3").write_bytes(b"ID3")

    agents = home / "Library/LaunchAgents"
    agents.mkdir(parents=True)
    for label in OLD_LABELS:
        (agents / f"{label}.plist").write_text("<plist/>")
    (agents / "com.example.other.plist").write_text("<plist/>")
    app = home / "Applications/Academic TTS.app/Contents/MacOS"
    app.mkdir(parents=True)
    (app / "AcademicTTS").write_text("binary")

    (project / ".venv/bin").mkdir(parents=True)
    for name in ("academic-tts", "academic-tts-menu", "atts", "lectern"):
        (project / ".venv/bin" / name).write_text("#!")
    (project / "config").mkdir()
    local = project / "config/local.toml"
    local.write_text('[auth]\nallowed_tailscale_logins = ["owner@example.com"]\n'
                     'token_file = "~/Library/Application Support/academic-tts/api.token"\n')
    local.chmod(0o600)
    (home / ".local/bin").mkdir(parents=True)
    (home / ".local/bin/atts").symlink_to(project / ".venv/bin/atts")


@pytest.fixture
def mac(tmp_path):
    home, project = tmp_path / "home", tmp_path / "project"
    home.mkdir()
    project.mkdir()
    make_old_install(home, project)
    return home, project


def run(home, project, system, **kw):
    lines: list[str] = []
    m = migrate.Migration(home=home, project=project, system=system, out=lines.append, **kw)
    rc = m.run()
    return rc, "\n".join(lines)


def snapshot(*roots: Path) -> dict:
    """Every path under the roots with its kind, mode and content (or link target)."""
    out = {}
    for root in roots:
        for dirpath, dirnames, filenames in os.walk(root):
            for name in dirnames + filenames:
                p = Path(dirpath) / name
                st = p.lstat()
                if p.is_symlink():
                    out[str(p)] = ("link", os.readlink(p))
                elif p.is_dir():
                    out[str(p)] = ("dir", stat.S_IMODE(st.st_mode))
                else:
                    out[str(p)] = ("file", stat.S_IMODE(st.st_mode), p.read_bytes())
    return out


def mode(p: Path) -> int:
    return stat.S_IMODE(p.stat().st_mode)


# ---- the migration ----------------------------------------------------------------------------

def test_old_layout_becomes_the_lectern_layout(mac):
    home, project = mac
    system = FakeSystem(home)
    rc, out = run(home, project, system)
    assert rc == 0, out
    support = home / "Library/Application Support"
    new = support / "lectern"
    # data: one move, a link left at the old path
    assert (new / "api.token").read_text() == "secret-token-value\n"
    assert (support / "academic-tts").is_symlink() and os.readlink(support / "academic-tts") == "lectern"
    assert (support / "academic-tts/api.token").read_text() == "secret-token-value\n"   # through the link
    assert (new / "models/drama-8bit/tokenizer.json").exists()
    # stored absolute paths into the old folder now name the new one (both spellings)
    book = json.loads((new / "studio/books/b_1/book.json").read_text())
    assert book["source"] == f"{home}/Library/Application Support/lectern/studio/books/b_1/source.epub"
    assert book["cover"] == "~/Library/Application Support/lectern/studio/books/b_1/cover.jpg"
    assert book["meta"]["output"]["folder"] == f"{home}/Audiobooks/A – B"        # ~/Audiobooks untouched
    state = json.loads((new / "studio/jobs/j_1/state.json").read_text())
    assert state["output"]["folder"].startswith(f"{home}/Library/Application Support/lectern/")
    assert "academic-tts" not in (new / "studio/jobs/j_1/events.jsonl").read_text()
    local = (project / "config/local.toml").read_text()
    assert "Application Support/lectern/api.token" in local and "owner@example.com" in local
    # logs, with the service log renamed; cache
    logs = home / "Library/Logs/lectern"
    assert sorted(p.name for p in logs.iterdir()) == ["launchd.err.log", "lectern.log", "lectern.log.1", "menubar.err.log"]
    assert not (home / "Library/Logs/academic-tts").exists()
    assert (home / "Library/Caches/lectern/audio/ab/clip.mp3").read_bytes() == b"ID3"
    assert not (home / "Library/Caches/academic-tts").exists()
    # launchd: old agents booted out and their plists gone; others untouched; new ones installed
    for label in OLD_LABELS:
        assert ("launchctl", "bootout", f"gui/{UID}/{label}") in system.calls
        assert not (home / f"Library/LaunchAgents/{label}.plist").exists()
    assert (home / "Library/LaunchAgents/com.example.other.plist").exists()
    assert system.installs == 1 and ("verify",) in system.calls
    # preferences copied to the new domain
    assert system.prefs["local.lectern.app"] == {"NSWindow Frame studio": "0 0 1240 740"}
    # the old app is in the Trash, not deleted
    assert system.trashed == [home / "Applications/Academic TTS.app"]
    assert (home / ".Trash/Academic TTS.app/Contents/MacOS/AcademicTTS").read_text() == "binary"
    # command: lectern linked next to atts; the old process launchers are gone, atts stays
    assert os.readlink(home / ".local/bin/lectern") == str(project / ".venv/bin/lectern")
    assert (home / ".local/bin/atts").is_symlink()
    assert not (project / ".venv/bin/academic-tts").exists() and not (project / ".venv/bin/academic-tts-menu").exists()
    assert (project / ".venv/bin/atts").exists()
    # the order that keeps data safe: agents stopped before the data moves; install before trashing
    order = [c[0] if c[0] != "launchctl" else c[1] for c in system.calls if c[0] in ("launchctl", "install", "trash", "verify")
             and c[1:2] != ("print",)]
    assert order == ["bootout", "bootout", "install", "trash", "verify"]
    for step in ("check", "stop", "data", "paths", "logs", "cache", "settings", "command", "install", "app", "verify"):
        assert f"  {step}" in out


def test_permission_bits_are_kept(mac):
    home, project = mac
    rc, out = run(home, project, FakeSystem(home))
    assert rc == 0, out
    new = home / "Library/Application Support/lectern"
    assert mode(new) == 0o700 and mode(new / "studio") == 0o700 and mode(new / "studio/books/b_1") == 0o700
    assert mode(new / "api.token") == 0o600
    assert mode(new / "models/drama-8bit/tokenizer.json") == 0o400
    assert mode(new / "studio/books/b_1/book.json") == 0o600          # rewritten, same bits
    assert mode(new / "studio/jobs/j_1/state.json") == 0o600
    assert mode(project / "config/local.toml") == 0o600
    assert mode(home / "Library/Logs/lectern") == 0o700
    leftovers = [p for p in new.rglob("*") if ".tmp" in p.name or p.name.startswith(".")]
    assert leftovers == []                                              # atomic writes leave nothing behind


def test_second_run_is_a_no_op(mac):
    home, project = mac
    system = FakeSystem(home)
    assert run(home, project, system)[0] == 0
    before = snapshot(home, project)
    system.calls.clear()
    rc, out = run(home, project, system)
    assert rc == 0 and "nothing to migrate" in out.lower()
    assert snapshot(home, project) == before
    assert system.mutations() == [] and system.installs == 1


def test_dry_run_changes_nothing(mac):
    home, project = mac
    system = FakeSystem(home)
    before = snapshot(home, project)
    rc, out = run(home, project, system, dry_run=True)
    assert rc == 0, out
    assert snapshot(home, project) == before
    assert system.mutations() == [] and system.prefs["local.lectern.app"] == {}
    assert "dry run" in out.lower()
    for step in ("stop", "data", "paths", "logs", "cache", "settings", "command", "install", "app", "verify"):
        assert f"  {step}" in out and "would" in out
    assert "3 Studio files and config/local.toml" in out            # book.json, state.json, events.jsonl


@pytest.mark.parametrize("status, extra", [
    ("running", {}),
    ("waiting", {"pause_reason": "zotero"}),
    ("queued", {}),                                                  # waiting its turn: it would start
    ("paused", {"pause_reason": "take"}),                            # resumes as soon as the take is done
])
def test_refuses_while_a_job_runs_or_waits_to_run(tmp_path, status, extra):
    home, project = tmp_path / "home", tmp_path / "project"
    home.mkdir(), project.mkdir()
    make_old_install(home, project, job_status=status, job_extra=extra)
    system = FakeSystem(home)
    before = snapshot(home, project)
    rc, out = run(home, project, system)
    assert rc == 3, out
    assert "j_1" in out and "pause" in out.lower() and "--force" in out
    assert snapshot(home, project) == before and system.mutations() == []


@pytest.mark.parametrize("status, extra, held", [
    ("paused", {"pause_reason": "user", "user_paused": True}, False),   # you paused it
    ("queued", {"pause_reason": "held"}, True),                         # you paused the queue
    ("paused", {"pause_reason": "memory"}, False),
    ("failed", {}, False),
    ("cancelled", {}, False),
])
def test_paused_or_finished_jobs_do_not_block(tmp_path, status, extra, held):
    home, project = tmp_path / "home", tmp_path / "project"
    home.mkdir(), project.mkdir()
    make_old_install(home, project, job_status=status, job_extra=extra, held=held)
    rc, out = run(home, project, FakeSystem(home))
    assert rc == 0, out


def test_force_migrates_with_a_running_render(tmp_path):
    home, project = tmp_path / "home", tmp_path / "project"
    home.mkdir(), project.mkdir()
    make_old_install(home, project, job_status="running")
    rc, out = run(home, project, FakeSystem(home), force=True)
    assert rc == 0, out
    assert "resume" in out.lower()
    # the job's state travels with the data, untouched apart from rewritten paths
    state = json.loads((home / "Library/Application Support/lectern/studio/jobs/j_1/state.json").read_text())
    assert state["status"] == "running" and state["id"] == "j_1"


def test_stops_when_the_new_data_folder_exists_and_is_not_empty(mac):
    home, project = mac
    new = home / "Library/Application Support/lectern"
    new.mkdir()
    (new / "api.token").write_text("another")
    system = FakeSystem(home)
    before = snapshot(home, project)
    rc, out = run(home, project, system)
    assert rc == 2 and str(new) in out.replace("~", str(home))
    assert snapshot(home, project) == before and system.mutations() == []


def test_an_empty_new_data_folder_is_replaced(mac):
    home, project = mac
    (home / "Library/Application Support/lectern").mkdir()
    rc, out = run(home, project, FakeSystem(home))
    assert rc == 0, out
    assert (home / "Library/Application Support/lectern/api.token").exists()


def test_never_moves_data_while_the_old_service_still_runs(mac):
    home, project = mac
    system = FakeSystem(home, stuck=True)       # bootout doesn't take; the old process stays up
    rc, out = run(home, project, system)
    assert rc == 1 and "still running" in out
    assert (home / "Library/Application Support/academic-tts").is_dir()
    assert not (home / "Library/Application Support/academic-tts").is_symlink()
    assert not (home / "Library/Application Support/lectern").exists()


def test_preferences_already_in_the_new_domain_are_kept(mac):
    home, project = mac
    system = FakeSystem(home, new_prefs={"serviceURL": "http://127.0.0.1:8000"})
    assert run(home, project, system)[0] == 0
    assert system.prefs["local.lectern.app"] == {"serviceURL": "http://127.0.0.1:8000"}
    assert not any(c[:2] == ("defaults", "import") for c in system.calls)


def test_a_failed_install_stops_before_the_old_app_is_trashed(mac):
    home, project = mac
    system = FakeSystem(home, install_rc=1)
    rc, out = run(home, project, system)
    assert rc == 1 and "lectern migrate" in out
    assert (home / "Applications/Academic TTS.app").exists() and system.trashed == []
    # running again picks up where it stopped
    system.install_rc = 0
    rc, out = run(home, project, system)
    assert rc == 0, out
    assert system.trashed == [home / "Applications/Academic TTS.app"]


def test_partly_migrated_mac_finishes_the_rest(mac):
    """E.g. the data was moved by hand: the other steps still run, and only once."""
    home, project = mac
    support = home / "Library/Application Support"
    os.rename(support / "academic-tts", support / "lectern")
    rc, out = run(home, project, FakeSystem(home))
    assert rc == 0, out
    assert (support / "academic-tts").is_symlink()
    assert (home / "Library/Logs/lectern/lectern.log").exists()


def test_nothing_to_do_on_a_fresh_lectern_install(tmp_path):
    home, project = tmp_path / "home", tmp_path / "project"
    (home / "Library/Application Support/lectern").mkdir(parents=True)
    project.mkdir()
    system = FakeSystem(home, loaded=(), old_prefs={})
    rc, out = run(home, project, system)
    assert rc == 0 and "nothing to migrate" in out.lower()
    assert system.mutations() == [] and system.installs == 0


# ---- around the migration ---------------------------------------------------------------------

def test_service_refuses_to_start_beside_unmigrated_data(mac, tmp_path):
    """The new service must not create a second, empty data folder (and a new API token) while
    the old one waits to be moved: it tells you to run `lectern migrate` instead."""
    home, project = mac
    msg = migrate.blocked_by_old_data(home)
    assert msg and "lectern migrate" in msg
    assert run(home, project, FakeSystem(home))[0] == 0
    assert migrate.blocked_by_old_data(home) is None
    fresh = tmp_path / "fresh"
    fresh.mkdir()
    assert migrate.blocked_by_old_data(fresh) is None


def test_server_main_exits_before_starting_when_blocked(monkeypatch, mac, tmp_path):
    import uvicorn

    from lectern import config

    home, _ = mac
    monkeypatch.setattr(Path, "home", classmethod(lambda cls: home))
    monkeypatch.setattr(config, "LOG_DIR", tmp_path / "logs")          # if the guard failed: no real logs,
    monkeypatch.setattr(uvicorn.Server, "run", lambda *a, **k: pytest.fail("the service started"))   # no server
    with pytest.raises(SystemExit) as e:
        server.main()
    assert "lectern migrate" in str(e.value.code)
    assert not (tmp_path / "logs").exists()                            # refused before touching anything


def test_install_migrates_first(monkeypatch):
    seen = []

    class M:
        def todo(self):
            return ["data"]

        def run(self):
            seen.append("migrate")
            return 3

    monkeypatch.setattr(migrate.Migration, "for_this_mac", classmethod(lambda cls, **kw: M()))
    monkeypatch.setattr(cli, "install_service", lambda force=False: seen.append("install") or 0)
    assert cli.main(["install"]) == 3 and seen == ["migrate"]        # a refusing migration stops the install


def test_install_without_old_names_just_installs(monkeypatch):
    seen = []

    class M:
        def todo(self):
            return []

    monkeypatch.setattr(migrate.Migration, "for_this_mac", classmethod(lambda cls, **kw: M()))
    monkeypatch.setattr(cli, "install_service", lambda force=False: seen.append(("install", force)) or 0)
    assert cli.main(["install", "--force"]) == 0 and seen == [("install", True)]


def test_migrate_command_line(monkeypatch):
    got = {}

    class M:
        def run(self):
            return 0

    def fake(cls, **kw):
        got.update(kw)
        return M()

    monkeypatch.setattr(migrate.Migration, "for_this_mac", classmethod(fake))
    assert cli.main(["migrate", "--dry-run", "--force"]) == 0
    assert got == {"dry_run": True, "force": True}
