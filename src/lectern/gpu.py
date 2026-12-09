"""GPU utilisation for the app on another Mac (the app on the Studio reads IOKit itself).

Sampled lazily: nothing runs until a remote caller asks, and a reading is reused for `interval` seconds.
`close_fds=False` lets CPython start `ioreg` with posix_spawn instead of fork+exec of a service holding
~100 GB of model memory. Cost is unmeasured (hypothesis: negligible; test: bench/priority_test.py with and
without a remote app connected).
"""

from __future__ import annotations

import re
import subprocess
import time

IOREG_ARGS = ["/usr/sbin/ioreg", "-r", "-d", "1", "-c", "IOAccelerator"]
_UTILIZATION = re.compile(rb'"Device Utilization %"\s*=\s*(\d+(?:\.\d+)?)')


def parse_utilization(output: bytes) -> float | None:
    """The busiest accelerator's "Device Utilization %", clamped to 0..100; None when there is none."""
    values = [float(m) for m in _UTILIZATION.findall(output or b"")]
    return min(100.0, max(0.0, max(values))) if values else None


class GPUSampler:
    def __init__(self, run=subprocess.run, interval: float = 2.0, clock=time.monotonic):
        self._run, self._interval, self._clock = run, interval, clock
        self._at: float | None = None
        self._value: float | None = None

    def percent(self) -> float | None:
        now = self._clock()
        if self._at is not None and now - self._at < self._interval:
            return self._value
        self._at = now
        try:
            result = self._run(IOREG_ARGS, capture_output=True, timeout=5, close_fds=False)
            self._value = parse_utilization(result.stdout)
        except (OSError, subprocess.SubprocessError):
            self._value = None
        return self._value
