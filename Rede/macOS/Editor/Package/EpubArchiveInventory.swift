import CryptoKit
import Foundation
import os
import ZIPFoundation

nonisolated enum EpubRestriction: Hashable, Sendable, LocalizedError {
    case digitalSignature(path: String)
    case encryption(path: String, encryptedEntries: [String])
    case malformedEncryption(path: String, detail: String)
    case multiRendition(rootfilePaths: [String])
    case abnormalArchivePath(path: String)

    var blocksEditing: Bool {
        switch self {
        case .digitalSignature, .malformedEncryption, .multiRendition, .abnormalArchivePath:
            return true
        case .encryption:
            return false
        }
    }

    var restrictedEntryPaths: Set<String> {
        switch self {
        case .digitalSignature(let path):
            return [path]
        case .encryption(let path, let encryptedEntries):
            return Set(encryptedEntries + [path])
        case .malformedEncryption(let path, _):
            return [path]
        case .multiRendition:
            return []
        case .abnormalArchivePath(let path):
            return [path]
        }
    }

    var errorDescription: String? {
        switch self {
        case .digitalSignature(let path):
            return "该 EPUB 包含数字签名（\(path)），原地修改会破坏签名有效性。"
        case .encryption(let path, let encryptedEntries):
            return "该 EPUB 包含加密或混淆资源声明（\(path)，涉及 \(encryptedEntries.count) 个条目），受加密条目不可直接编辑。"
        case .malformedEncryption(let path, let detail):
            return "该 EPUB 的加密声明文件（\(path)）无法解析：\(detail)，已禁止原地编辑。"
        case .multiRendition(let rootfilePaths):
            return "该 EPUB 包含多个渲染包（\(rootfilePaths.count) 个 rootfile），当前仅支持单渲染包编辑。"
        case .abnormalArchivePath(let path):
            return "该 EPUB 包含异常归档路径（\(path)），已禁止原地覆盖。"
        }
    }
}

nonisolated struct ArchiveEntryRecord: Equatable, Hashable, Sendable {
    let path: String
    let compressedSize: UInt64
    let uncompressedSize: UInt64
    let crc32: UInt32
    let isCompressed: Bool
    let isDirectory: Bool
    let orderIndex: Int
}

nonisolated struct ContainerRootfile: Equatable, Hashable, Sendable {
    let fullPath: String
    let mediaType: String
}

nonisolated enum EpubArchiveError: LocalizedError, Sendable {
    case unreadableArchive
    case missingContainer
    case invalidContainerXML(String)
    case missingRootfile
    case missingOPF(String)
    case invalidOPF(String)
    case entryNotFound(String)
    case editingRestricted([EpubRestriction])
    case writeFailed(String)
    case validationFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadableArchive:
            return "无法读取 EPUB 归档文件。"
        case .missingContainer:
            return "缺少 META-INF/container.xml。"
        case .invalidContainerXML(let detail):
            return "META-INF/container.xml 解析失败：\(detail)"
        case .missingRootfile:
            return "container.xml 中未声明有效的 OPF rootfile。"
        case .missingOPF(let path):
            return "归档中不存在 OPF 文件：\(path)"
        case .invalidOPF(let detail):
            return "OPF 文件解析失败：\(detail)"
        case .entryNotFound(let path):
            return "归档中不存在条目：\(path)"
        case .editingRestricted(let restrictions):
            return restrictions.compactMap(\.errorDescription).joined(separator: " ")
        case .writeFailed(let detail):
            return "EPUB 打包失败：\(detail)"
        case .validationFailed(let detail):
            return "EPUB 校验失败：\(detail)"
        }
    }
}

nonisolated struct EpubArchiveInventory: Equatable, Sendable {
    static let containerPath = "META-INF/container.xml"
    static let signaturesPath = "META-INF/signatures.xml"
    static let encryptionPath = "META-INF/encryption.xml"

    let entries: [ArchiveEntryRecord]
    let entriesByPath: [String: ArchiveEntryRecord]
    let directoryPaths: [String]
    let containerPath: String
    let rootfiles: [ContainerRootfile]
    let primaryOPFPath: String
    let metaInfPaths: [String]
    let restrictions: [EpubRestriction]

    var hasRestrictions: Bool { !restrictions.isEmpty }

    var hasDigitalSignature: Bool {
        restrictions.contains {
            if case .digitalSignature = $0 { return true }
            return false
        }
    }

    var hasEncryption: Bool {
        restrictions.contains {
            switch $0 {
            case .encryption, .malformedEncryption:
                return true
            default:
                return false
            }
        }
    }

    var isMultiRendition: Bool {
        restrictions.contains {
            if case .multiRendition = $0 { return true }
            return false
        }
    }

    var blocksEditing: Bool {
        restrictions.contains(where: \.blocksEditing)
    }

    var encryptedEntryPaths: Set<String> {
        var result = Set<String>()
        for restriction in restrictions {
            if case .encryption(_, let paths) = restriction {
                result.formUnion(paths)
            }
        }
        return result
    }

    var restrictedEntryPaths: Set<String> {
        var result = Set<String>()
        for restriction in restrictions {
            result.formUnion(restriction.restrictedEntryPaths)
        }
        return result
    }

    static func parseRootfiles(from containerData: Data) throws -> [ContainerRootfile] {
        try ContainerXMLParser.parse(data: containerData)
    }

    static func inspect(archive: Archive) throws -> (inventory: EpubArchiveInventory, zipEntriesByPath: [String: Entry]) {
        var fileRecords: [ArchiveEntryRecord] = []
        var entriesByPath: [String: ArchiveEntryRecord] = [:]
        var zipEntriesByPath: [String: Entry] = [:]
        var directoryPaths: [String] = []
        var metaInfPaths: [String] = []
        var restrictions: [EpubRestriction] = []
        var seenNormalizedPaths = Set<String>()
        var orderIndex = 0

        for entry in archive {
            let path = entry.path
            if entry.type == .directory {
                directoryPaths.append(path)
                continue
            }

            let record = ArchiveEntryRecord(
                path: path,
                compressedSize: entry.compressedSize,
                uncompressedSize: entry.uncompressedSize,
                crc32: entry.checksum,
                isCompressed: entry.isCompressed,
                isDirectory: false,
                orderIndex: orderIndex
            )
            orderIndex += 1
            fileRecords.append(record)

            if !EpubPathResolver.isSafeArchivePath(path) {
                restrictions.append(.abnormalArchivePath(path: path))
            } else {
                let normalized = EpubPathResolver.normalize(path)
                if !seenNormalizedPaths.insert(normalized).inserted {
                    restrictions.append(.abnormalArchivePath(path: path))
                }
            }

            if entriesByPath[path] == nil {
                entriesByPath[path] = record
                zipEntriesByPath[path] = entry
            }
            if path.hasPrefix("META-INF/") {
                metaInfPaths.append(path)
            }
        }

        guard let containerEntry = zipEntriesByPath[containerPath] else {
            throw EpubArchiveError.missingContainer
        }
        let containerData = try extract(entry: containerEntry, from: archive)
        let rootfiles = try ContainerXMLParser.parse(data: containerData)
        guard let primaryRootfile = rootfiles.first else {
            throw EpubArchiveError.missingRootfile
        }

        let primaryOPFPath = EpubPathResolver.normalize(primaryRootfile.fullPath)
        guard entriesByPath[primaryOPFPath] != nil else {
            throw EpubArchiveError.missingOPF(primaryOPFPath)
        }

        if rootfiles.count > 1 {
            restrictions.append(.multiRendition(rootfilePaths: rootfiles.map(\.fullPath)))
        }

        if entriesByPath[signaturesPath] != nil {
            restrictions.append(.digitalSignature(path: signaturesPath))
        }

        if let encryptionEntry = zipEntriesByPath[encryptionPath] {
            let encryptionData = try extract(entry: encryptionEntry, from: archive)
            do {
                let encryptedEntries = try EncryptionXMLParser.parseEncryptedURIs(data: encryptionData)
                restrictions.append(.encryption(path: encryptionPath, encryptedEntries: encryptedEntries))
            } catch {
                restrictions.append(.malformedEncryption(path: encryptionPath, detail: error.localizedDescription))
            }
        }

        let inventory = EpubArchiveInventory(
            entries: fileRecords,
            entriesByPath: entriesByPath,
            directoryPaths: directoryPaths,
            containerPath: containerPath,
            rootfiles: rootfiles,
            primaryOPFPath: primaryOPFPath,
            metaInfPaths: metaInfPaths,
            restrictions: restrictions
        )
        return (inventory, zipEntriesByPath)
    }

    fileprivate static func extract(entry: Entry, from archive: Archive) throws -> Data {
        var result = Data()
        result.reserveCapacity(Int(min(entry.uncompressedSize, 4 * 1024 * 1024)))
        _ = try archive.extract(entry) { chunk in
            result.append(chunk)
        }
        return result
    }
}

nonisolated final class BaseArchive: @unchecked Sendable {
    private struct ArchiveState {
        let archive: Archive
        let zipEntriesByPath: [String: Entry]
    }

    let data: Data
    let digest: String
    let inventory: EpubArchiveInventory
    let rawZipIndex: ZipArchiveIndex?
    let supportsRawPassthrough: Bool
    private let archiveLock: OSAllocatedUnfairLock<ArchiveState>

    init(data: Data, precomputedDigest: String? = nil) throws {
        let archive: Archive
        do {
            archive = try Archive(data: data, accessMode: .read)
        } catch {
            throw EpubArchiveError.unreadableArchive
        }
        let inspected = try EpubArchiveInventory.inspect(archive: archive)
        let rawZipIndex = try? ZipArchiveIndex.parse(from: data)
        self.data = data
        self.digest = precomputedDigest ?? Self.sha256Hex(data)
        self.inventory = inspected.inventory
        self.rawZipIndex = rawZipIndex
        self.supportsRawPassthrough = rawZipIndex.map {
            Self.verifyRawPassthroughCompatibility(
                inventory: inspected.inventory,
                rawZipIndex: $0
            )
        } ?? false
        self.archiveLock = OSAllocatedUnfairLock(
            uncheckedState: ArchiveState(
                archive: archive,
                zipEntriesByPath: inspected.zipEntriesByPath
            )
        )
    }

    private static func verifyRawPassthroughCompatibility(
        inventory: EpubArchiveInventory,
        rawZipIndex: ZipArchiveIndex
    ) -> Bool {
        guard !rawZipIndex.isMultiDisk, !rawZipIndex.hasEncryptedEntries else {
            return false
        }
        for (path, record) in inventory.entriesByPath {
            guard let raw = rawZipIndex.entriesByPath[path],
                  raw.crc32 == record.crc32,
                  raw.compressedSize == record.compressedSize,
                  raw.uncompressedSize == record.uncompressedSize else {
                return false
            }
        }
        return true
    }

    func contains(_ path: String) -> Bool {
        inventory.entriesByPath[path] != nil
    }

    func entry(at path: String) -> ArchiveEntryRecord? {
        inventory.entriesByPath[path]
    }

    func rawZipEntry(at path: String) -> ZipRawEntry? {
        rawZipIndex?.entriesByPath[path]
    }

    func data(at path: String) throws -> Data {
        try archiveLock.withLockUnchecked { state in
            guard let entry = state.zipEntriesByPath[path] else {
                throw EpubArchiveError.entryNotFound(path)
            }
            return try EpubArchiveInventory.extract(entry: entry, from: state.archive)
        }
    }

    static func sha256Hex(_ data: Data) -> String {
        let hash = SHA256.hash(data: data)
        return hash.map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated private final class ContainerXMLParser: NSObject, XMLParserDelegate {
    private var rootfiles: [ContainerRootfile] = []
    private var parseErrorMessage: String?

    static func parse(data: Data) throws -> [ContainerRootfile] {
        let delegate = ContainerXMLParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), delegate.parseErrorMessage == nil else {
            let detail = delegate.parseErrorMessage ?? parser.parserError?.localizedDescription ?? "未知 XML 错误"
            throw EpubArchiveError.invalidContainerXML(detail)
        }
        return delegate.rootfiles
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard elementName == "rootfile" else { return }
        guard let fullPath = attributeDict["full-path"], !fullPath.isEmpty else { return }
        let mediaType = attributeDict["media-type"] ?? "application/oebps-package+xml"
        rootfiles.append(ContainerRootfile(fullPath: fullPath, mediaType: mediaType))
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        if parseErrorMessage == nil {
            parseErrorMessage = parseError.localizedDescription
        }
    }
}

nonisolated private final class EncryptionXMLParser: NSObject, XMLParserDelegate {
    private var uris: [String] = []
    private var parseErrorMessage: String?

    static func parseEncryptedURIs(data: Data) throws -> [String] {
        let delegate = EncryptionXMLParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), delegate.parseErrorMessage == nil else {
            let detail = delegate.parseErrorMessage ?? parser.parserError?.localizedDescription ?? "未知 XML 错误"
            throw EpubArchiveError.validationFailed(detail)
        }
        return delegate.uris
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard elementName == "CipherReference" else { return }
        if let uri = attributeDict["URI"], !uri.isEmpty {
            let decoded = EpubPathResolver.decodePercent(uri)
            uris.append(EpubPathResolver.normalize(decoded))
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        if parseErrorMessage == nil {
            parseErrorMessage = parseError.localizedDescription
        }
    }
}
