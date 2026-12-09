"""What searching a whole book in the passage picker costs when the app loads every section's text
(`GET /studio/books/{id}/sections/{sid}`, sentences included) and searches it itself: the service's
answer for each section over real HTTP on 127.0.0.1, one after another and four at a time, and the
bytes sent. The app's own part (decoding the JSON, folding the text, finding a phrase) is measured by
the Swift test `PassagePickerTests.searchingABookTheSizeOfTheYosemiteIsQuick` on a book of the same size.

    .venv/bin/python bench/picker_search.py                       # a synthetic book the size of The Yosemite
    .venv/bin/python bench/picker_search.py --book ~/Library/Application\\ Support/lectern/studio/books/<id>/book.json

The service runs here, in this process, on a free port, with only the Studio router and a throwaway
copy of the book in a temporary store: the installed service and its data are never touched. Prints
and writes numbers only (sections, paragraphs, words, bytes, milliseconds), never the book's text:
results/picker-search-YYYYMMDD-HHMM/summary.json.

Decision rule (docs/superpowers/specs/2026-12-08-passage-picker-design.md): the app loads and searches
the sections itself if opening the picker's search costs well under a second on a real-size book;
otherwise a small local-only search endpoint.
"""

from __future__ import annotations

import argparse
import json
import random
import shutil
import socket
import statistics
import tempfile
import threading
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from lectern.config import PROJECT_ROOT
from lectern.studio.store import Store
from lectern.studio.textmodel import Book, Paragraph, Section

WORDS = ("the valley snow granite river light forest cliff water fall meadow storm wind pine glacier summit "
         "dome rock stream ice cloud morning evening sun shadow trail mountain spring flower bird tree deep "
         "high wide long slow bright white grey silent sudden great small cold warm over under through "
         "across along above beyond into from with and but while where when as if though so yet "
         "I we they he it its our their was were is are had has have seemed came went stood fell rose "
         "ran grew lay saw heard found made took gave seen walked climbed watched").split()


def synthetic_book(sections: int = 21, words: int = 75_000, seed: int = 7) -> Book:
    """A book of plain prose with The Yosemite's shape: 21 sections, ~22-word sentences, paragraphs of
    60-320 words, a subheading every dozen paragraphs."""
    rng = random.Random(seed)
    per_section = words // sections
    out = []
    for si in range(sections):
        paras, count, n = [], 0, 0
        while count < per_section:
            if n and n % 12 == 0:
                paras.append(Paragraph(f"s{si + 1:02d}.p{len(paras) + 1:03d}", "subheading", f"Part {n // 12}"))
            target = rng.randint(60, 320)
            sentences, w = [], 0
            while w < target:
                k = max(6, int(rng.gauss(22, 8)))
                s = " ".join(rng.choice(WORDS) for _ in range(k))
                sentences.append(s[0].upper() + s[1:] + rng.choice(".....!?"))
                w += k
            paras.append(Paragraph(f"s{si + 1:02d}.p{len(paras) + 1:03d}", "text", " ".join(sentences)))
            count += w
            n += 1
        out.append(Section(f"s{si + 1:02d}", si + 1, f"Chapter {si + 1}", f"Section {si + 1}", "chapter", True, None,
                           paras))
    return Book("b_synthetic", "Synthetic", "Nobody", "en", "epub", "0" * 64, out)


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def serve(store: Store, port: int):
    """Only the Studio router, over a services object that has nothing but the store (the section
    route reads nothing else); no auth (nothing here is real)."""
    import uvicorn
    from fastapi import FastAPI, HTTPException

    from lectern.studio.api import build_router
    from lectern.studio.pipelines import StudioServices

    services = StudioServices(store=store, runtime=None, settings=type("S", (), {"studio": {}})(), llm=None,
                              checker=None)

    def api_error(status, message, **_kw):
        return HTTPException(status, message)

    app = FastAPI()
    app.include_router(build_router(services, lambda: None, api_error, time.time()))
    server = uvicorn.Server(uvicorn.Config(app, host="127.0.0.1", port=port, log_level="warning"))
    thread = threading.Thread(target=server.run, daemon=True)
    thread.start()
    while not server.started:
        time.sleep(0.01)
    return server, thread


def fetch(url: str) -> tuple[float, int]:
    t0 = time.perf_counter()
    with urllib.request.urlopen(url) as r:
        body = r.read()
    json.loads(body)
    return (time.perf_counter() - t0) * 1000, len(body)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--book", type=Path, help="a book.json to measure (read only; a temporary copy is served)")
    ap.add_argument("--repeat", type=int, default=5)
    args = ap.parse_args()

    tmp = Path(tempfile.mkdtemp(prefix="picker-search-"))
    try:
        store = Store(tmp / "studio")
        if args.book:
            book = Book.from_json(json.loads(args.book.read_text()))
            label = "book.json given"
        else:
            book = synthetic_book()
            label = "synthetic"
        store.save_book(book, {"status": "new"})
        size = store.path(f"books/{book.id}/book.json").stat().st_size
        port = free_port()
        server, thread = serve(store, port)
        base = f"http://127.0.0.1:{port}/studio/books/{book.id}/sections/"
        urls = [base + s.id for s in book.sections]
        fetch(urls[0])                                      # warm up imports and the first parse
        sequential, parallel, per_section = [], [], []
        total_bytes = 0
        for _ in range(args.repeat):
            t0 = time.perf_counter()
            results = [fetch(u) for u in urls]
            sequential.append((time.perf_counter() - t0) * 1000)
            per_section += [ms for ms, _ in results]
            total_bytes = sum(n for _, n in results)
            t0 = time.perf_counter()
            with ThreadPoolExecutor(4) as pool:
                list(pool.map(fetch, urls))
            parallel.append((time.perf_counter() - t0) * 1000)
        server.should_exit = True
        thread.join(5)

        paragraphs = sum(len(s.paragraphs) for s in book.sections)
        words = sum(p.words for s in book.sections for p in s.paragraphs)
        sentences = sum(len(p.sentence_spans) for s in book.sections for p in s.paragraphs)
        summary = {
            "book": label, "sections": len(book.sections), "paragraphs": paragraphs, "words": words,
            "sentences": sentences, "book_json_bytes": size, "response_bytes_total": total_bytes,
            "repeat": args.repeat,
            "all_sections_sequential_ms": {"median": round(statistics.median(sequential), 1), "max": round(max(sequential), 1)},
            "all_sections_4_parallel_ms": {"median": round(statistics.median(parallel), 1), "max": round(max(parallel), 1)},
            "one_section_ms": {"median": round(statistics.median(per_section), 2), "max": round(max(per_section), 2)},
        }
        out = PROJECT_ROOT / "results" / time.strftime("picker-search-%Y%m%d-%H%M")
        out.mkdir(parents=True, exist_ok=True)
        name = "summary.json" if not args.book else "summary-book.json"
        (out / name).write_text(json.dumps(summary, indent=2) + "\n")
        print(json.dumps(summary, indent=2))
        print(f"wrote {out / name}")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
