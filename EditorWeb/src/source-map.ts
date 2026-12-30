import type { SyntaxNode } from "@lezer/common";
import { parser as htmlParser } from "@lezer/html";
import { parser as xmlParser } from "@lezer/xml";
import type { PreviewBlock, PreviewProjectionResult } from "./types.js";

const BLOCK_TAGS = new Set<string>([
  "h1",
  "h2",
  "h3",
  "h4",
  "h5",
  "h6",
  "p",
  "div",
  "li",
  "blockquote",
  "pre",
  "figure",
  "figcaption",
  "table",
  "tr",
  "td",
  "th",
  "section",
  "article",
  "aside",
  "hr",
]);

const SKIP_CONTAINER_TAGS = new Set<string>([
  "head",
  "script",
  "style",
  "template",
  "svg",
]);

interface TextEdit {
  from: number;
  to: number;
  insert: string;
}

function localTagName(raw: string): string {
  const colonIdx = raw.indexOf(":");
  const local = colonIdx >= 0 ? raw.slice(colonIdx + 1) : raw;
  return local.toLowerCase();
}

function inspectOpeningTag(
  elementNode: SyntaxNode,
  text: string,
): {
  tagName: string;
  isSelfClosing: boolean;
  closeNode: SyntaxNode | null;
  existingBlockAttr: SyntaxNode | null;
  hasTagError: boolean;
} | null {
  const tagNode = elementNode.firstChild;
  if (!tagNode || (tagNode.name !== "OpenTag" && tagNode.name !== "SelfClosingTag")) {
    return null;
  }

  let tagName: string | null = null;
  let closeNode: SyntaxNode | null = null;
  let existingBlockAttr: SyntaxNode | null = null;
  let hasTagError = false;

  for (let child = tagNode.firstChild; child; child = child.nextSibling) {
    if (child.type.isError) {
      hasTagError = true;
      continue;
    }
    if (child.name === "TagName" && tagName === null) {
      tagName = localTagName(text.slice(child.from, child.to));
    } else if (child.name === "EndTag" || child.name === "SelfCloseEndTag") {
      closeNode = child;
    } else if (child.name === "Attribute") {
      const attrNameNode = child.getChild("AttributeName");
      if (attrNameNode) {
        const attrName = text.slice(attrNameNode.from, attrNameNode.to).toLowerCase();
        if (attrName === "data-rede-block") {
          existingBlockAttr = child;
        }
      }
    }
  }

  if (!tagName) {
    return null;
  }

  return {
    tagName,
    isSelfClosing: tagNode.name === "SelfClosingTag",
    closeNode,
    existingBlockAttr,
    hasTagError,
  };
}

function isValidTagClose(closeNode: SyntaxNode | null, text: string): closeNode is SyntaxNode {
  if (!closeNode || closeNode.to <= closeNode.from) {
    return false;
  }
  const token = text.slice(closeNode.from, closeNode.to);
  return token === ">" || token === "/>";
}

function parseBlocksAndEdits(
  text: string,
  isXHTML: boolean,
  collectEdits: boolean,
): { blocks: PreviewBlock[]; edits: TextEdit[]; hasSyntaxError: boolean } {
  const tree = isXHTML ? xmlParser.parse(text) : htmlParser.parse(text);
  const blocks: PreviewBlock[] = [];
  const edits: TextEdit[] = [];
  const skipStack: boolean[] = [];
  let skipDepth = 0;
  let hasSyntaxError = false;

  tree.iterate({
    enter(nodeRef) {
      if (
        nodeRef.type.isError ||
        nodeRef.name === "MismatchedCloseTag" ||
        (isXHTML && nodeRef.name === "MissingCloseTag")
      ) {
        hasSyntaxError = true;
        return;
      }

      if (nodeRef.name !== "Element") {
        return;
      }

      const info = inspectOpeningTag(nodeRef.node, text);
      const entersSkip = info !== null && !info.isSelfClosing && SKIP_CONTAINER_TAGS.has(info.tagName);
      skipStack.push(entersSkip);
      if (entersSkip) {
        skipDepth += 1;
        return;
      }

      if (skipDepth > 0 || !info || !BLOCK_TAGS.has(info.tagName)) {
        return;
      }

      if (info.hasTagError || !isValidTagClose(info.closeNode, text)) {
        return;
      }

      const id = `b${blocks.length}`;
      blocks.push({
        id,
        tag: info.tagName,
        from: nodeRef.from,
        to: nodeRef.to,
      });

      if (collectEdits) {
        if (info.existingBlockAttr) {
          edits.push({
            from: info.existingBlockAttr.from,
            to: info.existingBlockAttr.to,
            insert: `data-rede-block="${id}"`,
          });
        } else {
          const insertPos = info.closeNode.from;
          const prevChar = insertPos > 0 ? text[insertPos - 1] : "";
          const prefix = prevChar === " " || prevChar === "\t" || prevChar === "\n" ? "" : " ";
          edits.push({
            from: insertPos,
            to: insertPos,
            insert: `${prefix}data-rede-block="${id}"`,
          });
        }
      }
    },
    leave(nodeRef) {
      if (nodeRef.name !== "Element") {
        return;
      }
      const exitedSkip = skipStack.pop();
      if (exitedSkip) {
        skipDepth -= 1;
      }
    },
  });

  return { blocks, edits, hasSyntaxError };
}

function applyTextEdits(text: string, edits: readonly TextEdit[]): string {
  if (edits.length === 0) {
    return text;
  }

  const parts: string[] = [];
  let cursor = 0;

  for (const edit of edits) {
    if (edit.from < cursor) {
      continue;
    }
    if (edit.from > cursor) {
      parts.push(text.slice(cursor, edit.from));
    }
    parts.push(edit.insert);
    cursor = edit.to;
  }

  if (cursor < text.length) {
    parts.push(text.slice(cursor));
  }

  return parts.join("");
}

export function buildPreviewProjection(
  entryID: string,
  projectionRevision: number,
  text: string,
  isXHTML: boolean,
  docGeneration: number | null = null,
  docRevision: number | null = null,
): PreviewProjectionResult {
  const { blocks, edits, hasSyntaxError } = parseBlocksAndEdits(text, isXHTML, true);
  const html = applyTextEdits(text, edits);

  return {
    entryID,
    revision: projectionRevision,
    projectionRevision,
    docGeneration,
    docRevision,
    html,
    blocks,
    hasSyntaxError,
  };
}

export function extractBlocks(text: string, isXHTML: boolean): PreviewBlock[] {
  return parseBlocksAndEdits(text, isXHTML, false).blocks;
}

export function findBlockAtOffset(blocks: readonly PreviewBlock[], offset: number): string | null {
  let best: PreviewBlock | null = null;
  let bestSpan = Infinity;

  for (let i = 0; i < blocks.length; i += 1) {
    const block = blocks[i]!;
    if (block.from > offset) {
      break;
    }
    if (offset <= block.to) {
      const span = block.to - block.from;
      if (span <= bestSpan) {
        best = block;
        bestSpan = span;
      }
    }
  }

  return best ? best.id : null;
}
