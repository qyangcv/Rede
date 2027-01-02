import SwiftUI
import WebKit

struct PublicationNote: Decodable, Identifiable {
    struct Run: Decodable {
        let text: String
        let bold: Bool
        let italic: Bool
        let link: String?
    }

    let id: Int
    let rect: WebRect
    let chapter: Int?
    let anchor: String
    let title: String?
    let textFontSize: CGFloat
    let runs: [Run]
    let converted: Bool

    var displayFontSize: CGFloat { textFontSize * 0.85 }

    func content(in session: ReaderSession) -> AttributedString {
        var result = AttributedString()
        for run in runs {
            var part = AttributedString(converted ? run.text : session.displayText(run.text))
            var intent: InlinePresentationIntent = []
            if run.bold { intent.insert(.stronglyEmphasized) }
            if run.italic { intent.insert(.emphasized) }
            part.inlinePresentationIntent = intent
            if let link = run.link, let url = URL(string: link),
               let scheme = url.scheme, ["https", "http", "mailto"].contains(scheme) {
                part.link = url
            }
            result.append(part)
        }
        while result.characters.last?.isWhitespace == true {
            result.characters.removeLast()
        }
        return result
    }
}

struct PublicationNoteText: View {
    @Environment(ReaderSession.self) private var session
    #if os(macOS)
    @State private var jumpHovered = false
    #endif
    let note: PublicationNote

    var body: some View {
        let style = Settings.shared.readerStyle
        let size = note.displayFontSize
        VStack(alignment: .leading, spacing: 8) {
            if let title = note.title {
                Text(title)
                    .font(.system(size: size, weight: .semibold))
            }
            switch style.font.nativeFont(size: size, weight: style.fontWeight) {
            case .ready(let font):
                noteText(size: size).font(font)
            case .loading:
                ProgressView()
            case .failed:
                Text("无法加载\(style.font.name)，请重新下载字体。")
            }
        }
    }

    private func noteText(size: CGFloat) -> some View {
        bodyText
            .lineSpacing(size * 0.2)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                if let text = layouts.first,
                   let line = text.layout.last,
                   let run = line.first(where: { $0[JumpMarker.self] != nil }) {
                    GeometryReader { geometry in
                        let origin = geometry[text.origin]
                        let rect = run.typographicBounds.rect
                        Button {
                            session.openPublicationNote(note)
                        } label: {
                            jumpArrow
                                .font(arrowFont)
                                #if os(macOS)
                                .foregroundStyle(jumpHovered ? Color.accentColor : Color.secondary)
                                #else
                                .foregroundStyle(.secondary)
                                #endif
                                #if os(iOS)
                                .frame(width: 44, height: 44)
                                #else
                                .frame(width: rect.width + 6, height: line.typographicBounds.rect.height)
                                #endif
                                .contentShape(.rect)
                                #if os(iOS)
                                .hoverEffect(.highlight)
                                #endif
                        }
                        .buttonStyle(.plain)
                        #if os(macOS)
                        .pointerStyle(.link)
                        .onHover { jumpHovered = $0 }
                        .help("前往原文")
                        #endif
                        .accessibilityLabel("前往原文")
                        .position(x: origin.x + rect.midX, y: origin.y + line.typographicBounds.rect.midY)
                    }
                }
            }
    }

    private struct JumpMarker: TextAttribute {}

    private var jumpArrow: Image { Image(systemName: "arrow.right") }

    private var arrowFont: Font {
        .system(size: note.displayFontSize * 0.8, weight: .regular)
    }

    private var bodyText: Text {
        let content = Text(note.content(in: session))
        guard note.chapter != nil else { return content }
        let marker = Text(jumpArrow).font(arrowFont).foregroundColor(.clear).customAttribute(JumpMarker())
        return Text("\(content)\u{2060}\u{2005}\u{2060}\(marker)")
    }
}

final class PublicationDocumentRelay: NSObject, WKScriptMessageHandlerWithReply {
    let book: EpubBook

    init(book: EpubBook) {
        self.book = book
    }

    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame, let path = message.body as? String,
              let item = book.model.manifest.values.first(where: { $0.path == path }),
              item.isTextDocument,
              let data = try? book.fetcher.data(at: path) else { return (nil, nil) }
        guard let source = String(data: data, encoding: epubTextEncoding(data)) else { return (nil, nil) }
        return (["source": source, "type": item.mediaType], nil)
    }
}
