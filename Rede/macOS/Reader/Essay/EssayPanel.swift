import AppKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import os

@Observable
final class EssayDraft {
    private static let log = Logger(subsystem: "Rede", category: "Essay")
    private static let coalesceDelay: Duration = .milliseconds(300)
    private static let maxSaveInterval: Duration = .milliseconds(1500)

    private let bookID: String
    private let context: ModelContext
    private(set) var essay: Essay?
    private(set) var text: String
    private var lastSavedText: String
    private var dirtySince: ContinuousClock.Instant?
    private var saveTask: Task<Void, Never>?
    private(set) var isClosed = false

    @ObservationIgnored var readEditor: ((Bool) -> String?)?

    init(essay: Essay?, bookID: String, context: ModelContext) {
        self.essay = essay
        self.bookID = bookID
        self.context = context
        let initial = essay?.text ?? ""
        text = initial
        lastSavedText = initial
    }

    var isBlank: Bool {
        text.allSatisfy(\.isWhitespace)
    }

    func edit(_ newText: String) {
        guard !isClosed, newText != text else { return }
        text = newText

        if text == lastSavedText || (essay == nil && isBlank) {
            cancelScheduledSave()
            dirtySince = nil
            return
        }

        if essay == nil {
            persist()
            return
        }

        let now = ContinuousClock.now
        if let dirtySince, dirtySince.duration(to: now) >= Self.maxSaveInterval {
            persist()
            return
        }
        if dirtySince == nil {
            dirtySince = now
        }
        scheduleSave()
    }

    func flush(commitMarkedText: Bool = false) {
        guard !isClosed else { return }
        if let latest = readEditor?(commitMarkedText), latest != text {
            text = latest
        }
        persist()
    }

    func close() {
        guard !isClosed else { return }
        flush(commitMarkedText: true)
        isClosed = true
        readEditor = nil
        cancelScheduledSave()
        if let essay, isBlank {
            context.delete(essay)
            self.essay = nil
            saveContext()
        }
    }

    func delete() {
        isClosed = true
        readEditor = nil
        cancelScheduledSave()
        guard let essay else { return }
        context.delete(essay)
        self.essay = nil
        saveContext()
    }

    private func scheduleSave() {
        cancelScheduledSave()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.coalesceDelay)
            guard !Task.isCancelled else { return }
            self?.persist()
        }
    }

    private func cancelScheduledSave() {
        saveTask?.cancel()
        saveTask = nil
    }

    private func persist() {
        cancelScheduledSave()
        dirtySince = nil
        guard !isClosed, text != lastSavedText else { return }
        if let essay {
            let now = Date.now
            essay.text = text
            essay.updated = now
            essay.updatedAt = now
        } else if !isBlank {
            let created = Essay(bookID: bookID, text: text)
            context.insert(created)
            essay = created
        } else {
            lastSavedText = text
            return
        }
        if saveContext() {
            lastSavedText = text
        }
    }

    @discardableResult
    private func saveContext() -> Bool {
        guard context.hasChanges else { return true }
        do {
            try context.save()
            return true
        } catch {
            Self.log.error("保存随笔失败：\(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

@Observable
final class EssaySession {
    private var bookID = ""
    private var context: ModelContext?
    private(set) var draft: EssayDraft?

    func prepare(bookID: String, context: ModelContext) {
        let sameBook = self.bookID == bookID && self.context === context
        self.bookID = bookID
        self.context = context
        if sameBook, let draft, !draft.isClosed {
            return
        }
        let target: Essay?
        if sameBook, let previous = draft?.essay, !previous.isDeleted, previous.modelContext != nil {
            target = previous
        } else {
            target = latestEssay(bookID: bookID, context: context)
        }
        draft = EssayDraft(essay: target, bookID: bookID, context: context)
    }

    func open(_ essay: Essay?) {
        guard let context else { return }
        draft?.close()
        draft = EssayDraft(essay: essay, bookID: bookID, context: context)
    }

    func deleteCurrent(next: Essay?) {
        guard let draft else { return }
        draft.delete()
        open(next)
    }

    func close() {
        draft?.close()
    }

    private func latestEssay(bookID: String, context: ModelContext) -> Essay? {
        var descriptor = FetchDescriptor<Essay>(
            predicate: #Predicate { $0.bookID == bookID },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse), SortDescriptor(\.created, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }
}

struct EssayPanel: View {
    private static let log = Logger(subsystem: "Rede", category: "Essay")

    let bookID: String
    let session: EssaySession

    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var settings = Settings.shared
    @Query private var essays: [Essay]
    @State private var confirmingDelete = false
    @State private var hoveringMore = false

    init(bookID: String, session: EssaySession) {
        self.bookID = bookID
        self.session = session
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

    private var fontSize: CGFloat {
        min(max((15 * CGFloat(settings.readerStyle.fontScale) / 125).rounded(), 13), 19)
    }

    private var ink: NSColor {
        let value = UInt32(settings.readerStyle.textColor(for: colorScheme).dropFirst(), radix: 16) ?? 0
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                       green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255,
                       alpha: 1)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)
                .padding(.horizontal, 14)
            ZStack {
                if let draft {
                    EssayTextView(draft: draft, fontSize: fontSize, ink: ink)
                        .id(ObjectIdentifier(draft))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .onDisappear { session.close() }
        .confirmationDialog("删除这篇随笔？", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive, action: deleteCurrent)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            AIMenuTrigger(
                title: Essay.title(of: text).isEmpty ? "新随笔" : Essay.title(of: text),
                chevron: "chevron.down",
                font: .system(size: 13, weight: .semibold),
                height: 28,
                horizontalPadding: 7,
                emphasized: true
            ) {
                if essays.isEmpty {
                    Button("暂无随笔") {}
                        .disabled(true)
                } else {
                    ForEach(essays) { essay in
                        let title = essay.id == draft?.essay?.id ? Essay.title(of: text) : essay.title
                        Toggle(isOn: Binding(
                            get: { essay.id == draft?.essay?.id },
                            set: { _ in if essay.id != draft?.essay?.id { session.open(essay) } }
                        )) {
                            Text(title.isEmpty ? "无标题" : title)
                            Text(essay.lastUpdated.formatted(.relative(presentation: .named)))
                        }
                    }
                }
            }

            Spacer(minLength: 8)

            AIIconButton(systemImage: "square.and.pencil", help: "新建随笔",
                         disabled: draft?.essay == nil && (draft?.isBlank ?? true)) {
                session.open(nil)
            }

            moreMenu
        }
        .padding(.horizontal, 7)
        .padding(.top, 4)
        .padding(.bottom, 7)
    }

    private var moreMenu: some View {
        Menu {
            Button {
                draft?.flush(commitMarkedText: true)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            } label: {
                Label("复制随笔内容", systemImage: "doc.on.doc")
            }
            .disabled(draft?.isBlank ?? true)

            Button {
                export()
            } label: {
                Label("导出为文件", systemImage: "square.and.arrow.up")
            }
            .disabled(draft?.isBlank ?? true)

            Divider()

            Button(role: .destructive) {
                confirmingDelete = true
            } label: {
                Label("删除", systemImage: "trash")
            }
            .disabled(draft?.essay == nil && (draft?.isBlank ?? true))
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(hoveringMore ? .primary : .secondary)
                .frame(width: 28, height: 28)
                .background(
                    hoveringMore ? Color.primary.opacity(0.07) : .clear,
                    in: RoundedRectangle(cornerRadius: 7)
                )
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { hoveringMore = $0 }
        .animation(.easeOut(duration: 0.12), value: hoveringMore)
        .help("更多选项")
    }

    private var footer: some View {
        HStack {
            Spacer()
            Text("\(text.count { !$0.isWhitespace }) 字")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func deleteCurrent() {
        let targetID = draft?.essay?.id
        let next = essays.first { $0.id != targetID }
        session.deleteCurrent(next: next)
    }

    private func export() {
        draft?.flush(commitMarkedText: true)
        let content = text
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "\(Essay.title(of: content)).txt"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try content.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                Self.log.error("导出随笔失败：\(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
