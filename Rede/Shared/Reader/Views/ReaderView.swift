import SwiftUI

struct ReaderView: View {
    let reader: Reader
    let pages: PageRenderer?

    @Environment(\.colorScheme) private var colorScheme
    @State private var safeArea = EdgeInsets()

    private var settings: Settings { .shared }

    private var pendingFontFile: URL? {
        let style = settings.readerStyle
        guard let url = style.font.nativeFace(weight: style.fontWeight)?.url,
              FontStore.shared.faces[url] == nil else { return nil }
        return url
    }

    private var cssVariables: [String: String] {
        var vars = settings.readerStyle.cssVariables(for: colorScheme)
        vars.merge(ReaderLayout.cssVariables(safeArea: safeArea)) { $1 }
        #if os(macOS)
        vars["--rede-columns"] = settings.readerPageLayout.cssValue
        vars["--page-gutter"] = "max(\(Settings.readerPageMarginMinPx)px, \(settings.readerPageMargin)%)"
        #endif
        #if DEBUG && os(macOS)
        PaletteTuner.shared.apply(to: &vars, scheme: colorScheme)
        #endif
        return vars
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ReaderWebViewContainer(reader: reader)
                .ignoresSafeArea()
                .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { safeArea = $0 }
                .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in pages?.invalidate() }
        }
        .onChange(of: pendingFontFile, initial: true) { _, url in
            if let url { FontStore.shared.prepareFace(at: url) }
        }
        .onAppear {
            reader.open(style: cssVariables)
            pages?.open(style: cssVariables)
        }
        .onChange(of: pages.map(ObjectIdentifier.init)) {
            pages?.open(style: cssVariables)
        }
        .onChange(of: cssVariables) { _, new in
            reader.apply(new)
            pages?.apply(new)
        }
    }
}

