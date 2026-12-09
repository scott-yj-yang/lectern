"""The names Lectern had before the rename: Academic TTS, academic-tts, academic_tts, atts.

They live here, in one file that scripts/rename_to_lectern.py leaves alone, for two jobs:
compatibility (clients and habits that still use an old name keep working) and the migration of
an installed Mac (`lectern migrate`, which needs to find the old layout). Paths are relative to
$HOME so tests can point them at a fake home.
"""

from __future__ import annotations

PRODUCT = "Academic TTS"

# ---- still accepted -----------------------------------------------------------------------------

# The OpenAI model id OpenReader is configured with on Scott's Macs. /v1/models lists it after the
# current id and /v1/audio/speech accepts it, so nobody has to edit Zotero's settings.
MODEL_ALIASES = ("academic-tts",)
# `atts` stays a console script of the lectern CLI (pyproject.toml) and ~/.local/bin/atts keeps working.
COMMAND = "atts"
# ATTS_CONFIG_DIR, ATTS_LOG_DIR, ATTS_ALLOW_NONLOCAL: read when the LECTERN_* name is not set.
ENV_PREFIX = "ATTS_"

# ---- the installed layout before the rename (for `lectern migrate`) -----------------------------

DATA_DIR = "Library/Application Support/academic-tts"      # token, studio/, models/ (8-bit Drama 3)
LOG_DIR = "Library/Logs/academic-tts"
LOG_FILE = "academic-tts.log"                                # + rotations academic-tts.log.1 … .5
CACHE_DIR = "Library/Caches/academic-tts"                    # audio cache, OpenReader source
LAUNCHD_PREFIX = "local.academic-tts."
LAUNCHD_LABELS = ("local.academic-tts.gateway", "local.academic-tts.menubar")
APP = "Applications/Academic TTS.app"
APP_EXECUTABLE = "Contents/MacOS/AcademicTTS"
DEFAULTS_DOMAIN = "local.academic-tts.app"
# Copies of the venv's python the old agents ran (relative to the project).
LAUNCHERS = (".venv/bin/academic-tts", ".venv/bin/academic-tts-menu")
