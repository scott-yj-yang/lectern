"""What still answers to the names from before the rename to Lectern (Academic TTS, academic-tts,
atts): OpenReader's configured model id, the `atts` command, the ATTS_* environment variables
and config/local.toml's managed block. This file keeps the old names on purpose
(scripts/rename_to_lectern.py leaves it alone)."""

from __future__ import annotations

import tomllib

from lectern import cli, config, legacy
from lectern.config import PROJECT_ROOT

OLD_MODEL = "academic-tts"
OPENREADER_OLD = {"model": OLD_MODEL, "voice": "drama3-narrator", "input": "Hippocampal place cells.",
                  "response_format": "mp3"}


def test_models_lists_lectern_then_the_old_id(client):
    ids = [m["id"] for m in client.get("/v1/models").json()["data"]]
    assert ids == ["lectern", OLD_MODEL]
    assert legacy.MODEL_ALIASES == (OLD_MODEL,)


def test_openreader_configured_with_the_old_model_id_still_speaks(client):
    r = client.post("/v1/audio/speech", json=OPENREADER_OLD)
    assert r.status_code == 200 and r.headers["content-type"].startswith("audio/mpeg")


def test_old_and_new_model_ids_share_cached_audio(client):
    """A clip cached for a request with the old id is served to one with the new id (and back)."""
    first = client.post("/v1/audio/speech", json={**OPENREADER_OLD, "input": "Cached once, either name."})
    again = client.post("/v1/audio/speech", json={**OPENREADER_OLD, "input": "Cached once, either name.", "model": "lectern"})
    assert first.headers["x-atts-cache"] == "miss" and again.headers["x-atts-cache"] == "hit"


def test_unknown_model_names_the_id_and_the_alias(client):
    msg = client.post("/v1/audio/speech", json={**OPENREADER_OLD, "model": "tts-1"}).json()["error"]["message"]
    assert "'lectern'" in msg and f"'{OLD_MODEL}'" in msg


def test_atts_is_an_alias_of_the_lectern_command():
    scripts = tomllib.loads((PROJECT_ROOT / "pyproject.toml").read_text())["project"]["scripts"]
    assert scripts["lectern"] == scripts["atts"] == "lectern.cli:main"


def test_old_environment_variable_names_still_work(monkeypatch):
    for name in ("LECTERN_LOG_DIR", "ATTS_LOG_DIR"):
        monkeypatch.delenv(name, raising=False)
    assert config.env("LOG_DIR", "default") == "default"
    monkeypatch.setenv("ATTS_LOG_DIR", "/old")
    assert config.env("LOG_DIR", "default") == "/old"
    monkeypatch.setenv("LECTERN_LOG_DIR", "/new")
    assert config.env("LOG_DIR", "default") == "/new"   # the new name wins


def test_local_toml_managed_block_is_replaced_not_repeated(tmp_path):
    """local.toml written before the rename carries "# Managed by `atts idle` …"; saving a
    residency choice now replaces that block instead of adding a second one."""
    local = tmp_path / "local.toml"
    local.write_text('[auth]\nallowed_tailscale_logins = []\n\n'
                     "# Managed by `atts idle` / `atts resident` / the menu bar: model residency.\n"
                     "[models.drama3-bf16]\npinned = false\n")
    cli.persist_policy(["drama3-bf16"], path=local, idle_unload_s=60)
    text = local.read_text()
    assert text.count("# Managed by") == 1 and "atts idle" not in text
    assert tomllib.loads(text)["models"]["drama3-bf16"] == {"pinned": False, "idle_unload_s": 60}
