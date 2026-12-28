"""LM Studio client for the enrichment step.

The Studio owns exactly one LM Studio instance, identified by `identifier`
(default "atts-enricher"); it never loads, unloads or reconfigures anything else.
Instances are loaded with a TTL so one orphaned by a crash frees itself.

Measured quirk (2026-12-03, qwen3.8-27b-mlx): thinking cannot be switched off, and with a
`json_schema` response format the JSON arrives in `message.reasoning_content` while
`content` is empty — so the answer is read from whichever field is filled.
"""

from __future__ import annotations

import json
import subprocess
import time
from pathlib import Path
from typing import Callable

import httpx
import psutil


class LLMError(Exception):
    def __init__(self, reason: str, message: str):
        super().__init__(message)
        self.reason = reason  # unreachable | missing_model | memory | bad_output | context | cancelled


def _available_gb() -> float:
    return psutil.virtual_memory().available / 1e9


class LMStudio:
    def __init__(self, base_url: str, model_key: str, identifier: str, context: int, ttl_s: int, *,
                 lms_path: Path | None = None, transport: httpx.BaseTransport | None = None,
                 run: Callable[..., subprocess.CompletedProcess] = subprocess.run, min_free_gb: float = 32.0,
                 available_gb: Callable[[], float] = _available_gb):
        self.base_url = base_url.rstrip("/")
        self.model_key = model_key
        self.identifier = identifier
        self.context = int(context)
        self.ttl_s = int(ttl_s)
        self.lms_path = Path(lms_path) if lms_path else Path.home() / ".lmstudio/bin/lms"
        self.transport = transport
        self.run = run
        self.min_free_gb = float(min_free_gb)
        self.available_gb = available_gb
        self.last_load_s: float | None = None

    @classmethod
    def from_settings(cls, studio: dict) -> "LMStudio":
        lms = studio.get("llm_lms_path")
        return cls(studio["llm_base_url"], studio["llm_model"], studio["llm_identifier"], studio["llm_context"],
                   studio["llm_ttl_s"], min_free_gb=float(studio.get("llm_min_free_gb", 32.0)),
                   lms_path=Path(lms).expanduser() if lms else None)

    def _client(self, timeout: float) -> httpx.Client:
        return httpx.Client(base_url=self.base_url, transport=self.transport, timeout=timeout)

    def _models(self) -> list[dict]:
        try:
            with self._client(3.0) as c:
                r = c.get("/api/v1/models")
                r.raise_for_status()
                return r.json().get("models", [])
        except (httpx.HTTPError, ValueError) as exc:
            raise LLMError("unreachable", f"LM Studio is not reachable at {self.base_url} ({exc}). "
                                          "Open LM Studio and enable its local server.") from exc

    def reachable(self) -> bool:
        try:
            self._models()
            return True
        except LLMError:
            return False

    def is_loaded(self) -> bool:
        for model in self._models():
            for inst in model.get("loaded_instances") or []:
                ident = inst if isinstance(inst, str) else (inst.get("id") or inst.get("identifier"))
                if ident == self.identifier:
                    return True
        return False

    def load(self) -> float:
        """Load our instance if it is not loaded; returns seconds spent."""
        models = self._models()
        if any(self.identifier == (i if isinstance(i, str) else i.get("id") or i.get("identifier"))
               for m in models for i in (m.get("loaded_instances") or [])):
            return 0.0
        if not any(m.get("key") == self.model_key or self.model_key in (m.get("variants") or []) for m in models):
            raise LLMError("missing_model", f"LM Studio has no model '{self.model_key}'. Download it in LM Studio, "
                                            "or choose another under Settings › Voice and quality › LLM for cues.")
        free = self.available_gb()
        if free < self.min_free_gb:
            raise LLMError("memory", f"Not enough free memory to load the LLM ({free:.0f} GB free, "
                                     f"{self.min_free_gb:.0f} GB needed). Close other apps or unload other models.")
        t0 = time.monotonic()
        cmd = [str(self.lms_path), "load", self.model_key, "--identifier", self.identifier,
               "--ttl", str(self.ttl_s), "-c", str(self.context), "-y"]
        try:
            proc = self.run(cmd, capture_output=True, text=True, timeout=600)
        except (OSError, subprocess.SubprocessError) as exc:
            raise LLMError("unreachable", f"Could not run LM Studio's CLI ({exc}).") from exc
        if proc.returncode != 0:
            tail = (proc.stderr or proc.stdout or "").strip().splitlines()[-1:] or ["unknown error"]
            raise LLMError("unreachable", f"LM Studio could not load {self.model_key}: {tail[0]}")
        self.last_load_s = time.monotonic() - t0
        return self.last_load_s

    def unload(self) -> bool:
        """Unload our instance; returns whether it was loaded. Never touches other instances."""
        try:
            if not self.is_loaded():
                return False
        except LLMError:
            pass  # status endpoint busy or down: still try to unload our instance
        try:
            r = self.run([str(self.lms_path), "unload", self.identifier], capture_output=True, text=True, timeout=120)
        except (OSError, subprocess.SubprocessError):
            return False
        return getattr(r, "returncode", 0) == 0

    def chat_json(self, system: str, user: str, schema: dict, *, max_tokens: int = 1500, temperature: float = 0.3,
                  timeout: float = 600) -> tuple[dict, dict]:
        body = {"model": self.identifier, "temperature": temperature, "max_tokens": max_tokens,
                "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}],
                "response_format": {"type": "json_schema",
                                    "json_schema": {"name": "edits", "strict": True, "schema": schema}}}
        try:
            with self._client(timeout) as c:
                r = c.post("/v1/chat/completions", json=body)
        except httpx.HTTPError as exc:
            raise LLMError("unreachable", f"LM Studio request failed ({exc}).") from exc
        if r.status_code >= 400:
            if r.status_code == 400 and "context length" in r.text.lower():
                raise LLMError("context", "The enrichment request exceeds the loaded model's context length.")
            raise LLMError("unreachable", f"LM Studio answered {r.status_code}: {r.text[:200]}")
        try:
            payload = r.json()
            message = payload["choices"][0]["message"]
            text = (message.get("content") or "").strip() or (message.get("reasoning_content") or "").strip()
            return json.loads(text), payload.get("usage") or {}
        except (ValueError, KeyError, IndexError, TypeError) as exc:
            raise LLMError("bad_output", f"The LLM did not return valid JSON ({exc}).") from exc
