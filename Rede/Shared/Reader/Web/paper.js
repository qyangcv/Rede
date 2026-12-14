"use strict";

const paper = (() => {
  const root = document.getElementById("paper");
  let textures, ready;
  let bookSeed = 0;

  function hash(seed, value) {
    let x = Math.imul(seed ^ value, 0x9e3779b1);
    x = Math.imul(x ^ (x >>> 16), 0x85ebca6b);
    return (x ^ (x >>> 13)) >>> 0;
  }

  function configure(mode = "off") {
    if (root.dataset.mode === mode) return;
    root.dataset.mode = mode;
    if (mode === "off") {
      textures = null;
      return;
    }
    textures ??= Promise.all(["fibers", "pulp"].map(name => {
      const image = new Image();
      image.src = READIUM_BASE + "paper-" + name + ".png";
      return image.decode();
    }));
  }

  // 每章独立配纸。单栏从正面起，双栏左页为背面、右页为下一张的正面。
  function sheet(column) {
    const index = column + state.columns - 1;
    const side = index % 2;
    const leaf = Math.floor(index / 2);
    const seed = hash(hash(bookSeed, state.chapterId), leaf);
    const surface = document.createElement("div");
    surface.className = "sheet";
    const grain = document.createElement("div");
    grain.className = "grain";
    grain.style.backgroundPosition = `${seed % 768}px ${(seed >>> 12) % 768}px`;
    grain.style.setProperty("--pulp-position", `${seed % 541}px ${(seed >>> 15) % 541}px`);
    if (side) grain.style.transform = "scaleX(-1)";
    surface.append(grain);
    return { surface, reverse: column + (side ? -1 : 1) };
  }

  function drawReverse(surface, reverse) {
    if (reverse < 0 || reverse >= state.columnCount) return;
    const spread = Math.floor(reverse / state.columns);
    const page = pageRange(spread);
    if (!page) return;
    const { start, end } = page;
    const bounds = frame.getBoundingClientRect();
    const pitch = stride() / state.columns;
    const width = pitch - columnGapPx(state.columns);
    const origin = reverse * pitch - frame.contentWindow.scrollX;
    const canvas = doc.createElementNS(XHTML_NS, "canvas");
    canvas.width = Math.ceil(width * 0.75);
    canvas.height = Math.ceil(bounds.height * 0.75);
    canvas.style.width = width + "px";
    canvas.style.height = bounds.height + "px";
    canvas.style.top = bounds.top + "px";
    if (reverse % state.columns === 0) canvas.style.right = bounds.left + "px";
    else canvas.style.left = (innerWidth - bounds.right) + "px";
    const ctx = canvas.getContext("2d");
    ctx.translate(canvas.width, 0);
    ctx.scale(-canvas.width / width, canvas.height / bounds.height);
    ctx.textBaseline = "middle";
    const range = doc.createRange();
    for (const unit of unitsFrom(doc, start)) {
      if (unit.start >= end) break;
      const { node } = unit;
      if (!unit.text) {
        if (node.localName === "img" && node.naturalWidth) {
          const r = node.getBoundingClientRect();
          ctx.drawImage(node, r.left - origin, r.top, r.width, r.height);
        }
        continue;
      }
      const from = Math.max(0, start - unit.start);
      const to = Math.min(unit.length, end - unit.start);
      if (!node.data.slice(from, to).trim() || node.parentElement.closest("script,style,template,[hidden]")) continue;
      const style = frame.contentWindow.getComputedStyle(node.parentElement);
      if (style.visibility !== "visible" || style.opacity === "0") continue;
      const runs = vjSplitTextRuns(doc, range, node, from, to, spread);
      const size = parseFloat(style.fontSize) * fontScale();
      for (const run of runs) {
        if (run.col !== reverse % state.columns) continue;
        range.setStart(node, run.start);
        range.setEnd(node, run.end);
        const rect = range.getBoundingClientRect();
        const x = rect.left - origin;
        if (x + rect.width <= 0 || x >= width) continue;
        const text = node.data.slice(run.start, run.end);
        ctx.font = `${style.fontWeight} ${Math.min(rect.height, size)}px ${style.fontFamily}`;
        const advance = ctx.measureText(text).width;
        if (!advance) continue;
        ctx.save();
        ctx.translate(x, rect.top + rect.height / 2);
        ctx.scale(rect.width / advance, 1);
        ctx.fillText(text, 0, 0);
        ctx.restore();
      }
    }
    surface.append(canvas);
  }

  function render() {
    ready = null;
    const mode = root.dataset.mode;
    if (mode === "off") {
      if (root.firstChild) root.replaceChildren();
      return;
    }
    const sheets = Array.from({ length: state.columns }, (_, i) => sheet(state.spread * state.columns + i));
    root.replaceChildren(...sheets.map(s => s.surface));
    ready = textures;
    if (mode !== "light") return;
    ready = textures.then(() => {
      if (!sheets[0].surface.isConnected || frame.classList.contains("loading")) return;
      for (const s of sheets) drawReverse(s.surface, s.reverse);
    });
  }

  return {
    open(title) {
      bookSeed = 0;
      for (const c of title) bookSeed = hash(bookSeed, c.codePointAt(0));
    },
    configure, render,
    get ready() { return ready; },
  };
})();
