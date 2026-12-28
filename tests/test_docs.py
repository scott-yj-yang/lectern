"""The guides and the code agree: links lead somewhere, and what the voices' API answers, and where its code is, is written
down in full."""

from __future__ import annotations

import re

import pytest

from lectern.config import PROJECT_ROOT
from lectern.studio.voices_api import build_voices_router

GUIDES = [PROJECT_ROOT / name for name in ("README.md", "PROJECT.md", "voices/README.md")] + sorted((PROJECT_ROOT / "docs").glob("*.md"))
SOURCES = PROJECT_ROOT / "src" / "lectern"


def _prose(path) -> str:
    """Without its code, where a # is a comment and brackets are no link."""
    return re.sub(r"^```.*?^```", "", path.read_text(), flags=re.M | re.S)


def _anchors(path) -> set[str]:
    """What GitHub calls the headings: lower case, no punctuation, hyphens for spaces."""
    return {re.sub(r"[^\w\- ]", "", title.lower()).strip().replace(" ", "-")
            for title in re.findall(r"^#+ (.+?)\s*$", _prose(path), re.M)}


@pytest.mark.parametrize("guide", GUIDES, ids=lambda path: str(path.relative_to(PROJECT_ROOT)))
def test_links_lead_somewhere(guide):
    text = _prose(guide)
    links = re.findall(r"\]\(([^)\s]+)\)", text) + re.findall(r'(?:src|href)="([^"]+)"', text)
    broken = []
    for link in links:
        if re.match(r"[a-z]+:", link):
            continue   # another site
        name, _, anchor = link.partition("#")
        target = (guide.parent / name).resolve() if name else guide
        if not target.exists() or (anchor and anchor not in _anchors(target)):
            broken.append(link)
    assert broken == []


def _voices_api() -> str:
    guide = (PROJECT_ROOT / "docs" / "AUDIOBOOKS.md").read_text()
    return re.search(r"^### The voices API$(.*?)^## ", guide, re.M | re.S)[1]


def test_every_voices_route_is_in_the_guide_with_who_may_use_it():
    def local_only():
        pass
    routes = {(method, re.sub(r"{\w+}", "{id}", route.path)): any(d.dependency is local_only for d in route.dependencies)
              for route in build_voices_router(None, None, local_only).routes for method in route.methods}
    rows = re.findall(r"^\| `([A-Z]+) (/voices[^`? ]*)[^|]*\| (.*)$", _voices_api().replace(r"\|", "/"), re.M)
    assert {(method, path): "*this Mac*" in does for method, path, does in rows} == routes


def test_every_refusal_of_the_voices_api_is_in_the_guide():
    codes = {code for name in ("voices.py", "voice_job.py", "voices_api.py")
             for code in re.findall(r'VoiceError\(\d+, "(\w+)"', (SOURCES / "studio" / name).read_text())}
    assert {"voice_in_use", "model_missing", "sample_missing"} <= codes   # it finds them
    assert {code for code in codes if f"`{code}`" not in _voices_api()} == set()


def test_the_map_names_every_file_about_voices():
    app = PROJECT_ROOT / "apps" / "Lectern" / "Sources"
    files = [*app.glob("LecternKit/Studio/Voices/*.swift"), *app.glob("**/*+Voices.swift"), *SOURCES.glob("**/voice*.py")]
    assert len(files) > 10   # it finds them
    named = set(re.findall(r"`(?:[^`\s]*/)?([\w+]+\.(?:swift|py))`", (PROJECT_ROOT / "PROJECT.md").read_text()))
    assert {path.name for path in files} - named == set()
