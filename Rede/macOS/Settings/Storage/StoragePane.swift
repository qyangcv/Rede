import Combine
import SwiftData
import SwiftUI

nonisolated func storageSize(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file, spellsOutZero: false))
}

struct StoragePane: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(ReaderWindowStore.self) private var readers
    @State private var manager = StorageManager()
    @State private var panels = StoragePanels()
    @State private var showingInfo = false
    @State private var showingUninstall = false
    @State private var copied = false
    private let uninstallCommand = "brew uninstall --force --zap --cask qyangcv/tap/rede"

    var body: some View {
        Form {
            Section {
                ForEach(StorageCategory.allCases) { category in
                    Button {
                        panels.present(category, manager: manager, context: context,
                                       readers: readers, dismissWindow: dismissWindow)
                    } label: {
                        row(category)
                    }
                    .buttonStyle(.plain)
                    .disabled(!manager.loaded)
                }
            } header: {
                HStack(spacing: 8) {
                    Text(manager.incomplete ? "已统计" : "本机占用")
                        .font(.headline)
                    Text(manager.loaded ? storageSize(manager.total) : "—")
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                .padding(.bottom, 6)
            } footer: {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 6) {
                        Text("应用程序 \(manager.loaded ? storageSize(manager.application) : "—")")
                        Text("·")
                        Text("其他数据 \(manager.loaded ? storageSize(manager.other) : "—")")
                        MacIconButton(
                            systemImage: "info.circle",
                            role: .compactAction,
                            help: "其他数据说明",
                            size: 22
                        ) {
                            showingInfo.toggle()
                        }
                        .popover(isPresented: $showingInfo) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("其他数据").font(.headline)
                                    Text("同步元数据、数据库日志和临时文件等。")
                                }
                                .frame(width: 260, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(16)
                            }
                        Spacer()
                        Button("卸载说明") {
                            copied = false
                            showingUninstall = true
                        }
                        .buttonStyle(.link)
                    }
                    .monospacedDigit()
                    if let error = manager.error {
                        Text(error).foregroundStyle(.red).textSelection(.enabled)
                    }
                }
                .padding(.top, 6)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showingUninstall) {
            uninstallInstructions
        }
        .onAppear { manager.start() }
        .onDisappear {
            panels.close()
            manager.stop()
        }
    }

    private var uninstallInstructions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("卸载 Rede").font(.title3.weight(.semibold))
            Text("退出应用程序后，可在终端使用 Homebrew 彻底删除 Rede 及其相关数据。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text(verbatim: uninstallCommand)
                    .font(.system(size: 13, design: .monospaced))
                    .lineLimit(1)
                    .textSelection(.enabled)
                    .fixedSize()
                Spacer(minLength: 0)
                MacIconButton(
                    systemImage: copied ? "checkmark" : "doc.on.doc",
                    role: .compactAction,
                    help: copied ? "已复制" : "复制卸载命令"
                ) {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(uninstallCommand, forType: .string)
                }
            }
            .padding(10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            Button("确认") { showingUninstall = false }
                .keyboardShortcut(.defaultAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 4)
        }
        .frame(minWidth: 470, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        .padding(20)
        .onExitCommand { showingUninstall = false }
    }

    private func row(_ category: StorageCategory) -> some View {
        let bytes = category.size(in: manager)
        let fraction = manager.total > 0 ? min(1, Double(bytes) / Double(manager.total)) : 0
        return HStack(spacing: 10) {
            Text(category.rawValue)
                .frame(width: 52, alignment: .leading)
            StorageBar(fraction: fraction)
            Text(manager.loaded ? fraction.formatted(.percent.precision(.fractionLength(0...1))) : "")
                .foregroundStyle(.secondary)
                .frame(width: 54, alignment: .trailing)
            Text(manager.loaded ? storageSize(bytes) : "—")
                .frame(width: 78, alignment: .trailing)
            Image(systemName: "chevron.right")
                .macIcon(.disclosure)
                .foregroundStyle(.tertiary)
        }
        .monospacedDigit()
        .frame(minHeight: 23)
        .contentShape(Rectangle())
    }
}

private final class StorageWindow: NSWindow {
    var back: (() -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, attachedSheet == nil {
            if let back { back() } else { performClose(nil) }
            return
        }
        super.sendEvent(event)
    }
}

@MainActor
private final class StoragePanels: NSObject, ObservableObject, NSWindowDelegate {
    private var panel: StorageWindow?
    private var category: StorageCategory?
    private weak var manager: StorageManager?
    private var initialFrame: NSRect?

    func present(_ category: StorageCategory, manager: StorageManager, context: ModelContext,
                 readers: ReaderWindowStore, dismissWindow: DismissWindowAction) {
        if let panel, self.category == category || panel.attachedSheet != nil {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        let parent = NSApp.keyWindow
        let origin = panel?.frame ?? parent?.frame
        close()
        initialFrame = origin
        let panel = StorageWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 320),
                            styleMask: [.titled, .closable, .resizable, .miniaturizable],
                            backing: .buffered, defer: false)
        self.panel = panel
        self.category = category
        self.manager = manager
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.isMovable = true
        panel.title = category.rawValue
        panel.contentMinSize = NSSize(width: 480, height: 185)
        let root = Group {
            switch category {
            case .books: BookStorageView(manager: manager, dismissWindow: dismissWindow)
            case .fonts: FontStorageView(manager: manager)
            case .caches: CacheStorageView(manager: manager)
            }
        }
        .environmentObject(self)
        .environment(readers)
        .modelContainer(context.container)
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        panel.contentViewController = host
        panel.makeKeyAndOrderFront(nil)
    }

    func configure(title: String, count: Int, searchable: Bool, back: (() -> Void)?) {
        guard let panel else { return }
        let frame = initialFrame ?? panel.frame
        panel.title = title
        panel.back = back
        let rows = searchable ? 14 : min(max(count, 2), 14)
        let height = CGFloat(145 + 24 * rows)
        panel.setContentSize(NSSize(width: searchable ? 600 : 560, height: height))
        var next = panel.frame
        next.origin.x = frame.midX - next.width / 2
        next.origin.y = initialFrame != nil ? frame.midY - next.height / 2 : frame.maxY - next.height
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: frame.midX, y: frame.midY)) }
        panel.setFrame(panel.constrainFrameRect(next, to: screen), display: true)
        initialFrame = nil
    }

    func close() {
        panel?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === panel else { return }
        panel = nil
        category = nil
        if let manager { Task { await manager.refresh() } }
    }
}

struct StorageTablePane<Content: View>: View {
    @EnvironmentObject private var panels: StoragePanels
    let title: String
    let count: Int
    let unit: String
    let bytes: Int64
    let selectedCount: Int
    let selectedBytes: Int64
    var search: Binding<String>? = nil
    var back: (() -> Void)? = nil
    var busy: Bool = false
    let actionTitle: String
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let back {
                    MacIconButton(
                        systemImage: "chevron.left",
                        role: .compactAction,
                        help: "返回缓存",
                        accessibilityLabel: "返回",
                        action: back
                    )
                }
                Text("\(count) \(unit) · \(back == nil ? "共 " : "")\(storageSize(bytes))")
                    .monospacedDigit()
                Spacer()
                if let search {
                    TextField("搜索书名或作者", text: search)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 210)
                }
            }
            .frame(height: 48)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 10) {
                if selectedCount > 0 {
                    Text("已选 \(selectedCount) 项 · \(storageSize(selectedBytes))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(actionTitle, action: action)
                    .disabled(selectedCount == 0)
                Button("完成") { panels.close() }
                    .keyboardShortcut(.defaultAction)
            }
            .frame(height: 56)
        }
        .padding(.horizontal, 18)
        .disabled(busy)
        .onChange(of: title, initial: true) {
            panels.configure(title: title, count: count, searchable: search != nil, back: back)
        }
    }
}
