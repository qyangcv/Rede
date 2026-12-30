import SwiftUI

struct ReaderMenuContext {
    let canTurnBack: Bool
    let canTurnForward: Bool
    let canGoBack: Bool
    let canGoForward: Bool
    let hasTOC: Bool
    let tocPresented: Bool
    let aiPresented: Bool
    let essayPresented: Bool
    let canBookmark: Bool
    let isBookmarked: Bool
    let turn: (PageDirection) -> Void
    let goBack: () -> Void
    let goForward: () -> Void
    let toggleTOC: () -> Void
    let toggleAI: () -> Void
    let toggleEssay: () -> Void
    let showSearch: () -> Void
    let hasSearchHits: Bool
    let stepSearch: (Int) -> Void
    let toggleBookmark: () -> Void
    let showAnnotations: (Annotation.Kind) -> Void
    let hasHighlights: Bool
    let copyHighlights: () -> Void
    let exportHighlights: () -> Void
    let showStyle: () -> Void
    let editEpub: (() -> Void)?
}

extension FocusedValues {
    @Entry var readerMenuContext: ReaderMenuContext?
}

struct ReaderMenuCommands: View {
    @FocusedValue(\.readerMenuContext) private var context
    private var settings: Settings { .shared }
    private var aiConfig: AIConfig { .shared }
    #if DEBUG
    @AppStorage(SwipePageTurner.customReleaseKey) private var customRelease = true
    @AppStorage(SwipePageTurner.releaseSpeedKey) private var releaseSpeed = SwipePageTurner.ReleaseSpeed.slow
    #endif

    var body: some View {
        Menu("样式") {
            ReaderStyleCommands()
        }

        Divider()

        Button(context?.tocPresented == true ? "隐藏目录" : "显示目录") { context?.toggleTOC() }
            .keyboardShortcut(context?.hasTOC == true ? KeyboardShortcut("b") : nil)
            .disabled(context?.hasTOC != true)
        if aiConfig.isEnabled {
            Button(context?.aiPresented == true ? "隐藏 AI" : "显示 AI") { context?.toggleAI() }
                .keyboardShortcut("b", modifiers: [.command, .option])
                .disabled(context == nil)
        }
        if settings.essayEnabled {
            Button(context?.essayPresented == true ? "隐藏随笔" : "显示随笔") { context?.toggleEssay() }
                .keyboardShortcut("e")
                .disabled(context == nil)
        }

        Divider()

        Button("搜索") { context?.showSearch() }
            .keyboardShortcut(context == nil ? nil : KeyboardShortcut("f"))
            .disabled(context == nil)
        Button("搜索下一处") { context?.stepSearch(1) }
            .keyboardShortcut(context == nil ? nil : KeyboardShortcut("g"))
            .disabled(context?.hasSearchHits != true)
        Button("搜索上一处") { context?.stepSearch(-1) }
            .keyboardShortcut(context == nil ? nil : KeyboardShortcut("g", modifiers: [.command, .shift]))
            .disabled(context?.hasSearchHits != true)

        Divider()

        Button(context?.isBookmarked == true ? "移除书签" : "添加书签") { context?.toggleBookmark() }
            .keyboardShortcut("d")
            .disabled(context?.canBookmark != true)
        Button("显示书签") { context?.showAnnotations(.bookmark) }
            .disabled(context == nil)
        Button("显示高亮与笔记") { context?.showAnnotations(.highlight) }
            .disabled(context == nil)
        Menu("导出高亮与笔记") {
            Button("复制为 Markdown") { context?.copyHighlights() }
            Button("导出为 Markdown") { context?.exportHighlights() }
        }
        .disabled(context?.hasHighlights != true)

        Divider()

        Button("后退") { context?.goBack() }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(context?.canGoBack != true)
        Button("前进") { context?.goForward() }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(context?.canGoForward != true)
        Button("上一页") { context?.turn(.prev) }
            .disabled(context?.canTurnBack != true)
        Button("下一页") { context?.turn(.next) }
            .disabled(context?.canTurnForward != true)
        if settings.epubEditorEnabled {
            Divider()
            Button("在 Editor 中打开") { context?.editEpub?() }
                .disabled(context?.editEpub == nil)
        }
        #if DEBUG
        if settings.epubEditorEnabled {
            Divider()
        }
        Toggle("使用自定义松手动画", isOn: $customRelease)
            .keyboardShortcut("j", modifiers: [.command, .option])
            .disabled(context == nil)
        Menu("松手动画速度") {
            Picker("松手动画速度", selection: $releaseSpeed) {
                Text("慢").tag(SwipePageTurner.ReleaseSpeed.slower)
                Text("标准").tag(SwipePageTurner.ReleaseSpeed.slow)
                Text("快").tag(SwipePageTurner.ReleaseSpeed.fast)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .disabled(context == nil || !customRelease)
        #endif
    }
}
