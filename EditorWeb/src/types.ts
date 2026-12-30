export type EditorLanguage = "xhtml" | "html" | "xml" | "css" | "plain";

export type EditorAppearance = "light" | "dark";

export type DiagnosticSeverity = "error" | "warning" | "info";

export interface EditorDiagnosticInput {
  severity: DiagnosticSeverity;
  message: string;
  from?: number;
  to?: number;
  line?: number;
  column?: number;
  source?: string;
}

export interface FoldRange {
  from: number;
  to: number;
}

export interface DocumentViewState {
  selectionAnchor: number;
  selectionHead: number;
  scrollTop: number;
  scrollLeft: number;
  foldedRanges: FoldRange[];
}

export interface OpenDocumentParams {
  entryID: string;
  generation: number;
  revision: number;
  path: string;
  language: string;
  text: string;
  activate?: boolean;
  readOnly?: boolean;
  viewState?: DocumentViewState;
}

export interface ActivateDocumentParams {
  entryID: string;
}

export interface CloseDocumentParams {
  entryID: string;
  generation?: number;
}

export interface ApplyExternalTextParams {
  entryID: string;
  generation: number;
  revision: number;
  text: string;
}

export interface SetThemeParams {
  appearance: EditorAppearance;
  accentHex: string;
  fontSize: number;
  fontFamily?: string;
}

export interface SetDiagnosticsParams {
  entryID: string;
  diagnostics: EditorDiagnosticInput[];
}

export type EditorCommandName =
  | "undo"
  | "redo"
  | "find"
  | "findNext"
  | "findPrev"
  | "replace"
  | "foldAll"
  | "unfoldAll"
  | "goToOffset"
  | "goToLine"
  | "closeSearch"
  | "selectAll";

export interface ExecuteCommandParams {
  command: EditorCommandName;
  payload?: Record<string, unknown>;
}

export interface ConfirmedRevision {
  generation: number;
  revision: number;
}

export interface RequestSnapshotParams {
  confirmedRevisions?: Record<string, ConfirmedRevision>;
}

export interface DocumentSnapshotEntry {
  entryID: string;
  generation: number;
  revision: number;
  text: string;
}

export interface RequestSnapshotResult {
  sessionID: string;
  composing: boolean;
  snapshots: DocumentSnapshotEntry[];
}

export interface LockForSaveResult {
  sessionID: string;
  composing: boolean;
  locked: boolean;
  snapshots: DocumentSnapshotEntry[];
}

export interface CaptureViewStatesResult {
  sessionID: string;
  states: Record<string, DocumentViewState>;
}

export interface BuildPreviewProjectionParams {
  entryID: string;
  revision: number;
  projectionRevision?: number;
  docGeneration?: number;
  docRevision?: number;
  text: string;
  isXHTML: boolean;
}

export interface PreviewBlock {
  id: string;
  tag: string;
  from: number;
  to: number;
}

export interface PreviewProjectionResult {
  entryID: string;
  revision: number;
  projectionRevision: number;
  docGeneration: number | null;
  docRevision: number | null;
  html: string;
  blocks: PreviewBlock[];
  hasSyntaxError: boolean;
}

export interface DocumentOperationResult {
  ok: true;
  entryID: string;
  generation?: number;
  revision?: number;
  deferred?: boolean;
}

export interface CommandResult {
  ok: true;
  command: EditorCommandName;
  handled: boolean;
  composing?: boolean;
}

export interface DiagnosticsResult {
  ok: true;
  entryID: string;
  count: number;
  deferred?: boolean;
}

export interface SimpleResult {
  ok: true;
}

export type EditorBridgeMessage =
  | {
      type: "ready";
      sessionID: string;
    }
  | {
      type: "documentChanged";
      sessionID: string;
      entryID: string;
      generation: number;
      revision: number;
    }
  | {
      type: "documentSnapshot";
      sessionID: string;
      entryID: string;
      generation: number;
      revision: number;
      text: string;
    }
  | {
      type: "selectionChanged";
      sessionID: string;
      entryID: string;
      docGeneration: number;
      docRevision: number;
      line: number;
      column: number;
      offset: number;
      blockID: string | null;
    }
  | {
      type: "historyChanged";
      sessionID: string;
      entryID: string;
      canUndo: boolean;
      canRedo: boolean;
    }
  | {
      type: "compositionChanged";
      sessionID: string;
      entryID: string;
      composing: boolean;
    }
  | {
      type: "viewportChanged";
      sessionID: string;
      entryID: string;
      scrollTop: number;
      scrollLeft: number;
    };

export interface RedeEditorAPI {
  openDocument(params: OpenDocumentParams): DocumentOperationResult;
  activateDocument(params: ActivateDocumentParams): DocumentOperationResult;
  closeDocument(params: CloseDocumentParams): DocumentOperationResult;
  applyExternalText(params: ApplyExternalTextParams): DocumentOperationResult;
  setTheme(params: SetThemeParams): SimpleResult;
  setDiagnostics(params: SetDiagnosticsParams): DiagnosticsResult;
  executeCommand(params: ExecuteCommandParams): CommandResult;
  requestSnapshot(params?: RequestSnapshotParams): RequestSnapshotResult;
  lockForSave(params?: RequestSnapshotParams): LockForSaveResult;
  releaseSaveLock(): SimpleResult;
  captureViewStates(): CaptureViewStatesResult;
  buildPreviewProjection(params: BuildPreviewProjectionParams): PreviewProjectionResult;
  focus(): SimpleResult;
  getSessionID(): string;
}

declare global {
  interface Window {
    redeEditor?: RedeEditorAPI;
    webkit?: {
      messageHandlers?: {
        editorBridge?: {
          postMessage(message: EditorBridgeMessage): void;
        };
      };
    };
  }
}
