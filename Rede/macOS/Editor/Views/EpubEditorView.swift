import SwiftUI

enum EditorChromeMetrics {
    static let topBarHeight: CGFloat = 34
    static let bottomBarHeight: CGFloat = 28
}

struct EditorSidebarContainerView: View {
    @Bindable var session: EditorSession

    var body: some View {
        FileNavigator(
            groups: session.cachedNavigatorGroups,
            tocItems: session.cachedTOCItems,
            selectedEntryID: session.activeEntryID?.uuidString,
            tab: $session.navigatorTab,
            expandedGroups: $session.expandedGroups,
            collapsedTOC: $session.collapsedTOC,
            filesScrollOffsetY: session.filesScrollOffsetY,
            tocScrollOffsetY: session.tocScrollOffsetY,
            onFilesScrollChange: { session.updateFilesScrollOffset($0) },
            onTOCScrollChange: { session.updateTOCScrollOffset($0) },
            onSelectFile: { session.openEntry(idString: $0) },
            onSelectTOC: { path, fragment in
                session.open(target: .path(path, fragment: fragment))
            }
        )
    }
}

struct EditorBannerContainerView: View {
    let session: EditorSession

    var body: some View {
        Group {
            if let draft = session.pendingRecoveryDraft {
                DraftRecoveryBanner(
                    updatedAt: draft.metadata.updatedAt,
                    modifiedCount: draft.metadata.entries.count,
                    baseDigestMismatch: session.recoveryBaseDigestMismatch,
                    onRestore: { session.restorePendingDraft() },
                    onDiscard: { session.discardPendingDraft() }
                )
            } else if session.isBaseMismatchRecoveryMode {
                BaseMismatchRecoveryBanner {
                    session.beginSaveCopy()
                }
            }
        }
    }
}

struct EditorCenterPaneView: View {
    @Bindable var session: EditorSession
    @State private var diagnosticsHeight: CGFloat = 170

    var body: some View {
        VStack(spacing: 0) {
            if !session.tabs.isEmpty {
                EditorTabBar(
                    tabs: session.tabPresentations(),
                    activeID: session.activeEntryID?.uuidString,
                    onSelect: { session.openEntry(idString: $0) },
                    onClose: { session.closeTab(idString: $0) }
                )
            }

            ZStack {
                SourceWebViewContainer(webView: session.bridge.webView)
                    .opacity(showsSourceEditor ? 1 : 0)

                if let entry = session.activeEntry, !entry.kind.isTextEditable,
                   let data = session.activeBinaryData {
                    EditorAssetView(path: entry.path, mediaType: entry.mediaType, data: data)
                } else if session.activeEntry == nil {
                    ContentUnavailableView(
                        "从左侧选择一个文件开始编辑",
                        systemImage: "doc.text.magnifyingglass"
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if session.diagnosticsVisible {
                DiagnosticsPanel(
                    items: session.diagnosticRowItems(),
                    onSelect: { session.jumpToDiagnostic($0) },
                    onRevalidate: { session.revalidateNow() },
                    onClose: {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            session.diagnosticsVisible = false
                        }
                    }
                )
                .frame(height: diagnosticsHeight)
            }
        }
        .allowsHitTesting(session.pendingRecoveryDraft == nil)
        .overlay {
            if session.pendingRecoveryDraft != nil {
                Color.black.opacity(0.06)
            }
        }
        .sheet(item: $session.saveCopyRequest) { request in
            EditorSaveCopySheet(
                request: request,
                onExportFile: { snapshot, url in
                    try await session.exportCopy(snapshot: snapshot, to: url)
                },
                onAddAsNewBook: { snapshot, name in
                    try await session.saveCopyAsNewBook(snapshot: snapshot, name: name)
                }
            )
        }
        .sheet(item: $session.saveBlockedInfo) { info in
            EditorSaveBlockedSheet(info: info) {
                session.beginSaveCopy()
            }
        }
        .sheet(item: $session.positionShiftInfo) { info in
            EditorPositionShiftSheet(
                info: info,
                onConfirm: { session.resolvePositionConfirmation(true) },
                onCancel: { session.resolvePositionConfirmation(false) }
            )
        }
        .sheet(item: $session.remoteConflictInfo) { info in
            EditorRemoteConflictSheet(info: info) {
                session.beginSaveCopy()
            }
        }
        .alert(
            "操作未完成",
            isPresented: Binding(
                get: { session.errorMessage != nil },
                set: { if !$0 { session.errorMessage = nil } }
            )
        ) {
            Button("好") {}
        } message: {
            Text(session.errorMessage ?? "")
        }
    }

    private var showsSourceEditor: Bool {
        guard let entry = session.activeEntry else { return false }
        return entry.kind.isTextEditable
    }
}

struct EditorPreviewContainerView: View {
    let session: EditorSession

    var body: some View {
        EditorPreviewPane(
            preview: session.preview,
            status: session.previewStatus,
            previewPath: session.currentProjection?.path
        )
        .allowsHitTesting(session.pendingRecoveryDraft == nil)
        .overlay {
            if session.pendingRecoveryDraft != nil {
                Color.black.opacity(0.06)
            }
        }
    }
}

struct EditorStatusBarContainerView: View {
    let session: EditorSession

    var body: some View {
        EditorStatusBar(
            errorCount: session.errorCount,
            warningCount: session.warningCount,
            restrictionSummary: session.restrictionSummary,
            previewStatus: session.previewStatus,
            cursorLine: session.cursorLine,
            cursorColumn: session.cursorColumn,
            encodingLabel: session.activeEncodingLabel,
            mediaType: session.activeEntry?.mediaType,
            isSaving: session.isSaving,
            onToggleDiagnostics: {
                withAnimation(.easeInOut(duration: 0.16)) {
                    session.diagnosticsVisible.toggle()
                }
            }
        )
    }
}
