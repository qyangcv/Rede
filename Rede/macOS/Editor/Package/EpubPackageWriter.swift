import Foundation

nonisolated struct EpubWriteOptions: Sendable {
    var updateModifiedTimestamp: Bool
    var modifiedDate: Date
    var validateWithReaderParser: Bool

    init(
        updateModifiedTimestamp: Bool = true,
        modifiedDate: Date = .now,
        validateWithReaderParser: Bool = true
    ) {
        self.updateModifiedTimestamp = updateModifiedTimestamp
        self.modifiedDate = modifiedDate
        self.validateWithReaderParser = validateWithReaderParser
    }
}

nonisolated struct EpubWriteResult: Sendable {
    let data: Data
    let digest: String
    let wasRepackaged: Bool
    let updatedModifiedTimestamp: Bool
}

nonisolated enum EpubPackageWriter {
    private static let mimetypePath = "mimetype"
    private static let mimetypeBytes = Data("application/epub+zip".utf8)
    private static let precompressedExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "avif",
        "woff", "woff2", "mp3", "m4a", "mp4", "ogg", "webm", "zip"
    ]

    static func write(
        snapshot: WorkspaceSnapshot,
        options: EpubWriteOptions = EpubWriteOptions()
    ) throws -> EpubWriteResult {
        if !snapshot.hasModifications {
            return EpubWriteResult(
                data: snapshot.baseArchive.data,
                digest: snapshot.baseArchive.digest,
                wasRepackaged: false,
                updatedModifiedTimestamp: false
            )
        }

        if snapshot.baseArchive.inventory.blocksEditing {
            throw EpubArchiveError.editingRestricted(snapshot.baseArchive.inventory.restrictions)
        }

        if let rawIndex = snapshot.baseArchive.rawZipIndex,
           rawIndex.isMultiDisk || rawIndex.hasEncryptedEntries {
            throw EpubArchiveError.writeFailed("不支持分卷或 ZIP 层加密的 EPUB 归档。")
        }

        var assembler = ZipStreamAssembler(estimatedCapacity: snapshot.baseArchive.data.count + 4096)
        try assembler.appendStoredNoExtra(
            path: mimetypePath,
            data: mimetypeBytes,
            modificationDate: options.modifiedDate
        )

        let opfPath = snapshot.package.opfPath
        var updatedModifiedTimestamp = false
        var opfOverrideData: Data?

        if options.updateModifiedTimestamp && snapshot.package.version.isEPUB3 {
            let opfDoc = try snapshot.textDocument(at: opfPath)
            let formattedTimestamp = formatEPUB3Timestamp(options.modifiedDate)
            if let updatedOPFText = updatingModifiedTimestamp(in: opfDoc.currentText, to: formattedTimestamp) {
                opfOverrideData = opfDoc.updatingText(updatedOPFText).serializedData()
                updatedModifiedTimestamp = true
            }
        }

        let activePaths = snapshot.allActivePaths()
        for path in activePaths {
            if path == mimetypePath {
                continue
            }

            if path == opfPath, let opfOverrideData {
                try assembler.appendEntry(
                    path: path,
                    uncompressedData: opfOverrideData,
                    compress: shouldCompress(path: path, snapshot: snapshot),
                    modificationDate: options.modifiedDate
                )
                continue
            }

            if snapshot.baseArchive.supportsRawPassthrough,
               let id = snapshot.entryID(at: path),
               let entry = snapshot.entry(for: id),
               let originalPath = entry.originalPath,
               canPassthroughUntouchedPayload(id: id, snapshot: snapshot),
               let rawEntry = snapshot.baseArchive.rawZipEntry(at: originalPath),
               rawEntry.isSupportedForPassthrough {
                try assembler.appendRawEntry(
                    path: path,
                    rawEntry: rawEntry,
                    sourceData: snapshot.baseArchive.data
                )
                continue
            }

            let entryData = try snapshot.data(at: path)
            try assembler.appendEntry(
                path: path,
                uncompressedData: entryData,
                compress: shouldCompress(path: path, snapshot: snapshot),
                modificationDate: options.modifiedDate
            )
        }

        let outputData = assembler.finalize()
        try verifyMimetypeHeader(outputData)

        if options.validateWithReaderParser {
            do {
                let epub = try parseEpub(outputData)
                let declaredSpine = snapshot.package.spineManifestItems()
                guard epub.model.spine.count == declaredSpine.count else {
                    throw EpubArchiveError.validationFailed("阅读器解析后的章节数量与 OPF spine 不一致。")
                }
                for (readerItem, declaredItem) in zip(epub.model.spine, declaredSpine) {
                    guard readerItem.path == declaredItem.path,
                          readerItem.mediaType == declaredItem.mediaType,
                          epub.fetcher.contains(readerItem.path) else {
                        throw EpubArchiveError.validationFailed("阅读器 spine 章节校验不一致：\(declaredItem.path)")
                    }
                    if snapshot.changedPaths.contains(readerItem.path) {
                        _ = try epub.fetcher.data(at: readerItem.path)
                    }
                }
            } catch let archiveError as EpubArchiveError {
                throw archiveError
            } catch {
                throw EpubArchiveError.validationFailed("阅读器解析校验未通过：\(error.localizedDescription)")
            }
        }

        return EpubWriteResult(
            data: outputData,
            digest: BaseArchive.sha256Hex(outputData),
            wasRepackaged: true,
            updatedModifiedTimestamp: updatedModifiedTimestamp
        )
    }

    private static func canPassthroughUntouchedPayload(id: EntryID, snapshot: WorkspaceSnapshot) -> Bool {
        guard let overlay = snapshot.overlays[id] else {
            return true
        }
        guard let originalPath = overlay.originalPath else {
            return false
        }
        switch overlay.payload {
        case .text(let doc):
            return !doc.isModified
        case .binary(let bytes):
            guard let baseBytes = try? snapshot.baseArchive.data(at: originalPath) else {
                return false
            }
            return bytes == baseBytes
        case .deleted:
            return false
        }
    }

    private static func shouldCompress(path: String, snapshot: WorkspaceSnapshot) -> Bool {
        if let entry = snapshot.entry(at: path),
           let originalPath = entry.originalPath,
           let baseRecord = snapshot.baseArchive.entry(at: originalPath) {
            return baseRecord.isCompressed
        }
        let ext = EpubPathResolver.fileExtension(of: path)
        return !precompressedExtensions.contains(ext)
    }

    private static func verifyMimetypeHeader(_ data: Data) throws {
        let expectedPrefixCount = 30 + mimetypePath.utf8.count + mimetypeBytes.count
        guard data.count >= expectedPrefixCount else {
            throw EpubArchiveError.validationFailed("归档头部长度无效。")
        }
        let base = data.startIndex
        let signatureMatch = data[base] == 0x50
            && data[base + 1] == 0x4B
            && data[base + 2] == 0x03
            && data[base + 3] == 0x04
        let compressionMethod = UInt16(data[base + 8]) | (UInt16(data[base + 9]) << 8)
        let nameLength = Int(UInt16(data[base + 26]) | (UInt16(data[base + 27]) << 8))
        let extraLength = Int(UInt16(data[base + 28]) | (UInt16(data[base + 29]) << 8))
        guard signatureMatch, compressionMethod == 0, nameLength == mimetypePath.utf8.count, extraLength == 0 else {
            throw EpubArchiveError.validationFailed("mimetype 条目不符合 OCF 无压缩无扩展字段规范。")
        }
        let nameStart = base + 30
        let nameEnd = nameStart + nameLength
        let payloadEnd = nameEnd + mimetypeBytes.count
        let nameData = data.subdata(in: nameStart..<nameEnd)
        let payloadData = data.subdata(in: nameEnd..<payloadEnd)
        guard nameData == Data(mimetypePath.utf8), payloadData == mimetypeBytes else {
            throw EpubArchiveError.validationFailed("mimetype 首条目内容校验失败。")
        }
    }

    static func formatEPUB3Timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    static func updatingModifiedTimestamp(in opfText: String, to timestamp: String) -> String? {
        var index = opfText.startIndex
        var inMetadata = false
        var metadataPrefix = ""
        var metadataCloseStart: String.Index?
        var openModifiedValueStart: String.Index?
        var openModifiedTagName: String?

        while index < opfText.endIndex {
            if opfText[index] != "<" {
                index = opfText.index(after: index)
                continue
            }

            if opfText[index...].hasPrefix("<!--") {
                if let endRange = opfText.range(of: "-->", range: opfText.index(index, offsetBy: 4)..<opfText.endIndex) {
                    index = endRange.upperBound
                    continue
                }
                return nil
            }

            if opfText[index...].hasPrefix("<![CDATA[") {
                if let endRange = opfText.range(of: "]]>", range: opfText.index(index, offsetBy: 9)..<opfText.endIndex) {
                    index = endRange.upperBound
                    continue
                }
                return nil
            }

            if opfText[index...].hasPrefix("<?") {
                if let endRange = opfText.range(of: "?>", range: opfText.index(index, offsetBy: 2)..<opfText.endIndex) {
                    index = endRange.upperBound
                    continue
                }
                return nil
            }

            if opfText[index...].hasPrefix("<!") {
                guard let tagEnd = findTagEnd(in: opfText, from: opfText.index(index, offsetBy: 2)) else {
                    return nil
                }
                index = opfText.index(after: tagEnd)
                continue
            }

            guard let tagEnd = findTagEnd(in: opfText, from: opfText.index(after: index)) else {
                return nil
            }

            let tagContent = String(opfText[opfText.index(after: index)..<tagEnd])
            let trimmed = tagContent.trimmingCharacters(in: .whitespacesAndNewlines)

            if trimmed.hasPrefix("/") {
                let closingName = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                if let valueStart = openModifiedValueStart, let openName = openModifiedTagName, closingName == openName {
                    var result = opfText
                    result.replaceSubrange(valueStart..<index, with: timestamp)
                    return result
                }
                if inMetadata && localXMLName(of: closingName) == "metadata" {
                    metadataCloseStart = index
                    inMetadata = false
                    break
                }
            } else {
                let isSelfClosing = trimmed.hasSuffix("/")
                let body = isSelfClosing ? String(trimmed.dropLast()) : trimmed
                let (rawName, attrSlice) = splitTagNameAndAttributes(body)
                let localName = localXMLName(of: rawName)

                if !inMetadata && localName == "metadata" && !isSelfClosing {
                    inMetadata = true
                    metadataPrefix = xmlNamespacePrefix(of: rawName)
                } else if inMetadata && openModifiedValueStart == nil && localName == "meta" && !isSelfClosing {
                    let attrs = parseXMLTagAttributes(attrSlice)
                    if attrs["property"]?.trimmingCharacters(in: .whitespacesAndNewlines) == "dcterms:modified"
                        && attrs["refines"] == nil {
                        openModifiedValueStart = opfText.index(after: tagEnd)
                        openModifiedTagName = rawName
                    }
                }
            }

            index = opfText.index(after: tagEnd)
        }

        if let closeStart = metadataCloseStart {
            var result = opfText
            let metaTag = "\(metadataPrefix)meta"
            let insertion = "    <\(metaTag) property=\"dcterms:modified\">\(timestamp)</\(metaTag)>\n  "
            result.insert(contentsOf: insertion, at: closeStart)
            return result
        }

        return nil
    }

    private static func findTagEnd(in text: String, from start: String.Index) -> String.Index? {
        var idx = start
        var activeQuote: Character?
        while idx < text.endIndex {
            let ch = text[idx]
            if let quote = activeQuote {
                if ch == quote {
                    activeQuote = nil
                }
            } else if ch == "\"" || ch == "'" {
                activeQuote = ch
            } else if ch == ">" {
                return idx
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    private static func splitTagNameAndAttributes(_ body: String) -> (name: String, attributes: Substring) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if let spaceIdx = trimmed.firstIndex(where: \.isWhitespace) {
            return (String(trimmed[..<spaceIdx]), trimmed[spaceIdx...])
        }
        return (trimmed, "")
    }

    private static func localXMLName(of qualifiedName: String) -> String {
        if let colon = qualifiedName.lastIndex(of: ":") {
            return String(qualifiedName[qualifiedName.index(after: colon)...])
        }
        return qualifiedName
    }

    private static func xmlNamespacePrefix(of qualifiedName: String) -> String {
        if let colon = qualifiedName.lastIndex(of: ":") {
            return String(qualifiedName[...colon])
        }
        return ""
    }

    private static func parseXMLTagAttributes(_ source: Substring) -> [String: String] {
        var attributes: [String: String] = [:]
        var idx = source.startIndex

        while idx < source.endIndex {
            while idx < source.endIndex && source[idx].isWhitespace {
                idx = source.index(after: idx)
            }
            let nameStart = idx
            while idx < source.endIndex && !source[idx].isWhitespace && source[idx] != "=" {
                idx = source.index(after: idx)
            }
            guard nameStart < idx else { break }
            let attrName = String(source[nameStart..<idx])

            while idx < source.endIndex && source[idx].isWhitespace {
                idx = source.index(after: idx)
            }
            guard idx < source.endIndex, source[idx] == "=" else { continue }
            idx = source.index(after: idx)

            while idx < source.endIndex && source[idx].isWhitespace {
                idx = source.index(after: idx)
            }
            guard idx < source.endIndex else { break }
            let quote = source[idx]
            guard quote == "\"" || quote == "'" else { break }
            idx = source.index(after: idx)
            let valueStart = idx
            while idx < source.endIndex && source[idx] != quote {
                idx = source.index(after: idx)
            }
            guard idx < source.endIndex else { break }
            let attrValue = String(source[valueStart..<idx])
            attributes[attrName] = attrValue
            idx = source.index(after: idx)
        }

        return attributes
    }
}
