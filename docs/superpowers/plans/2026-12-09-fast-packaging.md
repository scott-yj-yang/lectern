# Fast Packaging Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Package chapters in seconds instead of ~30 s, off the GPU's critical path: in-process loudness, one-pass streamed decoding, gain reuse, a bounded low-priority pool for repackaging and for renders (background packaging and a coalesced background `.m4b`).

**Architecture:** `assemble.py` gains a streaming BS.1770 meter, a one-ffmpeg-per-chapter int16 stream of the units with their pauses, and `package_chapter_file` (two streaming passes: measure, then encode under `nice`). A new `studio/packaging.py` holds `PackagePool` (daemon worker threads, per-job task tracking, coalesced per-file rebuilds). `pipelines.py` hands chapters to that pool: `RepackagePipeline` runs them in parallel behind its existing step keys; `RenderPipeline` returns from `package:{sid}` at once, surfaces background failures at its next step, catches up after a restart, and builds the final `.m4b` synchronously.

**Tech Stack:** Python 3.12, numpy, scipy (`scipy.signal.sosfilt`), ffmpeg 8 (concat demuxer, `aac_at`), pytest; no app (Swift) changes.

**Spec:** `docs/superpowers/specs/2026-12-09-fast-packaging-design.md` (read it first; it carries the measurements behind every choice).

## Global Constraints

- Work only in `/Users/scottyang/Developer/tts/.worktrees/fast-packaging` on branch `feature/fast-packaging`. Environment: `uv sync --extra dev --frozen --offline`. Never touch `.worktrees/remote-client`.
- Shared files (`src/lectern/config.py`, `config/lectern.toml`, `StudioServices` fields, `PROJECT.md`, `docs/AUDIOBOOKS.md`, `pyproject.toml`, `uv.lock`): minimal edits, appended at the end of the block they belong to (another branch edits the same files).
- Do not change `src/lectern/studio/jobs.py` or `src/lectern/runtime.py`. If a task seems to need it, stop and report to the controller instead.
- Tests are hermetic: fakes and `tmp_path` only. Never the live service on :8000, LM Studio, `~/Library/Application Support/lectern`, the Apple Books folder, `~/Audiobooks`, or token files. Never run `lectern restart|menubar|install` or `launchctl`.
- Commits: plain messages, authored by the configured git identity, **no `Co-Authored-By` or any AI attribution line**. After each commit: `git push -u origin feature/fast-packaging` (never force-push).
- Loudness values: `TARGET_LUFS = -18.0`, `PEAK_DB = -1.5`, `AAC_BITRATE = "128k"`; gain `= 0.0 if lufs < -70 else min(30, max(-30, TARGET_LUFS - lufs))`; filter chain unchanged: `volume={gain:.2f}dB,alimiter=limit={10 ** (PEAK_DB / 20):.4f}:attack=5:release=50:level=disabled`. `LOUDNESS_METHOD = "bs1770"`.
- Low priority: every ffmpeg that chapter packaging and `build_m4b` start runs as `nice -n 10 <ffmpeg …>` (`LOW_PRIORITY = ("nice", "-n", "10")`, dropped only when `shutil.which("nice")` is None). `encode_m4a` (takes) stays at normal priority.
- `[studio] package_workers = 6`, clamped to 1–16.
- Read-along timings stay exact: a chapter's samples are each unit's samples followed by `int(sr * max(0.0, gap))` zeros (exactly `silence()`); package records keep `layout`, `gaps` (rounded to 6 places), `duration_s` (= total samples / sr, rounded to 3) with today's meaning.
- Logs never contain book text (ids and hashes only).
- At the end both suites pass: `uv run pytest -q` and `swift test --package-path apps/Lectern`.

## Review Focus

- A crash or restart after a chapter's `package:{sid}` step but before its file and record exist: the resumed render packages it (early, and at the latest in `package:m4b`), narrates nothing again, and never leaves the chapter `running` in a finished job. → Task 5, `test_resume_packages_a_narrated_chapter_that_was_never_packaged`.
- A background packaging failure (chapter or `.m4b`) while the render is between steps or paused: an event at once, the job fails at its next step with the cause, Resume packages the chapter again. → Task 5, `test_a_background_packaging_failure_fails_the_render_and_resume_finishes_it`.
- Pause, cancel or a failure during a parallel repackage: no chapter starts after the pause, the step keys stay `repackage:{sid}`…`repackage:m4b`, Resume finishes only what is left. → Task 4, `test_a_paused_repackage_starts_no_more_chapters_and_resume_finishes`.
- Units folders whose path has a space and an apostrophe, a FLAC whose header lacks its length, units of two sample rates: the stream is still exact, the unit is counted by decoding it, mixed rates are refused. → Task 2 stream tests.
- Two writers of one `.m4b`: background rebuilds overlapping each other, or landing after the final synchronous rebuild (stale "Rendering: k of n" comment), or a book deleted while its chapter packages in the background (its job folder must not come back). → Task 3 rebuild tests, Task 5 `test_the_m4b_grows_after_every_chapter` and `test_deleting_a_book_waits_for_its_background_packaging`.

## File Structure

| File | Change | Responsibility |
|---|---|---|
| `src/lectern/studio/assemble.py` | modify | `Loudness`, `integrated_loudness`, `gain_for`; `chapter_layout`, `chapter_chunks`, `units_fingerprint`, `package_chapter_file`; low priority; `encode_m4a(gain_db=)` |
| `src/lectern/studio/packaging.py` | create | `PackagePool`: bounded daemon workers, per-job task tracking, coalesced per-key rebuilds |
| `src/lectern/studio/pipelines.py` | modify | `StudioServices.package_pool()`, `write_package_record(loudness=)`, `delete_book` waits; `RepackagePipeline` parallel; `RenderPipeline` background packaging |
| `src/lectern/config.py`, `config/lectern.toml` | modify | `package_workers = 6` |
| `pyproject.toml`, `uv.lock` | modify | `scipy>=1.13` direct dependency |
| `tests/studio/test_assemble.py` | modify | loudness, stream, fingerprint, chapter file tests |
| `tests/studio/test_packaging.py` | create | pool tests |
| `tests/studio/test_repackage.py`, `tests/studio/test_pipelines.py` | modify | parallel repackage, background render packaging |
| `bench/package_speed.py`, `results/PACKAGE_SPEED.md` | create | before/after measurement on a scratch copy |
| `docs/AUDIOBOOKS.md`, `PROJECT.md` | modify | user-facing behavior, map |

---

### Task 1: In-process loudness (BS.1770) and `encode_m4a(gain_db=)`

**Files:**
- Modify: `src/lectern/studio/assemble.py`, `pyproject.toml`, `uv.lock`
- Test: `tests/studio/test_assemble.py`

**Interfaces:**
- Produces (in `lectern.studio.assemble`):
  - `LOUDNESS_METHOD: str = "bs1770"`
  - `kweighting_sos(sr: int) -> np.ndarray` — shape (2, 6), float64, scipy `sos` layout
  - `class Loudness: __init__(self, sr: int)`, `feed(self, samples: np.ndarray) -> None` (int16 is scaled by 1/32768; float taken as is), `integrated(self) -> float` (`-math.inf` when no block passes the absolute gate)
  - `integrated_loudness(audio: np.ndarray, sr: int) -> float`
  - `gain_for(lufs: float) -> float`
  - `encode_m4a(audio, sr, out, *, title, album, artist, track=None, gain_db: float | None = None) -> float` — measures with `integrated_loudness` only when `gain_db is None`. Packaging no longer runs `loudnorm`; keep the `LOUDNORM` constant (commented as the pre-2026-12-09 measurement: `bench/aac_quality.py` uses it).
  - `gain_for` returns a float: `0.0 if lufs < -70 else min(30.0, max(-30.0, TARGET_LUFS - lufs))`. `Loudness.feed` ignores empty input (`sosfilt` refuses size 0).

- [ ] **Step 1: Write the failing tests** in `tests/studio/test_assemble.py`

```python
import math
import pytest
from scipy.signal import butter, sosfilt
from lectern.studio.assemble import Loudness, flac_samples, gain_for, integrated_loudness

def _loudnorm_i(audio, sr) -> float:
    """The measurement packaging used before 2026-12-09: ffmpeg loudnorm's input_i. loudnorm leaves the last
    seconds of its input out of input_i (on a 30 s bursty signal, 5 s of silence appended moves it 0.3 LU,
    to within 0.04 LU of BS.1770); silence is gated out of BS.1770, so pad it to compare like with like."""
    audio = np.concatenate([audio, np.zeros(sr * 5, np.float32)])
    raw = np.ascontiguousarray(audio, dtype="<f4").tobytes()
    r = subprocess.run([ffmpeg_path(), "-hide_banner", "-nostats", "-f", "f32le", "-ar", str(sr), "-ac", "1",
                        "-i", "pipe:0", "-af", "loudnorm=I=-18:TP=-1.5:LRA=11:print_format=json", "-f", "null", "-"],
                       input=raw, capture_output=True)
    return float(json.loads(re.findall(r"\{[^{}]*\"input_i\"[^{}]*\}", r.stderr.decode())[-1])["input_i"])

def _speechlike(sr, seed=0, seconds=30):
    """Voiced bursts of 1.5-3 s (harmonics of 120-220 Hz, 4 Hz envelope) between 0.3-1.2 s of silence."""
    rng, out, total = np.random.default_rng(seed), [], 0
    while total < seconds * sr:
        on, off = int(sr * rng.uniform(1.5, 3.0)), int(sr * rng.uniform(0.3, 1.2))
        t, f0 = np.arange(on) / sr, rng.uniform(120, 220)
        voice = sum(np.sin(2 * np.pi * f0 * k * t) / k for k in range(1, 8))
        env = rng.uniform(0.03, 0.12) * (0.55 + 0.45 * np.sin(2 * np.pi * 4 * t + rng.uniform(0, 6)))
        out += [voice * env, np.zeros(off)]
        total += on + off
    return np.concatenate(out).astype(np.float32)

def _signal(kind, sr):
    t = np.arange(int(sr * 20)) / sr
    if kind == "speech":      return _speechlike(sr)
    if kind == "sine":        return (0.1 * np.sin(2 * np.pi * 1000 * t)).astype(np.float32)
    if kind == "noise":       # band-limited: loudnorm measures at 192 kHz, so energy near Nyquist reads differently
        return sosfilt(butter(8, 0.6, output="sos"), np.random.default_rng(1).normal(0, 0.05, t.size)).astype(np.float32)
    if kind == "quiet_loud":  # relative gate: the quiet half is gated out
        return (np.where(t < 10, 0.003, 0.3) * np.sin(2 * np.pi * 440 * t)).astype(np.float32)
    if kind == "mix":         return (0.1 * np.sin(2 * np.pi * 250 * t) + 0.05 * np.sin(2 * np.pi * 4000 * t)).astype(np.float32)

# Measured with a reference implementation of this meter (2026-12-09): +0.031, +0.078, +0.079, +0.124, +0.067, ~+0.06 LU.
@pytest.mark.parametrize("kind,sr", [("speech", 44100), ("speech", 24000), ("sine", 44100), ("noise", 24000),
                                     ("quiet_loud", 44100), ("mix", 44100)])
def test_loudness_matches_loudnorm_on_test_signals(kind, sr):
    audio = _signal(kind, sr)
    assert abs(integrated_loudness(audio, sr) - _loudnorm_i(audio, sr)) <= 0.2

def _never(*a, **k):
    raise AssertionError("measured again")   # not pytest.fail: a BaseException would kill a worker or job thread


def test_a_full_scale_997_hz_sine_measures_minus_3_01_lufs():
    for sr in (44100, 48000):
        t = np.arange(sr * 10) / sr
        assert integrated_loudness(np.sin(2 * np.pi * 997 * t), sr) == pytest.approx(-3.01, abs=0.05)

def test_loudness_fed_in_pieces_equals_the_whole():
    rng = np.random.default_rng(2)
    pcm = (rng.normal(0, 3000, 44100 * 7)).clip(-32768, 32767).astype(np.int16)
    whole = Loudness(44100); whole.feed(pcm)
    pieces, i = Loudness(44100), 0
    for size in [1, 4409, 4410, 4411, 100_000, 3, 77_777] * 100:
        pieces.feed(pcm[i:i + size]); i += size
        if i >= pcm.size: break
    pieces.feed(pcm[i:])
    assert pieces.integrated() == whole.integrated()
    assert integrated_loudness(pcm.astype(np.float32) / 32768, 44100) == whole.integrated()

def test_silence_and_short_audio_get_no_gain():
    assert integrated_loudness(np.zeros(44100 * 3, np.float32), 44100) == -math.inf
    assert integrated_loudness(np.full(1000, 0.5, np.float32), 44100) == -math.inf   # under one 400 ms block
    assert [gain_for(x) for x in (-math.inf, -75.0, -20.0, -60.0, 20.0)] == [0.0, 0.0, 2.0, 30.0, -30.0]

def test_encode_m4a_uses_a_given_gain_without_measuring(tmp_path, monkeypatch):
    from lectern.studio import assemble
    quiet = tone(6, 0.01)
    monkeypatch.setattr(assemble, "integrated_loudness", _never)
    encode_m4a(quiet, SR, tmp_path / "q.m4a", title="t", album="a", artist="b", gain_db=0.0)
    assert _integrated_lufs(tmp_path / "q.m4a") < -30          # left as quiet as it was
```

- [ ] **Step 2: Run them to verify they fail**

Run: `uv run pytest tests/studio/test_assemble.py -q`
Expected: FAIL with `ImportError: cannot import name 'Loudness'`

- [ ] **Step 3: Add scipy as a direct dependency**

Add `"scipy>=1.13",` as the last entry of `[project] dependencies` in `pyproject.toml`, then run `uv lock --offline` (must succeed without downloading; the lock diff is only the two scipy lines in lectern's entry) and `uv sync --extra dev --frozen --offline`.

- [ ] **Step 4: Implement the meter, `gain_for` and the `gain_db` parameter in `assemble.py`**

K-weighting is libebur128's design (what ffmpeg's `loudnorm`/`ebur128` use), for any rate:

```python
def kweighting_sos(sr: int) -> np.ndarray:
    f0, gain, q = 1681.974450955533, 3.999843853973347, 0.7071752369554196
    k = math.tan(math.pi * f0 / sr)
    vh = 10 ** (gain / 20)
    vb = vh ** 0.4996667741545416
    a0 = 1 + k / q + k * k
    shelf = [(vh + vb * k / q + k * k) / a0, 2 * (k * k - vh) / a0, (vh - vb * k / q + k * k) / a0,
             1.0, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0]
    f0, q = 38.13547087602444, 0.5003270373238773
    k = math.tan(math.pi * f0 / sr)
    a0 = 1 + k / q + k * k
    highpass = [1.0, -2.0, 1.0, 1.0, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0]
    return np.array([shelf, highpass], dtype=np.float64)
```

`Loudness`: hop = `(sr + 5) // 10` samples (100 ms). `feed` converts to float64 (int16 / 32768), filters with `scipy.signal.sosfilt(sos, x, zi=self._zi)` (state carried; start from zeros), squares, and appends the sum of squares of each complete hop to a list (the partial hop's filtered samples are carried to the next `feed`). `integrated`: hop sums `h`; fewer than 4 → `-inf`; block energies `(h[i] + h[i+1] + h[i+2] + h[i+3]) / (4 * hop)`; block loudness `-0.691 + 10 * log10(e)`; keep blocks > −70 (none → `-inf`); relative threshold = loudness of their mean energy − 10; keep blocks above it; result = loudness of their mean energy. `integrated_loudness` = one `Loudness` fed the whole array. `encode_m4a` keeps its single encode pass and file handling; it gets `gain_db = gain_for(integrated_loudness(audio, sr))` when none is given.

- [ ] **Step 5: Run the tests**

Run: `uv run pytest tests/studio/test_assemble.py -q`
Expected: all pass (including the existing `test_encode_m4a_loudness`).

- [ ] **Step 6: Commit and push**

```bash
git add pyproject.toml uv.lock src/lectern/studio/assemble.py tests/studio/test_assemble.py
git commit -m "Packaging: integrated loudness in-process (BS.1770, numpy + scipy) instead of a loudnorm pass"
git push -u origin feature/fast-packaging
```

---

### Task 2: One-pass chapter stream and `package_chapter_file`

**Files:**
- Modify: `src/lectern/studio/assemble.py`
- Test: `tests/studio/test_assemble.py`

**Interfaces:**
- Consumes: Task 1's `Loudness`, `gain_for`, `LOUDNESS_METHOD`, `flac_samples`, `read_flac`, `aac_encoder`.
- Produces (in `lectern.studio.assemble`):
  - `LOW_PRIORITY: tuple[str, ...] = ("nice", "-n", "10")`; `_low(cmd: list[str]) -> list[str]`
  - `unit_info(path: Path) -> tuple[int, int]` — (samples, sample rate) from the FLAC header; a header without a length → decode the file alone (`read_flac`) and count
  - `@dataclass(frozen=True) class ChapterLayout: sr: int; counts: list[int]; gap_samples: list[int]` with property `total -> int`
  - `chapter_layout(paths: list[Path], gaps: list[float]) -> ChapterLayout` — `ValueError` when `len(gaps) != len(paths)`, when there are no units, or when the units' rates differ; `gap_samples[i] = int(sr * max(0.0, gaps[i]))`
  - `chapter_chunks(paths: list[Path], layout: ChapterLayout, *, max_chunk: int = 1 << 20) -> Iterator[np.ndarray]` — int16 chunks (≤ `max_chunk` samples each) of the whole chapter: unit 1, its pause, unit 2, …
  - `units_fingerprint(paths: list[Path]) -> str` — sha256 hex
  - `@dataclass(frozen=True) class Packaged: duration_s: float; loudness: dict`
  - `package_chapter_file(paths: list[Path], gaps: list[float], out: Path, *, title: str, album: str, artist: str, track: int | None = None, previous: dict | None = None) -> Packaged` — `loudness = {"lufs": float | None, "gain_db": float, "basis": str, "method": "bs1770"}` (`lufs` rounded to 3, None when −inf; `gain_db` rounded to 2); `previous` is the chapter's earlier package record: when `previous["loudness"]` has the same `method` and `basis`, its `gain_db` and `lufs` are reused and nothing is measured.
  - `build_m4b` unchanged in signature; its ffmpeg runs via `_low`; the concat listing comes from a shared `_concat_listing(paths: list[Path]) -> str`.

- [ ] **Step 1: Write the failing tests**

```python
from lectern.studio.assemble import (LOW_PRIORITY, chapter_chunks, chapter_layout, package_chapter_file, probe_tags,
                                     unit_info, units_fingerprint)

def _units(folder, seconds=(1.0, 0.5, 0.3), sr=SR):
    folder.mkdir(parents=True, exist_ok=True)
    paths = []
    for i, s in enumerate(seconds):
        write_flac(folder / f"s01.p{i:03d}-0.flac", tone(s, 0.1 + 0.1 * i), sr)
        paths.append(folder / f"s01.p{i:03d}-0.flac")
    return paths

def _expected(paths, gaps):
    pieces = []
    for p, g in zip(paths, gaps):
        audio, sr = read_flac(p)
        pieces += [audio, silence(g, sr)]
    return concat(pieces), sr

def test_the_chapter_stream_is_the_assembled_chapter(tmp_path):
    paths, gaps = _units(tmp_path / "Application Support" / "o'brien"), [0.25, 1.2, 2.5]
    layout = chapter_layout(paths, gaps)
    stream = np.concatenate(list(chapter_chunks(paths, layout, max_chunk=1000)))
    expected, sr = _expected(paths, gaps)
    assert layout.sr == sr and layout.total == stream.size == expected.size
    assert np.array_equal(stream.astype(np.float32) / 32768, expected)

def test_a_unit_without_a_length_in_its_header_is_counted(tmp_path):
    paths = _units(tmp_path / "u")
    piped = subprocess.run([ffmpeg_path(), "-loglevel", "error", "-i", str(paths[1]), "-c:a", "flac", "-f", "flac",
                            "pipe:1"], capture_output=True, check=True).stdout     # not seekable: no length written
    paths[1].write_bytes(piped)
    assert flac_samples(paths[1]) is None and unit_info(paths[1]) == (int(SR * 0.5), SR)
    layout = chapter_layout(paths, [0.1, 0.1, 0.1])
    expected, _ = _expected(paths, [0.1, 0.1, 0.1])
    assert np.array_equal(np.concatenate(list(chapter_chunks(paths, layout))).astype(np.float32) / 32768, expected)

def test_units_of_two_rates_and_wrong_gaps_are_refused(tmp_path):
    a = _units(tmp_path / "a", (0.5,), 44100) + _units(tmp_path / "b", (0.5,), 24000)
    with pytest.raises(ValueError):
        chapter_layout(a, [0.1, 0.1])
    with pytest.raises(ValueError):
        chapter_layout(a[:1], [0.1, 0.1])

def test_the_fingerprint_follows_the_audio_not_the_file_times(tmp_path):
    one, two = _units(tmp_path / "one"), _units(tmp_path / "two")
    assert units_fingerprint(one) == units_fingerprint(two)
    assert units_fingerprint(one) != units_fingerprint(list(reversed(one)))
    write_flac(two[1], tone(0.5, 0.33), SR)
    assert units_fingerprint(one) != units_fingerprint(two)

def test_a_packaged_chapter_sounds_exactly_like_encode_m4a_of_the_assembled_audio(tmp_path):
    paths, gaps = _units(tmp_path / "u"), [0.25, 1.2, 2.5]
    got = package_chapter_file(paths, gaps, tmp_path / "out" / "01 – One.m4a", title="One", album="Book",
                               artist="Me", track=1)
    expected, sr = _expected(paths, gaps)
    encode_m4a(expected, sr, tmp_path / "ref.m4a", title="One", album="Book", artist="Me", track=1,
               gain_db=got.loudness["gain_db"])
    assert np.array_equal(read_flac(tmp_path / "out" / "01 – One.m4a")[0], read_flac(tmp_path / "ref.m4a")[0])
    assert got.duration_s == round(expected.size / sr, 3)
    assert got.loudness["gain_db"] == round(gain_for(integrated_loudness(expected, sr)), 2)
    assert got.loudness["method"] == "bs1770" and got.loudness["basis"] == units_fingerprint(paths)
    tags = probe_tags(tmp_path / "out" / "01 – One.m4a")
    assert (tags["title"], tags["album"], tags["artist"], tags["track"]) == ("One", "Book", "Me", "1")
    assert sorted(p.name for p in (tmp_path / "out").iterdir()) == ["01 – One.m4a"]

def test_a_measured_gain_is_reused_while_the_units_are_the_same(tmp_path, monkeypatch):
    from lectern.studio import assemble
    paths, gaps = _units(tmp_path / "u"), [0.25, 1.2, 2.5]
    first = package_chapter_file(paths, gaps, tmp_path / "a.m4a", title="t", album="a", artist="b")
    monkeypatch.setattr(assemble, "Loudness", _never)
    again = package_chapter_file(paths, [1.0, 1.0, 1.0], tmp_path / "b.m4a", title="t", album="a", artist="b",
                                 previous={"layout": 2, "loudness": first.loudness})
    assert again.loudness == first.loudness
    for stale in ({**first.loudness, "basis": "0" * 64}, {**first.loudness, "method": "loudnorm"}):
        with pytest.raises(AssertionError, match="measured again"):
            package_chapter_file(paths, gaps, tmp_path / "c.m4a", title="t", album="a", artist="b",
                                 previous={"loudness": stale})

def test_a_failed_encode_leaves_the_old_file_and_no_partial_one(tmp_path, monkeypatch):
    from lectern.studio import assemble
    paths, out = _units(tmp_path / "u"), tmp_path / "out" / "01.m4a"
    out.parent.mkdir()
    out.write_bytes(b"the old chapter")
    monkeypatch.setattr(assemble, "aac_encoder", lambda: "no_such_encoder")
    with pytest.raises(RuntimeError, match="ffmpeg failed"):
        package_chapter_file(paths, [0.1] * 3, out, title="t", album="a", artist="b")
    assert out.read_bytes() == b"the old chapter" and sorted(p.name for p in out.parent.iterdir()) == ["01.m4a"]

def test_a_decode_failure_while_encoding_leaves_no_partial_file(tmp_path):
    paths, out = _units(tmp_path / "u"), tmp_path / "out" / "01.m4a"
    first = package_chapter_file(paths, [0.1] * 3, out, title="t", album="a", artist="b")
    old = out.read_bytes()
    paths[1].write_bytes(paths[1].read_bytes()[:200])   # header intact (same basis: the gain is reused), audio cut
    with pytest.raises(RuntimeError):
        package_chapter_file(paths, [0.1] * 3, out, title="t", album="a", artist="b",
                             previous={"loudness": first.loudness})
    assert out.read_bytes() == old and sorted(p.name for p in out.parent.iterdir()) == ["01.m4a"]

def test_packaging_runs_ffmpeg_at_low_priority(tmp_path, monkeypatch):
    from lectern.studio import assemble
    paths = _units(tmp_path / "u")          # before the spies: write_flac's ffmpeg is not packaging
    assemble.aac_encoder()                  # nor is the (cached) encoder probe
    seen, popen, run = [], subprocess.Popen, subprocess.run
    monkeypatch.setattr(assemble.subprocess, "Popen", lambda cmd, *a, **k: (seen.append(list(cmd)), popen(cmd, *a, **k))[1])
    monkeypatch.setattr(assemble.subprocess, "run", lambda cmd, *a, **k: (seen.append(list(cmd)), run(cmd, *a, **k))[1])
    package_chapter_file(paths, [0.1] * 3, tmp_path / "1.m4a", title="t", album="a", artist="b")
    build_m4b([(tmp_path / "1.m4a", "One")], tmp_path / "b.m4b", title="B", author="A")
    ffmpegs = [c for c in seen if ffmpeg_path() in c]
    assert ffmpegs and all(tuple(c[:3]) == LOW_PRIORITY for c in ffmpegs)
```

(`assemble` must call `subprocess.Popen`/`subprocess.run` through the module attribute for the spy to see them — it already does.)

- [ ] **Step 2: Run them to verify they fail**

Run: `uv run pytest tests/studio/test_assemble.py -q`
Expected: FAIL with `ImportError: cannot import name 'LOW_PRIORITY'`

- [ ] **Step 3: Implement in `assemble.py`**

- `chapter_chunks`: write `_concat_listing(paths)` to a `tempfile.TemporaryDirectory`; start one decoder `_low([ffmpeg, "-hide_banner", "-loglevel", "error", "-f", "concat", "-safe", "0", "-i", listing, "-f", "s16le", "-ac", "1", "pipe:1"])` with `stdout=PIPE`, `stderr` to a temporary file (never a pipe: no deadlock). For each unit read exactly `counts[i] * 2` bytes in pieces of ≤ `max_chunk` samples and yield them as int16; then yield its `gap_samples[i]` zeros (in pieces of ≤ `max_chunk`). A short read, bytes left after the last unit, or a non-zero exit → `RuntimeError("ffmpeg failed: " + stderr tail)`. Kill and reap the decoder in `finally` (a consumer may stop early).
- `units_fingerprint`: sha256 over one line per unit, `f"{path.name}:{samples}:{sr}:{md5}\n"`, where `md5` is bytes 26–42 of the file (STREAMINFO's MD5) as hex, or `f"{size}:{mtime_ns}"` when those 16 bytes are all zero or the header isn't FLAC.
- `package_chapter_file`: `layout = chapter_layout(paths, gaps)`; `basis = units_fingerprint(paths)`; reuse `previous["loudness"]` as specified, else pass 1 (`Loudness(layout.sr)` fed every chunk). Pass 2: encoder `_low([ffmpeg, "-hide_banner", "-loglevel", "error", "-f", "s16le", "-ar", sr, "-ac", "1", "-i", "pipe:0", "-af", <chain>, "-ar", sr, "-c:a", aac_encoder(), "-b:a", AAC_BITRATE, "-ac", "1", *metadata, "-movflags", "+faststart", "-f", "mp4", "-y", tmp])` with stdin a pipe, stdout DEVNULL, stderr a temporary file; write every chunk (`chunk.tobytes()`), stop on `BrokenPipeError`, close stdin (guard: flushing may raise `BrokenPipeError`), wait. Non-zero exit → `RuntimeError("ffmpeg failed: " + stderr tail)`. Pass 2 is wrapped in `try/finally`: on any exception (a decode error mid-stream included) close the chunk generator, kill and reap the encoder, and remove the temporary file. Success → `tmp.replace(out)`. The temporary file has a unique name in `out`'s folder (`out.with_name(f".{out.stem}.{secrets.token_hex(4)}.tmp{out.suffix}")`): a paused render's background task and a repackage may package the same chapter path at once. `encode_m4a` uses the same temporary naming and shares the chain/metadata argument builder. `duration_s = round(layout.total / layout.sr, 3)`.

- [ ] **Step 4: Run the tests**

Run: `uv run pytest tests/studio/test_assemble.py -q`
Expected: all pass.

- [ ] **Step 5: Commit and push**

```bash
git add src/lectern/studio/assemble.py tests/studio/test_assemble.py
git commit -m "Packaging: one ffmpeg decodes a chapter's units; measure and encode in two streaming passes at nice 10; gain reuse by unit fingerprint"
git push
```

---

### Task 3: `PackagePool` and the `package_workers` setting

**Files:**
- Create: `src/lectern/studio/packaging.py`
- Modify: `src/lectern/config.py` (last entry of `STUDIO_DEFAULTS`), `config/lectern.toml` (last line of `[studio]`), `src/lectern/studio/pipelines.py` (`StudioServices`: two fields after `_checks_cache`, one method)
- Test: `tests/studio/test_packaging.py`

**Interfaces:**
- Produces:
  - `lectern.studio.packaging.PackagePool(workers: int, name: str = "studio-package")` with attribute `workers: int` and:
    - `submit(job_id: str, key: str, fn: Callable[[], Any]) -> concurrent.futures.Future` — while a task `(job_id, key)` is not done, returns that task's future and ignores `fn`; otherwise queues `fn` (FIFO) and returns its new future; an exception raised by `fn` stays in its future.
    - `wait(job_id: str, timeout: float | None = None) -> bool` — True once every task submitted for `job_id` so far is done; False on timeout.
    - `rebuild(key: str, fn: Callable[[], Any]) -> None` — coalesced background run on the pool: never two runs of one key at once; requests while a run is queued but not started are folded into it (it runs the newest `fn`); requests while it runs lead to exactly one more run after it; exceptions are logged and swallowed (callers wrap `fn` to report them).
    - `rebuild_now(key: str, fn: Callable[[], T]) -> T` — waits until no run of `key` is queued or running (including follow-ups), then runs `fn` in the caller's thread while no background run of `key` can start; a `rebuild` requested meanwhile runs once after it. Never call `wait` or `rebuild_now` from a pool task.
  - `STUDIO_DEFAULTS["package_workers"] = 6`; `config/lectern.toml` `[studio]`: `package_workers = 6       # chapters packaged at once (repackaging); a render packages one chapter while the next is narrated`
  - `StudioServices.package_pool() -> PackagePool` — created on first use (thread-safe), `workers = min(16, max(1, int(self.studio.get("package_workers", 6))))`, the same pool afterwards. Fields: `_package_pool: object = None`, `_package_lock: threading.Lock = field(default_factory=threading.Lock)`.

- [ ] **Step 1: Write the failing tests** (`tests/studio/test_packaging.py`; plain threads and events, no ffmpeg)

```python
def test_no_more_tasks_run_at_once_than_there_are_workers():
    # PackagePool(2), six tasks that track a shared running counter (sleep 0.05 each)
    assert max_running == 2 and sorted(f.result() for f in futures) == list(range(6))

def test_a_task_still_pending_is_not_submitted_twice():
    # gate-held fn for ("j", "a"); submit("j", "a", other) -> the same future; after release and done,
    # submit("j", "a", other) is a new future whose result is other's
    assert second is first and third is not first and third.result(timeout=2) == "other"

def test_wait_covers_only_that_jobs_tasks():
    # job "A" holds a gate; job "B" a quick task
    assert pool.wait("B", timeout=2) is True and pool.wait("A", timeout=0.1) is False
    gate.set()
    assert pool.wait("A", timeout=2) is True

def test_a_failing_task_keeps_its_exception_and_the_pool_goes_on():
    assert isinstance(bad.exception(timeout=2), RuntimeError) and good.result(timeout=2) == 1

def test_rebuilds_of_one_key_never_overlap_and_coalesce():
    # PackagePool(4); fn tracks running/max and appends to calls; the first run waits on a gate;
    # rebuild("m", fn) once, wait until it runs, rebuild three more times, release the gate
    assert calls == 2 (eventually, within 2 s) and max_running == 1

def test_rebuild_now_waits_for_the_background_run_and_its_follow_up():
    # a held background run, one follow-up request, then rebuild_now("m", final) from the test thread
    assert result == "final" and order == ["bg", "bg", "final"] and final_thread == threading.get_ident()

def test_a_rebuild_asked_for_during_rebuild_now_runs_once_after_it():
    # rebuild_now runs in a helper thread and holds a gate; rebuild("m", bg) meanwhile does not start
    assert order == ["final", "bg"] and max_running == 1

def test_a_failing_rebuild_does_not_stop_the_next_one():
    assert later_ran.wait(2)

def test_workers_are_named_daemon_threads():
    assert names and all(t.daemon for t in threading.enumerate() if t.name.startswith("studio-package"))

def test_the_pool_size_comes_from_the_settings(settings):
    from lectern.config import STUDIO_DEFAULTS
    from lectern.studio.pipelines import StudioServices
    assert STUDIO_DEFAULTS["package_workers"] == 6
    for value, workers in ((3, 3), (0, 1), (99, 16)):
        settings.studio["package_workers"] = value
        s = StudioServices(store=None, runtime=None, settings=settings, llm=None, checker=None)
        assert s.package_pool().workers == workers and s.package_pool() is s.package_pool()
```

Write each test fully (the comments above give its setup; the asserts are the required ones). Every wait in these tests has a timeout ≤ 5 s so a bug fails instead of hanging.

- [ ] **Step 2: Run them to verify they fail**

Run: `uv run pytest tests/studio/test_packaging.py -q`
Expected: FAIL with `ModuleNotFoundError: No module named 'lectern.studio.packaging'`

- [ ] **Step 3: Implement `packaging.py`, the setting and `StudioServices.package_pool()`**

Workers are `threading.Thread(daemon=True, name=f"{name}-{i}")` reading a `queue.Queue` of `(Future, fn)`; each runs `fut.set_running_or_notify_cancel()`, then `set_result`/`set_exception`, catching `BaseException` so a future is always completed and a worker never dies (a dead worker would leave `.result()`/`wait()` blocked and the job stuck). Daemon threads let the service exit without waiting for queued chapters (atomic writes keep files whole; a resumed job packages what is missing). Task tracking: `dict[(job_id, key), Future]` under one lock; `wait` collects the job's futures and waits on them (`concurrent.futures.wait`). Rebuild state per key, under one `threading.Condition`:

```text
rebuild(key, fn):   st.fn = fn; if st.busy: st.again = True; return; st.busy = True; enqueue drain(key)
drain(key):         loop { st.again = False; f = st.fn; (unlock) run f, log exceptions; (lock) if not st.again: st.busy = False; notify_all; return }
rebuild_now(key,fn): wait until not st.busy; st.busy = True; (unlock) try return fn()
                     finally (lock): if st.again: enqueue drain(key)  (busy stays True) else: st.busy = False; notify_all
```

- [ ] **Step 4: Run the tests**

Run: `uv run pytest tests/studio/test_packaging.py tests/test_api.py -q`
Expected: all pass.

- [ ] **Step 5: Commit and push**

```bash
git add src/lectern/studio/packaging.py src/lectern/config.py config/lectern.toml src/lectern/studio/pipelines.py tests/studio/test_packaging.py
git commit -m "Packaging pool: bounded daemon workers, per-job tasks, coalesced per-file rebuilds; [studio] package_workers = 6"
git push
```

---

### Task 4: Repackage chapters in parallel, record and reuse the gain

**Files:**
- Modify: `src/lectern/studio/pipelines.py` (`StudioServices.write_package_record`, `RepackagePipeline`)
- Test: `tests/studio/test_repackage.py`

**Interfaces:**
- Consumes: `package_chapter_file`, `Packaged` (Task 2); `StudioServices.package_pool()`, `PackagePool.submit/rebuild_now` (Task 3).
- Produces:
  - `StudioServices.write_package_record(job_id, section_id, gaps, duration_s, packaged_by, loudness: dict | None = None) -> None` — adds `"loudness": loudness` when given; every other field as today.
  - `pipelines` imports `package_chapter_file` by name (tests monkeypatch `lectern.studio.pipelines.package_chapter_file`).
  - `StudioServices.m4b_path(book) -> Path` — `self.output_folder(book.author, book.title) / (_safe_name(f"{book.author} – {book.title}") + ".m4b")` (what the render writes today); the repackage's `.m4b` is the book meta's `output["m4b"]` when set, else `m4b_path(book)`. `str()` of the path is the pool's rebuild key everywhere (render, repackage, delete).
  - Step keys unchanged: `repackage:{sid}` per chapter, then `repackage:m4b`.

- [ ] **Step 1: Write the failing tests** (and update the existing one)

- In `test_asking_again_while_a_book_is_repackaged_returns_the_same_job`, monkeypatch `pipelines.package_chapter_file` instead of `pipelines.encode_m4a` (same gate logic).
- Spies on `pipelines.package_chapter_file` are installed **after** the book is rendered (from Task 5 on, the render packages with it too). A spy or fake that must fail raises `AssertionError`/`RuntimeError`, never `pytest.fail` (a `BaseException` escapes `JobManager._run_job` and kills the job thread). Import `_never` from `.test_assemble`.
- Add a helper `_rendered_book3(studio)` like `_rendered_book` but with three chapters (`("Chapter 1<br/>Snow", [P1, P2])`, `("Chapter 2<br/>Rain", [P2])`, `("Chapter 3<br/>Wind", [P1])`), all three set to the old layout.

```python
def test_chapters_are_repackaged_in_parallel_up_to_package_workers(studio, monkeypatch):
    services, manager, _ = studio
    services.settings.studio["package_workers"] = 2          # before anything creates the pool
    book, render = _rendered_book3(studio)
    # spy on pipelines.package_chapter_file: running counter + max, sleep 0.3 s, then the real one
    job = wait_done(manager, services.start_repackage(book.id).id, 60)
    assert job.status == "done", job.message
    assert max_running == 2
    assert job.done == ["repackage:s01", "repackage:s02", "repackage:s03", "repackage:m4b"]
    for sid in ("s01", "s02", "s03"):
        record = services.package_record(render.id, sid)
        assert record["layout"] == 2 and record["encoding"] == audio_encoding()
        assert record["loudness"]["method"] == "bs1770" and len(record["loudness"]["basis"]) == 64

def test_repackaging_again_reuses_the_measured_gain(studio, monkeypatch):
    from lectern.studio import assemble
    services, manager, _ = studio
    book, render = _rendered_book(studio)
    assert wait_done(manager, services.start_repackage(book.id).id, 60).status == "done"
    first = services.package_record(render.id, "s01")
    services.store.write_json(f"jobs/{render.id}/package/s01.json", {k: v for k, v in first.items() if k != "encoding"})
    monkeypatch.setattr(assemble, "Loudness", _never)     # raises AssertionError("measured again")
    again = wait_done(manager, services.start_repackage(book.id).id, 60)
    assert again.status == "done", again.message
    record = services.package_record(render.id, "s01")
    assert record["encoding"] == audio_encoding() and record["loudness"] == first["loudness"]
    assert record["packaged_by"] == again.id

def test_a_paused_repackage_starts_no_more_chapters_and_resume_finishes(studio, monkeypatch):
    services, manager, _ = studio
    services.settings.studio["package_workers"] = 1
    book, render = _rendered_book3(studio)
    # spy: records each call's output name; the first call waits on a gate (20 s timeout), then the real one
    job = services.start_repackage(book.id)
    assert started.wait(20)
    manager.pause(job.id)
    gate.set()
    assert wait_done(manager, job.id, 60).status == "paused"
    assert len(calls) == 1 and job.done == ["repackage:s01"]
    manager.resume(job.id)
    job = wait_done(manager, job.id, 60)
    assert job.status == "done" and len(calls) == 3
    assert job.done == ["repackage:s01", "repackage:s02", "repackage:s03", "repackage:m4b"]

def test_a_failing_chapter_fails_the_repackage_and_resume_finishes_it(studio, monkeypatch):
    services, manager, _ = studio
    book, render = _rendered_book(studio)
    # spy: raises RuntimeError("ffmpeg failed: boom") on its first call for "02 – Rain.m4a", else the real one
    job = wait_done(manager, services.start_repackage(book.id).id, 60)
    assert job.status == "failed" and "boom" in job.message and "repackage:s02" not in job.done
    manager.resume(job.id)
    job = wait_done(manager, job.id, 60)
    assert job.status == "done", job.message
    assert services.package_record(render.id, "s02")["encoding"] == audio_encoding()
```

- [ ] **Step 2: Run them to verify they fail**

Run: `uv run pytest tests/studio/test_repackage.py -q`
Expected: the new tests FAIL (`max_running == 1`, no `loudness` in the record, `AttributeError` on `pipelines.package_chapter_file`).

- [ ] **Step 3: Implement in `RepackagePipeline` and `write_package_record`**

- `steps()` keeps, per run, a dict `sid -> Future` of what this run handed out. Each `repackage:{sid}` step: when the dict is empty (the first step of this run), hand out in book order every chapter whose `repackage:{x}` is not in `c.job.done` (`pool.submit(c.job.id, x, task)`; a task still pending from an earlier run is returned instead of a second one); then set `current` to `f"Repackaging chapters · {i} of {len(sids)} done"`; if this run's future for `sid` is done with a `StepInterrupted` (it was skipped while the job was paused, and the user resumed before this step ran), submit the chapter again and keep the new future — otherwise `_run_job` would re-run the step on the same finished future in a tight loop; then return the future's `.result()` for `sid` (exceptions propagate: the job fails as today, and the next run hands the chapter out again).
- `task` for a chapter: when `c.job.cancel_requested or c.job.user_paused or c.job.status != "running"`, raise `StepInterrupted` (a chapter not yet started when the job stops does nothing); else `_chapter(c, sid)`.
- `_chapter`: unchanged skip rules and messages; it encodes with `package_chapter_file([units_dir / f"{u.file_stem}.flac" for u in units], gaps, path, title=…, album=…, artist=…, track=…, previous=record)` and writes the record with `loudness=packaged.loudness`; the render's chapter `duration_s` update and `save()` stay.
- `repackage:m4b`: compute the `.m4b` path first (as `_m4b` does now), then build it inside `pool.rebuild_now(str(path), …)`.
- Remove `encode_m4a` from `pipelines`' imports if nothing else there uses it (the take pipeline does: keep it then).

- [ ] **Step 4: Run the tests**

Run: `uv run pytest tests/studio/test_repackage.py tests/studio/test_reader.py -q`
Expected: all pass.

- [ ] **Step 5: Commit and push**

```bash
git add src/lectern/studio/pipelines.py tests/studio/test_repackage.py
git commit -m "Repackage: chapters in parallel on the packaging pool (same step keys); records keep the measured gain and reuse it"
git push
```

---

### Task 5: Renders package in the background; coalesced `.m4b`; resume and errors

**Files:**
- Modify: `src/lectern/studio/pipelines.py` (`RenderPipeline`, `StudioServices.delete_book`)
- Test: `tests/studio/test_pipelines.py`

**Interfaces:**
- Consumes: `package_chapter_file` (Task 2), `package_pool()`, `PackagePool.submit/wait/rebuild/rebuild_now` (Task 3), `write_package_record(loudness=)` (Task 4).
- Produces:
  - `class PackagingFailed(RuntimeError)` in `pipelines` — the job message reads `PackagingFailed: Packaging chapter 2 (s02) failed: RuntimeError: ffmpeg failed: …`.
  - Step keys unchanged: `narrate:{sid}:{unit}`, `package:{sid}`, `package:m4b`. `package:{sid}` now means "handed to the pool".
  - `RenderPipeline` keeps failures per job id and key (`dict[str, dict[str, str]]` + lock; key = the chapter's sid, or `"m4b"`) across runs of the same job.

Behavior (what the tests pin):
1. **Hand-off.** `package:{sid}` surfaces failures (below), then `pool.submit(job.id, sid, task)` and returns. The chapter keeps `status "running"`, `progress 1.0`.
2. **The task** (pool thread). Gaps `chapter_gaps(units)`; the record is *current* when `layout == PAUSE_LAYOUT`, `encoding == audio_encoding()` and `gaps == [round(float(g), 6) for g in gaps]`. Chapter already `done`, file present, record current → nothing. Record current and file present → only mark done (duration from the record). Otherwise `package_chapter_file(…, previous=record)` then `write_package_record(job.id, sid, gaps, duration, job.id, loudness=…)`. Mark done by **replacing** the chapter's dict (`job.chapters[n] = {**old, "status": "done", "progress": 1.0, "duration_s": round(duration, 1), "file": str(path), "finished_at": time.time(), **chapter_checks(…)}`) and `job.output = {**job.output, "folder": str(folder)}` (never mutate dicts in place from the pool thread: the job thread serializes them); then save (retry up to 3 times on `RuntimeError`, then log and go on: the job thread saves after its next step); then `pool.rebuild(str(m4b_path), background_rebuild)` where `background_rebuild` runs today's `rebuild_m4b(c, final=False)` and reports an exception as a failure ("Updating the audiobook (.m4b) failed: …").
3. **Failures.** The task body itself catches any exception (never a done-callback: callbacks run after `wait()` returns, so the check after `pool.wait` could miss it): `log.exception` with ids only, store the message `f"Packaging chapter {n + 1} ({sid}) failed: {type(exc).__name__}: {exc}"` under the job's key `sid` (a failed background `.m4b` rebuild: under `"m4b"`), and `c.emit(message)` at once. Every narrate step, `package:{sid}` and `package:m4b` start by popping all of the job's failures and raising `PackagingFailed("; ".join(messages))` if there are any. Handing a chapter out never drops a stored failure (the hand-out may return the chapter's task still running); the catch-up clear at the start of a run (4.) stays, and `package:m4b` raises `PackagingFailed` for any chapter still not packaged after its wait (5.). Skip the record write, the save and the emit for a job the manager no longer knows (`manager.job(id)` raises `KeyError`: the book was deleted).
4. **Catch-up.** In `steps()`, once the plans are known (before the first narrate step is yielded): drop all of the job's stored failures (they were surfaced already, or arrived while it was paused or failed — their events are on the job, and every affected chapter is handed out again here or in `package:m4b`), then hand off every chapter whose `package:{sid}` is in `job.done` and whose status is not `done`.
5. **`package:m4b`.** Surface failures; hand off every chapter that is not done-with-file-and-current-record; `current = "Packaging the last chapters"` while `pool.wait(job.id)`; surface failures; `current = "Building the audiobook (.m4b)"`; `pool.rebuild_now(str(m4b_path), lambda: rebuild_m4b(c, final=True))`; then drop the job's remaining failure messages (a failed intermediate rebuild is superseded; its event stays); unload the checkers as today.
6. **Deleting a book**: after the existing wait for the active job (only if the pool exists): `pool.wait(j.id, timeout=<what is left of wait_s>)` for each of the book's jobs, then `pool.rebuild_now(key, lambda: None)` for `str(m4b_path(book))` and the meta's `output["m4b"]` (when set and different), so no background `.m4b` rebuild of it is queued or running, then remove the folders. A background failure (chapter or `.m4b`) of a job the manager no longer knows (`manager.job(id)` raises `KeyError`) is only logged — emitting it would write `events.jsonl` and bring the removed folder back; the same check skips the task's save.

- [ ] **Step 1: Write the failing tests** (`tests/studio/test_pipelines.py`)

A shared spy helper: `_hold_packaging(monkeypatch, name_prefix, *, fail_once=None)` wraps `pipelines.package_chapter_file`; for an output whose name starts with `name_prefix` it sets `started`, waits on `gate` (timeout 20 s), and raises `RuntimeError(fail_once)` on its first call when `fail_once` is given; otherwise it calls the real function. Returns `(started, gate, calls)`.

```python
def test_narration_goes_on_while_a_chapter_is_packaged(studio, monkeypatch):
    services, manager, tmp_path = studio
    started, gate, _ = _hold_packaging(monkeypatch, "01")
    book = book_with(tmp_path, services.store)
    before = len(FakeEngine.unit_calls)
    job = services.start_render(book.id, PLAIN, None, None)
    assert started.wait(20)
    deadline = time.monotonic() + 20       # chapter 2 is narrated while chapter 1 is held
    while not any(c["text"].startswith("Chapter 2") for c in FakeEngine.unit_calls[before:]):
        assert time.monotonic() < deadline
        time.sleep(0.02)
    ch = manager.job(job.id).chapters[0]
    assert (ch["status"], ch["progress"]) == ("running", 1.0)
    assert services.package_record(job.id, "s01") is None
    gate.set()
    job = wait_done(manager, job.id, 60)
    assert job.status == "done", job.message
    assert [c["status"] for c in job.chapters] == ["done", "done"]
    assert all(Path(c["file"]).exists() and services.package_record(job.id, c["section_id"]) for c in job.chapters)

def test_a_chapter_is_marked_done_only_after_its_file_and_record(studio, monkeypatch):
    # a guard that already passes before this task (ordering must survive the move to the pool):
    # wrap services.write_package_record: at each call the chapter's file exists and its status is not "done"
    assert seen == ["s01", "s02"] and job.status == "done"

def test_a_background_packaging_failure_fails_the_render_and_resume_finishes_it(studio, monkeypatch):
    services, manager, tmp_path = studio
    started, gate, _ = _hold_packaging(monkeypatch, "01", fail_once="ffmpeg failed: boom")
    gate.set()
    book = book_with(tmp_path, services.store)
    before = len(FakeEngine.unit_calls)
    job = wait_done(manager, services.start_render(book.id, PLAIN, None, None).id, 60)
    assert job.status == "failed" and job.message.startswith("PackagingFailed") and "boom" in job.message
    assert any("Packaging chapter 1 (s01) failed" in e["text"] for e in job.events)
    manager.resume(job.id)
    job = wait_done(manager, job.id, 60)
    assert job.status == "done", job.message
    assert [c["status"] for c in job.chapters] == ["done", "done"]
    assert len(FakeEngine.unit_calls) - before == 6             # every unit narrated once
    assert services.package_record(job.id, "s01")["loudness"]["method"] == "bs1770"

def test_resume_packages_a_narrated_chapter_that_was_never_packaged(studio):
    services, manager, tmp_path = studio
    book = book_with(tmp_path, services.store)
    job = wait_done(manager, services.start_render(book.id, PLAIN, None, None).id, 60)
    path = Path(job.chapters[0]["file"])
    # the state a crash leaves: hand-off recorded, no file, no record, chapter running, book not finished
    path.unlink()
    (services.store.root / "jobs" / job.id / "package" / "s01.json").unlink()
    job.chapters[0] = {k: v for k, v in job.chapters[0].items() if k not in ("file", "finished_at")} | {"status": "running"}
    job.done.remove("package:m4b")
    job.status, job.pause_reason = "paused", "user"
    calls = len(FakeEngine.unit_calls)
    manager.resume(job.id)
    job = wait_done(manager, job.id, 60)
    assert job.status == "done", job.message
    assert job.chapters[0]["status"] == "done" and path.exists()
    assert services.package_record(job.id, "s01")["encoding"] == audio_encoding()
    assert len(FakeEngine.unit_calls) == calls
    marks = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_chapters", "-of", "json", job.output["m4b"]],
                                      capture_output=True, text=True).stdout)["chapters"]
    assert len(marks) == 2

def test_deleting_a_book_waits_for_its_background_packaging(studio, monkeypatch):
    services, manager, tmp_path = studio
    started, gate, _ = _hold_packaging(monkeypatch, "01")
    book = book_with(tmp_path, services.store)
    job = services.start_render(book.id, PLAIN, None, None)
    assert started.wait(20)
    threading.Timer(0.5, gate.set).start()
    services.delete_book(book.id)
    time.sleep(0.5)
    assert not (services.store.root / "jobs" / job.id).exists()
```

Update `test_the_m4b_grows_after_every_chapter`: the spy also tracks concurrent calls. Assert `calls[-1] == (2, None)`; at least one earlier call; every earlier call is `(1, "Rendering: 1 of 2 chapters")` or `(2, None)` (a background rebuild after the last chapter sees the book complete, so `rebuild_m4b` gives it no comment); the maximum number of concurrent `build_m4b` calls is 1; the final file's tags as today.

Update `tests/studio/test_api_studio.py` (the test around line 471 that makes `pipelines.encode_m4a` raise "disk full" and expects the render to fail): patch `pipelines.package_chapter_file` instead; the failed job's message (`PackagingFailed: … RuntimeError: disk full`) still contains "disk full". (`PLAIN` and `json`/`subprocess`/`threading` are already available or added to the imports; `audio_encoding` from `lectern.studio.assemble`.)

- [ ] **Step 2: Run them to verify they fail**

Run: `uv run pytest tests/studio/test_pipelines.py -q`
Expected: the new tests FAIL (chapter 2 is not narrated while chapter 1 is held; the failure is not `PackagingFailed`; the deleted job's folder comes back).

- [ ] **Step 3: Implement behaviors 1–6 in `pipelines.py`**

Compute each chapter's `(n, path, number)` and the `.m4b` path once in `steps()`, before the narrate loop (they are what `package_chapter` computes today). `rebuild_m4b` stays as it is.

- [ ] **Step 4: Run the whole service suite**

Run: `uv run pytest -q`
Expected: all pass, no hang (the suite took ~50 s before this branch).

- [ ] **Step 5: Commit and push**

```bash
git add src/lectern/studio/pipelines.py tests/studio/test_pipelines.py
git commit -m "Render: chapters packaged in the background while the next is narrated; coalesced background .m4b, final one synchronous; resume and errors"
git push
```

---

### Task 6: Bench, results and docs

**Files:**
- Create: `bench/package_speed.py`, `results/PACKAGE_SPEED.md`
- Modify: `docs/AUDIOBOOKS.md`, `PROJECT.md`, `docs/superpowers/specs/2026-12-09-fast-packaging-design.md` (a "Measured" section pointing at the results)

**Interfaces:**
- Consumes: `package_chapter_file`, `chapter_layout`, `chapter_chunks`, `Loudness`, `build_m4b` (Tasks 1–2), `PackagePool` (Task 3).
- Produces: `bench/package_speed.py` with two subcommands:
  - `run --units DIR --mode {before,after} [--workers N] [--reuse] --json OUT` — `DIR` holds a copy of a render's `units/<sid>/*.flac` and `package/<sid>.json`; unit order is the `.title` unit first, then by the two numbers in `.p(\d+)-(\d+)`; gaps are the record's `gaps` (count must match). Writes chapter files and the `.m4b` only under `DIR/out-<mode>-<workers>/`. `before` is a frozen copy, inside the bench, of master 78b2357's path (per unit `read_flac` = ffprobe + ffmpeg; float32 concat with `silence`; a `loudnorm` measurement pass; an encode pass), one chapter after another, normal priority. `after` uses `PackagePool(N)` + `package_chapter_file`; `--reuse` passes the records an earlier `after` run saved in its out dir as `previous`. Measures: a responsiveness probe (a thread that sleeps 5 ms in a loop and records the overshoot, and times a fixed 2 ms numpy task every 50 ms; p50/p99 during the run vs. 2 s idle before it — a stand-in for the service's request threads sharing the process with the pool; `bench/priority_test.py` needs the live service and is not run, since `jobs.py`/`runtime.py` are unchanged); wall time; CPU seconds (`resource.getrusage` of self + children, before/after); peak extra RAM (psutil sampler every 20 ms: RSS of the process + all children, minus the baseline before the run); per-chapter seconds; per-chapter LUFS and gain; `.m4b` build seconds. `after` also records each chapter's loudness without the pauses (an extra untimed pass) for the pause effect.
  - `report OUT.json [OUT.json …]` — prints Markdown: a summary row per run (mode, workers, wall, CPU s, average cores busy = CPU/wall, peak extra RAM MB, `.m4b` s, probe p99 overshoot idle → during) and a per-chapter table (sid, audio min, units, before s, after s with 1 worker, gain before, gain after, Δ LU), the largest |Δ|, and the largest pause effect. Numbers and section ids only: no book text, no titles.

- [ ] **Step 1: Write `bench/package_speed.py` and run it on a tiny synthetic copy first**

Run (synthetic: three units from `tests`-style tones under the scratch dir, one `package/s01.json` with matching gaps):
`uv run python bench/package_speed.py run --units <scratch>/tiny --mode after --workers 2 --json <scratch>/tiny.json && uv run python bench/package_speed.py report <scratch>/tiny.json`
Expected: a table with one chapter, no errors.

- [ ] **Step 2: Measure on the scratch copy of Ace's units**

The copy is at `/private/tmp/claude-501/-Users-scottyang-Developer/6d9f75a1-ebfc-4ab3-a816-0211859100b4/scratchpad/fastpack/ace` (units + records only; read the real data never, write nothing outside the scratch dir). Run, each in the background if it may exceed 10 min, with nothing else heavy running: `--mode before`, `--mode after --workers 1`, `--mode after --workers 6`, `--mode after --workers 6 --reuse`, each `--json` into the scratch dir; then `report` all four.
Expected: `before` ≈ 10 min wall; every |Δ gain| ≤ 0.2 LU (if not, stop and report to the controller).

- [ ] **Step 3: Write `results/PACKAGE_SPEED.md`** — date, machine (cores, RAM, ffmpeg version), what was measured and how (command lines), the report's tables, and one paragraph of findings stated as measured (per-chapter time before/after, repackage wall time before/after, peak extra RAM, gain agreement, pause effect). Mark anything inferred rather than measured as a hypothesis.

- [ ] **Step 4: Docs**
- `docs/AUDIOBOOKS.md`: where it describes packaging (around "Finished chapters can be played immediately" and the *Repackaging a rendered book* bullet): chapters are packaged in the background while the next chapter is narrated; the `.m4b` is rebuilt in the background after each chapter and once more at the end; repackaging does `package_workers` chapters at once (default 6, `[studio]` in `config/local.toml`) at low priority and keeps each chapter's measured loudness for the next time; link `results/PACKAGE_SPEED.md` with the measured times.
- `PROJECT.md`: the `package ─` line of the Studio diagram (background pool, one ffmpeg per chapter, records carry the gain); the `assemble.py` row ("ffmpeg plumbing: one-pass chapter decode, BS.1770 loudness, AAC, m4b"); a new `packaging.py` row (`PackagePool`); `bench/` list gains `package_speed.py`; `results/` gains `PACKAGE_SPEED`.
- The spec: add a short "Measured" section with the headline numbers and a link to `results/PACKAGE_SPEED.md`.

- [ ] **Step 5: Both suites**

Run: `uv run pytest -q` and `swift test --package-path apps/Lectern`
Expected: both pass.

- [ ] **Step 6: Commit and push**

```bash
git add bench/package_speed.py results/PACKAGE_SPEED.md docs/AUDIOBOOKS.md PROJECT.md docs/superpowers/specs/2026-12-09-fast-packaging-design.md
git commit -m "Bench and results: packaging before/after on a scratch copy of Ace's units; docs"
git push
```
