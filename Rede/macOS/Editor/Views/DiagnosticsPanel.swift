import SwiftUI

struct DiagnosticRowItem: Identifiable, Equatable {
    enum Severity: Int, Equatable {
        case error = 0
        case warning = 1
        case info = 2
    }

    let id: String
    let severity: Severity
    let entryID: String?
    let path: String
    let line: Int?
    let column: Int?
    let message: String
    let isPreexisting: Bool
}

struct DiagnosticsPanel: View {
    let items: [DiagnosticRowItem]
    let onSelect: (DiagnosticRowItem) -> Void
    let onRevalidate: () -> Void
    let onClose: () -> Void

    @State private var errorsOnly = false

    private var visibleItems: [DiagnosticRowItem] {
        if errorsOnly {
            return items.filter { $0.severity == .error }
        }
        return items
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Text("诊断问题")
                    .font(.caption.weight(.semibold))
                Text("\(visibleItems.count)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Spacer()

                Toggle("仅显示错误", isOn: $errorsOnly)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)

                MacIconButton(
                    systemImage: "arrow.clockwise",
                    role: .compactAction,
                    help: "全书校验（⇧⌘K）",
                    accessibilityLabel: "全书校验",
                    size: 22,
                    action: onRevalidate
                )

                MacIconButton(
                    systemImage: "xmark",
                    role: .compactAction,
                    help: "隐藏诊断面板",
                    accessibilityLabel: "关闭",
                    size: 22,
                    action: onClose
                )
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(.bar, ignoresSafeAreaEdges: [])

            Divider()

            if visibleItems.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle")
                        .macIcon(.inlineMeta)
                        .foregroundStyle(.secondary)
                    Text(items.isEmpty ? "未发现语法或结构问题" : "没有符合筛选条件的问题")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor), ignoresSafeAreaEdges: [])
            } else {
                List(visibleItems) { item in
                    Button {
                        onSelect(item)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            severityIcon(item.severity)
                            Text(item.message)
                                .font(.callout)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if item.isPreexisting {
                                Text("原书")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(.quaternary, in: Capsule())
                            }
                            Text(locationLabel(for: item))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
                .id(errorsOnly)
            }
        }
    }

    @ViewBuilder
    private func severityIcon(_ severity: DiagnosticRowItem.Severity) -> some View {
        switch severity {
        case .error:
            Image(systemName: "exclamationmark.circle.fill")
                .macIcon(.inlineMeta)
                .foregroundStyle(.red)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .macIcon(.inlineMeta)
                .foregroundStyle(.orange)
        case .info:
            Image(systemName: "info.circle.fill")
                .macIcon(.inlineMeta)
                .foregroundStyle(.secondary)
        }
    }

    private func locationLabel(for item: DiagnosticRowItem) -> String {
        let name = (item.path as NSString).lastPathComponent
        if let line = item.line, let column = item.column {
            return "\(name):\(line):\(column)"
        }
        if let line = item.line {
            return "\(name):\(line)"
        }
        return name
    }
}
