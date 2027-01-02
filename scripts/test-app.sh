#!/bin/zsh
# The app's tests as GitHub runs them: scripts/test-app.sh [swift test options]. The same as `swift test --package-path
# apps/Lectern`, but when they take far longer than their minute it prints what the main thread, which most of them share,
# is doing: a run there once stood still for a quarter of an hour, and its log said only which tests waited.
set -uo pipefail
cd "$(dirname "$0")/.."
# Swift starts every test at once: on a slow Mac hundreds then wait for the main thread, and run out of the time they wait for.
export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=${LECTERN_TESTS_AT_ONCE:-4}
looks=(${=LECTERN_LOOK_AFTER:-180 120 300})   # seconds to the first look, then between two

swift build --build-tests --package-path apps/Lectern || exit
swift test --skip-build --package-path apps/Lectern "$@" &
tests=$!

seen="$(mktemp)"
trap 'rm -f "$seen"' EXIT
watch() {
  local seconds pid
  for seconds in $looks; do
    sleep $seconds
    pid=$(pgrep -P $tests swiftpm-testing) || continue
    sample $pid 2 -mayDie -file "$seen" >/dev/null 2>&1 || sudo -n sample $pid 2 -mayDie -file "$seen" >/dev/null 2>&1 || continue
    # The heaviest branch comes first at every step: down to where the lines step back.
    awk 'BEGIN { print "\nThe tests still run. Where their main thread was most in 2 s (samples, function):" }
         /Thread_/ { if (main) exit; main = /Main Thread|com\.apple\.main-thread/ }
         main && match($0, /[0-9]+ /) { if (RSTART <= step) exit; step = RSTART; print substr($0, RSTART, 200) }
         END { if (!step) print "(no main thread among the sample\047s " NR " lines)" }' "$seen"
  done
}
watch &
watcher=$!
stop() { pkill -P $watcher; kill $watcher $@; } 2>/dev/null
trap 'stop $tests; exit 130' INT TERM

wait $tests; code=$?
stop
exit $code
