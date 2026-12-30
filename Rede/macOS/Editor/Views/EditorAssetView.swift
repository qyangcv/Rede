import AppKit
import SwiftUI

struct EditorAssetView: View {
    let path: String
    let mediaType: String
    let data: Data

    private var image: NSImage? {
        guard mediaType.hasPrefix("image/") else { return nil }
        return NSImage(data: data)
    }

    var body: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 12)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 520, maxHeight: 420)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                if let rep = image.representations.first {
                    Text("\(rep.pixelsWide) × \(rep.pixelsHigh) px · \(Int64(data.count).formatted(.byteCount(style: .file)))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            } else {
                Image(systemName: iconName)
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)
                Text((path as NSString).lastPathComponent)
                    .font(.headline)
                Text("\(mediaType) · \(Int64(data.count).formatted(.byteCount(style: .file)))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Text(path)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
            Spacer(minLength: 12)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor), ignoresSafeAreaEdges: [])
    }

    private var iconName: String {
        if mediaType.hasPrefix("font/") || path.lowercased().hasSuffix(".ttf") || path.lowercased().hasSuffix(".otf") || path.lowercased().hasSuffix(".woff") || path.lowercased().hasSuffix(".woff2") {
            return "textformat"
        }
        if mediaType.hasPrefix("audio/") { return "waveform" }
        if mediaType.hasPrefix("video/") { return "film" }
        return "doc"
    }
}
