"""Offline quality analysis of benchmark clips (run after run_benchmark.py, when the GPU is idle).

- Text fidelity: Whisper large-v3-turbo transcribes each clip; word error rate (WER) against the
  input, and recall of the scientific terms listed in the corpus. ASR errors are not TTS errors:
  a low score flags a clip to listen to, it does not prove a mispronunciation.
- Speaker consistency: speaker embeddings from Qwen3-TTS Base's own speaker encoder; cosine
  similarity of each clip to the voice's centroid and (for cloned voices) to the reference.
- Listening comfort proxies: loudness (RMS dBFS) and speaking-rate spread across clips.
- Blinded A/B samples: the same passages from every voice under anonymous labels.

  .venv/bin/python bench/analyze.py results/bench-YYYYMMDD
"""

from __future__ import annotations

import json
import random
import re
import shutil
import statistics
import sys
from difflib import SequenceMatcher
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
CORPUS = json.loads((ROOT / "bench/passages/academic.json").read_text())
ITEMS = {it["id"]: it for cat, items in CORPUS.items() if isinstance(items, list) and items and isinstance(items[0], dict) for it in items}
for it_id, it in ITEMS.items():
    it["category"] = next(c for c, items in CORPUS.items() if isinstance(items, list) and it in items)

NUMBER_WORDS = {"zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8",
                "nine": "9", "ten": "10", "fifty": "50", "fourteen": "14", "thirty": "30", "twenty": "20"}


def words(text: str) -> list[str]:
    t = text.lower().replace("-", " ").replace("’", "'")
    t = re.sub(r"(?<=\d),(?=\d{3})", "", t)
    t = re.sub(r"[^a-z0-9.' %]", " ", t)
    t = re.sub(r"\.(?!\d)", " ", t)
    return [NUMBER_WORDS.get(w, w) for w in t.split()]


def wer(ref: str, hyp: str) -> float:
    r, h = words(ref), words(hyp)
    d = list(range(len(h) + 1))
    for i in range(1, len(r) + 1):
        prev, d[0] = d[0], i
        for j in range(1, len(h) + 1):
            prev, d[j] = d[j], min(d[j] + 1, d[j - 1] + 1, prev + (r[i - 1] != h[j - 1]))
    return d[len(h)] / max(1, len(r))


def term_found(term: str, hyp: str) -> bool:
    t, h = " ".join(words(term)), " ".join(words(hyp))
    if t in h or t.replace(" ", "") in h.replace(" ", ""):
        return True
    n = len(t)
    return any(SequenceMatcher(None, t, h[i:i + n]).ratio() >= 0.85 for i in range(0, max(1, len(h) - n + 1)))


def load_audio(path: Path, sr: int) -> np.ndarray:
    from mlx_audio.audio_io import read
    from mlx_audio.resample import resample_audio_array

    audio, rate = read(str(path))
    audio = np.asarray(audio, dtype=np.float32)
    if audio.ndim > 1:
        audio = audio.mean(axis=1)
    if rate != sr:
        audio = resample_audio_array(audio, rate, sr)
    return audio


def main(out: Path) -> None:
    import mlx.core as mx
    from mlx_audio.stt.utils import load_model as load_stt
    from mlx_audio.tts.utils import load_model as load_tts

    from academic_tts.config import load_settings

    settings = load_settings()
    raw = json.loads((out / "raw.json").read_text())
    clips = sorted((out / "audio").glob("*/*.mp3"))
    print(f"{len(clips)} clips")

    asr = load_stt("mlx-community/whisper-large-v3-turbo-asr-fp16")
    rows = []
    for i, clip in enumerate(clips):
        voice, item_id = clip.parent.name, clip.stem.rsplit("_r", 1)[0]
        item = ITEMS[item_id]
        hyp = asr.generate(str(clip), language="en").text.strip()
        rows.append({"voice": voice, "id": item_id, "clip": str(clip.relative_to(out)), "category": item["category"],
                     "wer": wer(item["text"], hyp), "terms": len(item.get("terms", [])),
                     "terms_found": sum(term_found(t, hyp) for t in item.get("terms", [])),
                     "missing_terms": [t for t in item.get("terms", []) if not term_found(t, hyp)], "asr": hyp})
        if i % 25 == 0:
            print(f"  asr {i}/{len(clips)}", flush=True)
    del asr
    mx.clear_cache()

    # Speaker embeddings with Qwen3-TTS Base's speaker encoder (24 kHz input)
    base_path = settings.models["qwen-base"].local_path() if "qwen-base" in settings.models else None
    if base_path is None:  # Qwen3-TTS Base (its speaker encoder) is not installed: skip speaker metrics
        spk = None
    else:
        spk = load_tts(str(base_path))
    def embed(audio: np.ndarray) -> np.ndarray:
        if spk is None:
            return np.ones(1)
        e = np.asarray(spk.extract_speaker_embedding(mx.array(audio), sr=24000)).reshape(-1)
        return e / (np.linalg.norm(e) + 1e-9)
    ref_emb = embed(load_audio(ROOT / "voices/narrator.wav", 24000))
    for r in rows:
        audio = load_audio(out / r["clip"], 24000)
        r["emb"] = embed(audio)
        r["rms_dbfs"] = float(20 * np.log10(np.sqrt(np.mean(audio**2)) + 1e-10))
        r["sim_reference"] = float(r["emb"] @ ref_emb)

    durations = {(row["voice"], row["id"], row["rep"]): row for v in raw["voices"].values() for row in v.get("warm_rows", []) if row.get("ok")}
    summary = {}
    for voice in sorted({r["voice"] for r in rows}):
        vr = [r for r in rows if r["voice"] == voice]
        centroid = np.mean([r["emb"] for r in vr], axis=0)
        centroid /= np.linalg.norm(centroid)
        sims = [float(r["emb"] @ centroid) for r in vr]
        prose = [r for r in vr if r["category"] not in ("math", "numbers")]
        rates = []
        for r in vr:
            rep = int(r["clip"].rsplit("_r", 1)[1].split(".")[0])
            d = durations.get((voice, r["id"], rep))
            if d and d["audio_s"]:
                rates.append(len(ITEMS[r["id"]]["text"].split()) / d["audio_s"] * 60)
        summary[voice] = {
            "clips": len(vr),
            "wer_prose_mean": statistics.mean(r["wer"] for r in prose),
            "wer_prose_median": statistics.median(r["wer"] for r in prose),
            "wer_all_mean": statistics.mean(r["wer"] for r in vr),
            "term_recall": sum(r["terms_found"] for r in vr) / max(1, sum(r["terms"] for r in vr)),
            "clips_wer_over_20pct": sum(r["wer"] > 0.2 for r in vr),
            "speaker_sim_to_centroid_mean": statistics.mean(sims),
            "speaker_sim_to_centroid_min": min(sims),
            "speaker_sim_to_reference_mean": statistics.mean(r["sim_reference"] for r in vr),
            "rms_dbfs_mean": statistics.mean(r["rms_dbfs"] for r in vr),
            "rms_dbfs_sd": statistics.pstdev(r["rms_dbfs"] for r in vr),
            "words_per_minute_mean": statistics.mean(rates) if rates else None,
            "words_per_minute_sd": statistics.pstdev(rates) if rates else None,
            "frequently_missed_terms": sorted({t for r in vr for t in r["missing_terms"]}),
        }
        print(voice, json.dumps({k: round(v, 3) if isinstance(v, float) else v for k, v in summary[voice].items()}))

    for r in rows:
        r.pop("emb")
    (out / "analysis.json").write_text(json.dumps({"summary": summary, "clips": rows}, indent=1))

    # Blinded A/B set: same passages, every voice, anonymous letters
    ab = ROOT / "results/samples/ab"
    if ab.exists():
        shutil.rmtree(ab)
    ab.mkdir(parents=True)
    voices = sorted({r["voice"] for r in rows})
    letters = dict(zip(random.Random(20261130).sample(voices, len(voices)), "ABCDEFGH"))
    for item_id in ("p1", "p2", "l1", "x2", "n1", "a1"):
        for voice in voices:
            src = out / "audio" / voice / f"{item_id}_r0.mp3"
            if src.exists():
                shutil.copy(src, ab / f"{item_id}-{letters[voice]}.mp3")
    (ab.parent / "AB-KEY.json").write_text(json.dumps({v: k for k, v in letters.items()}, indent=1))
    (ab / "README.txt").write_text(
        "Blind listening test: each passage id (p1, p2, l1, x2, n1, a1) is read by every voice under an anonymous letter.\n"
        "Rate each letter for term accuracy (35%), naturalness (25%), long-listening comfort (20%), then open ../AB-KEY.json.\n"
        "Passage texts: bench/passages/academic.json\n")
    print("A/B samples in", ab)


if __name__ == "__main__":
    main(Path(sys.argv[1]))
