import Foundation
import Kanna
import OpenCC
import Synchronization

nonisolated enum ChineseConversion: String, Codable, Sendable, Equatable {
    case toSimplified

    func convert(_ text: String) -> String {
        switch self {
        case .toSimplified:
            ChineseConverter.tw2spWithPunctuation.convert(text)
        }
    }

    func convertWithMapping(_ text: String) -> MappedConversion {
        switch self {
        case .toSimplified:
            ChineseConverter.tw2spWithPunctuation.convertWithMapping(text)
        }
    }
}

nonisolated enum TraditionalBookDetector {
    private static let sampleHanTarget = 2_000
    private static let cacheLock = Mutex(())
    private static let cacheFile = AppPaths.caches
        .appending(path: "Rede/TraditionalBook-v1.json")

    static func cachedResult(bookID: String) -> Bool? {
        cacheLock.withLock { _ in loadCache()[bookID] }
    }

    @concurrent
    static func detect(bookID: String, epubData: Data) async -> Bool {
        if let cached = cachedResult(bookID: bookID) {
            return cached
        }
        let result = detectSync(epubData: epubData)
        cacheLock.withLock { _ in
            saveCache(bookID: bookID, isTraditional: result)
        }
        return result
    }

    private static func detectSync(epubData: Data) -> Bool {
        guard let epub = try? parseEpub(epubData) else { return false }
        var sample = ""
        var hanCount = 0

        for item in epub.model.spine {
            guard ["application/xhtml+xml", "text/html", "application/xml", "text/xml"]
                .contains(item.mediaType),
                  let data = try? epub.fetcher.data(at: item.path),
                  let text = extractBodyText(from: data) else { continue }
            sample.append(text)
            sample.append("\n")
            for scalar in text.unicodeScalars {
                let v = scalar.value
                if (0x4E00...0x9FFF).contains(v)
                    || (0x3400...0x4DBF).contains(v)
                    || (0x20000...0x2FA1F).contains(v) {
                    hanCount += 1
                }
            }
            if hanCount >= sampleHanTarget {
                break
            }
        }

        return ChineseConverter.isTraditionalChinese(sample)
    }

    private static func extractBodyText(from data: Data) -> String? {
        let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        let encoding: String.Encoding = utf16 ? .utf16 : .utf8
        guard let doc = (try? XML(xml: data, encoding: encoding))
            ?? (try? HTML(html: data, encoding: encoding)) else {
            return nil
        }
        let excluded = "local-name()='script' or local-name()='style' or local-name()='rt'"
        let texts = doc.xpath("//*[local-name()='body']//text()[not(ancestor::*[\(excluded)])]")
            .compactMap(\.text)
        return texts.isEmpty ? nil : texts.joined()
    }

    private static func loadCache() -> [String: Bool] {
        guard let data = try? Data(contentsOf: cacheFile),
              let map = try? JSONDecoder().decode([String: Bool].self, from: data) else {
            return [:]
        }
        return map
    }

    private static func saveCache(bookID: String, isTraditional: Bool) {
        var map = loadCache()
        map[bookID] = isTraditional
        guard let encoded = try? JSONEncoder().encode(map) else { return }
        try? FileManager.default.createDirectory(
            at: cacheFile.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? encoded.write(to: cacheFile, options: .atomic)
    }
}
