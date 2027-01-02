import SwiftUI

struct PadReaderToolbar: View {
    @Environment(ReaderSession.self) private var session
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var labeledWidth: CGFloat = 64

    let availableWidth: CGFloat
    let onSection: (PadReaderSection) -> Void
    let onStyle: () -> Void
    let onAI: () -> Void
    let onEssay: () -> Void
    let onSettings: () -> Void

    private var aiEnabled: Bool { AIConfig.shared.isEnabled }
    private var essayEnabled: Bool { Settings.shared.essayEnabled }
    private let target = PadReaderChrome.target
    private let gap = PadReaderChrome.spacing

    var body: some View {
        let compactCenter = (4 * target)...288
        ViewThatFits(in: .horizontal) {
            if typeSize < .xxLarge {
                groups(width: max(labeledWidth, target + gap), labels: true, center: 280...300)
                groups(width: target + gap, labels: true, center: compactCenter)
            }
            groups(width: target, labels: false, center: compactCenter)
            compact(movesHistory: false, movesSecondary: false)
            compact(movesHistory: true, movesSecondary: false)
            compact(movesHistory: true, movesSecondary: true)
        }
        .buttonStyle(PadToolButtonStyle())
        .accessibilityElement(children: .contain)
    }

    private func groups(width: CGFloat, labels: Bool, center: ClosedRange<CGFloat>) -> some View {
        let sideWidth = 5 * width + 2 * gap
        let height = target + 2 * gap
        let remaining = availableWidth - 2 * sideWidth - 4 * gap
        let centerWidth = max(center.lowerBound, min(remaining, center.upperBound))
        return HStack(spacing: gap) {
            HStack(spacing: 0) {
                sections(width: width, labels: labels)
                historyControls(width: width)
            }
            .padding(.horizontal, gap)
            .frame(height: height)
            .padReaderSurface()

            Spacer(minLength: 0)

            info
                .padding(.horizontal, gap * 2)
                .frame(width: centerWidth, height: height)
                .padReaderSurface()

            Spacer(minLength: 0)

            HStack(spacing: 0) {
                readingTools(width: width, labels: labels)
                tool("设置", "gearshape", width: width, labels: labels, action: onSettings)
            }
            .padding(.horizontal, gap)
            .frame(height: height)
            .padReaderSurface()
            .frame(width: sideWidth, alignment: .trailing)
        }
    }

    private func compact(movesHistory: Bool, movesSecondary: Bool) -> some View {
        HStack(spacing: 0) {
            if movesSecondary {
                tool(PadReaderSection.toc.rawValue, PadReaderSection.toc.symbol, width: target, labels: false) {
                    onSection(.toc)
                }
            } else {
                sections(width: target, labels: false)
            }
            if !movesHistory { historyControls(width: target) }
            Spacer(minLength: 0)
            readingTools(width: target, labels: false, includesBookmark: !movesSecondary)
            DropdownButton(item: PadToolbarMenu(includesHistory: movesHistory, includesSecondary: movesSecondary),
                           alignment: .trailing, size: .standard()) { _ in
                Image(systemName: "ellipsis")
                    .mobileIcon(.toolbarAction)
                    .frame(width: target, height: target)
                    .contentShape(.rect)
                    .contentShape(.hoverEffect, PadReaderChrome.selection)
                    .hoverEffect(.highlight)
            }
            .accessibilityLabel("更多")
        }
        .padding(gap)
        .padReaderSurface()
    }

    private var info: some View {
        VStack(spacing: 3) {
            if let title = session.chapter?.entry.title, !title.isEmpty {
                Text(title).font(.body.weight(.medium))
            }
            if let progress = session.toolbarProgress {
                Text(progress, format: .percent.precision(.fractionLength(1)).rounded(rule: .down))
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func historyControls(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            historyButton("后退", "arrow.uturn.backward", width: width, session.history.canGoBack, session.goBack)
            historyButton("前进", "arrow.uturn.forward", width: width, session.history.canGoForward, session.goForward)
        }
        .overlay(alignment: .leading) {
            HStack { Divider() }.frame(height: 24)
        }
    }

    private func historyButton(_ title: String, _ symbol: String, width: CGFloat, _ enabled: Bool,
                               _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .mobileIcon(.panelAction)
                .foregroundStyle(.secondary)
                .frame(width: width, height: target)
                .contentShape(.rect)
        }
        .disabled(!enabled)
    }

    private func sections(width: CGFloat, labels: Bool) -> some View {
        ForEach(PadReaderSection.allCases, id: \.self) { item in
            tool(item.rawValue, item.symbol, width: width, labels: labels) { onSection(item) }
        }
    }

    @ViewBuilder private func readingTools(width: CGFloat, labels: Bool, includesBookmark: Bool = true) -> some View {
        if includesBookmark {
            tool("书签", session.isBookmarked ? "bookmark.fill" : "bookmark",
                 width: width, labels: labels, action: session.toggleBookmark)
                .disabled(!session.canBookmark)
                .accessibilityLabel(session.isBookmarked ? "移除书签" : "添加书签")
        }
        tool("样式", "textformat", width: width, labels: labels, action: onStyle)
        if aiEnabled {
            tool("AI", AIIcon.systemImage, width: width, labels: labels, action: onAI)
        }
        if essayEnabled {
            tool("随笔", "pencil", width: width, labels: labels, action: onEssay)
        }
    }

    private func tool(_ title: String, _ symbol: String, width: CGFloat, labels: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .environment(\.locale, Locale(identifier: "en"))
                    .mobileIcon(.toolbarAction)
                    .frame(width: labels ? 28 : target, height: labels ? 24 : target)
                if labels {
                    Text(title)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(width: width, height: target)
            .padding(.vertical, labels ? gap / 2 : 0)
            .contentShape(.rect)
        }
        .accessibilityLabel(title)
    }
}

private struct PadToolButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.09 : 0), in: PadReaderChrome.selection)
            .contentShape(.hoverEffect, PadReaderChrome.selection)
            .hoverEffect(.highlight)
            .opacity(enabled ? 1 : 0.35)
    }
}

private extension ReaderSession {
    var toolbarProgress: Double? {
        guard let position, let book else { return nil }
        return BookProgress(chapterLengths: book.chapterLengths).progress(for: position, page: page)
    }
}

struct PadToolbarMenu: Equatable {
    let includesHistory: Bool
    let includesSecondary: Bool
}

struct PadToolbarOptions: View {
    @Environment(ReaderSession.self) private var session
    let menu: PadToolbarMenu
    let onSection: (PadReaderSection) -> Void
    let onSettings: () -> Void

    var body: some View {
        if let progress = session.toolbarProgress {
            let percent = progress.formatted(.percent.precision(.fractionLength(1)).rounded(rule: .down))
            DropdownHeading(title: [session.chapter?.entry.title, percent].compactMap { $0 }.joined(separator: " · "))
        }
        if menu.includesSecondary {
            DropdownRow(title: PadReaderSection.annotations.rawValue, systemImage: PadReaderSection.annotations.symbol) {
                onSection(.annotations)
            }
            DropdownRow(title: PadReaderSection.search.rawValue, systemImage: PadReaderSection.search.symbol) {
                onSection(.search)
            }
            DropdownRow(
                title: session.isBookmarked ? "移除书签" : "添加书签",
                systemImage: session.isBookmarked ? "bookmark.fill" : "bookmark",
                action: session.toggleBookmark
            )
            .disabled(!session.canBookmark)
            DropdownDivider()
        }
        if menu.includesHistory {
            DropdownRow(title: "后退", systemImage: "arrow.uturn.backward", action: session.goBack)
                .disabled(!session.history.canGoBack)
            DropdownRow(title: "前进", systemImage: "arrow.uturn.forward", action: session.goForward)
                .disabled(!session.history.canGoForward)
        }
        DropdownRow(title: "设置", systemImage: "gearshape", action: onSettings)
    }
}
