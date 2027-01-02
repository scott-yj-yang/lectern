"""Configuration: config/lectern.toml (+ git-ignored config/local.toml),
config/models.toml and config/voices.toml."""

from __future__ import annotations

import hashlib
import os
import tomllib
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from . import legacy


def env(name: str, default: Any = None) -> Any:
    """LECTERN_<name> from the environment; the name from before the rename (ATTS_<name>) still works."""
    return os.environ.get("LECTERN_" + name) or os.environ.get(legacy.ENV_PREFIX + name) or default


PROJECT_ROOT = Path(__file__).resolve().parents[2]
CONFIG_DIR = Path(env("CONFIG_DIR", PROJECT_ROOT / "config"))
APP_SUPPORT = Path.home() / "Library/Application Support/lectern"
DEFAULT_REMOTE_TOKEN_FILE = "~/Library/Application Support/lectern/remote.token"
LOG_DIR = Path(env("LOG_DIR", Path.home() / "Library/Logs/lectern"))


# Audiobook Studio defaults; config/lectern.toml [studio] and local.toml override them.
STUDIO_DEFAULTS: dict[str, Any] = {
    "batch_holdoff_s": 60,          # Studio work waits this long after the last Zotero request
    "enrich_holdoff_s": 300,        # a render evicts Drama 3 for the LLM only after this much Zotero silence
    "output_dir": "~/Audiobooks",
    "remote_browse": False,         # other Macs may list and download the audiobooks folder (changed only on this Mac)
    "data_dir": "~/Library/Application Support/lectern/studio",
    "asr_check": True,
    "asr_wer_threshold": 0.12,
    "default_voice": "drama3-narrator",
    "default_voice_chinese": "",    # for books whose text is Chinese; "": default_voice
    "llm_base_url": "http://127.0.0.1:1234",
    "llm_model": "qwen3.8-27b-mlx",
    "llm_identifier": "atts-enricher",
    "llm_context": 16384,
    "llm_ttl_s": 900,
    "llm_parallel": 4,
    "llm_min_free_gb": 32.0,
    "asr_repo": "mlx-community/whisper-large-v3-turbo-asr-fp16",
    "asr_revision": "624c19c9af5603fa73b83bce14d4aeea96156d18",
    "sentence_pause_s": 0.6,        # silence between sentences where Drama 3's ~300-byte chunks join
    "align_words": True,            # word timings for takes (the app highlights the spoken word)
    "align_renders": False,         # renders time words as they go (reader sync); off until bench/align_cost.py
                                    # shows it adds <= 5 % to render time; the reader aligns chapters on demand
    "aligner_repo": "mlx-community/Qwen3-ForcedAligner-0.6B-8bit",
    "aligner_revision": "0e1a68e91d815300c7c9754b2a7639378b23db15",
    "discover_apple_books": True,   # list the books in Apple Books' iCloud folder (read only; imported on open)
    "apple_books_dir": "~/Library/Mobile Documents/iCloud~com~apple~iBooks/Documents",
    "discover_interval_s": 300,     # how often discovery looks at that folder again
    "discover_quick_check_s": 5,    # between those looks, how often the books listed as in iCloud are re-checked
    "voice_candidates_dir": "voices/candidates",   # `lectern voices`: candidate takes (git-ignored, 0700)
    "designed_voices_dir": "voices/designed",      # the takes kept as voices (git-ignored, 0700)
    "package_workers": 6,           # chapters packaged at once (repackaging); clamped to 1-16
}


def expand_path(value: str | Path) -> Path:
    path = Path(os.path.expanduser(str(value)))
    return path if path.is_absolute() else PROJECT_ROOT / path


def _deep_merge(base: dict, override: dict) -> dict:
    out = dict(base)
    for key, value in override.items():
        if isinstance(value, dict) and isinstance(out.get(key), dict):
            out[key] = _deep_merge(out[key], value)
        else:
            out[key] = value
    return out


def _load_toml(path: Path) -> dict:
    with open(path, "rb") as fh:
        return tomllib.load(fh)


def local_snapshot(repo: str, revision: str) -> Path | None:
    """A pinned model's files on this Mac, never downloading; None when absent."""
    from huggingface_hub import snapshot_download

    try:
        return Path(snapshot_download(repo, revision=revision, local_files_only=True))
    except Exception:
        return None


@dataclass
class ModelSpec:
    key: str
    engine: str  # "qwen" | "drama3"
    variant: str
    est_memory_gb: float
    repo: str | None = None
    revision: str | None = None
    path: Path | None = None
    pinned: bool = False
    preload: bool = False
    idle_unload_s: float = 0
    description: str = ""
    source_repo: str | None = None
    source_revision: str | None = None

    @property
    def identity(self) -> str:
        """Stable identifier of the exact weights, used in cache keys."""
        if self.repo:
            return f"{self.repo}@{self.revision}"
        return f"{self.path}@{self.source_repo}@{self.source_revision}"

    def local_path(self) -> Path | None:
        """The weights on disk, never downloading; None when absent."""
        if self.path is not None:
            return self.path if (self.path / "config.json").exists() else None
        return local_snapshot(self.repo, self.revision)


@dataclass
class VoiceSpec:
    id: str
    model: str
    label: str
    speaker: str | None = None
    language: str = "english"
    instruct: str | None = None
    ref_audio: Path | None = None
    ref_text: str | None = None
    temperature: float | None = None
    top_p: float | None = None
    top_k: int | None = None
    repetition_penalty: float | None = None
    max_tokens: int | None = None
    gain_db: float = 0.0

    def fingerprint(self, model: ModelSpec) -> str:
        """Everything that changes the audio this voice produces."""
        h = hashlib.sha256()
        ref_digest = ""
        if self.ref_audio is not None and self.ref_audio.exists():
            ref_digest = hashlib.sha256(self.ref_audio.read_bytes()).hexdigest()
        for part in (
            model.identity, self.speaker, self.language, self.instruct, ref_digest, self.ref_text,
            self.temperature, self.top_p, self.top_k, self.repetition_penalty, self.max_tokens, self.gain_db,
        ):
            h.update(repr(part).encode() + b"\x00")
        return h.hexdigest()


@dataclass
class Settings:
    server: dict[str, Any]
    auth: dict[str, Any]
    runtime: dict[str, Any]
    audio: dict[str, Any]
    cache: dict[str, Any]
    normalization: dict[str, Any]
    models: dict[str, ModelSpec] = field(default_factory=dict)
    voices: dict[str, VoiceSpec] = field(default_factory=dict)
    studio: dict[str, Any] = field(default_factory=lambda: dict(STUDIO_DEFAULTS))
    config_dir: Path = CONFIG_DIR
    voice_overrides: dict[str, dict] = field(default_factory=dict)   # local.toml's [voices.<id>]

    @property
    def token_file(self) -> Path:
        return expand_path(self.auth["token_file"])

    @property
    def remote_token_file(self) -> Path:
        return expand_path(self.auth.get("remote_token_file", DEFAULT_REMOTE_TOKEN_FILE))

    @property
    def cache_dir(self) -> Path:
        return expand_path(self.cache["dir"])

    def model_for(self, voice: VoiceSpec) -> ModelSpec:
        return self.models[voice.model]


def voice_spec(vid: str, raw: dict, models: dict[str, ModelSpec], override: dict | None = None,
               defaults: dict | None = None) -> VoiceSpec:
    """A voice from its `[voices.<id>]` block. `defaults`: the texts an `instruct = "@name"` stands for."""
    raw = _deep_merge(dict(raw), override or {})
    if isinstance(raw.get("instruct"), str) and raw["instruct"].startswith("@"):
        raw["instruct"] = (defaults or {})[raw["instruct"][1:]]
    if "ref_audio" in raw:
        raw["ref_audio"] = expand_path(raw["ref_audio"])
    if "ref_text_file" in raw:
        raw["ref_text"] = expand_path(raw.pop("ref_text_file")).read_text().strip()
    if raw["model"] not in models:
        raise ValueError(f"voice {vid!r} names unknown model {raw['model']!r}")
    return VoiceSpec(id=vid, **raw)


def load_voices(config_dir: Path, models: dict[str, ModelSpec], overrides: dict[str, dict]) -> dict[str, VoiceSpec]:
    """voices.toml, then voices.local.toml (git-ignored): the voices made on this Mac (`lectern voices add`, or the
    Studio's Voices page). `overrides`: the fields local.toml changes."""
    vraw = _load_toml(config_dir / "voices.toml")
    local_voices = config_dir / "voices.local.toml"
    added = _load_toml(local_voices).get("voices", {}) if local_voices.exists() else {}
    if both := sorted(set(added) & set(vraw["voices"])):
        raise ValueError(f"voices in both voices.toml and voices.local.toml: {', '.join(both)}")
    return {vid: voice_spec(vid, raw, models, overrides.get(vid), vraw.get("defaults"))
            for vid, raw in {**vraw["voices"], **added}.items()}


def load_settings(config_dir: Path | None = None) -> Settings:
    cdir = config_dir or CONFIG_DIR
    main = _load_toml(cdir / "lectern.toml")
    local = cdir / "local.toml"
    if local.exists():
        main = _deep_merge(main, _load_toml(local))

    models: dict[str, ModelSpec] = {}
    model_overrides = main.get("models", {})  # local.toml: [models.<key>] pinned/preload/idle_unload_s
    for key, raw in _load_toml(cdir / "models.toml")["models"].items():
        raw = {**raw, **model_overrides.get(key, {})}
        if "path" in raw:
            raw["path"] = expand_path(raw["path"])
        models[key] = ModelSpec(key=key, **raw)

    overrides = main.get("voices", {})  # local.toml may override voice fields
    return Settings(
        server=main["server"],
        auth=main["auth"],
        runtime=main["runtime"],
        audio=main["audio"],
        cache=main["cache"],
        normalization=main["normalization"],
        models=models,
        voices=load_voices(cdir, models, overrides),
        studio={**STUDIO_DEFAULTS, **main.get("studio", {})},
        config_dir=cdir,
        voice_overrides=overrides,
    )
