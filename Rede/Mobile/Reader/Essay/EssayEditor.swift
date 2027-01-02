import SwiftData
import SwiftUI
import UIKit
import os

private let essayLog = Logger(subsystem: "Rede", category: "Essay")

enum EssayDropdown: Equatable {
    case essays, more
}

struct EssayEditorScope {
    let title: String
    let isNewDisabled: Bool
    let onNew: () -> Void
    private let makeCanvas: (CGFloat) -> EssayCanvas

    init(title: String, isNewDisabled: Bool, onNew: @escaping () -> Void, makeCanvas: @escaping (CGFloat) -> EssayCanvas) {
        self.title = title
        self.isNewDisabled = isNewDisabled
        self.onNew = onNew
        self.makeCanvas = makeCanvas
    }

    func canvas(horizontalInset: CGFloat) -> EssayCanvas {
        makeCanvas(horizontalInset)
    }

    var titleButton: some View {
        DropdownButton(item: EssayDropdown.essays, alignment: .center, size: .standard(268)) { open in
            HStack(spacing: 5) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .mobileIcon(.dropdownChevron)
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
            .hoverEffect(.highlight)
        }
        .accessibilityLabel("切换随笔，\(title)")
    }

    var newButton: some View {
        Button("新建随笔", systemImage: "square.and.pencil", action: onNew)
            .disabled(isNewDisabled)
    }

    var moreButton: some View {
        DropdownButton(item: EssayDropdown.more, alignment: .trailing, size: .standard(204)) { _ in
            Label("更多", systemImage: "ellipsis")
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
    }
}

struct EssayCanvas: View {
    let draft: EssayDraft?
    let horizontalInset: CGFloat
    let fontSize: CGFloat
    let ink: UIColor
    @Binding var isEditing: Bool
    let onDismissKeyboard: () -> Void

    private var settings: Settings { .shared }

    private var characterCount: Int {
        (draft?.text ?? "").count { !$0.isWhitespace }
    }

    var body: some View {
        ZStack {
            if let draft {
                EssayTextView(
                    draft: draft,
                    fontSize: fontSize,
                    ink: ink,
                    horizontalInset: horizontalInset,
                    autoFocus: draft.essay == nil && draft.isBlank,
                    isEditing: $isEditing
                )
                .id(ObjectIdentifier(draft))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(Color.primary.opacity(0.06))
                    .frame(height: 0.5)
                HStack(spacing: 12) {
                    Spacer(minLength: 0)
                    Text("\(characterCount) 字")
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                    if isEditing {
                        Button(action: onDismissKeyboard) {
                            Label("收起键盘", systemImage: "keyboard.chevron.compact.down")
                                .labelStyle(.iconOnly)
                                .mobileIcon(.panelAction)
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 40)
                                .contentShape(.rect)
                                .hoverEffect(.highlight)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, horizontalInset)
                .frame(height: 40)
            }
            .background(ChromeStyle(background: settings.readerStyle.background, level: .panel))
        }
    }
}

struct EssayEditor<Content: View>: View {
    let bookID: String
    let session: EssaySession
    @ViewBuilder let content: (EssayEditorScope) -> Content

    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var settings = Settings.shared
    @Query private var essays: [Essay]
    @State private var confirmingDelete = false
    @State private var sharedFile: SharedFile?
    @State private var copyTrigger = 0
    @State private var isEditing = false

    init(bookID: String, session: EssaySession, @ViewBuilder content: @escaping (EssayEditorScope) -> Content) {
        self.bookID = bookID
        self.session = session
        self.content = content
        _essays = Query(
            filter: #Predicate<Essay> { $0.bookID == bookID },
            sort: [SortDescriptor(\Essay.updatedAt, order: .reverse), SortDescriptor(\Essay.created, order: .reverse)]
        )
    }

    private var draft: EssayDraft? {
        session.draft
    }

    private var text: String {
        draft?.text ?? ""
    }

    private var currentTitle: String {
        let title = Essay.title(of: text)
        return title.isEmpty ? "新随笔" : title
    }

    private var isNewDisabled: Bool {
        draft?.essay == nil && (draft?.isBlank ?? true)
    }

    private var fontSize: CGFloat {
        settings.essayFontSize.resolvedSize(fontScale: settings.readerStyle.fontScale)
    }

    private var ink: UIColor {
        let value = UInt32(settings.readerStyle.textColor(for: colorScheme).dropFirst(), radix: 16) ?? 0
        return UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    var body: some View {
        let scope = EssayEditorScope(
            title: currentTitle,
            isNewDisabled: isNewDisabled,
            onNew: { session.open(nil) },
            makeCanvas: { horizontalInset in
                EssayCanvas(
                    draft: draft,
                    horizontalInset: horizontalInset,
                    fontSize: fontSize,
                    ink: ink,
                    isEditing: $isEditing,
                    onDismissKeyboard: dismissKeyboard
                )
            }
        )

        content(scope)
            .dropdownHost(background: ChromeStyle(background: settings.readerStyle.background, level: .card)) { (menu: EssayDropdown) in
                switch menu {
                case .essays:
                    essayMenuRows
                case .more:
                    moreMenuRows
                }
            }
            .fileSharePresenter(file: $sharedFile)
            .sensoryFeedback(.success, trigger: copyTrigger)
            .confirmationDialog("删除这篇随笔？", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive, action: deleteCurrent)
            }
            .onDisappear { session.close() }
    }

    @ViewBuilder
    private var essayMenuRows: some View {
        if essays.isEmpty {
            DropdownRow(title: "暂无随笔") {}
                .disabled(true)
        } else {
            ForEach(essays) { essay in
                let isSelected = essay.id == draft?.essay?.id
                let title = isSelected ? Essay.title(of: text) : essay.title
                DropdownRow(
                    title: title.isEmpty ? "无标题" : title,
                    detail: essay.lastUpdated.formatted(.relative(presentation: .named)),
                    selected: isSelected,
                    titleLineLimit: 1
                ) {
                    if !isSelected {
                        dismissKeyboard()
                        session.open(essay)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var moreMenuRows: some View {
        let isBlank = draft?.isBlank ?? true
        DropdownHeading(title: "字号")
        ForEach(CompanionFontSize.allCases) { option in
            DropdownRow(title: option.name, selected: settings.essayFontSize == option) {
                settings.essayFontSize = option
            }
        }

        DropdownDivider()

        DropdownRow(title: "复制随笔", systemImage: "doc.on.doc") {
            copyContent()
        }
        .disabled(isBlank)

        DropdownRow(title: "导出", systemImage: "square.and.arrow.up") {
            export()
        }
        .disabled(isBlank)

        DropdownDivider()

        DropdownRow(title: "删除", systemImage: "trash", role: .destructive) {
            dismissKeyboard()
            confirmingDelete = true
        }
        .disabled(isNewDisabled)
    }

    private func copyContent() {
        draft?.flush(commitMarkedText: true)
        UIPasteboard.general.string = text
        copyTrigger += 1
    }

    private func export() {
        dismissKeyboard()
        draft?.flush(commitMarkedText: true)
        let content = text
        let sanitized = Essay.title(of: content)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = sanitized.isEmpty ? "随笔" : String(sanitized.prefix(80))
        do {
            sharedFile = try SharedFile.temporary(
                data: Data(content.utf8),
                filename: "\(base).txt"
            )
        } catch {
            essayLog.error("导出随笔失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    private func deleteCurrent() {
        let targetID = draft?.essay?.id
        let next = essays.first { $0.id != targetID }
        session.deleteCurrent(next: next)
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}
