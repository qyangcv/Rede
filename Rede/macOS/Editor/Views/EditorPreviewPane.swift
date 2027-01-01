import SwiftUI

struct EditorPreviewPane: View {
    let preview: EditorPreview
    let status: PreviewStatus
    let previewPath: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "doc.richtext")
                        .macIcon(.inlineMeta)
                        .foregroundStyle(.secondary)
                    Text(previewPath.map { ($0 as NSString).lastPathComponent } ?? "实时预览")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .help(previewPath ?? "实时预览")
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(height: EditorChromeMetrics.topBarHeight)
            .background(.bar, ignoresSafeAreaEdges: [])
            .clipped()
            .overlay(alignment: .bottom) {
                Divider()
            }

            if let banner = status.bannerMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .macIcon(.inlineMeta)
                        .foregroundStyle(.orange)
                    Text("语法暂未闭合，保留上次有效预览：\(banner)")
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.12), ignoresSafeAreaEdges: [])
                .overlay(alignment: .bottom) {
                    Divider()
                }
            }

            ZStack {
                PreviewWebViewContainer(webView: preview.webView)
                    .opacity(showsWebView ? 1 : 0)

                if !showsWebView {
                    switch status {
                    case .unsupported(let mediaType):
                        ContentUnavailableView(
                            "无法预览此文件类型",
                            systemImage: "doc",
                            description: Text(mediaType)
                        )
                    case .empty, .idle:
                        ContentUnavailableView(
                            "选择正文 XHTML 查看实时预览",
                            systemImage: "doc.richtext"
                        )
                    case .ready, .staleSyntaxError:
                        EmptyView()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var showsWebView: Bool {
        switch status {
        case .ready, .staleSyntaxError:
            return true
        case .idle, .empty, .unsupported:
            return false
        }
    }
}
