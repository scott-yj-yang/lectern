import logging
from pathlib import Path
from urllib.parse import quote

import pytest
from conftest import lectern_logs, remote_headers

from lectern.studio import uploads

from .conftest import make_epub
from .test_api_studio import api  # noqa: F401
from .test_pipelines import FakeChecker, FakeLLM


def uploads_dir(tmp_path):
    return tmp_path / "studio" / "uploads"


def test_upload_imports_the_book_and_leaves_nothing_behind(api):
    c, tmp_path = api
    data = make_epub(tmp_path, [("Chapter 1", ["Snow fell. It was cold."])], title="Snow").read_bytes()
    r = c.post("/studio/books/upload", content=data, headers={"X-Filename": quote("Snow & Ice — été.epub")})
    assert r.status_code == 200 and r.json()["title"] == "Snow"
    assert list(uploads_dir(tmp_path).iterdir()) == [] and uploads_dir(tmp_path).stat().st_mode & 0o777 == 0o700


@pytest.mark.parametrize("name", [None, "", "notes.txt", ".epub", "book", "%2E%2Ehidden.epub",
                                  "a%00b.epub", "a%0Ab.epub", "a%7Fb.epub", "a" * 252 + ".epub"])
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


def test_a_broken_book_is_422_and_removed(api):
    c, tmp_path = api
    r = c.post("/studio/books/upload", content=b"not a zip", headers={"X-Filename": "x.epub"})
    assert r.status_code == 422 and list(uploads_dir(tmp_path).iterdir()) == []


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

    def boom(path):
        raise RuntimeError("Secret Title at /Users/x/Secret Title.epub")
    monkeypatch.setattr(c.app.state.studio.store, "import_book", boom)
    r = c.post("/studio/books/upload", content=b"PK", headers={"X-Filename": "Secret Title.epub"})
    assert (r.status_code, r.json()["error"]["code"]) == (422, "import_failed")
    assert "RuntimeError" in lectern_logs(caplog) and "Secret" not in lectern_logs(caplog)
    assert list(uploads_dir(tmp_path).iterdir()) == []


@pytest.mark.parametrize("body", [b"", b"%PDF-1.7 not really a pdf"])
def test_a_broken_pdf_is_422_without_the_studios_path_or_the_file_name(api, body):
    c, tmp_path = api
    r = c.post("/studio/books/upload", content=body, headers={"X-Filename": "Secret Title.pdf"})
    message = r.json()["error"]["message"]
    assert (r.status_code, r.json()["error"]["code"]) == (422, "import_failed")
    assert "/" not in message and "Secret" not in message and "uploads" not in message
    assert list(uploads_dir(tmp_path).iterdir()) == []


def test_an_upload_left_behind_by_a_stopped_service_is_removed_at_startup(settings, tmp_path):
    from lectern.app import create_app

    settings.studio.update({"data_dir": str(tmp_path / "studio"), "output_dir": str(tmp_path / "Audiobooks")})
    left = uploads_dir(tmp_path) / "tmpk3x9q2"
    left.mkdir(parents=True)
    (left / "Secret Title.epub").write_bytes(b"PK half a book")
    create_app(settings, studio_overrides={"llm": FakeLLM(), "checker": FakeChecker(), "aligner": None,
                                           "keep_awake": False, "results_dir": tmp_path / "results",
                                           "palette_path": Path(__file__).parent / "fixtures" / "cues.toml"})
    assert not left.exists()
