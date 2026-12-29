"""Mandarin prose, mixed Latin text and resumes from whitespace-based enrichment."""

import numpy as np

from lectern.audio import plausibility
from lectern.studio.checks import compare
from lectern.studio.enrich import Enricher, apply_edits, build_request, make_windows
from lectern.studio.jobs import JobContext, JobRecord
from lectern.studio.pipelines import RenderPipeline
from lectern.studio.textmodel import Paragraph
from .test_enrich import FakeLLM, PALETTE
from .test_pipelines import book_with, studio

STYLE = {"expressiveness": 26}


def test_unspaced_sentences_and_mixed_units():
    p = Paragraph("p", "text", "「好嗎？」“好！”她用Python 3.12。 然後呢……再見。")
    assert p.sentences == ["「好嗎？」", "“好！”", "她用Python 3.12。", "然後呢……", "再見。"]
    assert p.words == 12
    assert [p.text[a:b] for a, b in p.sentence_spans] == p.sentences
    assert p.excerpt(1, 3).text == "“好！”她用Python 3.12。"
    assert Paragraph("p", "text", "An old-fashioned word.").words == 3


def test_chinese_windows_and_exact_cues():
    ps = [Paragraph(str(i), "text", "窗外下雨了。明天会放晴！" * 60) for i in range(3)]
    windows = make_windows(ps)
    assert [w.words for w in windows] == [600, 600, 600]
    system, user, _, cap = build_request(windows[0], STYLE, PALETTE)
    assert "Chinese" in system and "[2] 明天会放晴！" in user and cap == 2
    edits = [{"sentence": 2, "kind": "slow", "phrase": "明天会放晴"}]
    result = apply_edits(windows[0], edits, PALETTE, "lively", cap)
    cue, = result.cues["0"]
    assert ps[0].text[cue.start:cue.end] == "明天会放晴" and cue.start == 6
    long = Paragraph("p", "text", "山" * 20)
    assert apply_edits(make_windows([long])[0], [dict(edits[0], sentence=1, phrase=long.text)],
                       PALETTE, "lively", cap).dropped


def test_oversize_paragraph_context_and_offsets(tmp_path):
    # A single unbroken sentence cannot be split at a space or a full stop.
    p = Paragraph("p", "text", "".join(chr(0x4e00 + i) for i in range(9000)))
    q = Paragraph("q", "text", "外面下着雨。" * 80)

    def edits(user):
        phrase = user.split("[1] ")[1][:3]
        return [{"sentence": 1, "kind": "pause", "phrase": phrase}]

    llm = FakeLLM(edits)
    llm.context = 8192
    enriched = Enricher(llm, PALETTE, tmp_path).enrich([p, q], STYLE, parallel=1)
    assert len(enriched["p"]) > 1 and enriched["q"]
    for call in llm.calls:
        assert len((call["system"] + call["user"]).encode()) + call["max_tokens"] < llm.context
    starts = [c.start for c in enriched["p"]]
    assert starts == sorted(set(starts))
    assert [p.text[i:i + 3] for i in starts] == [c["user"].split("[1] ")[1][:3] for c in llm.calls[:-1]]


def test_chinese_speech_checks():
    assert compare("天空，晴朗。", "天 空晴郎").errors == 1
    assert compare("天空，晴朗。", "天 空晴郎").words == 4
    assert compare("一二三四五六七八九", "一二九").longest_missing == 6
    assert plausibility(np.ones(30000), 1000, "山" * 100) is None
    assert plausibility(np.ones(30000), 1000, "x" * 100) is not None


def test_a_paragraph_decides_for_all_its_parts(studio):
    """A long one is read in parts, and the last can be little but numbers."""
    from lectern.studio.pipelines import _normalizer, plan_units
    from lectern.studio.textmodel import Section
    services = studio[0]
    p = Paragraph("s01.p001", "text", "窗外下雨了。" * 200 + "GDP 3.5–4.5 USD。")
    last = plan_units(Section("s01", 1, "", "", "chapter", True, None, [p]), {}, read_titles=False)[-1]
    assert last.part > 0
    last.plain_text = last.tts_text = "GDP 3.5–4.5 USD。"
    assert _normalizer(services.settings, last.plain_text, last.chinese)(last.tts_text) == "GDP 3.5到4.5 USD。"
    # A whole English sentence quoted there is read as English all the same.
    quoted = "The rate rose by 5 ± 2 percent that year."
    assert _normalizer(services.settings, p.text)(quoted) == "The rate rose by 5 plus or minus 2 percent that year."


def test_resume_pre_tokenizer_job(studio):
    services, manager, tmp = studio
    book = book_with(tmp, services.store)
    book.language = "zh"
    p = book.sections[0].paragraphs[0]
    p.text = "月亮升起来。" * 100
    services.store.save_book(book)
    job = JobRecord(id="j_old", kind="render", book_id=book.id, payload={"settings": STYLE},
                    done=["extract", "enrich:0"], phases={"enrich": {"done": 1, "total": 2}},
                    audio_total_s=1)
    ctx = JobContext(job, manager, services.store, services.runtime, services.settings, services.llm)
    services.store.write_json("jobs/j_old/plan.json", {"sections": ["s01"]})
    services.llm.chat_json = FakeLLM([{"sentence": 1, "kind": "pause", "phrase": "月亮"}]).chat_json
    pipeline = RenderPipeline(services)
    pipeline.phases(ctx)
    steps = pipeline.steps(ctx)
    for step in steps:
        if step.phase == "narrate":
            break
        if step.key not in job.done:
            step.run(ctx)
            job.done.append(step.key)
    assert services.store.read_json("jobs/j_old/cues.json")["cues"][p.id][0]["start"] == 0
    assert job.audio_total_s > 60
    # The same plan is stable on a second resume.
    pipeline.phases(ctx)
    assert all(s.key in job.done for s in pipeline.steps(ctx) if s.phase == "enrich")


def test_server_context_error_retries_smaller_windows(tmp_path):
    import httpx
    from lectern.studio.llm import LMStudio

    calls = []

    def handler(request):
        calls.append(request)
        if len(calls) == 1:
            return httpx.Response(400, json={"error": "The number of tokens exceeds the context length."})
        answer = '{"edits":[{"sentence":1,"kind":"pause","phrase":"山间"}]}'
        return httpx.Response(200, json={"choices": [{"message": {"content": answer}}]})

    llm = LMStudio("http://localhost", "fake", "test", 16384, 300, transport=httpx.MockTransport(handler))
    ps = [Paragraph(str(i), "text", "山间微风。" * 100) for i in range(2)]
    out = Enricher(llm, PALETTE, tmp_path).enrich(ps, STYLE)
    assert len(calls) == 3 and [out[p.id][0].start for p in ps] == [0, 0]


def test_chinese_take_uses_mandarin_whisper(studio):
    from .test_pipelines import wait_done

    services, manager, tmp = studio
    services.settings.studio["asr_check"] = True
    book = book_with(tmp, services.store)
    book.language = "zh-Hans"
    p = book.sections[0].paragraphs[0]
    p.text = "落日映在水面。"
    services.store.save_book(book)
    languages = []

    def transcribe(audio, sr, *, language):
        languages.append(language)
        return "落日 映在水面"

    services.checker.transcribe = transcribe
    take, job = services.create_take(book.id, {"section_id": "s01", "start": 0, "end": 1},
                                     {"voice": "drama3-narrator", "expressiveness": 0})
    job = wait_done(manager, job.id)
    assert job.status == "done", job.message
    assert languages == ["zh"]
    assert services.take(take["id"])["checks"]["wer"] == 0


def test_chinese_epub_counts_body_without_enabling_copyright(epub_factory):
    from lectern.studio.ingest import ingest

    text = "这是一段没有空格的中文。" * 10
    path = epub_factory([("版权信息", [text]), ("序言", [text]), ("", [text])])
    book = ingest(path)
    assert [s.include for s in book.sections] == [False, True, True]


def test_a_number_cut_off_by_a_cue_is_still_read_in_chinese(studio):
    """Cues split a paragraph into pieces before its symbols are spelled out: "37°C" alone holds no Han character."""
    from conftest import FakeEngine

    from .test_pipelines import wait_done

    services, manager, tmp = studio
    book = book_with(tmp, services.store)
    p = book.sections[0].paragraphs[0]
    p.text = "窗外下雨了。" * 30 + "气温是37°C。"
    services.store.save_book(book)
    services.llm.chat_json = FakeLLM([{"sentence": 31, "kind": "pause", "phrase": "37"}]).chat_json
    _take, job = services.create_take(book.id, {"section_id": "s01", "start": 0, "end": 1}, {"expressiveness": 60})
    job = wait_done(manager, job.id)
    assert job.status == "done", job.message
    assert "".join(c["text"] for c in FakeEngine.unit_calls).endswith("气温是[pause] 37摄氏度。")


def test_a_sentence_read_live_follows_its_paragraph(studio):
    from lectern.studio.live import LiveReader

    services, _manager, tmp = studio
    book = book_with(tmp, services.store)
    chinese, english = book.sections[0].paragraphs
    chinese.text = "今天外面有多热？37°C。"
    english.text = "How hot is it today? 37 °C. The sign says 热±3."
    services.store.save_book(book)
    live = LiveReader(services, None)
    assert live.plan(book.id, "s01", chinese.id, 1, 2, None)["spoken"] == ["37摄氏度。"]
    assert live.plan(book.id, "s01", english.id, 1, 2, None)["spoken"] == ["37 degrees Celsius."]
