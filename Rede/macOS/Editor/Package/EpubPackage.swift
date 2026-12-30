import Foundation

nonisolated enum EpubVersion: Equatable, Hashable, Sendable {
    case epub2(String)
    case epub3(String)
    case unknown(String)

    init(rawValue: String?) {
        let trimmed = (rawValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("3") {
            self = .epub3(trimmed)
        } else if trimmed.hasPrefix("2") {
            self = .epub2(trimmed)
        } else {
            self = .unknown(trimmed)
        }
    }

    var rawString: String {
        switch self {
        case .epub2(let value), .epub3(let value), .unknown(let value):
            return value
        }
    }

    var isEPUB3: Bool {
        if case .epub3 = self { return true }
        return false
    }
}

nonisolated enum BookBrowserSection: String, CaseIterable, Hashable, Sendable, Identifiable {
    case text
    case styles
    case images
    case fonts
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .text: return "正文"
        case .styles: return "样式"
        case .images: return "图片"
        case .fonts: return "字体"
        case .other: return "其他"
        }
    }

    var systemImage: String {
        switch self {
        case .text: return "doc.richtext"
        case .styles: return "paintbrush"
        case .images: return "photo"
        case .fonts: return "textformat"
        case .other: return "doc"
        }
    }
}

nonisolated enum EpubMediaType {
    static func infer(for path: String) -> String {
        switch EpubPathResolver.fileExtension(of: path) {
        case "xhtml": return "application/xhtml+xml"
        case "html", "htm": return "text/html"
        case "css": return "text/css"
        case "opf": return "application/oebps-package+xml"
        case "ncx": return "application/x-dtbncx+xml"
        case "xml": return "application/xml"
        case "svg": return "image/svg+xml"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "avif": return "image/avif"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "js", "mjs": return "text/javascript"
        case "json": return "application/json"
        case "txt": return "text/plain"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "mp4": return "video/mp4"
        case "smil": return "application/smil+xml"
        default: return "application/octet-stream"
        }
    }

    static func section(for path: String, mediaType: String) -> BookBrowserSection {
        let lowerType = mediaType.lowercased()
        let ext = EpubPathResolver.fileExtension(of: path)
        if lowerType == "application/xhtml+xml" || lowerType == "text/html" || ext == "xhtml" || ext == "html" || ext == "htm" {
            return .text
        }
        if lowerType == "text/css" || ext == "css" {
            return .styles
        }
        if lowerType.hasPrefix("image/") || ["jpg", "jpeg", "png", "gif", "webp", "avif", "svg"].contains(ext) {
            return .images
        }
        if lowerType.hasPrefix("font/")
            || lowerType.contains("font")
            || lowerType == "application/vnd.ms-opentype"
            || ["ttf", "otf", "woff", "woff2"].contains(ext) {
            return .fonts
        }
        return .other
    }
}

nonisolated struct EpubPackageMetadata: Equatable, Sendable {
    let title: String
    let creators: [String]
    let language: String
    let identifiers: [String]
    let publisher: String?
    let date: String?
    let modified: String?
    let coverMetaID: String?

    var author: String {
        creators.map(EpubMetadata.decodedAuthor).joined(separator: "、")
    }
}

nonisolated struct EpubPackageManifestItem: Equatable, Hashable, Sendable, Identifiable {
    let id: String
    let href: String
    let path: String
    let mediaType: String
    let properties: [String]
    let fallback: String?
    let mediaOverlay: String?
    let extraAttributes: [String: String]

    var section: BookBrowserSection {
        EpubMediaType.section(for: path, mediaType: mediaType)
    }

    var isXHTML: Bool {
        mediaType.lowercased() == "application/xhtml+xml"
    }

    var isHTML: Bool {
        mediaType.lowercased() == "text/html"
    }

    var isCSS: Bool {
        mediaType.lowercased() == "text/css"
    }

    var isXML: Bool {
        let lower = mediaType.lowercased()
        return lower == "application/xml"
            || lower == "text/xml"
            || lower.hasSuffix("+xml")
    }

    var isNav: Bool {
        properties.contains("nav")
    }

    var isNCX: Bool {
        mediaType.lowercased() == "application/x-dtbncx+xml"
    }

    var isCoverImage: Bool {
        properties.contains("cover-image")
    }

    var isTextEditable: Bool {
        WorkspaceEntryKind.detect(path: path, mediaType: mediaType).isTextEditable
    }
}

nonisolated struct EpubPackageSpineItemRef: Equatable, Hashable, Sendable {
    let idref: String
    let id: String?
    let linear: Bool
    let properties: [String]
    let extraAttributes: [String: String]
}

nonisolated struct EpubPackageSpine: Equatable, Sendable {
    let tocID: String?
    let pageProgressionDirection: String?
    let itemrefs: [EpubPackageSpineItemRef]
}

nonisolated struct EpubPackageTOCNode: Equatable, Hashable, Sendable, Identifiable {
    let id: String
    let title: String
    let href: String
    let path: String
    let fragment: String?
    let entryID: EntryID?
    let children: [EpubPackageTOCNode]
}

nonisolated struct BookBrowserItem: Equatable, Hashable, Sendable, Identifiable {
    let entryID: EntryID
    let path: String
    let displayName: String
    let section: BookBrowserSection
    let mediaType: String
    let manifestID: String?
    let spineIndex: Int?
    let isManifested: Bool
    let isOPF: Bool
    let isNav: Bool
    let isNCX: Bool
    let isCover: Bool
    let isTextEditable: Bool

    var id: EntryID { entryID }
}

nonisolated struct EpubPackage: Equatable, Sendable {
    let containerPath: String
    let rootfiles: [ContainerRootfile]
    let opfPath: String
    let version: EpubVersion
    let uniqueIdentifierID: String?
    let metadata: EpubPackageMetadata
    let manifestItems: [EpubPackageManifestItem]
    let manifestByID: [String: EpubPackageManifestItem]
    let manifestByPath: [String: EpubPackageManifestItem]
    let spine: EpubPackageSpine
    let navPath: String?
    let ncxPath: String?
    let tocSourcePath: String?
    let toc: [EpubPackageTOCNode]
    let coverItem: EpubPackageManifestItem?
    let unmanifestedPaths: [String]
    let browserSections: [BookBrowserSection: [BookBrowserItem]]

    func spineManifestItems() -> [EpubPackageManifestItem] {
        spine.itemrefs.compactMap { manifestByID[$0.idref] }
    }

    func spinePaths() -> [String] {
        spineManifestItems().map(\.path)
    }

    func manifestItem(at path: String) -> EpubPackageManifestItem? {
        manifestByPath[EpubPathResolver.normalize(path)]
    }

    func browserItems(in section: BookBrowserSection) -> [BookBrowserItem] {
        browserSections[section] ?? []
    }

    func rebindingEntryIDs(_ entryIDForPath: (String) -> EntryID?) -> EpubPackage {
        let reboundTOC = Self.attachEntryIDs(to: toc, entryIDForPath: entryIDForPath)
        var reboundSections: [BookBrowserSection: [BookBrowserItem]] = [:]
        for (section, items) in browserSections {
            reboundSections[section] = items.compactMap { item in
                guard let resolvedID = entryIDForPath(item.path) else { return nil }
                return BookBrowserItem(
                    entryID: resolvedID,
                    path: item.path,
                    displayName: item.displayName,
                    section: item.section,
                    mediaType: item.mediaType,
                    manifestID: item.manifestID,
                    spineIndex: item.spineIndex,
                    isManifested: item.isManifested,
                    isOPF: item.isOPF,
                    isNav: item.isNav,
                    isNCX: item.isNCX,
                    isCover: item.isCover,
                    isTextEditable: item.isTextEditable
                )
            }
        }
        return EpubPackage(
            containerPath: containerPath,
            rootfiles: rootfiles,
            opfPath: opfPath,
            version: version,
            uniqueIdentifierID: uniqueIdentifierID,
            metadata: metadata,
            manifestItems: manifestItems,
            manifestByID: manifestByID,
            manifestByPath: manifestByPath,
            spine: spine,
            navPath: navPath,
            ncxPath: ncxPath,
            tocSourcePath: tocSourcePath,
            toc: reboundTOC,
            coverItem: coverItem,
            unmanifestedPaths: unmanifestedPaths,
            browserSections: reboundSections
        )
    }

    static func parse(
        containerPath: String = EpubArchiveInventory.containerPath,
        rootfiles: [ContainerRootfile],
        opfPath: String,
        allPaths: [String],
        entryIDForPath: (String) -> EntryID?,
        readData: (String) throws -> Data
    ) throws -> EpubPackage {
        let opfData = try readData(opfPath)
        let parsedOPF = try OPFXMLParser.parse(data: opfData, opfPath: opfPath)

        var manifestByID: [String: EpubPackageManifestItem] = [:]
        var manifestByPath: [String: EpubPackageManifestItem] = [:]
        for item in parsedOPF.manifestItems {
            if manifestByID[item.id] == nil {
                manifestByID[item.id] = item
            }
            if manifestByPath[item.path] == nil {
                manifestByPath[item.path] = item
            }
        }

        let navItem = parsedOPF.manifestItems.first(where: \.isNav)
        let ncxItem: EpubPackageManifestItem? = {
            if let tocID = parsedOPF.spine.tocID, let item = manifestByID[tocID] {
                return item
            }
            return parsedOPF.manifestItems.first(where: \.isNCX)
        }()

        let coverItem: EpubPackageManifestItem? = {
            if let item = parsedOPF.manifestItems.first(where: \.isCoverImage) {
                return item
            }
            if let coverMetaID = parsedOPF.metadata.coverMetaID, let item = manifestByID[coverMetaID] {
                return item
            }
            return nil
        }()

        let tocResult = parseTOC(
            navPath: navItem?.path,
            ncxPath: ncxItem?.path,
            entryIDForPath: entryIDForPath,
            readData: readData
        )

        var spineIndexByPath: [String: Int] = [:]
        for (index, itemref) in parsedOPF.spine.itemrefs.enumerated() {
            if let item = manifestByID[itemref.idref], spineIndexByPath[item.path] == nil {
                spineIndexByPath[item.path] = index
            }
        }

        var unmanifestedPaths: [String] = []
        var sections: [BookBrowserSection: [BookBrowserItem]] = [:]
        for section in BookBrowserSection.allCases {
            sections[section] = []
        }

        var addedBrowserPaths = Set<String>()

        func appendBrowserItem(for path: String) {
            guard path != "mimetype" else { return }
            guard addedBrowserPaths.insert(path).inserted else { return }
            guard let entryID = entryIDForPath(path) else { return }
            let manifestItem = manifestByPath[path]
            let mediaType = manifestItem?.mediaType ?? EpubMediaType.infer(for: path)
            let section = EpubMediaType.section(for: path, mediaType: mediaType)
            let item = BookBrowserItem(
                entryID: entryID,
                path: path,
                displayName: EpubPathResolver.fileName(of: path),
                section: section,
                mediaType: mediaType,
                manifestID: manifestItem?.id,
                spineIndex: spineIndexByPath[path],
                isManifested: manifestItem != nil,
                isOPF: path == opfPath,
                isNav: manifestItem?.isNav == true,
                isNCX: manifestItem?.isNCX == true,
                isCover: coverItem?.path == path,
                isTextEditable: WorkspaceEntryKind.detect(path: path, mediaType: mediaType).isTextEditable
            )
            sections[section, default: []].append(item)
        }

        let activePathSet = Set(allPaths)

        for itemref in parsedOPF.spine.itemrefs {
            if let item = manifestByID[itemref.idref], activePathSet.contains(item.path) {
                appendBrowserItem(for: item.path)
            }
        }

        for item in parsedOPF.manifestItems where activePathSet.contains(item.path) {
            appendBrowserItem(for: item.path)
        }

        for path in allPaths {
            if path != "mimetype" && path != containerPath && path != opfPath && manifestByPath[path] == nil {
                unmanifestedPaths.append(path)
            }
            appendBrowserItem(for: path)
        }

        if let opfItemIndex = sections[.other]?.firstIndex(where: \.isOPF), opfItemIndex > 0 {
            let opfItem = sections[.other]!.remove(at: opfItemIndex)
            sections[.other]!.insert(opfItem, at: 0)
        }

        return EpubPackage(
            containerPath: containerPath,
            rootfiles: rootfiles,
            opfPath: opfPath,
            version: parsedOPF.version,
            uniqueIdentifierID: parsedOPF.uniqueIdentifierID,
            metadata: parsedOPF.metadata,
            manifestItems: parsedOPF.manifestItems,
            manifestByID: manifestByID,
            manifestByPath: manifestByPath,
            spine: parsedOPF.spine,
            navPath: navItem?.path,
            ncxPath: ncxItem?.path,
            tocSourcePath: tocResult.sourcePath,
            toc: tocResult.nodes,
            coverItem: coverItem,
            unmanifestedPaths: unmanifestedPaths,
            browserSections: sections
        )
    }

    private static func parseTOC(
        navPath: String?,
        ncxPath: String?,
        entryIDForPath: (String) -> EntryID?,
        readData: (String) throws -> Data
    ) -> (nodes: [EpubPackageTOCNode], sourcePath: String?) {
        let rawNodes: [EpubPackageTOCNode]
        let sourcePath: String?
        if let navPath, let navData = try? readData(navPath) {
            let nodes = NavTOCParser.parse(data: navData, navPath: navPath)
            if !nodes.isEmpty {
                rawNodes = nodes
                sourcePath = navPath
            } else if let ncxPath, let ncxData = try? readData(ncxPath) {
                rawNodes = NCXTOCParser.parse(data: ncxData, ncxPath: ncxPath)
                sourcePath = rawNodes.isEmpty ? navPath : ncxPath
            } else {
                rawNodes = []
                sourcePath = navPath
            }
        } else if let ncxPath, let ncxData = try? readData(ncxPath) {
            rawNodes = NCXTOCParser.parse(data: ncxData, ncxPath: ncxPath)
            sourcePath = ncxPath
        } else {
            rawNodes = []
            sourcePath = nil
        }
        return (attachEntryIDs(to: rawNodes, entryIDForPath: entryIDForPath), sourcePath)
    }

    private static func attachEntryIDs(
        to nodes: [EpubPackageTOCNode],
        entryIDForPath: (String) -> EntryID?
    ) -> [EpubPackageTOCNode] {
        nodes.map { node in
            let entryID = node.path.isEmpty ? nil : entryIDForPath(node.path)
            return EpubPackageTOCNode(
                id: node.id,
                title: node.title,
                href: node.href,
                path: node.path,
                fragment: node.fragment,
                entryID: entryID,
                children: attachEntryIDs(to: node.children, entryIDForPath: entryIDForPath)
            )
        }
    }
}

nonisolated private struct ParsedOPF {
    let version: EpubVersion
    let uniqueIdentifierID: String?
    let metadata: EpubPackageMetadata
    let manifestItems: [EpubPackageManifestItem]
    let spine: EpubPackageSpine
}

nonisolated private final class OPFXMLParser: NSObject, XMLParserDelegate {
    private let opfPath: String
    private var version: EpubVersion = .unknown("")
    private var uniqueIdentifierID: String?

    private var inMetadata = false
    private var inManifest = false
    private var inSpine = false

    private var currentTextElement: String?
    private var currentMetaProperty: String?
    private var currentCharacters = ""

    private var titles: [String] = []
    private var creators: [String] = []
    private var languages: [String] = []
    private var identifiers: [String] = []
    private var publishers: [String] = []
    private var dates: [String] = []
    private var modified: String?
    private var coverMetaID: String?

    private var manifestItems: [EpubPackageManifestItem] = []
    private var spineTocID: String?
    private var pageProgressionDirection: String?
    private var spineItemrefs: [EpubPackageSpineItemRef] = []
    private var parseErrorMessage: String?

    private init(opfPath: String) {
        self.opfPath = opfPath
    }

    static func parse(data: Data, opfPath: String) throws -> ParsedOPF {
        let delegate = OPFXMLParser(opfPath: opfPath)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), delegate.parseErrorMessage == nil else {
            let detail = delegate.parseErrorMessage ?? parser.parserError?.localizedDescription ?? "未知 OPF 错误"
            throw EpubArchiveError.invalidOPF(detail)
        }

        let metadata = EpubPackageMetadata(
            title: delegate.titles.first ?? "",
            creators: delegate.creators,
            language: delegate.languages.first ?? "",
            identifiers: delegate.identifiers,
            publisher: delegate.publishers.first,
            date: delegate.dates.first.map { String($0.prefix(10)) },
            modified: delegate.modified,
            coverMetaID: delegate.coverMetaID
        )
        let spine = EpubPackageSpine(
            tocID: delegate.spineTocID,
            pageProgressionDirection: delegate.pageProgressionDirection,
            itemrefs: delegate.spineItemrefs
        )
        return ParsedOPF(
            version: delegate.version,
            uniqueIdentifierID: delegate.uniqueIdentifierID,
            metadata: metadata,
            manifestItems: delegate.manifestItems,
            spine: spine
        )
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch elementName {
        case "package":
            version = EpubVersion(rawValue: attributeDict["version"])
            uniqueIdentifierID = attributeDict["unique-identifier"]
        case "metadata":
            inMetadata = true
        case "manifest":
            inManifest = true
        case "spine":
            inSpine = true
            spineTocID = attributeDict["toc"]
            pageProgressionDirection = attributeDict["page-progression-direction"]
        case "meta" where inMetadata:
            if attributeDict["name"] == "cover", let content = attributeDict["content"], !content.isEmpty {
                coverMetaID = content
            }
            if let property = attributeDict["property"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !property.isEmpty {
                currentTextElement = "meta"
                currentMetaProperty = property
                currentCharacters = ""
            }
        case "title", "creator", "language", "identifier", "publisher", "date":
            if inMetadata {
                currentTextElement = elementName
                currentMetaProperty = nil
                currentCharacters = ""
            }
        case "item" where inManifest:
            guard let id = attributeDict["id"],
                  let href = attributeDict["href"],
                  let mediaType = attributeDict["media-type"] else { return }
            let resolved = EpubPathResolver.resolve(href, relativeTo: opfPath)
            let properties = attributeDict["properties"]?
                .split(whereSeparator: \.isWhitespace)
                .map(String.init) ?? []
            let fallback = attributeDict["fallback"]
            let mediaOverlay = attributeDict["media-overlay"]
            let standardKeys: Set<String> = ["id", "href", "media-type", "properties", "fallback", "media-overlay"]
            let extraAttributes = attributeDict.filter { !standardKeys.contains($0.key) }
            manifestItems.append(
                EpubPackageManifestItem(
                    id: id,
                    href: href,
                    path: resolved.path,
                    mediaType: mediaType,
                    properties: properties,
                    fallback: fallback,
                    mediaOverlay: mediaOverlay,
                    extraAttributes: extraAttributes
                )
            )
        case "itemref" where inSpine:
            guard let idref = attributeDict["idref"] else { return }
            let linear = attributeDict["linear"]?.lowercased() != "no"
            let properties = attributeDict["properties"]?
                .split(whereSeparator: \.isWhitespace)
                .map(String.init) ?? []
            let standardKeys: Set<String> = ["idref", "id", "linear", "properties"]
            let extraAttributes = attributeDict.filter { !standardKeys.contains($0.key) }
            spineItemrefs.append(
                EpubPackageSpineItemRef(
                    idref: idref,
                    id: attributeDict["id"],
                    linear: linear,
                    properties: properties,
                    extraAttributes: extraAttributes
                )
            )
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentTextElement != nil {
            currentCharacters.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if inMetadata, currentTextElement == elementName {
            let trimmed = currentCharacters.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                switch elementName {
                case "title": titles.append(trimmed)
                case "creator": creators.append(trimmed)
                case "language": languages.append(trimmed)
                case "identifier": identifiers.append(trimmed)
                case "publisher": publishers.append(trimmed)
                case "date": dates.append(trimmed)
                case "meta" where currentMetaProperty == "dcterms:modified":
                    modified = trimmed
                default:
                    break
                }
            }
            currentTextElement = nil
            currentMetaProperty = nil
            currentCharacters = ""
        }

        switch elementName {
        case "metadata": inMetadata = false
        case "manifest": inManifest = false
        case "spine": inSpine = false
        default: break
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        parseErrorMessage = parseError.localizedDescription
    }
}

nonisolated private final class NavTOCParser: NSObject, XMLParserDelegate {
    private final class PendingItem {
        let id: String
        var title = ""
        var href = ""
        var children: [EpubPackageTOCNode] = []
        var capturedLabel = false

        init(id: String) {
            self.id = id
        }
    }

    private let navPath: String
    private var tocNavDepth = 0
    private var olStack: [Int] = []
    private var itemStack: [PendingItem] = []
    private var labelCaptureDepth = 0
    private var rootNodes: [EpubPackageTOCNode] = []

    private init(navPath: String) {
        self.navPath = navPath
    }

    static func parse(
        data: Data,
        navPath: String
    ) -> [EpubPackageTOCNode] {
        let delegate = NavTOCParser(navPath: navPath)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else { return [] }
        return delegate.rootNodes
    }

    private func isTocNav(attributes: [String: String]) -> Bool {
        for (key, value) in attributes {
            if key == "type" || key == "epub:type" || key.hasSuffix(":type") {
                let tokens = value.split(whereSeparator: \.isWhitespace).map(String.init)
                if tokens.contains("toc") {
                    return true
                }
            }
        }
        return false
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let lower = elementName.lowercased()
        if lower == "nav" {
            if tocNavDepth > 0 {
                tocNavDepth += 1
            } else if rootNodes.isEmpty && isTocNav(attributes: attributeDict) {
                tocNavDepth = 1
            }
            return
        }
        guard tocNavDepth > 0 else { return }

        if labelCaptureDepth > 0 {
            labelCaptureDepth += 1
            return
        }

        switch lower {
        case "ol":
            olStack.append(0)
        case "li":
            guard !olStack.isEmpty else { return }
            let index = olStack[olStack.count - 1]
            olStack[olStack.count - 1] = index + 1
            let id = itemStack.last.map { "\($0.id).\(index)" } ?? "\(index)"
            itemStack.append(PendingItem(id: id))
        case "a", "span":
            if let current = itemStack.last, !current.capturedLabel {
                current.capturedLabel = true
                if lower == "a", let href = attributeDict["href"] {
                    current.href = href
                }
                labelCaptureDepth = 1
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if labelCaptureDepth > 0, let current = itemStack.last {
            current.title.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let lower = elementName.lowercased()
        if lower == "nav", tocNavDepth > 0 {
            tocNavDepth -= 1
            return
        }
        guard tocNavDepth > 0 else { return }

        if labelCaptureDepth > 0 {
            labelCaptureDepth -= 1
            return
        }

        switch lower {
        case "ol":
            if !olStack.isEmpty {
                olStack.removeLast()
            }
        case "li":
            guard let finished = itemStack.popLast() else { return }
            let normalizedTitle = finished.title
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            let resolved = finished.href.isEmpty
                ? ResolvedHref(rawHref: "", path: "", query: nil, fragment: nil, isExternal: false, escapesRoot: false)
                : EpubPathResolver.resolve(finished.href, relativeTo: navPath)
            let node = EpubPackageTOCNode(
                id: finished.id,
                title: normalizedTitle,
                href: finished.href,
                path: resolved.isExternal ? "" : resolved.path,
                fragment: resolved.fragment,
                entryID: nil,
                children: finished.children
            )
            if let parent = itemStack.last {
                parent.children.append(node)
            } else {
                rootNodes.append(node)
            }
        default:
            break
        }
    }
}

nonisolated private final class NCXTOCParser: NSObject, XMLParserDelegate {
    private final class PendingPoint {
        let id: String
        var title = ""
        var src = ""
        var children: [EpubPackageTOCNode] = []
        var childCount = 0

        init(id: String) {
            self.id = id
        }
    }

    private let ncxPath: String
    private var inNavMap = false
    private var inNavLabel = false
    private var inText = false
    private var rootCount = 0
    private var stack: [PendingPoint] = []
    private var rootNodes: [EpubPackageTOCNode] = []

    private init(ncxPath: String) {
        self.ncxPath = ncxPath
    }

    static func parse(
        data: Data,
        ncxPath: String
    ) -> [EpubPackageTOCNode] {
        let delegate = NCXTOCParser(ncxPath: ncxPath)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else { return [] }
        return delegate.rootNodes
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch elementName {
        case "navMap":
            inNavMap = true
        case "navPoint" where inNavMap:
            let id: String
            if let parent = stack.last {
                id = "\(parent.id).\(parent.childCount)"
                parent.childCount += 1
            } else {
                id = "\(rootCount)"
                rootCount += 1
            }
            stack.append(PendingPoint(id: id))
        case "navLabel" where !stack.isEmpty:
            inNavLabel = true
        case "text" where inNavLabel:
            inText = true
        case "content" where !stack.isEmpty:
            if let src = attributeDict["src"], let current = stack.last, current.src.isEmpty {
                current.src = src
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText, let current = stack.last {
            current.title.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName {
        case "text":
            inText = false
        case "navLabel":
            inNavLabel = false
        case "navPoint":
            guard let finished = stack.popLast() else { return }
            let normalizedTitle = finished.title
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            let resolved = finished.src.isEmpty
                ? ResolvedHref(rawHref: "", path: "", query: nil, fragment: nil, isExternal: false, escapesRoot: false)
                : EpubPathResolver.resolve(finished.src, relativeTo: ncxPath)
            let node = EpubPackageTOCNode(
                id: finished.id,
                title: normalizedTitle,
                href: finished.src,
                path: resolved.isExternal ? "" : resolved.path,
                fragment: resolved.fragment,
                entryID: nil,
                children: finished.children
            )
            if let parent = stack.last {
                parent.children.append(node)
            } else {
                rootNodes.append(node)
            }
        case "navMap":
            inNavMap = false
        default:
            break
        }
    }
}
