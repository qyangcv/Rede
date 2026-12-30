import { HighlightStyle, syntaxHighlighting } from "@codemirror/language";
import { Compartment, type Extension } from "@codemirror/state";
import { EditorView } from "@codemirror/view";
import { tags as t } from "@lezer/highlight";
import type { EditorAppearance, SetThemeParams } from "./types.js";

const DEFAULT_FONT_FAMILY =
  '"SF Mono", ui-monospace, Menlo, Monaco, "PingFang SC", "Hiragino Sans GB", monospace';

const lightHighlightStyle = HighlightStyle.define([
  { tag: [t.comment, t.lineComment, t.blockComment], color: "#6e7781", fontStyle: "italic" },
  { tag: [t.tagName, t.angleBracket], color: "#116329" },
  { tag: [t.attributeName, t.propertyName], color: "#0550ae" },
  { tag: [t.attributeValue, t.string, t.special(t.string)], color: "#0a3069" },
  { tag: [t.keyword, t.controlKeyword, t.operatorKeyword], color: "#cf222e" },
  { tag: [t.number, t.integer, t.float, t.unit], color: "#0550ae" },
  { tag: [t.color, t.atom, t.bool], color: "#953800" },
  { tag: [t.className, t.labelName, t.typeName], color: "#8250df" },
  { tag: [t.processingInstruction, t.meta, t.documentMeta], color: "#6e7781" },
  { tag: [t.punctuation, t.separator, t.bracket], color: "#57606a" },
  { tag: [t.invalid], color: "#cf222e", textDecoration: "underline wavy" },
]);

const darkHighlightStyle = HighlightStyle.define([
  { tag: [t.comment, t.lineComment, t.blockComment], color: "#8b949e", fontStyle: "italic" },
  { tag: [t.tagName, t.angleBracket], color: "#7ee787" },
  { tag: [t.attributeName, t.propertyName], color: "#79c0ff" },
  { tag: [t.attributeValue, t.string, t.special(t.string)], color: "#a5d6ff" },
  { tag: [t.keyword, t.controlKeyword, t.operatorKeyword], color: "#ff7b72" },
  { tag: [t.number, t.integer, t.float, t.unit], color: "#79c0ff" },
  { tag: [t.color, t.atom, t.bool], color: "#ffa657" },
  { tag: [t.className, t.labelName, t.typeName], color: "#d2a8ff" },
  { tag: [t.processingInstruction, t.meta, t.documentMeta], color: "#8b949e" },
  { tag: [t.punctuation, t.separator, t.bracket], color: "#8b949e" },
  { tag: [t.invalid], color: "#ff7b72", textDecoration: "underline wavy" },
]);

function hexToRgba(hex: string, alpha: number): string | null {
  const cleaned = hex.trim().replace(/^#/, "");
  if (cleaned.length === 3) {
    const r = parseInt(cleaned[0]! + cleaned[0]!, 16);
    const g = parseInt(cleaned[1]! + cleaned[1]!, 16);
    const b = parseInt(cleaned[2]! + cleaned[2]!, 16);
    if (!Number.isNaN(r) && !Number.isNaN(g) && !Number.isNaN(b)) {
      return `rgba(${r}, ${g}, ${b}, ${alpha})`;
    }
  } else if (cleaned.length === 6) {
    const r = parseInt(cleaned.slice(0, 2), 16);
    const g = parseInt(cleaned.slice(2, 4), 16);
    const b = parseInt(cleaned.slice(4, 6), 16);
    if (!Number.isNaN(r) && !Number.isNaN(g) && !Number.isNaN(b)) {
      return `rgba(${r}, ${g}, ${b}, ${alpha})`;
    }
  }
  return null;
}

function buildEditorTheme(appearance: EditorAppearance): Extension {
  const isDark = appearance === "dark";
  const baseTheme = EditorView.theme(
    {
      "&": {
        backgroundColor: "var(--rede-bg)",
        color: "var(--rede-fg)",
      },
      ".cm-content": {
        caretColor: "var(--rede-cursor)",
      },
      ".cm-cursor, .cm-dropCursor": {
        borderLeftColor: "var(--rede-cursor)",
        borderLeftWidth: "1.5px",
      },
      "&.cm-focused > .cm-scroller > .cm-selectionLayer .cm-selectionBackground, .cm-selectionBackground, .cm-content ::selection":
        {
          backgroundColor: "var(--rede-selection)",
        },
      "&:not(.cm-focused) > .cm-scroller > .cm-selectionLayer .cm-selectionBackground": {
        backgroundColor: "var(--rede-selection-unfocused)",
      },
      ".cm-activeLine": {
        backgroundColor: "var(--rede-active-line)",
      },
      ".cm-gutters": {
        backgroundColor: "var(--rede-gutter-bg)",
        color: "var(--rede-gutter-fg)",
        borderRight: "1px solid var(--rede-gutter-border)",
      },
      ".cm-activeLineGutter": {
        backgroundColor: "var(--rede-active-line)",
        color: "var(--rede-gutter-active-fg)",
      },
      "&.cm-focused .cm-matchingBracket, &.cm-focused .cm-nonmatchingBracket": {
        backgroundColor: "var(--rede-bracket-bg)",
      },
    },
    { dark: isDark },
  );

  return [
    baseTheme,
    syntaxHighlighting(isDark ? darkHighlightStyle : lightHighlightStyle),
  ];
}

export class EditorThemeController {
  readonly compartment = new Compartment();
  private currentParams: Required<SetThemeParams>;
  private version = 0;

  constructor() {
    this.currentParams = {
      appearance: "light",
      accentHex: "#007aff",
      fontSize: 13,
      fontFamily: DEFAULT_FONT_FAMILY,
    };
    this.applyCSSVariables(this.currentParams);
  }

  get currentVersion(): number {
    return this.version;
  }

  extension(): Extension {
    return this.compartment.of(buildEditorTheme(this.currentParams.appearance));
  }

  reconfigureEffect() {
    return this.compartment.reconfigure(buildEditorTheme(this.currentParams.appearance));
  }

  update(params: SetThemeParams): void {
    const appearance: EditorAppearance = params.appearance === "dark" ? "dark" : "light";
    const accentHex = params.accentHex?.trim() || (appearance === "dark" ? "#0a84ff" : "#007aff");
    const fontSize =
      typeof params.fontSize === "number" && Number.isFinite(params.fontSize) && params.fontSize > 0
        ? Math.min(Math.max(params.fontSize, 9), 36)
        : this.currentParams.fontSize;
    const fontFamily =
      typeof params.fontFamily === "string" && params.fontFamily.trim().length > 0
        ? params.fontFamily.trim()
        : DEFAULT_FONT_FAMILY;

    this.currentParams = {
      appearance,
      accentHex,
      fontSize,
      fontFamily,
    };
    this.version += 1;
    this.applyCSSVariables(this.currentParams);
  }

  private applyCSSVariables(params: Required<SetThemeParams>): void {
    if (typeof document === "undefined") {
      return;
    }
    const root = document.documentElement;
    root.dataset.appearance = params.appearance;
    root.style.setProperty("--rede-accent", params.accentHex);
    root.style.setProperty("--rede-cursor", params.accentHex);
    root.style.setProperty("--rede-font-size", `${params.fontSize}px`);
    root.style.setProperty("--rede-font-family", params.fontFamily);

    const selectionAlpha = params.appearance === "dark" ? 0.34 : 0.22;
    const bracketAlpha = params.appearance === "dark" ? 0.25 : 0.16;
    const selectionColor = hexToRgba(params.accentHex, selectionAlpha);
    const bracketColor = hexToRgba(params.accentHex, bracketAlpha);
    if (selectionColor) {
      root.style.setProperty("--rede-selection", selectionColor);
    }
    if (bracketColor) {
      root.style.setProperty("--rede-bracket-bg", bracketColor);
    }
  }
}
