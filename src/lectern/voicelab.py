"""Measures of a candidate reference voice (spec 2026-12-15-voice-design-design.md): its pitch (median F0), the energy
it carries at 12-16 kHz (a 24 kHz take has none), its pace and level, and whether it is usable as a reference:
an exact transcript (WER 0), 120-185 words a minute (Mandarin: 160-300 characters), no clipping. Pure numpy/scipy: no
model, nothing written."""

from __future__ import annotations

from math import gcd

import numpy as np
from scipy.signal import resample_poly

from .studio.checks import _words
from .text_units import reading_units

F0_SR = 16000                 # pitch is tracked at 16 kHz: plenty for 60-400 Hz, and fast
F0_MIN, F0_MAX = 60.0, 400.0
FRAME_S, HOP_S = 0.040, 0.010
YIN_THRESHOLD = 0.15
VOICED_RANGE_DB = 30.0        # a frame counts only within 30 dB of the loudest frame
USABLE_WPM = (120, 185)
USABLE_CPM = (160, 300)       # Mandarin: characters a minute
NO_ENERGY_DB = -200.0


# Whisper may answer a Mandarin take in traditional characters. The Mandarin passage's own characters only
# (voices/narrator.zh.txt), with the Hong Kong forms: a list for any text would need a dictionary.
_TRADITIONAL = str.maketrans("裡裏霧開門見遠處閃著風從來帶輕聲問氣麼麽樣說説們發", "里里雾开门见远处闪着风从来带轻声问气么么样说说们发")


def _mono(audio: np.ndarray) -> np.ndarray:
    a = np.asarray(audio, dtype=np.float64)
    return a if a.ndim == 1 else a.mean(axis=1)


def _frame_f0(frame: np.ndarray, w: int, tau_min: int, tau_max: int) -> float | None:
    """YIN (de Cheveigné and Kawahara 2002) on one frame of length w + tau_max: the difference function through one
    FFT correlation, its cumulative-mean normalization, the first dip under the threshold, parabolic refinement."""
    n = len(frame)
    size = 1 << (2 * n - 1).bit_length()
    spec = np.fft.rfft(frame, size)
    head = np.fft.rfft(frame[:w], size)
    r = np.fft.irfft(np.conj(head) * spec, size)[: tau_max + 1]          # sum_j x[j] x[j+tau], j < w
    sq = np.concatenate(([0.0], np.cumsum(frame * frame)))
    e0 = sq[w]
    e_tau = sq[np.arange(tau_max + 1) + w] - sq[np.arange(tau_max + 1)]
    d = np.maximum(e0 + e_tau - 2 * r, 0.0)
    cum = np.cumsum(d[1:])
    dn = np.ones_like(d)
    with np.errstate(divide="ignore", invalid="ignore"):
        dn[1:] = np.where(cum > 0, d[1:] * np.arange(1, tau_max + 1) / cum, 1.0)
    below = np.nonzero(dn[tau_min: tau_max] < YIN_THRESHOLD)[0]
    if len(below) == 0:
        return None
    tau = tau_min + below[0]
    while tau + 1 < tau_max and dn[tau + 1] < dn[tau]:
        tau += 1
    if 0 < tau < tau_max:
        a, b, c = dn[tau - 1], dn[tau], dn[tau + 1]
        den = a - 2 * b + c
        shift = 0.5 * (a - c) / den if den != 0 else 0.0
    else:
        shift = 0.0
    return F0_SR / (tau + shift)


def median_f0(audio: np.ndarray, sr: int) -> float | None:
    """The median pitch over the voiced frames, in Hz; None when no frame is voiced."""
    a = _mono(audio)
    if a.size == 0 or not np.any(a):
        return None
    g = gcd(F0_SR, int(sr))
    a = resample_poly(a, F0_SR // g, int(sr) // g) if sr != F0_SR else a
    w = int(F0_SR * FRAME_S)
    hop = int(F0_SR * HOP_S)
    tau_min, tau_max = int(F0_SR / F0_MAX), int(np.ceil(F0_SR / F0_MIN))
    n = w + tau_max
    if len(a) < n:
        return None
    starts = range(0, len(a) - n + 1, hop)
    rms = np.array([np.sqrt(np.mean(a[s: s + w] ** 2)) for s in starts])
    loud = 20 * np.log10(rms + 1e-12) >= 20 * np.log10(rms.max() + 1e-12) - VOICED_RANGE_DB
    f0s = [f for s, ok in zip(starts, loud) if ok and (f := _frame_f0(a[s: s + n], w, tau_min, tau_max)) is not None]
    f0s = [f for f in f0s if F0_MIN <= f <= F0_MAX]
    return float(np.median(f0s)) if f0s else None


def exact_wer(reference: str, hypothesis: str) -> float:
    """Word errors / reference words, with every word matched exactly (after the Studio's normalization: case,
    accents, punctuation). Stricter than `studio.checks.word_error_rate`, which forgives near spellings in a book: a
    reference voice's transcript must be the words it says."""
    r, h = _words(reference), _words(hypothesis)
    d = list(range(len(h) + 1))
    for i in range(1, len(r) + 1):
        prev, d[0] = d[0], i
        for j in range(1, len(h) + 1):
            prev, d[j] = d[j], min(d[j] + 1, d[j - 1] + 1, prev + (r[i - 1] != h[j - 1]))
    return d[len(h)] / max(1, len(r))


def band_energy_db(audio: np.ndarray, sr: int, lo: float, hi: float) -> float:
    """The energy in [lo, hi) relative to the whole take, in dB (below the Nyquist frequency only);
    NO_ENERGY_DB when the band holds none."""
    a = _mono(audio)
    if a.size == 0:
        return NO_ENERGY_DB
    spec = np.abs(np.fft.rfft(a)) ** 2
    freqs = np.fft.rfftfreq(len(a), 1 / sr)
    total = spec.sum()
    band = spec[(freqs >= lo) & (freqs < hi) & (freqs < sr / 2)].sum()
    if total <= 0 or band <= 0:
        return NO_ENERGY_DB
    return float(10 * np.log10(band / total))


def pitch_band(f0: float | None, low: float = 150.0, high: float = 185.0) -> str:
    """Where a voice's median pitch sits: a guide for the listening page, never a label (the owner's ear decides)."""
    if f0 is None:
        return "unknown"
    if f0 < low:
        return "lower"
    return "middle" if f0 <= high else "higher"


def measure(audio: np.ndarray, sr: int, text: str, transcript: str, language: str = "english") -> dict:
    """Everything the candidates file records about one take, and whether it is usable as a reference. The pace is
    `wpm` (words a minute), or `cpm` (characters a minute) for "chinese"."""
    chinese = language == "chinese"
    a = _mono(audio).astype(np.float32)
    seconds = len(a) / sr if sr else 0.0
    units = reading_units(text) if chinese else len(text.split())
    frame = max(1, int(sr * 0.02))
    frames = len(a) // frame
    if frames:
        db = 20 * np.log10(np.sqrt(np.mean(a[: frames * frame].reshape(frames, -1) ** 2, axis=1)) + 1e-10)
        silence = float(np.mean(db < db.max() - 40)) * 100
    else:
        silence = 100.0
    peak = float(np.max(np.abs(a))) if a.size else 0.0
    pace = units / seconds * 60 if seconds else 0.0
    slowest, fastest = USABLE_CPM if chinese else USABLE_WPM
    wer = exact_wer(text, transcript.translate(_TRADITIONAL) if chinese else transcript)
    f0 = median_f0(a, sr)
    out = {
        "seconds": round(seconds, 2),
        "cpm" if chinese else "wpm": round(pace),
        "rms_dbfs": round(float(20 * np.log10(np.sqrt(np.mean(a**2)) + 1e-10)) if a.size else NO_ENERGY_DB, 1),
        "peak": round(peak, 3),
        "silence_pct": round(silence),
        "wer": round(wer, 3),
        "f0_hz": round(f0, 1) if f0 is not None else None,
        "hf_12_16_db": round(band_energy_db(a, sr, 12000, 16000), 1),
    }
    out["usable"] = wer == 0 and slowest <= pace <= fastest and peak < 0.999
    return out
