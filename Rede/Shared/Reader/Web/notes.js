"use strict";

const publicationNotes = (() => {
  let noteRequest = 0;
  let noteActive = false;
  let noteDocument = null;
  let chapterFontSize = null;

  function mainTextFontSize(doc) {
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

  async function documentForNote(path, doc, currentPath) {
    if (path === currentPath) return doc;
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
    const doc = link.ownerDocument;
    const sourceURL = new URL(doc.URL);
    for (const a of root.querySelectorAll("a[href]")) {
      const back = URL.parse(a.getAttribute("href"), url);
      if (!back?.hash || back.protocol !== sourceURL.protocol || back.host !== sourceURL.host ||
          back.pathname !== sourceURL.pathname) continue;
      let source;
      try { source = findAnchor(doc, decodeURIComponent(back.hash.slice(1))); }
      catch { continue; }
      if (source && (source.contains(link) || link.contains(source))) return true;
    }
    return false;
  }

  function resolveNote({ link, explicit, marker }, target, { url, chapter }, currentChapter) {
    const entry = ancestor(target, noteEntry);
    const group = ancestor(target, noteGroup);
    const root = entry || (group && target.closest("li")) || target.closest("li,aside,p,dd,div");
    if (!root || root === group || noteGroup(root) || root.matches("body,section") ||
        root.querySelector("table,math,svg,img,video,audio,figure,h1,h2,h3,h4,h5,h6,li")) return null;
    if (!entry && root.matches("div") && (root !== target || !explicit || root.querySelectorAll("p").length > 1)) return null;
    if (!entry && root.matches("aside") && root.querySelectorAll("p[id]").length > 1) return null;
    if (!explicit && !entry && !group) {
      if (!marker || target.closest("sup") || target.querySelector("sup")) return null;
      if (chapter >= 0 && chapter < currentChapter) return null;
      if (chapter === currentChapter && !(link.compareDocumentPosition(target) & Node.DOCUMENT_POSITION_FOLLOWING)) return null;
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
    const range = link.ownerDocument.createRange();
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

  async function open(event, reference, destination, current) {
    const { link, anchor, explicit, image } = reference;
    const { path, chapter } = destination;
    const doc = link.ownerDocument;
    const id = noteRequest;
    const targetDoc = await documentForNote(path, doc, current.path);
    if (id !== noteRequest) return "cancelled";
    const target = targetDoc && findAnchor(targetDoc, anchor);
    const note = target ? resolveNote(reference, target, destination, current.chapter) : null;
    const rects = noteMarkerRects(link, image);
    const rect = rects.find(r => r.left <= event.clientX && r.right >= event.clientX &&
      r.top <= event.clientY && r.bottom >= event.clientY) || rects[0];

    let content;
    if (rect && note) {
      content = {
        ...note,
        chapter: chapter >= 0 && (targetDoc !== doc || target.getClientRects().length) ? chapter : null,
        converted: targetDoc === doc && current.converted,
      };
    } else if (rect && !target && (explicit || targetDoc)) {
      content = {
        title: "无法定位引用",
        runs: [{ text: "书中未找到对应的内容。", bold: false, italic: false }],
        converted: true,
      };
    } else {
      return "follow";
    }

    noteActive = true;
    window.webkit.messageHandlers.gesture.postMessage({
      type: "publicationNote", id, rect: shellRect(rect), anchor, textFontSize: mainTextFontSize(doc), ...content,
    });
    return "shown";
  }

  return {
    reference, open, dismiss,
    cancelPending() { ++noteRequest; },
    resetFontSize() { chapterFontSize = null; },
  };
})();
