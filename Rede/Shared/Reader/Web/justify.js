"use strict";

const VJ_TAG = "rede-line";
const VJ_MIN_LINES = 3;
const VJ_MIN_SURPLUS = 0.5;
const VJ_BOTTOM_INSET = 2;
const VJ_MAX_ADJ_RATIO = 0.22;
const VJ_MAX_SURPLUS_LINES = 1.25;
const VJ_MEDIA_MAX_HEIGHT_RATIO = 0.5;
const VJ_MIN_MEDIA_TEXT_LINES = 5;

let vjActive = null;

function clearJustification(targetDoc = doc) {
  if (!vjActive || (targetDoc && vjActive.doc !== targetDoc)) return false;
  const { adjustments, hadHighlights } = vjActive;
  vjActive = null;

  const parents = new Set();
  for (let i = adjustments.length - 1; i >= 0; i--) {
    const item = adjustments[i];
    if (item.type === "wrap") {
      const { wrapper } = item;
      const parent = wrapper.parentNode;
      if (!parent) continue;
      while (wrapper.firstChild) parent.insertBefore(wrapper.firstChild, wrapper);
      wrapper.remove();
      parents.add(parent);
    } else if (item.type === "wbr") {
      if (item.el.parentNode) parents.add(item.el.parentNode);
      item.el.remove();
    } else if (item.type === "style") {
      const { el, position, top } = item;
      if (position) el.style.position = position;
      else el.style.removeProperty("position");
      if (top) el.style.top = top;
      else el.style.removeProperty("top");
    }
  }
  for (const parent of parents) parent.normalize();
  return hadHighlights;
}

function vjIsVisibleColor(color) {
  if (!color || color === "transparent") return false;
  const match = color.match(/^rgba?\(\s*\d+\s*,\s*\d+\s*,\s*\d+(?:\s*,\s*([\d.]+))?\s*\)$/);
  if (!match) return true;
  return match[1] === undefined ? true : parseFloat(match[1]) > 0;
}

function vjHasVisibleBoxDecoration(style) {
  if (vjIsVisibleColor(style.backgroundColor)) return true;
  if (parseFloat(style.borderTopWidth) > 0 && style.borderTopStyle !== "none") return true;
  if (parseFloat(style.borderBottomWidth) > 0 && style.borderBottomStyle !== "none") return true;
  return false;
}

function vjSameLine(a, b) {
  const overlap = Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top);
  if (overlap <= 0) return false;
  const minH = Math.min(a.height ?? (a.bottom - a.top), b.height ?? (b.bottom - b.top));
  return overlap > minH * 0.3;
}

function vjBaseMetrics(chapterDoc) {
  const scale = fontScale();
  const rootFontSize = parseFloat(chapterDoc.defaultView.getComputedStyle(chapterDoc.documentElement).fontSize) || 16;
  const lineHeightFactor = parseFloat(state.style["--USER__lineHeight"]) || 1.65;
  const paraSpacingRem = parseFloat(state.style["--USER__paraSpacing"]) || 0;
  const baseLineHeight = rootFontSize * scale * lineHeightFactor;
  const baseParaSpacing = rootFontSize * scale * paraSpacingRem;
  return { scale, baseLineHeight, baseParaSpacing };
}

function vjHasForcedBreakAfter(el, body) {
  let cur = el;
  while (cur && cur !== body) {
    const cs = cur.ownerDocument.defaultView.getComputedStyle(cur);
    const ba = cs.breakAfter || cs.pageBreakAfter || "";
    if (ba === "page" || ba === "column" || ba === "always") return true;
    const next = cur.nextElementSibling;
    if (next) {
      const nextCs = cur.ownerDocument.defaultView.getComputedStyle(next);
      const bb = nextCs.breakBefore || nextCs.pageBreakBefore || "";
      if (bb === "page" || bb === "column" || bb === "always") return true;
      break;
    }
    cur = cur.parentElement;
  }
  return false;
}

function vjNextCharIndex(str, pos, limit) {
  const code = str.charCodeAt(pos);
  if (code >= 0xD800 && code <= 0xDBFF && pos + 1 < limit) return pos + 2;
  return pos + 1;
}

function vjAdjustSurrogate(str, pos, minPos, maxPos) {
  if (pos > minPos && pos < maxPos) {
    const code = str.charCodeAt(pos);
    if (code >= 0xDC00 && code <= 0xDFFF) return pos + 1;
  }
  return pos;
}

function vjSplitTextRuns(chapterDoc, range, node, from, to, targetSpread) {
  range.setStart(node, from);
  range.setEnd(node, to);
  const allRects = Array.from(range.getClientRects()).filter((r) => hasArea(r) && spreadOfRect(r) === targetSpread);
  if (allRects.length === 0) return [];

  const firstRect = allRects[0];
  const firstCol = columnOfRect(firstRect);
  let singleLine = true;
  let top = firstRect.top, bottom = firstRect.bottom;
  for (let i = 1; i < allRects.length; i++) {
    const r = allRects[i];
    if (columnOfRect(r) !== firstCol || !vjSameLine(firstRect, r)) {
      singleLine = false;
      break;
    }
    if (r.top < top) top = r.top;
    if (r.bottom > bottom) bottom = r.bottom;
  }
  if (singleLine) {
    return [{ type: "text", node, start: from, end: to, col: firstCol, top, bottom }];
  }

  const text = node.data;
  const runs = [];
  let pos = from;

  while (pos < to) {
    let first = null;
    while (pos < to) {
      const next = vjNextCharIndex(text, pos, to);
      range.setStart(node, pos);
      range.setEnd(node, next);
      const rects = Array.from(range.getClientRects()).filter(hasArea);
      if (rects.length > 0) {
        const r = rects[0];
        if (spreadOfRect(r) === targetSpread) {
          first = { rect: r, col: columnOfRect(r), next };
          break;
        }
      }
      pos = next;
    }
    if (!first) break;

    let lo = first.next;
    let hi = to;
    while (lo < hi) {
      let mid = (lo + hi + 1) >> 1;
      mid = vjAdjustSurrogate(text, mid, lo, hi);
      range.setStart(node, pos);
      range.setEnd(node, mid);
      const rects = Array.from(range.getClientRects()).filter(hasArea);
      const ok = rects.length > 0 && rects.every((r) =>
        spreadOfRect(r) === targetSpread
        && columnOfRect(r) === first.col
        && vjSameLine(first.rect, r)
      );
      if (ok) lo = mid;
      else hi = mid - 1;
    }

    range.setStart(node, pos);
    range.setEnd(node, lo);
    const runRects = Array.from(range.getClientRects()).filter((r) => hasArea(r) && spreadOfRect(r) === targetSpread);
    if (runRects.length > 0) {
      let rTop = Infinity, rBottom = -Infinity;
      for (const r of runRects) {
        if (r.top < rTop) rTop = r.top;
        if (r.bottom > rBottom) rBottom = r.bottom;
      }
      runs.push({ type: "text", node, start: pos, end: lo, col: first.col, top: rTop, bottom: rBottom });
    }
    pos = lo;
  }

  return runs;
}

function vjClusterLines(runs) {
  const lines = [];
  for (const run of runs) {
    let target = null;
    for (let i = lines.length - 1; i >= 0; i--) {
      const line = lines[i];
      if (vjSameLine(line, run)) {
        target = line;
        break;
      }
      if (run.subSup && Math.min(line.bottom, run.bottom) > Math.max(line.top, run.top)) {
        target = line;
        break;
      }
    }
    if (target) {
      if (run.top < target.top) target.top = run.top;
      if (run.bottom > target.bottom) target.bottom = run.bottom;
      target.runs.push(run);
    } else {
      lines.push({ top: run.top, bottom: run.bottom, runs: [run] });
    }
  }
  lines.sort((a, b) => a.top - b.top);
  return lines;
}

function applyJustification(chapterDoc = doc) {
  if (!chapterDoc || !state.range) return;
  const view = chapterDoc.defaultView;
  const body = chapterDoc.body;
  if (!view || !body) return;

  const bodyStyle = view.getComputedStyle(body);
  if ((bodyStyle.writingMode || "").startsWith("vertical")) return;

  const innerHeight = view.innerHeight;
  if (innerHeight <= 0) return;

  const { scale, baseLineHeight, baseParaSpacing } = vjBaseMetrics(chapterDoc);
  const maxAdjustment = baseLineHeight * VJ_MAX_ADJ_RATIO;
  const maxSurplus = baseLineHeight * VJ_MAX_SURPLUS_LINES + baseParaSpacing;
  const contentBottom = innerHeight - VJ_BOTTOM_INSET;
  const targetSpread = state.spread;
  const colCount = state.columns;
  const totalCols = state.columnCount || (state.spreadCount * colCount);

  const colExcluded = Array.from({ length: colCount }, (_, col) =>
    (targetSpread * colCount + col) >= totalCols - 1
  );
  if (colExcluded.every(Boolean)) return;

  const colRuns = Array.from({ length: colCount }, () => []);
  const colMediaHeight = new Array(colCount).fill(0);
  const colHasBlockMedia = new Array(colCount).fill(false);
  const styleCache = new WeakMap();
  const seenRuby = new Set();
  const range = chapterDoc.createRange();

  const getStyle = (el) => {
    let cs = styleCache.get(el);
    if (!cs) {
      cs = view.getComputedStyle(el);
      styleCache.set(el, cs);
    }
    return cs;
  };

  const checkAncestors = (el, col) => {
    let cur = el;
    while (cur && cur !== body) {
      const tag = cur.localName;
      if (tag === "table" || tag === "pre") {
        colExcluded[col] = true;
        return false;
      }
      const cs = getStyle(cur);
      if (cs.float !== "none" || cs.position === "absolute" || cs.position === "fixed"
          || (cs.writingMode || "").startsWith("vertical")) {
        colExcluded[col] = true;
        return false;
      }
      cur = cur.parentElement;
    }
    return true;
  };

  const { start: pageStart, end: pageEnd } = state.range;
  for (const unit of unitsFrom(chapterDoc, pageStart)) {
    if (unit.start >= pageEnd) break;
    if (!unit.text) {
      const rect = unit.node.getBoundingClientRect();
      if (!hasArea(rect) || spreadOfRect(rect) !== targetSpread) continue;
      const col = columnOfRect(rect);
      if (col < 0 || col >= colCount || colExcluded[col]) continue;
      colMediaHeight[col] += rect.height;
      if (rect.height > baseLineHeight * 1.5) colHasBlockMedia[col] = true;
      if (colMediaHeight[col] > innerHeight * VJ_MEDIA_MAX_HEIGHT_RATIO) {
        colExcluded[col] = true;
      } else {
        colRuns[col].push({ type: "element", el: unit.node, col, top: rect.top, bottom: rect.bottom, isMedia: true });
      }
      continue;
    }

    const parent = unit.node.parentElement;
    if (!parent || parent.closest("script,style,template,[hidden]")) continue;

    const ruby = parent.closest("ruby");
    if (ruby) {
      if (seenRuby.has(ruby)) continue;
      seenRuby.add(ruby);
      const rects = Array.from(ruby.getClientRects()).filter((r) => hasArea(r) && spreadOfRect(r) === targetSpread);
      if (rects.length === 0) continue;
      const col = columnOfRect(rects[0]);
      if (col < 0 || col >= colCount || colExcluded[col]) continue;
      if (!checkAncestors(ruby, col)) continue;
      let rTop = Infinity, rBottom = -Infinity;
      for (const r of rects) {
        if (r.top < rTop) rTop = r.top;
        if (r.bottom > rBottom) rBottom = r.bottom;
      }
      colRuns[col].push({ type: "element", el: ruby, col, top: rTop, bottom: rBottom });
      continue;
    }

    const from = Math.max(0, pageStart - unit.start);
    const to = Math.min(unit.length, pageEnd - unit.start);
    if (from >= to) continue;

    const runs = vjSplitTextRuns(chapterDoc, range, unit.node, from, to, targetSpread);
    if (runs.length === 0) continue;

    const subSup = Boolean(parent.closest("sup, sub"));
    const crossesLines = runs.length > 1;
    let inlineDecorated = false;
    if (crossesLines) {
      let cur = parent;
      while (cur && cur !== body) {
        const cs = getStyle(cur);
        if (cs.display !== "inline") break;
        if (vjHasVisibleBoxDecoration(cs)) {
          inlineDecorated = true;
          break;
        }
        cur = cur.parentElement;
      }
    }

    for (const run of runs) {
      if (run.col < 0 || run.col >= colCount || colExcluded[run.col]) continue;
      if (inlineDecorated) {
        colExcluded[run.col] = true;
        continue;
      }
      if (!checkAncestors(parent, run.col)) continue;
      run.subSup = subSup;
      colRuns[run.col].push(run);
    }
  }

  const extraMedia = chapterDoc.querySelectorAll("canvas, iframe, object, embed");
  for (const el of extraMedia) {
    const rect = el.getBoundingClientRect();
    if (!hasArea(rect) || spreadOfRect(rect) !== targetSpread) continue;
    const col = columnOfRect(rect);
    if (col >= 0 && col < colCount) colExcluded[col] = true;
  }

  const textEditsByNode = new Map();
  const elementEdits = [];
  const justifiedCols = new Set();

  for (let col = 0; col < colCount; col++) {
    if (colExcluded[col]) continue;
    const runs = colRuns[col];
    if (runs.length === 0) continue;

    const lines = vjClusterLines(runs);
    if (lines.length < VJ_MIN_LINES) continue;
    if (colHasBlockMedia[col]) {
      const textLineCount = lines.filter((l) => l.runs.some((r) => !r.isMedia)).length;
      if (textLineCount < VJ_MIN_MEDIA_TEXT_LINES) continue;
    }

    const lastLine = lines[lines.length - 1];
    const lastRun = lastLine.runs[lastLine.runs.length - 1];
    const lastEl = lastRun.type === "text" ? lastRun.node.parentElement : lastRun.el;
    if (lastEl && vjHasForcedBreakAfter(lastEl, body)) continue;

    const surplus = contentBottom - lastLine.bottom;
    if (surplus < VJ_MIN_SURPLUS || surplus > maxSurplus) continue;

    const adjustment = surplus / (lines.length - 1);
    if (adjustment <= 0 || adjustment > maxAdjustment) continue;

    justifiedCols.add(col);
    for (let i = 1; i < lines.length; i++) {
      const deltaY = i * adjustment;
      for (const run of lines[i].runs) {
        if (run.type === "text") {
          let list = textEditsByNode.get(run.node);
          if (!list) {
            list = [];
            textEditsByNode.set(run.node, list);
          }
          list.push({ start: run.start, end: run.end, deltaY, col });
        } else if (run.type === "element") {
          elementEdits.push({ el: run.el, deltaY, col });
        }
      }
    }
  }

  if (justifiedCols.size === 0) return;

  const beforeScrollWidth = chapterDoc.scrollingElement.scrollWidth;
  const adjustments = [];
  const createdWrappers = [];

  for (const { el, deltaY, col } of elementEdits) {
    adjustments.push({
      type: "style",
      el,
      position: el.style.position,
      top: el.style.top,
      col,
    });
    el.style.position = "relative";
    el.style.top = `${deltaY / scale}px`;
  }

  for (const [node, edits] of textEditsByNode) {
    const origLength = node.length;
    edits.sort((a, b) => b.start - a.start);
    for (const edit of edits) {
      if (edit.end < node.length) {
        node.splitText(edit.end);
      }
      const target = edit.start > 0 ? node.splitText(edit.start) : node;
      const wrapper = chapterDoc.createElementNS(XHTML_NS, VJ_TAG);
      wrapper.style.top = `${edit.deltaY / scale}px`;
      target.parentNode.insertBefore(wrapper, target);
      wrapper.appendChild(target);
      adjustments.push({ type: "wrap", wrapper, col: edit.col });
      createdWrappers.push({ wrapper, col: edit.col });
      if (edit.start > 0 && wrapper.previousSibling?.localName !== "wbr") {
        const wbr = chapterDoc.createElementNS(XHTML_NS, "wbr");
        wrapper.parentNode.insertBefore(wbr, wrapper);
        adjustments.push({ type: "wbr", el: wbr, col: edit.col });
      }
      if (edit.end < origLength && wrapper.nextSibling?.localName !== "wbr") {
        const wbr = chapterDoc.createElementNS(XHTML_NS, "wbr");
        wrapper.parentNode.insertBefore(wbr, wrapper.nextSibling);
        adjustments.push({ type: "wbr", el: wbr, col: edit.col });
      }
    }
  }

  let layoutChanged = chapterDoc.scrollingElement.scrollWidth !== beforeScrollWidth;
  if (!layoutChanged) {
    for (const { wrapper, col } of createdWrappers) {
      const rects = Array.from(wrapper.getClientRects()).filter(hasArea);
      if (rects.length === 0) continue;
      const first = rects[0];
      if (spreadOfRect(first) !== targetSpread || columnOfRect(first) !== col) {
        layoutChanged = true;
        break;
      }
      for (let i = 1; i < rects.length; i++) {
        if (spreadOfRect(rects[i]) !== targetSpread || columnOfRect(rects[i]) !== col || !vjSameLine(first, rects[i])) {
          layoutChanged = true;
          break;
        }
      }
      if (layoutChanged) break;
    }
  }

  const hadHighlights = Boolean(activeSearchHit)
    || highlights.some((h) => h.end > pageStart && h.start < pageEnd);

  vjActive = { doc: chapterDoc, adjustments, hadHighlights };

  if (layoutChanged) {
    clearJustification(chapterDoc);
    if (hadHighlights) rebindMarksAfterJustification(chapterDoc);
    return;
  }

  if (hadHighlights) rebindMarksAfterJustification(chapterDoc);
}

function rebindMarksAfterJustification(chapterDoc) {
  if (highlights.length > 0) paintHighlights();
  if (activeSearchHit) {
    const layer = chapterDoc.defaultView?.CSS.highlights.get(SEARCH_LAYER);
    if (layer) {
      layer.clear();
      const dStart = toDisplay(activeSearchHit.start, "start");
      const dEnd = Math.max(dStart, toDisplay(activeSearchHit.end, "end"));
      const [r] = rangesOf(chapterDoc, [{ start: dStart, end: dEnd }]);
      layer.add(r);
    }
  }
}
