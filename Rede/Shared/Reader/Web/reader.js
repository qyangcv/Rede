"use strict";

// 每个章节作为完整文档加载进 iframe，样式层交给 ReadiumCSS（cjk-horizontal）：
//   ReadiumCSS-before → 书自带样式 → [ReadiumCSS-default，仅当书没有样式] → ReadiumCSS-after
// 分页由 ReadiumCSS 在章节 :root 上分栏，本脚本只负责导航、锚点和进度。
// 手势只做识别并上报 Swift，是否翻页由各平台决定。

const XHTML_NS = "http://www.w3.org/1999/xhtml";
const READIUM_BASE = "rede://app/";
const ASSET_TIMEOUT_MS = 5000;
const MIN_COLUMN_EM = 20
const MIN_LIST_TEXT_EM = 8;
const COLUMN_GAP_RATIO = 0.05;
const COLUMN_GAP_MIN_EM = 3;

const PAINT_VARS = new Set(["--reader-paper", "--reader-bg", "--RS__textColor", "--USER__textColor"]);

// 版面相关的 ReadiumCSS 变量（页边距随 style 从 Swift 传入）：
// - 背景色设为 transparent：ReadiumCSS 以 !important 强制章节根元素的背景色，设为透明才能透出外壳页绘制的背景；
//   书内其他元素（含 body）的背景不受影响
const LAYOUT_VARS = {
  "--RS__backgroundColor": "transparent",
};

let frame = document.getElementById("chapter");
let outgoing = null;
const ROOT = new URL(document.baseURI);

const state = {
  spinePaths: [],
  language: "",
  conversion: null,
  loadedConversion: null,
  style: {},
  columns: 1,  // 每屏栏数，1 或 2
  chapterId: -1,
  spread: 0,
  spreadCount: 1,
  columnCount: 1,
  navId: 0,
  offset: 0,   // 当前页首个单位在本章原文坐标中的偏移量（阅读锚点），见 offsets.js
  total: 0,    // 当前章展示坐标总单位数
  canonicalTotal: 0, // 当前章原文坐标总单位数
  tocAnchors: [],
  anchors: {},
  range: null,     // 当前页的展示坐标区间 {start, end}，空白页为 null
  annotations: [], // 本书标注 [{id, kind, chapter, start, end, note}]，start/end 为原文坐标
};

let doc = null;  // 当前章节文档
let pad = null;  // 当前章节的补白列，见 measure()
let pendingReflow = null;
let offsetMap = createOffsetMap();
let canonicalEntries = null;
let selectionBounds = null;  // 当前屏的 DOM Range，有选区时才计算
let hadSelectionOnMouseDown = false;  // 按下鼠标前是否已有选区，用于区分取消选区和直接点击/右键高亮

const CONVERSION_BLOCKS = "p,div,li,h1,h2,h3,h4,h5,h6,td,th,blockquote,section,article,pre,figcaption";

function toDisplay(offset, boundary = "start") {
  return offset < 0 ? offset : offsetMap.toDisplay(offset, boundary);
}

function toCanonical(offset, boundary = "start") {
  return offset < 0 ? offset : offsetMap.toCanonical(offset, boundary);
}

function canonicalExcerpt(start, length) {
  if (canonicalEntries) return excerptFromEntries(canonicalEntries, start, length);
  return excerpt(doc, start, length);
}

// Swift 调用接口

const reader = {
  // 入口：保存 paths、绑定事件、恢复到 start（null 则从头开始）
  open(paths, language, style = {}, start = null, tocAnchors = [], annotations = [], conversion = null, title = "") {
    state.annotations = annotations;
    state.spinePaths = paths;
    paper.open(title);
    state.tocAnchors = tocAnchors;
    state.language = language;
    state.conversion = conversion || null;
    state.loadedConversion = null;
    state.style = style;
    applyStyle();
    window.addEventListener("resize", reflow);
    watchGestures(document);
    goto(start ? start.chapter : 0, start ?? 0);
  },

  setConversion(mode) {
    const next = mode || null;
    if (state.conversion === next) return Promise.resolve(false);
    state.conversion = next;
    if (state.chapterId < 0) return Promise.resolve(false);
    const ratio = state.spreadCount > 1 ? state.spread / (state.spreadCount - 1) : 0;
    const target = state.offset >= 0 ? { offset: state.offset, ratio } : state.spread;
    return goto(state.chapterId, target, { searchHit: marks.getSearchHit(), forceReload: true });
  },

  // 本书标注变化：重绘本章高亮，并重新上报本页信息（书签角标、仿真翻页据此重截当前页）；
  // 章节加载中时由 goto 在 prepare 之后读取最新标注
  setAnnotations(list) {
    state.annotations = list;
    if (!doc || frame.classList.contains("loading")) return;
    marks.sync(!pendingReflow);
    if (!pendingReflow) report();
  },

  // 取出章节里的选区并清除：返回 {chapter, start, end, text}（原文坐标与原文文本）；没有选区或选区不含任何单位时返回 null
  takeSelection() {
    const selection = pageSelection();
    if (!selection || selection.isCollapsed) return null;
    const range = selection.getRangeAt(0);
    const dispStart = offsetAt(doc, range.startContainer, range.startOffset);
    const dispEnd = offsetAt(doc, range.endContainer, range.endOffset);
    const lastRect = Array.from(range.getClientRects()).findLast((rect) =>
      hasArea(rect) && spreadOfRect(rect) === state.spread);
    selection.removeAllRanges();
    if (dispStart >= dispEnd || !lastRect) return null;
    const start = toCanonical(dispStart, "start");
    const end = toCanonical(dispEnd, "end");
    if (start >= end) return null;
    // 原生侧把笔记编辑框指向选区末行
    const rect = shellRect(lastRect);
    return {
      chapter: state.chapterId, start, end, text: canonicalExcerpt(start, end - start), rect, anchors: state.anchors,
      merge: marks.crossPageMerge(dispStart, dispEnd, start, end),
    };
  },

  // 前后翻 delta 页，返回是否落位
  turn(delta) {
    return turn(delta);
  },

  // 离屏渲染：delta 为 0 时直接截取锚点页，否则翻到相邻页。
  // 到书头书尾或被后续导航打断时返回 null
  async peek(position, delta) {
    if (!await goto(position.chapter, position, { silent: true })) return null;
    if (delta !== 0 && !await turn(delta, true)) return null;
    paper.render();
    return progress(false, "turn");
  },

  jump(chapter, anchor) {
    return goto(chapter, anchor || 0, { source: "jump" });
  },

  // 跳到保存的阅读位置：跟随其他设备同步来的进度，或仿真翻页翻完后同步到卷页层停下的那一页
  restore(position, source) {
    return goto(position.chapter, position, { source });
  },

  showSearchHit(chapter, start, end) {
    return goto(chapter, { offset: start }, { source: "jump", searchHit: { start, end } });
  },

  clearSearchHit() {
    marks.setSearchHit(null);
  },

  setActiveHighlight(id) {
    marks.setActive(id);
  },

  setStyle(vars) {
    const changed = Object.keys(vars).filter(key => vars[key] !== state.style[key]);
    Object.assign(state.style, vars);
    if (changed.every(key => PAINT_VARS.has(key))) {
      paper.configure(state.style["--reader-paper"]);
      for (const key of changed) {
        document.documentElement.style.setProperty(key, vars[key]);
        doc?.documentElement.style.setProperty(key, vars[key]);
      }
      if (doc && !pendingReflow && !frame.classList.contains("loading")) {
        if (changed.includes("--reader-paper")) paper.render();
        report();
      }
      return;
    }
    return reflow();
  },
};

// 翻一页，到章首章尾时载入相邻章节；返回是否落位
async function turn(delta, silent = false) {
  const token = state.navId;
  if (pendingReflow) await pendingReflow;
  if (token !== state.navId || frame.classList.contains("loading")) return false;
  reader.clearSearchHit();
  const spread = state.spread + delta;
  if (spread >= 0 && spread < state.spreadCount) {
    settle(spread, null, { silent, source: "turn" });
    return true;
  }
  return goto(state.chapterId + delta, delta > 0 ? 0 : -1, { silent, source: "turn", retain: !silent && navigator.maxTouchPoints > 0 });
}

// 导航，at 为数字（页码）、字符串（锚点）或位置对象；返回是否落位（被后续导航打断时为 false）
async function goto(chapter, at, { searchHit = null, silent = false, forceReload = false, retain = false, source = "layout" } = {}) {
  const path = state.spinePaths[chapter];
  if (path === undefined) return false;
  marks.setSearchHit(searchHit, false);
  publicationNotes.dismiss();
  const token = ++state.navId;

  if (chapter !== state.chapterId || state.loadedConversion !== state.conversion
      || forceReload || frame.classList.contains("loading")) {
    pendingReflow = null;
    if (retain) {
      outgoing = frame;
      frame = outgoing.cloneNode(false);
      outgoing.id = "outgoing";
      outgoing.inert = true;
    }
    frame.classList.add("loading");
    if (!outgoing) clearJustification();
    marks.clear();
    const loaded = await load(new URL(path.split("/").map(encodeURIComponent).join("/"), ROOT));
    if (token !== state.navId) return false;

    doc = loaded;
    state.chapterId = chapter;
    await prepare(doc, token);
    if (token !== state.navId) return false;
    state.loadedConversion = state.conversion;
    state.total = contentLength(doc);
    marks.sync(false);
  } else if (pendingReflow) {
    await pendingReflow;
    if (token !== state.navId) return false;
  }

  if (outgoing) clearJustification(outgoing.contentDocument);
  clearJustification(doc);
  measure();
  // 从保存的位置恢复时沿用原锚点，不重新测量，避免多次恢复逐页回退
  settle(locate(at), isPosition(at) ? at.offset : null, { silent, source });
  frame.classList.remove("loading");
  outgoing?.remove();
  outgoing = null;
  return true;
}

// 把章节载入 iframe；被后续导航打断时由下一次 load 事件唤醒，交给 navId 丢弃
function load(url) {
  return new Promise((resolve) => {
    frame.addEventListener("load", () => resolve(frame.contentDocument), { once: true });
    frame.src = url.href;
    if (!frame.isConnected) outgoing.after(frame);
  });
}

async function applyConversion(doc, token) {
  offsetMap = createOffsetMap();
  canonicalEntries = null;
  if (!state.conversion || !window.webkit?.messageHandlers?.chinese_convert) return;

  const rawUnits = units(doc);
  const snapshot = [];
  const blocks = [];
  const breaks = doc.querySelectorAll("br,hr");
  let nextBreak = 0, owner = null, current = null;

  for (const unit of rawUnits) {
    while (nextBreak < breaks.length
           && (breaks[nextBreak].compareDocumentPosition(unit.node) & Node.DOCUMENT_POSITION_FOLLOWING)) {
      current = null;
      nextBreak++;
    }
    if (!unit.text) {
      current = null;
      continue;
    }
    snapshot.push({ start: unit.start, length: unit.length, data: unit.node.data });
    const parent = unit.node.parentElement;
    if (!parent || parent.closest("script,style,template,[hidden],rt")) {
      current = null;
      continue;
    }
    const block = parent.closest(CONVERSION_BLOCKS);
    if (!current || block !== owner) {
      current = { start: unit.start, text: "", nodes: [] };
      blocks.push(current);
      owner = block;
    }
    const localStart = current.text.length;
    current.text += unit.node.data;
    current.nodes.push({ node: unit.node, localStart, localEnd: current.text.length });
  }

  const activeBlocks = blocks.filter((b) => /\S/.test(b.text));
  if (activeBlocks.length === 0) return;
  const reply = await window.webkit.messageHandlers.chinese_convert.postMessage({
    mode: state.conversion,
    texts: activeBlocks.map((b) => b.text),
  });
  if (token !== state.navId || !reply) return;

  const convertedTexts = reply.texts;
  const blockSpansList = reply.spans;
  if (!Array.isArray(convertedTexts) || convertedTexts.length !== activeBlocks.length) return;

  const globalSpans = [];
  let delta = 0;
  for (let i = 0; i < activeBlocks.length; i++) {
    const block = activeBlocks[i];
    const converted = convertedTexts[i];
    const localSpans = Array.isArray(blockSpansList?.[i]) ? blockSpansList[i] : [];
    const blockCanonStart = block.start;
    const blockDispStart = blockCanonStart + delta;

    for (const s of localSpans) {
      globalSpans.push([
        blockCanonStart + s[0],
        blockCanonStart + s[1],
        blockDispStart + s[2],
        blockDispStart + s[3],
      ]);
    }

    const localMap = createOffsetMap(localSpans);
    const lastIndex = block.nodes.length - 1;
    for (let j = 0; j < block.nodes.length; j++) {
      const entry = block.nodes[j];
      const sliceStart = localMap.toDisplay(entry.localStart, "start");
      const sliceEnd = j === lastIndex
        ? converted.length
        : localMap.toDisplay(entry.localEnd, "start");
      const nextData = converted.slice(sliceStart, sliceEnd);
      if (entry.node.data !== nextData) {
        entry.node.data = nextData;
      }
    }

    delta += converted.length - block.text.length;
  }

  offsetMap = createOffsetMap(globalSpans);
  canonicalEntries = snapshot;
}

// 注入 ReadiumCSS、补齐语言、绑定事件，等样式和资源就绪
async function prepare(doc, token) {
  const root = doc.documentElement;
  if (state.conversion === "toSimplified") {
    root.setAttribute("lang", "zh-Hans");
  } else if (!root.getAttribute("lang") && !root.getAttribute("xml:lang") && state.language) {
    root.setAttribute("lang", state.language);
  }

  state.canonicalTotal = contentLength(doc);
  state.anchors = anchorOffsets(doc, state.tocAnchors[state.chapterId] ?? []);
  const conversionTask = applyConversion(doc, token);

  const head = doc.head ?? root.insertBefore(doc.createElementNS(XHTML_NS, "head"), root.firstChild);
  const unstyled = !doc.querySelector('link[rel~="stylesheet"], style');
  const fonts = stylesheet(doc, "fonts.css");
  const before = stylesheet(doc, "ReadiumCSS-before.css");
  const after = [
    ...(unstyled ? [stylesheet(doc, "ReadiumCSS-default.css")] : []),
    stylesheet(doc, "ReadiumCSS-after.css"),
  ];
  const marksStyle = doc.createElementNS(XHTML_NS, "style");
  marksStyle.textContent = `
    :root.over-highlight { cursor: default; }
    :root[style*="--reader-selection-fill"] ::selection { background: transparent !important; }
    body { widows: 1; orphans: 1; }
    a { -webkit-tap-highlight-color: transparent; }
    rede-line { display: inline !important; position: relative !important; margin: 0 !important; padding: 0 !important; border: 0 !important; background: transparent !important; }
    @layer rede {
      body {
        text-align: justify;
        overflow-wrap: break-word;
      }
      [data-rede-fit-table] {
        width: 100% !important;
        table-layout: fixed !important;
        overflow-wrap: anywhere !important;
      }
      [data-rede-fit-table] :is(td, th) { width: auto !important; }
      [data-rede-indent] { text-indent: var(--rede-indent) !important; }
      [data-rede-list] { padding-inline-start: var(--rede-inset) !important; }
      [data-rede-number] { list-style-type: none !important; }
      [data-rede-label]::before {
        content: counter(list-item) ".\\00a0";
        display: inline-block;
        position: relative;
        top: var(--rede-label-top, 0px);
        text-indent: 0;
        text-align: end;
        white-space: nowrap;
      }
      [data-rede-label="hanging"]::before {
        width: var(--rede-label-width);
        margin-inline-start: calc(-1 * var(--rede-label-width));
      }
      a:link:active { color: LinkText; }
      a:visited:active { color: VisitedText; }
      img, svg, video, object, embed, iframe, canvas, input[type="image"] {
        max-width: min(100%, var(--rede-media-width)) !important;
        max-height: var(--rede-media-height) !important;
      }
    }`;
  head.prepend(fonts, before);
  head.append(...after, marksStyle);

  pad = doc.createElementNS(XHTML_NS, "div");
  pad.style.cssText = "display: none; break-before: column; height: 1px;";
  root.append(pad);

  applyStyle();
  doc.addEventListener("click", onClick);
  watchGestures(doc);
  await waitAssets(doc, [fonts, before, ...after], conversionTask);
  if (token !== state.navId) return;
  doc.addEventListener("load", (event) => {
    if (event.target.localName === "link" || doc.body.contains(event.target)) reflow();
  }, true);
  liftBodyBackground(doc);
  fitTargets = doc.querySelectorAll("ol, table, :is(p, div) > img:first-child");
  fitChapter();
}

// 按 CSS 规范，根元素没有背景时 body 背景提升到画布、按根元素盒子（即一屏）定位，body 自身不再绘制。
// 但根元素分栏后 body 的渲染父节点变成分栏 flow，WebKit 不再跳过 body 自身的背景，于是画两份：
// 画布上一份，body 盒子里再按栏切成碎片一份。这里手动把背景图搬到根元素，只留画布那份。
// 背景色不搬：根元素背景色须保持透明，透出外壳页的背景
const BACKGROUND_PROPS = ["image", "position", "size", "repeat", "origin", "clip", "attachment"]
  .map((name) => `background-${name}`);

function liftBodyBackground(doc) {
  const root = doc.documentElement;
  const view = doc.defaultView;
  const body = view.getComputedStyle(doc.body);
  if (view.getComputedStyle(root).backgroundImage !== "none" || body.backgroundImage === "none") return;
  for (const name of BACKGROUND_PROPS) root.style.setProperty(name, body.getPropertyValue(name));
  doc.body.style.setProperty("background-image", "none", "important");
}

function stylesheet(doc, name) {
  const link = doc.createElementNS(XHTML_NS, "link");
  link.rel = "stylesheet";
  link.href = READIUM_BASE + name;
  return link;
}

function pendingFonts(doc) {
  // WebKit 在布局时才请求正文用到的字体，提前读取 fonts.ready 可能拿到已完成的旧 Promise。
  void doc.body.offsetHeight;
  return doc.fonts.status === "loading" ? doc.fonts.ready : null;
}

async function waitAssets(doc, links, conversionTask) {
  const loaded = (el) => new Promise((resolve) => {
    el.addEventListener("load", resolve, { once: true });
    el.addEventListener("error", resolve, { once: true });
  });
  const images = [...doc.images].filter((img) => !img.complete).map(loaded);
  let timer;
  const timeout = new Promise((resolve) => {
    timer = setTimeout(() => {
      timer = null;
      resolve();
    }, ASSET_TIMEOUT_MS);
  });
  try {
    let styles = Promise.race([Promise.all(links.map(loaded)), timeout]);
    if (doc.images.length) {
      // 避免 WebKit 在分栏样式尚未生效时缓存图片容器的百分比高度。
      const staging = doc.createElementNS(XHTML_NS, "style");
      staging.textContent = ":root { display: none !important; }";
      doc.head.append(staging);
      styles = styles.then(() => staging.remove());
    }
    await Promise.all([conversionTask, styles]);
    // 图片和字体并行加载。等待期间可能再次换字体，按最新样式完成布局。
    let pending = images;
    while (doc === frame.contentDocument) {
      const fonts = pendingFonts(doc);
      if (timer === null) {
        fonts?.then(() => { if (doc === frame.contentDocument) reflow(); });
        break;
      }
      if (!fonts && !pending.length) break;
      await Promise.race([Promise.all([fonts, ...pending]), timeout]);
      pending = [];
    }
  } finally {
    clearTimeout(timer);
  }
}

// 字号比例，即 ReadiumCSS 加在 body 上的 zoom
function fontScale() {
  return parseFloat(state.style["--USER__fontSize"] || "100") / 100;
}

function columnGapPx(columns) {
  if (columns < 2) return 0;
  const ideal = Math.max(frame.clientWidth * COLUMN_GAP_RATIO, COLUMN_GAP_MIN_EM * 16 * fontScale());
  return Math.min(ideal, frame.clientWidth / 3);
}

function columnCount() {
  const preferred = state.style["--rede-columns"];
  if (preferred === "1" || preferred === "2") return Number(preferred);
  const columnEm = (frame.clientWidth - columnGapPx(2)) / 2 / (16 * fontScale());
  return columnEm >= MIN_COLUMN_EM ? 2 : 1;
}

// 嵌入内容的尺寸上限：一栏的内容区，高度留出 5% 给图片所在行的行高。
// 约束写在 prepare 注入的 @layer rede 里，分层的 !important 压过书里所有不分层的声明（含书自己的 !important），
// 且只设上限：放得下一页的元素不受任何影响。
// 上限以页面而非父容器为参照，父容器被书撑得比一栏还宽时图片也不会越界；
// 元素在 body 内会被 zoom 放大，所以预先除以字号比例
const MEDIA_HEIGHT_RATIO = 0.95;

function mediaLimits() {
  const scale = fontScale();
  const width = (frame.clientWidth - (state.columns - 1) * columnGapPx(state.columns)) / state.columns;
  const height = frame.clientHeight * MEDIA_HEIGHT_RATIO;
  return { "--rede-media-width": `${width / scale}px`, "--rede-media-height": `${height / scale}px` };
}

// 把用户设置和版面变量写到外壳页和章节文档的 :root；
// 章节只认 --USER__* / --RS__* / --rede-media-* / --reader-highlight / --reader-note，外壳页只认 --reader-bg，互不干扰
function applyStyle() {
  clearFit();
  publicationNotes.resetFontSize();
  paper.configure(state.style["--reader-paper"]);
  for (const [name, value] of Object.entries(state.style)) {
    document.documentElement.style.setProperty(name, value);
  }
  state.columns = columnCount();
  const vars = {
    ...LAYOUT_VARS,
    ...state.style,
    "--USER__colCount": String(state.columns),
    "--RS__colGap": `${columnGapPx(state.columns)}px`,
    ...mediaLimits(),
  };
  for (const root of [document.documentElement, doc?.documentElement]) {
    if (!root) continue;
    for (const [name, value] of Object.entries(vars)) root.style.setProperty(name, value);
  }
}

let fitted = [];
let fitTargets = [];

function clearFit() {
  for (const [el, name, variable] of fitted) {
    el.removeAttribute(name);
    if (variable) el.style.removeProperty(variable);
  }
  fitted = [];
}

function fitChapter() {
  if (!fitTargets.length) return;
  const scale = fontScale();
  const view = doc.defaultView;
  const width = (stride() / state.columns - columnGapPx(state.columns)) / scale;
  const changes = [];
  const fit = (el, key, value = "", variable, px) => {
    changes.push([el, "data-rede-" + key, variable, value, px]);
  };
  for (const el of fitTargets) {
    if (el.localName === "ol") {
      fitList(el, width, fit);
    } else if (el.localName === "table") {
      if (el.offsetWidth > width + 0.5) fit(el, "fit-table");
    } else {
      const p = el.parentElement;
      if (el.previousSibling?.textContent.trim()) continue;
      const space = Math.max(0, p.clientWidth - el.offsetWidth);
      if (parseFloat(view.getComputedStyle(p).textIndent) > space + 0.5) {
        fit(p, "indent", "", "--rede-indent", space);
      }
    }
  }
  for (const [el, name, variable, value, px] of changes) {
    fitted.push([el, name, variable]);
    el.setAttribute(name, value);
    if (variable) el.style.setProperty(variable, px + "px");
  }
}

function fitList(list, width, fit) {
  const style = el => doc.defaultView.getComputedStyle(el);
  const items = Array.from(list.children).filter(el => el.localName === "li");
  if (!items.length || style(list).direction !== "ltr") return;
  const step = list.reversed ? -1 : 1;
  let number = list.reversed && !list.hasAttribute("start") ? items.length : list.start;
  const inset = parseFloat(style(list).paddingLeft);
  const labels = [];
  let needed = 0;
  let context;
  for (const item of items) {
    if (item.hasAttribute("value")) number = item.value;
    const cs = style(item);
    const first = item.firstElementChild;
    const block = first && (item.firstChild === first || !item.firstChild.textContent.trim()) && style(first).display === "block";
    const host = block ? first : item;
    const extra = block ? parseFloat(style(first).marginLeft) : 0;
    const indent = parseFloat(style(host).textIndent);
    if (cs.listStyleType === "none" && indent < -inset - extra) {
      fit(host, "indent", "", "--rede-indent", -inset - extra);
    }
    if (cs.listStyleType === "decimal" && cs.listStylePosition === "outside" && cs.listStyleImage === "none") {
      context ??= doc.createElementNS(XHTML_NS, "canvas").getContext("2d");
      const font = style(host);
      context.font = font.fontWeight + " " + font.fontSize + " " + font.fontFamily;
      needed = Math.max(needed, context.measureText(number + ". ").width);
      labels.push([item, host, extra]);
    }
    number += step;
  }
  if (needed <= inset || !labels.length) return;
  const compact = width - needed < MIN_LIST_TEXT_EM * parseFloat(style(list).fontSize);
  const padding = compact ? 0 : labels.reduce((pad, [, , extra]) => Math.max(pad, needed - extra), inset);
  fit(list, "list", "", "--rede-inset", padding);
  for (const [item, host] of labels) {
    fit(item, "number");
    fit(host, "label", compact ? "inline" : "hanging", "--rede-label-width", needed);
  }
}

// ---------- 分页 ----------

// 翻页步长 = 一屏宽 + 一个栏间距：每栏后面都跟一个 column-gap，下一屏的首栏从 (栏宽 + 间距) × 栏数 处开始
function stride() {
  return frame.contentWindow.innerWidth + columnGapPx(state.columns);
}

// 双栏时总栏数若为奇数，最后一屏只有半屏宽，浏览器会把滚动夹在半屏处；
// 此时显示补白列凑成整屏
function measure() {
  pad.style.display = "none";
  const gap = columnGapPx(state.columns);
  const columns = Math.round((doc.scrollingElement.scrollWidth + gap) * state.columns / stride());
  pad.style.display = columns % state.columns ? "" : "none";
  state.columnCount = Math.max(1, columns);
  state.spreadCount = Math.max(1, Math.ceil(columns / state.columns));
}

function scrollToSpread(page) {
  state.spread = Math.min(Math.max(page, 0), state.spreadCount - 1);
  frame.contentWindow.scrollTo(state.spread * stride(), 0);
}

// 翻页落位：滚动 + 刷新锚点 + 垂直对齐 + 绘制标注 + 上报进度
function settle(page, offset, { silent, source }) {
  const previousSpread = state.spread;
  clearJustification(doc);
  scrollToSpread(page);
  updatePageRange();
  applyJustification(doc);
  if (state.spread !== previousSpread) {
    publicationNotes.dismiss();
    clearHoverHighlight();
    marks.setActive(null);
    doc.getSelection().removeAllRanges();
  } else {
    pageSelection();
  }
  marks.render();
  state.offset = offset ?? (state.range ? toCanonical(state.range.start, "start") : -1);
  if (!silent) {
    paper.render();
    report(source);
  }
}

function isPosition(at) {
  return at !== null && typeof at === "object";
}

// 把 at（页码、锚点或位置对象）转成具体页码
function locate(at) {
  if (typeof at === "number") return at < 0 ? state.spreadCount + at : at;

  if (isPosition(at)) {
    const spread = spreadAt(toDisplay(at.offset, "start"));
    return spread >= 0 ? spread : Math.round((at.ratio || 0) * (state.spreadCount - 1));
  }

  const rect = findAnchor(doc, at)?.getClientRects()[0];
  return rect ? spreadOfRect(rect) : 0;
}

// 章节视口矩形 → 外壳页坐标（即 WebView 坐标）
function shellRect(rect) {
  const origin = frame.getBoundingClientRect();
  return { x: rect.left + origin.left, y: rect.top + origin.top, width: rect.width, height: rect.height };
}

function columnOfRect(rect) {
  if (state.columns < 2) return 0;
  const center = rect.left + rect.width / 2;
  const width = frame.contentWindow.innerWidth;
  if (center >= 0 && center < width) return center < width / 2 ? 0 : 1;
  return (center + frame.contentWindow.scrollX) % stride() < width / 2 ? 0 : 1;
}

// 只允许跨过排版折叠的 HTML 空白，保留标点、可见空格和媒体形成的间隔。
function gapIsCollapsedWhitespace(start, end) {
  if (start === end) return true;
  const range = doc.createRange();
  for (const { node, start: offset, length, text } of unitsFrom(doc, start)) {
    if (offset >= end) break;
    if (!text) return false;

    const from = Math.max(0, start - offset);
    const to = Math.min(length, end - offset);
    if (/[^ \t\r\n\f]/.test(node.data.slice(from, to))) return false;
    range.setStart(node, from);
    range.setEnd(node, to);
    if (Array.from(range.getClientRects()).some(hasArea)) return false;
  }
  return true;
}

function hasArea(rect) {
  return rect.width > 0 && rect.height > 0;
}

// 矩形 → 页码（矩形是章节视口坐标，加上横向滚动量得到文档坐标）
function spreadOfRect(rect) {
  const offset = rect.left + frame.contentWindow.scrollX;
  return Math.floor((offset + 1) / stride());
}

// 偏移 → 页码：不可见的单位（折叠的空白、隐藏元素）沿用其后第一个可见单位的页码，
// 保证页码随偏移量单调非递减；其后再无可见单位返回 -1
function spreadAt(offset) {
  if (offset < 0) return -1;
  const range = doc.createRange();
  for (const { node, start, length, text } of unitsFrom(doc, offset)) {
    if (!text) {
      const rect = node.getClientRects()[0];
      if (rect) return spreadOfRect(rect);
      continue;
    }
    range.selectNodeContents(node);
    if (range.getClientRects().length === 0) continue;  // 整个节点不渲染，直接跳过
    for (let i = Math.max(offset - start, 0); i < length; i++) {
      range.setStart(node, i);
      range.setEnd(node, i + 1);
      const rect = Array.from(range.getClientRects()).find(hasArea);
      if (rect) return spreadOfRect(rect);
    }
  }
  return -1;
}

// 二分查找第 spread 页的第一个单位（spreadAt 单调，-1 只出现在章末）
function spreadStart(spread) {
  let lo = 0, hi = state.total - 1, found = -1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    const s = spreadAt(mid);
    if (s >= 0 && s < spread) lo = mid + 1;
    else { if (s >= 0) found = mid; hi = mid - 1; }
  }
  return found;
}

// 当前页的坐标区间 [start, end)；页上没有任何可见单位时为 null
function pageRange(spread = state.spread) {
  const start = spreadStart(spread);
  if (start < 0 || spreadAt(start) !== spread) return null;
  const next = spread + 1 < state.spreadCount ? spreadStart(spread + 1) : -1;
  return { start, end: next < 0 ? state.total : next };
}

function updatePageRange() {
  state.range = pageRange();
  selectionBounds = null;
}

function progress(includeLayout, source) {
  const canonicalStart = state.range ? toCanonical(state.range.start, "start") : null;
  const base = {
    source,
    hasSearchHit: marks.getSearchHit() !== null,
    chapter: state.chapterId,
    offset: state.offset,
    total: state.canonicalTotal,
    ratio: state.spreadCount > 1 ? state.spread / (state.spreadCount - 1) : 0,
    page: state.spread,
    pageCount: state.spreadCount,
    anchors: state.anchors,
    start: canonicalStart,
    excerpt: canonicalStart !== null ? canonicalExcerpt(canonicalStart, EXCERPT_LENGTH) : "",
    bookmarks: pageBookmarks(),
  };
  if (!includeLayout) return base;
  const rect = frame.getBoundingClientRect();
  return {
    ...base,
    viewport: {
      columns: state.columns,
      contentLeft: rect.left,
      contentRight: rect.right,
      contentTop: rect.top,
      contentBottom: rect.bottom,
      width: window.innerWidth,
    },
    highlights: marks.pageAnchors(),
  };
}

const EXCERPT_LENGTH = 60;

// 本页上的书签 id
function pageBookmarks() {
  const range = state.range;
  if (!range) return [];
  return state.annotations
    .filter((b) => {
      if (b.kind !== "bookmark" || b.chapter !== state.chapterId) return false;
      const pos = toDisplay(b.start, "start");
      return pos >= range.start && pos < range.end;
    })
    .map((b) => b.id);
}

// 上报进度给 Swift
function report(source = "layout") {
  const info = progress(true, source);
  window.webkit?.messageHandlers?.reading_progress?.postMessage(info);
}

// 窗口缩放、改设置、图片加载后重新测量，回到锚点所在页并上报新页码；锚点本身不重算，所以反复缩放不会累积漂移
function reflow() {
  publicationNotes.dismiss();
  applyStyle();
  if (!doc || frame.classList.contains("loading")) return;
  if (pendingReflow) return pendingReflow;
  let savedSelection = null;
  const sel = doc.getSelection();
  if (sel && !sel.isCollapsed && sel.rangeCount > 0) {
    const r = sel.getRangeAt(0);
    const start = offsetAt(doc, r.startContainer, r.startOffset);
    const end = offsetAt(doc, r.endContainer, r.endOffset);
    if (start < end) savedSelection = { start, end };
  }
  clearJustification(doc);
  return layoutAtAnchor(savedSelection);
}

function layoutAtAnchor(savedSelection) {
  const fonts = pendingFonts(doc);
  if (fonts) {
    const task = fonts.then(() => {
      if (pendingReflow !== task) return;
      pendingReflow = null;
      return layoutAtAnchor(savedSelection);
    });
    pendingReflow = task;
    return task;
  }
  fitChapter();
  measure();
  const spread = spreadAt(toDisplay(state.offset, "start"));
  scrollToSpread(spread >= 0 ? spread : state.spread);
  updatePageRange();
  applyJustification(doc);
  paper.render();
  if (savedSelection) {
    const sel = doc.getSelection();
    const [restored] = rangesOf(doc, [savedSelection]);
    sel.removeAllRanges();
    sel.addRange(restored);
  }
  pageSelection();
  marks.render();
  report();
}

const publicationNotes = (() => {
  let noteRequest = 0;
  let noteActive = false;
  let noteDocument = null;
  let chapterFontSize = null;

  function mainTextFontSize() {
    if (chapterFontSize !== null) return chapterFontSize;

    const counts = new Map();
    for (const { node, text } of units(doc)) {
      if (!text) continue;
      const length = node.data.replace(/\s+/gu, "").length;
      if (!length) continue;
      const element = node.parentElement;
      if (element.closest("sup, sub, rt, rp") ||
          !element.checkVisibility({ visibilityProperty: true, opacityProperty: true })) continue;
      if (ancestor(element, el => noteGroup(el) || noteEntry(el) || hasMeaning(el, "noteref", "biblioref"))) continue;
      const size = parseFloat(doc.defaultView.getComputedStyle(element).fontSize);
      if (size > 0) counts.set(size, (counts.get(size) ?? 0) + length);
    }

    let dominant = parseFloat(doc.defaultView.getComputedStyle(doc.body).fontSize);
    let maxCount = 0;
    for (const [size, count] of counts) {
      if (count > maxCount) {
        dominant = size;
        maxCount = count;
      }
    }
    chapterFontSize = dominant * fontScale();
    return chapterFontSize;
  }

  function dismiss() {
    ++noteRequest;
    if (noteActive) {
      noteActive = false;
      window.webkit.messageHandlers.gesture.postMessage({ type: "dismissPublicationNote" });
    }
  }

  function hasMeaning(element, ...names) {
    const types = element.getAttributeNS("http://www.idpf.org/2007/ops", "type") || element.getAttribute("epub:type");
    const tokens = ((types || "") + " " + (element.getAttribute("role") || "")).split(/\s+/);
    return names.some(name => tokens.includes(name) || tokens.includes("doc-" + name));
  }

  function noteGroup(element) {
    return hasMeaning(element, "footnotes", "endnotes", "bibliography");
  }

  function noteEntry(element) {
    return hasMeaning(element, "footnote", "endnote", "biblioentry");
  }

  function ancestor(element, matches) {
    for (let node = element; node; node = node.parentElement) {
      if (matches(node)) return node;
    }
    return null;
  }

  async function documentForNote(path) {
    if (path === state.spinePaths[state.chapterId]) return doc;
    if (noteDocument?.path === path) return noteDocument.document;
    const resource = await window.webkit.messageHandlers.publicationDocument.postMessage(path);
    if (!resource) return null;
    const document = new DOMParser().parseFromString(resource.source, resource.type);
    if (document.querySelector("parsererror")) return null;
    noteDocument = { path, document };
    return document;
  }

  function noteRuns(root) {
    const runs = [];
    let lineBreak = false;
    function visit(node, bold, italic, link) {
      if (node.nodeType === Node.TEXT_NODE) {
        let text = node.data.replace(/[\t\r\n ]+/g, " ");
        if (lineBreak || !runs.length) text = text.trimStart();
        if (!text) return;
        if (lineBreak && runs.length) text = "\n" + text;
        runs.push({ text, bold, italic, link });
        lineBreak = false;
        return;
      }
      if (node.nodeType !== Node.ELEMENT_NODE || node.matches("script,style,template")) return;
      const block = node.matches("p,div,li,blockquote,br");
      if (block) lineBreak = true;
      if (node.matches("a[href]") && /^(https?:|mailto:)/i.test(node.getAttribute("href"))) {
        link = node.getAttribute("href");
      }
      for (const child of node.childNodes) {
        visit(child, bold || node.matches("b,strong"), italic || node.matches("em,i"), link);
      }
      if (block) lineBreak = true;
    }
    visit(root, false, false, null);
    return runs;
  }

  function linksBackToSource(root, url, link) {
    const sourcePath = new URL(doc.URL).pathname;
    for (const a of root.querySelectorAll("a[href]")) {
      const back = URL.parse(a.getAttribute("href"), url);
      if (!back?.hash || back.protocol !== ROOT.protocol || back.host !== ROOT.host ||
          back.pathname !== sourcePath) continue;
      let source;
      try { source = findAnchor(doc, decodeURIComponent(back.hash.slice(1))); }
      catch { continue; }
      if (source && (source.contains(link) || link.contains(source))) return true;
    }
    return false;
  }

  function resolveNote(link, target, url, chapter, explicit, marker) {
    const entry = ancestor(target, noteEntry);
    const group = ancestor(target, noteGroup);
    const root = entry || (group && target.closest("li")) || target.closest("li,aside,p,dd,div");
    if (!root || root === group || noteGroup(root) || root.matches("body,section") ||
        root.querySelector("table,math,svg,img,video,audio,figure,h1,h2,h3,h4,h5,h6,li")) return null;
    if (!entry && root.matches("div") && (root !== target || !explicit || root.querySelectorAll("p").length > 1)) return null;
    if (!entry && root.matches("aside") && root.querySelectorAll("p[id]").length > 1) return null;
    if (!explicit && !entry && !group) {
      if (!marker || target.closest("sup") || target.querySelector("sup")) return null;
      if (chapter >= 0 && chapter < state.chapterId) return null;
      if (chapter === state.chapterId && !(link.compareDocumentPosition(target) & Node.DOCUMENT_POSITION_FOLLOWING)) return null;
      if (!linksBackToSource(root, url, link)) return null;
    }
    const runs = noteRuns(root);
    if (!runs.length) return null;
    const bibliography = hasMeaning(link, "biblioref") || hasMeaning(root, "biblioentry") ||
      (group && hasMeaning(group, "bibliography"));
    return { runs, title: bibliography ? "参考文献" : null };
  }

  function noteMarkerRects(link, image) {
    if (image) return [...image.getClientRects()].filter(hasArea);
    const range = doc.createRange();
    range.selectNodeContents(link);
    return lineRects(range).map(({ left, top, right, bottom }) =>
      new DOMRect(left, top, right - left, bottom - top));
  }

  function reference(link, anchor) {
    if (!anchor || hasMeaning(link, "backlink") || link.closest("nav") ||
        ancestor(link, noteGroup) || ancestor(link, noteEntry)) return null;
    const explicit = hasMeaning(link, "noteref", "biblioref");
    const label = link.textContent.trim();
    const image = link.querySelector("img");
    const marker = (!label && image) || link.closest("sup") || link.querySelector("sup") ||
      /^(?:[①-⑳㉑-㉟㊱-㊿]|[\[【〔（(]?(?:注|註)?[0-9一二三四五六七八九十百]+[\]】〕）)]?|[*†‡]+)$/u.test(label);
    if (!explicit && !marker && !/^(?:fn|note|endnote|footnote)[-_\d]/i.test(anchor)) return null;
    return { link, anchor, explicit, marker, image };
  }

  async function open(event, reference, { url, path, chapter }) {
    const { link, anchor, explicit, marker, image } = reference;
    const id = noteRequest;
    const targetDoc = await documentForNote(path);
    if (id !== noteRequest) return;
    const target = targetDoc && findAnchor(targetDoc, anchor);
    const note = target ? resolveNote(link, target, url, chapter, explicit, marker) : null;
    const rects = noteMarkerRects(link, image);
    const rect = rects.find(r => r.left <= event.clientX && r.right >= event.clientX &&
      r.top <= event.clientY && r.bottom >= event.clientY) || rects[0];

    let content;
    if (rect && note) {
      content = {
        ...note,
        chapter: chapter >= 0 && (targetDoc !== doc || target.getClientRects().length) ? chapter : null,
        converted: targetDoc === doc && !!state.loadedConversion,
      };
    } else if (rect && !target && (explicit || targetDoc)) {
      content = {
        title: "无法定位引用",
        runs: [{ text: "书中未找到对应的内容。", bold: false, italic: false }],
        converted: true,
      };
    } else {
      followLink(chapter, anchor);
      return;
    }

    noteActive = true;
    window.webkit.messageHandlers.gesture.postMessage({
      type: "publicationNote", id, rect: shellRect(rect), anchor, textFontSize: mainTextFontSize(), ...content,
    });
  }

  return {
    reference, open, dismiss,
    cancelPending() { ++noteRequest; },
    resetFontSize() { chapterFontSize = null; },
  };
})();

function followLink(chapter, anchor) {
  if (chapter >= 0) {
    window.webkit.messageHandlers.gesture.postMessage({ type: "link", chapter, anchor });
  }
}

function onClick(event) {
  const link = event.target.closest("a[href]");
  if (!link) return;
  if (hadSelectionOnMouseDown || !doc.getSelection().isCollapsed) {
    event.preventDefault();
    return;
  }
  publicationNotes.dismiss();

  let url, path, anchor;
  try {
    url = new URL(link.getAttribute("href"), doc.baseURI);
    path = decodeURIComponent(url.pathname.slice(1));
    anchor = decodeURIComponent(url.hash.slice(1));
  } catch {
    event.preventDefault();
    return;
  }
  if (url.protocol !== ROOT.protocol || url.host !== ROOT.host) return;

  event.preventDefault();
  const chapter = state.spinePaths.indexOf(path);
  const reference = publicationNotes.reference(link, anchor);
  if (reference) return publicationNotes.open(event, reference, { url, path, chapter });
  followLink(chapter, anchor);
}

// ---------- 手势 ----------

// 约束原生选区而非只截断标注偏移，让拖选、复制和标注使用相同范围。
function pageSelection() {
  if (!doc || frame.classList.contains("loading")) return null;
  const selection = doc.getSelection();
  if (selection.isCollapsed) return selection;

  if (!state.range) {
    selection.removeAllRanges();
    return selection;
  }

  const bounds = selectionBounds ??= rangesOf(doc, [state.range])[0];
  const { anchorNode, anchorOffset, focusNode, focusOffset } = selection;
  const anchorSide = bounds.comparePoint(anchorNode, anchorOffset);
  const focusSide = bounds.comparePoint(focusNode, focusOffset);
  if (anchorSide === 0 && focusSide === 0) return selection;

  if (anchorSide === focusSide) {
    selection.removeAllRanges();
  } else {
    const point = (side, node, offset) => {
      if (side < 0) return [bounds.startContainer, bounds.startOffset];
      if (side > 0) return [bounds.endContainer, bounds.endOffset];
      return [node, offset];
    };
    selection.setBaseAndExtent(...point(anchorSide, anchorNode, anchorOffset),
                               ...point(focusSide, focusNode, focusOffset));
  }
  return selection;
}

// 外壳页和每个章节文档各自绑定：iframe 里的事件不会冒泡到外壳页，上下页边距上的点击落在外壳页
function watchGestures(target) {
  target.addEventListener("click", onTap);
  target.addEventListener("contextmenu", onContextMenu);
  if (target !== document) {
    target.addEventListener("mousedown", onMouseDown);
    target.addEventListener("pointermove", onPointerMove);
    target.addEventListener("pointerleave", clearHoverHighlight);
  }
  target.addEventListener("selectionchange", () => {
    if (target !== document && target !== doc) return;
    reportSelection(target);
  });
  // 换章后旧文档里的选区随之消失，不会再触发 selectionchange
  reportSelection(target);
}

function clearHoverHighlight() {
  doc?.documentElement?.classList.remove("over-highlight");
}

function onPointerMove(event) {
  if (event.pointerType === "touch") return;
  const over = marks.hasVisible() && event.buttons === 0
    && !event.target.closest("a[href]")
    && Boolean(marks.hitTest(event.clientX, event.clientY));
  doc.documentElement.classList.toggle("over-highlight", over);
}

function onMouseDown() {
  hadSelectionOnMouseDown = !doc.getSelection().isCollapsed;
}

function selectionRect(selection) {
  if (!selection || selection.isCollapsed || selection.rangeCount === 0) return null;
  const rects = Array.from(selection.getRangeAt(0).getClientRects())
    .filter((r) => hasArea(r) && spreadOfRect(r) === state.spread);
  if (rects.length === 0) return null;
  let left = Infinity, top = Infinity, right = -Infinity, bottom = -Infinity;
  for (const r of rects) {
    left = Math.min(left, r.left);
    top = Math.min(top, r.top);
    right = Math.max(right, r.right);
    bottom = Math.max(bottom, r.bottom);
  }
  return shellRect({ left, top, width: right - left, height: bottom - top });
}

// 有选区时拖动是在调整选区，原生侧据此不把下滑当作关闭
function reportSelection(target) {
  const selection = target === doc ? pageSelection() : target.getSelection();
  const active = selection != null && !selection.isCollapsed;
  if (target === doc) {
    marks.setSelection(active ? selection.getRangeAt(0) : null);
  }
  const rect = active && target === doc ? selectionRect(selection) : null;
  window.webkit?.messageHandlers?.gesture?.postMessage({
    type: "selection",
    active,
    rect,
  });
}

// 原生侧在右键菜单打开时同步补充菜单项，所以在 contextmenu 事件里先上报命中的高亮和选区状态。
// 事件派发在菜单交给原生侧之前，两条消息走同一 IPC 通道，菜单打开时原生侧已收到本消息；
// 右键未选中的高亮时清除 WebKit 自动选中的局部词，原生侧直接拷贝完整高亮文本
function onContextMenu(event) {
  const hit = event.view === window ? null : marks.hitTest(event.clientX, event.clientY);
  const hadSelection = hadSelectionOnMouseDown;
  hadSelectionOnMouseDown = false;
  if (hit && !hadSelection) doc.getSelection().removeAllRanges();
  const selection = event.currentTarget === doc ? pageSelection() : event.view.getSelection();
  window.webkit?.messageHandlers?.gesture?.postMessage({
    type: "context",
    highlight: hit ? { id: hit.id, rect: shellRect(hit.rect) } : null,
    selecting: selection != null && !selection.isCollapsed,
  });
}

// 点在链接上交给 onClick 和原生导航；有选区时这次点击是在取消选中，都不上报。
// 点在高亮上上报高亮及其行矩形（外壳页坐标，即 WebView 坐标），不再当作翻页点击
function onTap(event) {
  const hadSelection = hadSelectionOnMouseDown;
  hadSelectionOnMouseDown = false;
  if (event.detail > 1 || hadSelection || event.target.closest("a[href]") || !event.view.getSelection().isCollapsed) return;
  publicationNotes.cancelPending();
  const inChapter = event.view !== window;
  const origin = inChapter ? frame.getBoundingClientRect() : { left: 0, top: 0 };
  const hit = inChapter ? marks.hitTest(event.clientX, event.clientY) : null;
  if (hit) {
    window.webkit?.messageHandlers?.gesture?.postMessage({ type: "highlight", id: hit.id, rect: shellRect(hit.rect) });
    return;
  }
  window.webkit?.messageHandlers?.gesture?.postMessage({
    type: "tap",
    x: (event.clientX + origin.left) / window.innerWidth,
  });
}
