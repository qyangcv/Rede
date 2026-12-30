import CoreFoundation
import Foundation
import zlib

nonisolated struct ZipRawEntry: Equatable, Sendable {
    let path: String
    let compressionMethod: UInt16
    let flags: UInt16
    let modTime: UInt16
    let modDate: UInt16
    let crc32: UInt32
    let compressedSize: UInt64
    let uncompressedSize: UInt64
    let externalAttributes: UInt32
    let payloadOffset: Int
    let payloadLength: Int
    let isLocalHeaderConsistent: Bool

    var isEncrypted: Bool {
        (flags & 0x0001) != 0
    }

    var isSupportedForPassthrough: Bool {
        !isEncrypted
            && isLocalHeaderConsistent
            && (compressionMethod == 0 || compressionMethod == 8)
    }

    var payloadRange: Range<Int> {
        payloadOffset..<(payloadOffset + payloadLength)
    }
}

nonisolated struct ZipArchiveIndex: Sendable {
    let entriesByPath: [String: ZipRawEntry]
    let isMultiDisk: Bool
    let hasEncryptedEntries: Bool

    static func parse(from data: Data) throws -> ZipArchiveIndex {
        let count = data.count
        guard count >= 22 else {
            throw EpubArchiveError.unreadableArchive
        }

        return try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                throw EpubArchiveError.unreadableArchive
            }

            func readUInt16(_ offset: Int) -> UInt16 {
                UInt16(base[offset]) | (UInt16(base[offset + 1]) << 8)
            }

            func readUInt32(_ offset: Int) -> UInt32 {
                UInt32(base[offset])
                    | (UInt32(base[offset + 1]) << 8)
                    | (UInt32(base[offset + 2]) << 16)
                    | (UInt32(base[offset + 3]) << 24)
            }

            func readUInt64(_ offset: Int) -> UInt64 {
                UInt64(readUInt32(offset)) | (UInt64(readUInt32(offset + 4)) << 32)
            }

            let cp437Encoding = String.Encoding(
                rawValue: CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)
                )
            )

            struct ResolvedEOCD {
                let totalEntries: UInt64
                let cdSize: UInt64
                let cdOffset: UInt64
                let isMultiDisk: Bool
            }

            func resolveEOCD(at eocd: Int, requireExactEOF: Bool) -> ResolvedEOCD? {
                guard eocd >= 0, eocd + 22 <= count else { return nil }
                guard readUInt32(eocd) == 0x0605_4B50 else { return nil }
                let commentLen = Int(readUInt16(eocd + 20))
                if requireExactEOF {
                    guard eocd + 22 + commentLen == count else { return nil }
                } else {
                    guard eocd + 22 + commentLen <= count else { return nil }
                }

                let diskNumber16 = readUInt16(eocd + 4)
                let cdStartDisk16 = readUInt16(eocd + 6)
                var totalEntries = UInt64(readUInt16(eocd + 10))
                var cdSize = UInt64(readUInt32(eocd + 12))
                var cdOffset = UInt64(readUInt32(eocd + 16))
                var isMultiDisk = (diskNumber16 != 0 && diskNumber16 != 0xFFFF)
                    || (cdStartDisk16 != 0 && cdStartDisk16 != 0xFFFF)
                var cdUpperBound = UInt64(eocd)

                if eocd >= 20 && readUInt32(eocd - 20) == 0x0706_4B50 {
                    let locator = eocd - 20
                    let zip64Disk = readUInt32(locator + 4)
                    let zip64EOCDOffset = readUInt64(locator + 8)
                    let totalDisks = readUInt32(locator + 16)
                    if zip64Disk != 0 || totalDisks > 1 {
                        isMultiDisk = true
                    }
                    guard zip64EOCDOffset <= UInt64(locator),
                          UInt64(locator) - zip64EOCDOffset >= 56 else {
                        return nil
                    }
                    let z64 = Int(zip64EOCDOffset)
                    guard readUInt32(z64) == 0x0606_4B50 else {
                        return nil
                    }
                    let z64Disk = readUInt32(z64 + 16)
                    let z64CDDisk = readUInt32(z64 + 20)
                    if z64Disk != 0 || z64CDDisk != 0 {
                        isMultiDisk = true
                    }
                    totalEntries = readUInt64(z64 + 32)
                    cdSize = readUInt64(z64 + 40)
                    cdOffset = readUInt64(z64 + 48)
                    cdUpperBound = zip64EOCDOffset
                }

                guard cdOffset <= cdUpperBound,
                      cdSize <= cdUpperBound - cdOffset else {
                    return nil
                }
                if totalEntries > 0 || cdSize > 0 {
                    guard cdSize >= 46,
                          readUInt32(Int(cdOffset)) == 0x0201_4B50 else {
                        return nil
                    }
                }
                return ResolvedEOCD(
                    totalEntries: totalEntries,
                    cdSize: cdSize,
                    cdOffset: cdOffset,
                    isMultiDisk: isMultiDisk
                )
            }

            func parseCentralDirectory(_ eocdInfo: ResolvedEOCD) -> ZipArchiveIndex? {
                var entriesByPath: [String: ZipRawEntry] = [:]
                entriesByPath.reserveCapacity(Int(min(eocdInfo.totalEntries, 100_000)))
                var hasEncryptedEntries = false
                var parsedCount: UInt64 = 0

                var cursor = Int(eocdInfo.cdOffset)
                let cdEnd = cursor + Int(eocdInfo.cdSize)

                while cursor + 46 <= cdEnd {
                    guard readUInt32(cursor) == 0x0201_4B50 else {
                        return nil
                    }

                    let flags = readUInt16(cursor + 8)
                    let method = readUInt16(cursor + 10)
                    let modTime = readUInt16(cursor + 12)
                    let modDate = readUInt16(cursor + 14)
                    let crc = readUInt32(cursor + 16)
                    let comp32 = readUInt32(cursor + 20)
                    let uncomp32 = readUInt32(cursor + 24)
                    let nameLen = Int(readUInt16(cursor + 28))
                    let extraLen = Int(readUInt16(cursor + 30))
                    let commentLen = Int(readUInt16(cursor + 32))
                    let externalAttrs = readUInt32(cursor + 38)
                    let localOffset32 = readUInt32(cursor + 42)

                    let nameStart = cursor + 46
                    let extraStart = nameStart + nameLen
                    let nextCursor = extraStart + extraLen + commentLen
                    guard nextCursor <= cdEnd else {
                        return nil
                    }

                    let nameBytes = Data(bytes: base + nameStart, count: nameLen)
                    let isUTF8 = (flags & 0x0800) != 0
                    let path = String(data: nameBytes, encoding: isUTF8 ? .utf8 : cp437Encoding)
                        ?? String(decoding: nameBytes, as: UTF8.self)

                    var uncompressedSize = UInt64(uncomp32)
                    var compressedSize = UInt64(comp32)
                    var localHeaderOffset = UInt64(localOffset32)

                    if uncomp32 == 0xFFFF_FFFF || comp32 == 0xFFFF_FFFF || localOffset32 == 0xFFFF_FFFF {
                        var extraCursor = extraStart
                        let extraEnd = extraStart + extraLen
                        while extraCursor + 4 <= extraEnd {
                            let headerID = readUInt16(extraCursor)
                            let fieldSize = Int(readUInt16(extraCursor + 2))
                            let fieldStart = extraCursor + 4
                            let fieldEnd = fieldStart + fieldSize
                            guard fieldEnd <= extraEnd else { break }
                            if headerID == 0x0001 {
                                var fieldPos = fieldStart
                                if uncomp32 == 0xFFFF_FFFF, fieldPos + 8 <= fieldEnd {
                                    uncompressedSize = readUInt64(fieldPos)
                                    fieldPos += 8
                                }
                                if comp32 == 0xFFFF_FFFF, fieldPos + 8 <= fieldEnd {
                                    compressedSize = readUInt64(fieldPos)
                                    fieldPos += 8
                                }
                                if localOffset32 == 0xFFFF_FFFF, fieldPos + 8 <= fieldEnd {
                                    localHeaderOffset = readUInt64(fieldPos)
                                    fieldPos += 8
                                }
                                break
                            }
                            extraCursor = fieldEnd
                        }
                    }

                    if (flags & 0x0001) != 0 {
                        hasEncryptedEntries = true
                    }

                    guard localHeaderOffset <= UInt64(count - 30) else {
                        return nil
                    }
                    let lfh = Int(localHeaderOffset)
                    guard readUInt32(lfh) == 0x0403_4B50 else {
                        return nil
                    }

                    let lfhFlags = readUInt16(lfh + 6)
                    let lfhMethod = readUInt16(lfh + 8)
                    let lfhCRC = readUInt32(lfh + 14)
                    let lfhComp32 = readUInt32(lfh + 18)
                    let lfhUncomp32 = readUInt32(lfh + 22)
                    let lfhNameLen = Int(readUInt16(lfh + 26))
                    let lfhExtraLen = Int(readUInt16(lfh + 28))
                    let lfhExtraStart = lfh + 30 + lfhNameLen
                    let payloadStart = UInt64(lfh) + 30 + UInt64(lfhNameLen) + UInt64(lfhExtraLen)
                    guard payloadStart <= UInt64(count),
                          compressedSize <= UInt64(count) - payloadStart else {
                        return nil
                    }

                    var isLocalConsistent = (lfhMethod == method)
                        && ((lfhFlags & 0x0001) == (flags & 0x0001))
                        && ((lfhFlags & 0x0008) == (flags & 0x0008))

                    if method == 0 && compressedSize != uncompressedSize {
                        isLocalConsistent = false
                    }

                    if isLocalConsistent && (lfhFlags & 0x0008) == 0 {
                        var lfhComp = UInt64(lfhComp32)
                        var lfhUncomp = UInt64(lfhUncomp32)
                        if lfhComp32 == 0xFFFF_FFFF || lfhUncomp32 == 0xFFFF_FFFF {
                            var foundZip64Sizes = false
                            var extraCursor = lfhExtraStart
                            let extraEnd = lfhExtraStart + lfhExtraLen
                            while extraCursor + 4 <= extraEnd {
                                let headerID = readUInt16(extraCursor)
                                let fieldSize = Int(readUInt16(extraCursor + 2))
                                let fieldStart = extraCursor + 4
                                let fieldEnd = fieldStart + fieldSize
                                guard fieldEnd <= extraEnd else { break }
                                if headerID == 0x0001 {
                                    if fieldSize >= 16 {
                                        lfhUncomp = readUInt64(fieldStart)
                                        lfhComp = readUInt64(fieldStart + 8)
                                        foundZip64Sizes = true
                                    }
                                    break
                                }
                                extraCursor = fieldEnd
                            }
                            if !foundZip64Sizes {
                                isLocalConsistent = false
                            }
                        }
                        if lfhCRC != crc || lfhComp != compressedSize || lfhUncomp != uncompressedSize {
                            isLocalConsistent = false
                        }
                    }

                    if entriesByPath[path] == nil {
                        entriesByPath[path] = ZipRawEntry(
                            path: path,
                            compressionMethod: method,
                            flags: flags,
                            modTime: modTime,
                            modDate: modDate,
                            crc32: crc,
                            compressedSize: compressedSize,
                            uncompressedSize: uncompressedSize,
                            externalAttributes: externalAttrs,
                            payloadOffset: Int(payloadStart),
                            payloadLength: Int(compressedSize),
                            isLocalHeaderConsistent: isLocalConsistent
                        )
                    }

                    parsedCount += 1
                    cursor = nextCursor
                }

                guard cursor == cdEnd, parsedCount == eocdInfo.totalEntries else {
                    return nil
                }

                return ZipArchiveIndex(
                    entriesByPath: entriesByPath,
                    isMultiDisk: eocdInfo.isMultiDisk,
                    hasEncryptedEntries: hasEncryptedEntries
                )
            }

            let minExactEOCD = max(0, count - 22 - 65535)
            var probe = count - 22
            while probe >= minExactEOCD {
                if let candidate = resolveEOCD(at: probe, requireExactEOF: true),
                   let parsed = parseCentralDirectory(candidate) {
                    return parsed
                }
                if probe == 0 { break }
                probe -= 1
            }

            probe = count - 22
            while true {
                if let candidate = resolveEOCD(at: probe, requireExactEOF: false),
                   let parsed = parseCentralDirectory(candidate) {
                    return parsed
                }
                if probe == 0 { break }
                probe -= 1
            }

            throw EpubArchiveError.unreadableArchive
        }
    }
}

nonisolated struct ZipStreamAssembler {
    private static let defaultFileExternalAttributes: UInt32 = (0o100644 << 16)
    private static let max32BitValue: UInt64 = 0xFFFF_FFFF
    private static let max16BitValue: UInt64 = 0xFFFF

    private struct CentralRecord {
        let pathData: Data
        let pathLength: UInt16
        let versionNeeded: UInt16
        let flags: UInt16
        let compressionMethod: UInt16
        let modTime: UInt16
        let modDate: UInt16
        let crc32: UInt32
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let externalAttributes: UInt32
        let localHeaderOffset: UInt64
    }

    private var output: Data
    private var records: [CentralRecord] = []

    init(estimatedCapacity: Int = 0) {
        self.output = Data()
        if estimatedCapacity > 0 {
            self.output.reserveCapacity(estimatedCapacity)
        }
    }

    mutating func appendStoredNoExtra(path: String, data: Data, modificationDate: Date = .now) throws {
        let pathData = Data(path.utf8)
        guard let nameLen = UInt16(exactly: pathData.count) else {
            throw EpubArchiveError.writeFailed("归档条目路径过长：\(path)")
        }
        guard let size32 = UInt32(exactly: data.count) else {
            throw EpubArchiveError.writeFailed("归档条目过大：\(path)")
        }
        let (dosDate, dosTime) = Self.dosDateTime(from: modificationDate)
        let crc = Self.computeCRC32(data)
        let size = UInt64(data.count)
        let localOffset = UInt64(output.count)

        appendUInt32(0x0403_4B50)
        appendUInt16(20)
        appendUInt16(0x0800)
        appendUInt16(0)
        appendUInt16(dosTime)
        appendUInt16(dosDate)
        appendUInt32(crc)
        appendUInt32(size32)
        appendUInt32(size32)
        appendUInt16(nameLen)
        appendUInt16(0)
        output.append(pathData)
        output.append(data)

        records.append(
            CentralRecord(
                pathData: pathData,
                pathLength: nameLen,
                versionNeeded: 20,
                flags: 0x0800,
                compressionMethod: 0,
                modTime: dosTime,
                modDate: dosDate,
                crc32: crc,
                compressedSize: size,
                uncompressedSize: size,
                externalAttributes: Self.defaultFileExternalAttributes,
                localHeaderOffset: localOffset
            )
        )
    }

    mutating func appendRawEntry(
        path: String,
        rawEntry: ZipRawEntry,
        sourceData: Data
    ) throws {
        guard rawEntry.isSupportedForPassthrough else {
            throw EpubArchiveError.writeFailed("不支持的归档压缩方式、加密条目或本地头不一致：\(path)")
        }
        guard rawEntry.payloadRange.upperBound <= sourceData.count else {
            throw EpubArchiveError.writeFailed("归档条目偏移越界：\(path)")
        }

        let pathData = Data(path.utf8)
        let cleanFlags = (rawEntry.flags & ~UInt16(0x0008)) | UInt16(0x0800)
        let payloadSlice = sourceData.subdata(in: rawEntry.payloadRange)

        try appendLocalHeaderAndPayload(
            path: path,
            pathData: pathData,
            flags: cleanFlags,
            compressionMethod: rawEntry.compressionMethod,
            modTime: rawEntry.modTime,
            modDate: rawEntry.modDate,
            crc32: rawEntry.crc32,
            compressedSize: rawEntry.compressedSize,
            uncompressedSize: rawEntry.uncompressedSize,
            externalAttributes: rawEntry.externalAttributes,
            payload: payloadSlice
        )
    }

    mutating func appendEntry(
        path: String,
        uncompressedData: Data,
        compress: Bool,
        modificationDate: Date = .now
    ) throws {
        let pathData = Data(path.utf8)
        let (dosDate, dosTime) = Self.dosDateTime(from: modificationDate)
        let crc = Self.computeCRC32(uncompressedData)
        let uncompressedSize = UInt64(uncompressedData.count)

        let finalMethod: UInt16
        let payload: Data
        if compress && !uncompressedData.isEmpty {
            let deflated = try Self.rawDeflate(uncompressedData)
            if deflated.count < uncompressedData.count {
                finalMethod = 8
                payload = deflated
            } else {
                finalMethod = 0
                payload = uncompressedData
            }
        } else {
            finalMethod = 0
            payload = uncompressedData
        }

        try appendLocalHeaderAndPayload(
            path: path,
            pathData: pathData,
            flags: 0x0800,
            compressionMethod: finalMethod,
            modTime: dosTime,
            modDate: dosDate,
            crc32: crc,
            compressedSize: UInt64(payload.count),
            uncompressedSize: uncompressedSize,
            externalAttributes: Self.defaultFileExternalAttributes,
            payload: payload
        )
    }

    mutating func finalize() -> Data {
        let cdOffset = UInt64(output.count)

        for record in records {
            let needUncomp64 = record.uncompressedSize >= Self.max32BitValue
            let needComp64 = record.compressedSize >= Self.max32BitValue
            let needOffset64 = record.localHeaderOffset >= Self.max32BitValue

            var zip64Extra = Data()
            if needUncomp64 || needComp64 || needOffset64 {
                var fieldData = Data()
                if needUncomp64 { Self.appendLE64(record.uncompressedSize, to: &fieldData) }
                if needComp64 { Self.appendLE64(record.compressedSize, to: &fieldData) }
                if needOffset64 { Self.appendLE64(record.localHeaderOffset, to: &fieldData) }
                Self.appendLE16(0x0001, to: &zip64Extra)
                Self.appendLE16(UInt16(fieldData.count), to: &zip64Extra)
                zip64Extra.append(fieldData)
            }

            let versionNeeded: UInt16 = zip64Extra.isEmpty ? record.versionNeeded : max(record.versionNeeded, 45)
            appendUInt32(0x0201_4B50)
            appendUInt16(789)
            appendUInt16(versionNeeded)
            appendUInt16(record.flags)
            appendUInt16(record.compressionMethod)
            appendUInt16(record.modTime)
            appendUInt16(record.modDate)
            appendUInt32(record.crc32)
            appendUInt32(needComp64 ? UInt32.max : UInt32(record.compressedSize))
            appendUInt32(needUncomp64 ? UInt32.max : UInt32(record.uncompressedSize))
            appendUInt16(record.pathLength)
            appendUInt16(UInt16(zip64Extra.count))
            appendUInt16(0)
            appendUInt16(0)
            appendUInt16(0)
            appendUInt32(record.externalAttributes)
            appendUInt32(needOffset64 ? UInt32.max : UInt32(record.localHeaderOffset))
            output.append(record.pathData)
            output.append(zip64Extra)
        }

        let cdSize = UInt64(output.count) - cdOffset
        let entryCount = UInt64(records.count)
        let needsZip64EOCD = entryCount >= Self.max16BitValue
            || cdSize >= Self.max32BitValue
            || cdOffset >= Self.max32BitValue

        if needsZip64EOCD {
            let zip64EOCDOffset = UInt64(output.count)
            appendUInt32(0x0606_4B50)
            appendUInt64(44)
            appendUInt16(789)
            appendUInt16(45)
            appendUInt32(0)
            appendUInt32(0)
            appendUInt64(entryCount)
            appendUInt64(entryCount)
            appendUInt64(cdSize)
            appendUInt64(cdOffset)

            appendUInt32(0x0706_4B50)
            appendUInt32(0)
            appendUInt64(zip64EOCDOffset)
            appendUInt32(1)
        }

        appendUInt32(0x0605_4B50)
        appendUInt16(0)
        appendUInt16(0)
        appendUInt16(entryCount >= Self.max16BitValue ? UInt16.max : UInt16(entryCount))
        appendUInt16(entryCount >= Self.max16BitValue ? UInt16.max : UInt16(entryCount))
        appendUInt32(cdSize >= Self.max32BitValue ? UInt32.max : UInt32(cdSize))
        appendUInt32(cdOffset >= Self.max32BitValue ? UInt32.max : UInt32(cdOffset))
        appendUInt16(0)

        return output
    }

    private mutating func appendLocalHeaderAndPayload(
        path: String,
        pathData: Data,
        flags: UInt16,
        compressionMethod: UInt16,
        modTime: UInt16,
        modDate: UInt16,
        crc32: UInt32,
        compressedSize: UInt64,
        uncompressedSize: UInt64,
        externalAttributes: UInt32,
        payload: Data
    ) throws {
        guard let nameLen = UInt16(exactly: pathData.count) else {
            throw EpubArchiveError.writeFailed("归档条目路径过长：\(path)")
        }

        let localOffset = UInt64(output.count)
        let needsZip64Local = uncompressedSize >= Self.max32BitValue || compressedSize >= Self.max32BitValue
        let versionNeeded: UInt16 = needsZip64Local ? 45 : 20

        var localExtra = Data()
        if needsZip64Local {
            Self.appendLE16(0x0001, to: &localExtra)
            Self.appendLE16(16, to: &localExtra)
            Self.appendLE64(uncompressedSize, to: &localExtra)
            Self.appendLE64(compressedSize, to: &localExtra)
        }

        appendUInt32(0x0403_4B50)
        appendUInt16(versionNeeded)
        appendUInt16(flags)
        appendUInt16(compressionMethod)
        appendUInt16(modTime)
        appendUInt16(modDate)
        appendUInt32(crc32)
        appendUInt32(needsZip64Local ? UInt32.max : UInt32(compressedSize))
        appendUInt32(needsZip64Local ? UInt32.max : UInt32(uncompressedSize))
        appendUInt16(nameLen)
        appendUInt16(UInt16(localExtra.count))
        output.append(pathData)
        output.append(localExtra)
        output.append(payload)

        records.append(
            CentralRecord(
                pathData: pathData,
                pathLength: nameLen,
                versionNeeded: versionNeeded,
                flags: flags,
                compressionMethod: compressionMethod,
                modTime: modTime,
                modDate: modDate,
                crc32: crc32,
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                externalAttributes: externalAttributes,
                localHeaderOffset: localOffset
            )
        )
    }

    private mutating func appendUInt16(_ value: UInt16) {
        Self.appendLE16(value, to: &output)
    }

    private mutating func appendUInt32(_ value: UInt32) {
        Self.appendLE32(value, to: &output)
    }

    private mutating func appendUInt64(_ value: UInt64) {
        Self.appendLE64(value, to: &output)
    }

    private static func appendLE16(_ value: UInt16, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendLE32(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendLE64(_ value: UInt64, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    static func computeCRC32(_ data: Data) -> UInt32 {
        guard !data.isEmpty else { return 0 }
        return data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            var crc = zlib.crc32(0, nil, 0)
            var remaining = rawBuffer.count
            var offset = 0
            while remaining > 0 {
                let chunk = min(remaining, Int(UInt32.max))
                crc = zlib.crc32(crc, base + offset, uInt(chunk))
                offset += chunk
                remaining -= chunk
            }
            return UInt32(crc & 0xFFFF_FFFF)
        }
    }

    static func rawDeflate(_ data: Data) throws -> Data {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw EpubArchiveError.writeFailed("zlib 初始化失败（\(initStatus)）。")
        }
        defer { deflateEnd(&stream) }

        let bound = Int(deflateBound(&stream, uLong(data.count)))
        var compressed = Data(count: max(bound, 64))
        var totalOut = 0

        let status: Int32 = data.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.bindMemory(to: Bytef.self).baseAddress else {
                return Z_DATA_ERROR
            }
            var srcOffset = 0
            let srcTotal = srcRaw.count
            var lastStatus: Int32 = Z_OK

            while true {
                let inChunk = min(srcTotal - srcOffset, Int(UInt32.max))
                let isFinalChunk = (srcOffset + inChunk) == srcTotal
                let flushMode = isFinalChunk ? Z_FINISH : Z_NO_FLUSH

                stream.next_in = UnsafeMutablePointer<Bytef>(mutating: srcBase + srcOffset)
                stream.avail_in = uInt(inChunk)

                while true {
                    if totalOut == compressed.count {
                        compressed.count = max(compressed.count * 2, totalOut + 4096)
                    }
                    let availableOut = compressed.count - totalOut
                    let outChunk = min(availableOut, Int(UInt32.max))

                    lastStatus = compressed.withUnsafeMutableBytes { dstRaw in
                        guard let dstBase = dstRaw.bindMemory(to: Bytef.self).baseAddress else {
                            return Z_MEM_ERROR
                        }
                        stream.next_out = dstBase + totalOut
                        stream.avail_out = uInt(outChunk)
                        return deflate(&stream, flushMode)
                    }

                    let produced = outChunk - Int(stream.avail_out)
                    totalOut += produced

                    if lastStatus == Z_STREAM_END {
                        return Z_STREAM_END
                    }
                    if lastStatus != Z_OK && lastStatus != Z_BUF_ERROR {
                        return lastStatus
                    }
                    if stream.avail_out > 0 && stream.avail_in == 0 {
                        break
                    }
                }

                srcOffset += inChunk
                if isFinalChunk {
                    return lastStatus
                }
            }
        }

        guard status == Z_STREAM_END else {
            throw EpubArchiveError.writeFailed("zlib 压缩失败（\(status)）。")
        }
        compressed.count = totalOut
        return compressed
    }

    private static func dosDateTime(from date: Date) -> (date: UInt16, time: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, components.year ?? 1980)) - 1980
        let month = max(1, min(12, components.month ?? 1))
        let day = max(1, min(31, components.day ?? 1))
        let hour = max(0, min(23, components.hour ?? 0))
        let minute = max(0, min(59, components.minute ?? 0))
        let second = max(0, min(59, components.second ?? 0)) / 2

        let dosDate = UInt16((year << 9) | (month << 5) | day)
        let dosTime = UInt16((hour << 11) | (minute << 5) | second)
        return (dosDate, dosTime)
    }
}
