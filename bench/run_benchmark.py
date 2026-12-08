"""Reproducible TTS benchmark on academic passages against the running service.

Phases (all over HTTP, as OpenReader sees the server):
  cold        unload the voice's model, then time load + first synthesis
  warm        every passage x repeats, sequential, cache bypassed
  cache       the same request twice: cache-hit latency
  burst       3 simultaneous requests (prefetch burst), 5 rounds
  sequence    real-time playback simulation with OpenReader's prefetch policy
              (window 5 sentences, 2 requests at once, 200 ms pauses / speed) at 1x/1.5x/2x
A background monitor samples memory, swap and pressure every 2 s.
Clips are saved for bench/analyze.py (ASR fidelity, speaker consistency).

  .venv/bin/python bench/run_benchmark.py --voices qwen-ryan drama3-narrator --out results/bench-...
"""

from __future__ import annotations

import argparse
import asyncio
import json
import statistics
import sys
import time
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
from lectern.config import load_settings  # noqa: E402

CORPUS = json.loads((ROOT / "bench/passages/academic.json").read_text())
WARM_CATEGORIES = ["short", "long_complex", "neuro_terms", "ml_terms", "math", "numbers", "abbreviations", "paragraphs"]


def pct(values, q):
    if not values:
        return None
    values = sorted(values)
    k = (len(values) - 1) * q / 100
    lo, hi = int(k), min(int(k) + 1, len(values) - 1)
    return values[lo] + (values[hi] - values[lo]) * (k - lo)


class Bench:
    def __init__(self, base: str, token: str, out: Path):
        self.base, self.out = base, out
        self.client = httpx.AsyncClient(base_url=base, headers={"Authorization": f"Bearer {token}"}, timeout=httpx.Timeout(900))
        self.samples: list[dict] = []
        self.monitoring = True

    async def status(self) -> dict:
        return (await self.client.get("/admin/status")).json()

    async def monitor(self):
        while self.monitoring:
            try:
                st = await self.status()
                m = st["memory"]
                self.samples.append({"t": time.time(), "mlx_active_gb": m["mlx_active_gb"], "available_gb": m["system_available_gb"],
                                     "swap_gb": m["swap_used_gb"], "pressure": m["pressure"], "loaded": list(st["loaded_models"])})
            except Exception:
                pass
            await asyncio.sleep(2)

    async def speak(self, voice: str, text: str, *, bypass: bool = True, save: Path | None = None) -> dict:
        t0 = time.perf_counter()
        headers = {"X-ATTS-No-Cache": "1"} if bypass else {}
        try:
            r = await self.client.post("/v1/audio/speech", json={"model": "lectern", "voice": voice, "input": text, "response_format": "mp3"}, headers=headers)
        except httpx.HTTPError as e:
            return {"ok": False, "error": repr(e), "latency_s": time.perf_counter() - t0}
        latency = time.perf_counter() - t0
        if r.status_code != 200:
            return {"ok": False, "status": r.status_code, "error": r.text[:300], "latency_s": latency}
        if save:
            save.parent.mkdir(parents=True, exist_ok=True)
            save.write_bytes(r.content)
        gen = float(r.headers.get("x-atts-generation-seconds", "nan"))
        audio = float(r.headers.get("x-atts-audio-seconds", "nan"))
        return {"ok": True, "latency_s": latency, "gen_s": gen, "audio_s": audio, "rtf": gen / audio if audio else None,
                "e2e_rtf": latency / audio if audio else None, "cache": r.headers.get("x-atts-cache"), "bytes": len(r.content)}

    async def cold(self, voice: str, model: str) -> dict:
        await self.client.post("/admin/unload", json={"model": model})
        await asyncio.sleep(2)
        await self.client.post("/admin/reset-peak")
        t0 = time.perf_counter()
        r = await self.client.post("/admin/warmup", json={"voice": voice})
        total = time.perf_counter() - t0
        st = await self.status()
        info = st["loaded_models"].get(model, {})
        return {"ok": r.status_code == 200, "load_s": info.get("load_seconds"), "resident_gb": info.get("resident_gb"),
                "load_plus_first_synthesis_s": round(total, 2), "warmup": r.json() if r.status_code == 200 else r.text[:200]}

    async def warm(self, voice: str, repeats: int) -> list[dict]:
        rows = []
        for rep in range(repeats):
            for cat in WARM_CATEGORIES:
                for item in CORPUS[cat]:
                    res = await self.speak(voice, item["text"], save=self.out / "audio" / voice / f"{item['id']}_r{rep}.mp3")
                    rows.append({"voice": voice, "category": cat, "id": item["id"], "rep": rep, "chars": len(item["text"]), **res})
                    print(f"  {voice} {item['id']} r{rep}: {res.get('latency_s', 0):.2f}s rtf={res.get('rtf') or float('nan'):.3f}", flush=True)
        return rows

    async def cache_hit(self, voice: str) -> dict:
        text = CORPUS["short"][0]["text"] + " (cache probe)"
        await self.speak(voice, text, bypass=False)
        hits = [await self.speak(voice, text, bypass=False) for _ in range(10)]
        lat = [h["latency_s"] for h in hits]
        return {"cache_states": sorted({h.get("cache") for h in hits}), "p50_ms": pct(lat, 50) * 1e3, "p95_ms": pct(lat, 95) * 1e3}

    async def burst(self, voice: str, rounds: int = 5) -> dict:
        rows = []
        texts = [s for s in CORPUS["reading_sequence"][:15]]
        for r in range(rounds):
            batch = texts[r * 3:(r + 1) * 3]
            t0 = time.perf_counter()
            res = await asyncio.gather(*(self.speak(voice, t) for t in batch))
            rows.append({"wall_s": time.perf_counter() - t0, "latencies_s": [x["latency_s"] for x in res],
                         "audio_s": sum(x.get("audio_s", 0) for x in res), "errors": sum(not x["ok"] for x in res)})
        return {"rounds": rows, "max_latency_s": max(max(r["latencies_s"]) for r in rows),
                "throughput_rtf": sum(r["wall_s"] for r in rows) / sum(r["audio_s"] for r in rows)}

    async def sequence(self, voice: str, speed: float, window: int = 5, max_requests: int = 2, pause_ms: float = 200) -> dict:
        sentences = CORPUS["reading_sequence"]
        n = len(sentences)
        ready = [asyncio.Event() for _ in range(n)]
        info: list[dict | None] = [None] * n
        requested = [False] * n
        inflight = 0
        playing = -1
        tasks = set()

        async def fetch(i: int, prefetch: bool):
            nonlocal inflight
            requested[i] = True
            res = await self.speak(voice, sentences[i])
            info[i] = res
            ready[i].set()
            if prefetch:
                inflight -= 1
                schedule()

        def launch(i: int, prefetch: bool):
            nonlocal inflight
            if prefetch:
                inflight += 1
            t = asyncio.create_task(fetch(i, prefetch))
            tasks.add(t)
            t.add_done_callback(tasks.discard)

        def schedule():
            for j in range(playing + 1, min(n, playing + 1 + window)):
                if inflight >= max_requests:
                    return
                if not requested[j]:
                    launch(j, True)

        t0 = time.perf_counter()
        stalls, startup = [], None
        for i in range(n):
            if not requested[i]:
                launch(i, False)
            w0 = time.perf_counter()
            await ready[i].wait()
            waited = time.perf_counter() - w0
            if i == 0:
                startup = time.perf_counter() - t0
            elif waited > 0.05:
                stalls.append(round(waited, 3))
            playing = i
            schedule()
            clip = info[i]
            if not clip or not clip["ok"]:
                continue
            await asyncio.sleep(clip["audio_s"] / speed + pause_ms / 1000 / speed)
        wall = time.perf_counter() - t0
        audio = sum(c["audio_s"] for c in info if c and c["ok"])
        listening = audio / speed + (n - 1) * pause_ms / 1000 / speed
        return {"speed": speed, "sentences": n, "startup_s": round(startup, 2), "stalls": len(stalls), "stall_total_s": round(sum(stalls), 2),
                "max_stall_s": max(stalls) if stalls else 0, "wall_s": round(wall, 1), "ideal_listening_s": round(listening, 1),
                "errors": sum(1 for c in info if not c or not c["ok"]), "gen_rtf_mean": statistics.mean(c["rtf"] for c in info if c and c["ok"])}


def summarize_warm(rows):
    ok = [r for r in rows if r["ok"]]
    lat = [r["latency_s"] for r in ok]
    rtf = [r["rtf"] for r in ok]
    short = [r["latency_s"] for r in ok if r["category"] in ("short", "neuro_terms", "ml_terms", "numbers", "abbreviations", "math")]
    return {"n": len(rows), "errors": len(rows) - len(ok),
            "latency_p50_s": pct(lat, 50), "latency_p95_s": pct(lat, 95),
            "sentence_latency_p50_s": pct(short, 50), "sentence_latency_p95_s": pct(short, 95),
            "rtf_p50": pct(rtf, 50), "rtf_p95": pct(rtf, 95), "rtf_mean": statistics.mean(rtf) if rtf else None,
            "throughput_rtf": sum(r["gen_s"] for r in ok) / sum(r["audio_s"] for r in ok) if ok else None,
            "audio_total_s": sum(r["audio_s"] for r in ok)}


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--voices", nargs="+", default=["qwen-ryan", "qwen-aiden", "drama3-narrator", "drama3-narrator-int8"])
    ap.add_argument("--phases", nargs="+", default=["cold", "warm", "cache", "burst", "sequence"])
    ap.add_argument("--repeats", type=int, default=2)
    ap.add_argument("--speeds", nargs="+", type=float, default=[1.0, 1.5, 2.0])
    ap.add_argument("--out", type=Path, default=ROOT / "results" / time.strftime("bench-%Y%m%d-%H%M"))
    a = ap.parse_args()
    s = load_settings()
    a.out.mkdir(parents=True, exist_ok=True)
    b = Bench(f"http://{s.server['host']}:{s.server['port']}", s.token_file.read_text().strip(), a.out)
    mon = asyncio.create_task(b.monitor())
    report = {"started": time.strftime("%Y-%m-%d %H:%M:%S"), "args": {k: str(v) for k, v in vars(a).items()}, "voices": {}}
    st = await b.status()
    report["environment"] = {"versions": st["versions"], "models": st["models"], "memory_at_start": st["memory"]}
    for voice in a.voices:
        model = s.voices[voice].model
        print(f"== {voice} ({model})", flush=True)
        vr: dict = {"model": model, "identity": s.models[model].identity}
        if "cold" in a.phases:
            vr["cold"] = await b.cold(voice, model)
            print("  cold:", vr["cold"], flush=True)
        await b.client.post("/admin/reset-peak")
        if "warm" in a.phases:
            rows = await b.warm(voice, a.repeats)
            vr["warm_rows"] = rows
            vr["warm"] = summarize_warm(rows)
            vr["peak_mlx_gb_during_warm"] = (await b.status())["memory"]["mlx_peak_gb"]
            print("  warm:", {k: round(v, 3) if isinstance(v, float) else v for k, v in vr["warm"].items()}, flush=True)
        if "cache" in a.phases:
            vr["cache"] = await b.cache_hit(voice)
            print("  cache:", vr["cache"], flush=True)
        if "burst" in a.phases:
            vr["burst"] = await b.burst(voice)
            print("  burst:", {k: v for k, v in vr["burst"].items() if k != "rounds"}, flush=True)
        if "sequence" in a.phases:
            vr["sequence"] = []
            for speed in a.speeds:
                res = await b.sequence(voice, speed)
                vr["sequence"].append(res)
                print("  sequence:", res, flush=True)
        vr["memory_end"] = (await b.status())["memory"]
        report["voices"][voice] = vr
        (a.out / "raw.json").write_text(json.dumps(report, indent=1))
    b.monitoring = False
    await mon
    report["monitor"] = {
        "samples": len(b.samples),
        "max_swap_gb": max((x["swap_gb"] for x in b.samples), default=None),
        "min_available_gb": min((x["available_gb"] for x in b.samples), default=None),
        "max_mlx_active_gb": max((x["mlx_active_gb"] for x in b.samples), default=None),
        "pressure_levels": sorted({x["pressure"] for x in b.samples}),
        "series": b.samples,
    }
    (a.out / "raw.json").write_text(json.dumps(report, indent=1))
    print("wrote", a.out / "raw.json")


if __name__ == "__main__":
    asyncio.run(main())
