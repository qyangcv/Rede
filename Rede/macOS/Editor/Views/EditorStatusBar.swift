import SwiftUI

struct EditorStatusBar: View {
    let errorCount: Int
    let warningCount: Int
    let restrictionSummary: String?
    let previewStatus: PreviewStatus
    let cursorLine: Int?
    let cursorColumn: Int?
    let encodingLabel: String?
    let mediaType: String?
    let isSaving: Bool
    let onToggleDiagnostics: () -> Void

    private var shortMediaLabel: String? {
        guard let mediaType, !mediaType.isEmpty else { return nil }
        switch mediaType.lowercased() {
        case "application/xhtml+xml": return "XHTML"
        case "text/html": return "HTML"
        case "text/css": return "CSS"
        case "application/oebps-package+xml": return "OPF"
        case "application/x-dtbncx+xml": return "NCX"
        case "image/svg+xml": return "SVG"
        case "application/xml", "text/xml": return "XML"
        case "application/javascript", "text/javascript": return "JS"
        case "text/plain": return "TXT"
        default:
            if let slash = mediaType.lastIndex(of: "/") {
                let subtype = String(mediaType[mediaType.index(after: slash)...])
                return subtype.uppercased()
            }
            return mediaType.uppercased()
        }
    }

    private var shortEncodingLabel: String? {
        guard let encodingLabel else { return nil }
        return encodingLabel.components(separatedBy: " · ").first
    }

    private var isStalePreview: Bool {
        if case .staleSyntaxError = previewStatus { return true }
        return false
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onToggleDiagnostics) {
                HStack(spacing: 8) {
                    HStack(spacing: 3) {
                        Image(systemName: errorCount > 0 ? "exclamationmark.circle.fill" : "checkmark.circle")
                            .macIcon(.inlineBadge)
                            .foregroundStyle(errorCount > 0 ? .red : .secondary)
                        Text("\(errorCount)")
                            .monospacedDigit()
                            .foregroundStyle(errorCount > 0 ? .primary : .secondary)
                    }
                    HStack(spacing: 3) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .macIcon(.inlineBadge)
                            .foregroundStyle(warningCount > 0 ? .orange : .secondary)
                        Text("\(warningCount)")
                            .monospacedDigit()
                            .foregroundStyle(warningCount > 0 ? .primary : .secondary)
                    }
                }
                .fixedSize()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("显示或隐藏诊断面板（⇧⌘M）")

            if let restrictionSummary {
                Divider().frame(height: 12)
                HStack(spacing: 4) {
                    Image(systemName: "lock.shield")
                        .macIcon(.inlineBadge)
                    Text(restrictionSummary)
                        .lineLimit(1)
                }
                .foregroundStyle(.orange)
            }

            if isSaving {
                Divider().frame(height: 12)
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("正在保存…")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .fixedSize()
            }

            Spacer(minLength: 8)

            ViewThatFits(in: .horizontal) {
                trailingInfo(showFullStale: true, showVerboseCursor: true, showEncoding: true, showFullEncoding: true, showMedia: true)
                trailingInfo(showFullStale: false, showVerboseCursor: false, showEncoding: true, showFullEncoding: false, showMedia: true)
                trailingInfo(showFullStale: false, showVerboseCursor: false, showEncoding: false, showFullEncoding: false, showMedia: true)
                trailingInfo(showFullStale: false, showVerboseCursor: false, showEncoding: false, showFullEncoding: false, showMedia: false)
            }
            .foregroundStyle(.secondary)
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .frame(height: EditorChromeMetrics.bottomBarHeight)
        .background(.bar, ignoresSafeAreaEdges: .bottom)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func trailingInfo(
        showFullStale: Bool,
        showVerboseCursor: Bool,
        showEncoding: Bool,
        showFullEncoding: Bool,
        showMedia: Bool
    ) -> some View {
        HStack(spacing: 10) {
            if isStalePreview {
                let staleText = showFullStale ? previewStatus.shortLabel : "预览待更新"
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .macIcon(.inlineBadge)
                    Text(staleText)
                        .lineLimit(1)
                }
                .foregroundStyle(.orange)
                .help(previewStatus.bannerMessage ?? previewStatus.shortLabel)
            }
            if let cursorLine, let cursorColumn {
                Text(showVerboseCursor ? "行 \(cursorLine)，列 \(cursorColumn)" : "\(cursorLine):\(cursorColumn)")
                    .monospacedDigit()
                    .lineLimit(1)
            }
            if showEncoding, let label = showFullEncoding ? encodingLabel : shortEncodingLabel {
                Text(label)
                    .lineLimit(1)
            }
            if showMedia, let shortMediaLabel {
                Text(shortMediaLabel)
                    .lineLimit(1)
                    .help(mediaType ?? shortMediaLabel)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}
