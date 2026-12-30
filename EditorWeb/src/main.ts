import { EditorBridge } from "./bridge.js";
import { EditorDocumentManager } from "./documents.js";
import { EditorThemeController } from "./theme.js";
import type { RedeEditorAPI } from "./types.js";

function mountEditor(): void {
  const root = document.getElementById("editor-root");
  if (!root) {
    throw new Error("Missing #editor-root container element");
  }

  const bridge = new EditorBridge();
  const theme = new EditorThemeController();
  const manager = new EditorDocumentManager(root, bridge, theme);

  const api: RedeEditorAPI = {
    openDocument: (params) => manager.openDocument(params),
    activateDocument: (params) => manager.activateDocument(params),
    closeDocument: (params) => manager.closeDocument(params),
    applyExternalText: (params) => manager.applyExternalText(params),
    setTheme: (params) => manager.setTheme(params),
    setDiagnostics: (params) => manager.setDiagnostics(params),
    executeCommand: (params) => manager.executeCommand(params),
    requestSnapshot: (params) => manager.requestSnapshot(params),
    lockForSave: (params) => manager.lockForSave(params),
    releaseSaveLock: () => manager.releaseSaveLock(),
    captureViewStates: () => manager.captureViewStates(),
    buildPreviewProjection: (params) => manager.buildPreviewProjection(params),
    focus: () => manager.focus(),
    getSessionID: () => manager.sessionID,
  };

  window.redeEditor = api;
  bridge.emitReady();
}

if (document.readyState === "loading") {
  document.addEventListener("DOMContentLoaded", mountEditor, { once: true });
} else {
  mountEditor();
}
