#!/bin/zsh
# The whole service suite, in 4 pytest processes at once: scripts/test-service.sh [pytest options]
#   e.g. scripts/test-service.sh -m "not slow"; LECTERN_TEST_JOBS=8 for more processes.
# Every test file runs in exactly one of them. `uv run pytest -q` runs the same tests in one process.
set -uo pipefail
cd "$(dirname "$0")/.."
jobs_n="${LECTERN_TEST_JOBS:-4}"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

pids=()
trap 'kill $pids 2>/dev/null; exit 130' INT TERM

files=(tests/**/test_*.py(.OL))          # largest first, dealt out in turn
for ((i = 1; i <= jobs_n && i <= $#files; i++)); do
  share=()
  for ((f = i; f <= $#files; f += jobs_n)); do share+=("$files[f]"); done
  uv run --offline --extra dev pytest -q "$@" $share > "$out/$i" 2>&1 &
  pids+=($!)
done

failed=0
for i in {1..$#pids}; do
  wait $pids[i]; code=$?
  if ((code != 0 && code != 5)); then     # 5: none of its tests were selected
    failed=1
    cat "$out/$i"
  fi
done
tail -qn 1 "$out"/*
exit $failed
