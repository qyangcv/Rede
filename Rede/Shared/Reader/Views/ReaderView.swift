import SwiftUI

struct ReaderView: View {
    let reader: Reader
    let pages: PageRenderer?

    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif
    @State private var safeArea = EdgeInsets()
    @State private var size = CGSize.zero

    private struct Presentation: Equatable {
        let reader: ObjectIdentifier
        let pages: ObjectIdentifier?
        let style: [String: String]
        let size: CGSize
    }

    private var presentation: Presentation? {
        #if os(iOS)
        guard scenePhase == .active else { return nil }
        #endif
        return Presentation(reader: ObjectIdentifier(reader), pages: pages.map(ObjectIdentifier.init),
                            style: cssVariables, size: size)
    }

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
        if ReaderLayout.supportsPageLayout {
            vars["--rede-columns"] = settings.readerPageLayout.cssValue
            vars["--page-gutter"] = "max(\(Settings.readerPageMarginMinPx)px, \(settings.readerPageMargin)%)"
            #if os(iOS)
            vars["--rede-min-column-em"] = "24"
            vars["--USER__iPadOSPatch"] = "readium-iPadOSPatch-on"
            #endif
        }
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
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        }
        .onChange(of: pendingFontFile, initial: true) { _, url in
            if let url { FontStore.shared.prepareFace(at: url) }
        }
        .onChange(of: presentation, initial: true) { _, current in
            guard let current else {
                pages?.isSuspended = true
                return
            }
            if let pages {
                pages.open(style: current.style, size: current.size)
                #if os(iOS)
                pages.isSuspended = false
                #endif
            } else {
                reader.open(style: current.style)
            }
        }
    }
}

