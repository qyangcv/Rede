import Foundation

nonisolated enum WorkspaceEntryKind: String, Codable, Hashable, Sendable {
    case xhtml
    case html
    case css
    case opf
    case ncx
    case xml
    case svg
    case javascript
    case plainText
    case image
    case font
    case media
    case binary

    var isTextEditable: Bool {
        switch self {
        case .xhtml, .html, .css, .opf, .ncx, .xml, .svg, .javascript, .plainText:
            return true
        case .image, .font, .media, .binary:
            return false
        }
    }

    var editorLanguage: String {
        switch self {
        case .xhtml:
            return "xhtml"
        case .html:
            return "html"
        case .opf, .ncx, .xml, .svg:
            return "xml"
        case .css:
            return "css"
        case .javascript, .plainText, .image, .font, .media, .binary:
            return "plain"
        }
    }

    static func detect(path: String, mediaType: String?) -> WorkspaceEntryKind {
        let lowerType = (mediaType ?? "").lowercased()
        let ext = EpubPathResolver.fileExtension(of: path)

        if lowerType == "application/xhtml+xml" || ext == "xhtml" {
            return .xhtml
        }
        if lowerType == "text/html" || ext == "html" || ext == "htm" {
            return .html
        }
        if lowerType == "text/css" || ext == "css" {
            return .css
        }
        if lowerType == "application/oebps-package+xml" || ext == "opf" {
            return .opf
        }
        if lowerType == "application/x-dtbncx+xml" || ext == "ncx" {
            return .ncx
        }
        if lowerType == "image/svg+xml" || ext == "svg" {
            return .svg
        }
        if lowerType == "application/xml" || lowerType == "text/xml" || lowerType.hasSuffix("+xml") || ext == "xml" {
            return .xml
        }
        if lowerType.contains("javascript") || ext == "js" || ext == "mjs" {
            return .javascript
        }
        if lowerType.hasPrefix("text/") || ext == "txt" || ext == "json" {
            return .plainText
        }
        if lowerType.hasPrefix("image/") || ["jpg", "jpeg", "png", "gif", "webp", "avif"].contains(ext) {
            return .image
        }
        if lowerType.hasPrefix("font/")
            || lowerType.contains("font")
            || lowerType == "application/vnd.ms-opentype"
            || ["ttf", "otf", "woff", "woff2"].contains(ext) {
            return .font
        }
        if lowerType.hasPrefix("audio/") || lowerType.hasPrefix("video/") {
            return .media
        }
        return .binary
    }
}

nonisolated enum WorkspaceEntryState: Equatable, Hashable, Sendable {
    case unmodified
    case modified
    case added
    case renamed(from: String)
    case removed
}

nonisolated struct WorkspaceEntry: Identifiable, Equatable, Hashable, Sendable {
    let id: EntryID
    let path: String
    let originalPath: String?
    let mediaType: String
    let kind: WorkspaceEntryKind
    let state: WorkspaceEntryState
    let isManifested: Bool
    let isRestricted: Bool

    var displayName: String {
        EpubPathResolver.fileName(of: path)
    }

    var isEditable: Bool {
        kind.isTextEditable && !isRestricted && path != "mimetype" && state != .removed
    }

    var isModified: Bool {
        state != .unmodified
    }
}
