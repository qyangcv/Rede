import Foundation

nonisolated struct ResolvedHref: Equatable, Hashable, Sendable {
    let rawHref: String
    let path: String
    let query: String?
    let fragment: String?
    let isExternal: Bool
    let escapesRoot: Bool
}

nonisolated enum EpubPathResolver {
    static func splitFragment(_ href: String) -> (path: String, fragment: String?) {
        let parts = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let pathPart = parts.first.map(String.init) ?? ""
        let fragment = parts.count > 1 ? String(parts[1]) : nil
        return (pathPart, fragment)
    }

    static func splitQueryAndFragment(_ href: String) -> (path: String, query: String?, fragment: String?) {
        let (beforeFragment, fragment) = splitFragment(href)
        let queryParts = beforeFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let pathPart = queryParts.first.map(String.init) ?? ""
        let query = queryParts.count > 1 ? String(queryParts[1]) : nil
        return (pathPart, query, fragment)
    }

    static func isExternalURL(_ href: String) -> Bool {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("//") { return true }
        return trimmed.firstMatch(of: /^[A-Za-z][A-Za-z0-9+.-]*:/) != nil
    }

    static func decodePercent(_ value: String) -> String {
        value.removingPercentEncoding ?? value
    }

    static func encodeHrefPath(_ path: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/#?%")
        return path
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { segment in
                String(segment).addingPercentEncoding(withAllowedCharacters: allowed) ?? String(segment)
            }
            .joined(separator: "/")
    }

    static func normalize(_ path: String) -> String {
        normalizeChecked(path).path
    }

    static func normalizeChecked(_ path: String) -> (path: String, escapesRoot: Bool) {
        var components: [String] = []
        var escapesRoot = false
        for rawSegment in path.split(separator: "/", omittingEmptySubsequences: true) {
            let segment = String(rawSegment)
            switch segment {
            case ".":
                continue
            case "..":
                if components.isEmpty {
                    escapesRoot = true
                } else {
                    components.removeLast()
                }
            default:
                components.append(segment)
            }
        }
        return (components.joined(separator: "/"), escapesRoot)
    }

    static func isSafeArchivePath(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        if path.hasPrefix("/") || path.hasSuffix("/") { return false }
        if path.contains("\\") || path.contains("\0") { return false }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        for segment in segments {
            if segment.isEmpty || segment == "." || segment == ".." {
                return false
            }
        }
        return true
    }

    static func resolve(_ href: String, relativeTo documentPath: String) -> ResolvedHref {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        if isExternalURL(trimmed) {
            let (_, query, fragment) = splitQueryAndFragment(trimmed)
            return ResolvedHref(
                rawHref: href,
                path: trimmed,
                query: query,
                fragment: fragment,
                isExternal: true,
                escapesRoot: false
            )
        }

        let (rawPath, query, fragment) = splitQueryAndFragment(trimmed)
        let normalizedDoc = normalize(documentPath)

        if rawPath.isEmpty {
            return ResolvedHref(
                rawHref: href,
                path: normalizedDoc,
                query: query,
                fragment: fragment,
                isExternal: false,
                escapesRoot: false
            )
        }

        let decodedPath = decodePercent(rawPath)
        let combined: String
        if decodedPath.hasPrefix("/") {
            combined = String(decodedPath.dropFirst())
        } else {
            let baseDir = directory(of: normalizedDoc)
            combined = baseDir.isEmpty ? decodedPath : "\(baseDir)/\(decodedPath)"
        }

        let (normalized, escapesRoot) = normalizeChecked(combined)
        return ResolvedHref(
            rawHref: href,
            path: normalized,
            query: query,
            fragment: fragment,
            isExternal: false,
            escapesRoot: escapesRoot
        )
    }

    static func relativeHref(from documentPath: String, to targetPath: String, fragment: String? = nil) -> String {
        let sourceDir = directory(of: normalize(documentPath))
        let normalizedTarget = normalize(targetPath)
        let sourceSegments = sourceDir.isEmpty ? [] : sourceDir.split(separator: "/").map(String.init)
        let targetSegments = normalizedTarget.isEmpty ? [] : normalizedTarget.split(separator: "/").map(String.init)

        var common = 0
        while common < sourceSegments.count && common < targetSegments.count && sourceSegments[common] == targetSegments[common] {
            common += 1
        }

        let ups = Array(repeating: "..", count: sourceSegments.count - common)
        let remainder = targetSegments[common...]
        let relative = (ups + remainder).joined(separator: "/")
        let encoded = encodeHrefPath(relative)
        if let fragment, !fragment.isEmpty {
            return "\(encoded)#\(fragment)"
        }
        return encoded
    }

    static func directory(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    static func fileName(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: slash)...])
    }

    static func fileExtension(of path: String) -> String {
        let name = fileName(of: path)
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...]).lowercased()
    }
}
