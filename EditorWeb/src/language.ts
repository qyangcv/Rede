import { css } from "@codemirror/lang-css";
import { html } from "@codemirror/lang-html";
import { xml } from "@codemirror/lang-xml";
import type { Extension } from "@codemirror/state";
import type { EditorLanguage } from "./types.js";

export function normalizeLanguage(language?: string, path?: string): EditorLanguage {
  const normalized = (language ?? "").trim().toLowerCase();

  if (normalized === "xhtml" || normalized === "application/xhtml+xml") {
    return "xhtml";
  }
  if (normalized === "html" || normalized === "text/html") {
    return "html";
  }
  if (
    normalized === "xml" ||
    normalized === "opf" ||
    normalized === "ncx" ||
    normalized === "svg" ||
    normalized === "application/xml" ||
    normalized === "text/xml" ||
    normalized === "application/oebps-package+xml" ||
    normalized === "application/x-dtbncx+xml" ||
    normalized === "image/svg+xml" ||
    normalized.endsWith("+xml")
  ) {
    return "xml";
  }
  if (normalized === "css" || normalized === "text/css") {
    return "css";
  }
  if (normalized === "plain" || normalized === "text" || normalized === "text/plain") {
    return "plain";
  }

  const lowerPath = (path ?? "").trim().toLowerCase();
  if (lowerPath.endsWith(".xhtml") || lowerPath.endsWith(".xht")) {
    return "xhtml";
  }
  if (lowerPath.endsWith(".html") || lowerPath.endsWith(".htm")) {
    return "html";
  }
  if (lowerPath.endsWith(".css")) {
    return "css";
  }
  if (
    lowerPath.endsWith(".xml") ||
    lowerPath.endsWith(".opf") ||
    lowerPath.endsWith(".ncx") ||
    lowerPath.endsWith(".svg")
  ) {
    return "xml";
  }
  return "plain";
}

export function isBlockMappedLanguage(language: EditorLanguage): boolean {
  return language === "xhtml" || language === "html";
}

export function languageExtension(language: EditorLanguage): Extension {
  switch (language) {
    case "xhtml":
      return html({
        matchClosingTags: true,
        selfClosingTags: true,
        autoCloseTags: true,
      });
    case "html":
      return html({
        matchClosingTags: true,
        selfClosingTags: false,
        autoCloseTags: true,
      });
    case "xml":
      return xml();
    case "css":
      return css();
    case "plain":
      return [];
  }
}
