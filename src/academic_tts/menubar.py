"""Menu bar control for academic-tts.

Shows whether a Drama 3 model is in memory (and how many GB), and lets you load or
unload it, choose how long it may sit idle before its memory is released, and start,
stop or restart the service. Runs as its own small process (no MLX, ~50 MB) and talks
to the service over its local API. Started at login by `local.academic-tts.menubar`.

  .venv/bin/academic-tts-menu -m academic_tts.menubar
"""

from __future__ import annotations

import signal
import threading
import time

import objc
from AppKit import (
    NSApplication,
    NSApplicationActivationPolicyAccessory,
    NSImage,
    NSMenu,
    NSMenuItem,
    NSPasteboard,
    NSPasteboardTypeString,
    NSStatusBar,
    NSVariableStatusItemLength,
    NSWorkspace,
)
from Foundation import NSURL, NSObject, NSTimer
from PyObjCTools import AppHelper

from . import cli
from .config import LOG_DIR

IDLE_CHOICES = [(300, "5 minutes"), (900, "15 minutes"), (1800, "30 minutes"),
                (3600, "1 hour"), (7200, "2 hours"), (0, "Never")]
REFRESH_S = 4.0


def _symbol(name: str) -> NSImage:
    image = NSImage.imageWithSystemSymbolName_accessibilityDescription_(name, "academic-tts")
    image.setTemplate_(True)
    return image


def _ago(seconds: float) -> str:
    if seconds < 90:
        return f"{seconds:.0f} s"
    if seconds < 5400:
        return f"{seconds / 60:.0f} min"
    return f"{seconds / 3600:.1f} h"


class Controller(NSObject):
    def init(self):
        self = objc.super(Controller, self).init()
        if self is None:
            return None
        self.action_note = None  # text shown while one of our own actions runs
        self.state = {"up": False}
        return self

    # ---- menu construction --------------------------------------------------------

    @objc.python_method
    def _item(self, title, action=None, enabled=True, tag=0):
        item = NSMenuItem.alloc().initWithTitle_action_keyEquivalent_(title, action, "")
        if action:
            item.setTarget_(self)
        item.setEnabled_(enabled)
        item.setTag_(tag)
        self.menu.addItem_(item)
        return item

    def applicationDidFinishLaunching_(self, _note):
        self.status_item = NSStatusBar.systemStatusBar().statusItemWithLength_(NSVariableStatusItemLength)
        self.status_item.button().setImage_(_symbol("waveform"))
        self.status_item.button().setToolTip_("academic-tts")
        self.menu = NSMenu.alloc().init()
        self.menu.setAutoenablesItems_(False)

        self.mi_status = self._item("academic-tts", enabled=False)
        self.mi_detail = self._item("", enabled=False)
        self.mi_policy = self._item("", enabled=False)
        self.menu.addItem_(NSMenuItem.separatorItem())
        self.mi_load = self._item("Load Drama 3 now", "load:")
        self.mi_unload = self._item("Unload now (free memory)", "unload:")
        idle_parent = self._item("Unload when idle for")
        self.idle_menu = NSMenu.alloc().init()
        self.idle_menu.setAutoenablesItems_(False)
        self.idle_items = []
        for seconds, label in IDLE_CHOICES:
            item = NSMenuItem.alloc().initWithTitle_action_keyEquivalent_(label, "setIdle:", "")
            item.setTarget_(self)
            item.setTag_(seconds)
            self.idle_menu.addItem_(item)
            self.idle_items.append(item)
        idle_parent.setSubmenu_(self.idle_menu)
        self.menu.addItem_(NSMenuItem.separatorItem())
        self.mi_start = self._item("Start service", "startService:")
        self.mi_restart = self._item("Restart service", "restartService:")
        self.mi_stop = self._item("Stop service (frees all memory)", "stopService:")
        self.menu.addItem_(NSMenuItem.separatorItem())
        self._item("Copy API key", "copyKey:")
        self._item("Open log", "openLog:")
        self.menu.addItem_(NSMenuItem.separatorItem())
        quit_item = self._item("Quit menu bar item", "quit:")
        quit_item.setToolTip_("Bring it back any time: open “Academic TTS” (Spotlight, Launchpad or ~/Applications). The service keeps running.")
        self.status_item.setMenu_(self.menu)

        self.refresh_(None)
        NSTimer.scheduledTimerWithTimeInterval_target_selector_userInfo_repeats_(REFRESH_S, self, "refresh:", None, True)

    # ---- polling ------------------------------------------------------------------

    def refresh_(self, _timer):
        threading.Thread(target=self._fetch, daemon=True).start()

    @objc.python_method
    def _fetch(self):
        code, _ = cli.api("GET", "/health", timeout=3)
        state = {"up": code == 200}
        if code == 200:
            code, status = cli.api("GET", "/admin/status", timeout=5)
            if code == 200 and isinstance(status, dict):
                state["status"] = status
        self.state = state
        self.performSelectorOnMainThread_withObject_waitUntilDone_("apply:", None, False)

    def apply_(self, _):
        state, button = self.state, self.status_item.button()
        up = state.get("up")
        status = state.get("status") or {}
        loaded = status.get("loaded_models") or {}
        busy = status.get("busy") or ""
        policy = (status.get("policy") or {}).get("drama3-bf16") or next(iter((status.get("policy") or {}).values()), {})

        if not up:
            button.setImage_(_symbol("speaker.slash"))
            button.setTitle_("")
            self.mi_status.setTitle_(self.action_note or "Service stopped — no memory in use")
            self.mi_detail.setTitle_("Start it here or with `atts start`")
            self.mi_policy.setTitle_("")
        elif busy.startswith("load:") or busy.startswith("warmup:"):
            button.setImage_(_symbol("hourglass"))
            button.setTitle_("")
            self.mi_status.setTitle_(f"Loading {busy.split(':', 1)[1]}… (about 15 s)")
            self.mi_detail.setTitle_("")
        elif loaded:
            gb = sum(m.get("resident_gb", 0) for m in loaded.values())
            generating = busy.startswith("synth:")
            button.setImage_(_symbol("waveform.circle.fill" if generating else "waveform"))
            button.setTitle_(f" {gb:.0f} GB")
            names = ", ".join(loaded)
            self.mi_status.setTitle_(f"In memory: {names} ({gb:.1f} GB)")
            model = next(iter(loaded.values()))
            if generating:
                self.mi_detail.setTitle_(f"Reading now · {status.get('queue_depth', 0)} sentence(s) queued")
            elif model.get("unloads_in_s") is not None:
                self.mi_detail.setTitle_(f"Idle {_ago(model['idle_s'])} · memory released in {_ago(model['unloads_in_s'])}")
            else:
                self.mi_detail.setTitle_(f"Idle {_ago(model['idle_s'])} · kept loaded (idle unload: never)")
        else:
            button.setImage_(_symbol("waveform"))
            button.setTitle_("")
            self.mi_status.setTitle_(self.action_note or "No model in memory")
            last = status.get("last_unload")
            if last:
                when = time.strftime("%H:%M", time.localtime(last["at"]))
                self.mi_detail.setTitle_(f"Released {when}: {last['reason']} · loads on next request")
            else:
                self.mi_detail.setTitle_("Loads automatically on the next speech request")
        button.setAppearsDisabled_(bool(up) and not loaded and not busy)

        idle_s = policy.get("idle_unload_s")
        pinned = policy.get("pinned")
        if up and idle_s is not None:
            self.mi_policy.setTitle_("Kept loaded (pinned)" if pinned else
                                     "Never unloaded when idle" if idle_s <= 0 else f"Unloads after {_ago(idle_s)} idle"
                                     + (" or under memory pressure" if status.get("release_under_pressure") else ""))
        for item in self.idle_items:
            item.setState_(1 if up and not pinned and idle_s is not None and int(idle_s) == item.tag() else 0)
            item.setEnabled_(bool(up))
        self.mi_load.setEnabled_(bool(up) and not busy)
        self.mi_unload.setEnabled_(bool(up) and bool(loaded) and not busy.startswith("synth:"))
        self.mi_start.setEnabled_(not up)
        self.mi_restart.setEnabled_(bool(up))
        self.mi_stop.setEnabled_(bool(up))

    # ---- actions ------------------------------------------------------------------

    @objc.python_method
    def _run(self, note, fn):
        """Run an action off the main thread, showing a note until it finishes."""
        self.action_note = note
        self.mi_status.setTitle_(note)

        def work():
            try:
                fn()
            finally:
                self.action_note = None
                self._fetch()

        threading.Thread(target=work, daemon=True).start()

    def load_(self, _sender):
        voice = cli._settings().server["default_voice"]
        self._run("Loading Drama 3…", lambda: cli.api("POST", "/admin/warmup", {"voice": voice}, timeout=600))

    def unload_(self, _sender):
        self._run("Releasing memory…", lambda: cli.api("POST", "/admin/unload", {}, timeout=120))

    def setIdle_(self, sender):
        seconds = int(sender.tag())

        def apply():
            keys = list(cli._settings().models)
            cli.persist_policy(keys, idle_unload_s=seconds, pinned=False, preload=False)
            cli.api("POST", "/admin/policy", {"idle_unload_s": seconds, "pinned": False})

        self._run("Saving idle setting…", apply)

    def startService_(self, _sender):
        self._run("Starting service…", lambda: cli.cmd_start(None))

    def restartService_(self, _sender):
        self._run("Restarting service…", lambda: cli.cmd_restart(None))

    def stopService_(self, _sender):
        self._run("Stopping service…", lambda: cli.cmd_stop(None))

    def copyKey_(self, _sender):
        token = cli._token() or ""
        board = NSPasteboard.generalPasteboard()
        board.clearContents()
        board.setString_forType_(token, NSPasteboardTypeString)

    def openLog_(self, _sender):
        NSWorkspace.sharedWorkspace().openURL_(NSURL.fileURLWithPath_(str(LOG_DIR / "academic-tts.log")))

    def quit_(self, _sender):
        NSApplication.sharedApplication().terminate_(None)


def main() -> None:
    app = NSApplication.sharedApplication()
    app.setActivationPolicy_(NSApplicationActivationPolicyAccessory)  # menu bar only, no Dock icon
    delegate = Controller.alloc().init()
    app.setDelegate_(delegate)
    # Activity Monitor's Quit (SIGTERM) means the same as the menu's Quit: a clean exit, which
    # launchd's KeepAlive (restart only on failure) leaves closed until the app is opened again.
    signal.signal(signal.SIGTERM, lambda *_: app.terminate_(None))
    AppHelper.runEventLoop(installInterrupt=False)


if __name__ == "__main__":
    main()
