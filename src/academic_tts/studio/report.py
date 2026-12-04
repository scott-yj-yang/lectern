"""Self-contained HTML/Markdown reports: sample takes (enriched text with the same cue
colors as the app, an audio player and the checks) and cue calibration results."""

from __future__ import annotations

import html
from pathlib import Path

from .cues import Cue

CSS = """
body{font:15px -apple-system,BlinkMacSystemFont,sans-serif;margin:0;background:#1e1e20;color:#f2f2f5}
main{max-width:980px;margin:0 auto;padding:28px}
h1{font-size:22px;margin:0 0 4px}.sub{color:#9c9ca2;margin:0 0 22px}
.take{background:#262629;border-radius:12px;padding:16px 18px;margin:0 0 18px}
.take h2{font-size:16px;margin:0 0 6px}.meta{color:#9c9ca2;font-size:13px;margin-bottom:10px}
.text{font:16px/1.75 "New York",Georgia,serif;color:#e8e6e1;margin:12px 0}
.cue{font:600 11px -apple-system,sans-serif;padding:1px 6px;border-radius:5px;margin:0 2px;white-space:nowrap}
.line{background:rgba(191,90,242,.22);color:#d49bff}.point{background:rgba(255,255,255,.1);color:#b8b8be}
.event{background:rgba(255,159,10,.2);color:#ffb340}
.span{background:rgba(10,132,255,.16);border-bottom:2px solid rgba(10,132,255,.7)}
.span sup{font:600 9px -apple-system,sans-serif;color:#5eb1ff;margin-left:2px}
.checks span{display:inline-block;font-size:12px;padding:2px 9px;border-radius:999px;margin:0 6px 6px 0;background:rgba(255,255,255,.07);color:#c8c8cc}
.checks .ok{background:rgba(48,209,88,.15);color:#4cd964}.checks .bad{background:rgba(255,69,58,.18);color:#ff6961}
audio{width:100%}table{border-collapse:collapse;width:100%;font-size:13px}
td,th{padding:5px 8px;border-bottom:1px solid rgba(255,255,255,.08);text-align:left;vertical-align:top}
.pass{color:#4cd964}.fail{color:#ff6961}
"""
EVENTS = {"sighs", "laughs softly", "gasps", "clears throat", "laughs"}


def cue_html(text: str, cues: list[Cue]) -> str:
    """The paragraph with cue pills (same colors as the Studio window)."""
    events = []
    for c in cues:
        if c.kind == "span":
            events.append((c.start, 2, "<span class='span'>"))
            events.append((c.end, 0, f"<sup>{html.escape(c.name)}</sup></span>"))
        else:
            klass = "line" if c.kind == "line" else ("event" if c.name in EVENTS else "point")
            events.append((c.start, 1, f"<span class='cue {klass}'>{html.escape(c.name)}</span> "))
    events.sort(key=lambda e: (e[0], e[1]))
    out, pos = [], 0
    for at, _o, marker in events:
        out.append(html.escape(text[pos:at]))
        out.append(marker)
        pos = at
    out.append(html.escape(text[pos:]))
    return "".join(out)


def _checks_html(checks: dict) -> str:
    parts = []
    if checks.get("fidelity_ok") is not None:
        parts.append(f"<span class='{'ok' if checks['fidelity_ok'] else 'bad'}'>"
                     f"{'✓ Words identical to the book' if checks['fidelity_ok'] else '✗ Text changed'}</span>")
    parts.append(f"<span>{checks.get('cues', 0)} cues · {checks.get('cues_per_1000', 0)} per 1,000 words</span>")
    if checks.get("wer") is not None:
        parts.append(f"<span class='{'ok' if checks['wer'] <= 0.12 else 'bad'}'>Whisper WER {checks['wer']:.1%}</span>")
    if checks.get("dropped_edits"):
        parts.append(f"<span>{checks['dropped_edits']} LLM edits dropped by the checker</span>")
    if checks.get("failed_units"):
        parts.append(f"<span class='bad'>{checks['failed_units']} paragraph(s) failed checks</span>")
    return "<div class='checks'>" + "".join(parts) + "</div>"


def write_sample_report(out_dir: Path, takes: list[dict], audio: dict[str, str], title: str, subtitle: str) -> Path:
    out_dir.mkdir(parents=True, exist_ok=True)
    blocks = []
    for t in takes:
        s = t["settings"]
        segs = "".join(f"<p>{cue_html(seg['text'], [Cue.from_json(c) for c in seg['cues']])}</p>"
                       for seg in t["segments"] if seg.get("kind", "text") == "text")
        blocks.append(
            f"<section class='take'><h2>Take {t['number']} · Expressiveness {s.get('expressiveness')}</h2>"
            f"<div class='meta'>{html.escape(t['passage']['title'])} · voice {html.escape(s.get('voice') or 'default narrator')} · "
            f"{t['duration_s']:.0f} s · direction: {html.escape(s.get('direction') or '(none)')}</div>"
            f"<audio controls preload='none' src='{html.escape(audio[t['id']])}'></audio>"
            f"{_checks_html(t.get('checks') or {})}<div class='text'>{segs}</div></section>")
    page = (f"<!DOCTYPE html><html><head><meta charset='utf-8'><title>{html.escape(title)}</title>"
            f"<style>{CSS}</style></head><body><main><h1>{html.escape(title)}</h1><p class='sub'>{html.escape(subtitle)}</p>"
            + "".join(blocks) + "</main></body></html>")
    path = out_dir / "index.html"
    path.write_text(page)
    return path


def write_calibration_report(run_dir: Path, rows: list[dict], verdicts: dict[str, dict]) -> Path:
    base = [r for r in rows if r["cue"] is None]
    md = ["# Drama 3 cue calibration", "",
          f"{len(rows)} clips: {len(base)} without cues (baseline) and the rest with one cue each; Whisper large-v3-turbo "
          "transcripts; signal metrics on the trimmed clip (max silence gap, duration, RMS in the cued region).", "",
          "| Cue | Verdict | Effect | Why |", "|---|---|---|---|"]
    for cue, v in sorted(verdicts.items()):
        md.append(f"| `{cue}` | {'pass' if v['pass'] else 'fail'} | {v['effect']} | {v['reason']} |")
    md += ["", "Line styles and vocal events cannot be measured from the signal alone: they pass when they are "
           "never read aloud and cause no errors; their effect is for you to judge by ear (clips below).",
           "", "Clips and transcripts: `report.html`."]
    (run_dir / "report.md").write_text("\n".join(md) + "\n")
    trs = []
    for r in sorted(rows, key=lambda r: (r["cue"] or "", r["probe"], r["take"])):
        v = verdicts.get(r["cue"]) if r["cue"] else None
        verdict = "baseline" if v is None else ("<span class='pass'>pass</span>" if v["pass"] else "<span class='fail'>fail</span>")
        trs.append(f"<tr><td>{html.escape(r['cue'] or '— none —')}</td><td>{verdict}</td>"
                   f"<td><audio controls preload='none' src='{html.escape(r['clip'])}'></audio></td>"
                   f"<td>{html.escape(r['text'])}<br><small>heard: {html.escape(r['transcript'])}</small></td>"
                   f"<td>WER {r['wer']:.2f}<br>gap {r['max_gap_s']:.2f}s<br>{r['duration_s']:.1f}s · {r['rms_db']:.0f} dB</td></tr>")
    page = (f"<!DOCTYPE html><html><head><meta charset='utf-8'><title>Cue calibration</title><style>{CSS}</style></head>"
            "<body><main><h1>Drama 3 cue calibration</h1><p class='sub'>Each cue on two probe sentences, two takes each; "
            "baseline = the same sentences without cues.</p><table><tr><th>Cue</th><th>Verdict</th><th>Clip</th>"
            "<th>Text sent / heard</th><th>Metrics</th></tr>" + "".join(trs) + "</table></main></body></html>")
    path = run_dir / "report.html"
    path.write_text(page)
    return path
