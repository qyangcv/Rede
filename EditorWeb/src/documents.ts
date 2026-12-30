import { autocompletion, closeBrackets, closeBracketsKeymap, completionKeymap } from "@codemirror/autocomplete";
import { defaultKeymap, history, historyKeymap, indentWithTab, redoDepth, undoDepth } from "@codemirror/commands";
import {
  bracketMatching,
  foldable,
  foldedRanges,
  foldEffect,
  foldGutter,
  foldKeymap,
  forceParsing,
  indentOnInput,
  syntaxTree,
  unfoldEffect,
} from "@codemirror/language";
import { type Diagnostic, lintGutter, lintKeymap, setDiagnostics } from "@codemirror/lint";
import { highlightSelectionMatches, search, searchKeymap } from "@codemirror/search";
import { Annotation, Compartment, EditorState, type Extension, type StateEffect, type Text, Transaction } from "@codemirror/state";
import {
  crosshairCursor,
  drawSelection,
  dropCursor,
  EditorView,
  highlightActiveLine,
  highlightActiveLineGutter,
  highlightSpecialChars,
  keymap,
  lineNumbers,
  rectangularSelection,
  type ViewUpdate,
} from "@codemirror/view";
import type { EditorBridge } from "./bridge.js";
import { runEditorCommand } from "./commands.js";
import { isBlockMappedLanguage, languageExtension, normalizeLanguage } from "./language.js";
import { buildPreviewProjection as buildLezerPreviewProjection, extractBlocks, findBlockAtOffset } from "./source-map.js";
import type { EditorThemeController } from "./theme.js";
import type {
  ActivateDocumentParams,
  ApplyExternalTextParams,
  BuildPreviewProjectionParams,
  CaptureViewStatesResult,
  CloseDocumentParams,
  CommandResult,
  ConfirmedRevision,
  DiagnosticsResult,
  DocumentOperationResult,
  DocumentSnapshotEntry,
  DocumentViewState,
  EditorDiagnosticInput,
  EditorLanguage,
  ExecuteCommandParams,
  FoldRange,
  LockForSaveResult,
  OpenDocumentParams,
  PreviewBlock,
  PreviewProjectionResult,
  RequestSnapshotParams,
  RequestSnapshotResult,
  SetDiagnosticsParams,
  SetThemeParams,
  SimpleResult,
} from "./types.js";

const SNAPSHOT_DEBOUNCE_MS = 250;
const SNAPSHOT_MAX_WAIT_MS = 2000;
const SMALL_DOC_SYNC_BLOCK_THRESHOLD = 10_000;
const BLOCK_REFRESH_DEBOUNCE_MS = 120;
const VIEWPORT_DEBOUNCE_MS = 350;
const FOLD_SYNTAX_TREE_BUDGET_MS = 50;

const externalUpdateAnnotation = Annotation.define<boolean>();

interface DocumentRecord {
  entryID: string;
  generation: number;
  revision: number;
  path: string;
  language: EditorLanguage;
  state: EditorState;
  scrollSnapshot: StateEffect<unknown> | null;
  scrollTop: number;
  scrollLeft: number;
  pendingInitialScroll: { top: number; left: number } | null;
  pendingFoldRanges: FoldRange[] | null;
  themeVersion: number;
  readOnly: boolean;
  effectiveReadOnly: boolean;
  diagnostics: EditorDiagnosticInput[];
  lastSnapshotGeneration: number;
  lastSnapshotRevision: number;
  debounceTimer: ReturnType<typeof setTimeout> | null;
  maxWaitTimer: ReturnType<typeof setTimeout> | null;
  blockRefreshTimer: ReturnType<typeof setTimeout> | null;
  cachedBlocksGeneration: number | null;
  cachedBlocksRevision: number | null;
  cachedBlocks: PreviewBlock[] | null;
}

interface SelectionSignature {
  entryID: string;
  docGeneration: number;
  docRevision: number;
  line: number;
  column: number;
  offset: number;
  blockID: string | null;
}

interface HistorySignature {
  entryID: string;
  canUndo: boolean;
  canRedo: boolean;
}

const SVG_NS = "http://www.w3.org/2000/svg";

function createFoldMarkerDOM(open: boolean): HTMLElement {
  const wrapper = document.createElement("span");
  wrapper.className = "cm-rede-fold-marker";
  wrapper.dataset.foldState = open ? "open" : "closed";
  const label = open ? "折叠代码块" : "展开代码块";
  wrapper.setAttribute("aria-label", label);
  wrapper.title = label;

  const svg = document.createElementNS(SVG_NS, "svg");
  svg.setAttribute("viewBox", "0 0 12 12");
  svg.setAttribute("width", "10");
  svg.setAttribute("height", "10");
  svg.setAttribute("fill", "none");
  svg.setAttribute("stroke", "currentColor");
  svg.setAttribute("stroke-width", "1.5");
  svg.setAttribute("stroke-linecap", "round");
  svg.setAttribute("stroke-linejoin", "round");
  svg.setAttribute("aria-hidden", "true");

  const path = document.createElementNS(SVG_NS, "path");
  path.setAttribute("d", open ? "M2.75 4.5L6 7.75L9.25 4.5" : "M4.5 2.75L7.75 6L4.5 9.25");
  svg.appendChild(path);
  wrapper.appendChild(svg);

  return wrapper;
}

function clamp(value: number, min: number, max: number): number {
  return Math.min(Math.max(value, min), max);
}

function clampNonNegativeFinite(value: unknown): number {
  return typeof value === "number" && Number.isFinite(value) && value >= 0 ? value : 0;
}

function sanitizeFoldRanges(ranges: readonly FoldRange[] | undefined, docLength: number): FoldRange[] {
  if (!Array.isArray(ranges) || ranges.length === 0) {
    return [];
  }
  const normalized: FoldRange[] = [];
  for (const item of ranges) {
    if (!item || typeof item.from !== "number" || typeof item.to !== "number") {
      continue;
    }
    if (!Number.isFinite(item.from) || !Number.isFinite(item.to)) {
      continue;
    }
    const from = Math.trunc(item.from);
    const to = Math.trunc(item.to);
    if (from >= 0 && from < to && to <= docLength) {
      normalized.push({ from, to });
    }
  }
  normalized.sort((a, b) => (a.from !== b.from ? a.from - b.from : b.to - a.to));
  return normalized;
}

function extractFoldedRanges(state: EditorState): FoldRange[] {
  const result: FoldRange[] = [];
  const iter = foldedRanges(state).iter();
  while (iter.value) {
    result.push({ from: iter.from, to: iter.to });
    iter.next();
  }
  return result;
}

function convertDiagnostics(doc: Text, inputs: readonly EditorDiagnosticInput[]): Diagnostic[] {
  const result: Diagnostic[] = [];

  for (const input of inputs) {
    let from: number;
    let to: number;

    if (typeof input.from === "number" && Number.isFinite(input.from)) {
      from = clamp(Math.trunc(input.from), 0, doc.length);
      if (typeof input.to === "number" && Number.isFinite(input.to)) {
        to = clamp(Math.trunc(input.to), from, doc.length);
      } else {
        to = Math.min(from + 1, doc.length);
      }
    } else if (typeof input.line === "number" && Number.isFinite(input.line)) {
      const lineNum = clamp(Math.trunc(input.line), 1, doc.lines);
      const lineObj = doc.line(lineNum);
      const colOffset =
        typeof input.column === "number" && Number.isFinite(input.column)
          ? Math.max(0, Math.trunc(input.column) - 1)
          : 0;
      from = Math.min(lineObj.from + colOffset, lineObj.to);
      if (from < lineObj.to) {
        to = lineObj.to;
      } else if (lineObj.to > lineObj.from) {
        from = lineObj.to - 1;
        to = lineObj.to;
      } else {
        to = from;
      }
    } else {
      from = 0;
      to = Math.min(1, doc.length);
    }

    const severity =
      input.severity === "error" || input.severity === "warning" || input.severity === "info"
        ? input.severity
        : "error";

    result.push({
      from,
      to,
      severity,
      message: input.message,
      source: input.source,
    });
  }

  return result;
}

export class EditorDocumentManager {
  private readonly view: EditorView;
  private readonly bridge: EditorBridge;
  private readonly theme: EditorThemeController;
  private readonly editabilityCompartment = new Compartment();
  private readonly documents = new Map<string, DocumentRecord>();
  private activeEntryID: string | null = null;
  private mutationLocked = false;

  private composing = false;
  private compositionFlushScheduled = false;
  private pendingActivation: string | null = null;
  private pendingOpens = new Map<string, OpenDocumentParams>();
  private pendingExternalTexts = new Map<string, ApplyExternalTextParams>();
  private pendingDiagnostics = new Map<string, EditorDiagnosticInput[]>();
  private pendingCloses = new Map<string, number | undefined>();
  private pendingSnapshotAfterComposition = false;

  private lastSelection: SelectionSignature | null = null;
  private lastHistory: HistorySignature | null = null;
  private lastViewport: { entryID: string; scrollTop: number; scrollLeft: number } | null = null;
  private viewportEmitTimer: ReturnType<typeof setTimeout> | null = null;
  private scrollRestoreToken = 0;
  private restoringScrollToken: number | null = null;
  private suppressedScrollTarget: { top: number; left: number; expiresAt: number } | null = null;

  constructor(parent: HTMLElement, bridge: EditorBridge, theme: EditorThemeController) {
    this.bridge = bridge;
    this.theme = theme;
    this.view = new EditorView({
      parent,
      state: this.createEmptyState(),
    });
    this.view.scrollDOM.addEventListener("scroll", () => this.handleScrollEvent(), {
      passive: true,
    });
    const cancelOnUserInteraction = () => this.cancelInitialScrollRestore();
    this.view.scrollDOM.addEventListener("wheel", cancelOnUserInteraction, { passive: true });
    this.view.dom.addEventListener("pointerdown", cancelOnUserInteraction, { passive: true });
    this.view.dom.addEventListener("keydown", cancelOnUserInteraction, { passive: true });
  }

  get sessionID(): string {
    return this.bridge.sessionID;
  }

  isComposing(): boolean {
    return this.composing || this.view.composing || this.view.compositionStarted;
  }

  openDocument(params: OpenDocumentParams): DocumentOperationResult {
    const entryID = this.requireEntryID(params.entryID);

    if (this.activeEntryID === entryID && this.isComposing()) {
      this.pendingOpens.set(entryID, params);
      this.pendingCloses.delete(entryID);
      this.pendingExternalTexts.delete(entryID);
      return {
        ok: true,
        entryID,
        generation: params.generation,
        revision: params.revision,
        deferred: true,
      };
    }

    const language = normalizeLanguage(params.language, params.path);
    const readOnly = Boolean(params.readOnly);
    const effectiveReadOnly = readOnly || this.mutationLocked;

    const existing = this.documents.get(entryID);
    if (existing) {
      this.clearTimers(existing);
    }

    const viewState = params.viewState;
    const initialSelection = viewState
      ? {
          anchor: clamp(
            typeof viewState.selectionAnchor === "number" && Number.isFinite(viewState.selectionAnchor)
              ? Math.trunc(viewState.selectionAnchor)
              : 0,
            0,
            params.text.length,
          ),
          head: clamp(
            typeof viewState.selectionHead === "number" && Number.isFinite(viewState.selectionHead)
              ? Math.trunc(viewState.selectionHead)
              : 0,
            0,
            params.text.length,
          ),
        }
      : undefined;
    const initialScrollTop = clampNonNegativeFinite(viewState?.scrollTop);
    const initialScrollLeft = clampNonNegativeFinite(viewState?.scrollLeft);
    const initialFoldRanges = sanitizeFoldRanges(viewState?.foldedRanges, params.text.length);

    const state = this.createDocumentState(params.text, language, effectiveReadOnly, initialSelection);
    const record: DocumentRecord = {
      entryID,
      generation: params.generation,
      revision: params.revision,
      path: params.path,
      language,
      state,
      scrollSnapshot: null,
      scrollTop: initialScrollTop,
      scrollLeft: initialScrollLeft,
      pendingInitialScroll: viewState ? { top: initialScrollTop, left: initialScrollLeft } : null,
      pendingFoldRanges: initialFoldRanges.length > 0 ? initialFoldRanges : null,
      themeVersion: this.theme.currentVersion,
      readOnly,
      effectiveReadOnly,
      diagnostics: [],
      lastSnapshotGeneration: params.generation,
      lastSnapshotRevision: params.revision,
      debounceTimer: null,
      maxWaitTimer: null,
      blockRefreshTimer: null,
      cachedBlocksGeneration: null,
      cachedBlocksRevision: null,
      cachedBlocks: null,
    };

    this.documents.set(entryID, record);
    this.pendingOpens.delete(entryID);
    this.pendingCloses.delete(entryID);
    this.pendingExternalTexts.delete(entryID);
    this.pendingDiagnostics.delete(entryID);

    if (params.activate === true || this.activeEntryID === entryID) {
      if (this.isComposing()) {
        this.pendingActivation = entryID;
        return {
          ok: true,
          entryID,
          generation: record.generation,
          revision: record.revision,
          deferred: true,
        };
      }
      this.pendingActivation = null;
      if (this.activeEntryID && this.activeEntryID !== entryID) {
        this.detachActiveDocument();
      }
      this.mountDocument(record, false);
    }

    return {
      ok: true,
      entryID,
      generation: record.generation,
      revision: record.revision,
      deferred: false,
    };
  }

  activateDocument(params: ActivateDocumentParams): DocumentOperationResult {
    const entryID = this.requireEntryID(params.entryID);
    const record = this.requireRecord(entryID);

    if (this.activeEntryID === entryID) {
      this.pendingActivation = null;
      this.syncActiveThemeIfNeeded(record);
      this.syncActiveEditabilityIfNeeded(record);
      return {
        ok: true,
        entryID,
        generation: record.generation,
        revision: record.revision,
        deferred: false,
      };
    }

    if (this.isComposing()) {
      this.pendingActivation = entryID;
      return {
        ok: true,
        entryID,
        generation: record.generation,
        revision: record.revision,
        deferred: true,
      };
    }

    this.pendingActivation = null;
    this.detachActiveDocument();
    this.mountDocument(record, true);

    return {
      ok: true,
      entryID,
      generation: record.generation,
      revision: record.revision,
      deferred: false,
    };
  }

  closeDocument(params: CloseDocumentParams): DocumentOperationResult {
    const entryID = this.requireEntryID(params.entryID);
    const record = this.documents.get(entryID);
    if (!record) {
      return { ok: true, entryID, deferred: false };
    }

    if (typeof params.generation === "number" && record.generation !== params.generation) {
      return {
        ok: true,
        entryID,
        generation: record.generation,
        revision: record.revision,
        deferred: false,
      };
    }

    if (this.activeEntryID === entryID && this.isComposing()) {
      this.pendingCloses.set(entryID, params.generation);
      this.pendingOpens.delete(entryID);
      if (this.pendingActivation === entryID) {
        this.pendingActivation = null;
      }
      return {
        ok: true,
        entryID,
        generation: record.generation,
        revision: record.revision,
        deferred: true,
      };
    }

    this.performClose(entryID, params.generation);
    return {
      ok: true,
      entryID,
      generation: record.generation,
      revision: record.revision,
      deferred: false,
    };
  }

  applyExternalText(params: ApplyExternalTextParams): DocumentOperationResult {
    const entryID = this.requireEntryID(params.entryID);
    const record = this.requireRecord(entryID);

    if (this.activeEntryID === entryID && this.isComposing()) {
      this.pendingExternalTexts.set(entryID, params);
      return {
        ok: true,
        entryID,
        generation: params.generation,
        revision: params.revision,
        deferred: true,
      };
    }

    this.performApplyExternalText(record, params);
    return {
      ok: true,
      entryID,
      generation: record.generation,
      revision: record.revision,
      deferred: false,
    };
  }

  setTheme(params: SetThemeParams): SimpleResult {
    this.theme.update(params);
    const effect = this.theme.reconfigureEffect();
    this.view.dispatch({
      effects: effect,
      annotations: externalUpdateAnnotation.of(true),
    });
    if (this.activeEntryID) {
      const active = this.documents.get(this.activeEntryID);
      if (active) {
        active.state = this.view.state;
        active.themeVersion = this.theme.currentVersion;
      }
    }
    return { ok: true };
  }

  setDiagnostics(params: SetDiagnosticsParams): DiagnosticsResult {
    const entryID = this.requireEntryID(params.entryID);
    const record = this.requireRecord(entryID);
    const diagnostics = Array.isArray(params.diagnostics) ? params.diagnostics : [];
    record.diagnostics = diagnostics;

    if (this.activeEntryID === entryID) {
      if (this.isComposing()) {
        this.pendingDiagnostics.set(entryID, diagnostics);
        return { ok: true, entryID, count: diagnostics.length, deferred: true };
      }
      const cmDiags = convertDiagnostics(this.view.state.doc, diagnostics);
      this.view.dispatch({
        ...setDiagnostics(this.view.state, cmDiags),
        annotations: externalUpdateAnnotation.of(true),
      });
      record.state = this.view.state;
      return { ok: true, entryID, count: cmDiags.length, deferred: false };
    }

    const cmDiags = convertDiagnostics(record.state.doc, diagnostics);
    record.state = record.state.update({
      ...setDiagnostics(record.state, cmDiags),
      annotations: externalUpdateAnnotation.of(true),
    }).state;
    return { ok: true, entryID, count: cmDiags.length, deferred: false };
  }

  executeCommand(params: ExecuteCommandParams): CommandResult {
    if (!this.activeEntryID) {
      return { ok: true, command: params.command, handled: false };
    }
    const record = this.documents.get(this.activeEntryID);
    if (record && (params.command === "goToOffset" || params.command === "goToLine")) {
      this.cancelInitialScrollRestore();
    }
    const readOnly = record ? record.readOnly || this.mutationLocked : true;
    return runEditorCommand(this.view, params.command, params.payload, this.isComposing(), readOnly);
  }

  requestSnapshot(params?: RequestSnapshotParams): RequestSnapshotResult {
    if (this.isComposing()) {
      return {
        sessionID: this.bridge.sessionID,
        composing: true,
        snapshots: [],
      };
    }

    const snapshots = this.collectUnconfirmedSnapshots(params?.confirmedRevisions);
    return {
      sessionID: this.bridge.sessionID,
      composing: false,
      snapshots,
    };
  }

  lockForSave(params?: RequestSnapshotParams): LockForSaveResult {
    if (this.isComposing()) {
      return {
        sessionID: this.bridge.sessionID,
        composing: true,
        locked: false,
        snapshots: [],
      };
    }

    this.mutationLocked = true;
    if (this.activeEntryID) {
      const active = this.documents.get(this.activeEntryID);
      if (active) {
        this.syncActiveEditabilityIfNeeded(active);
        this.emitHistoryState(active);
      }
    }

    const snapshots = this.collectUnconfirmedSnapshots(params?.confirmedRevisions);
    return {
      sessionID: this.bridge.sessionID,
      composing: false,
      locked: true,
      snapshots,
    };
  }

  releaseSaveLock(): SimpleResult {
    if (!this.mutationLocked) {
      return { ok: true };
    }
    this.mutationLocked = false;
    if (this.activeEntryID) {
      const active = this.documents.get(this.activeEntryID);
      if (active) {
        this.syncActiveEditabilityIfNeeded(active);
        this.emitHistoryState(active);
      }
    }
    return { ok: true };
  }

  captureViewStates(): CaptureViewStatesResult {
    const states: Record<string, DocumentViewState> = {};

    for (const record of this.documents.values()) {
      const isActive = record.entryID === this.activeEntryID;
      const state = isActive ? this.view.state : record.state;
      const selection = state.selection.main;

      let scrollTop: number;
      let scrollLeft: number;
      if (record.pendingInitialScroll !== null) {
        scrollTop = record.pendingInitialScroll.top;
        scrollLeft = record.pendingInitialScroll.left;
      } else if (isActive) {
        scrollTop = clampNonNegativeFinite(this.view.scrollDOM.scrollTop);
        scrollLeft = clampNonNegativeFinite(this.view.scrollDOM.scrollLeft);
      } else {
        scrollTop = record.scrollTop;
        scrollLeft = record.scrollLeft;
      }

      const folds =
        record.pendingFoldRanges !== null
          ? record.pendingFoldRanges.map((r) => ({ from: r.from, to: r.to }))
          : extractFoldedRanges(state);

      states[record.entryID] = {
        selectionAnchor: selection.anchor,
        selectionHead: selection.head,
        scrollTop,
        scrollLeft,
        foldedRanges: folds,
      };
    }

    return {
      sessionID: this.bridge.sessionID,
      states,
    };
  }

  private collectUnconfirmedSnapshots(
    confirmedMap?: Record<string, ConfirmedRevision>,
  ): DocumentSnapshotEntry[] {
    if (this.activeEntryID) {
      const active = this.documents.get(this.activeEntryID);
      if (active) {
        active.state = this.view.state;
      }
    }

    const snapshots: DocumentSnapshotEntry[] = [];

    for (const record of this.documents.values()) {
      const confirmed = confirmedMap?.[record.entryID];
      const isConfirmed =
        confirmed !== undefined &&
        confirmed.generation === record.generation &&
        confirmed.revision === record.revision;

      if (!isConfirmed) {
        this.clearSnapshotTimers(record);
        record.lastSnapshotGeneration = record.generation;
        record.lastSnapshotRevision = record.revision;
        snapshots.push({
          entryID: record.entryID,
          generation: record.generation,
          revision: record.revision,
          text: record.state.doc.toString(),
        });
      }
    }

    return snapshots;
  }

  buildPreviewProjection(params: BuildPreviewProjectionParams): PreviewProjectionResult {
    const projectionRevision =
      typeof params.projectionRevision === "number" && Number.isFinite(params.projectionRevision)
        ? params.projectionRevision
        : params.revision;
    const docGeneration =
      typeof params.docGeneration === "number" && Number.isFinite(params.docGeneration)
        ? params.docGeneration
        : null;
    const docRevision =
      typeof params.docRevision === "number" && Number.isFinite(params.docRevision)
        ? params.docRevision
        : null;

    const result = buildLezerPreviewProjection(
      params.entryID,
      projectionRevision,
      params.text,
      Boolean(params.isXHTML),
      docGeneration,
      docRevision,
    );

    const record = this.documents.get(params.entryID);
    if (
      record &&
      docGeneration !== null &&
      docRevision !== null &&
      record.generation === docGeneration &&
      record.revision === docRevision
    ) {
      if (record.blockRefreshTimer !== null) {
        clearTimeout(record.blockRefreshTimer);
        record.blockRefreshTimer = null;
      }
      record.cachedBlocksGeneration = docGeneration;
      record.cachedBlocksRevision = docRevision;
      record.cachedBlocks = result.blocks;

      if (this.activeEntryID === record.entryID) {
        this.emitSelectionState(record, false);
      }
    }

    return result;
  }

  focus(): SimpleResult {
    this.view.focus();
    return { ok: true };
  }

  private editabilityExtension(readOnly: boolean): Extension {
    return [EditorState.readOnly.of(readOnly), EditorView.editable.of(!readOnly)];
  }

  private createEmptyState(): EditorState {
    return EditorState.create({
      doc: "",
      extensions: [
        this.editabilityCompartment.of(this.editabilityExtension(true)),
        this.theme.extension(),
      ],
    });
  }

  private createDocumentState(
    text: string,
    language: EditorLanguage,
    effectiveReadOnly: boolean,
    selection?: { anchor: number; head: number },
  ): EditorState {
    return EditorState.create({
      doc: text,
      selection,
      extensions: [
        this.editabilityCompartment.of(this.editabilityExtension(effectiveReadOnly)),
        lintGutter(),
        lineNumbers(),
        highlightActiveLineGutter(),
        highlightSpecialChars(),
        history(),
        foldGutter({
          markerDOM: createFoldMarkerDOM,
        }),
        drawSelection(),
        dropCursor(),
        EditorState.allowMultipleSelections.of(true),
        indentOnInput(),
        bracketMatching(),
        closeBrackets(),
        autocompletion(),
        rectangularSelection(),
        crosshairCursor(),
        highlightActiveLine(),
        highlightSelectionMatches(),
        search({ top: true }),
        EditorView.lineWrapping,
        keymap.of([
          ...closeBracketsKeymap,
          ...defaultKeymap,
          ...searchKeymap,
          ...historyKeymap,
          ...foldKeymap,
          ...completionKeymap,
          ...lintKeymap,
          indentWithTab,
        ]),
        this.theme.extension(),
        languageExtension(language),
        EditorView.updateListener.of((update) => this.handleViewUpdate(update)),
        EditorView.domEventHandlers({
          compositionstart: () => {
            this.handleCompositionStart();
            return false;
          },
          compositionend: () => {
            this.handleCompositionEnd();
            return false;
          },
        }),
      ],
    });
  }

  private detachActiveDocument(): void {
    this.scrollRestoreToken += 1;
    this.restoringScrollToken = null;
    this.suppressedScrollTarget = null;
    this.clearViewportEmitTimer();
    if (!this.activeEntryID) {
      return;
    }
    const prev = this.documents.get(this.activeEntryID);
    if (!prev) {
      return;
    }
    prev.state = this.view.state;
    prev.scrollSnapshot = this.view.scrollSnapshot();
    if (prev.pendingInitialScroll === null) {
      prev.scrollTop = clampNonNegativeFinite(this.view.scrollDOM.scrollTop);
      prev.scrollLeft = clampNonNegativeFinite(this.view.scrollDOM.scrollLeft);
    }
    this.flushSnapshot(prev.entryID);
  }

  private mountDocument(record: DocumentRecord, restoreScroll: boolean): void {
    const token = ++this.scrollRestoreToken;
    this.clearViewportEmitTimer();
    this.suppressedScrollTarget = null;
    const initialScroll = record.pendingInitialScroll;
    this.restoringScrollToken = initialScroll !== null ? token : null;
    this.activeEntryID = record.entryID;
    this.view.setState(record.state);

    this.syncActiveThemeIfNeeded(record);
    this.syncActiveEditabilityIfNeeded(record);

    if (record.pendingFoldRanges !== null) {
      this.applyPendingFoldRanges(record);
    }

    if (initialScroll !== null && this.restoringScrollToken === token) {
      this.scheduleInitialScrollRestore(
        record.entryID,
        record.generation,
        initialScroll.top,
        initialScroll.left,
        token,
      );
    } else if (restoreScroll && record.scrollSnapshot) {
      this.view.dispatch({
        effects: record.scrollSnapshot,
        annotations: externalUpdateAnnotation.of(true),
      });
    }

    record.state = this.view.state;
    this.lastSelection = null;
    this.lastHistory = null;
    this.lastViewport = null;
    this.emitSelectionState(record, false);
    this.emitHistoryState(record);
  }

  private cancelInitialScrollRestore(): void {
    if (this.restoringScrollToken === null && this.suppressedScrollTarget === null) {
      if (this.activeEntryID) {
        const active = this.documents.get(this.activeEntryID);
        if (active) {
          active.pendingInitialScroll = null;
        }
      }
      return;
    }
    this.scrollRestoreToken += 1;
    this.restoringScrollToken = null;
    this.suppressedScrollTarget = null;
    if (this.activeEntryID) {
      const active = this.documents.get(this.activeEntryID);
      if (active) {
        active.pendingInitialScroll = null;
      }
    }
  }

  private applyPendingFoldRanges(record: DocumentRecord): void {
    const pending = record.pendingFoldRanges;
    record.pendingFoldRanges = null;
    if (!pending || pending.length === 0) {
      return;
    }

    const docLength = this.view.state.doc.length;
    const maxTo = pending.reduce((acc, item) => Math.max(acc, item.to), 0);
    forceParsing(this.view, Math.min(maxTo, docLength), FOLD_SYNTAX_TREE_BUDGET_MS);

    const state = this.view.state;
    const doc = state.doc;
    const treeCoveredLength = syntaxTree(state).length;

    const effects: StateEffect<{ from: number; to: number }>[] = [];
    const acceptedStack: FoldRange[] = [];

    for (const candidate of pending) {
      if (candidate.from < 0 || candidate.from >= candidate.to || candidate.to > doc.length) {
        continue;
      }
      if (treeCoveredLength < candidate.to) {
        continue;
      }

      const startLine = doc.lineAt(candidate.from);
      const valid = foldable(state, startLine.from, startLine.to);
      if (!valid || valid.from !== candidate.from || valid.to !== candidate.to) {
        continue;
      }

      while (acceptedStack.length > 0 && acceptedStack[acceptedStack.length - 1]!.to <= candidate.from) {
        acceptedStack.pop();
      }
      if (acceptedStack.length > 0) {
        const enclosing = acceptedStack[acceptedStack.length - 1]!;
        if (enclosing.from === candidate.from && enclosing.to === candidate.to) {
          continue;
        }
        if (candidate.to > enclosing.to) {
          continue;
        }
      }

      effects.push(foldEffect.of({ from: candidate.from, to: candidate.to }));
      acceptedStack.push({ from: candidate.from, to: candidate.to });
    }

    if (effects.length > 0) {
      this.view.dispatch({
        effects,
        annotations: [externalUpdateAnnotation.of(true), Transaction.addToHistory.of(false)],
      });
    }
  }

  private scheduleInitialScrollRestore(
    entryID: string,
    generation: number,
    top: number,
    left: number,
    token: number,
  ): void {
    const applyScroll = (attempt: number) => {
      if (token !== this.scrollRestoreToken || this.restoringScrollToken !== token) {
        return;
      }
      if (this.activeEntryID !== entryID) {
        this.restoringScrollToken = null;
        return;
      }
      const record = this.documents.get(entryID);
      if (!record || record.generation !== generation) {
        this.restoringScrollToken = null;
        return;
      }
      if (this.isComposing()) {
        record.pendingInitialScroll = null;
        this.restoringScrollToken = null;
        return;
      }

      this.view.scrollDOM.scrollTop = top;
      this.view.scrollDOM.scrollLeft = left;

      const appliedTop = clampNonNegativeFinite(this.view.scrollDOM.scrollTop);
      const appliedLeft = clampNonNegativeFinite(this.view.scrollDOM.scrollLeft);
      this.suppressedScrollTarget = {
        top: appliedTop,
        left: appliedLeft,
        expiresAt: performance.now() + 120,
      };
      record.scrollTop = appliedTop;
      record.scrollLeft = appliedLeft;
      this.lastViewport = { entryID, scrollTop: appliedTop, scrollLeft: appliedLeft };

      if (attempt === 0 && top > 0 && Math.abs(appliedTop - top) > 2) {
        requestAnimationFrame(() => applyScroll(1));
      } else {
        record.pendingInitialScroll = null;
        this.restoringScrollToken = null;
      }
    };

    requestAnimationFrame(() => applyScroll(0));
  }

  private handleScrollEvent(): void {
    if (!this.activeEntryID) {
      return;
    }
    if (this.restoringScrollToken !== null) {
      return;
    }
    const record = this.documents.get(this.activeEntryID);
    if (!record) {
      return;
    }
    const currentTop = clampNonNegativeFinite(this.view.scrollDOM.scrollTop);
    const currentLeft = clampNonNegativeFinite(this.view.scrollDOM.scrollLeft);

    if (this.suppressedScrollTarget !== null) {
      const target = this.suppressedScrollTarget;
      if (
        performance.now() <= target.expiresAt &&
        Math.abs(currentTop - target.top) <= 2 &&
        Math.abs(currentLeft - target.left) <= 2
      ) {
        return;
      }
      this.suppressedScrollTarget = null;
    }

    record.pendingInitialScroll = null;
    record.scrollTop = currentTop;
    record.scrollLeft = currentLeft;
    this.scheduleViewportChanged(record.entryID, false);
  }

  private scheduleViewportChanged(entryID: string, forceEmit: boolean): void {
    this.clearViewportEmitTimer();
    this.viewportEmitTimer = setTimeout(() => {
      this.viewportEmitTimer = null;
      if (this.activeEntryID !== entryID) {
        return;
      }
      const record = this.documents.get(entryID);
      if (!record) {
        return;
      }
      const scrollTop = clampNonNegativeFinite(this.view.scrollDOM.scrollTop);
      const scrollLeft = clampNonNegativeFinite(this.view.scrollDOM.scrollLeft);
      record.scrollTop = scrollTop;
      record.scrollLeft = scrollLeft;

      const prev = this.lastViewport;
      if (
        !forceEmit &&
        prev &&
        prev.entryID === entryID &&
        Math.abs(prev.scrollTop - scrollTop) < 0.5 &&
        Math.abs(prev.scrollLeft - scrollLeft) < 0.5
      ) {
        return;
      }

      this.lastViewport = { entryID, scrollTop, scrollLeft };
      this.bridge.emitViewportChanged(entryID, scrollTop, scrollLeft);
    }, VIEWPORT_DEBOUNCE_MS);
  }

  private clearViewportEmitTimer(): void {
    if (this.viewportEmitTimer !== null) {
      clearTimeout(this.viewportEmitTimer);
      this.viewportEmitTimer = null;
    }
  }

  private syncActiveThemeIfNeeded(record: DocumentRecord): void {
    if (record.themeVersion === this.theme.currentVersion) {
      return;
    }
    this.view.dispatch({
      effects: this.theme.reconfigureEffect(),
      annotations: externalUpdateAnnotation.of(true),
    });
    record.themeVersion = this.theme.currentVersion;
    record.state = this.view.state;
  }

  private syncActiveEditabilityIfNeeded(record: DocumentRecord): void {
    const desired = record.readOnly || this.mutationLocked;
    if (record.effectiveReadOnly === desired) {
      return;
    }
    this.view.dispatch({
      effects: this.editabilityCompartment.reconfigure(this.editabilityExtension(desired)),
      annotations: externalUpdateAnnotation.of(true),
    });
    record.effectiveReadOnly = desired;
    record.state = this.view.state;
  }

  private performClose(entryID: string, expectedGeneration?: number): void {
    const record = this.documents.get(entryID);
    if (!record) {
      return;
    }
    if (typeof expectedGeneration === "number" && record.generation !== expectedGeneration) {
      return;
    }
    this.clearTimers(record);
    this.documents.delete(entryID);
    this.pendingOpens.delete(entryID);
    this.pendingCloses.delete(entryID);
    this.pendingExternalTexts.delete(entryID);
    this.pendingDiagnostics.delete(entryID);
    if (this.pendingActivation === entryID) {
      this.pendingActivation = null;
    }

    if (this.activeEntryID === entryID) {
      this.scrollRestoreToken += 1;
      this.restoringScrollToken = null;
      this.suppressedScrollTarget = null;
      this.clearViewportEmitTimer();
      this.activeEntryID = null;
      this.lastSelection = null;
      this.lastHistory = null;
      this.lastViewport = null;
      this.view.setState(this.createEmptyState());
    }
  }

  private performApplyExternalText(record: DocumentRecord, params: ApplyExternalTextParams): void {
    this.clearTimers(record);

    const generationChanged = params.generation !== record.generation;
    record.generation = params.generation;
    record.revision = params.revision;
    record.lastSnapshotGeneration = params.generation;
    record.lastSnapshotRevision = params.revision;
    record.cachedBlocksGeneration = null;
    record.cachedBlocksRevision = null;
    record.cachedBlocks = null;

    if (generationChanged) {
      const effectiveReadOnly = record.readOnly || this.mutationLocked;
      const freshState = this.createDocumentState(params.text, record.language, effectiveReadOnly);
      const cmDiags = convertDiagnostics(freshState.doc, record.diagnostics);
      record.state =
        cmDiags.length > 0
          ? freshState.update({
              ...setDiagnostics(freshState, cmDiags),
              annotations: externalUpdateAnnotation.of(true),
            }).state
          : freshState;
      record.themeVersion = this.theme.currentVersion;
      record.effectiveReadOnly = effectiveReadOnly;
      record.scrollSnapshot = null;
      record.scrollTop = 0;
      record.scrollLeft = 0;
      record.pendingInitialScroll = null;
      record.pendingFoldRanges = null;

      if (this.activeEntryID === record.entryID) {
        this.cancelInitialScrollRestore();
        this.view.setState(record.state);
        this.lastSelection = null;
        this.lastHistory = null;
        this.lastViewport = null;
        this.emitSelectionState(record, false);
        this.emitHistoryState(record);
      }
      return;
    }

    if (this.activeEntryID === record.entryID) {
      const currentDoc = this.view.state.doc;
      if (currentDoc.toString() !== params.text) {
        const oldHead = this.view.state.selection.main.head;
        const clampedHead = clamp(oldHead, 0, params.text.length);
        this.view.dispatch({
          changes: { from: 0, to: currentDoc.length, insert: params.text },
          selection: { anchor: clampedHead },
          annotations: [externalUpdateAnnotation.of(true), Transaction.addToHistory.of(false)],
        });
      }
      record.state = this.view.state;
      this.emitSelectionState(record, false);
      this.emitHistoryState(record);
      return;
    }

    if (record.state.doc.toString() !== params.text) {
      const oldHead = record.state.selection.main.head;
      const clampedHead = clamp(oldHead, 0, params.text.length);
      record.state = record.state.update({
        changes: { from: 0, to: record.state.doc.length, insert: params.text },
        selection: { anchor: clampedHead },
        annotations: [externalUpdateAnnotation.of(true), Transaction.addToHistory.of(false)],
      }).state;
    }
  }

  private handleViewUpdate(update: ViewUpdate): void {
    if (!this.activeEntryID) {
      return;
    }
    const record = this.documents.get(this.activeEntryID);
    if (!record) {
      return;
    }

    record.state = update.state;

    if (this.composing && !this.view.composing && !this.view.compositionStarted) {
      this.scheduleCompositionCompletion();
    }

    const isExternal = update.transactions.every(
      (tr) => tr.annotation(externalUpdateAnnotation) === true,
    );

    if (update.docChanged && !isExternal) {
      record.revision += 1;
      this.bridge.emitDocumentChanged(record.entryID, record.generation, record.revision);

      if (this.isComposing()) {
        this.pendingSnapshotAfterComposition = true;
      } else {
        this.scheduleSnapshot(record);
      }
    }

    if (update.docChanged || update.selectionSet) {
      this.emitSelectionState(record, update.docChanged);
    }

    if (update.docChanged || !isExternal) {
      this.emitHistoryState(record);
    }

    if (!isExternal) {
      const foldChanged = update.transactions.some((tr) =>
        tr.effects.some((e) => e.is(foldEffect) || e.is(unfoldEffect)),
      );
      if (foldChanged) {
        this.scheduleViewportChanged(record.entryID, true);
      }
    }
  }

  private scheduleSnapshot(record: DocumentRecord): void {
    if (record.debounceTimer !== null) {
      clearTimeout(record.debounceTimer);
    }
    record.debounceTimer = setTimeout(() => {
      record.debounceTimer = null;
      this.flushSnapshot(record.entryID);
    }, SNAPSHOT_DEBOUNCE_MS);

    if (record.maxWaitTimer === null) {
      record.maxWaitTimer = setTimeout(() => {
        record.maxWaitTimer = null;
        this.flushSnapshot(record.entryID);
      }, SNAPSHOT_MAX_WAIT_MS);
    }
  }

  private flushSnapshot(entryID: string): void {
    const record = this.documents.get(entryID);
    if (!record) {
      return;
    }

    this.clearSnapshotTimers(record);

    if (entryID === this.activeEntryID && this.isComposing()) {
      this.pendingSnapshotAfterComposition = true;
      return;
    }

    if (
      record.lastSnapshotGeneration === record.generation &&
      record.lastSnapshotRevision === record.revision
    ) {
      return;
    }

    if (entryID === this.activeEntryID) {
      record.state = this.view.state;
    }

    record.lastSnapshotGeneration = record.generation;
    record.lastSnapshotRevision = record.revision;
    this.bridge.emitDocumentSnapshot(
      record.entryID,
      record.generation,
      record.revision,
      record.state.doc.toString(),
    );
  }

  private emitSelectionState(record: DocumentRecord, docChanged: boolean): void {
    const state = this.activeEntryID === record.entryID ? this.view.state : record.state;
    const offset = state.selection.main.head;
    const lineObj = state.doc.lineAt(offset);
    const line = lineObj.number;
    const column = offset - lineObj.from + 1;

    let blockID: string | null = null;
    if (isBlockMappedLanguage(record.language)) {
      if (
        record.cachedBlocks !== null &&
        record.cachedBlocksGeneration === record.generation &&
        record.cachedBlocksRevision === record.revision
      ) {
        blockID = findBlockAtOffset(record.cachedBlocks, offset);
      } else if (docChanged || state.doc.length > SMALL_DOC_SYNC_BLOCK_THRESHOLD) {
        this.scheduleDeferredBlockRefresh(record);
      } else {
        const blocks = extractBlocks(state.doc.toString(), record.language === "xhtml");
        record.cachedBlocksGeneration = record.generation;
        record.cachedBlocksRevision = record.revision;
        record.cachedBlocks = blocks;
        blockID = findBlockAtOffset(blocks, offset);
      }
    }

    const prev = this.lastSelection;
    if (
      prev &&
      prev.entryID === record.entryID &&
      prev.docGeneration === record.generation &&
      prev.docRevision === record.revision &&
      prev.line === line &&
      prev.column === column &&
      prev.offset === offset &&
      prev.blockID === blockID
    ) {
      return;
    }

    this.lastSelection = {
      entryID: record.entryID,
      docGeneration: record.generation,
      docRevision: record.revision,
      line,
      column,
      offset,
      blockID,
    };
    this.bridge.emitSelectionChanged(
      record.entryID,
      record.generation,
      record.revision,
      line,
      column,
      offset,
      blockID,
    );
  }

  private scheduleDeferredBlockRefresh(record: DocumentRecord): void {
    if (record.blockRefreshTimer !== null) {
      clearTimeout(record.blockRefreshTimer);
    }
    const targetGeneration = record.generation;
    const targetRevision = record.revision;
    record.blockRefreshTimer = setTimeout(() => {
      record.blockRefreshTimer = null;
      if (this.activeEntryID !== record.entryID || this.isComposing()) {
        return;
      }
      if (record.generation !== targetGeneration || record.revision !== targetRevision) {
        return;
      }
      if (
        record.cachedBlocks !== null &&
        record.cachedBlocksGeneration === record.generation &&
        record.cachedBlocksRevision === record.revision
      ) {
        return;
      }
      const blocks = extractBlocks(this.view.state.doc.toString(), record.language === "xhtml");
      record.cachedBlocksGeneration = record.generation;
      record.cachedBlocksRevision = record.revision;
      record.cachedBlocks = blocks;
      this.emitSelectionState(record, false);
    }, BLOCK_REFRESH_DEBOUNCE_MS);
  }

  private emitHistoryState(record: DocumentRecord): void {
    const state = this.activeEntryID === record.entryID ? this.view.state : record.state;
    const readOnly = record.readOnly || this.mutationLocked;
    const canUndo = !readOnly && undoDepth(state) > 0;
    const canRedo = !readOnly && redoDepth(state) > 0;

    const prev = this.lastHistory;
    if (
      prev &&
      prev.entryID === record.entryID &&
      prev.canUndo === canUndo &&
      prev.canRedo === canRedo
    ) {
      return;
    }

    this.lastHistory = { entryID: record.entryID, canUndo, canRedo };
    this.bridge.emitHistoryChanged(record.entryID, canUndo, canRedo);
  }

  private handleCompositionStart(): void {
    if (this.composing) {
      return;
    }
    this.composing = true;
    this.compositionFlushScheduled = false;
    if (this.activeEntryID) {
      this.bridge.emitCompositionChanged(this.activeEntryID, true);
    }
  }

  private handleCompositionEnd(): void {
    this.scheduleCompositionCompletion();
  }

  private scheduleCompositionCompletion(): void {
    if (this.compositionFlushScheduled) {
      return;
    }
    this.compositionFlushScheduled = true;

    const finalize = () => {
      if (this.view.composing || this.view.compositionStarted) {
        setTimeout(finalize, 16);
        return;
      }
      this.compositionFlushScheduled = false;
      if (!this.composing) {
        return;
      }
      this.composing = false;
      const currentEntryID = this.activeEntryID;
      if (currentEntryID) {
        this.bridge.emitCompositionChanged(currentEntryID, false);
      }
      this.drainCompositionQueue();
    };

    Promise.resolve().then(() => setTimeout(finalize, 0));
  }

  private drainCompositionQueue(): void {
    if (this.activeEntryID) {
      const activeID = this.activeEntryID;
      if (this.pendingSnapshotAfterComposition || this.pendingCloses.has(activeID)) {
        this.pendingSnapshotAfterComposition = false;
        this.flushSnapshot(activeID);
      }
    }

    const closes = Array.from(this.pendingCloses.entries());
    this.pendingCloses.clear();
    for (const [entryID, generation] of closes) {
      this.performClose(entryID, generation);
    }

    const opens = Array.from(this.pendingOpens.values());
    this.pendingOpens.clear();
    for (const params of opens) {
      this.openDocument(params);
    }

    const externalTexts = Array.from(this.pendingExternalTexts.values());
    this.pendingExternalTexts.clear();
    for (const params of externalTexts) {
      const record = this.documents.get(params.entryID);
      if (record) {
        this.performApplyExternalText(record, params);
      }
    }

    const diagnosticsEntries = Array.from(this.pendingDiagnostics.entries());
    this.pendingDiagnostics.clear();
    for (const [entryID, diagnostics] of diagnosticsEntries) {
      if (this.documents.has(entryID)) {
        this.setDiagnostics({ entryID, diagnostics });
      }
    }

    const nextActive = this.pendingActivation;
    this.pendingActivation = null;
    if (nextActive && this.documents.has(nextActive) && nextActive !== this.activeEntryID) {
      this.detachActiveDocument();
      const target = this.documents.get(nextActive);
      if (target) {
        this.mountDocument(target, true);
      }
    }

    if (this.activeEntryID) {
      const active = this.documents.get(this.activeEntryID);
      if (
        active &&
        isBlockMappedLanguage(active.language) &&
        (active.cachedBlocks === null ||
          active.cachedBlocksGeneration !== active.generation ||
          active.cachedBlocksRevision !== active.revision)
      ) {
        this.scheduleDeferredBlockRefresh(active);
      }
    }
  }

  private clearSnapshotTimers(record: DocumentRecord): void {
    if (record.debounceTimer !== null) {
      clearTimeout(record.debounceTimer);
      record.debounceTimer = null;
    }
    if (record.maxWaitTimer !== null) {
      clearTimeout(record.maxWaitTimer);
      record.maxWaitTimer = null;
    }
  }

  private clearTimers(record: DocumentRecord): void {
    this.clearSnapshotTimers(record);
    if (record.blockRefreshTimer !== null) {
      clearTimeout(record.blockRefreshTimer);
      record.blockRefreshTimer = null;
    }
  }

  private requireEntryID(entryID: string): string {
    if (typeof entryID !== "string" || entryID.trim().length === 0) {
      throw new Error("entryID must be a non-empty string");
    }
    return entryID;
  }

  private requireRecord(entryID: string): DocumentRecord {
    const record = this.documents.get(entryID);
    if (!record) {
      throw new Error(`Document not open for entryID: ${entryID}`);
    }
    return record;
  }
}
