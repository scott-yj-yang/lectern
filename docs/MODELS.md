# Models: choice, provenance, licensing

All weights are pinned to exact revisions in `config/models.toml` and loaded from the local
cache only. Measurements are in [results/BENCHMARKS.md](../results/BENCHMARKS.md).

## Qwen3-TTS 1.7B (Apache-2.0) — evaluated, then removed
Deployed and benchmarked first (CustomVoice BF16 `mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-bf16`
@ `52f4770`, voices Ryan and Aiden with an academic-narration instruction). It was faster than
Drama 3 (RTF 0.275; no stalls at 2×), but by ear Drama 3 was clearly better, so on 2026-11-30
the three Qwen3-TTS checkpoints (CustomVoice, Base, VoiceDesign; 12.2 GB) were deleted with
`hf cache rm` and their voices removed from the config. The engine code stays.

What the variants offered for this use case:
* *CustomVoice*: 9 preset speakers (English: Ryan, Aiden) + a style instruction; consistent identity.
* *Base*: cloning from a reference clip (a persistent custom voice), no instruction, extra prefill.
* *VoiceDesign*: a new voice from a description **per request**, so speaker identity drifts across
  independent sentence requests — unsuitable for reading, but it designed the narrator reference.

No newer open-weight Qwen TTS exists as of 2026-11-30 (Qwen-Audio 3.x TTS is hosted-only).

To bring Qwen back: `uv run hf download mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-bf16 --revision 52f4770fd9726457eae3d3b6aa92047a25a10776`,
then re-add from git history the `[models.qwen-customvoice]` block (engine `qwen`, variant
`customvoice`) and voices such as
```toml
[voices.qwen-ryan]
model = "qwen-customvoice"
label = "Qwen3 · Ryan (academic)"
speaker = "ryan"
language = "english"
instruct = "Calm, articulate, professional academic audiobook narration. Steady, moderate pace; clear enunciation of technical terms; neutral, warm tone without dramatic emotion."
```

## Fish Audio Drama 3 (Fish Audio Community License v1.0)
| Variant | Source | Notes |
|---|---|---|
| **BF16** (`drama3-narrator`) | `mlx-community/fish-audio-drama-3-bf16` @ `8c5496f` | Converted from `fishaudio/drama-3` @ **`78e5ab7`** (2026-10-29), which is the current head of the official repo. Routed experts dequantized from the official block-FP8 to BF16 (not an original full-precision training checkpoint); all other weights BF16 as released. 72.4 GB on disk. |
| **8-bit experts** (`drama3-narrator-int8`) | built locally from `fishaudio/drama-3` @ `78e5ab7` with mlx-audio's converter (`--expert-bits 8 --dense-bits 0 --tower-bits 0`) | Same recipe as `mlx-community/fish-audio-drama-3-8bit`, but that repo was published on 2026-10-15 from the **first** release and was never reconverted, so it was not used. Codec and tokenizer are byte-identical (SHA-256) to the BF16 conversion. 42 GB. |

35B-parameter MoE (3B active per token), 44.1 kHz codec, 10 codebooks. Speaker identity comes
from a reference clip + exact transcript; mlx-audio caches the encoded reference and its
prefilled prefix, so every sentence request reuses the same conditioning. Sampling uses
mlx-audio's defaults (SGLang-Omni's: temperature 1.0, top-p 0.9, no top-k on the main token).
Delivery cues would go inline (`[whispers]`); none are used, so narration stays neutral.

**Why the 8-bit variant exists:** BF16 generates at RTF ≈ 0.58 on this M4 Max (keeps up to ≈ 1.7×);
the 8-bit build runs at ≈ 0.52 (≈ 1.9–2×) and uses 30 GB less. BF16 is the default; both load on demand.

### Reference voice
`voices/narrator.wav` is a *synthetic* voice designed with Qwen3-TTS VoiceDesign reading an
original passage (transcript verified by Whisper, WER 0) — no real person's voice, no
downloaded recordings. See `voices/README.md` to use your own voice instead.

### License review (Fish Audio Community License v1.0, Oct 13 2026)
The official repo's metadata says "fish-audio-research-license" with a link to a non-existent
`LICENSE.md`; the actual `LICENSE` file in both the official and the MLX repos is the
**Fish Audio Community License v1.0** (identical bytes). Relevant terms for this deployment:
* §II grants a free license for **Research** and **Non-Commercial** purposes (personal use is
  explicitly non-commercial). Reading papers for your own research on your own hardware fits.
* §III(c): offering the model to **third parties** as a service is not licensed — hence the
  token + tailnet-identity allowlist (another user's device is in your tailnet).
* §IV(b): no imitation of an identifiable person without consent — hence the synthetic
  reference. No use of outputs to train other speech models. Do not strip watermarks
  (MP3 encoding is explicitly allowed as ordinary format conversion).
* §IV(a): "Built with Fish Audio." attribution applies if you distribute or make available
  something that uses it; the README carries it. The local 8-bit conversion has a NOTICE file.
* If you used it for an organisation's internal operations it could count as a "Commercial
  Purpose" (§III), where the revenue threshold applies to the organisation. Not legal advice.

## Benchmark-only models
`mlx-community/whisper-large-v3-turbo-asr-fp16` @ `624c19c` for ASR-based checks. The
official FP8 `fishaudio/drama-3` (41.5 GB) remains in the Hugging Face cache as the source of
the 8-bit conversion; it is not loaded by the service and can be deleted
(`rm -rf ~/.cache/huggingface/hub/models--fishaudio--drama-3`) if you do not plan to reconvert.
