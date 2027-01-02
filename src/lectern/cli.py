"""lectern — manage the Lectern service.

  lectern install | uninstall | start | stop | restart | status | logs [-f] | migrate [--dry-run] [--force]
  lectern models | load MODEL | unload [MODEL] | idle [MIN|never] | resident MODEL|none | warmup [VOICE]
  lectern menubar
  lectern cache-clear | token [--show | --rotate] | remote-key [--show | --rotate]
  lectern doctor | contract-test [VOICE...] | benchmark [ARGS...]
  lectern studio books | sections BOOK | import PATH… | render BOOK… [--sections s03-s07] [--again] [--wait]
              | jobs | job JOB | wait JOB… | pause|resume|cancel [JOB…|--book B|--all] | queue [order|hold|release]
              | include|exclude BOOK SECTION… | takes BOOK [--export DIR] | delete ID… | outputs BOOK
              | transcripts BOOK --out FILE.jsonl | sample BOOK --section S --paras A:B --expr 0,35,60,85
              | reingest BOOK | repackage BOOK [--wait] | calibrate | status | align-takes   (every one takes --json)
  lectern mcp            the same operations as an MCP server on stdin/stdout (docs/AGENTS.md)
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

from .config import LOG_DIR, PROJECT_ROOT, load_settings
from . import studio_cli, voices_cli

LABEL = "local.lectern.gateway"
PLIST = Path.home() / "Library/LaunchAgents" / f"{LABEL}.plist"
TEMPLATE = PROJECT_ROOT / "launchd" / f"{LABEL}.plist.in"
DOMAIN = f"gui/{os.getuid()}"
TAILSCALE = shutil.which("tailscale") or "/Applications/Tailscale.app/Contents/MacOS/Tailscale"

OK, WARN, FAIL = "\033[32m✓\033[0m", "\033[33m!\033[0m", "\033[31m✗\033[0m"


def _settings():
    return load_settings()


def _base() -> str:
    s = _settings()
    return f"http://{s.server['host']}:{s.server['port']}"


def _token() -> str | None:
    s = _settings()
    return s.token_file.read_text().strip() if s.token_file.exists() else None


def api(method: str, path: str, body: dict | None = None, timeout: float = 30) -> tuple[int, dict | bytes]:
    req = urllib.request.Request(_base() + path, method=method, data=json.dumps(body).encode() if body is not None else None)
    req.add_header("Content-Type", "application/json")
    if (tok := _token()):
        req.add_header("Authorization", f"Bearer {tok}")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw, ctype = r.read(), r.headers.get("content-type", "")
            return r.status, (json.loads(raw) if "json" in ctype else raw)
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except Exception:
            return e.code, raw
    except (urllib.error.URLError, ConnectionError, TimeoutError) as e:
        return 0, {"error": str(e)}


LAUNCHER = PROJECT_ROOT / ".venv/bin/lectern-service"
MENU_LAUNCHER = PROJECT_ROOT / ".venv/bin/lectern-menu"
MENU_LABEL = "local.lectern.menubar"
MENU_PLIST = Path.home() / "Library/LaunchAgents" / f"{MENU_LABEL}.plist"
MENU_TEMPLATE = PROJECT_ROOT / "launchd" / f"{MENU_LABEL}.plist.in"            # SwiftUI app
MENU_TEMPLATE_PYTHON = PROJECT_ROOT / "launchd" / f"{MENU_LABEL}-python.plist.in"  # PyObjC fallback
APP_BINARY = Path.home() / "Applications/Lectern.app/Contents/MacOS/Lectern"


def ensure_launcher() -> bool:
    """Real copies of the venv's python binary named lectern-service (service) and
    lectern-menu (menu bar), so Activity Monitor, ps and Login Items show those names
    (a symlink is resolved back to python3.12). The binary is a ~50 KB stub that loads
    @rpath/libpython3.x.dylib from @executable_path/../lib, so .venv/lib gets a link to the
    real library; Python finds the venv because pyvenv.cfg sits next to the start path.
    Refreshed whenever uv changes the interpreter. Returns True if anything was (re)created."""
    import filecmp
    real = (PROJECT_ROOT / ".venv/bin/python").resolve()
    changed = False
    for launcher in (LAUNCHER, MENU_LAUNCHER):
        if launcher.is_symlink() or not launcher.exists() or not filecmp.cmp(real, launcher, shallow=False):
            tmp = launcher.with_suffix(".tmp")
            shutil.copy2(real, tmp)
            os.replace(tmp, launcher)
            changed = True
    for lib in sorted(real.parent.parent.joinpath("lib").glob("libpython3*.dylib")):
        link = PROJECT_ROOT / ".venv/lib" / lib.name
        if not (link.is_symlink() and link.resolve() == lib.resolve()):
            link.unlink(missing_ok=True)
            link.symlink_to(lib.resolve())
            changed = True
    return changed


def launchctl(*args: str, check: bool = False) -> subprocess.CompletedProcess:
    return subprocess.run(["launchctl", *args], capture_output=True, text=True, check=check)


def loaded() -> bool:
    return launchctl("print", f"{DOMAIN}/{LABEL}").returncode == 0


# ---- service -------------------------------------------------------------------

def _wait_unloaded(timeout: float = 60, label: str = LABEL) -> None:
    """bootout returns before launchd has finished stopping the job (it allows ExitTimeOut
    for a graceful shutdown); bootstrapping during that window fails with EIO (error 5)."""
    import time
    deadline = time.monotonic() + timeout
    while launchctl("print", f"{DOMAIN}/{label}").returncode == 0 and time.monotonic() < deadline:
        time.sleep(0.5)
    time.sleep(1)


def cmd_install(a) -> int:
    """Install and start the agents and the app; on a Mac set up under the old name, migrate it
    first (the migration installs as one of its steps)."""
    from .migrate import Migration
    migration = Migration.for_this_mac()
    if migration.todo():
        print("This Mac still has the old names: migrating first (`lectern migrate --dry-run` lists the steps).")
        return migration.run()
    return install_service(force=a.force)


def cmd_migrate(a) -> int:
    from .migrate import Migration
    return Migration.for_this_mac(dry_run=a.dry_run, force=a.force).run()


def install_service(force: bool = False) -> int:
    rendered = TEMPLATE.read_text().replace("@PROJECT@", str(PROJECT_ROOT)).replace("@HOME@", str(Path.home()))
    if PLIST.exists() and PLIST.read_text() != rendered and not force:
        print(f"{PLIST} exists and differs; re-run with --force to replace it.")
        return 1
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    ensure_launcher()
    PLIST.write_text(rendered)
    if loaded():
        launchctl("bootout", f"{DOMAIN}/{LABEL}")
        _wait_unloaded()
    r = launchctl("bootstrap", DOMAIN, str(PLIST))
    if r.returncode != 0:  # launchd can still be tearing the old job down
        _wait_unloaded()
        r = launchctl("bootstrap", DOMAIN, str(PLIST))
    print(f"installed {PLIST}" + ("" if r.returncode == 0 else f"\nbootstrap: {r.stderr.strip()}"))
    install_menubar()
    return r.returncode


def render_menubar_plist(python: bool = False) -> str:
    template = MENU_TEMPLATE_PYTHON if python else MENU_TEMPLATE
    return template.read_text().replace("@PROJECT@", str(PROJECT_ROOT)).replace("@HOME@", str(Path.home()))


def build_app() -> bool:
    """Build and install ~/Applications/Lectern.app (SwiftUI); False if that is not possible."""
    if not shutil.which("swift"):
        print("swift not found: using the Python menu bar instead (install Xcode for the app)")
        return False
    r = subprocess.run([str(PROJECT_ROOT / "scripts/build-app.sh")], capture_output=True, text=True)
    if r.returncode != 0:
        print("building the menu bar app failed; using the Python menu bar instead:\n" + (r.stderr or r.stdout)[-800:])
        return False
    print(f"built {r.stdout.strip().splitlines()[-1]}")
    return True


def _running_app_copies(binary: Path) -> list[int]:
    """PIDs of running copies of the menu bar app, with any arguments (not this process)."""
    listing = subprocess.run(["ps", "-axo", "pid=,command="], capture_output=True, text=True).stdout
    exe, pids = str(binary), []
    for line in listing.splitlines():
        pid, _, command = line.strip().partition(" ")
        if pid.isdigit() and (command == exe or command.startswith(exe + " ")):
            pids.append(int(pid))
    return [p for p in pids if p != os.getpid()]


def _quit_app_copies(binary: Path = APP_BINARY, timeout: float = 5.0) -> int:
    """Quit copies of the app that launchd doesn't own (opened by hand), so a reinstall replaces
    them instead of leaving the old binary's menu bar item next to the new one. Returns how many."""
    pids = _running_app_copies(binary)
    for pid in pids:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    deadline = time.monotonic() + timeout
    remaining = list(pids)
    while remaining and time.monotonic() < deadline:
        time.sleep(0.1)
        remaining = [p for p in remaining if _alive(p)]
    for pid in remaining:
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    return len(pids)


def _alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def install_menubar(python: bool = False, client: bool = False) -> int:
    """Build and start the menu bar app. `client`: a Mac that uses another Mac's service, so only the app and its login
    agent (never the service, its launcher or its plist)."""
    if client:
        if not build_app():
            print("building the app failed: `lectern menubar --client` needs Xcode's command line tools "
                  "(`xcode-select --install`)")
            return 1
        python = False
    elif not python and not build_app():
        python = True
    rendered = render_menubar_plist(python)
    MENU_PLIST.write_text(rendered)
    if launchctl("print", f"{DOMAIN}/{MENU_LABEL}").returncode == 0:
        launchctl("bootout", f"{DOMAIN}/{MENU_LABEL}")
        _wait_unloaded(label=MENU_LABEL)
    if quit_n := _quit_app_copies():
        print(f"quit {quit_n} other running cop{'y' if quit_n == 1 else 'ies'} of Lectern")
    r = launchctl("bootstrap", DOMAIN, str(MENU_PLIST))
    print(f"installed {MENU_PLIST}" + ("" if r.returncode == 0 else f"\nbootstrap: {r.stderr.strip()}"))
    if python:
        from .macapp import install_app
        print(f"installed {install_app()}  (open it to bring the menu bar item back after quitting it)")
    else:
        print(f"menu bar: {APP_BINARY.parents[2]}  (open it to bring the menu bar item back after quitting it)")
    return 0


def cmd_uninstall(a) -> int:
    for label, plist in ((LABEL, PLIST), (MENU_LABEL, MENU_PLIST)):
        if launchctl("print", f"{DOMAIN}/{label}").returncode == 0:
            launchctl("bootout", f"{DOMAIN}/{label}")
        plist.unlink(missing_ok=True)
    _quit_app_copies()
    from .macapp import remove_app
    remove_app()
    print("service, menu bar agent and Lectern.app removed (models, cache, voices, token and logs were left in place)")
    return 0


def cmd_start(a) -> int:
    if not PLIST.exists():
        print("not installed: run `lectern install`")
        return 1
    ensure_launcher()
    r = launchctl("kickstart", f"{DOMAIN}/{LABEL}") if loaded() else launchctl("bootstrap", DOMAIN, str(PLIST))
    print("started" if r.returncode == 0 else r.stderr.strip())
    return r.returncode


def cmd_stop(a) -> int:
    if not loaded():
        print("not running")
        return 0
    r = launchctl("bootout", f"{DOMAIN}/{LABEL}")
    print("stopped (it starts again at next login; `lectern start` to start now)" if r.returncode == 0 else r.stderr.strip())
    return r.returncode


def cmd_restart(a) -> int:
    ensure_launcher()
    if not loaded():
        return cmd_start(a)
    r = launchctl("kickstart", "-k", f"{DOMAIN}/{LABEL}")
    print("restarted" if r.returncode == 0 else r.stderr.strip())
    return r.returncode


def cmd_status(a) -> int:
    if loaded():
        info = launchctl("print", f"{DOMAIN}/{LABEL}").stdout
        fields = {k.strip(): v.strip() for k, _, v in (line.partition("=") for line in info.splitlines()) if _}
        print(f"launchd: loaded, state={fields.get('state')}, pid={fields.get('pid', '-')}, runs={fields.get('runs')}, "
              f"last exit={fields.get('last exit code', '-')}")
    else:
        print("launchd: not loaded")
    code, st = api("GET", "/admin/status", timeout=10)
    if code != 200:
        print(f"API: unreachable ({code}) {st if isinstance(st, dict) else ''}")
        return 1
    if a.json:
        print(json.dumps(st, indent=2))
        return 0
    m = st["memory"]
    print(f"API: up {st['uptime_s']}s, busy={st['busy']}, queue={st['queue_depth']}/{st['queue_max']}")
    print(f"memory: MLX active {m['mlx_active_gb']} GB (peak {m['mlx_peak_gb']}), system available {m['system_available_gb']}"
          f"/{m['system_total_gb']} GB, swap {m['swap_used_gb']} GB, pressure {m['pressure']}")
    for k, v in st["loaded_models"].items():
        print(f"  loaded {k}: {v['resident_gb']} GB, idle {v['idle_s']:.0f}s{' (pinned)' if v['pinned'] else ''}")
    c = st["cache"]
    print(f"cache: {c['entries']} clips, {c['size_mb']}/{c['max_mb']} MB, hits {c['hits']}, misses {c['misses']}")
    print("voices: " + ", ".join(f"{k}{'' if v['installed'] else ' (missing)'}" for k, v in st["voices"].items()))
    return 0


def cmd_logs(a) -> int:
    log = LOG_DIR / "lectern.log"
    args = ["tail", "-n", str(a.lines)] + (["-F"] if a.follow else []) + [str(log)]
    err = LOG_DIR / "launchd.err.log"
    if err.exists() and err.stat().st_size and not a.follow:
        print(f"--- {err} (last 20 lines)")
        subprocess.run(["tail", "-n", "20", str(err)])
        print(f"--- {log}")
    return subprocess.call(args)


def cmd_warmup(a) -> int:
    code, body = api("POST", "/admin/warmup", {"voice": a.voice} if a.voice else {}, timeout=600)
    print(json.dumps(body) if isinstance(body, dict) else body)
    return 0 if code == 200 else 1


def cmd_unload(a) -> int:
    code, body = api("POST", "/admin/unload", {"model": a.model} if a.model else {}, timeout=120)
    print(json.dumps(body) if isinstance(body, dict) else body)
    return 0 if code == 200 else 1


def cmd_models(a) -> int:
    s = _settings()
    code, st = api("GET", "/admin/status", timeout=10)
    loaded_now = st.get("loaded_models", {}) if code == 200 else {}
    print(f"{'model':18} {'state':10} {'resident':9} {'policy':38} weights")
    for key, m in s.models.items():
        state = "loaded" if key in loaded_now else ("absent" if m.local_path() is None else "on disk")
        policy = ("pinned, loaded at start-up" if m.pinned and m.preload else "pinned" if m.pinned else
                  f"on demand, unload after {m.idle_unload_s / 60:.0f} min idle" if m.idle_unload_s else "on demand")
        gb = f"{loaded_now[key]['resident_gb']} GB" if key in loaded_now else "-"
        print(f"{key:18} {state:10} {gb:9} {policy:38} {m.identity[:60]}")
    if code != 200:
        print("(service not reachable: showing configuration only)")
    return 0


def cmd_load(a) -> int:
    code, body = api("POST", "/admin/load", {"model": a.model}, timeout=600)
    print(json.dumps(body) if isinstance(body, dict) else body)
    return 0 if code == 200 else 1


def local_model_overrides(path: Path | None = None) -> dict[str, dict]:
    import tomllib
    path = path or PROJECT_ROOT / "config/local.toml"
    if not path.exists():
        return {}
    return {k: dict(v) for k, v in tomllib.loads(path.read_text()).get("models", {}).items()}


def persist_policy(keys, path: Path | None = None, **fields) -> None:
    """Save residency choices in config/local.toml (git-ignored) so they survive restarts."""
    overrides = local_model_overrides(path)
    for key in keys:
        overrides.setdefault(key, {}).update(fields)
    _write_local_models(overrides, path)


def _write_local_models(overrides: dict[str, dict], path: Path | None = None) -> None:
    """Rewrite the [models.*] tables of config/local.toml, keeping everything else."""
    path = path or PROJECT_ROOT / "config/local.toml"
    keep, skipping = [], False
    for line in (path.read_text().splitlines() if path.exists() else []):
        if line.strip().startswith("["):
            skipping = line.strip().startswith("[models.")
        if not skipping and not line.startswith("# Managed by `"):   # also the line written before the rename
            keep.append(line)
    while keep and not keep[-1].strip():
        keep.pop()
    out = keep + ["", "# Managed by `lectern idle` / `lectern resident` / the menu bar: model residency."]
    for key, fields in overrides.items():
        out.append(f"[models.{key}]")
        out += [f"{k} = {str(v).lower() if isinstance(v, bool) else v}" for k, v in fields.items()]
    path.write_text("\n".join(out) + "\n")
    path.chmod(0o600)


def parse_idle(value: str) -> int:
    v = value.strip().lower()
    if v in ("never", "off", "0"):
        return 0
    if v.endswith("h"):
        return int(float(v[:-1]) * 3600)
    return int(float(v.rstrip("m")) * 60)


def cmd_idle(a) -> int:
    """Unload models after N minutes without speech requests (0/never: keep loaded)."""
    s = _settings()
    if a.minutes is None:
        for key, m in s.models.items():
            print(f"{key}: " + ("pinned (never unloaded)" if m.pinned else
                                "never unloaded on idle" if m.idle_unload_s <= 0 else f"unloads after {m.idle_unload_s / 60:.0f} min idle"))
        return 0
    seconds = parse_idle(a.minutes)
    keys = [a.model] if a.model else list(s.models)
    persist_policy(keys, idle_unload_s=seconds, pinned=False, preload=False)
    code, body = api("POST", "/admin/policy", {"idle_unload_s": seconds, "pinned": False, **({"model": a.model} if a.model else {})})
    when = "never (until you unload it or memory gets tight)" if seconds == 0 else f"after {seconds / 60:.0f} min idle"
    print(f"{', '.join(keys)}: unload {when}; saved in config/local.toml" + ("" if code == 200 else " (service not running: applies at next start)"))
    return 0


def cmd_menubar(a) -> int:
    if getattr(a, "client", False):
        return install_menubar(client=True)
    ensure_launcher()
    return install_menubar(python=getattr(a, "python", False))


def cmd_resident(a) -> int:
    s = _settings()
    if a.model not in s.models and a.model != "none":
        print(f"unknown model {a.model!r}; choose from: {', '.join(s.models)} or none")
        return 1
    overrides = {}
    for key, m in s.models.items():
        if key == a.model:
            overrides[key] = {"pinned": True, "preload": True, "idle_unload_s": 0}
        else:
            idle = 900 if m.engine == "qwen" else 1800
            overrides[key] = {"pinned": False, "preload": False, "idle_unload_s": idle}
    _write_local_models(overrides)
    print(f"resident model: {a.model} (saved in config/local.toml; survives restarts and reboots)")
    return cmd_restart(a) if loaded() else 0


def cmd_cache_clear(a) -> int:
    code, body = api("POST", "/admin/cache/clear", {})
    if code == 0:  # service down: clear on disk
        from .cache import AudioCache
        s = _settings()
        body = {"removed": AudioCache(s.cache_dir, 1, True).clear()}
    print(json.dumps(body))
    return 0


def cmd_token(a) -> int:
    s = _settings()
    if a.rotate:
        import secrets
        s.token_file.parent.mkdir(parents=True, exist_ok=True)
        s.token_file.write_text(secrets.token_urlsafe(32) + "\n")
        s.token_file.chmod(0o600)
        print(f"new token written to {s.token_file}; run `lectern restart`, then update OpenReader's API key")
    elif a.show:
        tok = _token()
        if tok is None:
            print("(no token yet; start the service once)")
        else:  # no trailing newline when piped (e.g. into pbcopy), so nothing extra lands in the key field
            sys.stdout.write(tok + ("\n" if sys.stdout.isatty() else ""))
    else:
        print(f"token file: {s.token_file}  (use --show to print it)")
    return 0


def tailscale_address(run=subprocess.run) -> str | None:
    """https://<this Mac's MagicDNS name>, from `tailscale status --json`; None when Tailscale doesn't answer."""
    try:
        out = run([TAILSCALE, "status", "--json"], capture_output=True, text=True, timeout=10, check=True)
        name = json.loads(out.stdout)["Self"]["DNSName"].rstrip(".")
    except Exception:
        return None
    return f"https://{name}" if name else None


def cmd_remote_key(a) -> int:
    from .remote import KeyFile, write_key

    path = _settings().remote_token_file
    existing = KeyFile(path).value()

    def address() -> str:
        return tailscale_address() or "unknown (Tailscale isn't running; see docs/TAILSCALE.md)"

    if a.show:
        if existing is None:
            print("No remote key yet: run `lectern remote-key`.")
            return 1
        sys.stdout.write(existing + ("\n" if sys.stdout.isatty() else ""))   # no newline when piped (pbcopy)
    elif existing is not None and not a.rotate:
        print("A remote key already exists: `lectern remote-key --show` prints it, `--rotate` replaces it.")
    else:
        key = write_key(path)
        print("New remote key (the old one stops working at its next request):" if a.rotate else
              "Remote key (shown once; `lectern remote-key --show` prints it again):")
        print(f"  {key}")
        print(f"Studio address: {address()}")
        if not a.rotate:
            print("On the other Mac: Lectern › Settings › Connection › Another Mac; paste both.")
    return 0


def cmd_contract_test(a) -> int:
    src = subprocess.run([str(PROJECT_ROOT / "scripts/fetch-openreader.sh")], capture_output=True, text=True, check=True).stdout.strip()
    return subprocess.call(["node", "--import", str(PROJECT_ROOT / "tests/openreader/resolve-ts.mjs"),
                            str(PROJECT_ROOT / "tests/openreader/contract.mjs"), src, a.base_url or _base(), _token() or "", *a.voices])


def cmd_benchmark(a) -> int:
    return subprocess.call([sys.executable, str(PROJECT_ROOT / "bench/run_benchmark.py"), *a.args])


# ---- studio ------------------------------------------------------------------------

SAMPLES_DIR = PROJECT_ROOT / "results" / "audiobook-samples"
POLL_S = 2.0


def _parse_paras(value: str) -> tuple[int, int]:
    if ":" in value:
        a, b = value.split(":", 1)
        return int(a), int(b)
    return int(value), int(value) + 1


def _err(body) -> str:
    if isinstance(body, dict):
        return (body.get("error") or {}).get("message") or str(body)
    return str(body)[:200]


def _wait_job(job_id: str, quiet: bool = False, stream=None) -> dict:
    import time
    last = None
    while True:
        code, job = api("GET", f"/studio/jobs/{job_id}", timeout=15)
        if code != 200:
            print(f"  job {job_id}: {_err(job)}", file=stream or sys.stdout)
            return {"status": "failed"}
        line = f"  {job['status']:8} {job.get('phase', '')} {job.get('progress', 0):.0%} {job.get('current') or ''}"
        if job.get("pause_reason"):
            line += f" (paused: {job['pause_reason']}{' – ' + job['message'] if job.get('message') else ''})"
        if line != last and not quiet:
            print(line, flush=True, file=stream or sys.stdout)
            last = line
        if job["status"] in ("done", "failed", "cancelled") or (job["status"] == "paused" and job.get("pause_reason") != "take"):
            return job
        time.sleep(POLL_S)


def _archive_runs(root: Path, keep: Path, suffix: str = "") -> None:
    """Move earlier runs of the same kind (same passage suffix) into root/_archive."""
    for old in root.iterdir() if root.exists() else []:
        if old.is_dir() and old != keep and old.name != "_archive" and old.name.endswith(suffix):
            (root / "_archive").mkdir(exist_ok=True)
            shutil.move(str(old), str(root / "_archive" / old.name))


def studio_sample(a) -> int:
    import time
    from .studio.report import write_sample_report

    start, end = _parse_paras(a.paras)
    passage = {"section_id": a.section.lower(), "start": start, "end": end}
    say = (lambda msg: print(msg, file=sys.stderr, flush=True)) if a.json else print
    takes = []
    for expr in [int(x) for x in a.expr.split(",")]:
        settings = {"voice": a.voice, "expressiveness": expr, "direction": a.direction or ""}
        code, job = api("POST", f"/studio/books/{a.book}/takes", {"passage": passage, "settings": settings}, timeout=30)
        if code != 200:
            return studio_cli.fail(a, f"take (expressiveness {expr}) refused: {_err(job)}")
        say(f"take {job['take_id']} · expressiveness {expr}")
        final = _wait_job(job["id"], stream=sys.stderr if a.json else None)
        if final["status"] != "done":
            return studio_cli.fail(a, f"  stopped: {final['status']} {final.get('message') or ''}")
        code, take = api("GET", f"/studio/takes/{job['take_id']}")
        takes.append(take)
    suffix = f"-{passage['section_id']}-p{start}-{end}"
    out = SAMPLES_DIR / (time.strftime("%Y%m%d-%H%M%S") + suffix)
    out.mkdir(parents=True, exist_ok=True)
    audio = {}
    for t in takes:
        code, data = api("GET", f"/studio/takes/{t['id']}/audio", timeout=60)
        name = f"{t['id']}-expr{t['settings']['expressiveness']}.m4a"
        (out / name).write_bytes(data if isinstance(data, bytes) else b"")
        audio[t["id"]] = name
    title = f"Samples · {takes[0]['passage']['title']}" if takes else "Samples"
    subtitle = (f"Voice {a.voice or 'default'} · direction: {a.direction or '(none)'} · expressiveness "
                + ", ".join(str(t["settings"]["expressiveness"]) for t in takes)
                + ". Expressiveness 0 is the plain read (baseline).")
    page = write_sample_report(out, takes, audio, title, subtitle)
    _archive_runs(SAMPLES_DIR, out, suffix)
    if a.json:
        studio_cli.emit({"report": str(page), "folder": str(out), "takes": [t["id"] for t in takes]})
    else:
        print(f"report: {page}")
    return 0


def cmd_voices(a) -> int:
    return voices_cli.run(a)


def cmd_studio(a) -> int:
    if a.studio_cmd in studio_cli.COMMANDS:
        return studio_cli.run(a, api, poll_s=POLL_S)
    if a.studio_cmd == "sample":
        return studio_sample(a)
    if a.studio_cmd == "align-takes":
        return studio_align_takes(a)
    return 1


def cmd_mcp(a) -> int:
    """An MCP server on stdin/stdout: the batch operations as tools for an AI agent (docs/AGENTS.md)."""
    from .mcp_server import serve
    return serve(sys.stdin, sys.stdout)


def takes_missing_words(takes: list[dict]) -> list[dict]:
    """Finished takes with a segment that needs word timings (made before they existed, or Chinese
    the old mapper left empty), by the service's own rule. The answer doesn't say which mapper timed
    a segment, so one under half timed by the current one is listed again (the service skips it)."""
    from .studio.align import needs_timing

    def untimed(seg: dict) -> bool:
        words = [[w["start"], w["end"]] for w in seg.get("words") or []]
        return needs_timing(seg.get("text") or "", {"word_times": words})

    return [t for t in takes if t.get("status") == "done" and any(map(untimed, t.get("segments") or []))]


def studio_align_takes(a) -> int:
    """Word timings for existing takes, one at a time on the service's batch lane."""
    code, body = api("GET", "/studio/books")
    if code != 200:
        return studio_cli.fail(a, f"service unreachable: {_err(body)}")
    books = [b for b in body["books"] if not a.book or b["id"] == a.book]
    todo = []
    for b in books:
        code, takes = api("GET", f"/studio/books/{b['id']}/takes")
        todo += takes_missing_words(takes.get("takes", [])) if code == 200 else []
    say = (lambda msg: print(msg, file=sys.stderr, flush=True)) if a.json else print
    result = {"aligned": [], "failed": []}
    if not todo:
        say("every finished take has word timings")
    for n, take in enumerate(todo, 1):
        t0 = time.monotonic()
        code, out = api("POST", f"/studio/takes/{take['id']}/align", {}, timeout=900)
        ok = code == 200
        words = sum(len(seg.get("words") or []) for seg in out.get("segments", [])) if ok else 0
        # The service answers even when the aligner couldn't run; a take with nothing timed has failed.
        error = _err(out) if not ok else None if words else "no words could be timed (see `lectern logs`)"
        if error is None:
            result["aligned"].append({"take_id": take["id"], "words": words})
        else:
            result["failed"].append({"take_id": take["id"], "error": error})
        say(f"[{n}/{len(todo)}] {take['id']} {take['passage'].get('title', '')}: "
            + (f"{words} words timed ({time.monotonic() - t0:.1f} s)" if error is None else f"failed: {error}"))
    if a.json:
        studio_cli.emit(result)
    return 1 if result["failed"] else 0


# ---- doctor ----------------------------------------------------------------------

def cmd_doctor(a) -> int:
    from .doctor import run_doctor
    return run_doctor(synth=a.synth)


def main(argv: list[str] | None = None) -> int:
    from . import legacy
    p = argparse.ArgumentParser(prog="lectern", description=__doc__ + f"\n`{legacy.COMMAND}` (the name before the rename) "
                                "runs the same command.", formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("install", help="install and start the launchd agents and the app (migrates an old install first)"
                   ).add_argument("--force", action="store_true", help="replace a launchd plist that differs")
    from . import migrate
    sp = sub.add_parser("migrate", help="move an install made under the old name to the Lectern names",
                        description=migrate.__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sp.add_argument("--dry-run", action="store_true", help="print the steps; change nothing")
    sp.add_argument("--force", action="store_true", help="even while a render, take or calibration runs or waits")
    sub.add_parser("uninstall", help="stop and remove the launchd agent")
    sub.add_parser("start")
    sub.add_parser("stop")
    sub.add_parser("restart")
    sp = sub.add_parser("status")
    sp.add_argument("--json", action="store_true")
    sp = sub.add_parser("logs")
    sp.add_argument("-f", "--follow", action="store_true")
    sp.add_argument("-n", "--lines", type=int, default=60)
    sub.add_parser("warmup", help="load a voice's model and run a short synthesis").add_argument("voice", nargs="?")
    sub.add_parser("unload", help="unload one model (default: all)").add_argument("model", nargs="?")
    sub.add_parser("models", help="models: loaded or not, residency policy, pinned weights")
    sub.add_parser("load", help="load a model now (it then follows its residency policy)").add_argument("model")
    sub.add_parser("resident", help="choose the model kept loaded (persists; restarts the service)").add_argument("model")
    sp = sub.add_parser("idle", help="unload models after N minutes idle: `lectern idle 30`, `lectern idle 2h`, `lectern idle never`")
    sp.add_argument("minutes", nargs="?")
    sp.add_argument("--model")
    sp = sub.add_parser("menubar", help="(re)build and (re)start the menu bar app")
    sp.add_argument("--python", action="store_true", help="use the PyObjC menu instead of the SwiftUI app")
    sp.add_argument("--client", action="store_true", help="build and install only the app and its login agent "
                    "(a Mac that uses another Mac's service)")
    sub.add_parser("cache-clear")
    sp = sub.add_parser("token")
    sp.add_argument("--show", action="store_true")
    sp.add_argument("--rotate", action="store_true")
    sp = sub.add_parser("remote-key", help="the key the Lectern app on another Mac uses (shown once; --show, --rotate)")
    sp.add_argument("--show", action="store_true")
    sp.add_argument("--rotate", action="store_true")
    sub.add_parser("doctor").add_argument("--synth", action="store_true", help="also synthesize a test sentence (loads the model if needed)")
    sp = sub.add_parser("contract-test", help="run OpenReader's own provider code against the server")
    sp.add_argument("--base-url")
    sp.add_argument("voices", nargs="*")
    sp = sub.add_parser("benchmark")
    sp.add_argument("args", nargs=argparse.REMAINDER)
    sp = sub.add_parser("studio", help="Audiobook Studio: books, sections, renders, jobs, the queue, takes, outputs")
    ss = sp.add_subparsers(dest="studio_cmd", required=True)
    studio_cli.add_parsers(ss)
    x = ss.add_parser("sample", help="one take per expressiveness value + an HTML comparison page")
    x.add_argument("book")
    x.add_argument("--section", required=True)
    x.add_argument("--paras", default="0:1", help="paragraph range A:B (end exclusive) within the section")
    x.add_argument("--expr", default="0,30,60,100")
    x.add_argument("--voice")
    x.add_argument("--direction")
    x.add_argument("--json", action="store_true")
    x = ss.add_parser("align-takes", help="add word timings to takes made before they existed, "
                                          "and Chinese takes made before 27 December 2026")
    x.add_argument("--book", help="only this book's takes")
    x.add_argument("--json", action="store_true")
    sp = sub.add_parser("voices", help="make new narrator voices (Drama 3 seeds or Qwen descriptions), listen, keep them")
    voices_cli.add_parsers(sp.add_subparsers(dest="voices_cmd", required=True))
    sub.add_parser("mcp", help="MCP server on stdin/stdout: Studio batch control for AI agents (docs/AGENTS.md)")
    a = p.parse_args(argv)
    handler = globals()["cmd_" + a.cmd.replace("-", "_")]
    return handler(a)


if __name__ == "__main__":
    sys.exit(main())
