"""Who may call what: local callers use the API token; remote callers reach /studio only through Tailscale Serve,
from an allowed login, with the remote key; endpoints that take or change Studio paths stay local-only."""

import itertools
import json
import logging
import time
from types import SimpleNamespace

import pytest
from conftest import REMOTE_KEY, TOKEN, lectern_logs, remote_headers
from lectern.remote import write_key

from .conftest import make_epub
from .test_api_studio import api  # noqa: F401

STUDIO, V1, ADMIN = "/studio/status", "/v1/models", "/admin/whoami"
OWNER = ["owner@example.com"]
OK, NO_KEY, NOT_LISTED = (200, None), (401, None), (403, None)
OFF, ZOTERO_KEY = (403, "remote_not_configured"), (403, "remote_key_required")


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


def expected(via, key, allow):
    """The refusal table, in its order, for [/studio, /v1, /admin]. Local callers: the API token only. Remote /v1
    and /admin: the API token or the remote key. Remote /studio: a non-empty allow-list, then a login (Serve), then
    the remote key; the API token there is the Zotero key."""
    if via == "local":
        return [OK if key == TOKEN else NO_KEY] * 3
    other = OK if key in (TOKEN, REMOTE_KEY) else NO_KEY
    if not allow or via != "serve":
        studio = OFF
    else:
        studio = {REMOTE_KEY: OK, TOKEN: ZOTERO_KEY}.get(key, NO_KEY)
    return [studio, other, other]


GRID = list(itertools.product(("local", "serve", "forwarded", "host"), (TOKEN, REMOTE_KEY, None), (OWNER, [])))


GRID_IDS = [f"{via}-{key or 'none'}-{'list' if allow else 'empty'}" for via, key, allow in GRID]


@pytest.mark.parametrize("via,key,allow", GRID, ids=GRID_IDS)
def test_every_caller_key_and_list(api, via, key, allow):
    """The spec's Verification matrix: local, or remote by login, X-Forwarded-For or Host × api.token, the remote
    key or none × allow-list present or empty × /studio, /v1, /admin."""
    c, _ = api
    c.app.state.settings.auth["allowed_tailscale_logins"] = allow
    headers = local(key) if via == "local" else remote_headers(key, via=via)
    assert [call(c, p, headers) for p in (STUDIO, V1, ADMIN)] == expected(via, key, allow)


HOSTS = [  # Host headers in the wild, each with the remote key: none of them reaches /studio
    ("localhost.", [OFF, OK, OK]), ("127.0.0.1.nip.io", [OFF, OK, OK]), ("::1", [OFF, OK, OK]),
    ("[::1]junk", [OFF, OK, OK]), ("127.0.0.1:junk", [OFF, OK, OK]),
    ("LOCALHOST:8000", [NO_KEY] * 3), ("[::1]:8000", [NO_KEY] * 3),    # local: the remote key is not accepted here
]


@pytest.mark.parametrize("host,expect", HOSTS)
def test_odd_hosts_never_reach_the_studio(api, host, expect):
    c, _ = api
    headers = {"Authorization": f"Bearer {REMOTE_KEY}", "Host": host}
    assert [call(c, p, headers) for p in (STUDIO, V1, ADMIN)] == expect


def call_without_host(c, path, key):
    """httpx always sends a Host, so this goes through the app's ASGI interface, as an HTTP/1.0 request without one
    would arrive from uvicorn."""
    sent = []
    scope = {"type": "http", "asgi": {"version": "3.0"}, "http_version": "1.0", "method": "GET", "scheme": "http",
             "path": path, "raw_path": path.encode(), "root_path": "", "query_string": b"",
             "headers": [(b"authorization", f"Bearer {key}".encode())], "client": ("127.0.0.1", 50000),
             "server": ("127.0.0.1", 8000), "state": {}}

    async def receive():
        return {"type": "http.request", "body": b"", "more_body": False}

    async def send(message):
        sent.append(message)

    c.portal.call(c.app, scope, receive, send)
    status = sent[0]["status"]
    body = json.loads(b"".join(m.get("body", b"") for m in sent if m["type"] == "http.response.body"))
    return status, (body.get("error") or {}).get("code") if status >= 400 else None


def test_a_request_without_a_host_is_remote(api):
    c, _ = api
    for key in (REMOTE_KEY, TOKEN):
        assert [call_without_host(c, p, key) for p in (STUDIO, V1, ADMIN)] == [OFF, OK, OK]


def test_each_refusal_says_what_to_do(api, settings):
    c, _ = api

    def refusal(headers, method="GET", path=STUDIO, **kw):
        r = c.request(method, path, headers=headers, **kw)
        err = r.json()["error"]
        return r.status_code, err["type"], err["message"], r.headers.get("www-authenticate")

    settings.auth["allowed_tailscale_logins"] = []
    assert refusal(remote_headers()) == (403, "permission_error", "Remote access to the Studio is off: add your "
                                         "Tailscale login to [auth] allowed_tailscale_logins on the Studio.", None)
    settings.auth["allowed_tailscale_logins"] = OWNER
    assert refusal(remote_headers(via="forwarded")) == (
        403, "permission_error", "Remote access to the Studio works only through Tailscale Serve from your own "
                                 "(untagged) device.", None)
    assert refusal(remote_headers(login="intruder@example.com")) == (
        403, "permission_error", "This tailnet identity is not allowed to use this server.", None)
    assert refusal(remote_headers(TOKEN)) == (
        403, "permission_error", "This is the Zotero key; the Studio needs the remote key from `lectern remote-key`.",
        None)
    assert refusal(remote_headers("wrong-key-789")) == (
        401, "authentication_error",
        "Missing or invalid API key. Put the server's token in OpenReader's API key field.", "Bearer")
    assert refusal(remote_headers(), "POST", "/studio/books", json={"path": "/x.epub"}) == (
        403, "permission_error", "Only the Studio itself can do this.", None)
    settings.remote_token_file.unlink()
    assert refusal(remote_headers()) == (
        403, "permission_error", "The Studio has no remote key yet: run `lectern remote-key` on the Studio.", None)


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


def test_an_open_event_stream_ends_once_its_key_is_rotated(api, settings, monkeypatch):
    c, _ = api
    rotated = []
    # the stream's clock runs 10 times as fast: its status tick is 2 s
    monkeypatch.setattr("lectern.studio.api.time",
                        SimpleNamespace(time=time.time, monotonic=lambda: 10 * time.monotonic()))

    def percent():   # asked once per status tick of a remote stream: rotate the key during the first tick
        if not rotated:
            rotated.append(write_key(settings.remote_token_file))
        return 1.0
    c.app.state.studio.gpu = type("G", (), {"percent": staticmethod(percent)})()
    with c.stream("GET", "/studio/events?limit=3", headers=remote_headers(REMOTE_KEY)) as r:
        assert r.status_code == 200
        statuses = [line for line in r.iter_lines() if line == "event: status"]
    assert rotated and len(statuses) == 1          # the tick after the rotation refuses the old key and ends it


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
    ours = lectern_logs(caplog)
    assert "remote=True" in ours
    for secret in ("owner@example.com", "intruder@example.com", REMOTE_KEY, TOKEN, "wrong-key-789"):
        assert secret not in ours
