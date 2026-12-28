"""MLX inference engines. Every method here runs on the single GPU worker thread."""

from __future__ import annotations

import gc
import logging
import time
from contextlib import contextmanager
from pathlib import Path
from typing import Callable

import mlx.core as mx
import numpy as np

from .config import ModelSpec, VoiceSpec

log = logging.getLogger("lectern.engines")


def _sampling(voice: VoiceSpec) -> dict:
    kw = {}
    for name in ("temperature", "top_p", "top_k", "repetition_penalty", "max_tokens"):
        value = getattr(voice, name)
        if value is not None:
            kw[name] = value
    return kw


def _read_reference(path: Path, sample_rate: int) -> np.ndarray:
    """A reference take as mono samples at the codec rate."""
    from mlx_audio.utils import load_audio

    samples = load_audio(str(path), sample_rate=sample_rate, resampling_method="sinc_interp_hann")
    return np.asarray(samples, dtype=np.float32).reshape(-1)


def _concat(results) -> np.ndarray:
    pieces = [np.asarray(r.audio, dtype=np.float32).reshape(-1) for r in results]
    if not pieces:
        return np.zeros(0, dtype=np.float32)
    return np.concatenate(pieces)


class Engine:
    EACH_FRAME = ""   # the method that mlx-audio's `generate` calls (at least) once for every frame of audio

    def __init__(self, spec: ModelSpec, path: Path):
        self.spec = spec
        self.path = path
        self.model = None
        self.sample_rate = 0
        self.load_seconds = 0.0
        self.resident_gb = 0.0

    def load(self) -> None:
        from mlx_audio.tts.utils import load_model

        before = mx.get_active_memory()
        t0 = time.perf_counter()
        self.model = load_model(str(self.path))
        mx.eval(self.model.parameters())
        self.load_seconds = time.perf_counter() - t0
        self.resident_gb = (mx.get_active_memory() - before) / 1e9
        self.sample_rate = int(self.model.sample_rate)
        log.info("loaded %s in %.1fs (%.1f GB resident)", self.spec.key, self.load_seconds, self.resident_gb)

    def unload(self) -> None:
        self.model = None
        gc.collect()
        mx.clear_cache()

    def forget(self, ref_audio: Path) -> None:
        """Drop what is remembered of a reference recording: its voice was removed, or the file is another one now."""

    @contextmanager
    def _stoppable(self, should_stop: Callable[[], bool] | None):
        """While inside, `generate` raises runtime.Preempted before the next frame once `should_stop()` is true:
        mlx-audio has no way to stop it. What it generates is the same."""
        if should_stop is None:
            yield
            return
        from .runtime import Preempted

        frame = getattr(self.model, self.EACH_FRAME)

        def watched(*args, **kwargs):
            if should_stop():
                raise Preempted("an interactive request is waiting")
            return frame(*args, **kwargs)

        setattr(self.model, self.EACH_FRAME, watched)
        try:
            yield
        finally:
            delattr(self.model, self.EACH_FRAME)   # the class's own again
            mx.clear_cache()

    def synthesize(self, text: str, voice: VoiceSpec) -> np.ndarray:
        raise NotImplementedError


QWEN_CHUNK_BYTES = 300   # the same budget Drama 3 uses per chunk
QWEN_JOIN_GAP_S = 0.30   # pause inserted between chunks of one request


def _edges_trimmed(audio: np.ndarray, sr: int) -> np.ndarray:
    from .audio import trim_silence

    return trim_silence(audio, sr, lead_pad_ms=20, tail_pad_ms=60)


class QwenEngine(Engine):
    EACH_FRAME = "_sample_token"

    def synthesize(self, text: str, voice: VoiceSpec) -> np.ndarray:
        # Qwen3-TTS generates a whole input in one autoregressive pass. Measured
        # here: a ~4,000-character input stayed faithful for about 10 sentences and
        # then degenerated into babble. So long inputs are cut at sentence/clause
        # boundaries with Drama 3's upstream splitter and generated piece by piece.
        from mlx_audio.tts.models.fish_drama3.chunking import flatten_lines, split_by_length

        chunks = split_by_length(flatten_lines(text), QWEN_CHUNK_BYTES) or [text]
        if len(chunks) == 1:
            return self._generate(chunks[0], voice)
        gap = np.zeros(int(self.sample_rate * QWEN_JOIN_GAP_S), dtype=np.float32)
        pieces: list[np.ndarray] = []
        for i, chunk in enumerate(chunks):
            if i:
                pieces.append(gap)
            pieces.append(_edges_trimmed(self._generate(chunk, voice), self.sample_rate))
        return np.concatenate(pieces)

    def _generate(self, text: str, voice: VoiceSpec) -> np.ndarray:
        kw = _sampling(voice)
        if self.spec.variant == "customvoice":
            results = self.model.generate_custom_voice(
                text=text, speaker=voice.speaker, language=voice.language, instruct=voice.instruct, **kw
            )
        elif self.spec.variant == "base":
            if voice.ref_audio is None or not voice.ref_text:
                raise ValueError(f"voice {voice.id} needs ref_audio and ref_text for the Base model")
            results = self.model.generate(
                text=text, ref_audio=str(voice.ref_audio), ref_text=voice.ref_text, lang_code=voice.language, **kw
            )
        else:
            raise ValueError(f"unsupported Qwen variant {self.spec.variant!r}")
        audio = _concat(results)
        mx.clear_cache()
        return audio


    def design(self, text: str, seed: int, instruct: str | None = None, language: str = "english",
               should_stop: Callable[[], bool] | None = None) -> np.ndarray:
        """Speech in a voice written as a description (Qwen3-TTS VoiceDesign), at the model's 24 kHz. Used only to
        make new reference voices, which Drama 3 then re-voices at 44.1 kHz; never used for reading."""
        if self.spec.variant != "voicedesign":
            raise ValueError(f"{self.spec.key} cannot design voices from a description")
        if not instruct:
            raise ValueError("a VoiceDesign take needs a description of the voice")
        mx.random.seed(seed)
        with self._stoppable(should_stop):
            audio = _concat(self.model.generate(text=text, instruct=instruct, lang_code=language))
        mx.clear_cache()
        return audio


class Drama3Engine(Engine):
    EACH_FRAME = "_step"

    def __init__(self, spec: ModelSpec, path: Path):
        super().__init__(spec, path)
        self._refs: dict[Path, np.ndarray] = {}

    def _reference(self, path: Path) -> np.ndarray:
        # Read and resample once; the model caches the encoded voice and its
        # prefilled system prefix keyed by these samples, so every sentence-level
        # request reuses the same speaker conditioning.
        if path not in self._refs:
            self._refs[path] = _read_reference(path, self.sample_rate)
        return self._refs[path]

    def forget(self, ref_audio: Path) -> None:
        self._refs.pop(ref_audio, None)

    def unload(self) -> None:
        self._refs.clear()
        super().unload()

    def synthesize(self, text: str, voice: VoiceSpec) -> np.ndarray:
        if voice.ref_audio is None or not voice.ref_text:
            raise ValueError(f"voice {voice.id} needs ref_audio and ref_text: Drama 3 without a reference changes speaker every request")
        results = self.model.generate(
            text=text, ref_audio=self._reference(voice.ref_audio), ref_text=voice.ref_text, **_sampling(voice)
        )
        return _concat(results)


    def synthesize_unit(self, text: str, voice: VoiceSpec, *, pinned=None, previous=None, should_stop=lambda: False,
                        sentence_pause_s: float = 0.0):
        """One book unit with cross-paragraph history and sentence pauses where chunks join;
        raises runtime.Preempted when should_stop() turns true (see lectern.studio.synth)."""
        from .studio.synth import generate_unit

        if voice.ref_audio is None or not voice.ref_text:
            raise ValueError(f"voice {voice.id} needs ref_audio and ref_text")
        kw = _sampling(voice)
        max_frames = kw.pop("max_tokens", None)
        kw.pop("repetition_penalty", None)
        return generate_unit(self.model, text, self._reference(voice.ref_audio), voice.ref_text, pinned=pinned,
                             previous=previous, should_stop=should_stop, max_frames=max_frames,
                             sentence_pause_s=sentence_pause_s, **kw)

    def synthesize_pieces(self, pieces: list[str], voice: VoiceSpec, *, sentence_pause_s: float = 0.0):
        """Live reading: the pieces (one per sentence) read in one call, each chunked on its own so
        `piece_spans` gives every sentence's place in the audio (lectern.studio.synth). Not
        preemptible: it runs on the interactive lane, like OpenReader's requests."""
        from .studio.synth import generate_unit

        if voice.ref_audio is None or not voice.ref_text:
            raise ValueError(f"voice {voice.id} needs ref_audio and ref_text")
        kw = _sampling(voice)
        max_frames = kw.pop("max_tokens", None)
        kw.pop("repetition_penalty", None)
        return generate_unit(self.model, " ".join(pieces), self._reference(voice.ref_audio), voice.ref_text, pinned=None,
                             previous=None, should_stop=lambda: False, max_frames=max_frames,
                             sentence_pause_s=sentence_pause_s, pieces=pieces, **kw)

    def design(self, text: str, seed: int, instruct: str | None = None, language: str = "english",
               should_stop: Callable[[], bool] | None = None) -> np.ndarray:
        """Speech with no reference: Drama 3 picks a voice itself (a different one per
        seed). Used once to create new synthetic reference voices at the codec's full
        44.1 kHz bandwidth; never used for reading (the voice would change per sentence).
        Drama 3 takes no description of the voice: `instruct` is refused. It hears the
        language in the text: `language` changes nothing."""
        if instruct:
            raise ValueError(f"{self.spec.key} takes no description of the voice: it picks one per seed")
        mx.random.seed(seed)
        with self._stoppable(should_stop):
            audio = _concat(self.model.generate(text=text))
        mx.clear_cache()
        return audio

    def clone(self, text: str, ref_audio: Path, ref_text: str, seed: int,
              should_stop: Callable[[], bool] | None = None) -> np.ndarray:
        """`text` read in the voice of a candidate take (`ref_audio`, saying `ref_text`), at 44.1 kHz: how a voice
        designed elsewhere (Qwen VoiceDesign, 24 kHz) gets a full-band reference. Not for reading a book."""
        voice = VoiceSpec(id="revoice", model=self.spec.key, label="revoice", ref_audio=Path(ref_audio),
                          ref_text=ref_text)
        # Read afresh, never through `_refs`: a stopped `voices design` run reuses the candidate's file name for
        # another voice, and candidates would only pile up in the readers' cache. (The model's own voice cache is
        # keyed by the samples, so a changed file is encoded again.)
        samples = _read_reference(voice.ref_audio, self.sample_rate)
        mx.random.seed(seed)
        with self._stoppable(should_stop):
            audio = _concat(self.model.generate(text=text, ref_audio=samples, ref_text=ref_text, **_sampling(voice)))
        mx.clear_cache()
        return audio


def make_engine(spec: ModelSpec, path: Path) -> Engine:
    if spec.engine == "qwen":
        return QwenEngine(spec, path)
    if spec.engine == "drama3":
        return Drama3Engine(spec, path)
    raise ValueError(f"unknown engine {spec.engine!r}")
