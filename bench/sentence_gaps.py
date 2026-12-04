"""Silence at every sentence boundary of a take, classified as a chunk join or inside a chunk,
located with the take's stored word timings (read-only; loads no model).

    .venv/bin/python bench/sentence_gaps.py TAKE_ID [TAKE_ID ...]

Used to check the sentence pause at Drama 3 chunk joins (docs/AUDIOBOOKS.md, "Pauses and word timings").
"""
import json, statistics, sys
from pathlib import Path
import numpy as np
from academic_tts.config import load_settings
from academic_tts.studio.align import word_spans
from academic_tts.studio.assemble import read_flac
from academic_tts.studio.cues import Cue, normalize_protected
from academic_tts.studio.pipelines import plan_units, _normalizer, _sentence_spans, _MARKERS
from academic_tts.studio.store import Store
from mlx_audio.tts.models.fish_drama3.chunking import split_text

S = load_settings()
st = Store(Path.home() / "Library/Application Support/academic-tts/studio")

def longest_quiet(audio, sr, t0, t1, thr):
    a, b = max(0, int((t0 - 0.3) * sr)), min(len(audio), int((t1 + 0.3) * sr))
    seg = audio[a:b]; frame = int(sr * 0.01); n = len(seg) // frame
    e = 20 * np.log10(np.sqrt(np.mean(seg[: n * frame].reshape(n, frame) ** 2, axis=1)) + 1e-10)
    best = run = 0
    for v in e < thr:
        run = run + 1 if v else 0; best = max(best, run)
    return best * 0.01

for tid in sys.argv[1:]:
    take = json.loads((st.root / f"takes/{tid}/take.json").read_text())
    book = st.book(take["book_id"]); p = take["passage"]; sec = book.section(p["section_id"])
    cues = {k: [Cue.from_json(c) for c in v] for k, v in json.loads((st.root / f"takes/{tid}/cues.json").read_text())["cues"].items()}
    paras = sec.paragraphs[p["start"]:p["end"]]
    rows = []
    for u in plan_units(sec, cues, read_titles=False, paragraphs=paras):
        if u.kind != "text":
            continue
        meta = json.loads((st.root / f"takes/{tid}/units/{u.file_stem}.json").read_text())
        words = meta["word_times"]                       # [start, end, t0, t1] over u.plain_text
        audio, sr = read_flac(st.root / f"takes/{tid}/units/{u.file_stem}.flac")
        frame = int(sr * 0.01); n = len(audio) // frame
        thr = (20 * np.log10(np.sqrt(np.mean(audio[: n * frame].reshape(n, frame) ** 2, axis=1)) + 1e-10)).max() - 35
        # word index where each chunk after the first begins
        chunks = split_text(normalize_protected(u.tts_text, _normalizer(S)))
        counts = [len(word_spans(_MARKERS.sub("", c))) for c in chunks]
        chunk_first = set(np.cumsum(counts)[:-1].tolist())
        para = next(x for x in paras if x.id == u.paragraph_id)
        spans = [(a - u.char_start, b - u.char_start) for a, b in _sentence_spans(para.text, para.sentences)
                 if u.char_start <= a and b <= u.char_start + len(u.plain_text)]
        starts = [next(i for i, w in enumerate(words) if w[0] >= a) for a, _ in spans]
        for k in range(1, len(starts)):
            i = starts[k]
            gap = longest_quiet(audio, sr, words[i - 1][3], words[i][2], thr)
            rows.append((i in chunk_first, gap))
    for kind in (True, False):
        g = [x for j, x in rows if j is kind]
        if g:
            print(f"{tid}  {'chunk joins ' if kind else 'inside chunk'}: n={len(g):2d}  median {statistics.median(g):.2f} s  "
                  f"mean {statistics.mean(g):.2f} s  range {min(g):.2f}-{max(g):.2f}  <0.30 s: {sum(x < 0.30 for x in g)}")
