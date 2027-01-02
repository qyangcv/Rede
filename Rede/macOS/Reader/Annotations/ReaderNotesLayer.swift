import AppKit
import Observation
import SwiftUI

@Observable
final class ReaderNoteState {
    var editingNote: EditingNote?
    var hoveredMarginNoteID: String?
    var marginNoteRects: [CGRect] = []

    var isEditing: Bool { editingNote != nil }
    var isHoveringMarginNote: Bool { hoveredMarginNoteID != nil }

    func open(id: String, rect: CGRect, in session: ReaderSession) {
        if editingNote?.id == id {
            editingNote?.anchor = rect
            return
        }
        commit(in: session)
        guard let annotation = session.annotation(id: id) else { return }
        editingNote = EditingNote(id: id, anchor: rect, draft: annotation.note)
    }

    func startEditingMarginNote(id: String, in session: ReaderSession) {
        let rect = liveAnchorRect(id: id, in: session) ?? .zero
        open(id: id, rect: rect, in: session)
    }

    func commit(in session: ReaderSession) {
        guard let editing = editingNote else { return }
        editingNote = nil
        if let annotation = session.annotation(id: editing.id) {
            session.setNote(editing.draft, of: annotation)
        }
    }

    func liveAnchorRect(id: String, in session: ReaderSession) -> CGRect? {
        guard let anchor = session.pageHighlights.first(where: { $0.id == id }),
              let viewport = session.pageViewport else { return nil }
        let contentWidth = viewport.contentRight - viewport.contentLeft
        let width = contentWidth * anchor.widthRatio
        let midX = viewport.contentLeft + contentWidth * anchor.midX
        return CGRect(x: midX - width / 2, y: anchor.top, width: width, height: anchor.bottom - anchor.top)
    }

    func liveAnchorRect(for editing: EditingNote, in session: ReaderSession) -> CGRect {
        liveAnchorRect(id: editing.id, in: session) ?? editing.anchor
    }

    func marginNotes(in session: ReaderSession) -> [MarginNoteItem] {
        var items: [MarginNoteItem] = []
        var seen: Set<String> = []
        for anchor in session.pageHighlights {
            guard let annotation = session.annotation(id: anchor.id),
                  !annotation.note.isEmpty || editingNote?.id == anchor.id else { continue }
            seen.insert(anchor.id)
            items.append(MarginNoteItem(id: anchor.id, note: annotation.note,
                                        color: annotation.highlightColor,
                                        anchorMidY: CGFloat((anchor.top + anchor.bottom) / 2),
                                        midX: anchor.midX, widthRatio: anchor.widthRatio))
        }
        if let editing = editingNote, !seen.contains(editing.id),
           let annotation = session.annotation(id: editing.id) {
            let contentWidth = (session.pageViewport?.contentRight ?? 0) - (session.pageViewport?.contentLeft ?? 0)
            let midX = contentWidth > 0
                ? (Double(editing.anchor.midX) - (session.pageViewport?.contentLeft ?? 0)) / contentWidth
                : 0.5
            let widthRatio = contentWidth > 0 ? Double(editing.anchor.width) / contentWidth : 1
            items.append(MarginNoteItem(id: editing.id, note: annotation.note,
                                        color: annotation.highlightColor,
                                        anchorMidY: editing.anchor.midY,
                                        midX: midX, widthRatio: widthRatio))
        }
        return items.sorted { $0.anchorMidY < $1.anchorMidY }
    }
}

struct ReaderNotesLayer: View {
    @Bindable var notes: ReaderNoteState
    let drawerOpen: Bool
    let panelOpen: Bool
    let isSwiping: Bool
    let onActiveHighlightChange: (String?) -> Void
    let onRefocus: () -> Void

    @Environment(ReaderSession.self) private var session
    private var settings: Settings { .shared }

    private var marginLayout: MarginNotesLayout? {
        guard settings.showMarginNotes,
              !drawerOpen,
              !isSwiping,
              let viewport = session.pageViewport else { return nil }
        return MarginNotesLayout(viewport: viewport)
    }

    private var editingDraftBinding: Binding<String> {
        Binding(
            get: { notes.editingNote?.draft ?? "" },
            set: { notes.editingNote?.draft = $0 }
        )
    }

    var body: some View {
        ZStack {
            ZStack {
                if let layout = marginLayout {
                    MarginNotesOverlay(
                        layout: layout,
                        pageKey: MarginNotesPageKey(
                            chapter: session.position?.chapter,
                            offset: session.position?.offset,
                            page: session.page?.page
                        ),
                        items: notes.marginNotes(in: session),
                        editingID: notes.editingNote?.id,
                        editingDraft: editingDraftBinding,
                        hoveredID: $notes.hoveredMarginNoteID,
                        onStartEditing: { notes.startEditingMarginNote(id: $0, in: session) },
                        onChangeColor: { id, color in
                            guard let annotation = session.annotation(id: id) else { return }
                            session.setColor(color, of: annotation)
                        },
                        onDelete: { id in
                            if notes.editingNote?.id == id { notes.editingNote = nil }
                            session.deleteAnnotation(id: id)
                        },
                        onCommit: { notes.commit(in: session) },
                        onOccupiedRectsChange: { rects in
                            if notes.marginNoteRects != rects {
                                notes.marginNoteRects = rects
                            }
                        }
                    )
                    .ignoresSafeArea(edges: .top)
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.16), value: marginLayout != nil)

            ZStack {
                if marginLayout == nil, !drawerOpen,
                   let editing = notes.editingNote,
                   let annotation = session.annotation(id: editing.id) {
                    NoteEditorOverlay(
                        anchor: notes.liveAnchorRect(for: editing, in: session),
                        draft: editingDraftBinding,
                        color: annotation.highlightColor,
                        hasSavedNote: !annotation.note.isEmpty,
                        onChangeColor: { session.setColor($0, of: annotation) },
                        onDelete: {
                            notes.editingNote = nil
                            session.deleteAnnotation(id: annotation.id)
                        },
                        onCommit: { notes.commit(in: session) }
                    )
                    .id(editing.id)
                    .ignoresSafeArea(edges: .top)
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.14), value: notes.editingNote?.id)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: notes.editingNote == nil) { _, closed in
            if closed, !drawerOpen, !panelOpen { onRefocus() }
        }
        .onChange(of: drawerOpen || session.publicationNote != nil) { _, blocked in
            if blocked { notes.commit(in: session) }
        }
        .onChange(of: notes.editingNote?.id ?? notes.hoveredMarginNoteID) { _, id in
            onActiveHighlightChange(id)
        }
        .onChange(of: marginLayout == nil) { _, unavailable in
            if unavailable {
                notes.hoveredMarginNoteID = nil
                notes.marginNoteRects = []
            }
        }
        .onChange(of: session.position) {
            notes.commit(in: session)
            notes.hoveredMarginNoteID = nil
            notes.marginNoteRects = []
        }
    }
}
