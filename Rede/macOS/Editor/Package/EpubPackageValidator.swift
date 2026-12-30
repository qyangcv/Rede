import Foundation

nonisolated enum DiagnosticSeverity: String, Codable, Hashable, Sendable, Comparable {
    case error
    case warning
    case info

    private var sortRank: Int {
        switch self {
        case .error: return 0
        case .warning: return 1
        case .info: return 2
        }
    }

    static func < (lhs: DiagnosticSeverity, rhs: DiagnosticSeverity) -> Bool {
        lhs.sortRank < rhs.sortRank
    }
}

nonisolated enum DiagnosticOrigin: String, Codable, Hashable, Sendable {
    case xmlSyntax
    case opfStructure
    case manifest
    case spine
    case toc
    case resourceReference
    case archive
    case restriction
}

nonisolated struct EditorDiagnostic: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let severity: DiagnosticSeverity
    let entryID: EntryID?
    let path: String
    let line: Int?
    let column: Int?
    let message: String
    let origin: DiagnosticOrigin

    init(
        severity: DiagnosticSeverity,
        entryID: EntryID?,
        path: String,
        line: Int? = nil,
        column: Int? = nil,
        message: String,
        origin: DiagnosticOrigin,
        ruleKey: String? = nil,
        target: String? = nil
    ) {
        self.severity = severity
        self.entryID = entryID
        self.path = path
        self.line = line
        self.column = column
        self.message = message
        self.origin = origin
        let entryKey = entryID?.uuidString ?? path
        if let ruleKey {
            self.id = "\(origin.rawValue)|\(ruleKey)|\(entryKey)|\(target ?? "")"
        } else {
            self.id = "\(origin.rawValue)|\(entryKey)|\(target ?? message)"
        }
    }
}

nonisolated enum EpubPackageValidator {
    static func validate(snapshot: WorkspaceSnapshot) -> [EditorDiagnostic] {
        validateAll(snapshot: snapshot)
    }

    static func validateStructural(snapshot: WorkspaceSnapshot) -> [EditorDiagnostic] {
        var diagnostics: [EditorDiagnostic] = []
        diagnostics.append(contentsOf: validateRestrictions(snapshot: snapshot))
        diagnostics.append(contentsOf: validateContainer(snapshot: snapshot))
        diagnostics.append(contentsOf: validateOPF(snapshot: snapshot))
        diagnostics.append(contentsOf: validateTOC(snapshot: snapshot))
        return deduplicateAndSort(diagnostics)
    }

    static func validateForSave(snapshot: WorkspaceSnapshot) -> [EditorDiagnostic] {
        var diagnostics: [EditorDiagnostic] = []
        diagnostics.append(contentsOf: validateRestrictions(snapshot: snapshot))
        diagnostics.append(contentsOf: validateContainer(snapshot: snapshot))
        diagnostics.append(contentsOf: validateOPF(snapshot: snapshot))
        diagnostics.append(contentsOf: validateTOC(snapshot: snapshot))

        for id in snapshot.changedEntryIDs {
            guard let entry = snapshot.entry(for: id),
                  entry.state != .removed,
                  entry.path != "mimetype",
                  entry.path != snapshot.package.containerPath,
                  entry.path != snapshot.package.opfPath else { continue }
            diagnostics.append(contentsOf: validateDocumentEntry(entry, in: snapshot, isUntouched: false))
        }

        return deduplicateAndSort(diagnostics)
    }

    static func validateAll(snapshot: WorkspaceSnapshot) -> [EditorDiagnostic] {
        var diagnostics: [EditorDiagnostic] = []
        diagnostics.append(contentsOf: validateRestrictions(snapshot: snapshot))
        diagnostics.append(contentsOf: validateContainer(snapshot: snapshot))
        diagnostics.append(contentsOf: validateOPF(snapshot: snapshot))
        diagnostics.append(contentsOf: validateTOC(snapshot: snapshot))

        let activePaths = snapshot.allActivePaths()
        for path in activePaths {
            guard path != "mimetype",
                  path != snapshot.package.containerPath,
                  path != snapshot.package.opfPath,
                  let entry = snapshot.entry(at: path) else { continue }
            let isUntouched = !snapshot.changedEntryIDs.contains(entry.id)
            diagnostics.append(contentsOf: validateDocumentEntry(entry, in: snapshot, isUntouched: isUntouched))
        }

        return deduplicateAndSort(diagnostics)
    }

    static func validateEntry(entryID: EntryID, in snapshot: WorkspaceSnapshot) -> [EditorDiagnostic] {
        guard let entry = snapshot.entry(for: entryID), entry.state != .removed else { return [] }
        if entry.path == snapshot.package.containerPath {
            return deduplicateAndSort(validateContainer(snapshot: snapshot))
        }
        if entry.path == snapshot.package.opfPath {
            return deduplicateAndSort(validateOPF(snapshot: snapshot))
        }
        let isUntouched = !snapshot.changedEntryIDs.contains(entryID)
        var diagnostics = validateDocumentEntry(entry, in: snapshot, isUntouched: isUntouched)
        if entry.path == snapshot.package.navPath
            || entry.path == snapshot.package.ncxPath
            || entry.path == snapshot.package.tocSourcePath {
            diagnostics.append(contentsOf: validateTOC(snapshot: snapshot))
        }
        return deduplicateAndSort(diagnostics)
    }

    private static func validateRestrictions(snapshot: WorkspaceSnapshot) -> [EditorDiagnostic] {
        snapshot.baseArchive.inventory.restrictions.map { restriction in
            let severity: DiagnosticSeverity = restriction.blocksEditing ? .error : .warning
            let path: String
            let ruleKey: String
            switch restriction {
            case .digitalSignature(let p):
                path = p
                ruleKey = "digital-signature"
            case .encryption(let p, _):
                path = p
                ruleKey = "encryption"
            case .malformedEncryption(let p, _):
                path = p
                ruleKey = "malformed-encryption"
            case .multiRendition:
                path = snapshot.package.containerPath
                ruleKey = "multi-rendition"
            case .abnormalArchivePath(let p):
                path = p
                ruleKey = "abnormal-archive-path"
            }
            return EditorDiagnostic(
                severity: severity,
                entryID: snapshot.entryID(at: path),
                path: path,
                message: restriction.errorDescription ?? "该 EPUB 存在编辑限制。",
                origin: .restriction,
                ruleKey: ruleKey,
                target: path
            )
        }
    }

    private static func validateContainer(snapshot: WorkspaceSnapshot) -> [EditorDiagnostic] {
        let path = snapshot.package.containerPath
        let entryID = snapshot.entryID(at: path)
        guard let data = try? snapshot.data(at: path) else {
            return [
                EditorDiagnostic(
                    severity: .error,
                    entryID: entryID,
                    path: path,
                    message: "缺少 META-INF/container.xml。",
                    origin: .archive,
                    ruleKey: "missing-container",
                    target: path
                )
            ]
        }
        let xmlErrors = validateXML(data: data, entryID: entryID, path: path, isUntouched: false)
        if !xmlErrors.isEmpty {
            return xmlErrors
        }
        do {
            let rootfiles = try EpubArchiveInventory.parseRootfiles(from: data)
            guard !rootfiles.isEmpty else {
                return [
                    EditorDiagnostic(
                        severity: .error,
                        entryID: entryID,
                        path: path,
                        message: "container.xml 中未声明有效的 OPF rootfile。",
                        origin: .opfStructure,
                        ruleKey: "missing-rootfile",
                        target: path
                    )
                ]
            }
            var diagnostics: [EditorDiagnostic] = []
            for rootfile in rootfiles {
                let resolved = EpubPathResolver.normalizeChecked(rootfile.fullPath)
                if resolved.escapesRoot {
                    diagnostics.append(
                        EditorDiagnostic(
                            severity: .error,
                            entryID: entryID,
                            path: path,
                            message: "rootfile 路径越出归档根目录：\(rootfile.fullPath)",
                            origin: .opfStructure,
                            ruleKey: "rootfile-escapes-root",
                            target: rootfile.fullPath
                        )
                    )
                } else if !snapshot.contains(path: resolved.path) {
                    diagnostics.append(
                        EditorDiagnostic(
                            severity: .error,
                            entryID: entryID,
                            path: path,
                            message: "rootfile 指向的 OPF 文件不存在：\(resolved.path)",
                            origin: .opfStructure,
                            ruleKey: "missing-opf",
                            target: resolved.path
                        )
                    )
                }
            }
            return diagnostics
        } catch {
            return [
                EditorDiagnostic(
                    severity: .error,
                    entryID: entryID,
                    path: path,
                    message: error.localizedDescription,
                    origin: .opfStructure,
                    ruleKey: "invalid-container",
                    target: path
                )
            ]
        }
    }

    private static func validateOPF(snapshot: WorkspaceSnapshot) -> [EditorDiagnostic] {
        let opfPath = snapshot.package.opfPath
        let opfEntryID = snapshot.entryID(at: opfPath)
        guard let opfData = try? snapshot.data(at: opfPath) else {
            return [
                EditorDiagnostic(
                    severity: .error,
                    entryID: opfEntryID,
                    path: opfPath,
                    message: "OPF 文件不存在：\(opfPath)",
                    origin: .opfStructure,
                    ruleKey: "missing-opf",
                    target: opfPath
                )
            ]
        }

        let xmlErrors = validateXML(data: opfData, entryID: opfEntryID, path: opfPath, isUntouched: false)
        if !xmlErrors.isEmpty {
            return xmlErrors
        }

        let audit = OPFAuditParser.audit(data: opfData, opfPath: opfPath)
        let spineIDRefs = Set(audit.itemrefs.compactMap(\.idref))
        let opfWasModified = snapshot.changedPaths.contains(opfPath)
        let hasStructuralRemovalOrRename = snapshot.overlays.values.contains { $0.isDeleted || $0.isRenamed }
        var cachedBaseMissingManifestPaths: Set<String>?
        func baseMissingManifestPaths() -> Set<String> {
            if let cached = cachedBaseMissingManifestPaths { return cached }
            guard let baseOPFData = try? snapshot.baseArchive.data(at: snapshot.baseArchive.inventory.primaryOPFPath) else {
                cachedBaseMissingManifestPaths = []
                return []
            }
            let baseAudit = OPFAuditParser.audit(
                data: baseOPFData,
                opfPath: snapshot.baseArchive.inventory.primaryOPFPath
            )
            var missing = Set<String>()
            for baseItem in baseAudit.items {
                guard let baseHref = baseItem.href, !baseHref.isEmpty else { continue }
                let resolved = EpubPathResolver.resolve(
                    baseHref.trimmingCharacters(in: .whitespacesAndNewlines),
                    relativeTo: snapshot.baseArchive.inventory.primaryOPFPath
                )
                if !resolved.isExternal && !resolved.escapesRoot && !snapshot.baseArchive.contains(resolved.path) {
                    missing.insert(resolved.path)
                }
            }
            cachedBaseMissingManifestPaths = missing
            return missing
        }
        var diagnostics: [EditorDiagnostic] = []

        var seenIDs = Set<String>()
        var seenPaths = Set<String>()
        var validManifestIDs = Set<String>()
        var externalManifestIDs = Set<String>()

        for (index, item) in audit.items.enumerated() {
            guard let id = item.id, !id.isEmpty else {
                diagnostics.append(
                    EditorDiagnostic(
                        severity: .error,
                        entryID: opfEntryID,
                        path: opfPath,
                        line: item.line > 0 ? item.line : nil,
                        column: item.column > 0 ? item.column : nil,
                        message: "manifest <item> 缺少必需的 id 属性。",
                        origin: .manifest,
                        ruleKey: "manifest-missing-id",
                        target: "\(index)"
                    )
                )
                continue
            }
            if !seenIDs.insert(id).inserted {
                diagnostics.append(
                    EditorDiagnostic(
                        severity: .error,
                        entryID: opfEntryID,
                        path: opfPath,
                        line: item.line > 0 ? item.line : nil,
                        column: item.column > 0 ? item.column : nil,
                        message: "manifest 中存在重复的 item id：\(id)",
                        origin: .manifest,
                        ruleKey: "manifest-duplicate-id",
                        target: id
                    )
                )
            } else {
                validManifestIDs.insert(id)
            }

            guard let href = item.href, !href.isEmpty else {
                diagnostics.append(
                    EditorDiagnostic(
                        severity: .error,
                        entryID: opfEntryID,
                        path: opfPath,
                        line: item.line > 0 ? item.line : nil,
                        column: item.column > 0 ? item.column : nil,
                        message: "manifest item（\(id)）缺少必需的 href 属性。",
                        origin: .manifest,
                        ruleKey: "manifest-missing-href",
                        target: id
                    )
                )
                continue
            }

            if item.mediaType == nil || item.mediaType?.isEmpty == true {
                diagnostics.append(
                    EditorDiagnostic(
                        severity: .error,
                        entryID: opfEntryID,
                        path: opfPath,
                        line: item.line > 0 ? item.line : nil,
                        column: item.column > 0 ? item.column : nil,
                        message: "manifest item（\(id)）缺少必需的 media-type 属性。",
                        origin: .manifest,
                        ruleKey: "manifest-missing-media-type",
                        target: id
                    )
                )
            }

            let trimmedHref = href.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved = EpubPathResolver.resolve(trimmedHref, relativeTo: opfPath)
            if resolved.isExternal {
                externalManifestIDs.insert(id)
                continue
            }
            if trimmedHref.hasPrefix("/") {
                diagnostics.append(
                    EditorDiagnostic(
                        severity: .error,
                        entryID: opfEntryID,
                        path: opfPath,
                        line: item.line > 0 ? item.line : nil,
                        column: item.column > 0 ? item.column : nil,
                        message: "manifest item（\(id)）的 href 不能以斜杠开头：\(href)",
                        origin: .manifest,
                        ruleKey: "manifest-leading-slash",
                        target: id
                    )
                )
            }
            if resolved.query != nil {
                diagnostics.append(
                    EditorDiagnostic(
                        severity: .error,
                        entryID: opfEntryID,
                        path: opfPath,
                        line: item.line > 0 ? item.line : nil,
                        column: item.column > 0 ? item.column : nil,
                        message: "manifest item（\(id)）的 href 不能包含查询参数：\(href)",
                        origin: .manifest,
                        ruleKey: "manifest-query-href",
                        target: id
                    )
                )
            }
            if resolved.escapesRoot {
                diagnostics.append(
                    EditorDiagnostic(
                        severity: .error,
                        entryID: opfEntryID,
                        path: opfPath,
                        line: item.line > 0 ? item.line : nil,
                        column: item.column > 0 ? item.column : nil,
                        message: "manifest item（\(id)）路径越出归档根目录：\(href)",
                        origin: .manifest,
                        ruleKey: "manifest-escapes-root",
                        target: id
                    )
                )
            } else if !snapshot.contains(path: resolved.path) {
                let isCriticalManifestItem = spineIDRefs.contains(id)
                    || item.isNav
                    || (audit.spineTocID != nil && id == audit.spineTocID)
                let isNewlyIntroducedMissing: Bool
                if isCriticalManifestItem {
                    isNewlyIntroducedMissing = true
                } else if opfWasModified {
                    isNewlyIntroducedMissing = !baseMissingManifestPaths().contains(resolved.path)
                } else if hasStructuralRemovalOrRename && snapshot.baseArchive.contains(resolved.path) {
                    isNewlyIntroducedMissing = true
                } else {
                    isNewlyIntroducedMissing = false
                }
                diagnostics.append(
                    EditorDiagnostic(
                        severity: isNewlyIntroducedMissing ? .error : .warning,
                        entryID: opfEntryID,
                        path: opfPath,
                        line: item.line > 0 ? item.line : nil,
                        column: item.column > 0 ? item.column : nil,
                        message: "manifest item（\(id)）引用的文件不存在：\(resolved.path)",
                        origin: .manifest,
                        ruleKey: "manifest-missing-file",
                        target: "\(id):\(resolved.path)"
                    )
                )
            } else if !seenPaths.insert(resolved.path).inserted {
                diagnostics.append(
                    EditorDiagnostic(
                        severity: .warning,
                        entryID: opfEntryID,
                        path: opfPath,
                        line: item.line > 0 ? item.line : nil,
                        column: item.column > 0 ? item.column : nil,
                        message: "manifest 中多个 item 指向同一路径：\(resolved.path)",
                        origin: .manifest,
                        ruleKey: "manifest-duplicate-path",
                        target: resolved.path
                    )
                )
            }
        }

        if audit.itemrefs.isEmpty {
            diagnostics.append(
                EditorDiagnostic(
                    severity: .error,
                    entryID: opfEntryID,
                    path: opfPath,
                    line: audit.spineLine,
                    message: "OPF <spine> 中没有任何 <itemref> 章节条目。",
                    origin: .spine,
                    ruleKey: "spine-empty",
                    target: opfPath
                )
            )
        }

        var seenSpineIDRefs = Set<String>()
        for (index, ref) in audit.itemrefs.enumerated() {
            guard let idref = ref.idref, !idref.isEmpty else {
                diagnostics.append(
                    EditorDiagnostic(
                        severity: .error,
                        entryID: opfEntryID,
                        path: opfPath,
                        line: ref.line > 0 ? ref.line : nil,
                        column: ref.column > 0 ? ref.column : nil,
                        message: "spine <itemref> 缺少必需的 idref 属性。",
                        origin: .spine,
                        ruleKey: "spine-missing-idref",
                        target: "\(index)"
                    )
                )
                continue
            }
            if !validManifestIDs.contains(idref) {
                diagnostics.append(
                    EditorDiagnostic(
                        severity: .error,
                        entryID: opfEntryID,
                        path: opfPath,
                        line: ref.line > 0 ? ref.line : nil,
                        column: ref.column > 0 ? ref.column : nil,
                        message: "spine <itemref> 引用了不存在的 manifest id：\(idref)",
                        origin: .spine,
                        ruleKey: "spine-unknown-idref",
                        target: idref
                    )
                )
            } else if externalManifestIDs.contains(idref) {
                diagnostics.append(
                    EditorDiagnostic(
                        severity: .error,
                        entryID: opfEntryID,
                        path: opfPath,
                        line: ref.line > 0 ? ref.line : nil,
                        column: ref.column > 0 ? ref.column : nil,
                        message: "spine <itemref> 不允许引用外部资源：\(idref)",
                        origin: .spine,
                        ruleKey: "spine-external-idref",
                        target: idref
                    )
                )
            }
            if !seenSpineIDRefs.insert(idref).inserted {
                diagnostics.append(
                    EditorDiagnostic(
                        severity: .warning,
                        entryID: opfEntryID,
                        path: opfPath,
                        line: ref.line > 0 ? ref.line : nil,
                        column: ref.column > 0 ? ref.column : nil,
                        message: "spine 中重复引用了同一 idref：\(idref)",
                        origin: .spine,
                        ruleKey: "spine-duplicate-idref",
                        target: idref
                    )
                )
            }
        }

        if let spineToc = audit.spineTocID, !spineToc.isEmpty, !validManifestIDs.contains(spineToc) {
            diagnostics.append(
                EditorDiagnostic(
                    severity: .error,
                    entryID: opfEntryID,
                    path: opfPath,
                    line: audit.spineLine,
                    message: "spine toc 属性引用的 NCX id 不存在：\(spineToc)",
                    origin: .toc,
                    ruleKey: "spine-missing-toc",
                    target: spineToc
                )
            )
        }

        if snapshot.package.version.isEPUB3 && snapshot.package.navPath == nil {
            diagnostics.append(
                EditorDiagnostic(
                    severity: .warning,
                    entryID: opfEntryID,
                    path: opfPath,
                    message: "EPUB 3 缺少带 properties=\"nav\" 的导航文档。",
                    origin: .toc,
                    ruleKey: "epub3-missing-nav",
                    target: opfPath
                )
            )
        }

        return diagnostics
    }

    private static func validateTOC(snapshot: WorkspaceSnapshot) -> [EditorDiagnostic] {
        var diagnostics: [EditorDiagnostic] = []
        let tocSourcePath = snapshot.package.tocSourcePath
            ?? snapshot.package.navPath
            ?? snapshot.package.ncxPath
            ?? snapshot.package.opfPath
        let tocEntryID = snapshot.entryID(at: tocSourcePath)
        let tocWasModified = snapshot.changedPaths.contains(tocSourcePath)
        let hasStructuralRemovalOrRename = snapshot.overlays.values.contains { $0.isDeleted || $0.isRenamed }

        func walk(_ nodes: [EpubPackageTOCNode]) {
            for node in nodes {
                if !node.href.isEmpty {
                    let resolved = EpubPathResolver.resolve(node.href, relativeTo: tocSourcePath)
                    if !resolved.isExternal {
                        if resolved.escapesRoot {
                            let severity: DiagnosticSeverity = tocWasModified ? .error : .warning
                            diagnostics.append(
                                EditorDiagnostic(
                                    severity: severity,
                                    entryID: tocEntryID,
                                    path: tocSourcePath,
                                    message: "目录项「\(node.title)」链接越出归档根目录：\(node.href)",
                                    origin: .toc,
                                    ruleKey: "toc-escapes-root",
                                    target: "\(node.id):\(node.href)"
                                )
                            )
                        } else if !snapshot.contains(path: resolved.path) {
                            let brokenByEdit = tocWasModified
                                || (hasStructuralRemovalOrRename && snapshot.baseArchive.contains(resolved.path))
                            let severity: DiagnosticSeverity = brokenByEdit ? .error : .warning
                            diagnostics.append(
                                EditorDiagnostic(
                                    severity: severity,
                                    entryID: tocEntryID,
                                    path: tocSourcePath,
                                    message: "目录项「\(node.title)」指向不存在的文件：\(resolved.path)",
                                    origin: .toc,
                                    ruleKey: "toc-missing-target",
                                    target: "\(node.id):\(resolved.path)"
                                )
                            )
                        }
                    }
                }
                walk(node.children)
            }
        }

        walk(snapshot.package.toc)
        return diagnostics
    }

    private static func validateDocumentEntry(
        _ entry: WorkspaceEntry,
        in snapshot: WorkspaceSnapshot,
        isUntouched: Bool
    ) -> [EditorDiagnostic] {
        guard let data = try? snapshot.data(for: entry.id) else {
            return [
                EditorDiagnostic(
                    severity: .error,
                    entryID: entry.id,
                    path: entry.path,
                    message: "无法读取条目内容。",
                    origin: .archive,
                    ruleKey: "unreadable-entry",
                    target: entry.path
                )
            ]
        }

        switch entry.kind {
        case .xhtml:
            return validateXHTMLSinglePass(
                data: data,
                entryID: entry.id,
                documentPath: entry.path,
                snapshot: snapshot,
                isUntouched: isUntouched
            )

        case .xml, .ncx, .opf, .svg:
            return validateXML(
                data: data,
                entryID: entry.id,
                path: entry.path,
                isUntouched: isUntouched
            )

        case .css:
            if let doc = try? snapshot.textDocument(for: entry.id) {
                return validateCSSReferences(
                    css: doc.currentText,
                    entry: entry,
                    snapshot: snapshot,
                    isUntouched: isUntouched
                )
            }
            return []

        default:
            return []
        }
    }

    private static func validateXHTMLSinglePass(
        data: Data,
        entryID: EntryID,
        documentPath: String,
        snapshot: WorkspaceSnapshot,
        isUntouched: Bool
    ) -> [EditorDiagnostic] {
        let result = SinglePassXMLValidator.validate(data: data, collectReferences: true)
        if let failure = result.failure {
            let severity: DiagnosticSeverity = isUntouched ? .warning : .error
            let prefix = isUntouched ? "原书已有 XML 语法问题：" : "XML 语法错误："
            return [
                EditorDiagnostic(
                    severity: severity,
                    entryID: entryID,
                    path: documentPath,
                    line: failure.line > 0 ? failure.line : nil,
                    column: failure.column > 0 ? failure.column : nil,
                    message: "\(prefix)\(localizedXMLErrorMessage(code: failure.code))",
                    origin: .xmlSyntax,
                    ruleKey: isUntouched ? "preexisting-xml-\(failure.code)" : "xml-\(failure.code)",
                    target: "\(failure.line):\(failure.column)"
                )
            ]
        }

        var cachedBaselineBrokenRefs: Set<String>?
        func baselineBrokenRefs() -> Set<String> {
            if let cached = cachedBaselineBrokenRefs { return cached }
            guard let originalPath = snapshot.entry(for: entryID)?.originalPath,
                  let baseData = try? snapshot.baseArchive.data(at: originalPath) else {
                cachedBaselineBrokenRefs = []
                return []
            }
            let baseResult = SinglePassXMLValidator.validate(data: baseData, collectReferences: true)
            var broken = Set<String>()
            for baseRef in baseResult.references {
                let baseTrimmed = baseRef.href.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !baseTrimmed.isEmpty, !baseTrimmed.hasPrefix("#") else { continue }
                let baseResolved = EpubPathResolver.resolve(baseTrimmed, relativeTo: originalPath)
                guard !baseResolved.isExternal else { continue }
                if baseResolved.escapesRoot {
                    broken.insert("escape:\(baseTrimmed)")
                } else if !snapshot.baseArchive.contains(baseResolved.path) {
                    broken.insert("missing:\(baseResolved.path)")
                }
            }
            cachedBaselineBrokenRefs = broken
            return broken
        }

        var diagnostics: [EditorDiagnostic] = []
        for ref in result.references {
            let trimmed = ref.href.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let resolved = EpubPathResolver.resolve(trimmed, relativeTo: documentPath)
            guard !resolved.isExternal else { continue }

            if resolved.escapesRoot {
                let severity: DiagnosticSeverity
                if isUntouched {
                    severity = .warning
                } else {
                    severity = baselineBrokenRefs().contains("escape:\(trimmed)") ? .warning : .error
                }
                diagnostics.append(
                    EditorDiagnostic(
                        severity: severity,
                        entryID: entryID,
                        path: documentPath,
                        line: ref.line > 0 ? ref.line : nil,
                        column: ref.column > 0 ? ref.column : nil,
                        message: "内部引用越出归档根目录：\(ref.href)",
                        origin: .resourceReference,
                        ruleKey: "xhtml-ref-escapes-root",
                        target: ref.href
                    )
                )
            } else if !snapshot.contains(path: resolved.path) {
                let severity: DiagnosticSeverity
                if isUntouched {
                    severity = .warning
                } else {
                    severity = baselineBrokenRefs().contains("missing:\(resolved.path)") ? .warning : .error
                }
                diagnostics.append(
                    EditorDiagnostic(
                        severity: severity,
                        entryID: entryID,
                        path: documentPath,
                        line: ref.line > 0 ? ref.line : nil,
                        column: ref.column > 0 ? ref.column : nil,
                        message: "引用的内部资源不存在：\(ref.href)（解析为 \(resolved.path)）",
                        origin: .resourceReference,
                        ruleKey: "xhtml-missing-resource",
                        target: resolved.path
                    )
                )
            }
        }
        return diagnostics
    }

    private static func validateXML(
        data: Data,
        entryID: EntryID?,
        path: String,
        isUntouched: Bool
    ) -> [EditorDiagnostic] {
        let result = SinglePassXMLValidator.validate(data: data, collectReferences: false)
        guard let failure = result.failure else { return [] }
        let severity: DiagnosticSeverity = isUntouched ? .warning : .error
        let prefix = isUntouched ? "原书已有 XML 语法问题：" : "XML 语法错误："
        return [
            EditorDiagnostic(
                severity: severity,
                entryID: entryID,
                path: path,
                line: failure.line > 0 ? failure.line : nil,
                column: failure.column > 0 ? failure.column : nil,
                message: "\(prefix)\(localizedXMLErrorMessage(code: failure.code))",
                origin: .xmlSyntax,
                ruleKey: isUntouched ? "preexisting-xml-\(failure.code)" : "xml-\(failure.code)",
                target: "\(failure.line):\(failure.column)"
            )
        ]
    }

    static func localizedXMLErrorMessage(code: Int) -> String {
        switch code {
        case XMLParser.ErrorCode.emptyDocumentError.rawValue:
            return "文档内容为空"
        case XMLParser.ErrorCode.prematureDocumentEndError.rawValue:
            return "文档意外结束，存在未闭合的标签"
        case XMLParser.ErrorCode.invalidHexCharacterRefError.rawValue,
             XMLParser.ErrorCode.invalidDecimalCharacterRefError.rawValue,
             XMLParser.ErrorCode.invalidCharacterRefError.rawValue:
            return "字符实体引用格式无效"
        case XMLParser.ErrorCode.invalidCharacterError.rawValue:
            return "包含非法的 XML 控制字符"
        case XMLParser.ErrorCode.entityRefAtEOFError.rawValue,
             XMLParser.ErrorCode.entityRefInPrologError.rawValue,
             XMLParser.ErrorCode.entityRefInEpilogError.rawValue,
             XMLParser.ErrorCode.entityRefInDTDError.rawValue,
             22:
            return "存在未转义的 & 符号或实体名缺失（请改写为 &amp;）"
        case 23, 25:
            return "实体引用缺少分号，或存在未转义的 & 符号（请改写为 &amp;）"
        case XMLParser.ErrorCode.undeclaredEntityError.rawValue:
            return "使用了未声明的 XML 实体（请改写为数字实体或 &amp;）"
        case XMLParser.ErrorCode.entityRefLoopError.rawValue:
            return "实体引用存在循环嵌套"
        case XMLParser.ErrorCode.stringNotStartedError.rawValue,
             XMLParser.ErrorCode.stringNotClosedError.rawValue,
             XMLParser.ErrorCode.literalNotStartedError.rawValue,
             XMLParser.ErrorCode.literalNotFinishedError.rawValue:
            return "属性值缺少配对的引号"
        case XMLParser.ErrorCode.lessThanSymbolInAttributeError.rawValue:
            return "属性值中不允许直接出现 < 符号（请改写为 &lt;）"
        case XMLParser.ErrorCode.attributeNotStartedError.rawValue,
             XMLParser.ErrorCode.attributeNotFinishedError.rawValue,
             XMLParser.ErrorCode.attributeHasNoValueError.rawValue:
            return "标签属性格式不完整或缺少属性值"
        case XMLParser.ErrorCode.attributeRedefinedError.rawValue:
            return "同一标签内定义了重复属性"
        case XMLParser.ErrorCode.commentNotFinishedError.rawValue:
            return "XML 注释未闭合（缺少 -->）"
        case XMLParser.ErrorCode.commentContainsDoubleHyphenError.rawValue:
            return "XML 注释内容中不允许出现连续双连字符 --"
        case XMLParser.ErrorCode.doctypeDeclNotFinishedError.rawValue:
            return "DOCTYPE 声明未闭合"
        case XMLParser.ErrorCode.cdataNotFinishedError.rawValue:
            return "CDATA 区块未闭合（缺少 ]]>）"
        case XMLParser.ErrorCode.misplacedXMLDeclarationError.rawValue:
            return "XML 声明必须位于文档最开头"
        case XMLParser.ErrorCode.spaceRequiredError.rawValue,
             XMLParser.ErrorCode.separatorRequiredError.rawValue:
            return "标签属性之间缺少空白分隔"
        case XMLParser.ErrorCode.nameRequiredError.rawValue:
            return "缺少合法的标签名、属性名或实体名（请检查未转义的 & 或 <）"
        case XMLParser.ErrorCode.ltRequiredError.rawValue:
            return "缺少标签起始符号 <"
        case XMLParser.ErrorCode.gtRequiredError.rawValue:
            return "标签缺少闭合符号 >"
        case XMLParser.ErrorCode.ltSlashRequiredError.rawValue:
            return "缺少结束标签起始符号 </"
        case XMLParser.ErrorCode.equalExpectedError.rawValue:
            return "属性名后缺少等号 ="
        case XMLParser.ErrorCode.tagNameMismatchError.rawValue:
            return "开始标签与结束标签名称不匹配"
        case XMLParser.ErrorCode.unfinishedTagError.rawValue:
            return "标签未正确闭合"
        case XMLParser.ErrorCode.notWellBalancedError.rawValue:
            return "标签嵌套结构不平衡"
        case XMLParser.ErrorCode.extraContentError.rawValue:
            return "根元素结束之后存在多余内容"
        default:
            return "XML 语法无效（错误码 \(code)）"
        }
    }

    private static func validateCSSReferences(
        css: String,
        entry: WorkspaceEntry,
        snapshot: WorkspaceSnapshot,
        isUntouched: Bool
    ) -> [EditorDiagnostic] {
        let documentPath = entry.path
        let entryID = entry.id
        let refs = collectCSSReferences(in: css)
        guard !refs.isEmpty else { return [] }

        var cachedBaselineBrokenRefs: Set<String>?
        func baselineBrokenRefs() -> Set<String> {
            if let cached = cachedBaselineBrokenRefs { return cached }
            guard let originalPath = entry.originalPath,
                  let baseData = try? snapshot.baseArchive.data(at: originalPath),
                  let baseDoc = try? TextDocument(data: baseData) else {
                cachedBaselineBrokenRefs = []
                return []
            }
            var broken = Set<String>()
            for baseRef in collectCSSReferences(in: baseDoc.currentText) {
                let resolved = EpubPathResolver.resolve(baseRef.target, relativeTo: originalPath)
                guard !resolved.isExternal else { continue }
                if resolved.escapesRoot {
                    broken.insert("escape:\(baseRef.target)")
                } else if !snapshot.baseArchive.contains(resolved.path) {
                    broken.insert("missing:\(resolved.path)")
                }
            }
            cachedBaselineBrokenRefs = broken
            return broken
        }

        var diagnostics: [EditorDiagnostic] = []
        for ref in refs {
            let resolved = EpubPathResolver.resolve(ref.target, relativeTo: documentPath)
            guard !resolved.isExternal else { continue }

            if resolved.escapesRoot {
                let severity: DiagnosticSeverity
                if isUntouched {
                    severity = .warning
                } else {
                    severity = baselineBrokenRefs().contains("escape:\(ref.target)") ? .warning : .error
                }
                diagnostics.append(
                    EditorDiagnostic(
                        severity: severity,
                        entryID: entryID,
                        path: documentPath,
                        line: ref.line,
                        message: "CSS 引用路径越出归档根目录：\(ref.target)",
                        origin: .resourceReference,
                        ruleKey: "css-ref-escapes-root",
                        target: ref.target
                    )
                )
            } else if !snapshot.contains(path: resolved.path) {
                let severity: DiagnosticSeverity
                if isUntouched {
                    severity = .warning
                } else {
                    severity = baselineBrokenRefs().contains("missing:\(resolved.path)") ? .warning : .error
                }
                diagnostics.append(
                    EditorDiagnostic(
                        severity: severity,
                        entryID: entryID,
                        path: documentPath,
                        line: ref.line,
                        message: "CSS 引用的资源不存在：\(ref.target)（解析为 \(resolved.path)）",
                        origin: .resourceReference,
                        ruleKey: "css-missing-resource",
                        target: resolved.path
                    )
                )
            }
        }

        return diagnostics
    }

    private static func collectCSSReferences(in css: String) -> [(target: String, line: Int)] {
        let stripped = stripCSSCommentsPreservingLines(css)
        let urlPattern = #"url\(\s*(?:"([^"]+)"|'([^']+)'|([^)'"\s]+))\s*\)|@import\s+(?:"([^"]+)"|'([^']+)')"#
        guard let regex = try? NSRegularExpression(pattern: urlPattern, options: [.caseInsensitive]) else {
            return []
        }

        var collected: [(target: String, line: Int)] = []
        let lines = stripped.split(separator: "\n", omittingEmptySubsequences: false)

        for (index, lineSubseq) in lines.enumerated() {
            let lineString = String(lineSubseq)
            let range = NSRange(lineString.startIndex..<lineString.endIndex, in: lineString)
            for match in regex.matches(in: lineString, options: [], range: range) {
                var rawTarget: String?
                for group in 1...5 {
                    let groupRange = match.range(at: group)
                    if groupRange.location != NSNotFound, let swiftRange = Range(groupRange, in: lineString) {
                        rawTarget = String(lineString[swiftRange])
                        break
                    }
                }
                guard let target = rawTarget?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !target.isEmpty,
                      !target.hasPrefix("#") else { continue }
                collected.append((target: target, line: index + 1))
            }
        }
        return collected
    }

    private static func stripCSSCommentsPreservingLines(_ css: String) -> String {
        var result = ""
        result.reserveCapacity(css.count)
        var index = css.startIndex
        var inComment = false
        while index < css.endIndex {
            let next = css.index(after: index)
            if !inComment {
                if css[index] == "/", next < css.endIndex, css[next] == "*" {
                    inComment = true
                    index = css.index(after: next)
                } else {
                    result.append(css[index])
                    index = next
                }
            } else {
                if css[index] == "*", next < css.endIndex, css[next] == "/" {
                    inComment = false
                    index = css.index(after: next)
                } else {
                    if css[index] == "\n" {
                        result.append("\n")
                    }
                    index = next
                }
            }
        }
        return result
    }

    private static func deduplicateAndSort(_ diagnostics: [EditorDiagnostic]) -> [EditorDiagnostic] {
        var seen = Set<String>()
        var unique: [EditorDiagnostic] = []
        for item in diagnostics where seen.insert(item.id).inserted {
            unique.append(item)
        }
        return unique.sorted { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity < rhs.severity }
            if lhs.path != rhs.path { return lhs.path < rhs.path }
            if (lhs.line ?? 0) != (rhs.line ?? 0) { return (lhs.line ?? 0) < (rhs.line ?? 0) }
            return (lhs.column ?? 0) < (rhs.column ?? 0)
        }
    }
}

nonisolated private struct XMLValidationFailure {
    let code: Int
    let line: Int
    let column: Int
}

nonisolated private struct CollectedXMLReference {
    let href: String
    let line: Int
    let column: Int
}

nonisolated private struct SinglePassXMLResult {
    let failure: XMLValidationFailure?
    let references: [CollectedXMLReference]
}

nonisolated private final class SinglePassXMLValidator: NSObject, XMLParserDelegate {
    private let collectReferences: Bool
    private var failure: XMLValidationFailure?
    private var references: [CollectedXMLReference] = []

    private init(collectReferences: Bool) {
        self.collectReferences = collectReferences
    }

    static func validate(data: Data, collectReferences: Bool) -> SinglePassXMLResult {
        let delegate = SinglePassXMLValidator(collectReferences: collectReferences)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        let succeeded = parser.parse()
        if succeeded && delegate.failure == nil {
            return SinglePassXMLResult(failure: nil, references: delegate.references)
        }
        if let failure = delegate.failure {
            return SinglePassXMLResult(failure: failure, references: [])
        }
        if let err = parser.parserError as NSError? {
            return SinglePassXMLResult(
                failure: XMLValidationFailure(
                    code: err.code,
                    line: parser.lineNumber,
                    column: parser.columnNumber
                ),
                references: []
            )
        }
        return SinglePassXMLResult(
            failure: XMLValidationFailure(
                code: -1,
                line: parser.lineNumber,
                column: parser.columnNumber
            ),
            references: []
        )
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard collectReferences, failure == nil else { return }
        let lower = elementName.lowercased()
        let candidateAttributes: [String]
        switch lower {
        case "a", "link", "area":
            candidateAttributes = ["href"]
        case "img", "script", "audio", "video", "source", "iframe", "embed":
            candidateAttributes = ["src", "poster"]
        case "image":
            candidateAttributes = ["href", "xlink:href"]
        case "object":
            candidateAttributes = ["data"]
        default:
            candidateAttributes = []
        }

        for attr in candidateAttributes {
            if let value = attributeDict[attr], !value.isEmpty {
                references.append(
                    CollectedXMLReference(
                        href: value,
                        line: parser.lineNumber,
                        column: parser.columnNumber
                    )
                )
            }
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        if failure == nil {
            let err = parseError as NSError
            failure = XMLValidationFailure(
                code: err.code,
                line: parser.lineNumber,
                column: parser.columnNumber
            )
        }
    }
}

nonisolated private struct OPFAuditResult {
    struct ItemRecord {
        let id: String?
        let href: String?
        let mediaType: String?
        let isNav: Bool
        let line: Int
        let column: Int
    }

    struct ItemRefRecord {
        let idref: String?
        let line: Int
        let column: Int
    }

    var items: [ItemRecord] = []
    var itemrefs: [ItemRefRecord] = []
    var spineLine: Int?
    var spineTocID: String?
}

nonisolated private final class OPFAuditParser: NSObject, XMLParserDelegate {
    private var inManifest = false
    private var inSpine = false
    private var result = OPFAuditResult()

    static func audit(data: Data, opfPath: String) -> OPFAuditResult {
        let delegate = OPFAuditParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        _ = parser.parse()
        return delegate.result
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch elementName {
        case "manifest":
            inManifest = true
        case "spine":
            inSpine = true
            result.spineLine = parser.lineNumber > 0 ? parser.lineNumber : nil
            result.spineTocID = attributeDict["toc"]
        case "item" where inManifest:
            let properties = attributeDict["properties"]?
                .split(whereSeparator: \.isWhitespace)
                .map(String.init) ?? []
            result.items.append(
                OPFAuditResult.ItemRecord(
                    id: attributeDict["id"],
                    href: attributeDict["href"],
                    mediaType: attributeDict["media-type"],
                    isNav: properties.contains("nav"),
                    line: parser.lineNumber,
                    column: parser.columnNumber
                )
            )
        case "itemref" where inSpine:
            result.itemrefs.append(
                OPFAuditResult.ItemRefRecord(
                    idref: attributeDict["idref"],
                    line: parser.lineNumber,
                    column: parser.columnNumber
                )
            )
        default:
            break
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if elementName == "manifest" { inManifest = false }
        if elementName == "spine" { inSpine = false }
    }
}
