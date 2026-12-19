"use strict";

const SVG_NS = "http://www.w3.org/2000/svg";
const HIGHLIGHT_COLORS = ["yellow", "green", "blue", "pink", "purple"];
const HIGHLIGHT_DEPTH = 2;
const HIGHLIGHT_HIT_SLOP = 1.5;
const HIGHLIGHT_RADIUS = 2;
const NOTE_STROKE_OFFSET = 1;

function highlightColor(value) {
  return HIGHLIGHT_COLORS.includes(value) ? value : "yellow";
}

function depthLayers(spans) {
  const events = spans.flatMap((s) => [[s.start, 1], [s.end, -1]])
    .sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  const layers = Array.from({ length: HIGHLIGHT_DEPTH }, () => []);
  let depth = 0;
  for (const [at, delta] of events) {
    if (delta > 0) {
      if (depth < layers.length) layers[depth].push({ start: at, end: at });
      depth++;
    } else {
      depth--;
      if (depth < layers.length) layers[depth].at(-1).end = at;
    }
  }
  return layers.map((intervals) => intervals.filter((s) => s.start < s.end));
}

function textRects(range) {
  if (range.startContainer === range.endContainer && range.startContainer.nodeType === Node.TEXT_NODE) {
    return [...range.getClientRects()];
  }
  const rects = [];
  const sub = doc.createRange();
  const root = range.commonAncestorContainer;
  const walker = doc.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let node = root.nodeType === Node.TEXT_NODE ? root : walker.nextNode();
  while (node) {
    if (range.intersectsNode(node)) {
      const start = node === range.startContainer ? range.startOffset : 0;
      const end = node === range.endContainer ? range.endOffset : node.length;
      if (start < end) {
        sub.setStart(node, start);
        sub.setEnd(node, end);
        rects.push(...sub.getClientRects());
      }
    }
    node = walker.nextNode();
  }
  return rects;
}

function lineRects(range, spread = null) {
  const merged = [];
  for (const r of textRects(range)) {
    if (!hasArea(r)) continue;
    if (spread !== null && spreadOfRect(r) !== spread) continue;
    const col = columnOfRect(r);
    const line = merged.find((m) => m.col === col && Math.min(m.bottom, r.bottom) > Math.max(m.top, r.top));
    if (line) {
      line.left = Math.min(line.left, r.left);
      line.right = Math.max(line.right, r.right);
      line.top = Math.min(line.top, r.top);
      line.bottom = Math.max(line.bottom, r.bottom);
    } else {
      merged.push({ col, left: r.left, right: r.right, top: r.top, bottom: r.bottom });
    }
  }
  return merged;
}

const marks = (() => {
  const fillsLayer = document.getElementById("mark-fills");
  const strokesLayer = document.getElementById("mark-strokes");
  const highlightGroup = document.createElementNS(SVG_NS, "g");
  const selectionGroup = document.createElementNS(SVG_NS, "g");
  fillsLayer.append(highlightGroup, selectionGroup);

  let chapterSpans = [];
  let visibleMarks = [];
  let fillRuns = [];
  let searchRects = [];
  let activeId = null;
  let searchHit = null;

  function svgEl(tag, attrs) {
    const el = document.createElementNS(SVG_NS, tag);
    for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, v);
    return el;
  }

  function clearLayers() {
    highlightGroup.replaceChildren();
    strokesLayer.replaceChildren();
  }

  function rebuildChapterSpans() {
    chapterSpans = state.annotations
      .filter((a) => a.kind === "highlight" && a.chapter === state.chapterId)
      .map((a) => {
        const start = toDisplay(a.start, "start");
        const end = Math.max(start, toDisplay(a.end, "end"));
        return {
          id: a.id,
          start,
          end,
          canonicalStart: a.start,
          canonicalEnd: a.end,
          color: highlightColor(a.color),
          note: Boolean(a.note),
        };
      });
  }

  function draw() {
    clearLayers();
    if (!doc || !state.range) return;

    const fills = document.createDocumentFragment();
    const strokes = document.createDocumentFragment();

    for (const run of fillRuns) {
      for (const r of run.rects) {
        fills.append(svgEl("rect", {
          x: r.left,
          y: r.top,
          width: r.right - r.left,
          height: r.bottom - r.top,
          rx: HIGHLIGHT_RADIUS,
          fill: `var(--reader-highlight-${run.color})`,
        }));
      }
    }

    if (activeId) {
      const focused = visibleMarks.find((m) => m.id === activeId);
      if (focused) {
        for (const r of focused.rects) {
          fills.append(svgEl("rect", {
            x: r.left,
            y: r.top,
            width: r.right - r.left,
            height: r.bottom - r.top,
            rx: HIGHLIGHT_RADIUS,
            fill: `var(--reader-highlight-${focused.color})`,
          }));
        }
      }
    }

    for (const mark of visibleMarks) {
      if (!mark.note) continue;
      for (const r of mark.rects) {
        const y = r.bottom + NOTE_STROKE_OFFSET;
        strokes.append(svgEl("line", {
          x1: r.left,
          y1: y,
          x2: r.right,
          y2: y,
          stroke: `var(--reader-note-${mark.color})`,
          "stroke-width": 1.5,
          "stroke-dasharray": "3 2",
        }));
      }
    }

    for (const r of searchRects) {
      fills.append(svgEl("rect", {
        x: r.left,
        y: r.top,
        width: r.right - r.left,
        height: r.bottom - r.top,
        rx: HIGHLIGHT_RADIUS,
        fill: "var(--reader-search-fill)",
      }));
      strokes.append(svgEl("rect", {
        x: r.left,
        y: r.top,
        width: r.right - r.left,
        height: r.bottom - r.top,
        rx: HIGHLIGHT_RADIUS,
        fill: "none",
        stroke: "var(--reader-search-stroke)",
        "stroke-width": 1.5,
      }));
    }

    highlightGroup.append(fills);
    strokesLayer.append(strokes);
  }

  function setSelection(range) {
    selectionGroup.replaceChildren();
    if (!state.style["--reader-selection-fill"] || !range || !doc || !state.range) return;
    const rects = lineRects(range, state.spread);
    if (rects.length === 0) return;
    const frag = document.createDocumentFragment();
    for (const r of rects) {
      frag.append(svgEl("rect", {
        x: r.left,
        y: r.top,
        width: r.right - r.left,
        height: r.bottom - r.top,
        rx: HIGHLIGHT_RADIUS,
        fill: "var(--reader-selection-fill)",
      }));
    }
    selectionGroup.append(frag);
  }

  function measureSearchRects() {
    if (!doc || !state.range || !searchHit) {
      searchRects = [];
      return;
    }
    const dStart = toDisplay(searchHit.start, "start");
    const dEnd = Math.max(dStart, toDisplay(searchHit.end, "end"));
    if (dEnd <= state.range.start || dStart >= state.range.end) {
      searchRects = [];
      return;
    }
    const [range] = rangesOf(doc, [{ start: dStart, end: dEnd }]);
    searchRects = lineRects(range, state.spread);
  }

  function render() {
    if (!doc || !state.range) {
      visibleMarks = [];
      fillRuns = [];
      searchRects = [];
      clearLayers();
      return;
    }

    const { start: pageStart, end: pageEnd } = state.range;
    const onPage = chapterSpans.filter((s) => s.end > pageStart && s.start < pageEnd);

    const layerIntervals = [];
    for (const color of HIGHLIGHT_COLORS) {
      const sameColor = onPage.filter((s) => s.color === color);
      if (sameColor.length === 0) continue;
      for (const intervals of depthLayers(sameColor)) {
        for (const interval of intervals) {
          layerIntervals.push({ ...interval, color });
        }
      }
    }

    const allQueries = [...onPage, ...layerIntervals];
    const ranges = allQueries.length > 0 ? rangesOf(doc, allQueries) : [];

    visibleMarks = [];
    for (let i = 0; i < onPage.length; i++) {
      const rects = lineRects(ranges[i], state.spread).sort((a, b) => a.top - b.top);
      if (rects.length > 0) {
        visibleMarks.push({ ...onPage[i], rects });
      }
    }

    fillRuns = [];
    for (let i = 0; i < layerIntervals.length; i++) {
      const rects = lineRects(ranges[onPage.length + i], state.spread);
      if (rects.length > 0) {
        fillRuns.push({ color: layerIntervals[i].color, rects });
      }
    }

    measureSearchRects();
    draw();
    const sel = doc.getSelection();
    setSelection(sel && !sel.isCollapsed && sel.rangeCount > 0 ? sel.getRangeAt(0) : null);
    if (visibleMarks.length === 0) clearHover();
  }

  function sync(renderNow = true) {
    rebuildChapterSpans();
    if (renderNow) render();
  }

  function clear() {
    chapterSpans = [];
    visibleMarks = [];
    fillRuns = [];
    searchRects = [];
    clearLayers();
    selectionGroup.replaceChildren();
  }

  function setActive(id) {
    const next = id || null;
    if (activeId === next) return;
    activeId = next;
    draw();
  }

  function setSearchHit(hit, renderNow = true) {
    searchHit = hit || null;
    if (!renderNow) return;
    measureSearchRects();
    draw();
  }

  function hitTest(x, y) {
    let hit = null;
    for (const m of visibleMarks) {
      const rect = m.rects.find((r) =>
        x >= r.left - HIGHLIGHT_HIT_SLOP && x <= r.right + HIGHLIGHT_HIT_SLOP
        && y >= r.top - HIGHLIGHT_HIT_SLOP && y <= r.bottom + HIGHLIGHT_HIT_SLOP);
      if (rect && (!hit || m.end - m.start < hit.end - hit.start)) {
        hit = {
          ...m,
          rect: { left: rect.left, top: rect.top, width: rect.right - rect.left, height: rect.bottom - rect.top },
        };
      }
    }
    return hit;
  }

  function pageAnchors() {
    if (!doc || !state.range || state.columns !== 1 || visibleMarks.length === 0) return [];
    const origin = frame.getBoundingClientRect();
    const result = [];
    for (const m of visibleMarks) {
      const line = m.rects.length % 2 === 1 ? m.rects[Math.floor(m.rects.length / 2)] : m.rects[0];
      const midX = origin.width > 0 ? ((line.left + line.right) / 2) / origin.width : 0.5;
      const widthRatio = origin.width > 0 ? (line.right - line.left) / origin.width : 1;
      result.push({
        id: m.id,
        top: line.top + origin.top,
        bottom: line.bottom + origin.top,
        midX,
        widthRatio,
      });
    }
    result.sort((a, b) => a.top - b.top);
    return result;
  }

  function clearHover() {
    doc?.documentElement?.classList.remove("over-highlight");
  }

  function updateHover(event) {
    if (event.pointerType === "touch") return;
    const over = visibleMarks.length > 0 && event.buttons === 0
      && !event.target.closest("a[href]")
      && Boolean(hitTest(event.clientX, event.clientY));
    doc.documentElement.classList.toggle("over-highlight", over);
  }

  function crossPageMerge(start, end, canonicalStart, canonicalEnd) {
    let previous = null;
    let next = null;
    for (const mark of chapterSpans) {
      if (mark.end <= start && (!previous || mark.end > previous.end)) previous = mark;
      if (mark.start >= end && (!next || mark.start < next.start)) next = mark;
    }

    for (const [mark, direction] of [[previous, -1], [next, 1]]) {
      if (!mark) continue;
      const [range] = rangesOf(doc, [mark]);
      const rects = Array.from(range.getClientRects());
      const edge = direction < 0 ? rects.findLast(hasArea) : rects.find(hasArea);
      if (!edge || spreadOfRect(edge) !== state.spread + direction) continue;

      const gapStart = direction < 0 ? mark.end : end;
      const gapEnd = direction < 0 ? start : mark.start;
      if (!gapIsCollapsedWhitespace(gapStart, gapEnd)) continue;

      const mergedStart = Math.min(canonicalStart, mark.canonicalStart);
      const mergedEnd = Math.max(canonicalEnd, mark.canonicalEnd);
      return {
        id: mark.id,
        start: mark.canonicalStart,
        end: mark.canonicalEnd,
        text: canonicalExcerpt(mergedStart, mergedEnd - mergedStart),
      };
    }
    return null;
  }

  function getSearchHit() {
    return searchHit;
  }

  return {
    sync,
    render,
    clear,
    setActive,
    setSearchHit,
    setSelection,
    getSearchHit,
    hitTest,
    pageAnchors,
    clearHover,
    updateHover,
    crossPageMerge,
  };
})();
