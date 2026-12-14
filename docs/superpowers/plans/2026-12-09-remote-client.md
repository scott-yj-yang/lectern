# Lectern on a Second Mac — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The same Lectern app on the owner's MacBook uses the Mac Studio's service over Tailscale (browse, read along,
stream, tune, render) and keeps an offline library of downloaded books and chapter audio that reads and plays with no
connection.

**Architecture:** The service tells local from remote callers by their headers and admits remote callers to `/studio/*`
only with a second key (`remote.token`) from an allowed Tailscale login; endpoints that take or change Studio paths stay
local-only. The app gets a connection setting (This Mac | Another Mac) whose `APIClient` reads the remote key from a
private file, streams audio through an `AVAssetResourceLoaderDelegate` that turns playback into Range GETs, and keeps
downloads in a per-server offline store that the Read page falls back to. Delivered in four parts, one PR each.

**Tech Stack:** Python 3.12, FastAPI 0.165 / Starlette 1.10 (`FileResponse` answers Range), stdlib `secrets`, `hmac`,
`subprocess`, pytest. Swift 6.2, SwiftUI, macOS 26, AVFoundation, CryptoKit (SHA-256), Swift Testing. System tools:
`/usr/bin/ditto`, `/usr/bin/brctl`, `/usr/sbin/ioreg`.

**Spec:** `docs/superpowers/specs/2026-12-09-remote-client-design.md`. Read it, `CLAUDE.md` and `PROJECT.md` before
starting. The spec's "my call" notes are settled decisions; this plan argues from them.

## Global Constraints

- **Where:** worktree `/Users/scottyang/Developer/tts/.worktrees/remote-client`, branch `feature/remote-client`. Never
  commit to `master`. Push as you go. Each part ends by pointing `feature/remote-part<N>` at `HEAD` (boundary tasks).
- **Environment:** `uv sync --extra dev --frozen --offline` once in the worktree. Never `pip`. No new Python or Swift
  dependencies; no model, package or other downloads.
- **CLAUDE.md invariants hold.**
  - 1 Zotero first.
  - 2 One big model at a time.
  - 3 The book's words never change.
  - 4 is rewritten by Task 2 to the spec's words: "`/studio/*` is local, or remote through Tailscale Serve from an
    allowed login with the remote key; endpoints that take or change Studio paths stay local-only."
  - 5 Pinned and offline.
  - 6 Resumable jobs.
  - 7 `synth.py` mirrors mlx-audio.
  - Do not touch `src/lectern/runtime.py` or `src/lectern/studio/jobs.py` (download-triggered aligns keep today's
    priority).
- **Test first.** Write the failing test, watch it fail, implement, watch it pass. A step that pins behavior that already
  works says "Expected: PASS" instead.
- **Contract changes on both sides.** A new or changed `/studio` field or route needs all four:
  - a pytest API test;
  - the Swift model with lenient decoding (old data lacks new fields);
  - a decoding test with a JSON fixture in `apps/Lectern/Tests/LecternKitTests/Fixtures/`;
  - a line in `docs/AUDIOBOOKS.md`.
  Wire JSON is snake_case (`StudioJSON`); unknown enum values decode through `LenientStringEnum` fallbacks; lists
  decode with `lenientList`.
- **Errors** use `api_error(status, message, type_=…, code=…, param=…)` → `{"error": {"message", "type", "param",
  "code"}}`.
- **Logs** never contain book text, titles, file names or paths, Tailscale logins or keys: counts, ids, hashes and
  booleans only (`remote=True`). This applies to Python `log.*` and Swift `Logger`.
- **Permissions:** private files 0600, private directories 0700 (service and app, including `~/Downloads/Lectern/`).
- **Hermetic tests.** Tests may not touch any of these:
  - the live service on :8000;
  - LM Studio or its CLI;
  - the real Apple Books folder;
  - the real `~/Library/Application Support/lectern/api.token` or `remote.token`;
  - the real `~/Library/Application Support/Lectern/remote.key` or `Offline/`;
  - `brctl`, `ioreg` or the network.
  Use tmp paths, `StubServer` transports, the conftest fixtures and injected runners. `tests/test_hermetic.py` and the
  conftest tripwires must stay green.
- **Commits** are authored by the repository owner only: plain messages, no `Co-Authored-By` or other AI attribution.
- **Never** run `lectern restart`, `lectern menubar`, `lectern install`, `launchctl`, or anything that touches launchd;
  the controller deploys. The only app runs allowed are `apps/Lectern/.build/debug/Lectern --demo --snapshot DIR`.
- **Remote-detection rule (exact):** a request is remote when it carries `Tailscale-User-Login`, **or**
  `X-Forwarded-For`, **or** a `Host` that is not loopback (`127.0.0.1`, `localhost`, `[::1]`, any port). A missing
  `Host` counts as remote.
- **Auth rules:**
  - Remote `/studio/*` needs all of these:
    - a non-empty `allowed_tailscale_logins`;
    - a `Tailscale-User-Login` in it;
    - the remote key.
  - `api.token` on remote `/studio/*` → 403 `remote_key_required`.
  - Remote `/v1/*` and `/admin/*`: `api.token` or the remote key; a login outside a non-empty list → 403, as today.
  - Local requests are unchanged (`api.token` only).
- **Error codes (exact):** `remote_key_required`, `remote_not_configured`, `local_only`, `browse_off`.
- **Local-only for remote callers (403 `local_only`):**
  - `POST /studio/books` with `{path}`;
  - `PATCH /studio/settings` changing `output_dir`, `apple_books_dir` or `remote_browse`.
- **File locations (exact):**

| What | Where |
|---|---|
| Remote key on the Studio | `~/Library/Application Support/lectern/remote.token` (0600), config `[auth] remote_token_file` |
| Remote key on the client | `~/Library/Application Support/Lectern/remote.key` (file 0600, dir 0700); never UserDefaults, logs or URLs |
| Offline store | `~/Library/Application Support/Lectern/Offline/<server-key>/<book_id>/` (0700), `server-key` = hash of the service address |
| Uploads on the Studio | `<data>/uploads/` (0700; files 0600; removed after import) |
| Browse downloads | `~/Downloads/Lectern/` |
| Packaged app | `dist/Lectern-app.zip` |

- **Limits:**
  - Upload ≤ 300 MB (`MAX_UPLOAD_BYTES = 300 * 1024 * 1024`), `.epub`/`.pdf` only, name in `X-Filename`.
  - GPU: sampled only for remote callers (the local app reads IOKit itself), at most every 5 s, with
    `close_fds=False` so CPython can use `posix_spawn` instead of forking the ~100 GB service. The cost is unmeasured:
    a hypothesis to measure after deploy, not a claim.
- **Config keys:**
  - `[auth] remote_token_file = "~/Library/Application Support/lectern/remote.token"`;
  - `[studio] remote_browse = false`, settable only locally.
- **Fixed copy (verbatim):**
  - Connection: "This Mac", "Another Mac", "Change these on the Studio".
  - Book menu: "Browse on Studio", "Download for Offline", "Remove Download".
  - Chapters and Library: "Download All Rendered", "Downloaded", "Update available".
  - Offline: "Work Offline", "Needs the Studio".
  - Settings section: "Downloads".
  - The `remote_key_required` message: "This key is the Zotero key; paste the remote key from `lectern remote-key`."
- **Log assertions in pytest** check only records whose logger name starts with `lectern` (httpx logs request URLs
  at INFO): `"\n".join(r.getMessage() for r in caplog.records if r.name.startswith("lectern"))`.
- **Shared Swift test helpers** live in one file, `apps/Lectern/Tests/LecternKitTests/RemoteTestSupport.swift`. Task 5
  creates it; Tasks 18 and 19 add to it. `StubServer` stays in `APIClientTests.swift`. No suite declares its own copy of
  a helper or a second global with the same name.
- **Done means both suites green:** `uv run pytest -q` and `swift test --package-path apps/Lectern`.

## Review Focus

1. **A chapter re-rendered while it is streamed or downloaded.** The chapter route always serves the newest file, so the
   bytes could mix two renders and the timings could belong to the other one.
   - A stream that sees the length change reloads the chapter's reading and stream, and resumes at the same sentence.
   - A download that sees the length change, or the render `job_id` differ before and after, starts that chapter
     again. Its audio is staged under another name, so the stored copy never mixes audio or timings.
   - Tested in Task 12 (`aFileReplacedMidStreamIsReported`), Task 13 (`aStreamWhoseFileIsReplacedReportsTheChange`),
     Task 14 (`aChapterReRenderedWhileStreamingResumesAtTheSameSentence`) and Task 19
     (`aRenderFinishingMidDownloadIsNotMixed`).
2. **A rotated remote key.** The old key fails at its very next request, even after a rewrite within the same second.
   The app then says the remote key was refused (with the `lectern remote-key --show` hint), never the api.token
   message. Tested in Task 1 (`test_key_file_follows_a_rotation_within_the_same_second`), Task 2
   (`test_a_rotated_key_stops_working_at_the_next_request`) and Task 6 (`aRemote401IsABadRemoteKeyAndALocal401IsTheAPIToken`).
3. **Host headers in the wild:**
   - `LOCALHOST:8000` and `[::1]:8000` are local.
   - `localhost.`, `127.0.0.1.nip.io`, a bare `::1`, a missing Host, and a loopback Host with `X-Forwarded-For` are
     remote.
   - None of them reaches `/studio` without the remote key. Tested in Task 1 (`test_remote_detection`).
4. **Odd uploads.**
   - Names: non-ASCII, `../../x.epub`, a hidden `.epub`, no extension.
   - Bodies: a broken EPUB, one over the limit with or without `Content-Length`.
   - Each gets a clear 4xx, nothing outside `uploads/` is ever written, and `uploads/` is empty afterwards. Tested in
     Task 4.
5. **Offline changes meeting a changed Studio.**
   - An item deleted on the Studio while offline (404) drops its change.
   - One changed later on the Studio comes back `stale` and the Studio's record wins.
   - A connection lost mid-flush keeps the unsent changes in order.
   - A flush never loops. Tested in Task 22.

---

# Part 1 — Remote access (spec §1, §2, §7; upload import; iCloud download on the Studio; `gpu_percent`; docs)

### Task 1: Remote detection and the remote key (service)

**Files:**
- Create: `src/lectern/remote.py`
- Modify: `src/lectern/config.py`: `DEFAULT_REMOTE_TOKEN_FILE` and the `Settings.remote_token_file` property, next to
  `token_file`.
- Modify: `config/lectern.toml` `[auth]`: `remote_token_file = "~/Library/Application Support/lectern/remote.token"`
  with the comment "key for the Lectern app on your other Macs (`lectern remote-key`)".
- Modify: `src/lectern/cli.py`:
  - `tailscale_address`;
  - `cmd_remote_key`;
  - the `remote-key` parser with `--show` and `--rotate`;
  - a usage line in the module docstring.
- Modify: `tests/conftest.py`:
  - `REMOTE_KEY = "remote-key-456"`;
  - the `settings` fixture adds `remote_token_file = "{tmp_path / "remote.token"}"` to `[auth]` in `local.toml` and
    writes `REMOTE_KEY` there (0600).
- Modify: `src/lectern/server.py`: `bind_refusal`, called by `main()` in place of today's inline check.
- Modify: `tests/test_hermetic.py`
- Create: `tests/test_remote.py`
- Modify: `docs/TAILSCALE.md`: a new section "The Studio from another Mac". It covers:
  - `lectern remote-key` (create, `--show`, `--rotate`);
  - while a remote key exists the service binds only to loopback, even with `LECTERN_ALLOW_NONLOCAL=1`;
  - the allow-list is required (empty means remote Studio access is off);
  - tagged devices are refused.

**Interfaces:**
- Produces, in `lectern.remote`:
  - `LOOPBACK_HOSTS: frozenset[str] = frozenset({"127.0.0.1", "localhost", "[::1]"})`.
  - `host_name(host: str) -> str`: lowercase, port stripped. A bracketed IPv6 keeps its brackets; the bracket rule
    applies only when the value starts with `[`, else everything before the first `:` is kept.
  - `is_remote(headers: Mapping[str, str]) -> bool`: the remote-detection rule. Starlette `Headers` are
    case-insensitive.
  - `class KeyFile(path: Path)`:
    - `.value() -> str | None`: stats the file on every call and re-reads it when `(st_ino, st_mtime_ns, st_size)`
      changed; `None` when the file is missing, empty or unreadable.
    - `.matches(supplied: str) -> bool`: `hmac.compare_digest(supplied.encode(), key.encode())` on bytes, so a
      non-ASCII key never raises (a `str` compare raises `TypeError`, which would be a 500); False when there is no
      key.
  - `write_key(path: Path) -> str`:
    - the key is `secrets.token_urlsafe(32)`;
    - the parent is created with mode 0700;
    - the file is written through `mkstemp` in the parent, then `chmod 0600`, then `os.replace` (a new inode each
      time);
    - returns the key.
- Produces `lectern.server.bind_refusal(host: str, settings: Settings) -> str | None`:
  - `None` for a loopback host (`LOOPBACK`);
  - today's message when `env("ALLOW_NONLOCAL") != "1"`;
  - when `settings.remote_token_file` exists, a non-loopback bind is refused even with `LECTERN_ALLOW_NONLOCAL=1`:
    "refusing to bind to <host>: a remote key exists (`lectern remote-key`), so other Macs reach the Studio only
    through Tailscale Serve; bind to 127.0.0.1". The message names no path.
  - `main()` does `if reason := bind_refusal(host, settings): sys.exit(reason)`.
- Produces:
  - `Settings.remote_token_file -> Path`: `expand_path(self.auth.get("remote_token_file", DEFAULT_REMOTE_TOKEN_FILE))`.
  - `cli.tailscale_address(run=subprocess.run) -> str | None`: `https://` plus `Self.DNSName` without its trailing dot,
    from `TAILSCALE status --json`; `None` on any failure.
  - `cli.cmd_remote_key(a) -> int`. Copy:
    - When it creates a key, it prints:
      - "Remote key (shown once; `lectern remote-key --show` prints it again):";
      - the key on its own indented line;
      - "Studio address: <address>", or "Studio address: unknown (Tailscale isn't running; see docs/TAILSCALE.md)";
      - "On the other Mac: Lectern › Settings › Connection › Another Mac; paste both."
    - When a key exists, it prints "A remote key already exists: `lectern remote-key --show` prints it, `--rotate`
      replaces it." and does not print the key.
    - `--rotate` writes a new key and prints "New remote key (the old one stops working at its next request):", the
      key and the address.
    - `--show` writes the key with no trailing newline unless stdout is a tty, like `cmd_token`. With no key it prints
      "No remote key yet: run `lectern remote-key`." and returns 1.

- [ ] **Step 1: Write the failing tests**

```python
# tests/test_remote.py
import pytest
from starlette.datastructures import Headers
from lectern.remote import KeyFile, is_remote, write_key

@pytest.mark.parametrize("headers,remote", [
    ({"host": "127.0.0.1:8000"}, False), ({"host": "127.0.0.1"}, False), ({"host": "LOCALHOST:8000"}, False),
    ({"host": "[::1]:8000"}, False), ({"host": "[::1]"}, False),
    ({"host": "studio.tail1234.ts.net"}, True), ({"host": "100.101.102.103:8000"}, True),
    ({"host": "localhost."}, True), ({"host": "127.0.0.1.nip.io"}, True), ({"host": "::1"}, True), ({}, True),
    ({"host": "127.0.0.1:8000", "x-forwarded-for": "100.64.0.7"}, True),
    ({"host": "127.0.0.1:8000", "tailscale-user-login": "owner@example.com"}, True),
])
def test_remote_detection(headers, remote):
    assert is_remote(Headers(headers=headers)) is remote

def test_key_file_follows_a_rotation_within_the_same_second(tmp_path):
    path = tmp_path / "keys" / "remote.token"
    keys = KeyFile(path)
    assert keys.value() is None and not keys.matches("anything")
    first = write_key(path)
    assert keys.value() == first and keys.matches(first) and len(first) >= 43
    second = write_key(path)                          # same second, new inode: read again
    assert second != first and keys.value() == second and not keys.matches(first)
    assert path.stat().st_mode & 0o777 == 0o600 and path.parent.stat().st_mode & 0o777 == 0o700
    path.unlink()
    assert keys.value() is None

@pytest.fixture
def key_cli(settings, tmp_path, monkeypatch):
    from lectern import cli
    settings.auth["remote_token_file"] = str(tmp_path / "keys" / "remote.token")
    monkeypatch.setattr(cli, "_settings", lambda: settings)
    monkeypatch.setattr(cli, "tailscale_address", lambda: "https://studio.example.ts.net")
    return cli, settings.remote_token_file

def test_remote_key_is_created_once_and_printed_with_the_address(key_cli, capsys):
    cli, path = key_cli
    assert cli.main(["remote-key"]) == 0
    out, key = capsys.readouterr().out, path.read_text().strip()
    assert key in out and "https://studio.example.ts.net" in out and path.stat().st_mode & 0o777 == 0o600
    assert cli.main(["remote-key"]) == 0
    again = capsys.readouterr().out
    assert key not in again and "--show" in again and path.read_text().strip() == key

def test_rotate_replaces_and_show_prints(key_cli, capsys):
    cli, path = key_cli
    cli.main(["remote-key"]); old = path.read_text().strip(); capsys.readouterr()
    assert cli.main(["remote-key", "--rotate"]) == 0
    new = path.read_text().strip()
    assert new != old and new in capsys.readouterr().out
    assert cli.main(["remote-key", "--show"]) == 0 and capsys.readouterr().out == new   # piped: no newline

def test_show_without_a_key_says_how_to_make_one(key_cli, capsys):
    cli, _ = key_cli
    assert cli.main(["remote-key", "--show"]) == 1 and "lectern remote-key" in capsys.readouterr().out

def test_tailscale_address_reads_the_magicdns_name():
    from lectern import cli
    class R: stdout = '{"Self": {"DNSName": "mac-studio.tail1234.ts.net."}}'
    assert cli.tailscale_address(run=lambda *a, **k: R()) == "https://mac-studio.tail1234.ts.net"
    assert cli.tailscale_address(run=lambda *a, **k: (_ for _ in ()).throw(OSError())) is None

def test_a_non_ascii_key_is_refused_not_an_error(tmp_path):
    keys = KeyFile(tmp_path / "remote.token"); write_key(tmp_path / "remote.token")
    assert keys.matches("clé-ключ") is False

def test_no_lan_bind_while_a_remote_key_exists(settings, monkeypatch):
    from lectern.server import bind_refusal
    monkeypatch.setenv("LECTERN_ALLOW_NONLOCAL", "1")
    assert "remote key" in bind_refusal("0.0.0.0", settings)
    assert bind_refusal("127.0.0.1", settings) is None
    settings.remote_token_file.unlink()
    assert bind_refusal("0.0.0.0", settings) is None                 # the old opt-in still works without a key
    monkeypatch.delenv("LECTERN_ALLOW_NONLOCAL")
    assert "Tailscale Serve" in bind_refusal("0.0.0.0", settings)
```

```python
# tests/test_hermetic.py
def test_tests_never_touch_the_real_key_files(settings, tmp_path):
    for path in (settings.token_file, settings.remote_token_file):
        assert path.is_relative_to(tmp_path)
```

- [ ] **Step 2: Run them to see them fail**

Run: `uv run pytest tests/test_remote.py tests/test_hermetic.py -q`
Expected: FAIL (`ModuleNotFoundError: lectern.remote`, no `remote-key` command, no `remote_token_file`).

- [ ] **Step 3: Implement** `remote.py`, the config property and key, `bind_refusal`, and the CLI command as in
  Interfaces; then write the TAILSCALE.md section.

- [ ] **Step 4: Run them to see them pass**

Run: `uv run pytest tests/test_remote.py tests/test_hermetic.py -q` → PASS. Then `uv run pytest -q` → all pass.

- [ ] **Step 5: Commit**

```bash
git add src/lectern/remote.py src/lectern/config.py src/lectern/server.py config/lectern.toml src/lectern/cli.py tests docs/TAILSCALE.md
git commit -m "Service: tell remote callers from local ones; lectern remote-key; no LAN bind while a key exists"
```

---

### Task 2: Auth rules — who may call what

**Files:**
- Modify: `src/lectern/app.py`:
  - `authorize` (L178-191);
  - a new `authorize_studio` and `refuse` helper;
  - `remote_key = KeyFile(settings.remote_token_file)` next to `token`;
  - `build_router(studio, authorize_studio, APIError, started)`.
- Modify: `src/lectern/studio/api.py`:
  - delete `this_mac_only` and its router dependency (`APIRouter(prefix="/studio", dependencies=[Depends(authorize)])`);
  - add `LOCAL_ONLY_SETTINGS = ("output_dir", "apple_books_dir")` and a `local_only(request)` check, used in
    `import_book` and `patch_settings` (`patch_settings` gains a `request: Request` parameter);
  - `patch_settings` drops a folder key whose value equals the current one before it validates (see Interfaces);
  - the module docstring names both keys.
- Modify: `tests/conftest.py`:
  - `remote_headers(...)`;
  - the `client` fixture's `TestClient(create_app(settings), base_url="http://127.0.0.1:8000")`, so the test Host is
    loopback (TestClient's default `testserver` would be remote).
- Modify: `tests/studio/test_api_studio.py`:
  - the `api` fixture uses the same `base_url`;
  - `test_studio_refuses_tailnet_requests` asserts code `remote_key_required`.
- Create: `tests/studio/test_api_remote_auth.py` (inside `tests/studio/`, the only test package, so it can import the `api` fixture)
- Modify: `CLAUDE.md` invariant 4 to: "**Privacy.** Logs never contain text (hashes only). `/studio/*` is local, or
  remote through Tailscale Serve from an allowed login with the remote key; endpoints that take or change Studio paths
  stay local-only. The Studio writes only under `$HOME`. Private files are 0600, dirs 0700. Never commit
  `config/local.toml`, tokens, personal voice recordings, books or audio outputs."

**Interfaces:**
- Consumes: Task 1's `is_remote`, `KeyFile`, `REMOTE_KEY`, `Settings.remote_token_file`.
- Produces:
  - `tests/conftest.py: remote_headers(key: str | None = REMOTE_KEY, *, via: str = "serve", login: str =
    "owner@example.com") -> dict[str, str]`. The headers per `via`:
    - `"serve"`: `Tailscale-User-Login: login`, `X-Forwarded-For: 100.64.0.7` and `Host: studio.example.ts.net`, as
      Tailscale Serve sends them;
    - `"forwarded"`: only `X-Forwarded-For`;
    - `"host"`: only that Host.
    - Always `Authorization: Bearer <key>`, or `""` when `key is None`.
  - `authorize_studio(request)` for `/studio/*`; `authorize(request)` for `/v1/*` and `/admin/*`.
  - `local_only(request)` inside `build_router` raises 403 `local_only` when `is_remote(request.headers)`. It runs
    **first**, before anything that could tell a remote caller something about the Studio's disk:
    - `import_book` calls it before it looks at the path at all (no `exists()`), so a remote caller learns nothing
      about which paths exist;
    - `patch_settings` calls it before the folder checks and before `settings.studio.update`, when any key in
      `LOCAL_ONLY_SETTINGS` has a non-None value in the body that differs from `settings.studio.get(key)`. A key that
      is absent, None or equal to the current value is not a change: the app sends its whole settings form back, and
      a partial remote PATCH (say `{"batch_holdoff_s": 5}`) must pass.
  - Then `patch_settings` removes `output_dir` and `apple_books_dir` from `changes` when their value equals
    `settings.studio.get(key)`, before the "inside your home folder" checks. Without this, the whole form fails with 400
    whenever the current folders are outside `$HOME`, as the test fixtures' folders under `/var/folders` are.
  - Every refusal logs `log.warning("auth refused: remote=%s status=%d code=%s", remote, status, code)`. The existing
    `"refused tailnet user %s"` line (it logged the login) goes.
- Refusals (check in this order for remote `/studio/*`; `type_="permission_error"` for 403s):

| Case | Status, code | Message |
|---|---|---|
| allow-list empty | 403 `remote_not_configured` | "Remote access to the Studio is off: add your Tailscale login to [auth] allowed_tailscale_logins on the Studio." |
| no `Tailscale-User-Login` | 403 `remote_not_configured` | "Remote access to the Studio works only through Tailscale Serve from your own (untagged) device." |
| login not in the list | 403, no code | today's "This tailnet identity is not allowed to use this server." |
| no remote key on the Studio | 403 `remote_not_configured` | "The Studio has no remote key yet: run `lectern remote-key` on the Studio." |
| remote key | allowed | |
| `api.token` | 403 `remote_key_required` | "This is the Zotero key; the Studio needs the remote key from `lectern remote-key`." |
| anything else | 401, no code | today's message and `WWW-Authenticate: Bearer` |
| `local_only` | 403 `local_only` | "Only the Studio itself can do this." |

- [ ] **Step 1: Write the failing tests**

```python
# tests/studio/test_api_remote_auth.py
import logging
import pytest
from conftest import REMOTE_KEY, TOKEN, remote_headers
from lectern.remote import write_key
from .conftest import make_epub
from .test_api_studio import api  # noqa: F401

STUDIO, V1, ADMIN = "/studio/status", "/v1/models", "/admin/whoami"
OWNER = ["owner@example.com"]

def call(c, path, headers):
    r = c.get(path, headers=headers)
    return r.status_code, (r.json().get("error") or {}).get("code") if r.status_code >= 400 else None

def local(key):
    return {"Authorization": f"Bearer {key}" if key else ""}

ROWS = [  # (headers, allow-list, [/studio/status, /v1/models, /admin/whoami])
    (local(TOKEN), OWNER, [(200, None)] * 3),
    (local(REMOTE_KEY), OWNER, [(401, None)] * 3),
    (local(None), OWNER, [(401, None)] * 3),
    (remote_headers(REMOTE_KEY), OWNER, [(200, None)] * 3),
    (remote_headers(TOKEN), OWNER, [(403, "remote_key_required"), (200, None), (200, None)]),
    (remote_headers(None), OWNER, [(401, None)] * 3),
    (remote_headers(REMOTE_KEY, login="Owner@Example.com"), OWNER, [(200, None)] * 3),
    (remote_headers(REMOTE_KEY, login="intruder@example.com"), OWNER, [(403, None)] * 3),
    (remote_headers(REMOTE_KEY), [], [(403, "remote_not_configured"), (200, None), (200, None)]),
    (remote_headers(REMOTE_KEY, via="forwarded"), OWNER, [(403, "remote_not_configured"), (200, None), (200, None)]),
    (remote_headers(REMOTE_KEY, via="host"), OWNER, [(403, "remote_not_configured"), (200, None), (200, None)]),
    (remote_headers(TOKEN, via="host"), OWNER, [(403, "remote_not_configured"), (200, None), (200, None)]),
]

@pytest.mark.parametrize("headers,allow,expect", ROWS)
def test_auth_matrix(api, headers, allow, expect):
    c, _ = api
    c.app.state.settings.auth["allowed_tailscale_logins"] = allow
    assert [call(c, p, headers) for p in (STUDIO, V1, ADMIN)] == expect

def test_no_remote_key_on_the_studio_means_not_configured(api, settings):
    c, _ = api
    settings.remote_token_file.unlink()
    assert call(c, STUDIO, remote_headers(REMOTE_KEY)) == (403, "remote_not_configured")

def test_a_rotated_key_stops_working_at_the_next_request(api, settings):
    c, _ = api
    assert call(c, STUDIO, remote_headers(REMOTE_KEY)) == (200, None)
    new = write_key(settings.remote_token_file)
    assert call(c, STUDIO, remote_headers(REMOTE_KEY)) == (401, None)
    assert call(c, STUDIO, remote_headers(new)) == (200, None)

def test_remote_callers_cannot_import_by_path(api):
    c, tmp_path = api
    path = str(make_epub(tmp_path, [("C", ["One. Two."])]))
    r = c.post("/studio/books", json={"path": path}, headers=remote_headers())
    assert (r.status_code, r.json()["error"]["code"]) == (403, "local_only")
    assert c.post("/studio/books", json={"path": path}).status_code == 200

def test_local_only_answers_before_looking_at_the_disk(api):
    c, _ = api
    for path in ("/nonexistent/x.epub", "/etc/hosts"):                  # no oracle for which paths exist
        r = c.post("/studio/books", json={"path": path}, headers=remote_headers())
        assert (r.status_code, r.json()["error"]["code"]) == (403, "local_only")
    r = c.patch("/studio/settings", json={"output_dir": "/private/elsewhere"}, headers=remote_headers())
    assert (r.status_code, r.json()["error"]["code"]) == (403, "local_only")   # not the 400 "inside your home folder"
    assert c.patch("/studio/settings", json={"batch_holdoff_s": 5}, headers=remote_headers()).status_code == 200

def test_remote_callers_cannot_change_the_studios_folders(api):
    c, _ = api
    current = c.get("/studio/settings").json()
    r = c.patch("/studio/settings", json={**current, "batch_holdoff_s": 30}, headers=remote_headers())
    assert r.status_code == 200 and r.json()["batch_holdoff_s"] == 30       # the whole form, folders unchanged
    assert c.patch("/studio/settings", json={**current, "batch_holdoff_s": 20}).status_code == 200   # same, locally
    # (the fixture's folders are under /var/folders, outside $HOME: unchanged folders must skip the home check)
    for key, value in (("output_dir", "~/Elsewhere"), ("apple_books_dir", "~/Books2")):
        r = c.patch("/studio/settings", json={key: value}, headers=remote_headers())
        assert (r.status_code, r.json()["error"]["code"]) == (403, "local_only")
    assert c.patch("/studio/settings", json={"output_dir": "~/Elsewhere"}).status_code == 200

def test_auth_logs_carry_no_login_or_key(api, caplog):
    c, _ = api
    caplog.set_level(logging.DEBUG)
    for h in (remote_headers(REMOTE_KEY), remote_headers(TOKEN), remote_headers("wrong-key-789"),
              remote_headers(REMOTE_KEY, login="intruder@example.com")):
        c.get(STUDIO, headers=h)
    ours = "\n".join(r.getMessage() for r in caplog.records if r.name.startswith("lectern"))
    assert "remote=True" in ours
    for secret in ("owner@example.com", "intruder@example.com", REMOTE_KEY, TOKEN, "wrong-key-789"):
        assert secret not in ours
```

- [ ] **Step 2: Run them to see them fail**

Run: `uv run pytest tests/studio/test_api_remote_auth.py -q`
Expected: FAIL. Every remote `/studio` row is 403 without a code (today's `this_mac_only`), and the local rows send
Host `testserver` until the fixture changes.

- [ ] **Step 3: Implement** the authorizers, `refuse`, `local_only` and the fixture changes as specified; then rewrite
  CLAUDE.md invariant 4.

- [ ] **Step 4: Run to see them pass**

Run: `uv run pytest tests/studio/test_api_remote_auth.py tests/test_api.py tests/studio/test_api_studio.py -q` → PASS. Then
`uv run pytest -q` → all pass.

- [ ] **Step 5: Commit**

```bash
git add src/lectern/app.py src/lectern/studio/api.py tests CLAUDE.md
git commit -m "Service: remote key for /studio from allowed Tailscale logins; path changes stay local-only"
```

---

### Task 3: Status says who is calling and how busy the GPU is (both sides)

**Files:**
- Create: `src/lectern/gpu.py`
- Modify: `src/lectern/app.py` `_build_studio`: `services.gpu = overrides.get("gpu") or GPUSampler()`.
- Modify: `src/lectern/studio/api.py`:
  - `status_payload(caller: str) -> dict` adds `"caller"` and `"gpu_percent"`: `services.gpu.percent()` only when
    `caller == "remote"`, else `None` without sampling (the app on the Studio reads IOKit itself);
  - `GET /status` and each `/events` stream pass `"remote" if is_remote(request.headers) else "local"`.
- Modify: `tests/conftest.py` `_NoLMStudioPopen`: also refuse an executable named `ioreg`, with "tests must not read the
  GPU (inject a runner)".
- Create: `tests/test_gpu.py`
- Modify: `tests/studio/test_api_studio.py`: `test_status_shape` expects the two new keys, plus the new test below.
- Modify: `tests/test_hermetic.py`
- Modify: `apps/Lectern/Sources/LecternKit/Models.swift`:
  - `public enum CallerKind: String, LenientStringEnum { case local, remote, unknown }` (fallback `.unknown`);
  - `StudioStatus.caller: CallerKind?` and `StudioStatus.gpuPercent: Double?`, decoded leniently;
  - the memberwise `init` gains `caller: CallerKind? = nil, gpuPercent: Double? = nil` at the end.
- Create: `apps/Lectern/Tests/LecternKitTests/Fixtures/status_remote.json` (`status_idle.json` plus
  `"caller": "remote", "gpu_percent": 87.5`).
- Modify: `apps/Lectern/Tests/LecternKitTests/DecodingTests.swift`
- Modify: `docs/AUDIOBOOKS.md`: a line under the API describing `caller` and `gpu_percent`.

**Interfaces:**
- Produces, in `lectern.gpu`:
  - `IOREG_ARGS = ["/usr/sbin/ioreg", "-r", "-d", "1", "-c", "IOAccelerator"]`.
  - `parse_utilization(output: bytes) -> float | None`: the largest `"Device Utilization %"=N` in the output, clamped
    to 0…100. The regex is `rb'"Device Utilization %"\s*=\s*(\d+(?:\.\d+)?)'`.
  - `class GPUSampler(run=subprocess.run, interval: float = 5.0, clock=time.monotonic)` with `.percent() -> float |
    None`:
    - the constructor does nothing else: no process runs until a remote caller asks;
    - it runs `run(IOREG_ARGS, capture_output=True, timeout=5, close_fds=False)` when the cached value is older than
      `interval`, else answers from the cache. `close_fds=False` lets CPython use `posix_spawn` rather than
      `fork`+`exec` of a service holding ~100 GB of model memory.
    - `None` when `run` raises (`OSError` or `subprocess.SubprocessError`) or prints no value.
  - **Cost:** unmeasured. Hypothesis: one `ioreg` every 5 s while a remote app is connected costs too little to slow
    rendering or Zotero. The test is to run `bench/priority_test.py` after deploy, with and without a remote app
    connected. Until then the docs make no claim about it.
- Produces, on the wire: `GET /studio/status` and SSE `status` events gain `"caller": "local" | "remote"` and
  `"gpu_percent": float | null` (always null for local callers).
- Produces, in Swift: `StudioStatus.caller`, `StudioStatus.gpuPercent`.

- [ ] **Step 1: Write the failing tests**

```python
# tests/test_gpu.py
from lectern.gpu import GPUSampler, parse_utilization

IOREG = (b'+-o AGXAcceleratorG15X  <class AGXAcceleratorG15X>\n'
         b'  | "PerformanceStatistics" = {"Device Utilization %"=12,"Renderer Utilization %"=3}\n'
         b'+-o AGXAccelerator2  <class AGX>\n  | "PerformanceStatistics" = {"Device Utilization %"=87}\n')

def test_parse_utilization_reads_the_busiest_accelerator():
    assert parse_utilization(IOREG) == 87.0 and parse_utilization(b"nothing here") is None

def test_sampler_reads_at_most_every_five_seconds_without_forking():
    calls, now = [], [0.0]
    class R: stdout = IOREG
    sampler = GPUSampler(run=lambda *a, **k: calls.append((a, k)) or R(), clock=lambda: now[0])
    assert calls == []                                                  # nothing runs until asked
    assert sampler.percent() == 87.0; now[0] = 4.9; sampler.percent()
    assert len(calls) == 1 and calls[0][1]["close_fds"] is False
    now[0] = 5.1; sampler.percent()
    assert len(calls) == 2

def test_sampler_survives_a_failing_ioreg():
    def boom(*a, **k): raise OSError("no ioreg")
    assert GPUSampler(run=boom).percent() is None
```

```python
# tests/studio/test_api_studio.py (new test; test_status_shape adds "caller", "gpu_percent" to the key set)
def test_status_says_who_calls_and_how_busy_the_gpu_is(api):
    from conftest import remote_headers
    c, _ = api
    asked = []
    c.app.state.studio.gpu = type("G", (), {"percent": lambda self: asked.append(1) or 42.0})()
    st = c.get("/studio/status").json()
    assert (st["caller"], st["gpu_percent"], asked) == ("local", None, [])     # local callers never sample
    remote = c.get("/studio/status", headers=remote_headers()).json()
    assert (remote["caller"], remote["gpu_percent"], len(asked)) == ("remote", 42.0, 1)
    with c.stream("GET", "/studio/events?limit=1", headers=remote_headers()) as r:
        data = [line for line in r.iter_lines() if line.startswith("data: ")][0]
    assert json.loads(data[6:])["caller"] == "remote"
```

```python
# tests/test_hermetic.py
def test_reading_the_gpu_is_refused():
    with pytest.raises(PermissionError, match="GPU"):
        subprocess.run(["/usr/sbin/ioreg", "-r", "-d", "1", "-c", "IOAccelerator"], capture_output=True)
```

```swift
// DecodingTests.swift
@Test func remoteStatusSaysWhoIsCallingAndTheGPU() throws {
    let s = try decodeFixture(StudioStatus.self, "status_remote")
    #expect(s.caller == .remote && s.gpuPercent == 87.5)
    let old = try decodeFixture(StudioStatus.self, "status_idle")
    #expect(old.caller == nil && old.gpuPercent == nil)
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `uv run pytest tests/test_gpu.py tests/test_hermetic.py tests/studio/test_api_studio.py -q` and
`swift test --package-path apps/Lectern --filter DecodingTests`
Expected: FAIL. There is no `lectern.gpu` and no `caller` key; Swift doesn't compile (`caller` unknown).

- [ ] **Step 3: Implement** the sampler, the payload, the tripwire and the Swift fields; add the AUDIOBOOKS.md line.

- [ ] **Step 4: Run the same commands to see them pass**, then both full suites.

- [ ] **Step 5: Commit**

```bash
git add src/lectern/gpu.py src/lectern/app.py src/lectern/studio/api.py tests apps/Lectern docs/AUDIOBOOKS.md
git commit -m "Status: caller (local or remote) and gpu_percent from ioreg"
```

---

### Task 4: Remote forms of import (service) — upload, and iCloud download on the Studio

**Files:**
- Create: `src/lectern/studio/uploads.py`
- Modify: `src/lectern/studio/api.py`: `POST /books/upload`, declared before the `/books/{book_id}` routes.
- Modify: `src/lectern/studio/discover.py`:
  - `BRCTL = "/usr/bin/brctl"`;
  - `request_icloud_download`;
  - a `downloader` argument and attribute on `Discovery`;
  - `Discovery.request_download`.
- Modify: `src/lectern/studio/library_api.py`: `POST /discovered/{entry_id}/download`.
- Modify: `tests/conftest.py` `_NoLMStudioPopen`: also refuse `brctl`, with "tests must not ask iCloud to download".
- Create: `tests/studio/test_api_uploads.py`
- Modify: `tests/studio/test_api_library.py`, `tests/studio/test_discover.py`, `tests/test_hermetic.py`
- Modify: `docs/AUDIOBOOKS.md`: API lines for both routes and the 300 MB limit.

**Interfaces:**
- Produces, in `lectern.studio.uploads`:
  - `MAX_UPLOAD_BYTES = 300 * 1024 * 1024` and `SUFFIXES = (".epub", ".pdf")`.
  - `class UploadError(ValueError)` with `.status: int` and `.code: str`.
  - `upload_name(header: str | None) -> str`:
    - percent-decodes (`urllib.parse.unquote`), turns `\` into `/` and keeps the last part (basename);
    - refuses an empty name, a hidden name, a name with a NUL or any control character (`ord(c) < 32` or `127`,
      after decoding), a name over 255 bytes, and any suffix other than `.epub`/`.pdf` (case-insensitive);
    - each refusal is `UploadError(400, code="invalid_upload")`, message "Send an EPUB or PDF file, named in
      X-Filename.".
  - `async save_upload(chunks: AsyncIterator[bytes], folder: Path, name: str, limit: int | None = None) -> Path`:
    - `limit` None means `MAX_UPLOAD_BYTES`, read at call time;
    - creates `folder` with mode 0700 and a `tempfile.mkdtemp(dir=folder)` directory (0700);
    - opens `<that>/<name>` with `os.open(…, O_WRONLY | O_CREAT | O_EXCL, 0o600)` and streams the chunks into it;
    - past `limit` it removes the temp directory and raises `UploadError(413, code="upload_too_large")`, message
      "The file is larger than 300 MB, the most the Studio accepts.".
- Produces the route `POST /studio/books/upload` (local and remote callers):
  - The request is a raw body plus the `X-Filename` header.
  - It answers 413 at once when `Content-Length` exceeds the limit.
  - It saves the file under `store.path("uploads")`, imports it with `asyncio.to_thread(store.import_book, path)`, and
    removes the temp directory in `finally`.
  - Any `Exception` from the import → 422 with code `import_failed` and "The Studio couldn't read this book."
    (`IngestError` keeps its own message, as in `POST /books`). It logs only the exception's type name, like
    `library_api.py`'s scan route: `log.warning("upload import failed: %s", type(exc).__name__)`, never the message,
    which could carry a title or a path.
  - The answer is `book_json(book)`.
  - It logs `log.info("upload: %d bytes -> book %s", size, book.id)`, never the name.
- Produces, in `lectern.studio.discover`:
  - `request_icloud_download(path: Path, run=subprocess.run) -> bool`: runs `[BRCTL, "download", str(path)]`
    (capture_output, `timeout=30`) and answers `returncode == 0`; False on `OSError` or `SubprocessError`. It only asks:
    it never writes the folder.
  - `Discovery.__init__(store, settings, library=None, downloader=request_icloud_download)`.
  - `Discovery.request_download(entry_id) -> bool`: `self.downloader(self.path_of(entry_id))`, logging only the id
    and the boolean.
- Produces the route `POST /studio/discovered/{entry_id}/download`:
  - an unknown entry → 404;
  - an entry whose availability is not `in_icloud`, and whose path is not dataless (`ingest.is_dataless`), answers
    `{"requested": false}`;
  - otherwise it calls `request_download` in a thread: True → `{"requested": true}`; False → 409 with
    `code="download_refused"` and "macOS on the Studio didn't start downloading this book from iCloud. Open it once in
    Books on the Studio, then try again.".

- [ ] **Step 1: Write the failing tests**

```python
# tests/studio/test_api_uploads.py
import logging
from urllib.parse import quote
import pytest
from conftest import remote_headers
from lectern.studio import uploads
from .conftest import make_epub
from .test_api_studio import api  # noqa: F401

def uploads_dir(tmp_path):
    return tmp_path / "studio" / "uploads"

def test_upload_imports_the_book_and_leaves_nothing_behind(api):
    c, tmp_path = api
    data = make_epub(tmp_path, [("Chapter 1", ["Snow fell. It was cold."])], title="Snow").read_bytes()
    r = c.post("/studio/books/upload", content=data, headers={"X-Filename": quote("Snow & Ice — été.epub")})
    assert r.status_code == 200 and r.json()["title"] == "Snow"
    assert list(uploads_dir(tmp_path).iterdir()) == [] and uploads_dir(tmp_path).stat().st_mode & 0o777 == 0o700

@pytest.mark.parametrize("name", [None, "", "notes.txt", ".epub", "book", "%2E%2Ehidden.epub",
                                  "a%00b.epub", "a%0Ab.epub", "a%7Fb.epub"])
def test_upload_refuses_other_files_and_bad_names(api, name):
    c, _ = api
    headers = {} if name is None else {"X-Filename": name}
    r = c.post("/studio/books/upload", content=b"x", headers=headers)
    assert (r.status_code, r.json()["error"]["code"]) == (400, "invalid_upload")

def test_a_name_with_a_path_is_only_a_name(api):
    c, tmp_path = api
    data = make_epub(tmp_path, [("C", ["One. Two."])]).read_bytes()
    r = c.post("/studio/books/upload", content=data, headers={"X-Filename": quote("../../escape.epub")})
    assert r.status_code == 200 and not any(p.name == "escape.epub" for p in tmp_path.rglob("*"))

def test_uploads_over_the_limit_are_413_and_leave_nothing(api, monkeypatch):
    c, tmp_path = api
    monkeypatch.setattr(uploads, "MAX_UPLOAD_BYTES", 1024)
    for body in (b"x" * 2048, (b"x" * 512 for _ in range(4))):        # with and without Content-Length
        r = c.post("/studio/books/upload", content=body, headers={"X-Filename": "big.epub"})
        assert (r.status_code, r.json()["error"]["code"]) == (413, "upload_too_large")
    assert list(uploads_dir(tmp_path).iterdir()) == []

def test_the_limit_is_300_mb():
    assert uploads.MAX_UPLOAD_BYTES == 300 * 1024 * 1024

def test_a_broken_book_is_422_and_removed(api):
    c, tmp_path = api
    r = c.post("/studio/books/upload", content=b"not a zip", headers={"X-Filename": "x.epub"})
    assert r.status_code == 422 and list(uploads_dir(tmp_path).iterdir()) == []

def lectern_logs(caplog):
    return "\n".join(r.getMessage() for r in caplog.records if r.name.startswith("lectern"))

def test_remote_callers_upload_and_logs_carry_no_name(api, caplog):
    caplog.set_level(logging.INFO)
    c, tmp_path = api
    data = make_epub(tmp_path, [("C", ["One. Two."])]).read_bytes()
    r = c.post("/studio/books/upload", content=data, headers={**remote_headers(), "X-Filename": "Secret Title.epub"})
    assert r.status_code == 200
    assert "upload:" in lectern_logs(caplog) and "Secret Title" not in lectern_logs(caplog)   # the line exists

def test_an_unexpected_import_error_is_422_and_logs_only_its_type(api, caplog, monkeypatch):
    caplog.set_level(logging.INFO)
    c, tmp_path = api
    def boom(path): raise RuntimeError("Secret Title at /Users/x/Secret Title.epub")
    monkeypatch.setattr(c.app.state.studio.store, "import_book", boom)
    r = c.post("/studio/books/upload", content=b"PK", headers={"X-Filename": "Secret Title.epub"})
    assert (r.status_code, r.json()["error"]["code"]) == (422, "import_failed")
    assert "RuntimeError" in lectern_logs(caplog) and "Secret" not in lectern_logs(caplog)
    assert list(uploads_dir(tmp_path).iterdir()) == []
```

```python
# tests/studio/test_api_library.py
def test_the_studio_asks_icloud_for_a_listed_book(lib_api):
    from conftest import remote_headers
    c, tmp_path, ab = lib_api
    make_placeholder(ab, "Cloud.epub")
    c.post("/studio/discovery/scan")
    key = next(i["key"] for i in c.get("/studio/library").json()["items"])
    asked = []
    c.app.state.studio.discovery.downloader = lambda path: asked.append(path) or True
    r = c.post(f"/studio/discovered/{key}/download", headers=remote_headers())
    assert r.json() == {"requested": True} and asked == [ab / "Cloud.epub"]
    c.app.state.studio.discovery.downloader = lambda path: False
    r = c.post(f"/studio/discovered/{key}/download")
    assert (r.status_code, r.json()["error"]["code"]) == (409, "download_refused")
    assert c.post("/studio/discovered/d_nope/download").status_code == 404

def test_a_book_already_here_needs_no_download(lib_api):
    c, tmp_path, ab = lib_api
    make_epub_folder(ab, [("C", [P1])], name="Snow.epub", title="Snow")
    c.post("/studio/discovery/scan")
    key = next(i["key"] for i in c.get("/studio/library").json()["items"])
    c.app.state.studio.discovery.downloader = lambda path: pytest.fail("asked iCloud for a local book")
    assert c.post(f"/studio/discovered/{key}/download").json() == {"requested": False}
```

```python
# tests/studio/test_discover.py
def test_request_icloud_download_only_asks_brctl(tmp_path):
    from lectern.studio.discover import request_icloud_download
    seen = []
    class R: returncode = 0
    assert request_icloud_download(tmp_path / "Cloud.epub", run=lambda argv, **k: seen.append(argv) or R()) is True
    assert seen == [["/usr/bin/brctl", "download", str(tmp_path / "Cloud.epub")]]
```

```python
# tests/test_hermetic.py
def test_asking_icloud_to_download_is_refused():
    with pytest.raises(PermissionError, match="iCloud"):
        subprocess.run(["/usr/bin/brctl", "download", "/nonexistent"], capture_output=True)
```

- [ ] **Step 2: Run them to see them fail**

Run: `uv run pytest tests/studio/test_api_uploads.py tests/studio/test_api_library.py tests/studio/test_discover.py
tests/test_hermetic.py -q`
Expected: FAIL (404 for the new routes, no `uploads` module, `brctl` not refused).

- [ ] **Step 3: Implement** as in Interfaces; add the AUDIOBOOKS.md lines.

- [ ] **Step 4: Run them to see them pass**, then `uv run pytest -q`.

- [ ] **Step 5: Commit**

```bash
git add src/lectern/studio tests docs/AUDIOBOOKS.md
git commit -m "Service: import by upload (<= 300 MB) and ask the Studio's iCloud to download a listed book"
```

---

### Task 5: The remote key and the connection setting (app)

**Files:**
- Create: `apps/Lectern/Sources/LecternKit/Remote/RemoteKey.swift`
- Create: `apps/Lectern/Sources/LecternKit/Remote/Connection.swift`
- Modify: `apps/Lectern/Sources/LecternKit/APIClient.swift`:
  - `TokenProvider`;
  - `init(baseURL:token:transport:)`;
  - `tokenURL` becomes computed;
  - `isRemote`.
- Create: `apps/Lectern/Tests/LecternKitTests/RemoteKeyTests.swift`
- Create: `apps/Lectern/Tests/LecternKitTests/RemoteTestSupport.swift`, the one shared helper file (Global
  Constraints).
- Modify: `APIClientTests.swift`, `RenderQueueContractTests.swift`, `RoundTwoContractTests.swift` and
  `DiscoveredImporterTests.swift`: delete their `private func bodyJSON` copies. A file-private copy beside the shared
  internal one makes calls ambiguous.

**Interfaces:**
- Produces, in `RemoteTestSupport.swift`. Every later Swift task uses these and declares none of its own:
  - `func tempDir() -> URL`: a new, created folder `lectern-test-<UUID>` under the temporary directory;
  - `func testDefaults() -> UserDefaults`: a fresh `UserDefaults(suiteName: "lectern-test-<UUID>")`;
  - `func remoteKeyStore(_ key: String? = "k-123") -> RemoteKeyStore`: a store under `tempDir()`, holding `key` when
    it is non-nil;
  - `func remoteClient(_ server: StubServer, key: String = "k-123", base: String = "https://studio.example.ts.net")
    -> APIClient`: `token: .remoteKey(remoteKeyStore(key))`, transport `{ try await server.handle($0) }`;
  - `func localClient(_ server: StubServer) -> APIClient`: `http://127.0.0.1:8000`, `tokenURL` a missing file under
    `tempDir()`;
  - `func bodyJSON(_ request: URLRequest?) -> [String: Any]?`, moved here unchanged;
  - `final class Locked<Value>: @unchecked Sendable`: an `NSLock` box with `init(_ value: Value)`, `var value: Value`
    (locked read) and `func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R`.
- Produces `public struct RemoteKeyStore: Sendable, CustomStringConvertible`:
  - `static var defaultURL: URL` is `~/Library/Application Support/Lectern/remote.key`;
  - `static let standard`;
  - `let url: URL`;
  - `read() -> String?` trims, and an empty key is nil;
  - `save(_ key: String) throws`:
    - trims the key;
    - creates the directory with mode 0700 (and chmods it to 0700 if it exists);
    - writes a temp file in the same directory, sets 0600, then renames it over `url`;
  - `remove() throws`;
  - `description` = `"RemoteKeyStore(<path>)"`, never the key.
- Produces `public struct TokenProvider: Sendable` (in APIClient.swift):
  - `let fileURL: URL`, `let isRemoteKey: Bool`;
  - `static func apiToken(_ url: URL = APIClient.defaultTokenURL) -> TokenProvider`;
  - `static func remoteKey(_ store: RemoteKeyStore = .standard) -> TokenProvider`;
  - `func read() -> String?`.
- Produces on `APIClient`:
  - `init(baseURL: URL = defaultBaseURL, token: TokenProvider, transport: HTTPTransport? = nil)`;
  - the existing `init(baseURL:tokenURL:transport:)` stays and maps to `.apiToken(tokenURL)`;
  - `nonisolated let tokenProvider: TokenProvider`;
  - `nonisolated var tokenURL: URL { tokenProvider.fileURL }`;
  - `nonisolated var isRemote: Bool { tokenProvider.isRemoteKey }`;
  - `token()` reads through the provider on every request (a rotated key is picked up).
- Produces `public enum ConnectionMode: String, Sendable, CaseIterable, Identifiable`:
  - `case thisMac = "this_mac", anotherMac = "another_mac"`;
  - `title`: "This Mac" / "Another Mac".
- Produces `public struct ConnectionSettings: Equatable, Sendable`:
  - defaults keys `modeKey = "connectionMode"`, `remoteAddressKey = "remoteAddress"` and `serviceURLKey =
    "serviceURL"` (the existing key: This Mac's address);
  - stored properties `var mode`, `var localURL: URL`, `var remoteAddress: URL?`;
  - `static func load(_ defaults: UserDefaults) -> ConnectionSettings`: Another Mac without a valid address loads as
    This Mac;
  - `func save(_ defaults: UserDefaults)`;
  - `var baseURL: URL`;
  - `func client(keyStore: RemoteKeyStore = .standard, transport: HTTPTransport? = nil) -> APIClient`;
  - `static func normalizedAddress(_ text: String) -> URL?`:
    - adds `https://` when there is no scheme;
    - lowercases the host and drops a trailing `/`;
    - nil for empty text, whitespace in the host, a path, a query, or a scheme other than http/https;
  - `static func needsSetup(_ defaults: UserDefaults, localTokenExists: Bool) -> Bool`: true when no mode was ever
    saved and there is no local `api.token` (a Mac with no local service).
- Produces `public struct ConnectionForm: Equatable, Sendable`:
  - stored properties `mode`, `address: String`, `key: String` (empty keeps the saved key), `hasSavedKey: Bool`;
  - `init(settings:hasSavedKey:)`;
  - `var problem: String?`:
    - "Enter the Studio's address, e.g. https://mac-studio.tailnet.ts.net." for a bad address in Another Mac;
    - "Paste the remote key from `lectern remote-key` on the Studio." when there is neither a typed nor a saved key;
    - nil for This Mac;
  - `func settings(base: ConnectionSettings) -> ConnectionSettings?`.

- [ ] **Step 1: Write the failing tests**

```swift
@Suite("Remote key and connection") struct RemoteKeyTests {
    @Test func theKeyIsSavedPrivatelyAndNeverDescribed() throws {
        let dir = tempDir().appending(path: "Lectern")
        let store = RemoteKeyStore(url: dir.appending(path: "remote.key"))
        try store.save("  k-123\n")
        #expect(store.read() == "k-123")
        let fm = FileManager.default
        #expect(try fm.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int == 0o600)
        #expect(try fm.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int == 0o700)
        #expect(!String(describing: store).contains("k-123"))
        try store.remove(); #expect(store.read() == nil)
        #expect(RemoteKeyStore.defaultURL.path.hasSuffix("Library/Application Support/Lectern/remote.key"))
    }

    @Test func aRemoteClientSendsTheKeyInTheHeaderOnly() async throws {
        let server = StubServer(); try await server.on("GET /studio/status", fixture: "status_remote")
        let store = remoteKeyStore("k-123")
        let client = APIClient(baseURL: URL(string: "https://studio.example.ts.net")!, token: .remoteKey(store),
                               transport: { try await server.handle($0) })
        _ = try await client.status()
        let req = try #require(await server.last)
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer k-123")
        #expect(req.url?.absoluteString == "https://studio.example.ts.net/studio/status")
        #expect(client.isRemote && client.tokenURL == store.url)
        try store.save("k-456"); _ = try await client.status()                          // rotated: next request
        #expect(await server.last?.value(forHTTPHeaderField: "Authorization") == "Bearer k-456")
    }

    @Test func settingsRoundTripAndFallBackToThisMac() {
        let d = testDefaults()
        var s = ConnectionSettings.load(d)
        #expect(s.mode == .thisMac && s.baseURL.absoluteString == "http://127.0.0.1:8000")
        s.mode = .anotherMac; s.remoteAddress = URL(string: "https://studio.example.ts.net"); s.save(d)
        #expect(ConnectionSettings.load(d) == s && ConnectionSettings.load(d).baseURL == s.remoteAddress)
        d.removeObject(forKey: ConnectionSettings.remoteAddressKey)
        #expect(ConnectionSettings.load(d).mode == .thisMac)
    }

    @Test(arguments: [("mac-studio.tail1234.ts.net", "https://mac-studio.tail1234.ts.net"),
                      ("https://Mac-Studio.tail1234.ts.net/", "https://mac-studio.tail1234.ts.net"),
                      ("http://10.0.0.2:8000", "http://10.0.0.2:8000"),
                      ("", nil), ("https://two words.ts.net", nil), ("https://x.ts.net/studio", nil), ("ftp://x.ts.net", nil)])
    func addressesAreNormalized(_ text: String, _ expected: String?) {
        #expect(ConnectionSettings.normalizedAddress(text)?.absoluteString == expected)
    }

    @Test func aMacWithoutALocalServiceOpensConnectionAtFirstLaunch() {
        let d = testDefaults()
        #expect(ConnectionSettings.needsSetup(d, localTokenExists: false))
        #expect(!ConnectionSettings.needsSetup(d, localTokenExists: true))
        ConnectionSettings.load(d).save(d)
        #expect(!ConnectionSettings.needsSetup(d, localTokenExists: false))
    }

    @Test func theFormSaysWhatIsMissing() {
        var form = ConnectionForm(settings: ConnectionSettings.load(testDefaults()), hasSavedKey: false)
        #expect(form.problem == nil)
        form.mode = .anotherMac
        #expect(form.problem == "Enter the Studio's address, e.g. https://mac-studio.tailnet.ts.net.")
        form.address = "mac-studio.tail1234.ts.net"
        #expect(form.problem == "Paste the remote key from `lectern remote-key` on the Studio.")
        form.key = "k-123"; #expect(form.problem == nil)
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path apps/Lectern --filter RemoteKeyTests` → FAIL (types missing).

- [ ] **Step 3: Implement** the three types and the `APIClient` changes. Every existing `APIClient(baseURL:tokenURL:…)`
  call keeps compiling.

- [ ] **Step 4: Run to see them pass**, then `swift test --package-path apps/Lectern`.

- [ ] **Step 5: Commit**

```bash
git add apps/Lectern
git commit -m "App: connection setting (This Mac | Another Mac) and the remote key file"
```

---

### Task 6: Refusals, uploads and iCloud requests in the client (app)

**Files:**
- Modify: `apps/Lectern/Sources/LecternKit/APIClient.swift`:
  - `Refusal`;
  - `APIClientError.refused`;
  - the 401/403 mapping in `performWithResponse`;
  - `uploadBook`;
  - `requestDiscoveredDownload`.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/BookImport.swift`: `BookUpload`.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/DiscoveredImporter.swift`: `requestDownload` takes the item and is
  `async`.
- Modify: `apps/Lectern/Sources/LecternKit/AppState.swift` `ensureImported`: the local closure becomes
  `{ item in try ICloudDownload.request(folder: folder, name: item.name ?? item.title) }`.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/ReaderLive.swift` `liveProblem`: `.refused(let r)?` → `r.message`.
- Create: `apps/Lectern/Tests/LecternKitTests/RemoteClientTests.swift`
- Modify: `apps/Lectern/Tests/LecternKitTests/DiscoveredImporterTests.swift`: the closures get the item.

**Interfaces:**
- Produces `public enum Refusal: String, Sendable, Equatable, CaseIterable` and its `message` (exact copy):

| Case | Raw value | `message` |
|---|---|---|
| `remoteKeyRequired` | `remote_key_required` | "This key is the Zotero key; paste the remote key from `lectern remote-key`." |
| `remoteNotConfigured` | `remote_not_configured` | "The Studio isn't set up for remote access yet: on the Studio, run `lectern remote-key` and add your Tailscale login to allowed_tailscale_logins (docs/TAILSCALE.md)." |
| `localOnly` | `local_only` | "Only the Studio itself can do this." |
| `browseOff` | `browse_off` | "Browse on Studio is off. Turn it on in Settings on the Studio." |
| `badRemoteKey` | `bad_remote_key` (app-side) | "The Studio didn't accept the remote key. Paste it again from `lectern remote-key --show` on the Studio." |
| `loginNotAllowed` | `login_not_allowed` (app-side) | "Your Tailscale login isn't allowed on the Studio (allowed_tailscale_logins in its config/local.toml)." |

- Produces `APIClientError.refused(Refusal)`, whose `errorDescription` is the refusal's message.
- Produces the mapping `static func authError(status: Int, data: Data, remote: Bool) -> APIClientError`:
  - a known `error.code` → `.refused(code)`;
  - else, when `remote`: 401 → `.refused(.badRemoteKey)`, 403 → `.refused(.loginNotAllowed)`;
  - else `.unauthorized`, unchanged.
- Produces `APIClient.uploadBook(fileURL: URL, name: String) async throws -> Book`:
  - `POST /studio/books/upload`;
  - the body is the file's `Data`;
  - `Content-Type: application/octet-stream`;
  - `X-Filename` is `name` percent-encoded with `.urlPathAllowed` minus `/` and `&`;
  - `timeout: 600`.
- Produces `APIClient.requestDiscoveredDownload(_ key: String) async throws -> Bool`: `POST
  /studio/discovered/{key}/download` → `requested`.
- Produces `enum BookUpload`:
  - `static let maxBytes = 300 * 1024 * 1024`;
  - `static let tooLarge = "This file is larger than 300 MB, the most the Studio accepts."`;
  - `static func file(for url: URL) throws -> URL`:
    - a file of up to `maxBytes` comes back as is;
    - a larger file throws `ImportFailure(message: tooLarge)`;
    - an Apple Books folder `*.epub` is zipped, contents at the root, with `/usr/bin/ditto -c -k --norsrc
      --noextattr <folder> <tmp>/<name>` into a fresh temp directory, which the caller removes after the upload.
- Produces the `DiscoveredImporter.requestDownload` signature `@Sendable (LibraryItem) async throws -> Void`.

- [ ] **Step 1: Write the failing tests**

```swift
@Suite("Remote client") struct RemoteClientTests {   // remoteClient, localClient, tempDir: RemoteTestSupport.swift
    @Test(arguments: Refusal.allCases.filter { ![.badRemoteKey, .loginNotAllowed].contains($0) })
    func refusalCodesBecomeTheirOwnMessages(_ refusal: Refusal) async throws {
        let server = StubServer()
        await server.on("GET /studio/books", status: 403, json: #"{"error":{"message":"x","type":"permission_error","code":"\#(refusal.rawValue)"}}"#)
        await #expect(throws: APIClientError.refused(refusal)) { _ = try await remoteClient(server).books() }
    }

    @Test func theZoteroKeyMessageIsTheSpecs() {
        #expect(Refusal.remoteKeyRequired.message == "This key is the Zotero key; paste the remote key from `lectern remote-key`.")
    }

    @Test func aRemote401IsABadRemoteKeyAndALocal401IsTheAPIToken() async throws {
        let server = StubServer()
        await server.on("GET /studio/books", status: 401, json: #"{"error":{"message":"Missing or invalid API key"}}"#)
        await #expect(throws: APIClientError.refused(.badRemoteKey)) { _ = try await remoteClient(server).books() }
        await #expect(throws: APIClientError.unauthorized) { _ = try await localClient(server).books() }
        await server.on("GET /studio/books", status: 403, json: #"{"error":{"message":"not allowed","type":"permission_error"}}"#)
        await #expect(throws: APIClientError.refused(.loginNotAllowed)) { _ = try await remoteClient(server).books() }
    }

    @Test func uploadSendsTheFileUnderItsName() async throws {
        let server = StubServer(); try await server.on("POST /studio/books/upload", fixture: "book")
        let file = FileManager.default.temporaryDirectory.appending(path: "up-\(UUID().uuidString).epub")
        try Data("epub-bytes".utf8).write(to: file)
        _ = try await remoteClient(server).uploadBook(fileURL: file, name: "Snow & Ice — été.epub")
        let req = try #require(await server.last)
        #expect(req.httpBody == Data("epub-bytes".utf8))
        #expect(req.value(forHTTPHeaderField: "X-Filename") == "Snow%20%26%20Ice%20%E2%80%94%20%C3%A9t%C3%A9.epub")
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream" && req.timeoutInterval == 600)
    }

    @Test func filesOver300MBAreNotSent() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "big-\(UUID().uuidString).pdf")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let h = try FileHandle(forWritingTo: file); try h.truncate(atOffset: UInt64(BookUpload.maxBytes) + 1); try h.close()
        #expect(throws: ImportFailure(message: BookUpload.tooLarge)) { _ = try BookUpload.file(for: file) }
    }

    @Test func anAppleBooksFolderIsZippedBeforeItIsSent() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "f-\(UUID().uuidString)/Snow.epub")
        try FileManager.default.createDirectory(at: folder.appending(path: "META-INF"), withIntermediateDirectories: true)
        try Data("<container/>".utf8).write(to: folder.appending(path: "META-INF/container.xml"))
        let zip = try BookUpload.file(for: folder)
        #expect(zip.lastPathComponent == "Snow.epub" && !zip.hasDirectoryPath)
        let out = FileManager.default.temporaryDirectory.appending(path: "x-\(UUID().uuidString)")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); p.arguments = ["-x", "-k", zip.path, out.path]
        try p.run(); p.waitUntilExit()
        #expect(FileManager.default.fileExists(atPath: out.appending(path: "META-INF/container.xml").path))
    }

    @Test func askingTheStudioToDownloadFromICloud() async throws {
        let server = StubServer(); await server.on("POST /studio/discovered/d_2/download", json: #"{"requested": true}"#)
        #expect(try await remoteClient(server).requestDiscoveredDownload("d_2"))
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path apps/Lectern --filter "RemoteClientTests|DiscoveredImporterTests"` → FAIL (does not
compile).

- [ ] **Step 3: Implement** as in Interfaces.

- [ ] **Step 4: Run to see them pass**, then `swift test --package-path apps/Lectern`.

- [ ] **Step 5: Commit**

```bash
git add apps/Lectern
git commit -m "App: clear messages for remote refusals; upload a book; ask the Studio's iCloud"
```

---

### Task 7: Remote mode in AppState (app)

**Files:**
- Create: `apps/Lectern/Sources/LecternKit/Remote/AppState+Remote.swift`: `isRemote`, `controls`, `connect(client:)`.
- Create: `apps/Lectern/Sources/LecternKit/Remote/RemoteUI.swift`: `ControlsShown`, `ConnectionCopy`.
- Create: `apps/Lectern/Sources/LecternKit/Studio/SettingsDraft.swift`: `SettingsDraft`.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/SettingsView.swift`: `@State private var draft: SettingsDraft`.
  - `.onChange(of: state.connectionGeneration)` and `.onChange(of: state.prefs)` both call `draft.sync(prefs:
    state.prefs, generation: state.connectionGeneration)`.
  - Save calls `state.updatePrefs(prefs, generation: draft.generation)` and is disabled unless `draft.canSave(…)`.
  - `init(draft: StudioPrefs?)` (snapshots) becomes `SettingsDraft(prefs: draft, generation: 0)`.
- Modify: `apps/Lectern/Sources/LecternKit/GPUMonitor.swift`: `StatusGPUSource`, and `GPUMonitor.setSource(_:)`
  (`source` becomes a `var`).
- Modify: `apps/Lectern/Sources/LecternKit/AppState.swift`:
  - `let statusGPU = StatusGPUSource()`, declared before `gpu`;
  - `init` picks `gpuSource ?? (preview ? FixedGPUSource(values: []) : client.isRemote ? statusGPU :
    IOKitGPUSource())`;
  - `handle(.event(.status(s)))` calls `statusGPU.update(s.gpuPercent)`;
  - `reconnect(baseURL:)` becomes `connect(client: APIClient(baseURL: baseURL))`;
  - `importBook(at:)` uploads when `isRemote`;
  - `ensureImported` asks the Studio when `isRemote`;
  - `message(_:)` uses `ConnectionCopy.unreachable(remote:)` for `.unreachable`;
  - `adopt(_:)` lives here, not in the extension, because it clears the `private` `audioFiles`;
  - `public private(set) var connectionGeneration = 0`;
  - `updatePrefs(_ new: StudioPrefs, generation: Int? = nil)`: when `generation` is given and differs from
    `connectionGeneration`, it returns without sending.
- Create: `apps/Lectern/Tests/LecternKitTests/RemoteModeTests.swift`

**Interfaces:**
- Consumes: Tasks 3, 5 and 6.
- Produces on `AppState`:
  - `public var isRemote: Bool`: `status?.caller` when it is `.local` or `.remote`, else `client.isRemote`;
  - `public var controls: ControlsShown { ControlsShown(remote: isRemote) }`;
  - `public func connect(client: APIClient)`: `stop()`, `adopt(client)`, `start()`;
  - `func adopt(_ client: APIClient)` (internal, so tests never open the event stream):
    - calls `stopLive()` and `player.stop()`, then swaps the client;
    - empties every per-server state:
      - `status`, `prefs`, `voices`, `palette`;
      - `books`, `covers`, `sectionTexts`, `selectedBookID`, `selectedSectionID`;
      - `takes`, `selectedTakeID`, `passages`, `comparison`;
      - `jobs`, `queue`, `libraryInfo`, `libraryFetchedAt`, `librarySelection`, `importSteps`;
      - `readings`, `readingProblems`, `readerItem`;
      - `alignAsked`, `alignJobs`, `live`, `liveRequests` (each cancelled), `liveAhead`;
      - `audioFiles`, whose temp files are deleted;
    - increments `connectionGeneration`, so a Settings draft taken from the old Studio can never be saved to the new
      one (switching Studio → This Mac must never write the Studio's folders into this Mac's settings);
    - sets `connection = .connecting` and `loadedStudioData = false`;
    - unless preview, calls `gpu.setSource(client.isRemote ? statusGPU : IOKitGPUSource())`.
- Produces `public struct SettingsDraft: Equatable, Sendable`:
  - `public var prefs: StudioPrefs?` and `public private(set) var generation: Int`;
  - `init(prefs: StudioPrefs?, generation: Int)`;
  - `mutating func sync(prefs current: StudioPrefs?, generation now: Int)`:
    - another generation: the draft is replaced by `current` and takes `now`;
    - the same generation: the draft follows `current` only while it is untouched (nil or equal to the previous
      `current`), as today's `.onChange` does;
  - `func canSave(current: StudioPrefs?, generation now: Int) -> Bool`: `prefs != nil && generation == now && prefs
    != current`.
- Produces `public final class StatusGPUSource: GPUUtilizationSource, @unchecked Sendable` with `update(_ percent:
  Double?)` and `utilization() -> Double?` (the last value, behind a lock).
- Produces `GPUMonitor.setSource(_ source: any GPUUtilizationSource)`: replaces the source and clears the history.
- Produces `public struct ControlsShown: Equatable, Sendable` with three stored flags. `init(remote: Bool)` is
  declared in an **extension**, so the memberwise init the tests use stays. All three flags are `!remote`:
  - `serviceControls`: Start, Stop and Restart Service, Open Log, Copy API Key;
  - `finderActions`: Show in Finder, Open in Books, the Export menu;
  - `folderSettingsEditable`.
- Produces `public enum ConnectionCopy` (copy):
  - `serviceDownTitle(remote:)`: "Service not running" or "Can't reach the Studio";
  - `serviceDownDetail(remote:host:)`: for remote, "Lectern on <host> isn't answering. Check that the Studio is awake
    and connected to Tailscale.";
  - `unreachable(remote:)`: "The Lectern service is not running." or "The Studio isn't answering. Check that it is
    awake and connected to Tailscale.".

- [ ] **Step 1: Write the failing tests**

```swift
@MainActor @Suite("Remote mode") struct RemoteModeTests {
    private func state(_ client: APIClient) -> AppState {
        AppState(client: client, readerMemory: ReaderMemory(defaults: nil))   // no gpuSource: the remote one is chosen
    }
    private func status(_ caller: CallerKind?, gpu: Double? = nil) throws -> StudioStatus {
        var s = try decodeFixture(StudioStatus.self, "status_idle"); s.caller = caller; s.gpuPercent = gpu; return s
    }

    @Test func theStatusSaysWhetherTheAppIsRemote() throws {
        let s = state(remoteClient(StubServer()))
        #expect(s.isRemote)                                      // before the first status: the setting
        s.handle(.event(.status(try status(.local)))); #expect(!s.isRemote)
        s.handle(.event(.status(try status(.remote)))); #expect(s.isRemote && !s.controls.serviceControls)
    }

    @Test func connectingElsewhereForgetsTheOldStudio() throws {
        let s = state(remoteClient(StubServer()))
        s.books = [Book(id: "b_1", title: "Snow", author: "A")]; s.libraryInfo = LibraryInfo(); s.status = try status(.remote)
        s.prefs = try decodeFixture(StudioPrefs.self, "settings")
        s.readings["b_1/s05"] = try decodeFixture(SectionReading.self, "reading_words")
        let before = s.connectionGeneration
        s.adopt(localClient(StubServer()))
        #expect(s.books.isEmpty && s.libraryInfo == nil && s.status == nil && s.prefs == nil && s.readings.isEmpty)
        #expect(s.voices.isEmpty && s.palette == nil && s.passages.isEmpty && s.live == nil && s.alignJobs.isEmpty)
        #expect(!s.isRemote && s.connectionGeneration == before + 1)
    }

    @Test func theStudiosFoldersAreNeverSavedOnThisMac() async throws {
        let here = StubServer(); try await here.on("PATCH /studio/settings", fixture: "settings")
        let s = state(remoteClient(StubServer()))
        s.prefs = try decodeFixture(StudioPrefs.self, "settings")
        var draft = SettingsDraft(prefs: s.prefs, generation: s.connectionGeneration)
        draft.prefs?.outputDir = "/Volumes/Studio/Audiobooks"            // edited while connected to the Studio
        #expect(draft.canSave(current: s.prefs, generation: s.connectionGeneration))
        s.adopt(localClient(here))                                       // Settings › Connection › This Mac
        #expect(!draft.canSave(current: s.prefs, generation: s.connectionGeneration))
        await s.updatePrefs(draft.prefs!, generation: draft.generation)  // a Save that raced the switch
        #expect(await here.requests.isEmpty)
        draft.sync(prefs: s.prefs, generation: s.connectionGeneration)
        #expect(draft.prefs == nil && draft.generation == s.connectionGeneration)
    }

    @Test func aRemoteImportUploadsAndALocalOneSendsThePath() async throws {
        let server = StubServer()
        try await server.on("POST /studio/books/upload", fixture: "book"); try await server.on("POST /studio/books", fixture: "book")
        let file = FileManager.default.temporaryDirectory.appending(path: "imp-\(UUID().uuidString).epub")
        try Data("e".utf8).write(to: file)
        await state(remoteClient(server)).importBook(at: file)
        #expect(await server.requests.map { "\($0.httpMethod!) \($0.url!.path)" }.contains("POST /studio/books/upload"))
        let localServer = StubServer(); try await localServer.on("POST /studio/books", fixture: "book")
        await state(localClient(localServer)).importBook(at: file)
        #expect(await localServer.last?.url?.path == "/studio/books")
    }

    @Test func openingAnICloudBookRemotelyAsksTheStudio() async throws {
        let server = StubServer()
        await server.on("POST /studio/discovered/d_2/import", status: 409, json: #"{"error":{"message":"in iCloud","code":"in_icloud"}}"#)
        await server.on("POST /studio/discovered/d_2/download", json: #"{"requested": true}"#)
        let s = state(remoteClient(server))
        let item = LibraryItem(key: "d_2", kind: "discovered", name: "Cloud.epub", title: "Cloud", availability: .inIcloud)
        s.libraryInfo = LibraryInfo(items: [item])
        Task { _ = await s.ensureImported(item) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await server.requests.contains { $0.url?.path == "/studio/discovered/d_2/download" })
    }

    @Test func theRemoteGPUGraphFollowsTheStatus() async throws {
        let s = state(remoteClient(StubServer()))
        s.handle(.event(.status(try status(.remote, gpu: 64))))
        await s.gpu.sampleNow()
        #expect(s.gpu.current == 64)
    }

    @Test func whatIsShownAndSaidRemotely() {
        #expect(ControlsShown(remote: true) == ControlsShown(serviceControls: false, finderActions: false, folderSettingsEditable: false))
        #expect(ControlsShown(remote: false).serviceControls)
        #expect(ConnectionCopy.serviceDownTitle(remote: true) == "Can't reach the Studio")
        #expect(ConnectionCopy.unreachable(remote: true) == "The Studio isn't answering. Check that it is awake and connected to Tailscale.")
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path apps/Lectern --filter RemoteModeTests` → FAIL (does not compile).

- [ ] **Step 3: Implement** as in Interfaces.

- [ ] **Step 4: Run to see them pass**, then `swift test --package-path apps/Lectern`.

- [ ] **Step 5: Commit**

```bash
git add apps/Lectern
git commit -m "App: remote mode (who is calling, GPU from the Studio, uploads, iCloud on the Studio, clean switches)"
```

---

### Task 8: What the app shows remotely (app UI, demo, snapshots)

**Files:**
- Modify: `apps/Lectern/Sources/LecternKit/Studio/SettingsView.swift`:
  - The "Connection" section has a segmented `Picker` over "This Mac" and "Another Mac".
  - Another Mac shows an address `TextField`, with the prompt `https://mac-studio.tailnet.ts.net`, and a
    `SecureField("Remote key")`; when a key is saved, its prompt is "Saved: paste a new one to replace it".
  - `hasSavedKey` is `state.remoteKeyStore.read() != nil`. The view never names `RemoteKeyStore.standard`, so the
    remote snapshot shows the preview's saved key.
  - The form's `problem` in red, then "Connect". Connect does four things in order:
    - `state.remoteKeyStore.save(key)`, when a key was typed;
    - `settings.save(.standard)`;
    - `state.connect(client: settings.client(keyStore: state.remoteKeyStore))`;
    - clears the key field.
  - This Mac keeps today's address field and "API key file".
  - Remote: the output folder and Apple Books folder fields are disabled, with "Change these on the Studio" under them,
    and the Choose… buttons are hidden.
- Modify: `apps/Lectern/Sources/LecternKit/Panel/PanelView.swift`:
  - `ServiceMenu` shows the service items, Copy API Key and Open Log only when `state.controls.serviceControls`; Quit
    stays.
  - `ServiceDownCard`: remote shows `ConnectionCopy` and a "Retry" button (`refreshStatus`) instead of Start
    Service / Open Log.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/StudioWindow.swift`:
  - the service-down `ContentUnavailableView` uses `ConnectionCopy` and "Retry" when remote;
  - `ExportMenu` only when `controls.finderActions`.
- Modify: `HomeView.swift` (Start Service buttons; Show in Finder), `LibrarySidebar.swift` (the "Service not running"
  line), `BookActions.swift` (Show in Finder / Open in Books), `LibraryView.swift` (toolbar Finder/Books buttons),
  `RenderingView.swift` (Finder and Books buttons) and `RenderView.swift` (Show in Finder). Each is gated by `controls`.
- Modify: `apps/Lectern/Sources/LecternKit/AppState.swift`:
  - `init(…, remoteKeyStore: RemoteKeyStore = .standard)` stores the store and reads nothing;
  - `public var remoteKeyStore: RemoteKeyStore`: for a remote client, the store its own token provider reads
    (`RemoteKeyStore(url: client.tokenProvider.fileURL)`), else the one given at init.
- Modify: `apps/Lectern/Sources/Lectern/LecternApp.swift`:
  - `AppDelegate.state` uses `AppState(client: ConnectionSettings.load(.standard).client(), remoteKeyStore:
    .standard)`;
  - `LaunchActions` calls `@Environment(\.openSettings)` once at launch when
    `ConnectionSettings.needsSetup(.standard, localTokenExists: FileManager.default.fileExists(atPath:
    APIClient.defaultTokenURL.path))`.
- Modify: `apps/Lectern/Sources/LecternKit/PreviewData.swift`: `appState(…, remote: Bool = false)`. Remote mode:
  - saves "demo-remote-key" into a `RemoteKeyStore` under `FileManager.default.temporaryDirectory/lectern-demo-<UUID>/`;
  - builds the client with `token: .remoteKey(thatStore)` at `https://mac-studio.example.ts.net`, and passes the same
    store as `remoteKeyStore`;
  - sets `status.caller = .remote`.
- Modify: `apps/Lectern/Sources/Lectern/Snapshot.swift`: after `settings-<suffix>`, host two views of a second state
  `PreviewData.appState(remote: true)`:
  - `SettingsView(draft:)` → `settings-remote-<suffix>.png`;
  - `PanelView()` → `panel-remote-<suffix>.png`.
- Modify: `docs/AUDIOBOOKS.md`: a section "Using the Studio from another Mac". It covers:
  - Settings › Connection;
  - what is hidden remotely, and why;
  - uploads (300 MB);
  - iCloud books are fetched on the Studio;
  - the GPU graph comes from the Studio.
- Modify: `README.md`: a feature line, and "Security and privacy" gains the remote-key sentence.

- [ ] **Step 1: Build and snapshot**

Run: `swift build --package-path apps/Lectern && SNAP=$(mktemp -d /private/tmp/lectern-snap.XXXX) &&
apps/Lectern/.build/debug/Lectern --demo --snapshot "$SNAP" && ls "$SNAP"`
Expected: `settings-remote-{dark,light}.png` and `panel-remote-{dark,light}.png` exist. Remote Settings shows Another
Mac with the address, a saved key, the folders read-only with "Change these on the Studio"; the remote panel has no
service items. Open each PNG and fix what reads wrong.

- [ ] **Step 2: Run the app suite**

Run: `swift test --package-path apps/Lectern` → all pass.

- [ ] **Step 3: Commit**

```bash
git add apps/Lectern docs/AUDIOBOOKS.md README.md
git commit -m "App: Settings › Connection; Studio-only controls hidden when remote"
```

---

### Task 9: Getting the app onto the client Mac (spec §7)

**Files:**
- Modify: `src/lectern/cli.py`:
  - `install_menubar(python: bool = False, client: bool = False) -> int`;
  - `cmd_menubar(a)`;
  - the `menubar` parser gains `--client` with help "build and install only the app and its login agent (a Mac that
    uses another Mac's service)".
- Create: `scripts/package-app.sh` (zsh, executable)
- Modify: `.gitignore`: `/dist/`
- Modify: `tests/test_menubar_install.py`
- Modify: `docs/TAILSCALE.md` "Install the app on the other Mac":
  - `uv sync`, Xcode command line tools, `lectern menubar --client`;
  - or `scripts/package-app.sh`, then `scp` over Tailscale or AirDrop, then `xattr -dr com.apple.quarantine
    ~/Applications/Lectern.app`;
  - the remote key lives in a file, so updates never prompt.
- Modify: `README.md`: the Install section gains one line.

**Interfaces:**
- Produces `install_menubar(..., client=True)`:
  - it never calls `ensure_launcher`, `install_service`, or anything that names `LABEL` or `PLIST` (the gateway);
  - when `build_app()` fails it prints "building the app failed: `lectern menubar --client` needs Xcode's command line
    tools (`xcode-select --install`)" and returns 1, with no Python fallback and no plist written;
  - otherwise it writes `MENU_PLIST`, bootstraps the menu bar agent as today and returns 0.
- Produces `cmd_menubar(a)`: with `a.client` it returns `install_menubar(client=True)`; otherwise it behaves as today and
  returns 0.
- Produces `scripts/package-app.sh [APP]`:
  - APP defaults to `$HOME/Applications/Lectern.app`;
  - the output folder is `${LECTERN_DIST:-dist}`;
  - with no app it says "no app at $APP: run scripts/build-app.sh first" and exits 1;
  - it removes an old zip, runs `/usr/bin/ditto -c -k --keepParent "$APP" "$OUT/Lectern-app.zip"` and prints the
    path.

- [ ] **Step 1: Write the failing tests**

```python
def test_client_install_builds_the_app_and_never_touches_the_service(monkeypatch, tmp_path):
    calls = []
    monkeypatch.setattr(cli, "MENU_PLIST", tmp_path / "menubar.plist")
    monkeypatch.setattr(cli, "build_app", lambda: True)
    monkeypatch.setattr(cli, "_quit_app_copies", lambda *a, **k: 0)
    monkeypatch.setattr(cli, "ensure_launcher", lambda: pytest.fail("client install made the service launcher"))
    monkeypatch.setattr(cli, "install_service", lambda *a, **k: pytest.fail("client install installed the service"))
    def fake_launchctl(*a, **k):                   # `print` answers 1 ("not loaded"), or _wait_unloaded spins 60 s
        calls.append(a)
        return type("R", (), {"returncode": 1 if a and a[0] == "print" else 0, "stderr": "", "stdout": ""})()
    monkeypatch.setattr(cli, "launchctl", fake_launchctl)
    monkeypatch.setattr(cli, "_wait_unloaded", lambda *a, **k: None)
    assert cli.main(["menubar", "--client"]) == 0
    assert (tmp_path / "menubar.plist").exists()
    assert not any(cli.LABEL in " ".join(a) or str(cli.PLIST) in " ".join(a) for a in calls)

def test_client_install_without_swift_fails_instead_of_falling_back(monkeypatch, tmp_path, capsys):
    monkeypatch.setattr(cli, "MENU_PLIST", tmp_path / "menubar.plist")
    monkeypatch.setattr(cli, "build_app", lambda: False)
    monkeypatch.setattr(cli, "launchctl", lambda *a, **k: pytest.fail("bootstrapped without an app"))
    assert cli.main(["menubar", "--client"]) == 1
    assert not (tmp_path / "menubar.plist").exists() and "xcode-select --install" in capsys.readouterr().out

def test_package_app_zips_the_app(tmp_path):
    import os, subprocess, zipfile
    app = tmp_path / "Lectern.app" / "Contents"; app.mkdir(parents=True); (app / "Info.plist").write_text("<plist/>")
    out = tmp_path / "dist"
    r = subprocess.run([str(PROJECT_ROOT / "scripts/package-app.sh"), str(tmp_path / "Lectern.app")],
                       env={**os.environ, "LECTERN_DIST": str(out)}, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    assert "Lectern.app/Contents/Info.plist" in zipfile.ZipFile(out / "Lectern-app.zip").namelist()
```

(`from lectern.config import PROJECT_ROOT`.)

- [ ] **Step 2: Run them to see them fail**

Run: `uv run pytest tests/test_menubar_install.py -q` → FAIL (`--client` unknown, no script).

- [ ] **Step 3: Implement**; `chmod +x scripts/package-app.sh`; write the docs.

- [ ] **Step 4: Run to see them pass**, then `uv run pytest -q`.

- [ ] **Step 5: Commit**

```bash
git add src/lectern/cli.py scripts/package-app.sh .gitignore tests docs/TAILSCALE.md README.md
git commit -m "lectern menubar --client and scripts/package-app.sh for the other Mac"
```

---

### Task 10: Part 1 boundary — suites, snapshots, part branch

**Files:**
- Modify: `PROJECT.md`:
  - service modules: `remote.py`, `gpu.py`, `studio/uploads.py`;
  - app: `LecternKit/Remote/`;
  - state on the Mac: `remote.token` on the Studio, `remote.key` on the client, `<data>/uploads/` (transient);
  - the `/studio` API list gains `books/upload` and `discovered/{id}/download`.
- Modify: the spec: append "Decisions made in the build (Part 1)" listing:
  - `local_only` is checked per endpoint and first, before any disk access; settings compare values because the app
    sends its whole form, and unchanged folders skip the home check;
  - no remote key on the Studio → `remote_not_configured`;
  - while `remote.token` exists the service never binds beyond loopback, even with `LECTERN_ALLOW_NONLOCAL=1`;
  - switching connections clears every per-Studio state, and a Settings draft from the old Studio cannot be saved;
  - the remote key is not accepted locally;
  - 300 MB = 300 MiB;
  - GPU sampled only for remote callers, at most every 5 s, with `close_fds=False` (cost unmeasured until deploy);
  - Apple Books folders are zipped with `ditto` before upload;
  - the app has no service launch-at-login control to hide.
- Screenshots: `results/app/` and `results/app/_archive/pre-remote-part1/`.

- [ ] **Step 1: Both suites and the rename check**

Run: `uv run pytest -q && swift test --package-path apps/Lectern && uv run python scripts/rename_to_lectern.py --check`
Expected: all pass, and the rename check finds nothing.

- [ ] **Step 2: Logs rule**

Run: `grep -nE "log(ger)?\.(info|warning|error|debug)" src/lectern/app.py src/lectern/remote.py src/lectern/gpu.py
src/lectern/studio/uploads.py src/lectern/studio/api.py src/lectern/studio/discover.py src/lectern/studio/library_api.py`
Expected: every new call formats ids, counts, sizes or booleans only.

- [ ] **Step 3: Snapshots**

Run:

```bash
swift build --package-path apps/Lectern
SNAP=$(mktemp -d /private/tmp/lectern-snap-part1.XXXX)
apps/Lectern/.build/debug/Lectern --demo --snapshot "$SNAP"
mkdir -p results/app/_archive/pre-remote-part1
mv results/app/settings-*.png results/app/_archive/pre-remote-part1/
cp "$SNAP"/settings-*.png "$SNAP"/panel-remote-*.png results/app/
scripts/readme-images.sh
```

Expected: `results/app/` has `settings-{dark,light}`, `settings-remote-{dark,light}` and `panel-remote-{dark,light}`;
the replaced ones are in the archive (moved, never deleted).

- [ ] **Step 4: Commit, push, point the part branch**

```bash
git add -A PROJECT.md docs results
git commit -m "Part 1 (remote access): project map, build decisions, screenshots"
git push origin feature/remote-client
git branch -f feature/remote-part1 HEAD && git push -f origin feature/remote-part1
```

---

# Part 2 — Streaming and read-along over the connection (spec §3, §4 online)

### Task 11: Ranges on the audio routes, locally and remotely (service)

**Files:**
- Create: `tests/studio/test_api_streaming.py`
- Modify: `docs/AUDIOBOOKS.md`: chapter and take audio answer `Range` (206, `Content-Range`, `Accept-Ranges: bytes`).

**Interfaces:**
- Consumes: `_import`, `_wait_job` and `api` from `test_api_studio.py`; `remote_headers` from conftest. Chapter audio
  and take audio are already `FileResponse`, so these tests pin behavior and need no service change. If any of them
  fails, the fix goes in the route, not the test.

- [ ] **Step 1: Write the tests**

```python
from pathlib import Path
import json
import pytest
from conftest import remote_headers
from .test_api_studio import _import, _wait_job, api  # noqa: F401

def rendered(c, tmp_path):
    book = _import(c, tmp_path)
    job = c.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s01"]}).json()
    assert _wait_job(c, job["id"], timeout=60)["status"] == "done"
    path = Path(c.get(f"/studio/books/{book['id']}").json()["sections"][0]["rendered"]["file"])
    return f"/studio/books/{book['id']}/chapters/s01/audio", path.read_bytes()

def test_chapter_audio_answers_ranges(api):
    c, tmp_path = api
    url, data = rendered(c, tmp_path)
    r = c.get(url, headers={"Range": "bytes=0-99"})
    assert r.status_code == 206 and len(r.content) == 100 and r.content == data[:100]
    assert r.headers["content-range"] == f"bytes 0-99/{len(data)}" and r.headers["accept-ranges"] == "bytes"
    tail = c.get(url, headers={"Range": f"bytes={len(data) - 10}-"})
    assert tail.status_code == 206 and tail.content == data[-10:]
    assert c.get(url, headers={"Range": f"bytes={len(data) + 5}-"}).status_code == 416

def test_take_audio_answers_ranges(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    job = c.post(f"/studio/books/{book['id']}/takes", json={"passage": {"section_id": "s01", "start": 0, "end": 1},
                                                            "settings": {"voice": "drama3-narrator"}}).json()
    take_id = _wait_job(c, job["id"])["take_id"]
    r = c.get(f"/studio/takes/{take_id}/audio", headers={"Range": "bytes=0-9"})
    assert r.status_code == 206 and len(r.content) == 10

@pytest.mark.parametrize("via", ["serve"])
def test_ranges_reach_a_remote_caller(api, via):
    c, tmp_path = api
    url, data = rendered(c, tmp_path)
    r = c.get(url, headers={**remote_headers(via=via), "Range": "bytes=10-19"})
    assert r.status_code == 206 and r.content == data[10:20]

def test_events_reach_a_remote_caller(api):
    c, _ = api
    with c.stream("GET", "/studio/events?limit=1", headers=remote_headers()) as r:
        assert r.status_code == 200
        lines = [line for line in r.iter_lines() if line]
    assert lines[0] == "event: status" and json.loads(lines[1][6:])["caller"] == "remote"
```

- [ ] **Step 2: Run them**

Run: `uv run pytest tests/studio/test_api_streaming.py -q`
Expected: PASS. Starlette already answers ranges, and Task 2 opened the remote path.

- [ ] **Step 3: Commit**

```bash
git add tests/studio/test_api_streaming.py docs/AUDIOBOOKS.md
git commit -m "Tests: audio routes answer ranges for local and remote callers; SSE through the remote path"
```

---

### Task 12: Byte ranges in the client (app)

**Files:**
- Create: `apps/Lectern/Sources/LecternKit/Remote/RangeStreaming.swift`
- Modify: `apps/Lectern/Tests/LecternKitTests/APIClientTests.swift` `StubServer`:
  - `Reply` gains `var ranged = false`;
  - `func on(_ key: String, ranged bytes: Data, contentType: String)`;
  - `func replaceRanged(_ key: String, bytes: Data)`: swaps the body of that key's ranged reply;
  - `func calls(_ key: String) -> Int`: the requests recorded so far for `"METHOD /path"`;
  - ranged replies answer `Range: bytes=a-b` / `bytes=a-` with 206, the slice, `Content-Range: bytes a-b/total` and
    `Accept-Ranges: bytes`;
  - a range past the end gets 416;
  - with no Range header they answer 200 and the whole body.
  - Task 13 adds a per-call hook and Task 19 sequenced replies, each where it is first needed.
- Create: `apps/Lectern/Tests/LecternKitTests/RangeStreamingTests.swift`

**Interfaces:**
- Produces `public struct ByteRange: Equatable, Sendable`:
  - `start: Int64`, `end: Int64?` (inclusive; nil = to the end);
  - `header: String`, giving `"bytes=0-99"` or `"bytes=100-"`.
- Produces `public struct ContentRange: Equatable, Sendable`: `start`, `end`, `total: Int64?`. `init?(header:
  String)`, for `"bytes 0-99/1000"` and `"bytes 0-99/*"`, is declared in an **extension**, so the memberwise
  `ContentRange(start:end:total:)` the tests use stays.
- Produces `public enum RangePlan`:
  - `static let streamChunk: Int64 = 512 * 1024`;
  - `static let downloadChunk: Int64 = 8 * 1024 * 1024`;
  - `static func chunks(offset: Int64, length: Int64?, total: Int64, size: Int64) -> [ByteRange]`: consecutive ranges
    covering `[offset, min(offset + length, total))`; empty when `offset >= total`.
- Produces `public struct RangedBytes: Sendable`: `data: Data`, `range: ContentRange?`, `mimeType: String?`.
- Produces `APIClient.fetchRange(path: String, query: [URLQueryItem] = [], range: ByteRange) async throws ->
  RangedBytes`:
  - GET with a `Range` header, and `Accept` set to `*/*`;
  - a 206 parses `Content-Range`;
  - a 200 (a proxy that ignored Range) slices the body to the range and reports `ContentRange(…, total:
    data.count)`;
  - auth errors map as in Task 6.
- Produces `public struct StreamInfo: Equatable, Sendable`:
  - `length: Int64`, `mimeType: String`, `uti: String`;
  - the UTI is `AVFileType.m4a.rawValue` for `audio/mp4`, `AVFileType.mp3.rawValue` for `audio/mpeg`, else
    `AVFileType.mp4.rawValue`.
- Produces `public struct RangeStreamer: Sendable`:
  - `let path: String`, `let query: [URLQueryItem]`;
  - `init(path:query:fetch:)` takes `fetch: @escaping @Sendable (ByteRange) async throws -> RangedBytes`;
  - `init(path:query:client:)`;
  - `func info() async throws -> StreamInfo`: one `bytes=0-1` request; `RangeStreamError.noLength` without a total;
  - `func read(offset: Int64, length: Int64?, total: Int64, chunk: Int64 = RangePlan.streamChunk, deliver: @Sendable
    (Data) async -> Bool) async throws`:
    - fetches the chunks in order, handing each to `deliver`;
    - stops quietly when `deliver` returns false;
    - throws `RangeStreamError.changed` when a reply's total differs from `total`.
- Produces `public enum RangeStreamError: Error, Equatable { case noLength, changed }`.

- [ ] **Step 1: Write the failing tests**

```swift
@Suite("Range streaming") struct RangeStreamingTests {
    @Test func chunksCoverTheRequestedBytes() {
        let k: Int64 = 512 * 1024
        #expect(RangePlan.chunks(offset: 0, length: nil, total: 1_200_000, size: k).map(\.header)
                == ["bytes=0-524287", "bytes=524288-1048575", "bytes=1048576-1199999"])
        #expect(RangePlan.chunks(offset: 1000, length: 10, total: 5000, size: k).map(\.header) == ["bytes=1000-1009"])
        #expect(RangePlan.chunks(offset: 4990, length: 100, total: 5000, size: k).map(\.header) == ["bytes=4990-4999"])
        #expect(RangePlan.chunks(offset: 5000, length: nil, total: 5000, size: k).isEmpty)
    }

    @Test func contentRangesParse() {
        #expect(ContentRange(header: "bytes 0-99/1000") == ContentRange(start: 0, end: 99, total: 1000))
        #expect(ContentRange(header: "bytes 5-9/*")?.total == nil && ContentRange(header: "items 1-2/3") == nil)
    }

    @Test func aStreamReadsEveryByteWithTheKeyInTheHeader() async throws {
        let bytes = Data((0..<1_300_000).map { UInt8($0 % 251) })
        let server = StubServer(); await server.on("GET /studio/books/b_1/chapters/s01/audio", ranged: bytes, contentType: "audio/mp4")
        let streamer = RangeStreamer(path: "/studio/books/b_1/chapters/s01/audio", client: remoteClient(server))
        let info = try await streamer.info()
        #expect(info.length == 1_300_000 && info.uti == AVFileType.m4a.rawValue)
        let got = Locked(Data())
        try await streamer.read(offset: 0, length: nil, total: info.length) { data in got.withLock { $0.append(data) }; return true }
        #expect(got.value == bytes)
        for req in await server.requests {
            #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer k-123")
            #expect(req.value(forHTTPHeaderField: "Range")?.hasPrefix("bytes=") == true && req.url?.query == nil)
        }
    }

    @Test func aFileReplacedMidStreamIsReported() async throws {
        let server = StubServer(); let path = "/studio/books/b_1/chapters/s01/audio"
        await server.on("GET \(path)", ranged: Data(count: 1_100_000), contentType: "audio/mp4")
        let streamer = RangeStreamer(path: path, client: remoteClient(server))
        let total = try await streamer.info().length
        await #expect(throws: RangeStreamError.changed) {
            try await streamer.read(offset: 0, length: nil, total: total) { _ in
                await server.replaceRanged("GET \(path)", bytes: Data(count: 900_000)); return true
            }
        }
    }

    @Test func aProxyThatIgnoresRangesStillWorks() async throws {
        let server = StubServer()
        await server.on("GET /studio/takes/t_1/audio", bytes: Data((0..<100).map(UInt8.init)), contentType: "audio/mp4")
        let r = try await remoteClient(server).fetchRange(path: "/studio/takes/t_1/audio", range: ByteRange(start: 10, end: 19))
        #expect(r.data == Data((10..<20).map(UInt8.init)) && r.range == ContentRange(start: 10, end: 19, total: 100))
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path apps/Lectern --filter RangeStreamingTests` → FAIL (does not compile).

- [ ] **Step 3: Implement** as in Interfaces.

- [ ] **Step 4: Run to see them pass**, then the whole app suite.

- [ ] **Step 5: Commit**

```bash
git add apps/Lectern
git commit -m "App: byte-range reads with the key in the header (stream chunks, proxy fallback, change detection)"
```

---

### Task 13: Streaming audio through AVAssetResourceLoader (app)

**Files:**
- Create: `apps/Lectern/Sources/LecternKit/Remote/StreamingAudio.swift`
- Modify: `apps/Lectern/Sources/LecternKit/AudioPlayer.swift`:
  - `load(asset:retaining:source:item:title:startAt:autoplay:)`;
  - `load(file:)` calls it;
  - `public private(set) var source: AudioSource?`;
  - a strong `streamLoader` reference, released by `stop()` and by the next load.
- Modify: `apps/Lectern/Tests/LecternKitTests/APIClientTests.swift` `StubServer`: `func onRequest(_ hook: @escaping
  @Sendable (isolated StubServer, URLRequest) -> Void)`. It runs after each request is recorded and before the
  failure or reply is looked up, so it may change the table (`replaceRanged`, `on`) or call `failAll` for that very
  request.
- Create: `apps/Lectern/Tests/LecternKitTests/StreamingAudioTests.swift`

**Interfaces:**
- Consumes: Task 12's `RangeStreamer`, `StreamInfo`, `RangePlan.streamChunk`.
- Produces `public enum AudioSource: Equatable, Sendable { case file(URL), stream(path: String), download(path:
  String) }`. It is declared here; Task 14 adds the resolver.
- Produces `public enum StreamingAudio`:
  - `static let scheme = "lectern-stream"`;
  - `static func url(forPath path: String) -> URL`: `lectern-stream://studio<path>`;
  - `static func path(of url: URL) -> String?`;
  - `@MainActor static func asset(path: String, client: APIClient, onChanged: (@MainActor @Sendable () -> Void)? =
    nil) -> (asset: AVURLAsset, loader: AnyObject)`.
- Produces `final class StreamingResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable`:
  - `init(streamer: RangeStreamer, onChanged: (@MainActor @Sendable () -> Void)?)`;
  - the first `RangeStreamError.changed` (the Studio re-rendered the file mid-stream) calls `onChanged` once, on the
    main actor, and fails that loading request; later requests fail without calling it again;
  - the delegate queue is `DispatchQueue(label: "local.lectern.stream")`;
  - `shouldWaitForLoadingOfRequestedResource` returns true and starts one `Task` per loading request, kept by
    `ObjectIdentifier`;
  - the content information request gets `info()`, fetched once and cached: `contentType = uti`, `contentLength =
    length`, `isByteRangeAccessSupported = true`;
  - the data request is read from `currentOffset` (or `requestedOffset`), with `length = requestsAllDataToEndOfResource
    ? nil : requestedLength`; each chunk goes to `dataRequest.respond(with:)`, then `finishLoading()`;
  - errors call `finishLoading(with:)`;
  - `didCancel` cancels that task;
  - non-Sendable AVFoundation requests are boxed in an `@unchecked Sendable` wrapper.
- Produces `AudioPlayer.load(asset: AVURLAsset, retaining loader: AnyObject?, source: AudioSource, item: Item, title:
  String, startAt: Double = 0, autoplay: Bool = true)`. Waveforms stay file-only: `load(file:waveform:)` still computes
  one, and a streamed take has none.

- [ ] **Step 1: Write the failing tests**

```swift
@Suite("Streaming audio") struct StreamingAudioTests {
    /// AAC in an .m4a, written with AVAudioFile (no fixture file, no ffmpeg). The file is closed before it is read:
    /// AVAudioFile writes the moov atom on close, so reading it while open gives an unplayable file.
    private func m4a(seconds: Double = 2) throws -> Data {
        let url = tempDir().appending(path: "tone.m4a")
        let frames = AVAudioFrameCount(44_100 * seconds)
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                                                                  AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1])
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
            buffer.frameLength = frames
            for i in 0..<Int(frames) { buffer.floatChannelData![0][i] = 0.2 * sin(Float(i) * 0.05) }
            try file.write(from: buffer)
            file.close()
        }
        return try Data(contentsOf: url)
    }

    @Test func streamURLsCarryNoKeyAndRoundTrip() {
        let url = StreamingAudio.url(forPath: "/studio/books/b_1/chapters/s01/audio")
        #expect(url.absoluteString == "lectern-stream://studio/studio/books/b_1/chapters/s01/audio")
        #expect(StreamingAudio.path(of: url) == "/studio/books/b_1/chapters/s01/audio")
    }

    @MainActor @Test func aStreamedChapterPlaysWithItsDuration() async throws {
        let server = StubServer()
        await server.on("GET /studio/books/b_1/chapters/s01/audio", ranged: try m4a(), contentType: "audio/mp4")
        let (asset, loader) = StreamingAudio.asset(path: "/studio/books/b_1/chapters/s01/audio", client: remoteClient(server))
        let seconds = try await asset.load(.duration).seconds
        #expect(abs(seconds - 2.0) < 0.15)
        _ = loader
        let reqs = await server.requests
        #expect(!reqs.isEmpty && reqs.allSatisfy { $0.value(forHTTPHeaderField: "Range") != nil })
        #expect(reqs.allSatisfy { !($0.url?.absoluteString.contains("k-123") ?? true) })
    }

    @MainActor @Test func aStreamWhoseFileIsReplacedReportsTheChange() async throws {
        let server = StubServer(); let path = "/studio/books/b_1/chapters/s01/audio"
        let (two, three) = (try m4a(seconds: 2), try m4a(seconds: 3))
        await server.on("GET \(path)", ranged: two, contentType: "audio/mp4")
        await server.onRequest { server, _ in      // the 2nd request (the first data read, after info) sees a new file
            if server.calls("GET \(path)") == 2 { server.replaceRanged("GET \(path)", bytes: three) }
        }
        let changed = Locked(0)
        let (asset, loader) = StreamingAudio.asset(path: path, client: remoteClient(server)) { changed.withLock { $0 += 1 } }
        _ = try? await asset.load(.duration)
        _ = loader
        #expect(changed.value == 1)
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path apps/Lectern --filter StreamingAudioTests` → FAIL (does not compile).

- [ ] **Step 3: Implement** as in Interfaces.

- [ ] **Step 4: Run to see them pass**, then the whole app suite.

- [ ] **Step 5: Commit**

```bash
git add apps/Lectern
git commit -m "App: stream chapter and take audio with Range requests (AVAssetResourceLoader)"
```

---

### Task 14: Playback goes through the right source; read-along online (app)

**Files:**
- Create: `apps/Lectern/Sources/LecternKit/Remote/AudioSource.swift`: `AudioSourcing`, and
  `AppState.play(_:item:title:startAt:autoplay:waveform:)`.
- Modify: `apps/Lectern/Sources/LecternKit/AppState.swift`:
  - `play(take:)`, through `AudioSourcing.take` (remote takes stream; `prefetchComparison` skips remote);
  - `playChapter(bookID:sectionID:title:)`.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/ReaderState.swift`:
  - `playReader`: through `AudioSourcing.chapter`; a `.stream` passes `onChanged`;
  - new `reloadChangedChapter`.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/ReaderModel.swift`: `ReaderDocument.resumeTime(after:at:)`.
- Create: `apps/Lectern/Tests/LecternKitTests/PlaybackRoutingTests.swift`
- Modify: `docs/AUDIOBOOKS.md` "Using the Studio from another Mac": listening streams (play within ~2 s, seek
  anywhere); read-along and live reading work as on the Studio.

**Interfaces:**
- Consumes: Task 13 (`AudioSource`, `StreamingAudio.asset`, `AudioPlayer.load(asset:…)`).
- Produces `public enum AudioSourcing`:
  - `static func chapter(localFile: String?, route: String?, remote: Bool, downloaded: URL? = nil, isReadable:
    (String) -> Bool = { FileManager.default.isReadableFile(atPath: $0) }) -> AudioSource?`. In order:
    1. `downloaded` → `.file`;
    2. remote with a route → `.stream(route)`. A remote client never opens `localFile`: it is a path on the Studio.
    3. local with a readable `localFile` → `.file`;
    4. local with a route → `.download(route)`;
    5. else nil.
  - `static func take(route: String, remote: Bool) -> AudioSource`: `.stream` when remote, else `.download`.
- Produces `AppState.play(_ source: AudioSource, item: AudioPlayer.Item, title: String, startAt: Double = 0, autoplay:
  Bool = true, waveform: Bool = false) async throws`:
  - `.file` loads the file;
  - `.download` calls `client.downloadAudio(path:)` then loads the file;
  - `.stream` calls `StreamingAudio.asset(path:client:onChanged:)` then `player.load(asset:…)`;
  - it gains a last parameter `onChanged: (@MainActor @Sendable () -> Void)? = nil`, passed to a stream.
- Part 3 passes `downloaded:`; this task always passes nil.
- Produces `ReaderDocument.resumeTime(after old: ReaderDocument, at seconds: Double) -> Double`:
  - It finds the sentence playing at `seconds` in `old`: the `PlaybackCursor` segment, then the last sentence of that
    segment with `t0 <= seconds`.
  - It finds the same paragraph in `self` by `paragraphId` and returns that sentence index's `t0`, through
    `startTime(segment:target: .sentence(i))`. Failing that, the paragraph's `startS`; else 0.
  - The book's words never change, so a re-render has the same paragraphs and sentences, with new times.
- Produces `AppState.reloadChangedChapter(bookID: String, sectionID: String, at seconds: Double) async -> Double?`, for
  a chapter re-rendered while it streams:
  1. Keeps the old document and drops `readings[key]`.
  2. `await loadReading(bookID:sectionID:)` fetches the new reading.
  3. `player.stop()`, so `playReader` loads the new stream rather than seeking in the failed item.
  4. `playReader(new, at: new.resumeTime(after: old, at: seconds))`.
  5. Returns that time, or nil when the chapter no longer plays.
- `playReader`'s `onChanged` is `{ [weak self] in Task { await self?.reloadChangedChapter(bookID:sectionID:at:
  self?.player.currentTime ?? 0) } }`. The loader calls it at most once per stream, so a reload never loops.

- [ ] **Step 1: Write the failing tests**

```swift
@MainActor @Suite("Playback routing") struct PlaybackRoutingTests {
    @Test func sourcesForChaptersAndTakes() {
        let route = "/studio/books/b_1/chapters/s01/audio", here = URL(fileURLWithPath: "/tmp/d.m4a")
        #expect(AudioSourcing.chapter(localFile: "/Studio/x.m4a", route: route, remote: true, isReadable: { _ in true }) == .stream(path: route))
        #expect(AudioSourcing.chapter(localFile: "/Studio/x.m4a", route: route, remote: false, isReadable: { _ in true }) == .file(URL(fileURLWithPath: "/Studio/x.m4a")))
        #expect(AudioSourcing.chapter(localFile: "/Studio/x.m4a", route: route, remote: false, isReadable: { _ in false }) == .download(path: route))
        #expect(AudioSourcing.chapter(localFile: nil, route: route, remote: true, downloaded: here) == .file(here))
        #expect(AudioSourcing.chapter(localFile: nil, route: nil, remote: true) == nil)
        #expect(AudioSourcing.take(route: "/studio/takes/t_1/audio", remote: true) == .stream(path: "/studio/takes/t_1/audio"))
    }

    @Test func aRemoteReaderStreamsEvenWhenTheStudioPathExistsHere() async throws {
        let here = tempDir().appending(path: "same-path.m4a")
        try Data("not the studio's file".utf8).write(to: here)
        var reading = try decodeFixture(SectionReading.self, "reading_words"); reading.audio?.file = here.path
        let server = StubServer()
        let state = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil))
        await state.playReader(ReaderDocument(bookID: "b_ab12cd34", reading: reading), at: 0)
        #expect(state.player.source == .stream(path: "/studio/books/b_ab12cd34/chapters/s05/audio"))
    }

    /// One paragraph of three sentences; `starts` are their `t0` in the render `jobID`.
    private static func reading(jobID: String, starts: [Double]) -> SectionReading {
        let sentences = starts.enumerated().map { i, t in TextTiming(start: i * 5, end: i * 5 + 4, t0: t, t1: t + 3) }
        let segment = TakeSegment(paragraphId: "p1", startS: 0, endS: starts.last! + 3, text: "One. Two. Six.", cues: [],
                                  sentences: sentences)
        return SectionReading(sectionId: "s01", rendered: true,
                              audio: ReadingAudio(file: "/Studio/x.m4a", url: "/studio/books/b_1/chapters/s01/audio",
                                                  durationS: starts.last! + 3, jobId: jobID),
                              timing: .sentences, segments: [segment])
    }

    @Test func aChapterReRenderedWhileStreamingResumesAtTheSameSentence() async throws {
        let old = Self.reading(jobID: "j_1", starts: [0, 4.0, 8.0])
        let new = Self.reading(jobID: "j_2", starts: [0, 5.5, 11.0])        // re-rendered slower
        let server = StubServer()
        await server.on("GET /studio/books/b_1/sections/s01/reading",
                        json: String(decoding: try StudioJSON.encoder().encode(new), as: UTF8.self))
        let state = AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil))
        state.readings["b_1/s01"] = old
        let resumed = await state.reloadChangedChapter(bookID: "b_1", sectionID: "s01", at: 6.0)   // in sentence 2
        #expect(resumed == 5.5)
        #expect(state.readings["b_1/s01"]?.audio?.jobId == "j_2")
        #expect(state.player.source == .stream(path: "/studio/books/b_1/chapters/s01/audio"))
        let (o, n) = (ReaderDocument(bookID: "b_1", reading: old), ReaderDocument(bookID: "b_1", reading: new))
        #expect(n.resumeTime(after: o, at: 9.0) == 11.0 && n.resumeTime(after: o, at: 0.5) == 0)
    }

    @Test func aRemoteTakeStreams() async throws {
        let take = try decodeFixture(Take.self, "take")
        let state = AppState(client: remoteClient(StubServer()), readerMemory: ReaderMemory(defaults: nil))
        await state.play(take: take)
        #expect(state.player.source == .stream(path: take.audioUrl!))
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path apps/Lectern --filter PlaybackRoutingTests` → FAIL.

- [ ] **Step 3: Implement**, then write the docs paragraph.

- [ ] **Step 4: Run to see them pass**, then the whole app suite.

- [ ] **Step 5: Commit**

```bash
git add apps/Lectern docs/AUDIOBOOKS.md
git commit -m "App: remote chapters and takes stream; a re-render mid-stream resumes at the same sentence"
```

---

### Task 15: Part 2 boundary

**Files:**
- Modify: `PROJECT.md`: `Remote/RangeStreaming.swift`, `StreamingAudio.swift`, `AudioSource.swift`.
- Modify: the spec: append "Decisions made in the build (Part 2)":
  - 512 KiB stream chunks;
  - a 200 reply to a Range request is sliced;
  - a length change mid-stream reloads the chapter's reading and stream and resumes at the same sentence;
  - remote takes stream with no waveform;
  - a remote reader never opens `audio.file`.

- [ ] **Step 1:** Run `uv run pytest -q && swift test --package-path apps/Lectern && uv run python
  scripts/rename_to_lectern.py --check`. Expected: all pass, and the rename check finds nothing.

- [ ] **Step 2: Snapshots.** Part 2 changes no screen. Build, run `--demo --snapshot` into a fresh
  `mktemp -d /private/tmp/lectern-snap-part2.XXXX`, and confirm it completes. Copy nothing unless a PNG differs from
  `results/app/`; if one does, move the old one to `results/app/_archive/pre-remote-part2/` and copy the new one.

- [ ] **Step 3: Commit, push, point the part branch**

```bash
git add -A PROJECT.md docs results
git commit -m "Part 2 (streaming): project map and build decisions"
git push origin feature/remote-client
git branch -f feature/remote-part2 HEAD && git push -f origin feature/remote-part2
```

---

# Part 3 — Offline library (spec §5, §4 offline; `/source`; served pages per section; last-write-wins)

### Task 16: The stored copy, and files fetched to disk (both sides)

**Files:**
- Modify: `src/lectern/studio/api.py`: `GET /books/{book_id}/source`.
- Modify: `tests/studio/test_api_studio.py`
- Modify: `apps/Lectern/Sources/LecternKit/Remote/RangeStreaming.swift`: `APIClient.downloadFile`, and `rawJSON`.
- Create: `apps/Lectern/Tests/LecternKitTests/DownloadFileTests.swift`
- Modify: `docs/AUDIOBOOKS.md`: the `/source` line.

**Interfaces:**
- Produces `GET /studio/books/{book_id}/source` (local and remote callers):
  - unknown book → 404;
  - otherwise a `FileResponse` of `books/<id>/source.epub` (`application/epub+zip`) or `source.pdf`
    (`application/pdf`), with `filename=source<ext>`; it is Range-capable;
  - no stored copy → 404 "This book's stored copy is missing.".
- Produces `APIClient.downloadFile(path: String, query: [URLQueryItem] = [], to destination: URL, chunk: Int64 =
  RangePlan.downloadChunk, progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws -> Int64`:
  - `RangeStreamer.info`, then `read` with `chunk`;
  - appends to `<destination>.part`, created 0600 (its parent directory 0700 when created);
  - renames onto `destination` and returns the byte count;
  - removes the `.part` on any error, cancellation included.
- Produces `APIClient.rawJSON(path: String) async throws -> Data`: the GET body as served (offline copies keep the
  service's own JSON).

- [ ] **Step 1: Write the failing tests**

```python
def test_source_returns_the_stored_copy(api):
    from conftest import remote_headers
    c, tmp_path = api
    path = make_epub(tmp_path, [("Chapter 1", [P1])], name="src.epub")
    book = c.post("/studio/books", json={"path": str(path)}).json()
    r = c.get(f"/studio/books/{book['id']}/source", headers=remote_headers())
    assert r.status_code == 200 and r.content == path.read_bytes() and r.headers["content-type"] == "application/epub+zip"
    assert c.get(f"/studio/books/{book['id']}/source", headers={"Range": "bytes=0-3"}).content == b"PK\x03\x04"
    (tmp_path / "studio" / "books" / book["id"] / "source.epub").unlink()
    assert c.get(f"/studio/books/{book['id']}/source").status_code == 404
    assert c.get("/studio/books/b_nope/source").status_code == 404
```

```swift
@Suite("Files to disk") struct DownloadFileTests {
    @Test func aFileArrivesWholeAndPrivate() async throws {
        let bytes = Data((0..<300_000).map { UInt8($0 % 253) })
        let server = StubServer(); await server.on("GET /studio/books/b_1/source", ranged: bytes, contentType: "application/epub+zip")
        let dest = tempDir().appending(path: "book/source.epub")
        let n = try await remoteClient(server).downloadFile(path: "/studio/books/b_1/source", to: dest, chunk: 100_000)
        #expect(n == 300_000 && (try Data(contentsOf: dest)) == bytes)
        #expect(try FileManager.default.attributesOfItem(atPath: dest.path)[.posixPermissions] as? Int == 0o600)
        #expect(!FileManager.default.fileExists(atPath: dest.path + ".part"))
    }

    @Test func aFailedDownloadLeavesNoPart() async throws {
        let server = StubServer()
        await server.on("GET /studio/books/b_1/source", status: 500, json: #"{"error":{"message":"boom"}}"#)
        let dest = tempDir().appending(path: "source.epub")
        await #expect(throws: (any Error).self) { _ = try await remoteClient(server).downloadFile(path: "/studio/books/b_1/source", to: dest) }
        #expect(!FileManager.default.fileExists(atPath: dest.path) && !FileManager.default.fileExists(atPath: dest.path + ".part"))
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `uv run pytest tests/studio/test_api_studio.py -k source -q` and `swift test --package-path apps/Lectern --filter
DownloadFileTests` → FAIL.

- [ ] **Step 3: Implement.**

- [ ] **Step 4: Run to see them pass**, then both suites.

- [ ] **Step 5: Commit**

```bash
git add src/lectern/studio/api.py tests apps/Lectern docs/AUDIOBOOKS.md
git commit -m "GET /studio/books/{id}/source; the app fetches files to disk in ranges"
```

---

### Task 17: Last-write-wins for reading status and tags (both sides)

**Files:**
- Modify: `src/lectern/studio/library.py`: the `changed_at` argument on `patch` and `batch`.
- Modify: `src/lectern/studio/library_api.py`:
  - `PatchBody` and `BatchBody` gain `changed_at: float | None = Field(default=None, ge=0)`;
  - items gain `"updated_at"`;
  - answers gain `"stale"`.
- Modify: `tests/studio/test_library.py`, `tests/studio/test_api_library.py`
- Modify: `apps/Lectern/Sources/LecternKit/Models.swift`: `LibraryItem.updatedAt: Double?` and `stale: Bool`, both
  lenient (default nil / false); `init` gains `updatedAt: Double? = nil, stale: Bool = false`.
- Modify: `apps/Lectern/Sources/LecternKit/APIClient.swift`: `patchLibrary`.
- Create: `apps/Lectern/Tests/LecternKitTests/Fixtures/library_item_stale.json`: key and `book_id` `b_off1`, status
  `reading`, `updated_at` 2000, `stale` true (Task 22 reuses it).
- Modify: `apps/Lectern/Tests/LecternKitTests/DecodingTests.swift`, `RemoteClientTests.swift`
- Modify: `docs/AUDIOBOOKS.md` "The library API": `changed_at`, `updated_at`, `stale`.

**Interfaces:**
- Produces `Library.patch(key, *, status=KEEP, tags=None, opened=False, now=None, changed_at: float | None = None) ->
  dict`:
  - when `changed_at` is not None and the stored record's `updated_at` is newer (strictly greater), nothing changes,
    and the returned copy carries `"stale": True`;
  - otherwise the change applies and `updated_at` becomes `changed_at`, or `now` when there is none;
  - `opened` still only stamps `last_opened_at`.
- Produces `Library.batch(keys, *, status=KEEP, add_tags=(), remove_tags=(), now=None, changed_at=None) -> dict[str,
  dict]`: the same comparison per key.
- Produces on the wire:
  - library items include `"updated_at"` (the record's, or null);
  - `PATCH /library/{key}` answers `{**item, "stale": bool}`;
  - `POST /library/batch` answers `{"items": [{**item, "stale": bool}, …]}`;
  - without `changed_at` a change applies as today, with `stale: false`.
- Produces `APIClient.patchLibrary(_ key: String, status: ReadingStatus??, tags: [String]?, changedAt: Double?) async
  throws -> LibraryItem`. The body:
  - `status` only when `.some` (an explicit null clears it);
  - `tags` when non-nil;
  - `changed_at` when non-nil.

- [ ] **Step 1: Write the failing tests**

```python
# tests/studio/test_library.py
def test_an_older_change_never_overwrites_a_newer_one(store):
    lib = Library(store)
    assert lib.patch("b_1", status="reading", changed_at=2000.0)["updated_at"] == 2000.0
    stale = lib.patch("b_1", status="finished", changed_at=1000.0)
    assert stale["stale"] is True and lib.record("b_1")["status"] == "reading"
    assert lib.patch("b_1", tags=["X"], changed_at=3000.0).get("stale") is not True
    assert lib.record("b_1") == {"status": "reading", "tags": ["X"], "updated_at": 3000.0, "last_opened_at": None}
```

```python
# tests/studio/test_api_library.py
def test_library_changes_compare_their_times(lib_api):
    c, tmp_path, ab = lib_api
    book = c.post("/studio/books", json={"path": str(make_epub_folder(tmp_path, [("C", [P1])], name="M.epub", title="M"))}).json()
    key = book["id"]
    assert c.patch(f"/studio/library/{key}", json={"status": "reading", "changed_at": 2000}).json()["stale"] is False
    r = c.patch(f"/studio/library/{key}", json={"status": "finished", "changed_at": 1000}).json()
    assert (r["stale"], r["status"], r["updated_at"]) == (True, "reading", 2000)
    now = c.patch(f"/studio/library/{key}", json={"tags": ["Later"]}).json()
    assert now["stale"] is False and now["updated_at"] > 2000                # no changed_at: as today
    items = c.post("/studio/library/batch", json={"keys": [key], "status": "abandoned", "changed_at": 1500}).json()["items"]
    assert items[0]["stale"] is True and items[0]["status"] == "reading"
    assert next(i for i in c.get("/studio/library").json()["items"] if i["key"] == key)["updated_at"] == now["updated_at"]
```

```swift
// DecodingTests.swift
@Test func libraryItemsCarryTheirChangeTimeAndStaleness() throws {
    let item = try decodeFixture(LibraryItem.self, "library_item_stale")
    #expect(item.updatedAt == 2000 && item.stale)
    let old = try decodeFixture(LibraryInfo.self, "library").items[0]
    #expect(old.updatedAt == nil && !old.stale)
}
// RemoteClientTests.swift
@Test func patchingWithATimeSendsIt() async throws {
    let server = StubServer(); try await server.on("PATCH /studio/library/b_off1", fixture: "library_item_stale")
    _ = try await remoteClient(server).patchLibrary("b_off1", status: .some(nil), tags: nil, changedAt: 1500)
    let body = try #require(bodyJSON(await server.last))
    #expect(body["status"] is NSNull && body["changed_at"] as? Double == 1500 && body["tags"] == nil)
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `uv run pytest tests/studio/test_library.py tests/studio/test_api_library.py -q` and
`swift test --package-path apps/Lectern --filter "DecodingTests|RemoteClientTests"` → FAIL.

- [ ] **Step 3: Implement.**

- [ ] **Step 4: Run to see them pass**, then both suites.

- [ ] **Step 5: Commit**

```bash
git add src/lectern/studio tests apps/Lectern docs/AUDIOBOOKS.md
git commit -m "Library: changed_at last-write-wins, updated_at on items, stale answers"
```

---

### Task 18: The offline store (app)

**Files:**
- Create: `apps/Lectern/Sources/LecternKit/Offline/OfflineStore.swift`
- Modify: `apps/Lectern/Sources/LecternKit/Format.swift`: `Format.bytes`.
- Create: `apps/Lectern/Tests/LecternKitTests/OfflineStoreTests.swift`
- Modify: `apps/Lectern/Tests/LecternKitTests/RemoteTestSupport.swift`: the offline helpers below.

**Interfaces:**
- Produces the layout under `root = <base>/<server-key>/`:
  - spec files, per `<book_id>/`:
    - `book.json` (raw `GET /studio/books/{id}`);
    - `cover`;
    - `pages/<sid>.html` (raw `GET /studio/books/{id}/pages/{sid}`, with the `data-pid` marks);
    - `source/` (the stored EPUB extracted with `/usr/bin/ditto -x -k`; resources only);
    - `chapters/<sid>.m4a` and `chapters/<sid>.reading.json`;
    - `manifest.json`.
  - additions (my call): `sections/<sid>.json` per book (raw section text, so the text view works for every chapter
    offline, PDFs included); `library.json`, `pending.json` and `queue.json` per server.
- Produces `public struct OfflineChapter: Codable, Equatable, Sendable`: `jobId`, `bytes: Int64`, `durationS`, `timing:
  ReadingTiming`, `downloadedAt`.
- Produces `public struct OfflineManifest: Codable, Equatable, Sendable`:
  - `bookId`, `source: String` (`epub|pdf`), `downloadedAt: Double`;
  - `pages: [String: String]`: sid → the page's EPUB path as served in `X-Epub-Path`;
  - `chapters: [String: OfflineChapter]`.
- Produces `public enum DownloadBadge: Equatable, Sendable`, with `title` as given:

| Case | `title` |
|---|---|
| `downloaded` | "Downloaded" |
| `partly(downloaded: Int, rendered: Int)` | "Partly downloaded" |
| `updating` | "Updating…" |
| `updateAvailable(Int)` | "Update available" |

- Produces `public struct OfflineStore: Sendable`:
  - `static var defaultBase: URL`, i.e. `~/Library/Application Support/Lectern/Offline`;
  - `init(baseURL: URL, base: URL)`: `base` has no default, so no caller reaches the real folder by accident. The
    init only computes paths and does no file I/O; folders appear with the first write. Only the running app in
    remote mode passes `defaultBase` (Task 21).
  - `let root: URL`;
  - `static func serverKey(for baseURL: URL) -> String`: the first 16 hex characters of SHA-256 over
    `scheme://host[:port]`, lowercased, with the default port dropped and any path and trailing slash ignored;
  - `func write(_ data: Data, _ rel: String, bookID: String) throws`:
    - creates the folders 0700;
    - writes `<rel>.part` 0600 and renames it into place;
  - `manifest(bookID:)` and `saveManifest(_:)`;
  - `bookIDs() -> [String]`, which counts only books with a manifest;
  - `book(id:) -> Book?`;
  - `sectionText(bookID:sectionID:) -> SectionText?`;
  - `reading(bookID:sectionID:) -> SectionReading?`;
  - `chapterAudio(bookID:sectionID:) -> URL?`: nil unless the manifest's `jobId` equals the stored reading's
    `audio.jobId` and the m4a exists;
  - `page(bookID:sectionID:) -> (data: Data, location: String)?`, where `location =
    "/studio/books/<id>/epub/<manifest.pages[sid]>"`;
  - `resource(bookID:epubPath:) -> (Data, String)?`:
    - the path is percent-decoded and resolved under `source/`, following symlinks;
    - only CSS, images and fonts, judged by `BookPageScheme.mimeType(forPath:)` (`text/css`, `image/*`, `font/*`);
    - anything outside `source/` or of another type → nil;
  - `cover(bookID:) -> Data?`;
  - `staleChapters(bookID:book:) -> [String]`: sids whose `book.sections[...].rendered?.jobId` is non-nil and differs
    from the manifest's;
  - `badge(bookID:book:updating:) -> DownloadBadge?`;
  - `size(bookID:) -> Int64`, `totalSize() -> Int64`;
  - `remove(bookID:) throws`;
  - `discardPartials(bookID:)`: deletes, anywhere under the book, `*.part` files, staged chapter audio
    (`chapters/*.next.m4a`) and `source.part/` (Task 19's staging names);
  - `saveLibrary(_:)` and `library() -> LibraryInfo?`.
- Produces `Format.bytes(_ n: Int64) -> String`: `ByteCountFormatter`, `.file` style, so `18_400_000` → "18.4 MB".
- Adds to `RemoteTestSupport.swift` (`tempDir()` is already there):
  - `offlineBook(id: String = "b_off1", rendered: [String: String]) -> Book`: sections `s01`, `s02` and `s03`; those
    in `rendered` get `RenderedChapter(file: "/Studio/x.m4a", durationS: 2, finishedAt: 0, jobId: <job>)`;
  - `offlineReading(_ sid: String, jobID: String, timing: ReadingTiming = .words) -> SectionReading`: one segment, and
    `audio.url = "/studio/books/b_off1/chapters/<sid>/audio"`;
  - `encoded(_ value: some Encodable) -> Data`, through `StudioJSON.encoder()`;
  - `tinyEPUB() throws -> Data`: a folder with `META-INF/container.xml`, `OEBPS/ch1.xhtml` and
    `OEBPS/css/style.css`, zipped with `ditto -c -k`.

- [ ] **Step 1: Write the failing tests**

```swift
@Suite("Offline store") struct OfflineStoreTests {
    @Test func oneStudioOneStore() {
        let a = OfflineStore.serverKey(for: URL(string: "https://Studio.example.ts.net/")!)
        #expect(a == OfflineStore.serverKey(for: URL(string: "https://studio.example.ts.net")!))
        #expect(a == OfflineStore.serverKey(for: URL(string: "https://studio.example.ts.net:443")!))
        #expect(a != OfflineStore.serverKey(for: URL(string: "http://127.0.0.1:8000")!) && a.count == 16)
    }

    @Test func makingAStoreTouchesNoDisk() {
        let base = tempDir().appending(path: "never")
        _ = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: base)
        #expect(!FileManager.default.fileExists(atPath: base.path))
    }

    @Test func writesArePrivateAtomicAndInsideTheBook() throws {
        let store = OfflineStore(baseURL: URL(string: "https://studio.example.ts.net")!, base: tempDir())
        try store.write(Data("x".utf8), "chapters/s01.m4a", bookID: "b_off1")
        let file = store.root.appending(path: "b_off1/chapters/s01.m4a")
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.attributesOfItem(atPath: store.root.appending(path: "b_off1").path)[.posixPermissions] as? Int == 0o700)
        #expect(!FileManager.default.fileExists(atPath: file.path + ".part"))
    }

    @Test func aChapterCountsOnlyWhenItsTimingsMatchItsAudio() throws {
        let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: tempDir())
        try store.write(Data("a".utf8), "chapters/s01.m4a", bookID: "b_off1")
        try store.write(encoded(offlineReading("s01", jobID: "j_1")), "chapters/s01.reading.json", bookID: "b_off1")
        var m = OfflineManifest(bookId: "b_off1", source: "epub", downloadedAt: 1, pages: [:],
                                chapters: ["s01": OfflineChapter(jobId: "j_1", bytes: 1, durationS: 2, timing: .words, downloadedAt: 1)])
        try store.saveManifest(m)
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s01") != nil)
        m.chapters["s01"]?.jobId = "j_0"; try store.saveManifest(m)
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s01") == nil)
    }

    @Test func staleAndBadges() throws {
        let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: tempDir())
        let stored = OfflineChapter(jobId: "j_1", bytes: 1, durationS: 2, timing: .words, downloadedAt: 1)
        try store.saveManifest(OfflineManifest(bookId: "b_off1", source: "epub", downloadedAt: 1, pages: [:],
                                               chapters: ["s01": stored, "s02": stored]))
        let book = offlineBook(rendered: ["s01": "j_2", "s02": "j_1", "s03": "j_1"])
        #expect(store.staleChapters(bookID: "b_off1", book: book) == ["s01"])
        #expect(store.badge(bookID: "b_off1", book: book, updating: false) == .updateAvailable(1))
        #expect(store.badge(bookID: "b_off1", book: offlineBook(rendered: ["s01": "j_1", "s02": "j_1", "s03": "j_1"]), updating: false)
                == .partly(downloaded: 2, rendered: 3))
        #expect(store.badge(bookID: "b_off1", book: offlineBook(rendered: ["s01": "j_1", "s02": "j_1"]), updating: false) == .downloaded)
        #expect(store.badge(bookID: "b_off1", book: book, updating: true) == .updating)
        #expect(store.staleChapters(bookID: "b_off1", book: offlineBook(rendered: [:])).isEmpty)   // gone on the Studio: keep
    }

    @Test func resourcesStayInsideTheSource() throws {
        let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: tempDir())
        try store.write(Data("body{}".utf8), "source/OEBPS/css/style.css", bookID: "b_off1")
        try store.write(Data("<html/>".utf8), "source/OEBPS/ch1.xhtml", bookID: "b_off1")
        try store.write(Data("a{}".utf8), "x.css", bookID: "b_off1")             // in the book, but outside source/
        let outside = tempDir().appending(path: "outside.css"); try Data("b{}".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: store.root.appending(path: "b_off1/source/OEBPS/css/evil.css"),
                                                   withDestinationURL: outside)
        #expect(store.resource(bookID: "b_off1", epubPath: "OEBPS/css/style.css")?.1 == "text/css")
        // Every bad path has an allowed extension and names a real file, so only confinement can refuse it.
        for bad in ["OEBPS/css/evil.css", "../x.css", "OEBPS/%2E%2E/%2E%2E/x.css", "OEBPS/../../x.css", outside.path] {
            #expect(store.resource(bookID: "b_off1", epubPath: bad) == nil, "\(bad)")
        }
        #expect(store.resource(bookID: "b_off1", epubPath: "OEBPS/ch1.xhtml") == nil)  // pages come from pages/, not here
    }

    @Test func removeAndSizes() throws {
        let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: tempDir())
        try store.write(Data(count: 10), "cover", bookID: "b_off1")
        try store.write(Data(count: 20), "chapters/s01.m4a", bookID: "b_off1")
        #expect(store.size(bookID: "b_off1") == 30 && store.totalSize() == 30)
        try store.saveManifest(OfflineManifest(bookId: "b_off1", source: "epub", downloadedAt: 1, pages: [:], chapters: [:]))
        #expect(store.bookIDs() == ["b_off1"])
        try store.remove(bookID: "b_off1"); #expect(store.bookIDs().isEmpty && store.totalSize() == 0)
        #expect(Format.bytes(18_400_000) == "18.4 MB")
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path apps/Lectern --filter OfflineStoreTests` → FAIL.

- [ ] **Step 3: Implement.**

- [ ] **Step 4: Run to see them pass**, then the whole app suite.

- [ ] **Step 5: Commit**

```bash
git add apps/Lectern
git commit -m "App: offline store per Studio (manifest, private atomic writes, stale chapters, confined resources)"
```

---

### Task 19: Downloading books and chapters (app)

**Files:**
- Create: `apps/Lectern/Sources/LecternKit/Offline/DownloadManager.swift`
- Modify: `apps/Lectern/Tests/LecternKitTests/APIClientTests.swift` `StubServer`, which now needs sequenced replies:
  - `Reply` gains makers `static func json(_ text: String, status: Int = 200) -> Reply` and `static func ranged(_
    bytes: Data, contentType: String) -> Reply`;
  - `func on(_ key: String, sequence: [Reply])`: the n-th call to `key` (by `calls(key)`) gets `sequence[n]`, and the
    last one repeats. A sequence wins over the table; registering anything else for the key clears it.
- Modify: `apps/Lectern/Tests/LecternKitTests/RemoteTestSupport.swift`: `OfflineStudio` and `stubOfflineStudio`.
- Create: `apps/Lectern/Tests/LecternKitTests/DownloadManagerTests.swift`

**Interfaces:**
- Consumes:
  - Task 16: `APIClient.downloadFile`, `rawJSON`;
  - Task 18: `OfflineStore`, `OfflineManifest`;
  - `APIClient.coverData`, `bookResource(path:)`.
- Produces `public enum DownloadJob: Codable, Equatable, Sendable { case book(bookID: String), chapter(bookID: String,
  sectionID: String) }`, and `public struct DownloadQueueFile: Codable, Equatable { var jobs: [DownloadJob] }`, the
  contents of `<root>/queue.json`.
- Produces `public enum EPUBArchive { public static func extract(_ zip: URL, to folder: URL) throws }`:
  `/usr/bin/ditto -x -k zip folder`, throwing on a non-zero status.
- Produces `@MainActor @Observable public final class DownloadManager`:
  - `init(store: OfflineStore, client: APIClient, chunk: Int64 = RangePlan.downloadChunk, extract: @escaping
    @Sendable (URL, URL) throws -> Void = EPUBArchive.extract)`. The init does no file I/O; `resume()` reads
    `queue.json`.
  - `public private(set) var queue: [DownloadJob]`, written to `queue.json` (0600, atomic) on every change;
  - `public private(set) var current: DownloadJob?`, `public private(set) var fraction: Double`;
  - `public private(set) var lastError: String?`;
  - `public var onChange: (@MainActor (String) -> Void)?`, called with a book id after each finished job;
  - `func downloadBook(_ bookID: String)`;
  - `func downloadChapters(_ sectionIDs: [String], bookID: String)`, which queues `.book` first when no manifest exists;
  - `func downloadAllRendered(_ book: Book)`: every section with `rendered`, skipping chapters stored with the same
    `jobId`;
  - `func update(_ book: Book)`: queues `staleChapters`;
  - `func cancel(bookID: String)`: removes the book's jobs, cancels the running one between chunks, and calls
    `store.discardPartials`;
  - `func remove(bookID: String) throws`: cancel, then `store.remove`;
  - `func resume()`:
    - reads `queue.json`;
    - `discardPartials` for every queued book;
    - processes the queue in order, one job at a time;
    - an `APIClientError.unreachable` stops processing and keeps the job and the rest;
  - `func idle() async`, which returns once the queue is empty or stopped (Task 20 extends it).
- A `.book` job runs these steps:
  1. `rawJSON("/studio/books/{id}")` → `book.json`, decoded to `Book`.
  2. When `hasCover`, `coverData` → `cover`.
  3. For each section, `rawJSON(".../sections/{sid}")` → `sections/<sid>.json`.
  4. When `source == "epub"`:
     - for each section, `bookResource(path: "/studio/books/{id}/pages/{sid}")` → `pages/<sid>.html`, and
       `manifest.pages[sid]` = the part of `location` after `/epub/`; an `http(404, _)` skips that section;
     - `downloadFile("/studio/books/{id}/source")` into a temp `.epub`, extracted into `source.part/`, which is then
       renamed to `source/` (replacing an old one); the zip is deleted.
  5. Save the manifest. Existing `chapters` entries are kept.
- A `.chapter` job runs this algorithm. It is what keeps renders unmixed (Review Focus 1):
  1. `r1 = rawJSON(".../sections/{sid}/reading")`, decoded. It must be playable with `audio.jobId` and `audio.url`,
     else fail the job with "This chapter isn't rendered on the Studio.". When the manifest already has this
     chapter with `r1`'s `jobId` and `chapterAudio` finds it, the job is done (nothing is fetched again).
  2. `downloadFile(r1.audio.url, to: chapters/<sid>.next.m4a, chunk: chunk)`. That is a staging name: the stored
     `chapters/<sid>.m4a` is untouched. A `RangeStreamError.changed` counts as a mismatch.
  3. `r2 = rawJSON(reading)`. If `r2.audio.jobId != r1.audio.jobId`, or step 2 saw `.changed`, delete the staged file
     and restart at step 1, once. A second mismatch fails with "The chapter changed on the Studio while downloading;
     try again.".
  4. Commit in this order:
     - write `r2`'s raw JSON over `chapters/<sid>.reading.json` (atomic);
     - rename `chapters/<sid>.next.m4a` over `chapters/<sid>.m4a`;
     - `manifest.chapters[sid] = OfflineChapter(jobId:, bytes:, durationS: r2.audio.durationS, timing: r2.timing,
       downloadedAt: now)`, then save the manifest.
  5. Why this order: a crash between the writes leaves a reading or audio whose `jobId` differs from the manifest's.
     `chapterAudio` then answers nil (Task 18) and the chapter is fetched again, so stored audio and timings never
     disagree. A failed or cancelled job deletes the staged file and leaves the old pair and the manifest untouched.
- Produces, in `RemoteTestSupport.swift`:
  - `enum OfflineStudio { static func audio(_ job: String, size: Int = 300_000) -> Data }`: deterministic bytes that
    differ per job (each byte is `UInt8(truncatingIfNeeded: i &+ job.utf8.reduce(0) { $0 &+ Int($1) })`);
  - `func stubOfflineStudio(_ server: StubServer, rendered: [String: String] = ["s01": "j_1", "s02": "j_1"], timing:
    ReadingTiming = .words, audioSize: Int = 300_000) async throws`. It registers book `b_off1`:
    - `GET /studio/books/b_off1`: `encoded(offlineBook(rendered: rendered))`, with `hasCover` true and source epub;
    - `GET /studio/books/b_off1/cover`: a few bytes, `image/png`;
    - `GET /studio/books/b_off1/sections/<sid>` for s01–s03: `{"id":"<sid>","title":"<sid>","paragraphs":[]}`;
    - `GET /studio/books/b_off1/pages/s01`: `<p data-pid="p1">One.</p>` as `text/html`, with headers `X-Epub-Path:
      OEBPS/ch1.xhtml` and `Content-Location: /studio/books/b_off1/epub/OEBPS/ch1.xhtml`. Other pages are 404.
    - `GET /studio/books/b_off1/source`: ranged `tinyEPUB()`, `application/epub+zip`;
    - for each rendered sid: `…/sections/<sid>/reading` answers `encoded(offlineReading(sid, jobID: job, timing:
      timing))`, and `…/chapters/<sid>/audio` answers ranged `OfflineStudio.audio(job, size: audioSize)`, `audio/mp4`.

- [ ] **Step 1: Write the failing tests**

```swift
@MainActor @Suite("Downloads") struct DownloadManagerTests {
    private let base = URL(string: "https://s.ts.net")!
    private func reading(_ sid: String, _ job: String) -> String {
        String(decoding: encoded(offlineReading(sid, jobID: job)), as: UTF8.self)
    }

    @Test func aBookIsStoredForReadingOffline() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let store = OfflineStore(baseURL: base, base: tempDir())
        let downloads = DownloadManager(store: store, client: remoteClient(server), chunk: 100_000)
        downloads.downloadBook("b_off1"); await downloads.idle()
        let m = try #require(store.manifest(bookID: "b_off1"))
        #expect(m.pages == ["s01": "OEBPS/ch1.xhtml"] && store.book(id: "b_off1")?.id == "b_off1")
        #expect(store.sectionText(bookID: "b_off1", sectionID: "s02") != nil && store.cover(bookID: "b_off1") != nil)
        #expect(store.resource(bookID: "b_off1", epubPath: "OEBPS/css/style.css") != nil)
        #expect(store.page(bookID: "b_off1", sectionID: "s01")?.location == "/studio/books/b_off1/epub/OEBPS/ch1.xhtml")
    }

    @Test func aChapterIsStoredWithItsTimings() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let store = OfflineStore(baseURL: base, base: tempDir())
        let downloads = DownloadManager(store: store, client: remoteClient(server), chunk: 100_000)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()     // no manifest yet
        let audio = try #require(store.chapterAudio(bookID: "b_off1", sectionID: "s01"))
        #expect(try Data(contentsOf: audio) == OfflineStudio.audio("j_1"))
        let stored = try #require(store.manifest(bookID: "b_off1")?.chapters["s01"])
        #expect(stored.jobId == "j_1" && stored.bytes == 300_000 && stored.timing == .words)
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.audio?.jobId == "j_1")
        let paths = await server.requests.map { $0.url!.path }
        #expect(paths.firstIndex(of: "/studio/books/b_off1")! < paths.firstIndex(of: "/studio/books/b_off1/chapters/s01/audio")!)
    }

    /// Review Focus 1: the Studio finishes render j_2 of s01 while j_1 is half downloaded.
    @Test(arguments: [true, false])
    func aRenderFinishingMidDownloadIsNotMixed(sameLength: Bool) async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let audioKey = "GET /studio/books/b_off1/chapters/s01/audio"
        let readingKey = "GET /studio/books/b_off1/sections/s01/reading"
        let j2 = OfflineStudio.audio("j_2", size: sameLength ? 300_000 : 250_000)
        let j2Reading = reading("s01", "j_2")
        await server.onRequest { server, request in
            // audio call 1 is info (bytes=0-1), call 2 the first chunk; just before call 3 the new render lands
            if "GET \(request.url!.path)" == audioKey && server.calls(audioKey) == 3 {
                server.replaceRanged(audioKey, bytes: j2)
                server.on(readingKey, json: j2Reading)
            }
        }
        let store = OfflineStore(baseURL: base, base: tempDir())
        let downloads = DownloadManager(store: store, client: remoteClient(server), chunk: 100_000)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        let audio = try #require(store.chapterAudio(bookID: "b_off1", sectionID: "s01"))
        #expect(try Data(contentsOf: audio) == j2)             // never j_1's first chunk followed by j_2's rest
        #expect(store.manifest(bookID: "b_off1")?.chapters["s01"]?.jobId == "j_2")
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.audio?.jobId == "j_2")   // timings name this audio
        #expect(downloads.lastError == nil)
    }

    @Test func aFailedUpdateKeepsTheOldCopy() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let store = OfflineStore(baseURL: base, base: tempDir())
        let downloads = DownloadManager(store: store, client: remoteClient(server), chunk: 100_000)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()     // j_1 stored
        await server.on("GET /studio/books/b_off1/sections/s01/reading", json: reading("s01", "j_2"))
        await server.on("GET /studio/books/b_off1/chapters/s01/audio", status: 500, json: #"{"error":{"message":"boom"}}"#)
        downloads.update(offlineBook(rendered: ["s01": "j_2", "s02": "j_1"])); await downloads.idle()
        #expect(store.manifest(bookID: "b_off1")?.chapters["s01"]?.jobId == "j_1")
        let audio = try #require(store.chapterAudio(bookID: "b_off1", sectionID: "s01"))
        #expect(try Data(contentsOf: audio) == OfflineStudio.audio("j_1"))
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.audio?.jobId == "j_1")
        #expect(downloads.lastError != nil)
        #expect(!FileManager.default.fileExists(atPath: store.root.appending(path: "b_off1/chapters/s01.next.m4a").path))
    }

    @Test func downloadsRunOneAtATimeInOrder() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let downloads = DownloadManager(store: OfflineStore(baseURL: base, base: tempDir()), client: remoteClient(server),
                                        chunk: 100_000)
        downloads.downloadChapters(["s01", "s02"], bookID: "b_off1"); await downloads.idle()
        let paths = await server.requests.map { $0.url!.path }
        let lastS01 = try #require(paths.lastIndex { $0.contains("/s01/") })
        let firstS02 = try #require(paths.firstIndex { $0.contains("/s02/") })
        #expect(lastS01 < firstS02)
    }

    @Test func aRestartSkipsFinishedChaptersAndRedoesHalfWrittenOnes() async throws {
        let server = StubServer(); try await stubOfflineStudio(server)
        let store = OfflineStore(baseURL: base, base: tempDir())
        let first = DownloadManager(store: store, client: remoteClient(server), chunk: 100_000)
        first.downloadChapters(["s01"], bookID: "b_off1"); await first.idle()             // book and s01 stored
        // As a quit mid-download leaves it: both chapters still queued, s02 half written.
        try JSONEncoder().encode(DownloadQueueFile(jobs: [.chapter(bookID: "b_off1", sectionID: "s01"),
                                                          .chapter(bookID: "b_off1", sectionID: "s02")]))
            .write(to: store.root.appending(path: "queue.json"))
        let half = store.root.appending(path: "b_off1/chapters/s02.next.m4a.part")
        try Data(count: 1234).write(to: half)
        let before = await server.requests.count
        let second = DownloadManager(store: store, client: remoteClient(server), chunk: 100_000)
        second.resume(); await second.idle()
        let after = await server.requests.dropFirst(before).map { $0.url!.path }
        #expect(!after.contains("/studio/books/b_off1/chapters/s01/audio"))               // finished: not fetched again
        #expect(after.contains("/studio/books/b_off1/chapters/s02/audio"))
        let audio = try #require(store.chapterAudio(bookID: "b_off1", sectionID: "s02"))
        #expect(try Data(contentsOf: audio) == OfflineStudio.audio("j_1"))
        #expect(!FileManager.default.fileExists(atPath: half.path) && second.queue.isEmpty)
    }

    @Test func losingTheStudioKeepsTheQueue() async throws {
        let server = StubServer(); await server.failAll(URLError(.cannotConnectToHost))
        let store = OfflineStore(baseURL: base, base: tempDir())
        let downloads = DownloadManager(store: store, client: remoteClient(server), chunk: 100_000)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        #expect(downloads.queue == [.book(bookID: "b_off1"), .chapter(bookID: "b_off1", sectionID: "s01")])
        #expect(downloads.lastError == nil && downloads.current == nil)
        let saved = try JSONDecoder().decode(DownloadQueueFile.self, from: Data(contentsOf: store.root.appending(path: "queue.json")))
        #expect(saved.jobs == downloads.queue)
    }

    @Test func cancelLeavesNoPartAndRemoveDeletes() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, audioSize: 2_000_000)   // 20 chunks a chapter
        let store = OfflineStore(baseURL: base, base: tempDir())
        let downloads = DownloadManager(store: store, client: remoteClient(server), chunk: 100_000)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        let s02 = "GET /studio/books/b_off1/chapters/s02/audio"
        await server.onRequest { server, _ in
            if server.calls(s02) == 3 { Task { @MainActor in downloads.cancel(bookID: "b_off1") } }
        }
        downloads.downloadChapters(["s02"], bookID: "b_off1"); await downloads.idle()
        #expect(downloads.queue.isEmpty && store.chapterAudio(bookID: "b_off1", sectionID: "s02") == nil)
        #expect(await server.calls(s02) < 21)                                              // stopped mid-transfer
        let leftovers = (FileManager.default.enumerator(atPath: store.root.path)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix(".part") || $0.hasSuffix(".next.m4a") }
        #expect(leftovers.isEmpty && store.chapterAudio(bookID: "b_off1", sectionID: "s01") != nil)
        try downloads.remove(bookID: "b_off1")
        #expect(store.bookIDs().isEmpty && !FileManager.default.fileExists(atPath: store.root.appending(path: "b_off1").path))
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path apps/Lectern --filter DownloadManagerTests` → FAIL (does not compile).

- [ ] **Step 3: Implement** the manager and the `StubServer` sequences as in Interfaces.

- [ ] **Step 4: Run to see them pass**, then the whole app suite.

- [ ] **Step 5: Commit**

```bash
git add apps/Lectern
git commit -m "App: download books and chapters for offline (sequential, resumable, never mixing renders)"
```

---

### Task 20: Word timings for downloaded chapters (app)

**Files:**
- Modify: `apps/Lectern/Sources/LecternKit/Offline/DownloadManager.swift`: the align follow-up.
- Create: `apps/Lectern/Tests/LecternKitTests/AlignFollowUpTests.swift`

**Interfaces:**
- Consumes: `APIClient.align(bookID:sectionID:)`, `job(id:)` and `rawJSON` (reading); `StubServer.on(_:sequence:)`
  (Task 19).
- Produces `DownloadManager.aligns: [ChapterRef]`, where `public struct ChapterRef: Codable, Hashable, Sendable {
  bookID, sectionID }`. It is persisted as `DownloadQueueFile.aligns: [ChapterRef]`, which decodes as `[]` when
  missing (a `queue.json` from Task 19).
- Produces `DownloadManager.alignPoll: Double = 10` and `var sleep: @Sendable (Double) async throws -> Void =
  { try await Task.sleep(for: .seconds($0)) }`. Tests set `sleep = { _ in }`.
- Produces `idle()`, which now also waits for the queued and running aligns. It returns when both queues are empty,
  or when processing stopped on `unreachable`.
- Behavior:
  - A chapter stored with `timing.canImprove` (paragraphs or sentences) is appended to `aligns`.
  - One align at a time: `align` → `sleep(alignPoll)` → `job(id:)`, repeated while `status.isActive`.
  - Aligns run after the download queue is empty, so downloads are never held up by a slow align.
  - On `done`: `rawJSON(reading)`. When its `audio.jobId` equals the manifest's `jobId` for that chapter, write the
    reading JSON over the stored one (atomic) and set the manifest's `timing`; otherwise leave both.
  - Only then is the next align asked for.
  - A failed or cancelled job, `http(404,…)` or `http(409,…)` drops that chapter. A 409 whose message contains "turned
    off" drops every queued align, because word timing is off on the Studio.
  - `unreachable` keeps the aligns for `resume()`.
  - No change to `jobs.py`: these aligns keep today's priority.

- [ ] **Step 1: Write the failing tests**

```swift
@MainActor @Suite("Align after download") struct AlignFollowUpTests {
    private func job(_ id: String, _ status: JobStatus) throws -> StubServer.Reply {
        var j = try decodeFixture(JobSummary.self, "job"); j.id = id; j.kind = .align; j.status = status
        return .json(String(decoding: encoded(j), as: UTF8.self))
    }
    private func words(_ sid: String, _ job: String) -> StubServer.Reply {
        .json(String(decoding: encoded(offlineReading(sid, jobID: job, timing: .words)), as: UTF8.self))
    }
    private func paragraphs(_ sid: String, _ job: String) -> StubServer.Reply {
        .json(String(decoding: encoded(offlineReading(sid, jobID: job, timing: .paragraphs)), as: UTF8.self))
    }
    private func manager(_ server: StubServer) -> (DownloadManager, OfflineStore) {
        let store = OfflineStore(baseURL: URL(string: "https://s.ts.net")!, base: tempDir())
        let downloads = DownloadManager(store: store, client: remoteClient(server), chunk: 100_000)
        downloads.sleep = { _ in }
        return (downloads, store)
    }

    @Test func oneAlignAtATimeThenTheBetterTimingsReplaceTheStoredOnes() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, timing: .paragraphs)
        for (sid, job) in [("s01", "a_1"), ("s02", "a_2")] {
            await server.on("POST /studio/books/b_off1/sections/\(sid)/align", sequence: [try self.job(job, .queued)])
            await server.on("GET /studio/jobs/\(job)", sequence: [try self.job(job, .running), try self.job(job, .done)])
            // the download reads the reading twice (r1, r2), and the follow-up once more after the align
            await server.on("GET /studio/books/b_off1/sections/\(sid)/reading",
                            sequence: [paragraphs(sid, "j_1"), paragraphs(sid, "j_1"), words(sid, "j_1")])
        }
        let (downloads, store) = manager(server)
        downloads.downloadChapters(["s01", "s02"], bookID: "b_off1"); await downloads.idle()
        let calls = await server.requests.map { "\($0.httpMethod!) \($0.url!.path)" }
        #expect(calls.filter { $0.hasPrefix("POST") } == ["POST /studio/books/b_off1/sections/s01/align",
                                                         "POST /studio/books/b_off1/sections/s02/align"])
        let secondAlign = try #require(calls.firstIndex(of: "POST /studio/books/b_off1/sections/s02/align"))
        #expect(secondAlign > calls.lastIndex(of: "GET /studio/jobs/a_1")!)               // one at a time
        #expect(calls.lastIndex(of: "GET /studio/books/b_off1/chapters/s02/audio")! < calls.firstIndex(of: "POST /studio/books/b_off1/sections/s01/align")!)
        for sid in ["s01", "s02"] {
            #expect(store.reading(bookID: "b_off1", sectionID: sid)?.timing == .words)
            #expect(store.manifest(bookID: "b_off1")?.chapters[sid]?.timing == .words)
            #expect(store.chapterAudio(bookID: "b_off1", sectionID: sid) != nil)        // still a matching pair
        }
        #expect(downloads.aligns.isEmpty)
    }

    @Test func timingsForAnotherRenderAreNotStored() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, rendered: ["s01": "j_1"], timing: .paragraphs)
        await server.on("POST /studio/books/b_off1/sections/s01/align", sequence: [try job("a_1", .queued)])
        await server.on("GET /studio/jobs/a_1", sequence: [try job("a_1", .done)])
        await server.on("GET /studio/books/b_off1/sections/s01/reading",           // re-rendered as j_2 meanwhile
                        sequence: [paragraphs("s01", "j_1"), paragraphs("s01", "j_1"), words("s01", "j_2")])
        let (downloads, store) = manager(server)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.timing == .paragraphs)
        #expect(store.reading(bookID: "b_off1", sectionID: "s01")?.audio?.jobId == "j_1")
        #expect(store.chapterAudio(bookID: "b_off1", sectionID: "s01") != nil)
    }

    @Test func wordTimingOffStopsAsking() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, timing: .paragraphs)
        for sid in ["s01", "s02"] {
            await server.on("POST /studio/books/b_off1/sections/\(sid)/align", status: 409,
                            json: #"{"error":{"message":"Word timing is turned off (studio.align_words).","type":"invalid_request_error"}}"#)
        }
        let (downloads, _) = manager(server)
        downloads.downloadChapters(["s01", "s02"], bookID: "b_off1"); await downloads.idle()
        #expect(await server.requests.filter { $0.url!.path.hasSuffix("/align") }.count == 1 && downloads.aligns.isEmpty)
    }

    @Test func losingTheStudioMidAlignKeepsTheAlignForLater() async throws {
        let server = StubServer(); try await stubOfflineStudio(server, rendered: ["s01": "j_1"], timing: .paragraphs)
        await server.on("POST /studio/books/b_off1/sections/s01/align", sequence: [try job("a_1", .queued)])
        await server.onRequest { server, request in              // the Studio goes away while the align runs
            if request.url!.path == "/studio/jobs/a_1" { server.failAll(URLError(.notConnectedToInternet)) }
        }
        let (downloads, store) = manager(server)
        downloads.downloadChapters(["s01"], bookID: "b_off1"); await downloads.idle()
        #expect(downloads.aligns == [ChapterRef(bookID: "b_off1", sectionID: "s01")])
        let saved = try JSONDecoder().decode(DownloadQueueFile.self, from: Data(contentsOf: store.root.appending(path: "queue.json")))
        #expect(saved.jobs.isEmpty && saved.aligns == downloads.aligns)
    }
}
```

- [ ] **Step 2: Run them to see them fail.** `swift test --package-path apps/Lectern --filter AlignFollowUpTests` →
  FAIL.

- [ ] **Step 3: Implement.**

- [ ] **Step 4: Run to see them pass**, then the whole app suite.

- [ ] **Step 5: Commit**

```bash
git add apps/Lectern
git commit -m "App: downloaded chapters ask for word timings one at a time and take them when done"
```

---

### Task 21: Reading from the store (app: offline mode)

**Files:**
- Create: `apps/Lectern/Sources/LecternKit/Offline/AppState+Offline.swift`
- Modify: `apps/Lectern/Sources/LecternKit/AppState.swift`:
  - `init(…, offlineBase: URL? = nil)`. It is nil by default: previews, the demo and tests get no store unless a
    test passes a temp base. Only the running app passes `OfflineStore.defaultBase`.
  - `public private(set) var offline: OfflineStore?` and `downloads: DownloadManager?`:
    - created only for a remote client when `offlineBase` is non-nil;
    - creating them does no file I/O (Tasks 18 and 19);
    - `start()` calls `downloads?.resume()`, the first read of the store;
  - `public var workOffline = false`;
  - `downloadBadges`, `chapterDownloads`, `downloadsTotalBytes`;
  - offline branches in `refreshBooks`, `refreshLibrary`, `loadSection` and `loadCover`;
  - `handle(.connection)`: on unreachable while remote, `enterOffline()`; on reachable again after offline,
    `Task { await flushPending(); downloads?.resume() }`. `flushPending` arrives in Task 22; until then the hook calls
    `downloads?.resume()` only.
- Modify: `adopt(_:)` in `AppState.swift` (Task 7): rebuilds `offline` and `downloads` for the new client, by the
  same rule (remote and `offlineBase` set), and cancels the old manager's running job.
- Modify: `apps/Lectern/Sources/Lectern/LecternApp.swift`: `AppDelegate` passes `offlineBase: OfflineStore.defaultBase`.
  That is the only place the real `~/Library/Application Support/Lectern/Offline` is named, and it is used only in
  remote mode.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/ReaderState.swift`:
  - `loadReading`: offline, from `offline?.reading`; not downloaded → a not-rendered reading plus
    `readingProblems[key] = "This chapter isn't downloaded."`;
  - `playReader`: `downloaded:` = `offline?.chapterAudio` when the stored `jobId` equals the reading's `audio.jobId`.
    Online with a stale copy, it streams the Studio's current render; offline it plays the stored copy.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/ReaderOriginalView.swift` `bookPageFetcher`: when `isOffline`, pages
  come from `offline?.page` (through `BookPageScheme.based(…, location:, bookID:)`) and `epub/…` resources from
  `offline?.resource`; anything else throws `URLError(.fileDoesNotExist)`.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/ReaderLive.swift`: offline, live reading fails at once with "Needs
  the Studio".
- Create: `apps/Lectern/Tests/LecternKitTests/OfflineModeTests.swift`
- Modify: `apps/Lectern/Tests/LecternKitTests/RemoteTestSupport.swift`: `@MainActor func offlineAppState(_ server:
  StubServer = StubServer()) throws -> (AppState, OfflineStore)` (body below), shared with Task 22.

**Interfaces:**
- Produces:
  - `public var isOffline: Bool`: `isRemote && (offline != nil || isPreview) && (workOffline || connection is
    .unreachable)`. Without a store there is nothing to read offline; the demo sets the offline state directly for its
    snapshot;
  - `public func setWorkOffline(_ on: Bool)`: on calls `stop()` then `enterOffline()`; off calls `start()`;
  - `func enterOffline()`:
    - `books` = the stored books;
    - `libraryInfo` = `offline?.library()` with items limited to stored book ids;
    - covers from the store;
    - `refreshDownloadState()`;
  - `public func refreshDownloadState(bookID: String? = nil)`, which fills `downloadBadges: [String: DownloadBadge]`,
    `chapterDownloads: [String: ChapterDownload]` (key `"book/section"`) and `downloadsTotalBytes: Int64` from the store
    and `downloads?.current`;
  - `public enum ChapterDownload: Equatable, Sendable { case queued, downloading(Double), downloaded(bytes: Int64),
    updateAvailable(bytes: Int64) }`;
  - `refreshLibrary()` online also calls `offline?.saveLibrary(info)` when any book is stored;
  - `downloads?.onChange` calls `refreshDownloadState(bookID:)`.
- Listening position stays per Mac (`ReaderMemory`), with no sync.

- [ ] **Step 1: Write the failing tests**

```swift
// RemoteTestSupport.swift
/// A remote AppState whose offline base is a temp folder holding b_off1 (s01 stored, j_1) and its library item.
@MainActor func offlineAppState(_ server: StubServer = StubServer()) throws -> (AppState, OfflineStore) {
        let base = tempDir()
        let store = OfflineStore(baseURL: URL(string: "https://studio.example.ts.net")!, base: base)  // remoteClient's
        try store.write(encoded(offlineBook(rendered: ["s01": "j_1"])), "book.json", bookID: "b_off1")
        try store.write(Data(#"{"id":"s01","title":"s01","paragraphs":[]}"#.utf8), "sections/s01.json", bookID: "b_off1")
        try store.write(OfflineStudio.audio("j_1"), "chapters/s01.m4a", bookID: "b_off1")
        try store.write(encoded(offlineReading("s01", jobID: "j_1")), "chapters/s01.reading.json", bookID: "b_off1")
        try store.write(Data(#"<p data-pid="p1">One.</p>"#.utf8), "pages/s01.html", bookID: "b_off1")
        try store.write(Data("body{}".utf8), "source/OEBPS/css/style.css", bookID: "b_off1")
        try store.saveManifest(OfflineManifest(bookId: "b_off1", source: "epub", downloadedAt: 1,
                                               pages: ["s01": "OEBPS/ch1.xhtml"],
                                               chapters: ["s01": OfflineChapter(jobId: "j_1", bytes: 300_000, durationS: 2,
                                                                                timing: .words, downloadedAt: 1)]))
        try store.saveLibrary(LibraryInfo(items: [LibraryItem(key: "b_off1", kind: "book", title: "Offline")]))
        return (AppState(client: remoteClient(server), readerMemory: ReaderMemory(defaults: nil), offlineBase: base), store)
}

@MainActor @Suite("Offline mode") struct OfflineModeTests {

    @Test func noStoreUnlessAskedAndMakingOneTouchesNoDisk() {
        #expect(AppState(client: remoteClient(StubServer()), readerMemory: ReaderMemory(defaults: nil)).offline == nil)
        let base = tempDir().appending(path: "Offline")
        let s = AppState(client: remoteClient(StubServer()), readerMemory: ReaderMemory(defaults: nil), offlineBase: base)
        #expect(s.offline != nil && !FileManager.default.fileExists(atPath: base.path))
        #expect(AppState(client: localClient(StubServer()), readerMemory: ReaderMemory(defaults: nil), offlineBase: base).offline == nil)
    }

    @Test func aRemoteAppWithoutTheStudioIsOfflineALocalOneNever() throws {
        let (s, _) = try offlineAppState()
        s.handle(.connection(.unreachable("no route"))); #expect(s.isOffline)
        let local = AppState(client: localClient(StubServer()), readerMemory: ReaderMemory(defaults: nil), offlineBase: tempDir())
        local.handle(.connection(.unreachable("no route"))); #expect(!local.isOffline)
    }

    @Test func offlineTheLibraryIsTheDownloadedBooks() throws {
        let (s, _) = try offlineAppState()
        s.handle(.connection(.unreachable("x")))
        #expect(s.books.map(\.id) == ["b_off1"] && s.libraryInfo?.items.map(\.key) == ["b_off1"])
    }

    @Test func offlineTheReaderPlaysTheStoredChapter() async throws {
        let (s, store) = try offlineAppState(); s.setWorkOffline(true)
        await s.loadReading(bookID: "b_off1", sectionID: "s01")
        let doc = try #require(s.readerDocument(bookID: "b_off1", sectionID: "s01"))
        await s.playReader(doc, at: 0)
        #expect(s.player.source == .file(store.chapterAudio(bookID: "b_off1", sectionID: "s01")!))
    }

    @Test func offlinePagesAndResourcesComeFromTheStore() async throws {
        let (s, _) = try offlineAppState(); s.setWorkOffline(true)
        let fetch = s.bookPageFetcher()
        let (page, _) = try await fetch("/studio/books/b_off1/pages/s01")
        #expect(String(decoding: page, as: UTF8.self).contains(#"<base href="lectern-book://book/studio/books/b_off1/epub/OEBPS/ch1.xhtml">"#))
        let (css, mime) = try await fetch("/studio/books/b_off1/epub/OEBPS/css/style.css")
        #expect(!css.isEmpty && mime == "text/css")
        await #expect(throws: (any Error).self) { _ = try await fetch("/studio/books/b_off1/epub/OEBPS/ch1.xhtml") }
    }

    @Test func onlineAStaleCopyIsNotPlayedForTheNewRender() async throws {
        let (s, store) = try offlineAppState()                        // s01 stored with j_1
        let doc = ReaderDocument(bookID: "b_off1", reading: offlineReading("s01", jobID: "j_2"))
        await s.playReader(doc, at: 0)
        #expect(s.player.source == .stream(path: "/studio/books/b_off1/chapters/s01/audio"))
        await s.playReader(ReaderDocument(bookID: "b_off1", reading: offlineReading("s01", jobID: "j_1")), at: 0)
        #expect(s.player.source == .file(store.chapterAudio(bookID: "b_off1", sectionID: "s01")!))
    }
}
```

- [ ] **Step 2: Run them to see them fail.** `swift test --package-path apps/Lectern --filter OfflineModeTests` → FAIL.

- [ ] **Step 3: Implement.**

- [ ] **Step 4: Run to see them pass**, then the whole app suite.

- [ ] **Step 5: Commit**

```bash
git add apps/Lectern
git commit -m "App: offline mode reads books, pages, timings and audio from the store"
```

---

### Task 22: Changes made offline (app)

**Files:**
- Create: `apps/Lectern/Sources/LecternKit/Offline/PendingChanges.swift`
- Modify: `apps/Lectern/Sources/LecternKit/AppState.swift`:
  - `setReadingStatus(_:keys:)` and `changeTags(add:remove:keys:)`: offline, they change the cached items, save the
    library to the store and append to `pending`;
  - `flushPending()`, which the reconnect hook in Task 21 now calls.
- Create: `apps/Lectern/Tests/LecternKitTests/PendingChangesTests.swift`

**Interfaces:**
- Consumes: Task 17's `APIClient.patchLibrary`, and `LibraryItem.stale`.
- Produces `public struct PendingChange: Codable, Equatable, Sendable`:
  - `key`;
  - `setsStatus: Bool`, `status: ReadingStatus?`;
  - `tags: [String]?`, the item's whole tag list after the change;
  - `changedAt: Double`, epoch seconds when it was made.
- Produces `public struct PendingChanges: Sendable`:
  - `let url: URL`, which is `<offline.root>/pending.json`;
  - `load() -> [PendingChange]`;
  - `append(_:) throws`: 0600, atomic, in order;
  - `flush(send: @Sendable (PendingChange) async throws -> LibraryItem?) async -> Int`:
    - sends in order;
    - a change is removed once the service answered: an item (applied or `stale`), or `http(404, _)` (gone on the
      Studio);
    - the first other error stops the flush, keeping that change and the rest in order;
    - returns the number sent;
    - never retries within one call.
- Produces `AppState.flushPending() async`: sends with `client.patchLibrary(key, status: change.setsStatus ?
  .some(change.status) : nil, tags: change.tags, changedAt: change.changedAt)`, then `applyLibraryItems` on the
  answers, which takes the Studio's record when `stale`.

- [ ] **Step 1: Write the failing tests**

```swift
@MainActor @Suite("Offline changes") struct PendingChangesTests {
    @Test func anOfflineStatusChangeShowsAtOnceAndWaits() async throws {
        let (s, store) = try offlineAppState(); s.setWorkOffline(true)
        await s.setReadingStatus(.finished, keys: ["b_off1"])
        #expect(s.libraryItem(bookID: "b_off1")?.status == .finished)
        let pending = PendingChanges(url: store.root.appending(path: "pending.json")).load()
        #expect(pending.count == 1 && pending[0].setsStatus && pending[0].status == .finished)
        #expect(try FileManager.default.attributesOfItem(atPath: store.root.appending(path: "pending.json").path)[.posixPermissions] as? Int == 0o600)
    }

    private func change(_ t: Double, status: ReadingStatus? = .finished, tags: [String]? = nil) -> PendingChange {
        PendingChange(key: "b_off1", setsStatus: status != nil, status: status, tags: tags, changedAt: t)
    }

    @Test func reconnectingSendsChangesInOrderWithTheirTimes() async throws {
        let server = StubServer(); try await server.on("PATCH /studio/library/b_off1", fixture: "library_item_stale")
        let client = remoteClient(server)
        let pending = PendingChanges(url: tempDir().appending(path: "pending.json"))
        try pending.append(change(100)); try pending.append(change(200, status: nil, tags: ["Later"]))
        let sent = await pending.flush { c in
            try await client.patchLibrary(c.key, status: c.setsStatus ? .some(c.status) : nil, tags: c.tags, changedAt: c.changedAt)
        }
        #expect(sent == 2 && pending.load().isEmpty)
        let bodies = await server.requests.compactMap { bodyJSON($0) }
        #expect(bodies.map { $0["changed_at"] as? Double } == [100, 200])
        #expect(bodies[0]["status"] as? String == "finished" && bodies[1]["status"] == nil)
        #expect(bodies[1]["tags"] as? [String] == ["Later"])
    }

    @Test func aStaleAnswerKeepsTheStudiosRecord() async throws {
        let server = StubServer(); try await server.on("PATCH /studio/library/b_off1", fixture: "library_item_stale")
        let (s, store) = try offlineAppState(server); s.setWorkOffline(true)
        await s.setReadingStatus(.finished, keys: ["b_off1"])                 // offline: shown at once, queued
        await s.flushPending()                                                  // (setWorkOffline(false) would open SSE)
        #expect(s.libraryItem(bookID: "b_off1")?.status == .reading)          // the Studio's later change wins
        #expect(PendingChanges(url: store.root.appending(path: "pending.json")).load().isEmpty)
    }

    @Test func aDeletedItemDropsItsChangeAndALostConnectionKeepsTheRest() async throws {
        let pending = PendingChanges(url: tempDir().appending(path: "pending.json"))
        for t in [100.0, 200, 300] { try pending.append(change(t)) }
        let tries = Locked<[Double]>([])
        let send: @Sendable (PendingChange) async throws -> LibraryItem? = { c in
            tries.withLock { $0.append(c.changedAt) }
            if c.changedAt == 100 { throw APIClientError.http(status: 404, message: "gone") }   // deleted on the Studio
            throw APIClientError.unreachable("no route")                                       // then the link drops
        }
        #expect(await pending.flush(send: send) == 1)
        #expect(pending.load().map(\.changedAt) == [200, 300] && tries.value == [100, 200])   // in order, no loop
        #expect(await pending.flush(send: send) == 0 && tries.value == [100, 200, 200])      // the next flush tries once
    }
}
```

- [ ] **Step 2: Run them to see them fail.** `swift test --package-path apps/Lectern --filter PendingChangesTests` →
  FAIL.

- [ ] **Step 3: Implement.**

- [ ] **Step 4: Run to see them pass**, then the whole app suite.

- [ ] **Step 5: Commit**

```bash
git add apps/Lectern
git commit -m "App: reading status and tags changed offline are sent on reconnect (last write wins)"
```

---

### Task 23: Downloads in the UI (app views, demo, snapshots)

**Files:**
- Create: `apps/Lectern/Sources/LecternKit/Offline/OfflineViews.swift`:
  - `DownloadBadgeChip(badge:)`;
  - `ChapterDownloadButton(bookID:section:)`: the download arrow, a progress ring, the size when stored, and "Update
    available";
  - `NeedsStudioView`: title "Needs the Studio", text "This works while the Studio is reachable.".
- Modify: `apps/Lectern/Sources/LecternKit/Studio/LibraryModel.swift`:
  - `LibraryQuery.downloaded: Bool`, which counts in `isFiltered`;
  - `LibraryModel.rows(…, downloaded: Set<String>? = nil)`, which keeps only those keys when `query.downloaded` is on
    or a set is passed.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/LibraryView.swift`:
  - a "Downloaded" toggle in the filter bar, shown when remote;
  - a badge column;
  - offline, only downloaded rows.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/BookActions.swift`, when remote:
  - "Download for Offline" when the book is not stored;
  - "Remove Download" when it is;
  - "Update Download" when it has `updateAvailable`.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/ChaptersView.swift`, when remote:
  - a column with `ChapterDownloadButton` for rendered sections;
  - the footer gets "Download All Rendered" and the downloaded size.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/SettingsView.swift`, when remote: a "Downloads" section with the total
  (`Format.bytes(downloadsTotalBytes)`), a "Work Offline" toggle, and "Remove All Downloads…" behind a confirmation.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/StudioWindow.swift`:
  - offline, Tune, Render and Rendering show `NeedsStudioView`;
  - the remote service-down view offers "Work Offline" next to "Retry".
- Modify: `apps/Lectern/Sources/LecternKit/Panel/PanelView.swift` `ServiceMenu`: a "Work Offline" toggle when remote.
- Modify: `apps/Lectern/Sources/LecternKit/PreviewData.swift`: demo `downloadBadges`, `chapterDownloads` and
  `downloadsTotalBytes`:
  - The Yosemite: partly, 3 of 9 rendered; s03 downloaded 18.4 MB, s04 downloading 40 %, s05 update available;
  - Steep Trails: downloaded;
  - one more: update available.
- Modify: `apps/Lectern/Sources/Lectern/Snapshot.swift`: hosted views of `PreviewData.appState(remote: true)`:
  - `LibraryView` at 1240×740 → `studio-library-downloads-light.png`;
  - `ChaptersView` → `studio-chapters-downloads-light.png`;
  - the offline state (`connection: .unreachable("offline")`, `status: nil`) → `studio-library-offline-light.png`;
  - `settings-remote-<suffix>` now includes Downloads.
- Create: `apps/Lectern/Tests/LecternKitTests/LibraryDownloadsTests.swift`: `rows` keep only downloaded keys when
  filtered; `isFiltered` counts it.
- Modify: `docs/AUDIOBOOKS.md`: a section "Offline library" covering:
  - what is stored, and where;
  - Download for Offline, per chapter, Download All Rendered;
  - Update available;
  - Work Offline;
  - changes sync on reconnect (last write wins);
  - the listening position stays per Mac.

- [ ] **Step 1: Write the failing test** (`LibraryDownloadsTests`), and run it to see it fail.

```swift
@Test func theDownloadedFilterKeepsStoredBooks() {
    var q = LibraryQuery(); q.downloaded = true
    let rows = LibraryModel.rows(items: PreviewData.libraryInfo.items, books: PreviewData.books, jobs: [], queue: nil,
                                 takes: [:], query: q, downloaded: [PreviewData.bookID])
    #expect(rows.map(\.id) == [PreviewData.bookID] && q.isFiltered)
}
```

- [ ] **Step 2: Implement** the model change and the views; then build and snapshot.

Run: `swift build --package-path apps/Lectern && SNAP=$(mktemp -d /private/tmp/lectern-snap.XXXX) &&
apps/Lectern/.build/debug/Lectern --demo --snapshot "$SNAP"`
Expected: the three new PNGs show the badges, the chapter buttons with sizes, and the offline Library with only stored
books. Open each and fix what reads wrong.

- [ ] **Step 3: Run the app suite.** `swift test --package-path apps/Lectern` → all pass.

- [ ] **Step 4: Commit**

```bash
git add apps/Lectern docs/AUDIOBOOKS.md
git commit -m "App: Download for Offline, Download All Rendered, Downloaded filter and badges, Work Offline"
```

---

### Task 24: Part 3 boundary

**Files:**
- Modify: `PROJECT.md`: `LecternKit/Offline/` and the offline store layout in "State on the Mac".
- Modify: the spec: append "Decisions made in the build (Part 3)", listing:
  - section texts are stored too;
  - each page's EPUB path is kept in the manifest;
  - offline resources are only CSS, images and fonts;
  - the download queue persists in `queue.json`;
  - a chapter is taken only when its timings name its audio's render; its audio is staged as `<sid>.next.m4a` and
    committed reading-first;
  - downloads and the offline store exist only in remote mode, and creating them touches no disk;
  - online, a stale copy is not played for the new render;
  - pending changes are sent in order, one per change;
  - "Update Download" is the manual update.
- Screenshots: `results/app/`, `results/app/_archive/pre-remote-part3/`.

- [ ] **Step 1:** Run `uv run pytest -q && swift test --package-path apps/Lectern && uv run python
  scripts/rename_to_lectern.py --check`. Expected: all pass.

- [ ] **Step 2: Logs rule.** Run `grep -rnE "Logger|\.log\.(info|error|debug|notice)" apps/Lectern/Sources/LecternKit/Offline
  apps/Lectern/Sources/LecternKit/Remote`. Expected: no title, path, name or key is interpolated `privacy: .public`.

- [ ] **Step 3: Snapshots**

```bash
swift build --package-path apps/Lectern
SNAP=$(mktemp -d /private/tmp/lectern-snap-part3.XXXX)
apps/Lectern/.build/debug/Lectern --demo --snapshot "$SNAP"
mkdir -p results/app/_archive/pre-remote-part3
mv results/app/settings-remote-*.png results/app/_archive/pre-remote-part3/
cp "$SNAP"/settings-remote-*.png "$SNAP"/studio-library-downloads-light.png "$SNAP"/studio-chapters-downloads-light.png \
   "$SNAP"/studio-library-offline-light.png results/app/
```

Any other PNG that changed: move the old one to the archive, then copy the new one.

- [ ] **Step 4: Commit, push, point the part branch**

```bash
git add -A PROJECT.md docs results
git commit -m "Part 3 (offline library): project map, build decisions, screenshots"
git push origin feature/remote-client
git branch -f feature/remote-part3 HEAD && git push -f origin feature/remote-part3
```

---

# Part 4 — Browse on Studio (spec §6, last bullet)

### Task 25: Browse API (service)

**Files:**
- Create: `src/lectern/studio/browse.py`
- Modify: `src/lectern/config.py` `STUDIO_DEFAULTS`: `"remote_browse": False`, with the comment "other Macs may list and
  download the audiobooks folder (changed only on this Mac)".
- Modify: `config/lectern.toml` `[studio]`: `remote_browse = false`.
- Modify: `src/lectern/studio/api.py`:
  - `SETTINGS_KEYS` gains `"remote_browse"`;
  - `SettingsBody.remote_browse: bool | None = None`;
  - `LOCAL_ONLY_SETTINGS` gains `"remote_browse"`;
  - new routes `GET /files` and `GET /files/content`.
- Create: `tests/studio/test_api_browse.py`
- Modify: `docs/AUDIOBOOKS.md`: the routes, `remote_browse`, `browse_off`.

**Interfaces:**
- Produces `class BrowseError(Exception)` with `.status` and `.message`.
- Produces `resolve_in(root: Path, rel: str) -> Path`:
  - `rel` is POSIX and relative; `""` is the root;
  - 400 "Give a path inside the audiobooks folder." for an absolute path, `~…`, any `..` part, or a NUL;
  - otherwise it resolves `(root / rel).resolve(strict=True)` and requires `is_relative_to(root.resolve())`;
  - a missing path, or one that resolves outside (a symlink out), is 404 "No such file in the audiobooks folder.".
- Produces `list_folder(root: Path, rel: str) -> dict`, answering `{"path": <rel normalized, "" at root>, "entries":
  [{"name", "kind": "folder"|"file", "size": int | None, "mtime": float}]}`:
  - folders first, then by `name.casefold()`;
  - hidden names (`.`) are left out;
  - symlinks that resolve outside `root` are left out.
- Produces `GET /studio/files?path=` and `GET /studio/files/content?path=`:
  - the root is `Path(settings.studio["output_dir"]).expanduser()`;
  - a remote caller with `remote_browse` false → 403 `browse_off`, "Browse on Studio is off; turn it on in Settings on
    the Studio.";
  - local callers are always allowed;
  - `content` on a folder → 400 "That's a folder.";
  - otherwise `FileResponse(path, filename=path.name)`, which is Range-capable;
  - logs carry no path.

- [ ] **Step 1: Write the failing tests**

```python
import logging
import os
import pytest
from conftest import remote_headers
from .test_api_studio import api  # noqa: F401

@pytest.fixture
def shelf(api):
    c, tmp_path = api
    root = tmp_path / "Audiobooks"; book = root / "John Muir – The Yosemite"; book.mkdir(parents=True)
    (book / "01 – Snow.m4a").write_bytes(b"a" * 100); (book / "The Yosemite.m4b").write_bytes(b"b" * 50)
    (book / ".DS_Store").write_bytes(b"x")
    (tmp_path / "secret.txt").write_text("no")
    os.symlink(tmp_path / "secret.txt", book / "escape"); os.symlink(book / "01 – Snow.m4a", book / "inside.m4a")
    return c, book.name

def test_browse_lists_the_audiobooks_folder(shelf):
    c, name = shelf
    top = c.get("/studio/files").json()
    assert top["path"] == "" and [(e["name"], e["kind"]) for e in top["entries"]] == [(name, "folder")]
    inner = c.get("/studio/files", params={"path": name}).json()
    assert [e["name"] for e in inner["entries"]] == ["01 – Snow.m4a", "inside.m4a", "The Yosemite.m4b"]
    assert inner["entries"][0]["size"] == 100 and inner["entries"][0]["mtime"] > 0

def test_browse_is_off_for_remote_callers_until_turned_on_here(shelf):
    c, name = shelf
    r = c.get("/studio/files", headers=remote_headers())
    assert (r.status_code, r.json()["error"]["code"]) == (403, "browse_off")
    assert c.get("/studio/settings").json()["remote_browse"] is False
    r = c.patch("/studio/settings", json={"remote_browse": True}, headers=remote_headers())
    assert (r.status_code, r.json()["error"]["code"]) == (403, "local_only")
    r = c.patch("/studio/settings", json={"batch_holdoff_s": 5}, headers=remote_headers())   # remote_browse absent
    assert r.status_code == 200 and r.json()["remote_browse"] is False
    current = c.get("/studio/settings").json()
    assert c.patch("/studio/settings", json=current, headers=remote_headers()).status_code == 200   # same value
    assert c.patch("/studio/settings", json={"remote_browse": True}).json()["remote_browse"] is True
    assert c.get("/studio/files", headers=remote_headers()).status_code == 200

@pytest.mark.parametrize("bad", ["..", "../secret.txt", "/etc/hosts", "~/x", "a/../../secret.txt", "{name}/escape",
                                 "{name}/../../secret.txt", "{name}/nope.m4a"])
def test_browse_paths_stay_inside_the_audiobooks_folder(shelf, bad):
    c, name = shelf
    for route in ("/studio/files", "/studio/files/content"):
        assert c.get(route, params={"path": bad.format(name=name)}).status_code in (400, 404)

def test_browse_content_serves_ranges_and_logs_no_path(shelf, caplog):
    c, name = shelf
    caplog.set_level(logging.DEBUG)
    c.patch("/studio/settings", json={"remote_browse": True})
    r = c.get("/studio/files/content", params={"path": f"{name}/01 – Snow.m4a"}, headers={**remote_headers(), "Range": "bytes=0-9"})
    assert r.status_code == 206 and r.content == b"a" * 10
    assert c.get("/studio/files/content", params={"path": name}).status_code == 400
    ours = "\n".join(r.getMessage() for r in caplog.records if r.name.startswith("lectern"))   # httpx logs URLs
    assert "Yosemite" not in ours and "Snow" not in ours
```

- [ ] **Step 2: Run them to see them fail.** `uv run pytest tests/studio/test_api_browse.py -q` → FAIL.

- [ ] **Step 3: Implement.**

- [ ] **Step 4: Run to see them pass**, then `uv run pytest -q`.

- [ ] **Step 5: Commit**

```bash
git add src/lectern config/lectern.toml tests docs/AUDIOBOOKS.md
git commit -m "Service: Browse on Studio (list and download the audiobooks folder; off for other Macs by default)"
```

---

### Task 26: Browse in the client (app models and logic)

**Files:**
- Modify: `apps/Lectern/Sources/LecternKit/Models.swift`:
  - `StudioPrefs.remoteBrowse: Bool`, lenient, default false, also in `init`;
  - `StudioFileKind`, `StudioFile`, `StudioFolder`.
- Modify: `apps/Lectern/Sources/LecternKit/APIClient.swift`: `studioFiles`, `downloadStudioFile`.
- Create: `apps/Lectern/Sources/LecternKit/Remote/BrowseModel.swift`: `BrowseModel`, `DownloadsFolder`, and
  `AppState.browsing` / `browse(book:)` / `downloadFromStudio`.
- Create: `apps/Lectern/Tests/LecternKitTests/Fixtures/studio_files.json`, `settings_browse.json`
- Create: `apps/Lectern/Tests/LecternKitTests/BrowseTests.swift`

**Interfaces:**
- Produces the models:
  - `public enum StudioFileKind: String, LenientStringEnum { case folder, file, unknown }`;
  - `public struct StudioFile: Codable, Sendable, Equatable, Identifiable, Hashable { name, kind, size: Int64?, mtime:
    Double?; id: name }`;
  - `public struct StudioFolder: Codable, Sendable, Equatable { path: String; entries: [StudioFile] }`, where the
    entries are a `lenientList`.
- Produces on `APIClient`:
  - `studioFiles(path: String) async throws -> StudioFolder`, which sends `GET /studio/files` with the path as a
    `URLQueryItem`, never hand-encoded;
  - `downloadStudioFile(path: String, to: URL) async throws -> Int64`, which is `downloadFile("/studio/files/content",
    query: [path], to:)`.
- Produces `public enum BrowseModel`:
  - `startPath(for book: Book) -> String`: the last component of `book.output.folder`, else of `m4b`'s parent, else
    `""`;
  - `child(_ path: String, _ name: String) -> String`;
  - `parent(_ path: String) -> String?` (nil at the root);
  - `crumbs(_ path: String) -> [(name: String, path: String)]`, starting with `("Audiobooks", "")`.
- Produces `public enum DownloadsFolder`:
  - `static var defaultURL: URL`, which is `~/Downloads/Lectern`;
  - `destination(for name: String, in folder: URL, exists: (URL) -> Bool) -> URL`:
    - `/` and `:` in the name become `-`;
    - the first free name of `name`, `name 2.ext`, `name 3.ext`, ….
- Produces on `AppState`:
  - `public var browsing: BrowseRequest?`, where `BrowseRequest { bookID: String?; path: String }`;
  - `browse(book:)`;
  - `downloadFromStudio(_ files: [StudioFile], in path: String) async`, which writes each file into
    `DownloadsFolder.defaultURL` (dir 0700, file 0600) through `downloadStudioFile`, then reveals the last file in
    Finder;
  - a refusal shows its message in `alert`.

- [ ] **Step 1: Write the failing tests**

```swift
@Suite("Browse on Studio") struct BrowseTests {
    @Test func decodesTheListingAndTheSwitch() throws {
        let f = try decodeFixture(StudioFolder.self, "studio_files")
        #expect(f.entries.first?.kind == .folder && f.entries.last?.size == 100)
        #expect(try decodeFixture(StudioPrefs.self, "settings_browse").remoteBrowse)
        #expect(!(try decodeFixture(StudioPrefs.self, "settings").remoteBrowse))
    }

    @Test func pathsTravelAsQueryItems() async throws {
        let server = StubServer(); try await server.on("GET /studio/files", fixture: "studio_files")
        _ = try await remoteClient(server).studioFiles(path: "Muir – Yosemite/#1 ?50%")
        let url = try #require(await server.last?.url)
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "Muir – Yosemite/#1 ?50%")
    }

    @Test func navigationAndStartingPlace() {
        var book = Book(id: "b_1", title: "The Yosemite", author: "John Muir")
        book.output = OutputInfo(folder: "/Users/x/Audiobooks/John Muir – The Yosemite", m4b: nil)
        #expect(BrowseModel.startPath(for: book) == "John Muir – The Yosemite")
        #expect(BrowseModel.parent("a/b") == "a" && BrowseModel.parent("a") == "" && BrowseModel.parent("") == nil)
        #expect(BrowseModel.crumbs("a/b").map(\.path) == ["", "a", "a/b"])
    }

    @Test func downloadsNeverOverwrite() {
        let dir = URL(fileURLWithPath: "/tmp/L")
        let taken: Set<String> = ["/tmp/L/01 – Snow.m4a", "/tmp/L/01 – Snow 2.m4a"]
        #expect(DownloadsFolder.destination(for: "01 – Snow.m4a", in: dir, exists: { taken.contains($0.path) }).lastPathComponent == "01 – Snow 3.m4a")
        #expect(DownloadsFolder.destination(for: "a/b:c.m4b", in: dir, exists: { _ in false }).lastPathComponent == "a-b-c.m4b")
        #expect(DownloadsFolder.defaultURL.path.hasSuffix("Downloads/Lectern"))
    }
}
```

(Check `OutputInfo`'s init in `Models.swift`; use its memberwise init.)

- [ ] **Step 2: Run them to see them fail.** `swift test --package-path apps/Lectern --filter BrowseTests` → FAIL.

- [ ] **Step 3: Implement.**

- [ ] **Step 4: Run to see them pass**, then the whole app suite.

- [ ] **Step 5: Commit**

```bash
git add apps/Lectern
git commit -m "App: Browse on Studio models, client and download naming"
```

---

### Task 27: Browse on Studio in the UI (app views, demo, snapshot)

**Files:**
- Create: `apps/Lectern/Sources/LecternKit/Remote/BrowseStudioSheet.swift`. It shows:
  - breadcrumbs;
  - a list of folders and files, each with a size;
  - a double click opens a folder;
  - "Download" for the selection, and "Download All" for the files of the folder shown;
  - progress while downloading;
  - `browse_off` as `Refusal.browseOff.message`.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/BookActions.swift`: "Browse on Studio" when `isRemote &&
  prefs?.remoteBrowse == true`; it calls `state.browse(book:)`.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/StudioWindow.swift`: `.sheet(item: $state.browsing)`.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/SettingsView.swift`:
  - under Output, `Toggle("Browse on Studio")` with "Lets your other Macs with the remote key list and download the
    files in the audiobooks folder.";
  - editable locally; remote shows it disabled with "Change these on the Studio".
- Modify: `apps/Lectern/Sources/LecternKit/PreviewData.swift`: `studioFolder` demo, with the book's chapter files and
  the m4b.
- Modify: `apps/Lectern/Sources/Lectern/Snapshot.swift`: host `BrowseStudioSheet` with the remote demo state →
  `browse-on-studio-<suffix>.png`.
- Modify: `docs/AUDIOBOOKS.md`: a section "Browse on Studio" covering:
  - the switch on the Studio, off by default and changed only there;
  - opening it from a book's menu;
  - downloads go to `~/Downloads/Lectern/`.

- [ ] **Step 1: Implement**, then build and snapshot.

Run: `swift build --package-path apps/Lectern && SNAP=$(mktemp -d /private/tmp/lectern-snap.XXXX) &&
apps/Lectern/.build/debug/Lectern --demo --snapshot "$SNAP"`
Expected: `browse-on-studio-{dark,light}.png` shows the book's folder with sizes and the Download buttons; Settings
shows the switch. Open each and fix what reads wrong.

- [ ] **Step 2: Run the app suite.** `swift test --package-path apps/Lectern` → all pass.

- [ ] **Step 3: Commit**

```bash
git add apps/Lectern docs/AUDIOBOOKS.md
git commit -m "App: Browse on Studio sheet and its switch in Settings"
```

---

### Task 28: Part 4 boundary

**Files:**
- Modify: `PROJECT.md`:
  - `studio/browse.py`, `Remote/BrowseModel.swift`, `BrowseStudioSheet.swift`;
  - the `/studio` API list gains `books/{id}/source`, `files` and `files/content`.
- Modify: the spec: append "Decisions made in the build (Part 4)":
  - malformed paths are 400 and anything not inside is 404;
  - hidden files and out-pointing symlinks are not listed;
  - "Download All" means the files of the folder shown;
  - the sheet opens at the book's folder name, or at the top when it is gone.
- Screenshots: `results/app/`, `results/app/_archive/pre-remote-part4/`.

- [ ] **Step 1:** Run `uv run pytest -q && swift test --package-path apps/Lectern && uv run python
  scripts/rename_to_lectern.py --check`. Expected: all pass.

- [ ] **Step 2: Snapshots**

```bash
swift build --package-path apps/Lectern
SNAP=$(mktemp -d /private/tmp/lectern-snap-part4.XXXX)
apps/Lectern/.build/debug/Lectern --demo --snapshot "$SNAP"
mkdir -p results/app/_archive/pre-remote-part4
mv results/app/settings-*.png results/app/_archive/pre-remote-part4/
cp "$SNAP"/settings-*.png "$SNAP"/browse-on-studio-*.png results/app/
scripts/readme-images.sh
```

- [ ] **Step 3: Commit, push, point the part branch**

```bash
git add -A PROJECT.md docs results
git commit -m "Part 4 (Browse on Studio): project map, build decisions, screenshots"
git push origin feature/remote-client
git branch -f feature/remote-part4 HEAD && git push -f origin feature/remote-part4
```

- After the last part, the controller deploys and runs the spec's live checks; this plan does none of them:
  - from the Studio itself through `https://<studio>.ts.net`: the auth matrix with curl, Range through Serve, SSE
    through Serve;
  - `bench/align_cost.py` after deploy;
  - the owner's MacBook test.
