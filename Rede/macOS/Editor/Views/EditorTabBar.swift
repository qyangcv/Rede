import SwiftUI

struct EditorTabPresentation: Identifiable, Equatable {
    let id: String
    let title: String
    let path: String
    let disambiguator: String?
    let icon: String
    let isDirty: Bool
    let hasError: Bool
}

struct EditorTabBar: View {
    let tabs: [EditorTabPresentation]
    let activeID: String?
    let onSelect: (String) -> Void
    let onClose: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var containerWidth: CGFloat = 0

    private var trackTint: Color {
        colorScheme == .dark
            ? Color.black.opacity(0.32)
            : Color.primary.opacity(0.055)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                        let isActive = tab.id == activeID
                        let nextIsActive = index + 1 < tabs.count && tabs[index + 1].id == activeID
                        EditorTabButton(
                            tab: tab,
                            isActive: isActive,
                            showsLeadingBorder: isActive && index > 0,
                            showsTrailingBorder: isActive,
                            showsTrailingSeparator: !isActive && index + 1 < tabs.count && !nextIsActive,
                            onSelect: { onSelect(tab.id) },
                            onClose: { onClose(tab.id) }
                        )
                        .id(tab.id)
                    }
                }
            }
            .onAppear {
                scrollToActive(using: proxy, animated: false)
            }
            .onChange(of: activeID) { _, _ in
                scrollToActive(using: proxy, animated: true)
            }
            .onChange(of: tabs.map(\.id)) { _, _ in
                scrollToActive(using: proxy, animated: false)
            }
            .onChange(of: containerWidth) { _, _ in
                scrollToActive(using: proxy, animated: false)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if abs(containerWidth - width) >= 1 {
                containerWidth = width
            }
        }
        .frame(height: EditorChromeMetrics.topBarHeight)
        .background(alignment: .bottom) {
            Divider()
        }
        .background(trackTint, ignoresSafeAreaEdges: [])
        .background(Color(nsColor: .windowBackgroundColor), ignoresSafeAreaEdges: [])
        .clipped()
    }

    private func scrollToActive(using proxy: ScrollViewProxy, animated: Bool) {
        guard let activeID, tabs.contains(where: { $0.id == activeID }) else { return }
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeInOut(duration: 0.15)) {
                    proxy.scrollTo(activeID, anchor: .center)
                }
            } else {
                proxy.scrollTo(activeID, anchor: .center)
            }
        }
    }
}

private struct EditorTabButton: View {
    let tab: EditorTabPresentation
    let isActive: Bool
    let showsLeadingBorder: Bool
    let showsTrailingBorder: Bool
    let showsTrailingSeparator: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var isHovering = false
    @State private var isCloseHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: tab.icon)
                .font(.caption)
                .foregroundStyle(tab.hasError ? .red : (isActive ? .primary : .secondary))

            HStack(spacing: 4) {
                Text(tab.title)
                    .fontWeight(isActive ? .medium : .regular)
                    .lineLimit(1)
                    .foregroundStyle(tab.hasError ? .red : (isActive ? .primary : .secondary))
                if let disambiguator = tab.disambiguator {
                    Text(disambiguator)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            Button(action: onClose) {
                ZStack {
                    if tab.isDirty && !isHovering && !isCloseHovering {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                    } else {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(isCloseHovering ? .primary : .secondary)
                            .opacity(isHovering || isCloseHovering || isActive ? 1 : 0)
                    }
                }
                .frame(width: 16, height: 16)
                .background(
                    isCloseHovering ? Color.primary.opacity(0.09) : .clear,
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { isCloseHovering = $0 }
            .help("关闭标签页")
        }
        .font(.callout)
        .padding(.leading, 11)
        .padding(.trailing, 8)
        .frame(height: EditorChromeMetrics.topBarHeight)
        .background(
            isActive ? Color(nsColor: .textBackgroundColor) : (isHovering ? Color.primary.opacity(0.04) : .clear),
            ignoresSafeAreaEdges: []
        )
        .overlay(alignment: .leading) {
            if showsLeadingBorder {
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(width: 1)
            }
        }
        .overlay(alignment: .trailing) {
            if showsTrailingBorder {
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(width: 1)
            } else if showsTrailingSeparator {
                Rectangle()
                    .fill(Color(nsColor: .separatorColor).opacity(0.65))
                    .frame(width: 1, height: 16)
            }
        }
        .overlay(alignment: .top) {
            if isActive {
                Rectangle()
                    .fill(tab.hasError ? Color.red : Color.accentColor)
                    .frame(height: 2)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { isHovering = $0 }
        .help(tab.path)
    }
}
