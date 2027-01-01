import SwiftUI
import AppKit

private extension ReaderSearch {
    var pageSize: Int { 50 }
    var page: Int { (selected ?? 0) / pageSize }
}

struct ReaderSearchView: View {
    @Environment(\.pixelLength) private var pixelLength
    @Bindable var search: ReaderSearch
    let onQueryChange: (String) -> Void
    let onChoose: (Int) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BookSearchField(query: search.query, focusRequest: search.focusRequest,
                            onChange: onQueryChange,
                            onSubmit: {
                                if !search.hits.isEmpty {
                                    onChoose(search.selected ?? search.page * search.pageSize)
                                }
                            }, onClose: onClose, onMove: { step in
                                if let row = search.adjacent(step) { search.select(row) }
                            })
                .frame(height: 26)
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 10)
            Divider()
            searchContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onExitCommand(perform: onClose)
    }

    @ViewBuilder
    private var searchContent: some View {
        if let failure = search.failure {
            ContentUnavailableView("无法搜索本书", systemImage: "exclamationmark.magnifyingglass",
                                   description: Text(failure))
        } else if search.query.isEmpty || search.index == nil || search.searching {
            Color.clear
        } else if search.hits.isEmpty {
            ContentUnavailableView.search(text: search.query)
        } else if let index = search.index {
            results(index)
        }
    }

    private func results(_ index: BookSearch) -> some View {
        let hits = search.hits
        let length = search.length
        let titles = search.titles
        let first = search.page * search.pageSize
        let limit = min(first + search.pageSize, hits.count)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("\(hits.count) 处匹配")
                Spacer()
                if hits.count > search.pageSize {
                    Text("\(first + 1)–\(limit)")
                    Button("上一组", systemImage: "chevron.left") { changePage(-1) }
                        .macIcon(.microControl)
                        .disabled(first == 0)
                    Button("下一组", systemImage: "chevron.right") { changePage(1) }
                        .macIcon(.microControl)
                        .disabled(limit == hits.count)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(first..<limit, id: \.self) { row in
                        let hit = hits[row]
                        VStack(alignment: .leading, spacing: 2) {
                            if row == first || hits[row - 1].chapter != hit.chapter {
                                HStack(spacing: 8) {
                                    Text(titles[hit.chapter])
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .layoutPriority(1)
                                        .accessibilityAddTraits(.isHeader)
                                    Rectangle()
                                        .fill(.separator)
                                        .frame(height: pixelLength)
                                        .accessibilityHidden(true)
                                }
                                .padding(.horizontal, 6)
                                .padding(.top, row == first ? 6 : 16)
                            } else {
                                Divider()
                                    .opacity(0.5)
                                    .padding(.horizontal, 6)
                            }
                            let s = index.snippet(hit, length: length)
                            Button { onChoose(row) } label: {
                                Text("\(s.before)\(Text(s.match).bold())\(s.after)")
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(6)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("reader.search.result.\(row)")
                            .background(search.selected == row ? Color.accentColor.opacity(0.16) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                        }
                        .id(row)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 6)
            }
            .scrollPosition(id: $search.scrollID)
        }
    }

    private func changePage(_ step: Int) {
        search.select((search.page + step) * search.pageSize)
    }
}

struct SearchNavigationBar: View {
    @Environment(\.colorScheme) private var colorScheme
    let query: String
    let chapter: String
    let selected: Int
    let count: Int
    let onOpen: () -> Void
    let onMove: (Int) -> Void
    let onClose: () -> Void

    let background: BackgroundColor
    let bounds: CGSize
    @Binding var offset: CGSize
    @State private var size: CGSize = .zero
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        HStack(spacing: 2) {
            Button(action: onOpen) {
                Label("查看搜索结果", systemImage: "magnifyingglass")
                    .macIcon(.compactAction)
            }
            .help("查看搜索结果（⌘F）")
            HStack(spacing: 2) {
                Text(query)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .frame(maxWidth: 160, alignment: .leading)
                    .help("\(chapter)\n拖动以移动搜索导航条")
                Text("\(selected + 1) / \(count)")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .padding(.leading, 5)
                    .help("拖动以移动搜索导航条")
                Rectangle()
                    .fill(.foreground.opacity(0.32))
                    .frame(width: 1, height: 14)
                    .padding(.horizontal, 4)
            }
            .frame(height: 36)
            .contentShape(.rect)
            .pointerStyle(drag == .zero ? .grabIdle : .grabActive)
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .global)
                    .updating($drag) { value, state, _ in state = value.translation }
                    .onEnded { offset = position(for: $0.translation) }
            )
            ForEach([-1, 1], id: \.self) { step in
                Button { onMove(step) } label: {
                    Label(step < 0 ? "上一处" : "下一处", systemImage: step < 0 ? "chevron.left" : "chevron.right")
                        .macIcon(.compactAction)
                }
                .disabled(count < 2)
                .help(step < 0 ? "上一处（⇧⌘G）" : "下一处（⌘G）")
            }
            Button(action: onClose) {
                Label("退出搜索", systemImage: "xmark")
                    .macIcon(.compactAction)
            }
            .help("退出搜索（Esc）")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(SearchNavigationButtonStyle())
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 6)
        .frame(height: 36)
        .fixedSize()
        .foregroundStyle(TextColor.swatch(for: colorScheme))
        .background(background.floatingCardSwatch(for: colorScheme), in: .capsule)
        .overlay {
            Capsule()
                .strokeBorder(TextColor.swatch(for: colorScheme).opacity(0.24), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.14), radius: 6, y: 2)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .offset(position(for: drag))
    }

    private func position(for translation: CGSize) -> CGSize {
        let width = max(0, bounds.width - size.width)
        let height = max(0, bounds.height - size.height)
        return CGSize(
            width: min(0, max(-width, max(-width, offset.width) + translation.width)),
            height: max(0, min(height, min(height, offset.height) + translation.height))
        )
    }
}

private struct SearchNavigationButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Feedback(configuration: configuration)
    }

    private struct Feedback: View {
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false
        let configuration: ButtonStyleConfiguration

        var body: some View {
            let pressed = enabled && configuration.isPressed
            configuration.label
                .scaleEffect(pressed && !reduceMotion ? 0.9 : 1)
                .opacity(enabled ? 1 : 0.32)
                .frame(width: 24, height: 26)
                .background {
                    Circle().fill(.foreground.opacity(pressed ? 0.18 : enabled && hovering ? 0.09 : 0))
                }
                .contentShape(.rect)
                .pointerStyle(.default)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.1), value: hovering)
                .animation(.easeOut(duration: 0.07), value: pressed)
        }
    }
}

private struct BookSearchField: NSViewRepresentable {
    let query: String
    let focusRequest: Int
    let onChange: (String) -> Void
    let onSubmit: () -> Void
    let onClose: () -> Void
    let onMove: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.cell?.isScrollable = true
        field.focusRingType = .none
        field.placeholderString = "在本书中搜索"
        field.setAccessibilityLabel("在本书中搜索")
        field.delegate = context.coordinator
        field.stringValue = query
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        if field.request != focusRequest {
            field.request = focusRequest
            field.focus()
        }
    }

    final class Field: NSSearchField {
        var request: Int?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            focus()
        }

        func focus() {
            guard let window else { return }
            window.makeFirstResponder(self)
            selectText(nil)
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: BookSearchField

        init(_ parent: BookSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField,
                  (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            parent.onChange(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit()
            case #selector(NSResponder.cancelOperation(_:)): parent.onClose()
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1)
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1)
            default: return false
            }
            return true
        }
    }
}
