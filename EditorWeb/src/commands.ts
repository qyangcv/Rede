import { redo, selectAll, undo } from "@codemirror/commands";
import { foldAll, unfoldAll } from "@codemirror/language";
import {
  closeSearchPanel,
  findNext,
  findPrevious,
  getSearchQuery,
  openSearchPanel,
  replaceAll,
  replaceNext,
  SearchQuery,
  setSearchQuery,
} from "@codemirror/search";
import { EditorSelection } from "@codemirror/state";
import { EditorView } from "@codemirror/view";
import type { CommandResult, EditorCommandName } from "./types.js";

function clamp(value: number, min: number, max: number): number {
  return Math.min(Math.max(value, min), max);
}

function applySearchQueryFromPayload(view: EditorView, payload?: Record<string, unknown>): boolean {
  if (!payload) {
    return false;
  }
  const hasQuery = typeof payload.query === "string";
  const hasReplace = typeof payload.replace === "string";
  const hasCase = typeof payload.caseSensitive === "boolean";
  const hasRegexp = typeof payload.regexp === "boolean";
  const hasWholeWord = typeof payload.wholeWord === "boolean";

  if (!hasQuery && !hasReplace && !hasCase && !hasRegexp && !hasWholeWord) {
    return false;
  }

  const current = getSearchQuery(view.state);
  const next = new SearchQuery({
    search: hasQuery ? (payload.query as string) : current.search,
    replace: hasReplace ? (payload.replace as string) : current.replace,
    caseSensitive: hasCase ? (payload.caseSensitive as boolean) : current.caseSensitive,
    regexp: hasRegexp ? (payload.regexp as boolean) : current.regexp,
    wholeWord: hasWholeWord ? (payload.wholeWord as boolean) : current.wholeWord,
  });

  view.dispatch({ effects: setSearchQuery.of(next) });
  return true;
}

export function runEditorCommand(
  view: EditorView,
  command: EditorCommandName,
  payload: Record<string, unknown> | undefined,
  composing: boolean,
  readOnly: boolean,
): CommandResult {
  if (
    composing &&
    (command === "undo" ||
      command === "redo" ||
      command === "replace" ||
      command === "goToOffset" ||
      command === "goToLine" ||
      command === "selectAll")
  ) {
    return { ok: true, command, handled: false, composing: true };
  }

  if (readOnly && (command === "undo" || command === "redo" || command === "replace")) {
    return { ok: true, command, handled: false };
  }

  switch (command) {
    case "undo":
      return { ok: true, command, handled: undo(view) };

    case "redo":
      return { ok: true, command, handled: redo(view) };

    case "find": {
      const opened = openSearchPanel(view);
      const updated = applySearchQueryFromPayload(view, payload);
      return { ok: true, command, handled: opened || updated };
    }

    case "findNext": {
      applySearchQueryFromPayload(view, payload);
      return { ok: true, command, handled: findNext(view) };
    }

    case "findPrev": {
      applySearchQueryFromPayload(view, payload);
      return { ok: true, command, handled: findPrevious(view) };
    }

    case "replace": {
      const updated = applySearchQueryFromPayload(view, payload);
      if (payload?.all === true) {
        return { ok: true, command, handled: replaceAll(view) };
      }
      if (updated) {
        return { ok: true, command, handled: replaceNext(view) };
      }
      return { ok: true, command, handled: openSearchPanel(view) };
    }

    case "closeSearch":
      return { ok: true, command, handled: closeSearchPanel(view) };

    case "foldAll":
      return { ok: true, command, handled: foldAll(view) };

    case "unfoldAll":
      return { ok: true, command, handled: unfoldAll(view) };

    case "selectAll":
      return { ok: true, command, handled: selectAll(view) };

    case "goToOffset": {
      const rawOffset = payload?.offset;
      if (typeof rawOffset !== "number" || !Number.isFinite(rawOffset)) {
        throw new Error("goToOffset requires a finite numeric payload.offset");
      }
      const docLen = view.state.doc.length;
      const anchor = clamp(Math.trunc(rawOffset), 0, docLen);
      const rawEnd = payload?.endOffset;
      const head =
        typeof rawEnd === "number" && Number.isFinite(rawEnd)
          ? clamp(Math.trunc(rawEnd), 0, docLen)
          : anchor;
      const selection = EditorSelection.range(anchor, head);
      view.dispatch({
        selection,
        effects: EditorView.scrollIntoView(selection, { y: "center" }),
      });
      if (payload?.focus !== false) {
        view.focus();
      }
      return { ok: true, command, handled: true };
    }

    case "goToLine": {
      const rawLine = payload?.line;
      if (typeof rawLine !== "number" || !Number.isFinite(rawLine)) {
        throw new Error("goToLine requires a finite numeric payload.line");
      }
      const doc = view.state.doc;
      const lineNum = clamp(Math.trunc(rawLine), 1, doc.lines);
      const lineObj = doc.line(lineNum);
      const rawCol = payload?.column;
      const colOffset =
        typeof rawCol === "number" && Number.isFinite(rawCol)
          ? Math.max(0, Math.trunc(rawCol) - 1)
          : 0;
      const pos = Math.min(lineObj.from + colOffset, lineObj.to);
      view.dispatch({
        selection: { anchor: pos },
        effects: EditorView.scrollIntoView(pos, { y: "center" }),
      });
      if (payload?.focus !== false) {
        view.focus();
      }
      return { ok: true, command, handled: true };
    }

    default:
      throw new Error(`Unsupported editor command: ${String(command)}`);
  }
}
