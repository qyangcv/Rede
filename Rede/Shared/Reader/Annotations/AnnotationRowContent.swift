import SwiftUI

struct AnnotationRowContent: View {
    let annotation: Annotation
    let isBookmark: Bool
    let progress: Double?
    let displayText: (String) -> String
    let spacing: CGFloat
    let iconWidth: CGFloat

    var body: some View {
        let accent = annotation.highlightColor.accent
        let quote = annotation.text.isEmpty ? (isBookmark ? "插图页" : "插图") : displayText(annotation.text)
        HStack(alignment: .firstTextBaseline, spacing: spacing) {
            #if os(macOS)
            Image(systemName: isBookmark ? "bookmark.fill" : "highlighter")
                .macIcon(.inlineMeta)
                .foregroundStyle(isBookmark ? Color.red : accent)
                .frame(width: iconWidth)
            #else
            Image(systemName: isBookmark ? "bookmark.fill" : "highlighter")
                .mobileIcon(.inlineMeta)
                .foregroundStyle(isBookmark ? Color.red : accent)
                .frame(width: iconWidth)
            #endif
            VStack(alignment: .leading, spacing: 4) {
                Text(quote)
                    .lineLimit(isBookmark ? 2 : 4)
                if !annotation.note.isEmpty {
                    Text(annotation.note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .padding(.leading, 8)
                        .overlay(alignment: .leading) {
                            Capsule().fill(accent).frame(width: 2)
                        }
                }
                HStack(spacing: 8) {
                    Text(annotation.created.formatted(date: .abbreviated, time: .omitted))
                    Text(annotation.created, format: .verbatim(
                        "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                        timeZone: .autoupdatingCurrent,
                        calendar: .autoupdatingCurrent
                    ))
                    if let progress {
                        Spacer(minLength: 0)
                        Text(progress.formatted(.percent.precision(.fractionLength(0))))
                            .fixedSize()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
