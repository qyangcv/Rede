import Foundation

nonisolated enum TextEncoding: String, Codable, Hashable, Sendable {
    case utf8
    case utf16LittleEndian
    case utf16BigEndian

    var displayName: String {
        switch self {
        case .utf8: return "UTF-8"
        case .utf16LittleEndian: return "UTF-16 LE"
        case .utf16BigEndian: return "UTF-16 BE"
        }
    }

    var stringEncoding: String.Encoding {
        switch self {
        case .utf8: return .utf8
        case .utf16LittleEndian: return .utf16LittleEndian
        case .utf16BigEndian: return .utf16BigEndian
        }
    }

    var bomBytes: Data {
        switch self {
        case .utf8: return Data([0xEF, 0xBB, 0xBF])
        case .utf16LittleEndian: return Data([0xFF, 0xFE])
        case .utf16BigEndian: return Data([0xFE, 0xFF])
        }
    }
}

nonisolated enum LineEnding: String, Codable, Hashable, Sendable {
    case lf
    case crlf
    case cr

    var separator: String {
        switch self {
        case .lf: return "\n"
        case .crlf: return "\r\n"
        case .cr: return "\r"
        }
    }

    var displayName: String {
        switch self {
        case .lf: return "LF"
        case .crlf: return "CRLF"
        case .cr: return "CR"
        }
    }
}

nonisolated enum TextDocumentError: LocalizedError, Sendable {
    case undecodableText(String)

    var errorDescription: String? {
        switch self {
        case .undecodableText(let detail):
            return "无法将条目解码为 UTF-8 或 UTF-16 文本：\(detail)"
        }
    }
}

nonisolated struct TextDocument: Equatable, Sendable {
    let originalEncoding: TextEncoding
    let hasBOM: Bool
    let lineEnding: LineEnding
    let originalBytes: Data
    let originalText: String
    var currentText: String

    init(data: Data) throws {
        let encoding: TextEncoding
        let hasBOM: Bool
        let payload: Data

        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            encoding = .utf8
            hasBOM = true
            payload = data.dropFirst(3)
        } else if data.starts(with: [0xFF, 0xFE]) {
            encoding = .utf16LittleEndian
            hasBOM = true
            payload = data.dropFirst(2)
        } else if data.starts(with: [0xFE, 0xFF]) {
            encoding = .utf16BigEndian
            hasBOM = true
            payload = data.dropFirst(2)
        } else {
            encoding = .utf8
            hasBOM = false
            payload = data
        }

        guard let decoded = String(data: payload, encoding: encoding.stringEncoding) else {
            throw TextDocumentError.undecodableText(encoding.displayName)
        }

        let detectedEnding = Self.detectLineEnding(in: decoded)
        let normalized = Self.normalizeLineEndings(decoded)

        self.originalEncoding = encoding
        self.hasBOM = hasBOM
        self.lineEnding = detectedEnding
        self.originalBytes = data
        self.originalText = normalized
        self.currentText = normalized
    }

    init(
        text: String,
        encoding: TextEncoding = .utf8,
        hasBOM: Bool = false,
        lineEnding: LineEnding = .lf
    ) {
        let normalized = Self.normalizeLineEndings(text)
        self.originalEncoding = encoding
        self.hasBOM = hasBOM
        self.lineEnding = lineEnding
        self.originalBytes = Data()
        self.originalText = normalized
        self.currentText = normalized
    }

    init(
        originalEncoding: TextEncoding,
        hasBOM: Bool,
        lineEnding: LineEnding,
        originalBytes: Data,
        originalText: String,
        currentText: String
    ) {
        self.originalEncoding = originalEncoding
        self.hasBOM = hasBOM
        self.lineEnding = lineEnding
        self.originalBytes = originalBytes
        self.originalText = Self.normalizeLineEndings(originalText)
        self.currentText = Self.normalizeLineEndings(currentText)
    }

    var isModified: Bool {
        if originalBytes.isEmpty {
            return !Self.exactCodeUnitEqual(currentText, originalText)
        }
        return serializedData() != originalBytes
    }

    static func == (lhs: TextDocument, rhs: TextDocument) -> Bool {
        lhs.originalEncoding == rhs.originalEncoding
            && lhs.hasBOM == rhs.hasBOM
            && lhs.lineEnding == rhs.lineEnding
            && lhs.originalBytes == rhs.originalBytes
            && exactCodeUnitEqual(lhs.originalText, rhs.originalText)
            && exactCodeUnitEqual(lhs.currentText, rhs.currentText)
    }

    private static func exactCodeUnitEqual(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf16.elementsEqual(rhs.utf16)
    }

    func updatingText(_ newText: String) -> TextDocument {
        var copy = self
        copy.currentText = Self.normalizeLineEndings(newText)
        return copy
    }

    func serializedData() -> Data {
        if !originalBytes.isEmpty && Self.exactCodeUnitEqual(currentText, originalText) {
            return originalBytes
        }
        let formatted: String
        switch lineEnding {
        case .lf:
            formatted = currentText
        case .crlf:
            formatted = currentText.replacingOccurrences(of: "\n", with: "\r\n", options: .literal)
        case .cr:
            formatted = currentText.replacingOccurrences(of: "\n", with: "\r", options: .literal)
        }

        let encoded = formatted.data(using: originalEncoding.stringEncoding) ?? Data(formatted.utf8)
        guard hasBOM else { return encoded }
        var output = Data()
        output.reserveCapacity(originalEncoding.bomBytes.count + encoded.count)
        output.append(originalEncoding.bomBytes)
        output.append(encoded)
        return output
    }

    static func normalizeLineEndings(_ text: String) -> String {
        guard text.utf16.contains(0x000D) else { return text }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
            .replacingOccurrences(of: "\r", with: "\n", options: .literal)
    }

    static func detectLineEnding(in text: String) -> LineEnding {
        var crlfCount = 0
        var lfCount = 0
        var crCount = 0

        let scalars = text.unicodeScalars
        var index = scalars.startIndex
        while index < scalars.endIndex {
            let scalar = scalars[index]
            let next = scalars.index(after: index)
            if scalar == "\r" {
                if next < scalars.endIndex, scalars[next] == "\n" {
                    crlfCount += 1
                    index = scalars.index(after: next)
                    continue
                } else {
                    crCount += 1
                }
            } else if scalar == "\n" {
                lfCount += 1
            }
            index = next
        }

        if crlfCount > lfCount && crlfCount >= crCount {
            return .crlf
        }
        if crCount > lfCount && crCount > crlfCount {
            return .cr
        }
        return .lf
    }
}
