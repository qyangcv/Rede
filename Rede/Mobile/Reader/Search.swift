import SwiftUI
import UIKit

struct ReaderSearchSheet: View {
    @Bindable var search: ReaderSearch
    let reader: Reader
    let onChoose: (Int) -> Void
    var onCancel: (() -> Void)? = nil
    @ScaledMetric(relativeTo: .body) private var fieldHeight: CGFloat = 38

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .mobileIcon(.inlineMeta)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    BookSearchField(query: search.query) { search.update($0, reader: reader) }
                }
                .padding(.leading, 12)
                .padding(.trailing, 4)
                .frame(height: fieldHeight)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
                if let onCancel {
                    Button("取消", action: onCancel)
                        .frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 6)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var content: some View {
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
        let titles = search.titles
        let length = search.length
        return VStack(alignment: .leading, spacing: 0) {
            Text("\(hits.count) 处匹配")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(hits.indices, id: \.self) { row in
                        let hit = hits[row]
                        VStack(alignment: .leading, spacing: 0) {
                            if row == 0 || hits[row - 1].chapter != hit.chapter {
                                Text(titles[hit.chapter])
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityAddTraits(.isHeader)
                                    .padding(.horizontal, 10)
                                    .padding(.top, 16)
                                    .padding(.bottom, 8)
                            }
                            Divider().padding(.horizontal, 10)
                            let snippet = index.snippet(hit, length: length)
                            Button { onChoose(row) } label: {
                                Text("\(snippet.before)\(Text(snippet.match).bold().foregroundStyle(Color.accentColor))\(snippet.after)")
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(3)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .frame(minHeight: 44)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("reader.search.result.\(row)")
                            .background(search.selected == row ? Color.accentColor.opacity(0.12) : .clear,
                                        in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityAddTraits(search.selected == row ? .isSelected : [])
                        }
                        .id(row)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 10)
            }
            .scrollPosition(id: $search.scrollID, anchor: .top)
            .scrollDismissesKeyboard(.immediately)
        }
    }
}

struct SearchNavigationBar: View {
    let query: String
    let chapter: String
    let selected: Int
    let count: Int
    let onOpen: () -> Void
    let onMove: (Int) -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .mobileIcon(.panelAction)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(query)
                            .font(.callout.weight(.medium))
                        HStack(spacing: 5) {
                            Text(chapter)
                            Text("·")
                                .accessibilityHidden(true)
                            Text("\(selected + 1)/\(count)")
                                .monospacedDigit()
                                .fixedSize()
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.trailing, 6)
                .frame(minHeight: UIDevice.current.userInterfaceIdiom == .pad ? 48 : 64)
                .contentShape(.rect)
            }
            .accessibilityHint("查看搜索结果")
            ForEach([-1, 1], id: \.self) { step in
                Button { onMove(step) } label: {
                    Label(step < 0 ? "上一处" : "下一处", systemImage: step < 0 ? "chevron.left" : "chevron.right")
                        .labelStyle(.iconOnly)
                        .mobileIcon(.panelAction)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                        .hoverEffect(.highlight)
                }
                .disabled(count < 2)
            }
            Button(action: onClose) {
                Label("退出搜索", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .mobileIcon(.panelAction)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
                    .hoverEffect(.highlight)
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, 20)
        .padding(.trailing, 8)
    }
}

private struct BookSearchField: UIViewRepresentable {
    let query: String
    let onChange: (String) -> Void

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.delegate = field
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.placeholder = Field.prompt
        field.accessibilityLabel = field.placeholder
        field.text = query
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.returnKeyType = .search
        field.clearButtonMode = .always
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(field, action: #selector(Field.changed), for: .editingChanged)
        field.addTarget(field, action: #selector(Field.submit), for: .editingDidEndOnExit)
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        field.onChange = onChange
    }

    final class Field: UITextField, UITextFieldDelegate {
        static let prompt = "在本书中搜索"
        var onChange: ((String) -> Void)?
        private var pendingClear: Task<Void, Never>?
        private var appeared = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !appeared else { return }
            appeared = true
            if UIDevice.current.userInterfaceIdiom != .pad && !hasText {
                becomeFirstResponder()
            }
        }

        func textFieldShouldClear(_ textField: UITextField) -> Bool {
            placeholder = Self.prompt
            becomeFirstResponder()
            return true
        }

        @objc func changed() {
            pendingClear?.cancel()
            pendingClear = nil
            guard markedTextRange == nil else {
                placeholder = nil
                return
            }
            if !hasText && placeholder == nil {
                pendingClear = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled, let self, !hasText, markedTextRange == nil else { return }
                    commitText()
                }
            } else {
                commitText()
            }
        }

        private func commitText() {
            placeholder = Self.prompt
            onChange?(text ?? "")
        }

        @objc func submit() {
            resignFirstResponder()
        }
    }
}
