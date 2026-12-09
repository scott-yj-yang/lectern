from lectern.gpu import GPUSampler, parse_utilization

IOREG = (b'+-o AGXAcceleratorG15X  <class AGXAcceleratorG15X>\n'
         b'  | "PerformanceStatistics" = {"Device Utilization %"=12,"Renderer Utilization %"=3}\n'
         b'+-o AGXAccelerator2  <class AGX>\n  | "PerformanceStatistics" = {"Device Utilization %"=87}\n')


def test_parse_utilization_reads_the_busiest_accelerator():
    assert parse_utilization(IOREG) == 87.0 and parse_utilization(b"nothing here") is None
    assert parse_utilization(b'"Device Utilization %"=250') == 100.0


def test_sampler_reads_at_most_every_five_seconds_without_forking():
    calls, now = [], [0.0]

    class R:
        stdout = IOREG

    sampler = GPUSampler(run=lambda *a, **k: calls.append((a, k)) or R(), clock=lambda: now[0])
    assert calls == []                                                  # nothing runs until asked
    assert sampler.percent() == 87.0
    now[0] = 4.9
    sampler.percent()
    assert len(calls) == 1 and calls[0][1]["close_fds"] is False
    now[0] = 5.1
    sampler.percent()
    assert len(calls) == 2


def test_sampler_survives_a_failing_ioreg():
    def boom(*a, **k):
        raise OSError("no ioreg")

    assert GPUSampler(run=boom).percent() is None
