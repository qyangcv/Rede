"use strict";

// ---------- 阅读坐标 ----------

// 阅读位置、目录锚点、书签和高亮共用一套坐标：把章节 body 摊平成单位流，
// 文本节点按 UTF-16 长度计，媒体元素各计 1 且不深入其子节点。
// 媒体被限制在一栏以内（见 mediaLimits）且不许跨栏（ReadiumCSS-before.css 的 img, svg|svg, video），
// 每个媒体都完整落在某一页，整页插图因此也能被定位。
// 这是存储数据依赖的契约：标注存下后改动 MEDIA 会让已有偏移整体错位。
// Swift 侧 EpubBook.textStats 按本定义近似计数，仅用于百分比和字数。
const MEDIA = new Set(["img", "svg", "video"]);
const unitIndexes = new WeakMap();

function units(doc) {
  const body = doc.body;
  const cached = unitIndexes.get(body);
  if (cached && cached.observer.takeRecords().length === 0) return cached.entries;
  cached?.observer.disconnect();

  const entries = [];
  const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
    acceptNode: (node) => node.nodeType === Node.TEXT_NODE || MEDIA.has(node.localName)
      ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP,
  });
  let start = 0;
  while (walker.nextNode()) {
    const node = walker.currentNode;
    const text = node.nodeType === Node.TEXT_NODE;
    const length = text ? node.length : 1;
    entries.push({ node, start, length, text });
    start += length;
    if (!text) {
      // 跳过媒体内部（svg 的 <text>、video 的后备内容）：把游标移到其最后一个后代，下一步即离开子树
      let last = node;
      while (last.lastChild) last = last.lastChild;
      walker.currentNode = last;
    }
  }

  // 只索引正文坐标，不缓存排版。章节脚本修改文本或子树时，下次读取重建索引。
  const observer = new MutationObserver(() => {
    observer.disconnect();
    unitIndexes.delete(body);
  });
  observer.observe(body, { childList: true, characterData: true, subtree: true });
  unitIndexes.set(body, { entries, observer });
  return entries;
}

const TEXT_BLOCKS = "p,div,li,h1,h2,h3,h4,h5,h6,td,th,blockquote,section,article,pre,figcaption";

function textBlocks(doc, { skipRT = false, collectNodes = false, snapshot } = {}) {
  const excluded = "script,style,template,[hidden]" + (skipRT ? ",rt" : "");
  const blocks = [];
  const breaks = doc.querySelectorAll("br,hr");
  let nextBreak = 0, owner = null, current = null;

  for (const unit of units(doc)) {
    while (nextBreak < breaks.length
           && (breaks[nextBreak].compareDocumentPosition(unit.node) & Node.DOCUMENT_POSITION_FOLLOWING)) {
      current = null;
      nextBreak++;
    }
    if (!unit.text) {
      current = null;
      continue;
    }
    snapshot?.push({ start: unit.start, length: unit.length, data: unit.node.data });
    const parent = unit.node.parentElement;
    if (!parent || parent.closest(excluded)) {
      current = null;
      continue;
    }
    const block = parent.closest(TEXT_BLOCKS);
    if (!current || block !== owner) {
      current = { start: unit.start, text: "", nodes: collectNodes ? [] : null };
      blocks.push(current);
      owner = block;
    }
    const localStart = current.text.length;
    current.text += unit.node.data;
    current.nodes?.push({ node: unit.node, localStart, localEnd: current.text.length });
  }
  return blocks;
}

function* unitsFrom(doc, offset) {
  const entries = units(doc);
  let lo = 0, hi = entries.length;
  while (lo < hi) {
    const mid = lo + Math.floor((hi - lo) / 2);
    const unit = entries[mid];
    if (unit.start + unit.length <= offset) lo = mid + 1;
    else hi = mid;
  }
  for (let i = lo; i < entries.length; i++) yield entries[i];
}

// 本章总单位数
function contentLength(doc) {
  const last = units(doc).at(-1);
  return last ? last.start + last.length : 0;
}

// 节点起点在坐标中的位置，即排在它之前的单位数（不含其后代）
function offsetBefore(doc, target) {
  let end = 0;
  for (const { node, start, length } of units(doc)) {
    if (node === target || target.compareDocumentPosition(node) & Node.DOCUMENT_POSITION_FOLLOWING) return start;
    end = start + length;
  }
  return end;
}

// DOM 边界点 → 坐标：排在边界点之前的单位数，边界点落在文本单位内时加上字符位置。
// 落在媒体内部（如 svg 的 <text>）的边界点归到该媒体之后
function offsetAt(doc, container, index) {
  const point = doc.createRange();
  point.setStart(container, index);
  let end = 0;
  for (const { node, start, length } of units(doc)) {
    if (node === container) return start + index;
    if (point.comparePoint(node, 0) > 0) return start;
    end = start + length;
  }
  return end;
}

function findAnchor(doc, anchor) {
  const id = CSS.escape(anchor);
  return doc.querySelector(`#${id}, a[name="${id}"]`);
}

function anchorOffsets(doc, ids) {
  const offsets = {};
  for (const id of ids) {
    const el = findAnchor(doc, id);
    if (!el || el === doc.body || !doc.body.contains(el)) continue;
    offsets[id] = offsetBefore(doc, el);
  }
  return offsets;
}

// 坐标区间 [start, end) → DOM Range
function rangesOf(doc, spans) {
  const points = boundaries(doc, spans.flatMap((s) => [s.start, s.end]));
  return spans.map((s) => {
    const range = doc.createRange();
    range.setStart(...points.get(s.start));
    range.setEnd(...points.get(s.end));
    return range;
  });
}

// 一次遍历把一组偏移转成 DOM 边界点：落在文本单位内取字符位置，落在媒体单位上取其前方，越过章末取 body 末尾。
// 恰好等于某单位起点的偏移落在该单位之前，区间终点因此不含该单位
function boundaries(doc, offsets) {
  const sorted = [...new Set(offsets)].sort((a, b) => a - b);
  const points = new Map();
  let i = 0;
  for (const { node, start, length, text } of units(doc)) {
    for (; i < sorted.length && sorted[i] < start + length; i++) {
      points.set(sorted[i], text
        ? [node, sorted[i] - start]
        : [node.parentNode, [...node.parentNode.childNodes].indexOf(node)]);
    }
    if (i === sorted.length) break;
  }
  for (; i < sorted.length; i++) points.set(sorted[i], [doc.body, doc.body.childNodes.length]);
  return points;
}

// 从 start 起 length 个单位内的文字，空白折叠；媒体不产出文字
function excerpt(doc, start, length) {
  const end = start + length;
  let text = "";
  for (const unit of unitsFrom(doc, start)) {
    if (unit.start >= end) break;
    if (!unit.text) continue;
    text += unit.node.data.slice(Math.max(start - unit.start, 0), end - unit.start);
  }
  return text.replace(/\s+/g, " ").trim();
}

// 按块级段落提取 [start, end) 范围内的纯文本，段落间以单个换行分隔，供复制使用
function plainTextInRange(doc, start, end) {
  if (start >= end) return "";
  const excluded = "script,style,template,[hidden],rt,rp";
  const breaks = doc.querySelectorAll("br,hr");
  let nextBreak = 0;
  let owner = null;
  let current = null;
  const blocks = [];

  for (const unit of unitsFrom(doc, start)) {
    if (unit.start >= end) break;
    while (nextBreak < breaks.length
           && (breaks[nextBreak].compareDocumentPosition(unit.node) & Node.DOCUMENT_POSITION_FOLLOWING)) {
      current = null;
      nextBreak++;
    }
    if (!unit.text) {
      if (doc.defaultView?.getComputedStyle(unit.node).display !== "inline") {
        current = null;
      }
      continue;
    }
    const parent = unit.node.parentElement;
    if (!parent || parent.closest(excluded) || parent.getClientRects().length === 0) {
      continue;
    }
    const slice = unit.node.data.slice(Math.max(start - unit.start, 0), end - unit.start);
    const block = parent.closest(TEXT_BLOCKS);
    const pre = block?.localName === "pre";
    if (!current || block !== owner) {
      current = { text: "", pre };
      blocks.push(current);
      owner = block;
    }
    current.text += slice;
  }

  return blocks
    .map(({ text, pre }) => (pre ? text : text.replace(/\s+/g, " ").trim()))
    .filter((text) => text.length > 0)
    .join("\n");
}

function createOffsetMap(spans = []) {
  const toDisplay = (offset, boundary = "start") => {
    if (spans.length === 0) return offset;
    let lo = 0, hi = spans.length;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (spans[mid][1] <= offset) lo = mid + 1;
      else hi = mid;
    }
    if (lo > 0) {
      const prev = spans[lo - 1];
      if (prev[0] === offset && prev[1] === offset) {
        return boundary === "start" ? prev[2] : prev[3];
      }
    }
    if (lo < spans.length) {
      const span = spans[lo];
      if (offset > span[0]) return boundary === "start" ? span[2] : span[3];
      if (offset === span[0]) return span[2];
    }
    if (lo === 0) return offset;
    const prev = spans[lo - 1];
    return prev[3] + (offset - prev[1]);
  };

  const toCanonical = (offset, boundary = "start") => {
    if (spans.length === 0) return offset;
    let lo = 0, hi = spans.length;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (spans[mid][3] <= offset) lo = mid + 1;
      else hi = mid;
    }
    if (lo > 0) {
      const prev = spans[lo - 1];
      if (prev[2] === offset && prev[3] === offset) {
        return boundary === "start" ? prev[0] : prev[1];
      }
    }
    if (lo < spans.length) {
      const span = spans[lo];
      if (offset > span[2]) return boundary === "start" ? span[0] : span[1];
      if (offset === span[2]) return span[0];
    }
    if (lo === 0) return offset;
    const prev = spans[lo - 1];
    return prev[1] + (offset - prev[3]);
  };

  return { spans, toDisplay, toCanonical };
}

function excerptFromEntries(entries, start, length) {
  const end = start + length;
  let lo = 0, hi = entries.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (entries[mid].start + entries[mid].length <= start) lo = mid + 1;
    else hi = mid;
  }
  let text = "";
  for (let i = lo; i < entries.length; i++) {
    const unit = entries[i];
    if (unit.start >= end) break;
    text += unit.data.slice(Math.max(start - unit.start, 0), end - unit.start);
  }
  return text.replace(/\s+/g, " ").trim();
}
