import Foundation

/// The script the Original view injects into the EPUB's page, in a content world of its own (the
/// page's own JavaScript is off). It finds each paragraph Lectern read (`[data-pid]`), reads its
/// text the way ingest does (`_text_of` then `_norm`: skipped elements, `<br>` as a space, soft
/// hyphens and zero-width spaces dropped, whitespace runs collapsed, trimmed) and, when that
/// equals the paragraph's text, wraps each sentence (code-point offsets) in spans; otherwise the
/// whole element stands for the paragraph. It highlights the sentence being read, keeps it in
/// view while the page follows the voice, shows a ▶ beside the hovered sentence and posts clicks,
/// your own scrolling and the paragraph at the top back to the app (`reader` message handler).
/// What the pointer is on shows as long as you point, as in the app's text (`PointerRest`). Another size or width of the
/// text leaves the page at its place, and another colour doesn't move it at all.
enum ReaderPageScript {
    static let worldName = "lectern-reader"
    static let handlerName = "reader"

    static let source = #"""
    (() => {
      if (window.lectern) return;
      const SKIP = new Set(["img", "figure", "figcaption", "pre", "script", "style", "svg", "nav", "aside", "hr"]);
      const SKIP_CLASS = /pagenum|page-?number|caption|footnote|fnanchor|noteref|toc/i;
      // Python's str.isspace(), what ingest's \s matches.
      const SPACE = /^[\t\n\v\f\r\x1c-\x1f \x85\xa0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]$/;
      const DROPPED = new Set(["\u00ad", "\u200b"]);   // soft hyphen, zero-width space
      const post = (message) => { try { window.webkit.messageHandlers.reader.postMessage(message); } catch (e) {} };

      // One entry per code point of the element's normalized text, with the text node and the
      // UTF-16 range it came from (none for a <br>).
      function readText(root) {
        const raw = [];
        (function walk(node, isRoot) {
          if (node.nodeType === 3 || node.nodeType === 4) {
            const s = node.data;
            for (let i = 0; i < s.length;) {
              const cp = s.codePointAt(i), len = cp > 0xffff ? 2 : 1;
              raw.push({ ch: String.fromCodePoint(cp), node, off: i, len });
              i += len;
            }
            return;
          }
          if (node.nodeType !== 1) return;
          const tag = (node.localName || "").toLowerCase();
          if (!isRoot) {
            if (SKIP.has(tag) || SKIP_CLASS.test(node.getAttribute("class") || "")) return;
            if (tag === "sup" && node.querySelector("a")) return;
          }
          if (tag === "br") { raw.push({ ch: " ", node: null, off: 0, len: 0 }); return; }
          for (const child of node.childNodes) walk(child, false);
        })(root, true);
        const out = [];
        let space = null;
        for (const r of raw) {
          if (DROPPED.has(r.ch)) continue;
          if (SPACE.test(r.ch)) { if (!space) space = r; continue; }
          if (space) {
            if (out.length) out.push({ ch: " ", node: space.node, off: space.off, len: space.len });
            space = null;
          }
          out.push(r);
        }
        return out;
      }

      // Wraps each sentence's text in spans (several when it crosses inline markup); null when
      // the element's text isn't the paragraph's (the element then stands for all of it).
      function wrap(el, para) {
        const map = readText(el);
        if (map.map((r) => r.ch).join("") !== para.text || !para.sentences.length) {
          el.classList.add("lectern-p");
          return null;
        }
        const pieces = new Map();
        para.sentences.forEach(([a, b], k) => {
          for (let i = Math.max(0, a); i < Math.min(b, map.length); i++) {
            const r = map[i];
            if (!r.node) continue;
            let list = pieces.get(r.node);
            if (!list) pieces.set(r.node, (list = []));
            const last = list[list.length - 1];
            if (last && last.s === k) last.end = r.off + r.len;
            else list.push({ start: r.off, end: r.off + r.len, s: k });
          }
        });
        const spans = para.sentences.map(() => []);
        for (const [node, list] of pieces) {
          const s = node.data, frag = document.createDocumentFragment();
          let pos = 0;
          for (const p of list) {
            if (p.start > pos) frag.appendChild(document.createTextNode(s.slice(pos, p.start)));
            const span = document.createElement("span");
            span.className = "lectern-s";
            span.setAttribute("data-lectern-s", String(p.s));
            span.textContent = s.slice(p.start, p.end);
            frag.appendChild(span);
            spans[p.s].push(span);
            pos = p.end;
          }
          if (pos < s.length) frag.appendChild(document.createTextNode(s.slice(pos)));
          node.parentNode.replaceChild(frag, node);
        }
        return spans;
      }

      // px from the window's top. What ends above EDGE isn't on top any more; over what starts under NEAR there is more than a gap.
      const EDGE = 8, NEAR = 48;
      const paras = new Map();
      const marker = document.createElement("div");
      marker.id = "lectern-play";
      marker.setAttribute("aria-hidden", "true");
      const REST = 2000;   // ms, as PointerRest's
      let playable = false, following = true, still = false, playing = false, now = [], hover = [], hoverKey = null, markerHit = null;
      let pointer = null, isLetGo = false, isOnMarker = false, restTimer = null, frames = [];

      const byPid = (pid) => document.querySelector('[data-pid="' + CSS.escape(pid) + '"]');

      function setup(json) {
        const data = JSON.parse(json);
        playable = !!data.playable;
        document.documentElement.classList.toggle("lectern-playable", playable);
        for (const para of data.paragraphs) {
          if (paras.has(para.pid)) continue;
          const el = byPid(para.pid);
          if (el) paras.set(para.pid, { el, spans: wrap(el, para) });
        }
        if (!marker.isConnected && document.body) document.body.appendChild(marker);
      }

      function pieces(pid, s) {
        const p = paras.get(pid);
        if (!p) return [];
        if (!p.spans || s === null || s === undefined || !p.spans[s] || !p.spans[s].length) return [p.el];
        return p.spans[s];
      }

      function keepInView(list, glides) {
        const top = list[0].getBoundingClientRect().top, bottom = list[list.length - 1].getBoundingClientRect().bottom;
        const h = window.innerHeight;
        if (top < h * 0.12 || bottom > h * 0.82) go(window.scrollY + top - h * 0.3, glides);
      }

      // The scroll bar sends no events of its own, so while the page follows the voice every scroll is looked at: one that
      // neither the script asked for nor another layout made is yours, whatever you did it with. `own`: where the page is
      // by itself. `glide`: where it is still going, and how near it has come.
      let own = 0, glide = null, laidOut = null;
      // px a glide may end off its goal: WebKit cuts places to whole numbers, of the page's px and of the screen's, which are
      // larger than those in small text.
      const OFF = 4;

      const layoutNow = () => {
        const r = (document.body || document.documentElement).getBoundingClientRect();
        return [r.width, r.height, window.innerWidth, window.innerHeight].join();
      };

      function go(top, glides) {
        const to = Math.max(0, Math.min(top, document.documentElement.scrollHeight - window.innerHeight));
        if (document.hidden) glides = false;   // it would stop on the way
        window.scrollTo({ top: to, behavior: glides ? "smooth" : "instant" });
        if (glides) glide = { to, left: Math.abs(to - window.scrollY) };
        else stands();
      }

      // Where the page is now is where it belongs: another layout may have moved it, as a shorter page can't stay where it was.
      function settle() {
        own = window.scrollY;
        laidOut = layoutNow();
      }

      function stands() {
        glide = null;
        settle();
      }

      function isOwnScroll() {
        if (layoutNow() !== laidOut) { settle(); return true; }
        const y = window.scrollY;
        if (!glide) return Math.abs(y - own) < OFF;
        const to = glide.to, left = Math.abs(to - y);
        if (left < OFF) { stands(); own = to; return true; }
        if (left > glide.left + 1) return false;   // away from there, or past it
        glide.left = left;
        return true;
      }

      // Another size or width of the text moves every line. Before it, `holdPlace` remembers the one on top; after it,
      // `returnToPlace` goes back there, or to the voice while the page follows it. Until you scroll, the place stays the
      // one it was before the first of several changes.
      let place = null;

      function holdPlace() {
        if (place && Math.abs(window.scrollY - place.y) < 1) return;
        const el = window.scrollY > 0 ? placeElement() : null, r = el && el.getBoundingClientRect();
        place = r && { el, above: r.height ? Math.max(0, -r.top) / r.height : 0, under: Math.max(0, r.top) };
      }

      function returnToPlace() {
        if (following && now.length) {
          place = null;
          keepInView(now, false);
        } else if (place && place.el.isConnected) {
          const r = place.el.getBoundingClientRect();
          go(window.scrollY + r.top + r.height * place.above - place.under, false);
          place.y = window.scrollY;
        }
        if (!glide) stands();
      }

      // What the place is measured by: the paragraph on top, or what is over it when that isn't read, like a row of a table
      // or a code listing, which can be many windows long.
      function placeElement() {
        const el = topElement();
        return el && el.getBoundingClientRect().top < NEAR ? el : unread(document.body) || el;
      }

      // The innermost element at the window's top, in a stretch of the page without paragraphs that were read.
      function unread(root) {
        for (const e of root.children) {
          if (e === marker || e.localName === "lectern-frame") continue;
          const r = e.getBoundingClientRect();
          if (r.height > 0 && (r.bottom <= EDGE || r.top >= NEAR)) continue;
          const inner = unread(e);   // also of one without a height of its own: what floats in it has one
          if (inner) return inner;
          if (r.height > 0 && !e.querySelector("[data-pid]")) return e;
        }
        return null;
      }

      // The lines of some elements' text: the pieces of a line in one, whatever markup they are in.
      function lines(list) {
        const lines = [];
        for (const r of list.flatMap((e) => [...e.getClientRects()])) {
          if (r.width < 0.5) continue;   // the space a line ends with
          const last = lines[lines.length - 1], h = r.bottom - r.top;
          if (last) {
            const both = Math.min(last.bottom, r.bottom) - Math.max(last.top, r.top), [low, high] = [h, last.tall].sort((a, b) => a - b);
            // A raised figure is on the line, also after a lowered one; a first letter two lines high isn't.
            if (both > low / 2 && high <= low * 2) {
              last.left = Math.min(last.left, r.left); last.right = Math.max(last.right, r.right);
              last.top = Math.min(last.top, r.top); last.bottom = Math.max(last.bottom, r.bottom);
              last.tall = Math.max(last.tall, h);
              continue;
            }
          }
          lines.push({ left: r.left, right: r.right, top: r.top, bottom: r.bottom, tall: h });   // tall: its tallest piece
        }
        return lines;
      }

      // Gives the sentence read its style, and says where its own text is light, as in a dark box of the book's.
      function mark() {
        for (const e of now) e.classList.remove("lectern-now", "lectern-on-dark");
        const isLight = now.map((e) => {
          const [r, g, b] = (getComputedStyle(e).color.match(/^rgba?\(([^)]*)/) || ["", "0,0,0"])[1].split(",").map(Number);
          return 0.3 * r + 0.59 * g + 0.11 * b > 128;
        });
        now.forEach((e, i) => { e.classList.add("lectern-now"); e.classList.toggle("lectern-on-dark", isLight[i]); });
      }

      // A frame around each line of the sentence read, which only the Box style shows. Over the page and not in the
      // text: a frame of the pieces' own would go around each word in italics.
      function drawFrames() {
        if (!document.body) return;
        for (const e of frames) document.body.removeChild(e);
        const origin = document.body.getBoundingClientRect();
        frames = lines(now).map((line) => {
          const e = document.createElement("lectern-frame");
          e.classList.toggle("lectern-on-dark", now[0].classList.contains("lectern-on-dark"));
          e.setAttribute("aria-hidden", "true");
          e.style.left = (line.left - origin.left - 2) + "px";
          e.style.top = (line.top - origin.top - 1.5) + "px";
          e.style.width = (line.right - line.left + 4) + "px";
          e.style.height = (line.bottom - line.top + 3) + "px";
          document.body.appendChild(e);
          return e;
        });
      }

      // spotlight: the page's style dims the rest of it, as long as the sentence read is on it. reads: the voice reads now.
      // stays: Reduce Motion is on, so the page goes to the voice at once. again: you went back to the voice. Without it a page
      // you have scrolled stays where it is: the app hasn't heard of that yet.
      function highlight(pid, s, follow, spotlight, reads, stays, again) {
        const before = now, goes = again || (reads && !playing);
        if (again) stands();
        following = follow && (following || !!again);
        still = !!stays;
        playing = !!reads;
        for (const e of now) e.classList.remove("lectern-now", "lectern-on-dark");
        now = pid ? pieces(pid, s) : [];
        mark();
        document.body.classList.toggle("lectern-spotlight", !!spotlight && now.length > 0);
        drawFrames();
        awaitRest();
        const isSame = now.length === before.length && now.every((e, i) => e === before[i]);
        if (following && now.length && (goes || !isSame)) keepInView(now, !still);   // another highlight moves nothing
      }

      function setStyle(css) {
        const lines = () => {
          const el = topElement() || document.body, r = el.getBoundingClientRect();
          return [layoutNow(), r.top, r.height].join();
        };
        const before = lines();
        holdPlace();
        let style = document.getElementById("lectern-style");
        if (!style) {
          style = document.createElement("style");
          style.id = "lectern-style";
          (document.head || document.documentElement).appendChild(style);
        }
        style.textContent = css;
        mark();
        if (lines() !== before) returnToPlace();   // another colour moves nothing
        drawFrames();
      }

      function scrollToParagraph(pid) {
        const el = byPid(pid);
        if (el) el.scrollIntoView({ block: "start", behavior: "instant" });
        stands();
      }

      function topElement() {
        return [...document.querySelectorAll("[data-pid]")].find((el) => el.getBoundingClientRect().bottom > EDGE) || null;
      }

      function topParagraph() {
        const el = topElement();
        return el && el.getAttribute("data-pid");
      }

      // What a pointer is on: a sentence of a paragraph Lectern read (s null: a whole element).
      function sentenceAt(target) {
        if (!playable || !(target instanceof Element) || target.closest("a[href]")) return null;
        const el = target.closest("[data-pid]");
        const pid = el && el.getAttribute("data-pid");
        if (!pid || !paras.has(pid)) return null;
        const span = target.closest(".lectern-s");
        if (span) return { pid, s: Number(span.getAttribute("data-lectern-s")) };
        return paras.get(pid).spans ? null : { pid, s: null };
      }

      function setHover(hit) {
        const key = hit ? hit.pid + "#" + hit.s : null;
        if (key === hoverKey) return;
        hoverKey = key;
        for (const e of hover) e.classList.remove("lectern-hover");
        hover = hit ? pieces(hit.pid, hit.s) : [];
        for (const e of hover) e.classList.add("lectern-hover");
        markerHit = hit;
        if (!hit || !hover.length) { marker.style.display = "none"; return; }
        const para = paras.get(hit.pid).el.getBoundingClientRect();
        const first = hover[0].getClientRects()[0] || hover[0].getBoundingClientRect();
        const origin = document.body.getBoundingClientRect();
        marker.style.left = (para.left - origin.left - 30) + "px";
        marker.style.top = (first.top - origin.top + first.height / 2 - 10) + "px";
        marker.style.display = "block";
      }

      // What the pointer is on is let go by a click that starts the voice, and when the pointer has rested while the voice
      // reads: a sentence left lit would look like the one that is read. The next movement brings it back. On the ▶, which is
      // there to be clicked, it may rest.
      function letGo() {
        isLetGo = true;
        setHover(null);
      }

      function awaitRest() {
        if (!playing || !hover.length || isOnMarker) { clearTimeout(restTimer); restTimer = null; return; }
        if (restTimer === null) restTimer = setTimeout(() => { restTimer = null; letGo(); }, REST);
      }

      function pointed(e) {
        const place = e.screenX + "," + e.screenY;   // the page also says so when it scrolls under the pointer
        if (place !== pointer) {
          pointer = place;
          isLetGo = false;
          clearTimeout(restTimer);
          restTimer = null;
        }
        isOnMarker = e.target === marker;
        if (!isLetGo) point(e);
        awaitRest();
      }

      function point(e) {
        if (e.target === marker) return;
        const hit = sentenceAt(e.target);
        if (hit) { setHover(hit); return; }
        if (markerHit) {   // the margin beside the hovered sentence's paragraph keeps it (the ▶ is there)
          const r = paras.get(markerHit.pid).el.getBoundingClientRect();
          if (e.clientX < r.left && e.clientY >= r.top - 4 && e.clientY <= r.bottom + 4) return;
        }
        setHover(null);
      }
      for (const type of ["mouseover", "mousemove"]) document.addEventListener(type, pointed);
      document.documentElement.addEventListener("mouseleave", () => { isOnMarker = false; setHover(null); awaitRest(); });
      document.addEventListener("click", (e) => {
        const hit = e.target === marker ? markerHit : sentenceAt(e.target);
        if (!hit || String(window.getSelection() || "").length) return;
        e.preventDefault();
        post({ type: "play", pid: hit.pid, s: hit.s });
        letGo();
      }, true);
      // The lines move with the page's width and zoom, and when something above them gets another size, like a late picture.
      // Late news of a size the page has already says nothing of where it is: you may have scrolled since.
      const relaid = () => {
        if (layoutNow() !== laidOut) settle();
        drawFrames();
      };
      addEventListener("resize", relaid);
      document.addEventListener("load", relaid, true);
      if (document.body) new ResizeObserver(relaid).observe(document.body);

      const scrolled = () => {
        if (!following) return;
        following = false;
        glide = null;   // hidden and shown again, the page would still go there
        post({ type: "scrolled" });
      };
      addEventListener("wheel", scrolled, { passive: true });
      addEventListener("keydown", (e) => {
        if (["ArrowUp", "ArrowDown", "PageUp", "PageDown", "Home", "End", " "].includes(e.key)) scrolled();
      });
      document.addEventListener("visibilitychange", () => { if (glide) go(glide.to, false); });
      let topTimer = null;
      addEventListener("scroll", () => {
        if (following && !isOwnScroll()) scrolled();
        if (topTimer) return;
        topTimer = setTimeout(() => {
          topTimer = null;
          const pid = topParagraph();
          if (pid) post({ type: "top", pid });
        }, 300);
      }, { passive: true });

      const textOf = (el) => readText(el).map((r) => r.ch).join("");
      window.lectern = { setup, highlight, setStyle, holdPlace, returnToPlace, scrollToParagraph, topParagraph, textOf };
    })();
    """#
}
