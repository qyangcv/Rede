import type { EditorBridgeMessage } from "./types.js";

function generateSessionID(): string {
  if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
    return crypto.randomUUID();
  }
  const rand = Math.random().toString(16).slice(2, 10);
  return `session-${Date.now().toString(16)}-${rand}`;
}

export class EditorBridge {
  readonly sessionID: string;

  constructor(sessionID?: string) {
    this.sessionID = sessionID ?? generateSessionID();
  }

  post(message: EditorBridgeMessage): void {
    window.webkit?.messageHandlers?.editorBridge?.postMessage(message);
  }

  emitReady(): void {
    this.post({
      type: "ready",
      sessionID: this.sessionID,
    });
  }

  emitDocumentChanged(entryID: string, generation: number, revision: number): void {
    this.post({
      type: "documentChanged",
      sessionID: this.sessionID,
      entryID,
      generation,
      revision,
    });
  }

  emitDocumentSnapshot(entryID: string, generation: number, revision: number, text: string): void {
    this.post({
      type: "documentSnapshot",
      sessionID: this.sessionID,
      entryID,
      generation,
      revision,
      text,
    });
  }

  emitSelectionChanged(
    entryID: string,
    docGeneration: number,
    docRevision: number,
    line: number,
    column: number,
    offset: number,
    blockID: string | null,
  ): void {
    this.post({
      type: "selectionChanged",
      sessionID: this.sessionID,
      entryID,
      docGeneration,
      docRevision,
      line,
      column,
      offset,
      blockID,
    });
  }

  emitHistoryChanged(entryID: string, canUndo: boolean, canRedo: boolean): void {
    this.post({
      type: "historyChanged",
      sessionID: this.sessionID,
      entryID,
      canUndo,
      canRedo,
    });
  }

  emitCompositionChanged(entryID: string, composing: boolean): void {
    this.post({
      type: "compositionChanged",
      sessionID: this.sessionID,
      entryID,
      composing,
    });
  }

  emitViewportChanged(entryID: string, scrollTop: number, scrollLeft: number): void {
    this.post({
      type: "viewportChanged",
      sessionID: this.sessionID,
      entryID,
      scrollTop,
      scrollLeft,
    });
  }
}
