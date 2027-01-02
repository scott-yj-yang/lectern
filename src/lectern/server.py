"""Service entry point: `python -m lectern.server` (what launchd runs)."""

from __future__ import annotations

import logging
import logging.handlers
import os
import sys

# Weights are pinned and already on disk; inference must never touch the network.
os.environ.setdefault("HF_HUB_OFFLINE", "1")
os.environ.setdefault("TRANSFORMERS_OFFLINE", "1")
os.environ.setdefault("HF_HUB_DISABLE_TELEMETRY", "1")

LOOPBACK = {"127.0.0.1", "::1", "localhost"}


def bind_refusal(host: str, settings) -> str | None:
    """Why the service must not bind to `host`, or None. Other Macs reach it through Tailscale Serve only."""
    from .config import env

    if host in LOOPBACK:
        return None
    if settings.remote_token_file.exists():
        return (f"refusing to bind to {host}: a remote key exists (`lectern remote-key`), so other Macs reach "
                "the Studio only through Tailscale Serve; bind to 127.0.0.1")
    if env("ALLOW_NONLOCAL") != "1":
        return f"refusing to bind to {host}: expose the API through Tailscale Serve, not the LAN"
    return None


def configure_logging(log_dir) -> None:
    from .logs import Formatter, log_dead_threads

    log_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(log_dir, 0o700)
    fmt = Formatter("%(asctime)s %(levelname)s %(name)s: %(message)s")
    rotating = logging.handlers.RotatingFileHandler(log_dir / "lectern.log", maxBytes=10_000_000, backupCount=5)
    rotating.setFormatter(fmt)
    console = logging.StreamHandler(sys.stderr)
    console.setLevel(logging.WARNING)  # launchd's stderr file stays small
    console.setFormatter(fmt)
    root = logging.getLogger()
    root.handlers[:] = [rotating, console]
    root.setLevel(logging.INFO)
    for noisy in ("httpx", "huggingface_hub", "transformers", "uvicorn.access"):
        logging.getLogger(noisy).setLevel(logging.WARNING)
    log_dead_threads(logging.getLogger("lectern"))


def build_server(app, host: str, port: int):
    """uvicorn with this service's options. What is still open when it stops has 30 s to end: audio on its way to Zotero
    does, but the event streams of the apps would only use them up, so they are told."""
    import uvicorn

    class Server(uvicorn.Server):
        async def shutdown(self, sockets=None) -> None:
            app.state.studio.stopping = True
            await super().shutdown(sockets)

    return Server(uvicorn.Config(app, host=host, port=port, log_config=None, access_log=False,
                                 timeout_graceful_shutdown=30, workers=1))


def main() -> None:
    from .migrate import blocked_by_old_data

    if reason := blocked_by_old_data():   # never start beside unmigrated data (a second folder, a new token)
        sys.exit(reason)
    from .app import create_app
    from .config import LOG_DIR, load_settings

    configure_logging(LOG_DIR)
    settings = load_settings()
    host, port = settings.server["host"], int(settings.server["port"])
    if reason := bind_refusal(host, settings):
        sys.exit(reason)
    try:
        build_server(create_app(settings), host, port).run()
    except KeyboardInterrupt:   # Ctrl-C, run by hand: it has stopped properly
        pass


if __name__ == "__main__":
    main()
