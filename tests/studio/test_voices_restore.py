"""Undo for Discard: `POST /studio/voices/candidates/{id}/restore`."""

from __future__ import annotations

import pytest
from conftest import remote_headers

from .test_api_studio import api  # noqa: F401 (fixture)
from .test_voices_api import _all, _candidate, _error, _keep, lib, takes, takes_once  # noqa: F401 (fixtures)

pytestmark = pytest.mark.usefixtures("pitch_once")


def _post(c, cid, what, **kw):
    return c.post(f"/studio/voices/candidates/{cid}/{what}", **kw)


@pytest.mark.parametrize("cid, status", [("zh-d3000", "candidate"), ("d3001", "rejected"), ("q0002", "revoice_failed")])
def test_a_discarded_voice_comes_back_as_it_was(lib, takes, cid, status):  # noqa: F811
    before, record = _candidate(lib, cid), takes.records[cid]
    assert before["status"] == status
    for _ in range(2):                                               # a second press changes nothing
        assert _post(lib, cid, "discard").json() == {**before, "status": "discarded"}
    r = _post(lib, cid, "restore")
    assert (r.status_code, r.json()) == (200, before)
    assert _candidate(lib, cid) == before and type(takes)(takes.folder).records[cid] == record
    assert _error(_post(lib, cid, "restore")) == (409, "candidate_not_discarded")


def test_what_was_discarded_before_this_goes_by_its_checks(lib, takes):  # noqa: F811
    for cid in ("zh-d3000", "d3001", "q0002"):
        takes.put({**takes.records[cid], "status": "discarded"})
    assert [_post(lib, cid, "restore").json()["status"] for cid in ("zh-d3000", "d3001", "q0002")] == [
        "candidate", "rejected", "revoice_failed"]


def test_a_kept_voice_isnt_restored_but_a_removed_one_is(lib):  # noqa: F811
    assert _keep(lib, "d3000").status_code == 200
    assert _error(_post(lib, "d3000", "restore")) == (409, "candidate_not_discarded")
    assert lib.delete("/studio/voices/drama3-d3000").status_code == 200
    assert _post(lib, "d3000", "restore").json()["status"] == "candidate"
    assert _keep(lib, "d3000").status_code == 200


def test_restore_is_for_this_mac_and_for_voices_that_are_there(lib):  # noqa: F811
    assert _error(_post(lib, "nope", "restore")) == (404, "candidate_not_found")
    _post(lib, "zh-d3000", "discard")
    for cid in ("zh-d3000", "nope"):
        assert _error(_post(lib, cid, "restore", headers=remote_headers())) == (403, "local_only")
    assert _candidate(lib, "zh-d3000")["status"] == "discarded"
