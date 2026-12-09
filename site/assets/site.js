// Lectern docs site: the silent read-along in the hero, copy buttons, the docs menu on phones.
// No dependencies. Everything here is an enhancement: the pages read fine without it.

(function readAlong() {
  const text = document.querySelector("[data-readalong]");
  const player = document.querySelector("[data-player]");
  if (!text || !player) return;

  const toggle = player.querySelector(".player__toggle");
  const fill = player.querySelector(".player__fill");
  const elapsedEl = player.querySelector("[data-elapsed]");
  const leftEl = player.querySelector("[data-left]");
  const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)");

  // Split the paragraph into sentences and words, keeping its text exactly as written.
  const raw = text.textContent.replace(/\s+/g, " ").trim();
  const sentences = raw.match(/[^.!?]+[.!?]+(?=\s|$)/g) || [raw];
  const words = [];
  text.textContent = "";
  sentences.forEach((sentence, si) => {
    const sEl = document.createElement("span");
    sEl.className = "s";
    const parts = sentence.trim().split(" ");
    parts.forEach((part, wi) => {
      const wEl = document.createElement("span");
      wEl.className = "w";
      wEl.textContent = part;
      sEl.append(wEl);
      if (wi < parts.length - 1) sEl.append(" ");
      words.push({ el: wEl, sentence: sEl, ms: duration(part) });
    });
    text.append(sEl);
    if (si < sentences.length - 1) text.append(" ");
  });

  // A narrator's pace: longer words take longer, and punctuation is a pause.
  function duration(word) {
    const letters = word.replace(/[^\p{L}\p{N}]/gu, "").length;
    let ms = 140 + 36 * Math.min(letters, 12);
    if (/[,;:]$/.test(word)) ms += 230;
    if (/[.!?]$/.test(word)) ms += 560;
    return ms;
  }

  let start = 0;
  words.forEach((w) => { w.start = start; start += w.ms; });
  const total = start;

  let t = 0;
  let playing = false;
  let last = 0;
  let current = -1;
  let frame = 0;

  function clock(ms) {
    const s = Math.round(ms / 1000);
    return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0");
  }

  function show(index) {
    if (index === current) return;
    const prev = words[current];
    const next = words[index];
    if (prev) {
      prev.el.classList.remove("is-on");
      if (!next || prev.sentence !== next.sentence) prev.sentence.classList.remove("is-on");
    }
    if (next) {
      next.el.classList.add("is-on");
      next.sentence.classList.add("is-on");
    }
    current = index;
  }

  function indexAt(ms) {
    let i = 0;
    while (i + 1 < words.length && words[i + 1].start <= ms) i++;
    return i;
  }

  function paint() {
    fill.style.transform = "scaleX(" + Math.min(t / total, 1) + ")";
    elapsedEl.textContent = clock(t);
    leftEl.textContent = "−" + clock(Math.max(total - t, 0));
  }

  function tick(now) {
    const dt = Math.min(now - last, 100); // a background tab must not skip ahead
    last = now;
    t += dt;
    if (t >= total) {
      t = total;
      stop(true);
      paint();
      return;
    }
    show(indexAt(t));
    paint();
    frame = requestAnimationFrame(tick);
  }

  function play() {
    if (t >= total) t = 0;
    playing = true;
    player.classList.add("is-playing");
    toggle.setAttribute("aria-label", "Pause the read-along");
    last = performance.now();
    show(indexAt(t));
    frame = requestAnimationFrame(tick);
  }

  function stop(ended) {
    playing = false;
    cancelAnimationFrame(frame);
    player.classList.remove("is-playing");
    if (ended) {
      show(-1);
      toggle.setAttribute("aria-label", "Play the read-along again");
    } else {
      toggle.setAttribute("aria-label", "Play the read-along");
    }
  }

  toggle.addEventListener("click", () => (playing ? stop(false) : play()));

  // As in the app: click any word to play from there.
  text.addEventListener("click", (event) => {
    const target = event.target.closest(".w");
    if (!target) return;
    const i = words.findIndex((w) => w.el === target);
    if (i < 0) return;
    t = words[i].start;
    show(i);
    paint();
    if (!playing) play();
  });

  player.hidden = false;
  paint();
  // One orchestrated moment on arrival; people who ask for less motion press play themselves.
  if (!reduceMotion.matches) setTimeout(() => { if (!playing && t === 0) play(); }, 900);
})();

(function copyButtons() {
  if (!navigator.clipboard) return;
  document.querySelectorAll("pre[data-copy]").forEach((pre) => {
    // The button sits on a wrapper, so it stays put when a long line scrolls sideways.
    const box = document.createElement("div");
    box.className = "codebox";
    pre.replaceWith(box);
    box.append(pre);
    const button = document.createElement("button");
    button.type = "button";
    button.className = "copy";
    button.textContent = "Copy";
    button.addEventListener("click", async () => {
      const code = pre.querySelector("code");
      try {
        await navigator.clipboard.writeText((code || pre).innerText.trim() + "\n");
        button.textContent = "Copied";
      } catch {
        button.textContent = "Select to copy";
      }
      setTimeout(() => { button.textContent = "Copy"; }, 1800);
    });
    box.append(button);
  });
})();

(function docsMenu() {
  const menu = document.querySelector(".docnav details");
  if (!menu) return;
  const narrow = window.matchMedia("(max-width: 52rem)");
  const sync = () => { menu.open = !narrow.matches; };
  sync();
  narrow.addEventListener("change", sync);
})();
