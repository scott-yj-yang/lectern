#!/bin/zsh
# The whole service suite, in 4 pytest processes at once: scripts/test-service.sh [pytest options]
#   e.g. scripts/test-service.sh -m "not slow"; LECTERN_TEST_JOBS=8 for more processes.
# Every test file runs in exactly one of them. `uv run pytest -q` runs the same tests in one process.
# Exits 1 when a test failed, 4 when it can't be run like that, 5 when no test was selected, as pytest does. It keeps no
# list of the failed tests, as each process would write its own over the others': --lf, here or with pytest after it,
# runs every test.
set -uo pipefail
cd "$(dirname "$0")/.."
jobs_n="${LECTERN_TEST_JOBS:-4}"
if [[ "$jobs_n" != <1-> ]]; then
  echo "LECTERN_TEST_JOBS is $jobs_n: it takes a whole number, 1 or more" >&2
  exit 4
fi
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

pids=()
trap 'kill $pids 2>/dev/null; exit 130' INT TERM

rm -f .pytest_cache/v/cache/lastfailed   # an earlier run's: --lf would leave out what fails in this one
files=(tests/**/test_*.py(.OL))          # largest first, dealt out in turn
for ((i = 1; i <= jobs_n && i <= $#files; i++)); do
  share=()
  for ((f = i; f <= $#files; f += jobs_n)); do share+=("$files[f]"); done
  uv run --offline --extra dev pytest -q -p no:lfplugin "$@" $share > "$out/$i" 2>&1 &
  pids+=($!)
done

failed=0 empty=0
for i in {1..$#pids}; do
  wait $pids[i]; code=$?
  if ((code == 5)); then                  # none of its tests were selected
    ((empty += 1))
  elif ((code != 0)); then
    failed=1
    cat "$out/$i"
  fi
done
tail -qn 1 "$out"/*
if ((empty == $#pids)); then
  echo "no test was selected" >&2
  exit 5
fi
exit $failed
