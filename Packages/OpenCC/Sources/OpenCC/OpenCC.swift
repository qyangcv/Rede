import COpenCC
import Foundation

public struct OffsetSpan: Equatable, Sendable, Codable {
    public let srcStart: Int
    public let srcEnd: Int
    public let dstStart: Int
    public let dstEnd: Int

    public init(srcStart: Int, srcEnd: Int, dstStart: Int, dstEnd: Int) {
        self.srcStart = srcStart
        self.srcEnd = srcEnd
        self.dstStart = dstStart
        self.dstEnd = dstEnd
    }
}

public struct OffsetMap: Equatable, Sendable {
    public enum Boundary: Sendable {
        case start
        case end
    }

    public let spans: [OffsetSpan]

    public init(spans: [OffsetSpan] = []) {
        self.spans = spans
    }

    public var isIdentity: Bool { spans.isEmpty }

    public func canonicalToDisplay(_ offset: Int, boundary: Boundary = .start) -> Int {
        guard !spans.isEmpty else { return offset }
        var lo = 0
        var hi = spans.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if spans[mid].srcEnd <= offset {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        if lo > 0 {
            let prev = spans[lo - 1]
            if prev.srcStart == offset && prev.srcEnd == offset {
                return boundary == .start ? prev.dstStart : prev.dstEnd
            }
        }
        if lo < spans.count {
            let span = spans[lo]
            if offset > span.srcStart {
                return boundary == .start ? span.dstStart : span.dstEnd
            }
            if offset == span.srcStart {
                return span.dstStart
            }
        }
        if lo == 0 {
            return offset
        }
        let prev = spans[lo - 1]
        return prev.dstEnd + (offset - prev.srcEnd)
    }

    public func displayToCanonical(_ offset: Int, boundary: Boundary = .start) -> Int {
        guard !spans.isEmpty else { return offset }
        var lo = 0
        var hi = spans.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if spans[mid].dstEnd <= offset {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        if lo > 0 {
            let prev = spans[lo - 1]
            if prev.dstStart == offset && prev.dstEnd == offset {
                return boundary == .start ? prev.srcStart : prev.srcEnd
            }
        }
        if lo < spans.count {
            let span = spans[lo]
            if offset > span.dstStart {
                return boundary == .start ? span.srcStart : span.srcEnd
            }
            if offset == span.dstStart {
                return span.srcStart
            }
        }
        if lo == 0 {
            return offset
        }
        let prev = spans[lo - 1]
        return prev.srcEnd + (offset - prev.dstEnd)
    }

    public func canonicalRangeToDisplay(_ range: Range<Int>) -> Range<Int> {
        let start = canonicalToDisplay(range.lowerBound, boundary: .start)
        let end = canonicalToDisplay(range.upperBound, boundary: .end)
        return start..<max(start, end)
    }

    public func displayRangeToCanonical(_ range: Range<Int>) -> Range<Int> {
        let start = displayToCanonical(range.lowerBound, boundary: .start)
        let end = displayToCanonical(range.upperBound, boundary: .end)
        return start..<max(start, end)
    }
}

public struct MappedConversion: Equatable, Sendable {
    public let text: String
    public let offsetMap: OffsetMap

    public init(text: String, offsetMap: OffsetMap) {
        self.text = text
        self.offsetMap = offsetMap
    }
}

public enum OpenCCConfig: String, CaseIterable, Sendable {
    case tw2sp
    case t2s
}

public enum OpenCCError: Error, Sendable {
    case resourceNotFound(String)
    case invalidConfig(String)
    case dictionaryLoadFailed(String)
}

private struct ConfigFile: Decodable {
    struct Stage: Decodable {
        let dict: DictSpec
    }

    struct SegmentationSpec: Decodable {
        let type: String
        let dict: DictSpec
    }

    indirect enum DictSpec: Decodable {
        case ocd2(file: String, mayOutputTofu: Bool)
        case txt(file: String, mayOutputTofu: Bool)
        case group(matchPolicy: String?, dicts: [DictSpec], mayOutputTofu: Bool)

        var mayOutputTofu: Bool {
            switch self {
            case .ocd2(_, let tofu), .txt(_, let tofu), .group(_, _, let tofu):
                tofu
            }
        }

        private enum CodingKeys: String, CodingKey {
            case type
            case file
            case matchPolicy = "match_policy"
            case dicts
            case mayOutputTofu = "may_output_tofu"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let type = try container.decode(String.self, forKey: .type)
            let mayOutputTofu = try container.decodeIfPresent(Bool.self, forKey: .mayOutputTofu) ?? false
            switch type {
            case "ocd2":
                let file = try container.decode(String.self, forKey: .file)
                self = .ocd2(file: file, mayOutputTofu: mayOutputTofu)
            case "txt":
                let file = try container.decode(String.self, forKey: .file)
                self = .txt(file: file, mayOutputTofu: mayOutputTofu)
            case "group":
                let policy = try container.decodeIfPresent(String.self, forKey: .matchPolicy)
                let dicts = try container.decode([DictSpec].self, forKey: .dicts)
                self = .group(matchPolicy: policy, dicts: dicts, mayOutputTofu: mayOutputTofu)
            default:
                throw OpenCCError.invalidConfig("Unsupported dict type: \(type)")
            }
        }
    }

    let normalization: [Stage]?
    let segmentation: SegmentationSpec?
    let conversionChain: [Stage]

    private enum CodingKeys: String, CodingKey {
        case normalization
        case segmentation
        case conversionChain = "conversion_chain"
    }
}

public final class ChineseConverter: @unchecked Sendable {
    public static let tw2sp: ChineseConverter = {
        do {
            return try ChineseConverter(config: .tw2sp)
        } catch {
            fatalError("Failed to initialize OpenCC tw2sp: \(error)")
        }
    }()

    public static let tw2spWithPunctuation: ChineseConverter = {
        do {
            return try ChineseConverter(
                config: .tw2sp,
                extraTextDicts: ["TWPunctuation.txt", "TSCharactersExtra.txt"]
            )
        } catch {
            fatalError("Failed to initialize OpenCC tw2spWithPunctuation: \(error)")
        }
    }()

    public static let t2s: ChineseConverter = {
        do {
            return try ChineseConverter(config: .t2s)
        } catch {
            fatalError("Failed to initialize OpenCC t2s: \(error)")
        }
    }()

    private let pipeline: opencc_pipeline_t

    public init(config: OpenCCConfig, extraTextDicts: [String] = [], allowTofu: Bool = false) throws {
        guard let resourcesURL = Bundle.module.url(forResource: "OpenCCData", withExtension: nil) else {
            throw OpenCCError.resourceNotFound("OpenCCData")
        }
        let configURL = resourcesURL.appendingPathComponent("\(config.rawValue).json")
        guard FileManager.default.fileExists(atPath: configURL.path) else {
            throw OpenCCError.resourceNotFound(configURL.lastPathComponent)
        }
        let data = try Data(contentsOf: configURL)
        let parsed = try JSONDecoder().decode(ConfigFile.self, from: data)

        var loadedHandles: [opencc_dict_t] = []
        defer {
            for handle in loadedHandles {
                opencc_dict_release(handle)
            }
        }

        func loadDict(_ spec: ConfigFile.DictSpec) throws -> opencc_dict_t? {
            if !allowTofu && spec.mayOutputTofu {
                return nil
            }
            switch spec {
            case .ocd2(let file, _):
                let url = resourcesURL.appendingPathComponent(file)
                guard let handle = url.path.withCString({ opencc_dict_load_ocd2($0) }) else {
                    throw OpenCCError.dictionaryLoadFailed(file)
                }
                loadedHandles.append(handle)
                return handle
            case .txt(let file, _):
                let url = resourcesURL.appendingPathComponent(file)
                guard let handle = url.path.withCString({ opencc_dict_load_txt($0) }) else {
                    throw OpenCCError.dictionaryLoadFailed(file)
                }
                loadedHandles.append(handle)
                return handle
            case .group(let policy, let specs, _):
                let children: [opencc_dict_t] = try specs.compactMap { try loadDict($0) }
                guard !children.isEmpty else {
                    return nil
                }
                let handles: [opencc_dict_t?] = children.map(Optional.some)
                let isUnion: Int32 = policy == "union" ? 1 : 0
                guard let handle = handles.withUnsafeBufferPointer({ buffer in
                    opencc_dict_create_group(buffer.baseAddress, buffer.count, isUnion)
                }) else {
                    throw OpenCCError.invalidConfig("Empty dictionary group")
                }
                loadedHandles.append(handle)
                return handle
            }
        }

        let normHandles: [opencc_dict_t?] = try (parsed.normalization ?? []).compactMap { try loadDict($0.dict) }.map(Optional.some)
        let segHandle: opencc_dict_t?
        if let seg = parsed.segmentation {
            guard seg.type == "mmseg" else {
                throw OpenCCError.invalidConfig("Unsupported segmentation: \(seg.type)")
            }
            segHandle = try loadDict(seg.dict)
        } else {
            segHandle = nil
        }
        var chainHandles: [opencc_dict_t?] = try parsed.conversionChain.compactMap { try loadDict($0.dict) }.map(Optional.some)
        for file in extraTextDicts {
            if let handle = try loadDict(.txt(file: file, mayOutputTofu: false)) {
                chainHandles.append(handle)
            }
        }

        guard let created = normHandles.withUnsafeBufferPointer({ normBuf in
            chainHandles.withUnsafeBufferPointer({ chainBuf in
                opencc_pipeline_create(
                    normBuf.baseAddress,
                    normBuf.count,
                    segHandle,
                    chainBuf.baseAddress,
                    chainBuf.count
                )
            })
        }) else {
            throw OpenCCError.invalidConfig("Failed to create OpenCC pipeline")
        }
        self.pipeline = created
    }

    deinit {
        opencc_pipeline_destroy(pipeline)
    }

    public func convert(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var utf8 = text
        return utf8.withUTF8 { buffer in
            var outLen: Int = 0
            guard let ptr = opencc_pipeline_convert(
                pipeline,
                buffer.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) },
                buffer.count,
                &outLen
            ) else {
                return text
            }
            defer { opencc_free_string(ptr) }
            let bytes = UnsafeBufferPointer(
                start: UnsafeRawPointer(ptr).assumingMemoryBound(to: UInt8.self),
                count: outLen
            )
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    public func convertWithMapping(_ text: String) -> MappedConversion {
        guard !text.isEmpty else {
            return MappedConversion(text: text, offsetMap: OffsetMap())
        }
        var utf8 = text
        return utf8.withUTF8 { buffer in
            let raw = opencc_pipeline_convert_mapped(
                pipeline,
                buffer.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) },
                buffer.count
            )
            defer { opencc_free_mapped_result(raw) }
            let converted: String
            if let ptr = raw.text {
                let bytes = UnsafeBufferPointer(
                    start: UnsafeRawPointer(ptr).assumingMemoryBound(to: UInt8.self),
                    count: raw.text_length
                )
                converted = String(decoding: bytes, as: UTF8.self)
            } else {
                converted = text
            }
            var spans: [OffsetSpan] = []
            if let spanPtr = raw.spans, raw.span_count > 0 {
                spans.reserveCapacity(raw.span_count)
                for i in 0..<raw.span_count {
                    let s = spanPtr[i]
                    spans.append(OffsetSpan(
                        srcStart: Int(s.src_start),
                        srcEnd: Int(s.src_end),
                        dstStart: Int(s.dst_start),
                        dstEnd: Int(s.dst_end)
                    ))
                }
            }
            return MappedConversion(text: converted, offsetMap: OffsetMap(spans: spans))
        }
    }

    public static func isTraditionalChinese(_ text: String) -> Bool {
        var hanCount = 0
        var kanaCount = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x20000...0x2FA1F).contains(v) {
                hanCount += 1
            } else if (0x3040...0x30FF).contains(v) {
                kanaCount += 1
            }
        }
        guard hanCount > 0 else { return false }
        if kanaCount * 10 > hanCount + kanaCount {
            return false
        }
        let converted = t2s.convert(text)
        let srcScalars = Array(text.unicodeScalars)
        let dstScalars = Array(converted.unicodeScalars)
        let count = min(srcScalars.count, dstScalars.count)
        var changed = 0
        for i in 0..<count {
            let v = srcScalars[i].value
            let isHan = (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x20000...0x2FA1F).contains(v)
            if isHan && srcScalars[i] != dstScalars[i] {
                changed += 1
            }
        }
        if hanCount < 20 {
            return changed >= 3 && Double(changed) / Double(hanCount) >= 0.1
        }
        return changed >= 5 && Double(changed) / Double(hanCount) >= 0.05
    }
}
