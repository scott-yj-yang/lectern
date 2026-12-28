# Chinese Word Timing Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Read page highlights the character being spoken in Chinese text, in new and already rendered chapters.

**Architecture:** `map_alignment` maps the aligner's items onto the text by walking its characters, whatever tokenizer the aligner used. One helper, `needs_timing`, decides everywhere whether a unit must be (re)timed; units record which mapper timed them. The app only changes how wide a one-character highlight is.

**Tech Stack:** Python 3.12, pytest; Swift 6.2, SwiftUI/AppKit, Swift Testing; Qwen3-ForcedAligner through mlx-audio 0.6.9.

**Spec:** `docs/superpowers/specs/2026-12-27-ui-overhaul-design.md`, *Phase 1: Chinese word timing*

## Global Constraints

- The book's words never change; `words` stay `{start, end, t0, t1}`: offsets are Python code points, times are seconds.
- Logs never contain book text, titles or paths.
- English results must not change: every existing test in `tests/studio/test_align.py` passes unmodified.
- No new packages and no downloads. Run Python with `uv run --offline`.
- Test first: write the test, watch it fail, implement, watch it pass.
- Commit messages: no `Co-Authored-By` and no AI attribution of any kind. Never commit to `master`.
- Do not touch the running service, `~/Library/Application Support/Lectern`, or `config/local.toml`.

## Review Focus

1. Mixed text ("她用 Python 3.12 写了"): Han characters and Latin words both timed, whichever tokenizer (`3.12` as one item or as `3`,`12`). Task 1.
2. A repeated character ("看看看"): each occurrence gets its own span, in order. Task 1.
3. A chapter whose stored `word_times` is `[]` from the old mapper is timed again once, and not a second time if the new result is still sparse. Task 2.
4. A paragraph with no letters or digits ("* * *", "……") never makes a chapter look untimed. Task 2.
5. The highlight on one Han character doesn't cover its neighbours; the one on an English word looks as before. Task 3.

---

### Task 1: Map the aligner's items by walking the text

**Files:**
- Modify: `src/lectern/studio/align.py`
- Test: `tests/studio/test_align.py`

**Interfaces:**
- Produces: `word_spans(text) -> list[tuple[int, int, str]]` (now one entry per Han character); `map_alignment(text, items, duration_s=None) -> list[dict]` (same shape); `needs_timing(text: str, meta: dict | None) -> bool`; `TIMING_REV = 2`; `_language_name(code: str, text: str = "") -> str`.

Definitions the tests rely on:
- *Kept* characters are the ones `_kept` accepts (letters, numbers, `'`). *Han* is the aligner's own range (`qwen3_forced_aligner.is_cjk_char`: U+4E00–9FFF, 3400–4DBF, 20000–2A6DF, 2A700–2B73F, 2B740–2B81F, 2B820–2CEAF, F900–FAFF), kept as a private function here; `text_units.HAN` is wider (`〇`) and must not be used for it.
- Mapping, first choice: if the items' kept characters joined equal the text's kept characters joined, give each item the next characters in order. Its span runs from its first to its last character.
- Mapping, fallback (they differ): difflib on tokens, as today, with `word_spans(text)` as the text's tokens.
- Attached punctuation: inside a whitespace-separated token that has **no** Han, a span also takes the token's leading characters (first item in the token) and everything up to the next kept character (every item). Inside a token with Han, a span is the bare characters.

- [ ] **Step 1: Write the failing tests** (add to `tests/studio/test_align.py`; import `needs_timing`, `TIMING_REV`, `_language_name`)

```python
def spoken(text, words):
    return [text[w["start"]:w["end"]] for w in words]


def chars(s, step=0.2):
    """The aligner's items for Chinese: one per character."""
    return [(c, i * step, (i + 1) * step) for i, c in enumerate(s)]


def test_chinese_is_timed_by_character():
    text = "月亮升起来。他说：“你好！”"
    words = map_alignment(text, chars("月亮升起来他说你好"))
    assert spoken(text, words) == list("月亮升起来他说你好")
    assert words[5] == {"start": 6, "end": 7, "t0": 1.0, "t1": 1.2}


def test_repeated_characters_keep_their_order():
    text = "看看，看。"
    words = map_alignment(text, chars("看看看"))
    assert [(w["start"], w["t0"]) for w in words] == [(0, 0.0), (1, 0.2), (3, 0.4)]


@pytest.mark.parametrize("items", [["她", "用", "Python", "312", "写", "了", "它"],
                                   ["她", "用", "Python", "3", "12", "写", "了", "它"]])
def test_mixed_text_maps_with_either_tokenizer(items):
    text = "她用 Python 3.12 写了它。"
    words = map_alignment(text, [(w, i * 0.3, i * 0.3 + 0.2) for i, w in enumerate(items)])
    assert spoken(text, words)[:3] == ["她", "用", "Python"]
    assert spoken(text, words)[-3:] == ["写", "了", "它"]
    assert "".join(spoken(text, words)[3:-3]) == "3.12"


def test_latin_glued_to_han_is_a_word_of_its_own():
    text = "他说hello,world吧"
    words = map_alignment(text, [("他", 0, .1), ("说", .1, .2), ("helloworld", .2, .8), ("吧", .8, 1)])
    assert spoken(text, words) == ["他", "说", "hello,world", "吧"]


def test_chinese_survives_a_missing_character():
    text = "月亮升起来。"
    words = map_alignment(text, [("月", 0, .1), ("亮", .1, .2), ("起", .4, .5), ("来", .5, .6)])
    assert spoken(text, words) == ["月", "亮", "起", "来"]


def test_word_spans_split_han_and_keep_latin_words():
    text = "用 Python写。"
    assert [(text[a:b], w) for a, b, w in word_spans(text)] == [("用", "用"), ("Python", "Python"), ("写", "写")]


def test_needs_timing():
    zh, en = "月亮升起来。", "Few visitors ever."
    assert needs_timing(zh, None) and needs_timing(zh, {"word_times": None})
    assert needs_timing(zh, {"word_times": []})                                   # the old mapper's empty result
    assert not needs_timing(zh, {"word_times": [], "timing_rev": TIMING_REV})     # tried by this one: not again
    assert not needs_timing(zh, {"word_times": [[i, i + 1, i, i + 1] for i in range(5)]})
    assert needs_timing("她用 Python 写了一个很长的程序。", {"word_times": [[3, 9, 0, 1]]})
    assert not needs_timing(en, {"word_times": [[0, 3, 0, 1], [4, 12, 1, 2]]})
    for bare in ("* * *", "……", ""):
        assert not needs_timing(bare, None)


def test_the_language_follows_the_text_when_it_is_han():
    assert [_language_name(c) for c in ("zh", "zh-CN", "zh_CN", "zho", "chi", "cmn", "ZH-Hant")] == ["Chinese"] * 7
    assert _language_name("yue") == "Cantonese"
    assert _language_name("en", "月亮升起来。") == "Chinese"          # a wrong EPUB tag
    assert _language_name("ja", "月が昇る。私はそれを見た。") == "Japanese"
    assert _language_name("en-US", "The word 道 means way.") == "English"
    assert _language_name("und") == "English"
```

- [ ] **Step 2: Run them and see them fail**

Run: `uv run --offline pytest -q tests/studio/test_align.py`
Expected: an ImportError for `needs_timing`; with only the names stubbed, the new tests fail on their assertions and the seven old ones pass.

- [ ] **Step 3: Implement** in `align.py` to the definitions above. `Aligner.align` passes `text` to `_language_name`. Text counts as Chinese when at least half of its kept characters are Han and it has no kana, unless the code is `ja` or `ko` (or `yue`, which stays Cantonese). `needs_timing` counts kept characters inside the stored `[start, end, …]` spans; "under half covered" needs timing, only when `timing_rev` is older than `TIMING_REV`. The log line for a count mismatch stays (counts only). Update the module docstring: it still says words are whitespace-separated.

- [ ] **Step 4: Run the file, then the whole suite**

Run: `uv run --offline pytest -q tests/studio/test_align.py && uv run --offline pytest -q`
Expected: all pass.

- [ ] **Step 5: Commit** — `git commit -m "Word timing: map the aligner's items by walking the text, so Chinese is timed by character"`

---

### Task 2: Time (and re-time) Chinese chapters and takes

**Files:**
- Modify: `src/lectern/studio/pipelines.py` (`align_take`, `narrate_unit`, `reading_segments`, `AlignPipeline`), `src/lectern/studio/api.py` only if a test needs it
- Modify: `tests/studio/test_pipelines.py` (`FakeAligner`)
- Test: `tests/studio/test_reader.py`, `tests/studio/test_pipelines.py`

**Interfaces:**
- Consumes: `needs_timing(text, meta)`, `TIMING_REV` from Task 1.
- Produces: unit meta gains `"timing_rev": TIMING_REV`, written together with `word_times` whenever an alignment succeeded (all three writers). `/studio` responses are unchanged.

- [ ] **Step 1: Make `FakeAligner` honest.** It must build its items the way the real aligner does, without `word_spans`: split on whitespace, drop characters that aren't letters, numbers or `'`, split Han characters out one by one (write this in the fake). It still returns `map_alignment(text, items, duration_s=…)`. The suite must stay green.

- [ ] **Step 2: Write the failing tests** (in `test_reader.py`, using the file's `studio` fixture and helpers; build a Chinese section with the helpers in `tests/studio/test_chinese.py`)

```python
def test_a_chinese_chapter_is_timed_by_character(...):
    # render a chapter whose paragraph is "月亮升起来。他说：“你好！”", align it, read it
    # -> timing == "words"; the segment's words are ["月","亮","升","起","来","他","说","你","好"], in order, inside the segment
    # -> its two sentences have different times, each inside the paragraph's

def test_a_chapter_the_old_mapper_left_empty_is_timed_again_once(...):
    # after rendering, write word_times=[] and no timing_rev into every text unit's stored json
    # -> reading()["timing"] == "paragraphs"
    # align_chapter -> done; every text unit has word_times and timing_rev == TIMING_REV; timing == "words"
    # align_chapter again -> the aligner isn't called again

def test_a_sparse_result_is_not_retried_forever(...):
    # an aligner that returns [] : after one align job timing == "words" is reported and a second job aligns nothing

def test_a_unit_without_letters_never_blocks_word_timing(...):
    # a chapter with a "* * *" paragraph whose meta has word_times None: reading()["timing"] == "words"
```

In `test_pipelines.py`: `align_take` re-times a take whose stored units have `[]` and no `timing_rev`; and when the aligner raises (for example ImportError), `align_take` leaves that unit untimed, still returns the take, and `POST /studio/takes/{id}/align` answers 200.

- [ ] **Step 3: Run them and see them fail**

Run: `uv run --offline pytest -q tests/studio/test_reader.py tests/studio/test_pipelines.py`
Expected: the new tests fail (nothing re-times; the raising aligner escapes `align_take`).

- [ ] **Step 4: Implement.** Replace the three `word_times is None` checks with `needs_timing(u.plain_text, meta)`. `reading_segments` reports `"words"` when no text unit needs timing. `align_take` treats an aligner failure as `AlignPipeline` does (log the unit key and the exception's type only; runtime-control exceptions still propagate). Keep step keys unchanged. A re-time of a unit whose job step key is already done in an *older* job must still run: align jobs are new jobs, so check that with the second test, and don't add a bypass.

- [ ] **Step 5: Run the whole suite**

Run: `uv run --offline pytest -q`
Expected: all pass.

- [ ] **Step 6: Commit** — `git commit -m "Word timing: Chinese chapters and takes the old mapper left empty are timed when next opened"`

---

### Task 3: A highlight that fits one Han character

**Files:**
- Create: `apps/Lectern/Sources/LecternKit/Studio/HighlightShape.swift`
- Modify: `apps/Lectern/Sources/LecternKit/Studio/EnrichedTextView.swift` (word fill, about line 464), `apps/Lectern/Sources/LecternKit/Studio/ReaderPagesView.swift` (`fill(range)`, about line 516)
- Modify: `apps/Lectern/Sources/LecternKit/PreviewData+Reader.swift` only if a Chinese demo chapter is needed for the test
- Test: `apps/Lectern/Tests/LecternKitTests/HighlightShapeTests.swift`, `TimingTests.swift`, `TextRenderingTests.swift`

**Interfaces:**
- Produces: `enum HighlightShape { static func wordPadding(_ text: some StringProtocol) -> CGFloat }`: 0.5 when the text is Han only, 2.5 otherwise; `extension Character { var isHan: Bool }`.

- [ ] **Step 1: Write the failing tests**
  - `wordPadding("月") == 0.5`, `wordPadding("月亮") == 0.5`, `wordPadding("moon") == 2.5`, `wordPadding("snow.") == 2.5`, `wordPadding("") == 2.5`.
  - `PlaybackCursor` over a segment "月亮升起来。" with one word per character returns `.word(i, sentence: 0)` for each character's time.
  - The text of a 3,000-character paragraph timed per character builds with `CueLayout`/`join` in under 250 ms (follow the existing 1,000-piece test in `TextRenderingTests`); report the measured time. If it doesn't, join the pieces of a paragraph in a balanced tree rather than one after another, and measure again.

- [ ] **Step 2: Run** `swift test --package-path apps/Lectern --filter HighlightShape` — Expected: build error, no `HighlightShape`.

- [ ] **Step 3: Implement.** Both drawing places use `wordPadding` for the horizontal inset of the *word* fill; the vertical inset and the sentence fill stay as they are. In Pages the word and sentence share `fill(range)`: pass the horizontal inset in.

- [ ] **Step 4: Run** `swift test --package-path apps/Lectern` — Expected: all pass. (`eventually` waits in PlaybackRoutingTests and DownloadManagerTests are known to flake; rerun those alone if they fail, and say so.)

- [ ] **Step 5: Docs.** `docs/AUDIOBOOKS.md`: where word highlighting is described, say Chinese is highlighted character by character and that chapters rendered before this version are timed when first opened. `docs/BACKLOG.md`: move Chinese word timing out of the open list.

- [ ] **Step 6: Commit** — `git commit -m "Reader: the spoken-word highlight fits a single Chinese character"`

---

### Task 4: Check it on real Chinese audio (controller, needs the GPU)

**Files:**
- Create: `bench/chinese_timing.py`, `results/CHINESE_TIMING.md`

**Interfaces:**
- Consumes: `Aligner`, `map_alignment`, `needs_timing`; `studio.checks` for Whisper.

- [ ] **Step 1:** `bench/chinese_timing.py --job JOB_ID [--units N]` reads stored units of one render (read only), aligns N of them, and prints counts and times only, never text: characters, share timed, seconds per character (median, p95), share of characters with zero length, and for each Whisper segment the difference between its start and the start of the first character in it (median, p95).
- [ ] **Step 2:** Hold the queue (`/studio/queue/hold`), run it on 20 units of a Chinese render and 20 of an English one, release the queue.
- [ ] **Step 3:** Write the numbers and what they do and don't show into `results/CHINESE_TIMING.md`. Commit.
