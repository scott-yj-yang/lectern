"""Fixtures for Audiobook Studio tests: tiny EPUBs written on the fly."""

from __future__ import annotations

import zipfile
from pathlib import Path

import pytest

YOSEMITE = Path.home() / "Developer/books/The Yosemite - John Muir.epub"

CONTAINER = """<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"""


def make_epub(tmp_path: Path, chapters: list[tuple[str, list[str]]], *, nav: bool = True, encrypted: bool = False,
              title: str = "Test Book", author: str = "A. Writer", name: str = "book.epub",
              xml_decl: str = '<?xml version="1.0"?>') -> Path:
    """chapters: (heading html or "" for none, [paragraph texts]). xml_decl="" writes chapters with no
    XML declaration (so no stated encoding), as some publishers' EPUBs do."""
    path = tmp_path / name
    items, refs, navlis = [], [], []
    with zipfile.ZipFile(path, "w") as z:
        z.writestr("mimetype", "application/epub+zip")
        z.writestr("META-INF/container.xml", CONTAINER)
        for i, (heading, paras) in enumerate(chapters, 1):
            body = (f"<h2>{heading}</h2>" if heading else "") + "".join(f"<p>{p}</p>" for p in paras)
            z.writestr(f"OEBPS/ch{i}.xhtml", f'{xml_decl}<html xmlns="http://www.w3.org/1999/xhtml"><head><title>x</title></head><body>{body}</body></html>')
            items.append(f'<item id="c{i}" href="ch{i}.xhtml" media-type="application/xhtml+xml"/>')
            refs.append(f'<itemref idref="c{i}"/>')
            navlis.append(f'<li><a href="ch{i}.xhtml">Nav Title {i}</a></li>')
        if nav:
            z.writestr("OEBPS/nav.xhtml", '<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body>'
                       f'<nav epub:type="toc"><ol>{"".join(navlis)}</ol></nav></body></html>')
            items.append('<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>')
        if encrypted:
            z.writestr("META-INF/encryption.xml", '<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" '
                       'xmlns:enc="http://www.w3.org/2001/04/xmlenc#"><enc:EncryptedData><enc:CipherData>'
                       '<enc:CipherReference URI="OEBPS/ch1.xhtml"/></enc:CipherData></enc:EncryptedData></encryption>')
        z.writestr("OEBPS/content.opf", f'''<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
 <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title><dc:creator>{author}</dc:creator><dc:language>en</dc:language></metadata>
 <manifest>{"".join(items)}</manifest><spine>{"".join(refs)}</spine></package>''')
    return path


def make_epub_folder(tmp_path: Path, chapters: list[tuple[str, list[str]]], *, name: str = "Folder Book.epub", **kw) -> Path:
    """An unpacked EPUB, the way Apple Books keeps the books in its library: a folder named `*.epub`."""
    packed = make_epub(tmp_path, chapters, name="_packed_for_folder.epub", **kw)
    folder = tmp_path / name
    with zipfile.ZipFile(packed) as z:
        z.extractall(folder)
    packed.unlink()
    return folder


@pytest.fixture
def epub_factory(tmp_path):
    return lambda chapters, **kw: make_epub(tmp_path, chapters, **kw)


@pytest.fixture
def store(tmp_path):
    from lectern.studio.store import Store
    return Store(tmp_path / "studio")
