import AppKit
import SwiftUI

struct LibraryImportProgressMenu: View {
    let queue: LibraryImportQueue
    let openPDFSettings: () -> Void
    @State private var presenter = ImportPanelPresenter()
    @State private var hovering = false

    var body: some View {
        Button {
            presenter.present(queue, openPDFSettings: openPDFSettings)
        } label: {
            HStack(spacing: 6) {
                if queue.isActive {
                    ImportProgressRing(fraction: queue.overallFraction)
                } else if queue.failedCount == 0 {
                    Image(systemName: "checkmark")
                        .macIcon(.inlineMeta, weight: .medium)
                        .foregroundStyle(.secondary)
                        .frame(width: 15, height: 15)
                } else {
                    Image(systemName: "exclamationmark.circle.fill")
                        .macIcon(.inlineMeta)
                        .foregroundStyle(.red)
                        .frame(width: 15, height: 15)
                }
                summary
            }
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.primary.opacity(hovering || presenter.isOpen ? 0.08 : 0), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background(ImportMenuAnchor(presenter: presenter).allowsHitTesting(false))
        .onHover { hovering = $0 }
        .accessibilityLabel("导入进度")
        .accessibilityValue(queue.isActive ? LibraryImportQueue.formattedPercent(queue.overallFraction) : completionText)
        .help("导入进度")
        .onDisappear { presenter.dismiss() }
    }

    private var summary: some View {
        HStack(spacing: 0) {
            if queue.totalCount == 1, let item = queue.items.first {
                Text(item.title)
                    .truncationMode(.tail)
                    .frame(maxWidth: 120)
                Text(" · \(queue.isActive ? detail(for: item) : completionText)")
            } else if let item = queue.activePDFItem ?? queue.items.first(where: { !$0.isFinished }) {
                Text(item.title)
                    .truncationMode(.tail)
                    .frame(maxWidth: 110)
                Text(" · \(detail(for: item))")
            } else {
                Text(completionText)
            }
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private var completionText: String {
        let failures = queue.failedCount
        if queue.totalCount == 1 { return failures == 0 ? "已导入" : "导入失败" }
        return failures == 0 ? "已导入 \(queue.succeededCount) 本" : "导入完成（\(failures) 项失败）"
    }

    private func detail(for item: ImportQueueItem) -> String {
        if queue.totalCount == 1 {
            if case .waiting = item.state { return "\(item.statusText) 0%" }
            return item.statusText
        }
        let status = item.isPDF ? item.statusText : LibraryImportQueue.formattedPercent(queue.overallFraction)
        return "\(status) (\(queue.currentIndex)/\(queue.totalCount))"
    }
}

private extension ImportQueueItem {
    var statusText: String {
        guard case .converting(let fraction, _) = state else { return rowStatusText }
        return "\(rowStatusText) \(LibraryImportQueue.formattedPercent(fraction))"
    }

    var rowStatusText: String {
        switch state {
        case .waiting: isPDF ? "等待转换" : "等待导入"
        case .converting(_, let stage): stage.label
        case .importing: "导入中"
        case .completed: "已导入"
        case .failed(let error): error.localizedDescription
        }
    }
}

private struct ImportMenuAnchor: NSViewRepresentable {
    let presenter: ImportPanelPresenter

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        presenter.anchorView = nsView
    }
}

@MainActor @Observable
private final class ImportPanelPresenter: NSObject {
    @ObservationIgnored weak var anchorView: NSView?
    @ObservationIgnored private weak var activeQueue: LibraryImportQueue?
    @ObservationIgnored private var anchorInWindow: NSRect = .zero
    @ObservationIgnored private var hostingController: NSViewController?
    @ObservationIgnored private var mouseMonitor: Any?
    @ObservationIgnored private var keyMonitor: Any?
    private var panel: NSPanel?
    var isOpen: Bool { panel != nil }

    isolated deinit {
        dismiss()
    }

    func present(_ queue: LibraryImportQueue, openPDFSettings: @escaping () -> Void) {
        guard !isOpen, queue.hasItems, let anchorView, let parentWindow = anchorView.window else { return }

        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false

        let content = ImportQueueMenuContent(
            queue: queue,
            openPDFSettings: openPDFSettings,
            closeMenu: { [weak self] in self?.dismiss() }
        )
        .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self, weak panel] size in
            DispatchQueue.main.async {
                guard let self, let panel, self.panel === panel else { return }
                self.updateFrame(for: size)
            }
        }
        let controller = NSHostingController(rootView: content)
        controller.sizingOptions = []
        hostingController = controller

        let glassView = NSGlassEffectView()
        glassView.style = .regular
        glassView.cornerRadius = 14
        glassView.contentView = controller.view
        panel.contentView = glassView

        anchorInWindow = anchorView.convert(anchorView.bounds, to: nil)
        self.panel = panel
        activeQueue = queue
        queue.onIdle = { [weak self] in self?.dismiss() }
        updateFrame(for: controller.sizeThatFits(in: .zero))
        parentWindow.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        observeDismissal(in: parentWindow)
    }

    private func updateFrame(for size: CGSize) {
        guard let panel, let anchorView, let parentWindow = anchorView.window else { return }
        let anchorOnScreen = parentWindow.convertToScreen(anchorInWindow)
        let pinnedTopY = anchorOnScreen.minY - 6
        let preferredX = anchorView.userInterfaceLayoutDirection == .rightToLeft
            ? anchorOnScreen.maxX - size.width : anchorOnScreen.minX
        let bounds = parentWindow.frame
        var originX = max(bounds.minX, min(preferredX, bounds.maxX - size.width))
        var originY = pinnedTopY - size.height
        if let visibleFrame = parentWindow.screen?.visibleFrame {
            originX = max(visibleFrame.minX, min(originX, visibleFrame.maxX - size.width))
            originY = max(visibleFrame.minY, originY)
        }

        let frame = panel.frame
        guard abs(frame.origin.x - originX) >= 0.5 || abs(frame.origin.y - originY) >= 0.5
            || abs(frame.width - size.width) >= 0.5 || abs(frame.height - size.height) >= 0.5 else { return }
        panel.setFrame(NSRect(x: originX, y: originY, width: size.width, height: size.height), display: true)
    }

    private func observeDismissal(in parentWindow: NSWindow) {
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            guard let self, let panel = self.panel, event.window !== panel else { return event }
            defer { self.dismiss() }
            if let anchorView = self.anchorView, event.window === panel.parent,
               anchorView.bounds.contains(anchorView.convert(event.locationInWindow, from: nil)) {
                return nil
            }
            return event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            self?.dismiss()
            return nil
        }

        let center = NotificationCenter.default
        let selector = #selector(handleDismissal(_:))
        center.addObserver(self, selector: selector, name: NSApplication.didResignActiveNotification, object: nil)
        center.addObserver(self, selector: selector, name: NSMenu.didBeginTrackingNotification, object: nil)
        for name in [NSWindow.willCloseNotification, NSWindow.didResizeNotification,
                     NSWindow.willEnterFullScreenNotification, NSWindow.willExitFullScreenNotification] {
            center.addObserver(self, selector: selector, name: name, object: parentWindow)
        }
    }

    @objc private func handleDismissal(_ notification: Notification) {
        dismiss()
    }

    func dismiss() {
        guard let panel else { return }
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        mouseMonitor = nil
        keyMonitor = nil
        NotificationCenter.default.removeObserver(self)
        activeQueue?.onIdle = nil
        activeQueue = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        self.panel = nil
        hostingController = nil
    }
}

private struct ImportQueueMenuContent: View {
    let queue: LibraryImportQueue
    let openPDFSettings: () -> Void
    let closeMenu: () -> Void

    private enum Footer {
        case hidden, cancelAll, completed
    }

    var body: some View {
        let isActive = queue.isActive
        let footer: Footer = if isActive { queue.canCancelAll ? .cancelAll : .hidden } else { .completed }

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(isActive ? "正在导入" : "导入完成")
                    .fontWeight(.semibold)
                if isActive && queue.totalCount > 1 {
                    Text("（\(queue.currentIndex)/\(queue.totalCount)）")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else if !isActive && queue.failedCount > 0 {
                    Text("（\(queue.failedCount) 项失败）")
                        .foregroundStyle(.red)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Color.primary.opacity(0.08)
                .frame(height: 0.5)

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(queue.items) { item in
                        ImportQueueRow(item: item) {
                            queue.cancel(item.id)
                        }
                    }
                }
                .padding(.horizontal, 14)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 280)

            if footer != .hidden {
                Color.primary.opacity(0.08)
                    .frame(height: 0.5)

                HStack {
                    if footer == .completed && queue.hasPDFSettingsError {
                        MenuActionButton(target: .title("前往设置")) {
                            closeMenu()
                            queue.dismissCompleted()
                            openPDFSettings()
                        }
                        .frame(width: 66, height: 24)
                    }
                    Spacer(minLength: 0)
                    if footer == .cancelAll {
                        MenuActionButton(target: .title("取消全部")) {
                            queue.cancelAll()
                        }
                        .frame(width: 66, height: 24)
                    } else {
                        MenuActionButton(target: .title("确认")) {
                            queue.dismissCompleted()
                            closeMenu()
                        }
                        .frame(width: 42, height: 24)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 5)
                .padding(.bottom, 2)
            }
        }
        .padding(.vertical, 5)
        .frame(width: 300)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: queue.totalCount) { _, count in
            if count == 0 { closeMenu() }
        }
    }
}

private struct ImportQueueRow: View {
    let item: ImportQueueItem
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            switch item.state {
            case .converting(let fraction, _):
                HStack(spacing: 5) {
                    Text(LibraryImportQueue.formattedPercent(fraction))
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    ImportProgressRing(fraction: fraction, size: 14, lineWidth: 2)
                }
                .fixedSize()
            case .waiting:
                EmptyView()
            case .importing:
                ProgressView().controlSize(.mini)
            case .completed:
                Image(systemName: "checkmark")
                    .macIcon(.inlineMeta, weight: .medium)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
                    .macIcon(.inlineMeta)
                    .foregroundStyle(.red)
                    .frame(width: 20, height: 20)
            }
            if item.isCancellable {
                MenuActionButton(target: .item(item.title), action: cancel)
                    .frame(width: 20, height: 20)
            }
        }
        .padding(.vertical, 7)
    }

    private var subtitle: String {
        if case .failed = item.state { return item.rowStatusText }
        guard item.isPDF, let pageCount = item.pageCount, pageCount > 0 else { return item.rowStatusText }
        return "\(item.rowStatusText) | 共 \(pageCount.formatted()) 页"
    }

    private var statusColor: Color {
        if case .failed = item.state { return .red }
        return .secondary
    }
}

private struct MenuActionButton: View {
    enum Target {
        case item(String)
        case title(String)
    }

    let target: Target
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Group {
                switch target {
                case .item(let title):
                    Image(systemName: "xmark")
                        .macIcon(.microControl)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.primary.opacity(hovering ? 0.1 : 0), in: Circle())
                        .help("取消导入")
                        .accessibilityLabel("取消导入\(title)")
                case .title(let title):
                    Text(title)
                        .font(.system(size: 12))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.primary.opacity(hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel(title)
                }
            }
            .foregroundStyle(hovering ? Color.primary : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
