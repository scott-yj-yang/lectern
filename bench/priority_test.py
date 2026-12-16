"""Zotero-first check: does OpenReader reading stay live while the Audiobook Studio works?

Three measurements against the running service (OpenReader's real request pattern:
25 sentences, 5 ahead, 2 requests at once, real-time playback, cache bypassed):

  A. baseline     Drama 3 warm, no Studio job
  B. render       the same reading while a render job is narrating (it must pause and resume)
  C. llm          one sentence while the Studio's LLM is loaded for enrichment
                  (the runtime must evict the LLM and load Drama 3)

  .venv/bin/python bench/priority_test.py --book b_xxxx --section s07 --out results/priority-YYYYMMDD
B is the render that also produces the section's audiobook chapter.

`--design` measures instead A and

  D. design       the same reading started while a voice-design take runs on the batch lane (`lectern voices`):
                  the take in progress finishes first, then the hold-off keeps the next one back

  .venv/bin/python bench/priority_test.py --design --out results/priority-voices-YYYYMMDD
written to results/PRIORITY-VOICES.md (a full run rewrites PRIORITY.md).
"""

from __future__ import annotations

import argparse
import asyncio
import json
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "bench"))
sys.path.insert(0, str(ROOT / "src"))
from run_benchmark import CORPUS, Bench, pct  # noqa: E402

from lectern.config import load_settings  # noqa: E402

VOICE = "drama3-narrator"


class Recorder(Bench):
    """Bench that remembers every speech latency."""

    def __init__(self, *a, **kw):
        super().__init__(*a, **kw)
        self.latencies: list[float] = []
        self.errors: list[str] = []

    async def speak(self, voice, text, *, bypass=True, save=None):
        res = await super().speak(voice, text, bypass=bypass, save=save)
        if res["ok"]:
            self.latencies.append(res["latency_s"])
        else:
            self.errors.append(str(res.get("status")) + " " + str(res.get("error"))[:120])
        return res


async def job(b: Bench, job_id: str) -> dict:
    return (await b.client.get(f"/studio/jobs/{job_id}")).json()


async def watch(b: Bench, job_id: str, log: list, stop: asyncio.Event):
    while not stop.is_set():
        j = await job(b, job_id)
        log.append({"t": time.time(), "status": j["status"], "reason": j.get("pause_reason"), "phase": j["phase"],
                    "progress": j["progress"]})
        await asyncio.sleep(1)


async def reading(b: Recorder, label: str) -> dict:
    b.latencies, b.errors = [], []
    seq = await b.sequence(VOICE, speed=1.0)
    lat = list(b.latencies)
    out = {**seq, "label": label, "requests": len(lat) + len(b.errors), "errors": list(b.errors),
           "latency_p50_s": pct(lat, 50), "latency_p95_s": pct(lat, 95), "latency_max_s": max(lat) if lat else None}
    print(f"{label}: p50 {out['latency_p50_s']:.2f}s p95 {out['latency_p95_s']:.2f}s max {out['latency_max_s']:.2f}s "
          f"stalls {seq['stalls']} ({seq['stall_total_s']}s) errors {len(b.errors)}", flush=True)
    return out


async def design_main(a, b: Recorder, s) -> None:
    """A, then D: three voice-design takes queued on the batch lane, the reading started once one is running."""
    holdoff = float(s.studio.get("batch_holdoff_s", 60))
    report: dict = {"started": time.strftime("%Y-%m-%d %H:%M"), "voice": VOICE,
                    "sentences": len(CORPUS["reading_sequence"]), "batch_holdoff_s": holdoff}
    print("warming Drama 3…", flush=True)
    await b.client.post("/admin/warmup", json={"voice": VOICE})
    report["A"] = await reading(b, "A baseline")
    text = (ROOT / "voices" / "narrator.txt").read_text().strip()
    takes = [asyncio.create_task(b.client.post("/admin/design-voice", json={"text": text, "seed": 990_000 + i},
                                               timeout=None)) for i in range(3)]
    t0 = time.time()
    while (await b.client.get("/admin/status")).json().get("busy_lane") != "batch":
        if time.time() - t0 > holdoff + 300:
            raise SystemExit("no design take started")
        await asyncio.sleep(0.25)
    take_started = time.time()
    await asyncio.sleep(2)   # well inside the take: a Drama 3 take of the passage runs for several seconds
    read_start = time.time()
    report["D"] = await reading(b, "D during design")
    read_end = time.time()
    report["D"]["reading_started_s_into_take"] = round(read_start - take_started, 1)
    statuses = [r.status_code for r in await asyncio.gather(*takes)]
    report["D"]["design_takes"] = statuses
    report["D"]["design_takes_done_s_after_reading"] = round(time.time() - read_end, 1)
    (a.out / "priority.json").write_text(json.dumps(report, indent=2))
    A, D = report["A"], report["D"]
    verdict = (not A["errors"] and not D["errors"] and D["latency_p95_s"] <= A["latency_p95_s"] + 1.5
               and D["latency_max_s"] < 55 and statuses == [200, 200, 200])
    md = [f"# Zotero priority while making voices — {report['started']}", "",
          "OpenReader's request pattern (25 sentences, 5 ahead, 2 at once, real-time playback, cache bypassed), the "
          "second time started while a voice-design take (`/admin/design-voice`, Drama 3, the narrator passage) ran on "
          "the batch lane, with two more queued behind it.", "",
          "| Condition | p50 | p95 | max | stalls | errors |", "|---|---|---|---|---|---|"]
    for key in ("A", "D"):
        x = report[key]
        md.append(f"| {x['label']} | {x['latency_p50_s']:.2f} s | {x['latency_p95_s']:.2f} s | {x['latency_max_s']:.2f} s | "
                  f"{x['stalls']} ({x['stall_total_s']} s) | {len(x['errors'])} |")
    md += ["", f"D started {D['reading_started_s_into_take']} s into a running take. Design takes: HTTP {statuses}; the "
           f"last finished {D['design_takes_done_s_after_reading']} s after the reading (hold-off {holdoff:.0f} s).", "",
           "A take already running is not interrupted: D's slowest request includes the rest of that take.", "",
           f"Pass criteria (0 errors, p95 within 1.5 s of baseline, max < 55 s, the takes complete): "
           f"**{'PASS' if verdict else 'FAIL'}**", "", f"Raw: `{a.out.relative_to(ROOT) / 'priority.json'}`"]
    (ROOT / "results" / "PRIORITY-VOICES.md").write_text("\n".join(md) + "\n")
    print("\n".join(md))


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--book")
    ap.add_argument("--section")
    ap.add_argument("--design", action="store_true", help="A and D (a voice-design take running) only")
    ap.add_argument("--expr", type=int, default=35)
    ap.add_argument("--take-section", default=None, help="section for the LLM test take (default: --section)")
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--only-c", action="store_true", help="rerun only C, keeping A/B from <out>/priority.json")
    a = ap.parse_args()
    if not a.design and not (a.book and a.section):
        ap.error("--book and --section are required (or --design)")
    a.out = a.out.resolve()
    s = load_settings()
    b = Recorder(f"http://{s.server['host']}:{s.server['port']}", s.token_file.read_text().strip(), a.out)
    a.out.mkdir(parents=True, exist_ok=True)
    if a.design:
        return await design_main(a, b, s)
    report: dict = {"started": time.strftime("%Y-%m-%d %H:%M"), "voice": VOICE, "sentences": len(CORPUS["reading_sequence"])}
    if a.only_c:
        report.update({k: v for k, v in json.loads((a.out / "priority.json").read_text()).items() if k in ("A", "B", "render")})
    old = (await b.client.get("/studio/settings")).json()
    await b.client.patch("/studio/settings", json={"enrich_holdoff_s": 20})   # test only: restored at the end
    try:
        print("warming Drama 3…", flush=True)
        await b.client.post("/admin/warmup", json={"voice": VOICE})
        if not a.only_c:
            report["A"] = await reading(b, "A baseline")

            # B: start the render, wait for its narration phase, then read in Zotero again.
            r = (await b.client.post(f"/studio/books/{a.book}/renders", json={
                "settings": {"voice": VOICE, "expressiveness": a.expr, "direction": ""}, "sections": [a.section]})).json()
            render_id = r["id"]
            print(f"render {render_id} started; waiting for narration…", flush=True)
            while True:
                j = await job(b, render_id)
                if j["phase"] == "narrate" and j["status"] == "running":
                    break
                if j["status"] in ("failed", "paused", "cancelled"):
                    raise SystemExit(f"render stopped: {j['status']} {j.get('message')}")
                await asyncio.sleep(2)
            log: list = []
            stop = asyncio.Event()
            watcher = asyncio.create_task(watch(b, render_id, log, stop))
            report["B"] = await reading(b, "B during render")
            read_end = time.time()
            while True:  # the render must resume by itself after the hold-off
                j = await job(b, render_id)
                if j["status"] == "running" or j["status"] == "done":
                    break
                await asyncio.sleep(1)
            resumed_after = time.time() - read_end
            stop.set()
            await watcher
            report["B"]["render_states"] = sorted({(x["status"], x["reason"]) for x in log}, key=str)
            report["B"]["render_resumed_after_s"] = round(resumed_after, 1)
            print(f"render states while reading: {report['B']['render_states']}; resumed {resumed_after:.0f}s after reading",
                  flush=True)
            while (await job(b, render_id))["status"] not in ("done", "failed", "paused", "cancelled"):
                await asyncio.sleep(5)
            final = await job(b, render_id)
            report["render"] = {"status": final["status"], "output": final["output"], "chapters": final["chapters"],
                                "events": final["events"]}
            print(f"render {final['status']}: {final['output']}", flush=True)

        # C: a take whose enrichment loads the LLM; then one Zotero sentence.
        sec = a.take_section or a.section
        t = (await b.client.post(f"/studio/books/{a.book}/takes", json={
            "passage": {"section_id": sec, "start": 0, "end": 3},
            "settings": {"voice": VOICE, "expressiveness": 60,
                         "direction": f"Priority test {time.time():.0f}: read with quiet care."}})).json()  # never cached
        print("waiting for the take to load the LLM…", flush=True)
        t0 = time.time()
        while time.time() - t0 < 600:
            st = (await b.client.get("/studio/status")).json()
            if st["llm"]["loaded"]:
                break
            await asyncio.sleep(1)
        st = (await b.client.get("/studio/status")).json()
        report["C"] = {"llm_loaded_before": st["llm"]["loaded"],
                       "drama3_loaded_before": [m["key"] for m in st["models"]["loaded"]]}
        b.latencies, b.errors = [], []
        res = await b.speak(VOICE, CORPUS["reading_sequence"][0])
        st2 = (await b.client.get("/studio/status")).json()
        report["C"].update({"first_audio_s": round(res["latency_s"], 1), "ok": res["ok"],
                            "llm_loaded_after": st2["llm"]["loaded"],
                            "drama3_loaded_after": [m["key"] for m in st2["models"]["loaded"]],
                            "memory_pressure": st2["memory"]["pressure"]})
        print(f"C: first audio {res['latency_s']:.1f}s ok={res['ok']} LLM before/after "
              f"{report['C']['llm_loaded_before']}/{st2['llm']['loaded']}", flush=True)
        while (await job(b, t["id"]))["status"] not in ("done", "failed", "paused", "cancelled"):
            await asyncio.sleep(5)
        report["C"]["take_status"] = (await job(b, t["id"]))["status"]
    finally:
        await b.client.patch("/studio/settings", json={"enrich_holdoff_s": old.get("enrich_holdoff_s", 300)})
    (a.out / "priority.json").write_text(json.dumps(report, indent=2))
    A, B, C = report["A"], report["B"], report["C"]
    verdict = (not A["errors"] and not B["errors"] and B["latency_max_s"] < 55
               and B["latency_p95_s"] <= A["latency_p95_s"] + 1.5 and C["ok"] and C["first_audio_s"] < 45
               and C["llm_loaded_before"] and not C["llm_loaded_after"])   # C only counts if the LLM was resident
    md = [f"# Zotero priority test — {report['started']}", "",
          "OpenReader's request pattern (25 sentences, 5 ahead, 2 at once, real-time playback, cache bypassed).", "",
          "| Condition | p50 | p95 | max | stalls | errors |", "|---|---|---|---|---|---|"]
    for key in ("A", "B"):
        x = report[key]
        md.append(f"| {x['label']} | {x['latency_p50_s']:.2f} s | {x['latency_p95_s']:.2f} s | {x['latency_max_s']:.2f} s | "
                  f"{x['stalls']} ({x['stall_total_s']} s) | {len(x['errors'])} |")
    md += ["", f"Render while reading: states {B['render_states']}; resumed {B['render_resumed_after_s']} s after reading "
           "stopped (hold-off 60 s).", "",
           f"LLM resident → one Zotero sentence: first audio after **{C['first_audio_s']} s** (LLM loaded before: "
           f"{C['llm_loaded_before']}, after: {C['llm_loaded_after']}; Drama 3 after: {C['drama3_loaded_after']}; "
           f"memory pressure {C['memory_pressure']}).", "",
           f"Pass criteria (0 errors, p95 within 1.5 s of baseline, max < 55 s, LLM cold start < 45 s, LLM evicted): "
           f"**{'PASS' if verdict else 'FAIL'}**", "", f"Raw: `{a.out.relative_to(ROOT) / 'priority.json'}`"]
    (ROOT / "results" / "PRIORITY.md").write_text("\n".join(md) + "\n")
    print("\n".join(md))


if __name__ == "__main__":
    asyncio.run(main())
