import Foundation

nonisolated enum EpubStylesheet {
    static func sanitize(_ data: Data, at cssPath: String, hasEntry: (String) -> Bool) -> Data {
        let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        let encoding: String.Encoding = utf16 ? .utf16 : .utf8
        guard let css = String(data: data, encoding: encoding) else { return data }
        let cleaned = sanitize(css, at: cssPath, hasEntry: hasEntry)
        guard cleaned != css else { return data }
        return Data(cleaned.utf8)
    }

    static func sanitize(_ css: String, at cssPath: String, hasEntry: (String) -> Bool) -> String {
        guard css.contains("@") else { return css }

        var output = ""
        output.reserveCapacity(css.count)
        var cursor = css.startIndex
        var copyStart = css.startIndex

        while cursor < css.endIndex {
            let ch = css[cursor]
            if ch == "/" && nextChar(in: css, after: cursor) == "*" {
                cursor = skipComment(in: css, from: cursor)
                continue
            }
            if ch == "\"" || ch == "'" {
                cursor = skipString(in: css, from: cursor)
                continue
            }
            if ch == "@" {
                let nameStart = css.index(after: cursor)
                let nameEnd = scanIdentifierEnd(in: css, from: nameStart)
                let keyword = css[nameStart..<nameEnd].lowercased()
                if keyword == "font-face",
                   let braceOpen = skipWhitespaceAndComments(in: css, from: nameEnd),
                   braceOpen < css.endIndex,
                   css[braceOpen] == "{",
                   let braceClose = findMatchingBrace(in: css, openBrace: braceOpen) {
                    output.append(contentsOf: css[copyStart..<cursor])
                    let bodyStart = css.index(after: braceOpen)
                    let body = String(css[bodyStart..<braceClose])
                    if let cleanedBody = sanitizeFontFaceBody(body, cssPath: cssPath, hasEntry: hasEntry) {
                        output.append("@font-face {")
                        output.append(cleanedBody)
                        output.append("}")
                    }
                    cursor = css.index(after: braceClose)
                    copyStart = cursor
                    continue
                }
                if keyword == "import" {
                    let ruleEnd = findStatementEnd(in: css, from: nameEnd)
                    let prelude = String(css[nameEnd..<ruleEnd])
                    if let rawURL = extractImportURL(from: prelude),
                       !isReachableURL(rawURL, relativeTo: cssPath, hasEntry: hasEntry) {
                        output.append(contentsOf: css[copyStart..<cursor])
                        cursor = ruleEnd < css.endIndex ? css.index(after: ruleEnd) : css.endIndex
                        copyStart = cursor
                        continue
                    }
                    cursor = ruleEnd < css.endIndex ? css.index(after: ruleEnd) : css.endIndex
                    continue
                }
            }
            cursor = css.index(after: cursor)
        }

        if copyStart == css.startIndex {
            return css
        }
        output.append(contentsOf: css[copyStart..<css.endIndex])
        return output
    }

    private static func sanitizeFontFaceBody(_ body: String, cssPath: String,
                                             hasEntry: (String) -> Bool) -> String? {
        let declarations = splitTopLevel(body, separator: ";")
        var kept: [String] = []
        var sawSrc = false
        var hasValidSrc = false

        for rawDecl in declarations {
            let trimmed = stripCommentsAndWhitespace(rawDecl)
            guard !trimmed.isEmpty else { continue }
            guard let colon = findTopLevelColon(in: rawDecl) else {
                kept.append(rawDecl)
                continue
            }
            let prop = stripCommentsAndWhitespace(String(rawDecl[..<colon])).lowercased()
            guard prop == "src" else {
                kept.append(rawDecl)
                continue
            }
            sawSrc = true
            let value = String(rawDecl[rawDecl.index(after: colon)...])
            let items = splitTopLevel(value, separator: ",")
            var validItems: [String] = []
            for item in items {
                let itemClean = stripCommentsAndWhitespace(item)
                guard !itemClean.isEmpty else { continue }
                if let rawURL = extractURLFunctionArg(from: item) {
                    if isReachableURL(rawURL, relativeTo: cssPath, hasEntry: hasEntry) {
                        validItems.append(itemClean)
                    }
                } else {
                    validItems.append(itemClean)
                }
            }
            if !validItems.isEmpty {
                hasValidSrc = true
                kept.append("src: \(validItems.joined(separator: ", "))")
            }
        }

        if sawSrc && !hasValidSrc {
            return nil
        }
        return kept.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "; ")
    }

    private static func isReachableURL(_ raw: String, relativeTo cssPath: String,
                                       hasEntry: (String) -> Bool) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("data:") { return true }
        if lower.hasPrefix("//") { return false }
        if hasURLScheme(trimmed) { return false }

        let withoutFragment = trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
        let pathOnly = withoutFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? withoutFragment
        guard !pathOnly.isEmpty else { return false }

        let resolved = resolveHref(pathOnly, relativeTo: cssPath).path
        return hasEntry(resolved)
    }

    private static func hasURLScheme(_ value: String) -> Bool {
        guard let colon = value.firstIndex(of: ":"), colon > value.startIndex else { return false }
        let prefix = value[..<colon]
        guard let first = prefix.first, first.isASCII, first.isLetter else { return false }
        return prefix.allSatisfy { ch in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "+" || ch == "-" || ch == ".")
        }
    }

    private static func extractImportURL(from prelude: String) -> String? {
        guard let start = skipWhitespaceAndComments(in: prelude, from: prelude.startIndex),
              start < prelude.endIndex else { return nil }
        let ch = prelude[start]
        if ch == "\"" || ch == "'" {
            let end = skipString(in: prelude, from: start)
            let innerStart = prelude.index(after: start)
            let innerEnd = end > innerStart ? prelude.index(before: end) : innerStart
            return unescapeCSSString(String(prelude[innerStart..<innerEnd]))
        }
        return extractURLFunctionArg(from: String(prelude[start...]))
    }

    private static func extractURLFunctionArg(from text: String) -> String? {
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if ch == "/" && nextChar(in: text, after: i) == "*" {
                i = skipComment(in: text, from: i)
                continue
            }
            if ch == "\"" || ch == "'" {
                i = skipString(in: text, from: i)
                continue
            }
            if (ch == "u" || ch == "U"),
               text[i...].lowercased().hasPrefix("url(") {
                let argStart = text.index(i, offsetBy: 4)
                guard let trimmedStart = skipWhitespaceAndComments(in: text, from: argStart),
                      trimmedStart < text.endIndex else { return nil }
                if text[trimmedStart] == "\"" || text[trimmedStart] == "'" {
                    let strEnd = skipString(in: text, from: trimmedStart)
                    let innerStart = text.index(after: trimmedStart)
                    let innerEnd = strEnd > innerStart ? text.index(before: strEnd) : innerStart
                    return unescapeCSSString(String(text[innerStart..<innerEnd]))
                }
                var argEnd = trimmedStart
                while argEnd < text.endIndex && text[argEnd] != ")" {
                    if text[argEnd] == "\\" {
                        argEnd = text.index(after: argEnd)
                        if argEnd < text.endIndex { argEnd = text.index(after: argEnd) }
                        continue
                    }
                    argEnd = text.index(after: argEnd)
                }
                return String(text[trimmedStart..<argEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            i = text.index(after: i)
        }
        return nil
    }

    private static func unescapeCSSString(_ value: String) -> String {
        guard value.contains("\\") else { return value }
        var out = ""
        var i = value.startIndex
        while i < value.endIndex {
            if value[i] == "\\" {
                let next = value.index(after: i)
                if next < value.endIndex {
                    out.append(value[next])
                    i = value.index(after: next)
                    continue
                }
            }
            out.append(value[i])
            i = value.index(after: i)
        }
        return out
    }

    private static func splitTopLevel(_ text: String, separator: Character) -> [String] {
        var result: [String] = []
        var depth = 0
        var start = text.startIndex
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if ch == "/" && nextChar(in: text, after: i) == "*" {
                i = skipComment(in: text, from: i)
                continue
            }
            if ch == "\"" || ch == "'" {
                i = skipString(in: text, from: i)
                continue
            }
            if ch == "(" { depth += 1 }
            else if ch == ")" && depth > 0 { depth -= 1 }
            else if ch == separator && depth == 0 {
                result.append(String(text[start..<i]))
                start = text.index(after: i)
            }
            i = text.index(after: i)
        }
        result.append(String(text[start..<text.endIndex]))
        return result
    }

    private static func findTopLevelColon(in text: String) -> String.Index? {
        var depth = 0
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if ch == "/" && nextChar(in: text, after: i) == "*" {
                i = skipComment(in: text, from: i)
                continue
            }
            if ch == "\"" || ch == "'" {
                i = skipString(in: text, from: i)
                continue
            }
            if ch == "(" { depth += 1 }
            else if ch == ")" && depth > 0 { depth -= 1 }
            else if ch == ":" && depth == 0 { return i }
            i = text.index(after: i)
        }
        return nil
    }

    private static func stripCommentsAndWhitespace(_ text: String) -> String {
        var out = ""
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if ch == "/" && nextChar(in: text, after: i) == "*" {
                i = skipComment(in: text, from: i)
                continue
            }
            if ch == "\"" || ch == "'" {
                let end = skipString(in: text, from: i)
                out.append(contentsOf: text[i..<end])
                i = end
                continue
            }
            out.append(ch)
            i = text.index(after: i)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func nextChar(in text: String, after index: String.Index) -> Character? {
        let next = text.index(after: index)
        return next < text.endIndex ? text[next] : nil
    }

    private static func skipComment(in text: String, from start: String.Index) -> String.Index {
        var i = text.index(start, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
        while i < text.endIndex {
            if text[i] == "*" && nextChar(in: text, after: i) == "/" {
                return text.index(i, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
            }
            i = text.index(after: i)
        }
        return text.endIndex
    }

    private static func skipString(in text: String, from start: String.Index) -> String.Index {
        let quote = text[start]
        var i = text.index(after: start)
        while i < text.endIndex {
            let ch = text[i]
            if ch == "\\" {
                i = text.index(after: i)
                if i < text.endIndex { i = text.index(after: i) }
                continue
            }
            if ch == quote {
                return text.index(after: i)
            }
            i = text.index(after: i)
        }
        return text.endIndex
    }

    private static func skipWhitespaceAndComments(in text: String, from start: String.Index) -> String.Index? {
        var i = start
        while i < text.endIndex {
            let ch = text[i]
            if ch.isWhitespace {
                i = text.index(after: i)
                continue
            }
            if ch == "/" && nextChar(in: text, after: i) == "*" {
                i = skipComment(in: text, from: i)
                continue
            }
            return i
        }
        return nil
    }

    private static func scanIdentifierEnd(in text: String, from start: String.Index) -> String.Index {
        var i = start
        while i < text.endIndex {
            let ch = text[i]
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_") {
                i = text.index(after: i)
            } else {
                break
            }
        }
        return i
    }

    private static func findMatchingBrace(in text: String, openBrace: String.Index) -> String.Index? {
        var depth = 0
        var i = openBrace
        while i < text.endIndex {
            let ch = text[i]
            if ch == "/" && nextChar(in: text, after: i) == "*" {
                i = skipComment(in: text, from: i)
                continue
            }
            if ch == "\"" || ch == "'" {
                i = skipString(in: text, from: i)
                continue
            }
            if ch == "{" { depth += 1 }
            else if ch == "}" {
                depth -= 1
                if depth == 0 { return i }
            }
            i = text.index(after: i)
        }
        return nil
    }

    private static func findStatementEnd(in text: String, from start: String.Index) -> String.Index {
        var depth = 0
        var i = start
        while i < text.endIndex {
            let ch = text[i]
            if ch == "/" && nextChar(in: text, after: i) == "*" {
                i = skipComment(in: text, from: i)
                continue
            }
            if ch == "\"" || ch == "'" {
                i = skipString(in: text, from: i)
                continue
            }
            if ch == "(" { depth += 1 }
            else if ch == ")" && depth > 0 { depth -= 1 }
            else if ch == ";" && depth == 0 { return i }
            i = text.index(after: i)
        }
        return text.endIndex
    }
}
