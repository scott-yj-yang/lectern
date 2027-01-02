"""`lectern doctor`: diagnose dependencies, GPU, weights, memory, disk, API,
launchd, Tailscale and OpenReader compatibility."""

from __future__ import annotations

import json
import shutil
import stat
import subprocess
from importlib.metadata import version
from pathlib import Path

from .cli import FAIL, LABEL, OK, PLIST, TAILSCALE, WARN, api, loaded
from .config import Settings, load_settings, local_snapshot

problems = 0


def report(level: str, message: str) -> None:
    global problems
    if level == FAIL:
        problems += 1
    print(f" {level} {message}")


def section(title: str) -> None:
    print(f"\n{title}")


def check_models(s: Settings) -> None:
    """Without the models of the default voices nothing is read, and without Whisper every render fails while its check is
    on: problems. Any other model that is missing is a note."""
    defaults = (s.server["default_voice"], s.studio.get("default_voice"), s.studio.get("default_voice_chinese"))
    needed = {s.voices[vid].model for vid in defaults if vid in s.voices}
    found = {key: m.local_path() for key, m in s.models.items()}
    for key, m in s.models.items():
        if found[key] is None:
            report(FAIL if key in needed else WARN, f"{key}: missing ({m.identity})" + (
                "" if key in needed else ": only needed for " + ("describing new voices" if "design" in m.variant else "its own voices")))
        else:
            report(OK, f"{key}: {_size_gb(found[key]):.1f} GB  {m.identity}")
    checked = s.studio.get("asr_check", True)
    small = [("asr", FAIL if checked else WARN, "Whisper", "checks renders and new voices",
              ("renders fail (it checks them), and " if checked else "") + "no new voices can be made")]
    if s.studio.get("align_words", True):
        small.append(("aligner", WARN, "word timings", "times each word", "the spoken word isn't highlighted"))
    for name, level, title, does, without in small:
        repo, revision = s.studio[f"{name}_repo"], s.studio[f"{name}_revision"]
        path = local_snapshot(repo, revision)
        report(level if path is None else OK, f"{title}: missing ({repo}@{revision}): {without}" if path is None
               else f"{title} ({does}): {_size_gb(path):.1f} GB  {repo}@{revision}")


def _size_gb(path: Path) -> float:
    return sum(f.stat().st_size for f in path.rglob("*") if f.is_file()) / 1e9


def run_doctor(synth: bool = False) -> int:
    global problems
    problems = 0
    s = load_settings()

    section("Dependencies")
    for pkg, pinned in (("mlx-audio", "0.6.9"), ("mlx", None), ("fastapi", None), ("uvicorn", None)):
        try:
            v = version(pkg)
            report(OK if pinned in (None, v) else FAIL, f"{pkg} {v}" + (f" (expected {pinned})" if pinned and v != pinned else ""))
        except Exception:
            report(FAIL, f"{pkg} not installed: run `uv sync`")
    ff = shutil.which("ffmpeg") or "/opt/homebrew/bin/ffmpeg"
    try:
        enc = subprocess.run([ff, "-hide_banner", "-encoders"], capture_output=True, text=True).stdout
        missing = [e for e in ("libmp3lame", "libopus", "flac", "aac") if e not in enc]
        report(OK if not missing else WARN, f"ffmpeg {ff}" + (f" (missing encoders: {missing})" if missing else " with mp3/opus/aac/flac encoders"))
    except FileNotFoundError:
        report(FAIL, "ffmpeg not found: brew install ffmpeg")

    section("Apple GPU (MLX / Metal)")
    import mlx.core as mx
    if mx.metal.is_available():
        info = mx.device_info()
        report(OK, f"{info['device_name']}, recommended GPU working set {info['max_recommended_working_set_size'] / 1e9:.0f} GB, default device {mx.default_device()}")
    else:
        report(FAIL, "Metal is not available to MLX")
    wired = subprocess.run(["sysctl", "-n", "iogpu.wired_limit_mb"], capture_output=True, text=True).stdout.strip()
    report(OK, f"iogpu.wired_limit_mb = {wired} (0 = macOS default; not modified by this project)")

    section("Model weights (local, pinned)")
    check_models(s)
    for v in s.voices.values():
        if v.ref_audio is not None:
            if not v.ref_audio.exists():
                report(FAIL, f"voice {v.id}: reference {v.ref_audio} missing")
            elif stat.S_IMODE(v.ref_audio.stat().st_mode) & 0o077:
                report(WARN, f"voice {v.id}: {v.ref_audio} is readable by other users (chmod 600)")

    section("Memory and disk")
    import psutil
    vm, sw = psutil.virtual_memory(), psutil.swap_memory()
    from .runtime import memory_pressure_level
    level = memory_pressure_level()
    report(OK if level == "normal" else WARN, f"memory pressure {level}; available {vm.available / 1e9:.0f} of {vm.total / 1e9:.0f} GB; swap used {sw.used / 1e9:.2f} GB")
    du = shutil.disk_usage(str(s.cache_dir.parent if s.cache_dir.parent.exists() else "/"))
    report(OK if du.free > 20e9 else WARN, f"disk free {du.free / 1e9:.0f} GB")

    section("Service")
    from .cli import LAUNCHER, MENU_LABEL, ensure_launcher, launchctl as _lc
    from .macapp import APP
    menu_running = "state = running" in _lc("print", f"gui/{__import__('os').getuid()}/{MENU_LABEL}").stdout
    report(OK if menu_running else WARN, "menu bar control " + ("running" if menu_running else f"not running: open {APP.name} or `lectern menubar`"))
    report(OK if (APP / "Contents/Info.plist").exists() else WARN, f"{APP} " + ("present" if (APP / "Contents/Info.plist").exists() else "missing: `lectern menubar`"))
    fixed = ensure_launcher()
    report(OK, f"process executable {LAUNCHER.name} (real copy of the venv's python){' — refreshed' if fixed else ''}")
    if PLIST.exists():
        report(OK if loaded() else WARN, f"launchd agent {LABEL} {'loaded' if loaded() else 'installed but not loaded (lectern start)'}")
    else:
        report(WARN, "launchd agent not installed (lectern install)")
    from . import legacy
    from .migrate import Migration
    if left := Migration.for_this_mac(dry_run=True).todo():
        report(WARN, f"{legacy.PRODUCT} leftovers ({', '.join(left)}): run `lectern migrate --dry-run`, then `lectern migrate`")
    tok = s.token_file
    if tok.exists():
        mode = stat.S_IMODE(tok.stat().st_mode)
        report(OK if mode == 0o600 else WARN, f"API token {tok} mode {oct(mode)}")
    elif s.auth.get("require_token", True):
        report(WARN, "API token not created yet (created at first start)")

    section("API")
    code, body = api("GET", "/health", timeout=5)
    report(OK if code == 200 else FAIL, f"GET /health -> {code}")
    if code == 200:
        code, body = api("GET", "/v1/models")
        report(OK if code == 200 and any(m["id"] == s.server["virtual_model"] for m in body.get("data", [])) else FAIL,
               f"GET /v1/models -> {code}")
        code, body = api("GET", "/v1/audio/voices")
        ids = [v["id"] for v in body.get("voices", [])] if code == 200 else []
        report(OK if ids else FAIL, f"GET /v1/audio/voices -> {', '.join(ids)}")
        _, st0 = api("GET", "/admin/status")
        in_memory = bool(isinstance(st0, dict) and st0.get("loaded_models"))
        if synth or in_memory:
            code, audio = api("POST", "/v1/audio/speech",
                              {"model": s.server["virtual_model"], "voice": s.server["default_voice"], "input": "Hi", "response_format": "mp3"},
                              timeout=180)
            good = code == 200 and isinstance(audio, bytes) and len(audio) > 500
            report(OK if good else FAIL, f"OpenReader-style speech request (voice {s.server['default_voice']}, mp3) -> {code}, "
                                         f"{len(audio) if isinstance(audio, bytes) else 0} bytes")
        else:
            report(OK, "speech test skipped: no model in memory (it would load ~70 GB); `lectern doctor --synth` runs it")
        code, st = api("GET", "/admin/status")
        if code == 200:
            report(OK, "loaded: " + (", ".join(st["loaded_models"]) or "none"))

    section("Tailscale")
    try:
        ts = json.loads(subprocess.run([TAILSCALE, "status", "--json"], capture_output=True, text=True, timeout=10).stdout)
        state = ts.get("BackendState")
        report(OK if state == "Running" else FAIL, f"tailscale {state}, MagicDNS name {ts['Self']['DNSName'].rstrip('.')}")
        report(OK if ts.get("CertDomains") else WARN, "HTTPS certificates " + ("enabled" if ts.get("CertDomains") else
               "not enabled in this tailnet: serving over http:// (still WireGuard-encrypted); see docs/TAILSCALE.md"))
        serve = json.loads(subprocess.run([TAILSCALE, "serve", "status", "--json"], capture_output=True, text=True, timeout=10).stdout or "{}")
        target = f"http://127.0.0.1:{s.server['port']}"
        proxies = json.dumps(serve)
        report(OK if target in proxies else WARN, f"Serve route to {target} " + ("present" if target in proxies else "not configured"))
        funnel = serve.get("AllowFunnel") or {}
        report(OK if not any(funnel.values()) else FAIL, "Funnel off (no public exposure)" if not any(funnel.values()) else f"FUNNEL ENABLED: {funnel}")
    except Exception as e:  # noqa: BLE001
        report(WARN, f"could not query Tailscale: {e}")

    print(f"\n{'all checks passed' if problems == 0 else f'{problems} problem(s) found'}")
    return 1 if problems else 0
