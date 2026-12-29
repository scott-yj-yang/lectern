"""`lectern voices`: making, checking, keeping and listing candidate reference voices (lectern.voices_cli and
lectern.voicemaking), with a fake service and a fake Whisper (spec 2026-12-15-voice-design-design.md)."""

from __future__ import annotations

import argparse
import io
import json
import stat

import numpy as np
import pytest
from scipy.io import wavfile

from lectern import voicemaking as vm
from lectern import voices_cli as vc
from lectern.config import PROJECT_ROOT

pytestmark = pytest.mark.usefixtures("pitch_once")
PASSAGE = ("In this chapter, we examine how neural circuits transform sensory signals into coordinated movement. "
           "We begin with a simple question: what information does the brain need in order to act?")
WORDS = len(PASSAGE.split())
MANDARIN = vm.passage("chinese")


def wav(f0: float, sr: int, minutes: float = WORDS / 150) -> bytes:
    """A take of this length. After 2 s it goes on 40 dB down, too quiet to be tracked for its pitch (nearly all the time
    of these tests went there)."""
    t = np.arange(int(sr * minutes * 60)) / sr
    audio = (0.3 * np.sin(2 * np.pi * f0 * t) * np.where(t < 2, 1, 0.01) * 32767).astype(np.int16)
    buf = io.BytesIO()
    wavfile.write(buf, sr, audio)
    return buf.getvalue()


class FakeService:
    """Answers design takes as tones (Drama 3: 44.1 kHz, Qwen: 24 kHz) and the Studio's jobs."""

    def __init__(self, jobs=(), fail_on_seed=None, f0=200.0, held=False):
        self.calls: list = []
        self.jobs, self.fail_on_seed, self.f0, self.held = list(jobs), fail_on_seed, f0, held

    def get_json(self, path):
        self.calls.append(("GET", path))
        if path == "/studio/queue":
            return {"held": self.held, "jobs": [j for j in self.jobs if j.get("kind") in ("render", "calibrate")]}
        return {"jobs": self.jobs}

    def post_wav(self, path, body):
        self.calls.append(("POST", path, body))
        if body.get("seed") == self.fail_on_seed:
            raise vc.ServiceError(500, "boom")
        sr = 24000 if body.get("model") == vm.QWEN else 44100
        return wav(self.f0, sr, 75 / 200 if body["text"] == MANDARIN else len(body["text"].split()) / 150)


class Transcripts:
    """Whisper stand-in: the passage of the language it is asked for, except the answers queued in `wrong` (consumed
    in order, None = right)."""

    def __init__(self, *answers):
        self.answers, self.languages = list(answers), []

    def __call__(self, audio, sr, *, language):
        self.languages.append(language)
        answer = self.answers.pop(0) if self.answers else None
        return {"en": PASSAGE, "zh": MANDARIN}[language] if answer is None else answer


WRONG = PASSAGE.replace("brain", "train")


@pytest.fixture
def store(tmp_path):
    return vc.CandidateStore(tmp_path / "candidates")


def test_design_drama_records_measured_candidates(store):
    made = vc.design_drama(FakeService(), store, Transcripts(), PASSAGE, range(3000, 3003))
    assert made == ["d3000", "d3001", "d3002"]
    rec = store.records["d3001"]
    assert (rec["method"], rec["seed"], rec["sample_rate"], rec["status"]) == ("drama", 3001, 44100, "candidate")
    assert rec["usable"] and rec["band"] == "higher" and rec["f0_hz"] == pytest.approx(200, rel=0.02)
    assert stat.S_IMODE(store.folder.stat().st_mode) == 0o700
    for f in (store.wav("d3001"), store.file):
        assert stat.S_IMODE(f.stat().st_mode) == 0o600


def test_the_passages():
    """Each is one Drama 3 chunk (a reference read in two would hold a join) and fits the design endpoint's limits."""
    from mlx_audio.tts.models.fish_drama3.chunking import CHUNK_BYTES, flatten_lines, split_by_length

    from lectern.app import DesignRequest
    from lectern.text_units import HAN

    assert vm.passage("english") == (PROJECT_ROOT / "voices" / "narrator.txt").read_text().strip()
    assert MANDARIN == ("清晨，山谷里起了薄雾。老人推开木门，看见远处湖面闪着微光。风从松林吹来，带着泥土和雨水清香。"
                        "小船慢慢靠岸，有人轻声问道：“今天天气怎么样？”老人笑了笑，回答说：“雨停了，我们出发吧！”")
    assert len(HAN.findall(MANDARIN)) == 75
    for language in ("english", "chinese"):
        text = vm.passage(language)
        assert len(split_by_length(flatten_lines(text), CHUNK_BYTES)) == 1
        assert DesignRequest(text=text, seed=1, language=language).text == text


def test_design_drama_in_mandarin(store):
    """The same seed in both languages gives two candidates: neither id, file nor kept voice is shared."""
    service, heard = FakeService(), Transcripts()
    vm.design_drama(service, store, heard, PASSAGE, [3000])
    made = vm.design_drama(service, store, heard, MANDARIN, [3000, 3001], language="chinese")
    assert made == ["zh-d3000", "zh-d3001"] and heard.languages == ["en", "zh", "zh"]
    assert [(c[2]["text"], c[2].get("language")) for c in service.calls] == [(PASSAGE, None)] + [(MANDARIN, "chinese")] * 2
    en, zh = store.records["d3000"], store.records["zh-d3000"]
    assert (en["language"], zh["language"], zh["status"]) == ("english", "chinese", "candidate")
    assert en["wpm"] == 150 and zh["cpm"] == 200 and "wpm" not in zh
    assert store.wav("d3000") != store.wav("zh-d3000") and store.wav("zh-d3000").exists()
    assert vm.design_drama(service, store, heard, MANDARIN, [3000], language="chinese") == []       # it has it already


def test_design_qwen_in_mandarin(store):
    service, heard = FakeService(), Transcripts()
    vm.design_qwen(service, store, heard, PASSAGE, ["A calm voice"], seeds_per=2)
    made = vm.design_qwen(service, store, heard, MANDARIN, ["A calm voice"], seeds_per=2, language="chinese")
    assert made == ["zh-q0001", "zh-q0002"] and heard.languages == ["en"] * 4 + ["zh"] * 4
    assert vm.design_qwen(service, store, heard, PASSAGE, ["A calm voice"], seeds_per=1) == ["q0003"]
    rec = store.records["zh-q0002"]
    assert (rec["file"], rec["source"], rec["seed"], rec["language"]) == ("zh-q0002.wav", "zh-q0002-src.wav", 2, "chinese")
    assert rec["status"] == "candidate" and rec["source_measures"]["cpm"] == 200
    designs = [c[2] for c in service.calls if c[1] == "/admin/design-voice" and c[2]["text"] == MANDARIN]
    assert [(d["language"], d["instruct"]) for d in designs] == [("chinese", "A calm voice")] * 2
    revoice = [c[2] for c in service.calls if c[1] == "/admin/revoice"][2]
    assert (revoice["candidate"], revoice["text"], revoice["ref_text"]) == ("zh-q0001-src.wav", MANDARIN, MANDARIN)


def test_unusable_takes_are_kept_as_rejected(store):
    vc.design_drama(FakeService(), store, Transcripts(WRONG, None), PASSAGE, [3000, 3001])
    assert store.records["d3000"]["status"] == "rejected" and not store.records["d3000"]["usable"]
    assert store.records["d3000"]["reason"] == "said a word wrong" and "reason" not in store.records["d3001"]


def test_a_second_run_skips_seeds_it_already_has(store):
    vc.design_drama(FakeService(), store, Transcripts(), PASSAGE, range(3000, 3003))
    again = FakeService()
    assert vc.design_drama(again, store, Transcripts(), PASSAGE, range(3000, 3005)) == ["d3003", "d3004"]
    assert len(again.calls) == 2 and len(store.records) == 5


def test_the_candidates_file_is_saved_after_each_take(store):
    with pytest.raises(vc.ServiceError):
        vc.design_drama(FakeService(fail_on_seed=3001), store, Transcripts(), PASSAGE, range(3000, 3003))
    on_disk = vc.CandidateStore(store.folder).records
    assert list(on_disk) == ["d3000"]


def test_design_qwen_revoices_and_retries(store):
    service = FakeService()
    # the Qwen take is right, the first re-voice is wrong, the second is right
    made = vc.design_qwen(service, store, Transcripts(None, WRONG), PASSAGE, ["A warm, low voice"], seeds_per=1)
    assert made == ["q0001"]
    rec = store.records["q0001"]
    assert (rec["method"], rec["description"], rec["status"]) == ("qwen", "A warm, low voice", "candidate")
    assert (rec["source"], rec["source_sample_rate"], rec["sample_rate"]) == ("q0001-src.wav", 24000, 44100)
    revoices = [c[2] for c in service.calls if c[1] == "/admin/revoice"]
    assert [r["candidate"] for r in revoices] == ["q0001-src.wav"] * 2 and rec["revoice_seed"] == revoices[1]["seed"]
    assert revoices[0]["ref_text"] == PASSAGE and revoices[0]["model"] == vm.DRAMA
    # three failed re-voices drop the candidate
    vc.design_qwen(FakeService(), store, Transcripts(None, WRONG, WRONG, WRONG), PASSAGE, ["A bright voice"], seeds_per=1)
    assert store.records["q0002"]["status"] == "revoice_failed" and not store.records["q0002"]["usable"]
    assert store.records["q0002"]["reason"] == "said a word wrong" and "reason" not in rec


def test_a_qwen_take_that_fails_is_not_revoiced(store):
    service = FakeService()
    vc.design_qwen(service, store, Transcripts(WRONG), PASSAGE, ["A husky voice"], seeds_per=1)
    assert store.records["q0001"]["status"] == "rejected"
    assert not [c for c in service.calls if c[1] == "/admin/revoice"]


def test_no_revoice_keeps_the_qwen_take(store):
    service = FakeService()
    vc.design_qwen(service, store, Transcripts(), PASSAGE, ["A calm voice"], seeds_per=2, revoice=False)
    assert [store.records[i]["file"] for i in ("q0001", "q0002")] == ["q0001-src.wav", "q0002-src.wav"]
    assert store.records["q0001"]["sample_rate"] == 24000
    assert not [c for c in service.calls if c[1] == "/admin/revoice"]


def test_two_runs_at_once_never_share_a_number(store):
    """Each in its own process, on one folder: a number is taken before its voice is made, also when it never is."""
    class Meanwhile(Transcripts):
        def __call__(self, audio, sr, *, language):
            if not self.languages:
                other = vc.CandidateStore(store.folder)
                with pytest.raises(vc.ServiceError):
                    vc.design_qwen(FakeService(fail_on_seed=2), other, Transcripts(), PASSAGE, ["A husky voice"], 1)
                assert vc.design_qwen(FakeService(), other, Transcripts(), PASSAGE, ["A bright voice"], 1) == ["q0003"]
            return super().__call__(audio, sr, language=language)
    assert vc.design_qwen(FakeService(), store, Meanwhile(), PASSAGE, ["A calm voice"], 2) == ["q0001", "q0004"]
    assert {cid: rec["description"] for cid, rec in vc.CandidateStore(store.folder).records.items()} == {
        "q0001": "A calm voice", "q0003": "A bright voice", "q0004": "A calm voice"}
    assert vc.CandidateStore(store.folder).reserved == {"q0002"}
    assert vc.design_qwen(FakeService(), store, Transcripts(), MANDARIN, ["A calm voice"], 1, language="chinese") == ["zh-q0001"]


def _args(**kw):
    base = {"voices_cmd": "design", "method": "drama", "count": 2, "first_seed": 3000, "describe": None,
            "descriptions": None, "seeds": 1, "no_revoice": False, "json": False, "language": "english"}
    return argparse.Namespace(**{**base, **kw})


def test_design_refuses_while_the_studio_works(settings, tmp_path, capsys):
    settings.studio["voice_candidates_dir"] = str(tmp_path / "candidates")
    for job in ({"status": "running"}, {"status": "queued"}, {"status": "waiting"}):
        service = FakeService(jobs=[job])
        assert vc.run(_args(), settings=settings, service=service, transcribe=Transcripts()) == 1
        assert not [c for c in service.calls if c[0] == "POST"]
    assert "pause or wait" in capsys.readouterr().err
    held = FakeService(jobs=[{"status": "queued", "pause_reason": "held"}, {"status": "done"}])
    assert vc.run(_args(), settings=settings, service=held, transcribe=Transcripts()) == 0


def test_a_held_queue_lets_voices_be_made(settings, tmp_path):
    """The shapes `GET /studio/jobs` gives after `hold()`: only the render that was running says "held"; the renders
    behind it stay plain "queued", and `GET /studio/queue` says the queue is held. Takes are never held."""
    settings.studio["voice_candidates_dir"] = str(tmp_path / "candidates")
    renders = [{"kind": "render", "status": "queued", "pause_reason": "held"},
               {"kind": "render", "status": "queued", "pause_reason": None},
               {"kind": "calibrate", "status": "queued", "pause_reason": None}]
    service = FakeService(jobs=renders, held=True)
    assert vc.run(_args(), settings=settings, service=service, transcribe=Transcripts()) == 0
    assert vc.run(_args(), settings=settings, service=FakeService(jobs=renders[1:]), transcribe=Transcripts()) == 1
    take = FakeService(jobs=[*renders, {"kind": "take", "status": "queued", "pause_reason": None}], held=True)
    assert vc.run(_args(), settings=settings, service=take, transcribe=Transcripts()) == 1
    running = FakeService(jobs=[{"kind": "render", "status": "running", "pause_reason": None}], held=True)
    assert vc.run(_args(), settings=settings, service=running, transcribe=Transcripts()) == 1


def test_design_refuses_while_voices_are_being_made(settings, tmp_path, capsys):
    """Both would make the same Drama 3 seeds. Holding the render queue doesn't hold that job."""
    settings.studio["voice_candidates_dir"] = str(tmp_path / "candidates")
    for status in ("queued", "running", "waiting"):
        service = FakeService(jobs=[{"kind": "voices", "status": status, "pause_reason": None}], held=True)
        assert vc.run(_args(), settings=settings, service=service, transcribe=Transcripts()) == 1
        assert not [c for c in service.calls if c[0] == "POST"]
    assert "making voices" in capsys.readouterr().err


def test_an_unreachable_service_says_so(settings, tmp_path, capsys):
    settings.studio["voice_candidates_dir"] = str(tmp_path / "candidates")

    class Down(FakeService):
        def get_json(self, path):
            raise vc.ServiceError(0, "connection refused")
    assert vc.run(_args(), settings=settings, service=Down(), transcribe=Transcripts()) == 1
    assert "service" in capsys.readouterr().err.lower()


def test_a_service_timeout_is_retried_once(monkeypatch):
    """The service's 504 (it waited DESIGN_TIMEOUT_S) and the socket's own timeout both count as timed out."""
    import urllib.error

    def gateway_timeout(req, timeout):
        body = io.BytesIO(json.dumps({"error": {"message": "still waiting", "code": "timeout"}}).encode())
        raise urllib.error.HTTPError(req.full_url, 504, "Gateway Timeout", {}, body)

    monkeypatch.setattr(vc.urllib.request, "urlopen", gateway_timeout)
    service = vc.HttpService.__new__(vc.HttpService)
    service.base, service.token = "http://127.0.0.1:1", None
    with pytest.raises(vc.ServiceError) as e:
        service.post_wav("/admin/design-voice", {})
    assert e.value.timed_out and e.value.status == 504

    class Slow:
        calls = 0

        def post_wav(self, path, body):
            Slow.calls += 1
            if Slow.calls == 1:
                raise vc.ServiceError(504, "still waiting", timed_out=True)
            return b"RIFF"
    assert vm.post_wav(Slow(), "/admin/design-voice", {}) == b"RIFF" and Slow.calls == 2


def test_import_old_measures_the_first_rounds_takes(store, tmp_path):
    old = tmp_path / "drama3-candidates"
    old.mkdir()
    (old / "seed2000.wav").write_bytes(wav(130, 44100))
    (old / "rejected-seed2006.wav").write_bytes(wav(130, 44100))
    assert vc.import_old(store, Transcripts(), old, PASSAGE) == ["d2000"]
    assert store.records["d2000"]["band"] == "lower" and store.wav("d2000").exists()
    assert vc.import_old(store, Transcripts(), old, PASSAGE) == []          # once only


def test_import_leaves_out_the_voices_already_in_use(store, tmp_path):
    """The first round's folder also holds the takes that became voices (drama3-2005, -2008, -2009): they aren't new."""
    old = tmp_path / "drama3-candidates"
    old.mkdir()
    for seed in (2000, 2005, 2008):
        (old / f"seed{seed}.wav").write_bytes(wav(130, 44100))
    in_use = {"drama3-narrator", "drama3-2005", "drama3-2008"}
    assert vc.import_old(store, Transcripts(), old, PASSAGE, in_use=in_use) == ["d2000"]
    assert set(store.records) == {"d2000"}


def test_list_json(settings, tmp_path, capsys):
    settings.studio["voice_candidates_dir"] = str(tmp_path / "candidates")
    vc.design_drama(FakeService(), vc.CandidateStore(tmp_path / "candidates"), Transcripts(), PASSAGE, [3000])
    assert vc.run(_args(voices_cmd="list", json=True), settings=settings, service=FakeService()) == 0
    listed = json.loads(capsys.readouterr().out)
    assert [c["id"] for c in listed["candidates"]] == ["d3000"]


def test_the_command_makes_lists_and_keeps_mandarin_voices(settings, tmp_path, capsys, monkeypatch):
    from lectern.config import load_settings

    settings.studio["voice_candidates_dir"] = str(tmp_path / "candidates")
    monkeypatch.setattr(vc, "expand_path", lambda p: tmp_path / p)          # voices/designed, not this tree's
    parser = argparse.ArgumentParser()
    vc.add_parsers(parser.add_subparsers(dest="voices_cmd", required=True))
    design = ["design", "--method", "drama", "--count", "1"]
    assert parser.parse_args(design).language == "english"
    service, heard = FakeService(), Transcripts(vm.passage("english"))
    for argv in (design, [*design, "--language", "chinese"]):
        assert vc.run(parser.parse_args(argv), settings=settings, service=service, transcribe=heard) == 0
    assert [c[2]["text"] for c in service.calls if c[0] == "POST"] == [vm.passage("english"), MANDARIN]
    capsys.readouterr()
    assert vc.run(parser.parse_args(["list"]), settings=settings) == 0
    english, mandarin = capsys.readouterr().out.splitlines()
    assert english == "d3000    200 Hz  higher  150 wpm  candidate"
    assert mandarin == "zh-d3000  200 Hz  higher  200 cpm  candidate"

    for cid in ("d3000", "zh-d3000"):
        assert vc.run(parser.parse_args(["add", cid, "--group", "female"]), settings=settings) == 0
    voices = load_settings(settings.config_dir).voices
    kept = voices["drama3-zh-d3000"]
    assert (kept.language, kept.ref_text, kept.label) == ("chinese", MANDARIN, "Drama 3 · zh-d3000 (female, Mandarin)")
    assert kept.ref_audio == tmp_path / "voices/designed/zh-d3000.wav" and kept.ref_audio.exists()
    assert (voices["drama3-d3000"].language, voices["drama3-d3000"].ref_text) == ("english", vm.passage("english"))
    assert (settings.config_dir / "voices.local.toml").read_text().count("language = ") == 1


def _three_bands(store):
    for seed, f0 in ((3000, 120), (3001, 170), (3002, 220)):
        vc.design_drama(FakeService(f0=f0), store, Transcripts(), PASSAGE, [seed])
    vc.design_drama(FakeService(f0=170), store, Transcripts(WRONG), PASSAGE, [3003])          # rejected
    vc.design_qwen(FakeService(f0=230), store, Transcripts(), PASSAGE, ["<script>alert(1)</script> a bright voice"],
                   seeds_per=1)


def test_page_groups_by_pitch_band(store):
    _three_bands(store)
    page = vc.render_page(store)
    heads = [page.index(h) for h in ("Lower pitch", "Middle pitch", "Higher pitch")]
    assert heads == sorted(heads)
    assert page.index('src="d3000.wav"') < heads[1] < page.index('src="d3001.wav"') < heads[2] < page.index('src="d3002.wav"')
    assert "d3003" not in page and 'src="q0001.wav"' in page
    assert "&lt;script&gt;" in page and "<script>alert" not in page
    assert "guide" in page and "lectern voices add" in page
    assert "Mandarin" not in page
    vm.design_drama(FakeService(f0=170), store, Transcripts(), MANDARIN, [3000], language="chinese")
    page = vc.render_page(store)
    assert 'src="zh-d3000.wav"' in page and "Mandarin · 170 Hz · 200 cpm" in page


def test_add_copies_and_appends_a_voice(settings, store, tmp_path):
    from lectern.config import load_settings

    _three_bands(store)
    local = settings.config_dir / "voices.local.toml"
    designed = tmp_path / "designed"
    vid = vc.add_voice(store, "d3002", "female", None, designed_dir=designed, local_toml=local, ref_text=PASSAGE)
    assert vid == "drama3-d3002"
    for f in (designed / "d3002.wav", designed / "d3002.txt"):
        assert stat.S_IMODE(f.stat().st_mode) == 0o600
    assert stat.S_IMODE(designed.stat().st_mode) == 0o700
    v = load_settings(settings.config_dir).voices[vid]
    assert (v.label, v.model, v.ref_audio, v.ref_text) == ("Drama 3 · d3002 (female)", "drama3-bf16",
                                                            designed / "d3002.wav", PASSAGE)
    q = vc.add_voice(store, "q0001", "non-binary", None, designed_dir=designed, local_toml=local, ref_text=PASSAGE)
    assert load_settings(settings.config_dir).voices[q].label == "Drama 3 · q0001 (non-binary, designed)"
    named = vc.add_voice(store, "d3000", "male", 'Low "Baritone"', designed_dir=designed, local_toml=local,
                         ref_text=PASSAGE)
    assert load_settings(settings.config_dir).voices[named].label == 'Low "Baritone"'


def test_a_take_recorded_before_languages_is_english(settings, store, tmp_path):
    from lectern.config import load_settings

    vm.design_drama(FakeService(), store, Transcripts(), PASSAGE, [3000])
    del store.records["d3000"]["language"]
    assert " 150 wpm " in vm.candidate_line(store.records["d3000"])
    vid = vm.add_voice(store, "d3000", "female", None, designed_dir=tmp_path / "designed",
                       local_toml=settings.config_dir / "voices.local.toml")
    kept = load_settings(settings.config_dir).voices[vid]
    assert (kept.language, kept.ref_text, kept.label) == ("english", vm.passage("english"), "Drama 3 · d3000 (female)")


def test_add_refuses_twice_and_refuses_unusable(settings, store, tmp_path):
    _three_bands(store)
    local = settings.config_dir / "voices.local.toml"
    kw = {"designed_dir": tmp_path / "designed", "local_toml": local, "ref_text": PASSAGE}
    vc.add_voice(store, "d3001", "non-binary", None, **kw)
    before = local.read_text()
    with pytest.raises(ValueError, match="already"):
        vc.add_voice(store, "d3001", "male", None, **kw)
    with pytest.raises(ValueError, match="usable"):
        vc.add_voice(store, "d3003", "male", None, **kw)
    with pytest.raises(ValueError, match="no candidate"):
        vc.add_voice(store, "d9999", "male", None, **kw)
    with pytest.raises(ValueError, match="group"):
        vc.add_voice(store, "d3000", "baritone", None, **kw)
    with pytest.raises(ValueError, match="already"):   # an id voices.toml has would stop the service at start
        vc.add_voice(store, "d3000", "male", None, **kw, in_use={"drama3-d3000"})
    assert local.read_text() == before


def test_add_always_leaves_a_voice_list_the_service_can_load(settings, store, tmp_path):
    """A bad voices.local.toml stops `lectern restart` and every `lectern` command: the file is checked before it is
    written, written whole, and private like local.toml."""
    from lectern.config import load_settings

    _three_bands(store)
    local = settings.config_dir / "voices.local.toml"
    kw = {"designed_dir": tmp_path / "designed", "local_toml": local, "ref_text": PASSAGE}
    vid = vc.add_voice(store, "d3000", "male", "Odd\x7flabel\u2028here", **kw)   # TOML forbids a raw DEL
    assert stat.S_IMODE(local.stat().st_mode) == 0o600
    assert load_settings(settings.config_dir).voices[vid].label == "Odd\x7flabel\u2028here"
    assert not list(local.parent.glob("*.part"))


@pytest.mark.parametrize("measures, why", [
    ({"usable": True, "wer": 0.0, "wpm": 150, "peak": 0.5}, None),
    ({"usable": False, "wer": 0.03, "wpm": 150, "peak": 0.5}, "said a word wrong"),
    ({"usable": False, "wer": 0.0, "wpm": 190, "peak": 0.5}, "too fast"),
    ({"usable": False, "wer": 0.0, "wpm": 90, "peak": 1.0}, "too slow, clipped"),
    ({"usable": False, "wer": 0.0, "language": "chinese", "cpm": 190, "peak": 1.0}, "clipped"),
    ({"usable": False, "wer": 0.0, "language": "chinese", "cpm": 310, "peak": 0.5}, "too fast"),
    ({"usable": False}, "not usable"),
])
def test_why_a_take_was_rejected_in_plain_words(measures, why):
    assert vm.rejection(measures) == why


@pytest.mark.parametrize("by_hand", [
    '[voices]\ndrama3-d3000 = {model = "drama3-bf16", label = "One line"}\n',
    '[voices.drama3-d3000]\nmodel = "drama3-bf16"\nlabel = """\n[voices.drama3-d3001]\n"""\n',
])
def test_a_voice_that_cant_be_taken_out_cleanly_stays(settings, tmp_path, by_hand):
    local = settings.config_dir / "voices.local.toml"
    local.write_text(by_hand + '\n[voices.drama3-mine]\nmodel = "drama3-bf16"\nlabel = "Mine"\n')
    before = local.read_bytes()
    with pytest.raises(ValueError, match="left as it was"):
        vm.remove_voice("drama3-d3000", designed_dir=tmp_path / "designed", local_toml=local)
    assert local.read_bytes() == before and not list(local.parent.glob("*.part"))


def test_a_voice_removed_twice_keeps_both_sets_of_files(settings, store, tmp_path):
    vm.design_drama(FakeService(), store, Transcripts(), PASSAGE, [3000])
    kw = {"designed_dir": tmp_path / "designed", "local_toml": settings.config_dir / "voices.local.toml"}
    for _ in range(2):
        vm.remove_voice(vm.add_voice(store, "d3000", None, "Alder", ref_text=PASSAGE, **kw), **kw)
    assert len(list((tmp_path / "designed" / "_removed").iterdir())) == 4
