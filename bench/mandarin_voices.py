"""Do Mandarin reference voices read Chinese better than English ones? (docs/superpowers/plans/2026-12-27-voices-page.md,
Task 6)

The same 3 Chinese texts (written for this, from no book) are read by Drama 3 at 2 fixed seeds with three kinds of
reference voice: English takes, Mandarin takes Drama 3 made up, and Mandarin takes made from a description (Qwen
VoiceDesign, read again by Drama 3). Measured per take: Whisper's character errors, its syllable errors (pinyin with
tones, so that a homophone is no error), the pace, and how far the median pitch is from the reference's. An accent is
none of these: that is for the owner's ear, on the listening page this writes.

The voices of the kinds are different speakers, so a difference between kinds is not proof that the language of the
reference caused it.

  .venv/bin/python bench/mandarin_voices.py [--per-kind 4] [--english d2000 d2001 …] [--folder DIR]

Takes go to voices/candidates/mandarin-check/ (git-ignored) with an index.html to rate them on without knowing which is
which. Needs the running service (batch work: OpenReader goes first) and `swift` for the pinyin.
"""

from __future__ import annotations

import argparse
import html
import json
import random
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
from lectern import voicemaking as vm  # noqa: E402
from lectern.config import expand_path, load_settings  # noqa: E402
from lectern.voicelab import median_f0  # noqa: E402
from lectern.voices_cli import HttpService, make_transcriber  # noqa: E402

TEXTS = (
    "傍晚的时候，院子里的桂花开了。母亲把竹椅搬到树下，泡了一壶茶，慢慢地讲起她小时候在江边的故事。",
    "他站在车站门口，等了很久，也没有等到那封信。雪越下越大，街上的灯一盏一盏亮了起来。",
    "你知道吗？这座桥已经有三百多年了。每年春天，附近的孩子都会来这里放风筝，笑声能传到河的对岸。",
)
SEEDS = (11, 12)
KINDS = {"english": "English reference", "drama": "Mandarin, Drama 3's own", "qwen": "Mandarin, described"}

SWIFT = r"""
import Foundation
while let line = readLine() {
    let hans = line.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? line
    let han = String(String.UnicodeScalarView(hans.unicodeScalars.filter { $0.properties.isIdeographic }))
    print(han + "\t" + (han.applyingTransform(StringTransform("Han-Latin"), reverse: false) ?? ""))
}
"""


def spoken(lines: list[str]) -> list[tuple[str, list[str]]]:
    """Each line's characters in simplified form, and its syllables with tones. Whisper writes the 三百 of the third text
    as 300."""
    lines = [x.replace("300", "三百") for x in lines]
    with tempfile.TemporaryDirectory() as folder:
        script = Path(folder) / "pinyin.swift"
        script.write_text(SWIFT)
        out = subprocess.run(["swift", str(script)], input="\n".join(x.replace("\n", " ") for x in lines) + "\n",
                             capture_output=True, text=True, check=True).stdout
    rows = [x.split("\t") for x in out.splitlines()]
    return [(han, pinyin.split()) for han, pinyin in rows]


def error_rate(ref, hyp) -> float:
    d = list(range(len(hyp) + 1))
    for i, r in enumerate(ref, 1):
        prev, d[0] = d[0], i
        for j, h in enumerate(hyp, 1):
            prev, d[j] = d[j], min(d[j] + 1, d[j - 1] + 1, prev + (r != h))
    return d[-1] / max(1, len(ref))


def read_aloud(settings, voices: dict[str, list[dict]], out: Path) -> list[dict]:
    """Every voice reads every text at every seed: a row for each take, with what Whisper heard."""
    service, transcribe = HttpService(settings), make_transcriber(settings)
    out.mkdir(mode=0o700, exist_ok=True)
    rows = []
    for kind, recs in voices.items():
        for rec in recs:
            for ti, text in enumerate(TEXTS, 1):
                for seed in SEEDS:
                    data = vm.post_wav(service, "/admin/revoice", {
                        "model": vm.DRAMA, "candidate": rec["file"], "text": text, "seed": seed,
                        "ref_text": vm.passage(rec.get("language", "english"))})
                    name = f"{rec['id']}-t{ti}-s{seed}.wav"
                    vm.write_private(out / name, data)
                    audio, sr = vm.decode_wav(data)
                    f0 = median_f0(audio, sr)
                    rows.append({"kind": kind, "id": rec["id"], "text": ti, "seed": seed, "file": name,
                                 "seconds": round(len(audio) / sr, 2), "f0_hz": round(f0, 1) if f0 else None,
                                 "ref_f0_hz": rec.get("f0_hz"), "transcript": transcribe(audio, sr, language="zh")})
                    print(rows[-1]["file"], rows[-1]["seconds"], flush=True)
    return rows


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--per-kind", type=int, default=4)
    ap.add_argument("--english", nargs="*", help="English candidates (default: the first usable ones)")
    ap.add_argument("--folder", type=Path, help="the candidates folder the service uses (default: this tree's)")
    ap.add_argument("--out", type=Path, default=ROOT / "results" / "MANDARIN_VOICES.md")
    ap.add_argument("--again", action="store_true", help="count again from the last run's transcripts, reading nothing")
    a = ap.parse_args()
    settings = load_settings()
    store = vm.CandidateStore(a.folder or expand_path(str(settings.studio.get("voice_candidates_dir")
                                                         or "voices/candidates")))
    records = sorted(store.records.values(), key=lambda r: r["id"])

    def pick(language: str, method: str) -> list[dict]:
        return [r for r in records if r["status"] == "candidate" and r["method"] == method
                and r.get("language", "english") == language][: a.per_kind]
    voices = {"english": [store.records[i] for i in a.english] if a.english else pick("english", "drama"),
              "drama": pick("chinese", "drama"), "qwen": pick("chinese", "qwen")}
    if short := [KINDS[k] for k, v in voices.items() if len(v) < a.per_kind]:
        raise SystemExit(f"not enough usable candidates: {', '.join(short)}")

    out = store.folder / "mandarin-check"
    data_file = a.out.with_name("mandarin-voices.json")
    rows = json.loads(data_file.read_text()) if a.again else read_aloud(settings, voices, out)
    refs, hyps = spoken(list(TEXTS)), spoken([r["transcript"] for r in rows])
    for r, (han, pinyin) in zip(rows, hyps, strict=True):
        ref_han, ref_pinyin = refs[r["text"] - 1]
        r["cer"] = round(error_rate(ref_han, han), 4)
        r["ser"] = round(error_rate(ref_pinyin, pinyin), 4)
        r["cpm"] = round(len(ref_han) / r["seconds"] * 60)
        r["drift_pct"] = round(abs(r["f0_hz"] - r["ref_f0_hz"]) / r["ref_f0_hz"] * 100, 1) if r["f0_hz"] and r["ref_f0_hz"] else None

    def mean(rs, key):
        values = [r[key] for r in rs if r[key] is not None]
        return statistics.mean(values) if values else float("nan")

    def line(label, rs):
        return (f"| {label} | {len(rs)} | {mean(rs, 'cer') * 100:.1f} % | {mean(rs, 'ser') * 100:.1f} % | "
                f"{sum(r['ser'] > 0 for r in rs)} | {mean(rs, 'cpm'):.0f} | {mean(rs, 'drift_pct'):.1f} % |")
    head = "| takes | character errors | syllable errors | takes with a wrong syllable | characters a minute | pitch off the reference |"
    md = [f"# Chinese read by English and by Mandarin voices — {time.strftime('%Y-%m-%d %H:%M')}", "",
          f"{len(TEXTS)} Chinese texts × seeds {list(SEEDS)}, read by Drama 3 with {a.per_kind} reference voices of each kind "
          "(`bench/mandarin_voices.py`).", "",
          "| Reference " + head, "|---|---|---|---|---|---|---|"]
    md += [line(KINDS[k], [r for r in rows if r["kind"] == k]) for k in KINDS]
    md += ["", "| Voice " + head, "|---|---|---|---|---|---|---|"]
    md += [line(f"{rec['id']} ({KINDS[k]})", [r for r in rows if r["id"] == rec["id"]]) for k, v in voices.items() for rec in v]
    a.out.write_text("\n".join(md) + "\n")
    data_file.write_text(json.dumps(rows, ensure_ascii=False, indent=1) + "\n")
    # Blind: the voices stand in another order under every text, and which is which is behind a click.
    page = ["<!doctype html><meta charset=utf-8><meta name=viewport content='width=device-width'><title>Which Chinese sounds best?</title>",
            "<style>:root{color-scheme:light dark}body{font:17px/1.5 system-ui;max-width:44rem;margin:2rem auto;padding:0 1rem}"
            "td{padding:.3rem 1rem .3rem 0}summary{cursor:pointer;margin:1rem 0}</style>",
            "<h1>Which Chinese sounds best?</h1>",
            f"<p>The same three texts, each read by {sum(map(len, voices.values()))} voices: some made from English speech, "
            "some from Mandarin. Note the letters that sound natural to you, and the ones with an accent, before you open the "
            "answers. The letters stand for other voices under every text."]
    for ti, text in enumerate(TEXTS, 1):
        order = [(KINDS[k], rec["id"]) for k, recs in voices.items() for rec in recs]
        random.Random(ti).shuffle(order)
        page.append(f"<h2>Text {ti}</h2><p lang=zh>{html.escape(text)}</p><table>")
        page += [f"<tr><td>{chr(65 + i)}<td><audio controls preload=none src='{cid}-t{ti}-s{SEEDS[0]}.wav'></audio>"
                 for i, (_, cid) in enumerate(order)]
        page.append("</table><details><summary>Show which voices these are</summary><table>")
        page += [f"<tr><td>{chr(65 + i)}<td>{html.escape(kind)}<td>{cid}" for i, (kind, cid) in enumerate(order)]
        page.append("</table></details>")
    (out / "index.html").write_text("\n".join(page))
    print("\n".join(md))


if __name__ == "__main__":
    main()
