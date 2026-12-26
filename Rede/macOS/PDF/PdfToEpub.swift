import Foundation

nonisolated enum PdfConversionSpeed: String, CaseIterable, Sendable {
    case throttled
    case standard
    case fast

    static let storageKey = "debug.pdfConversionSpeed"

    static var current: PdfConversionSpeed {
        #if DEBUG
        UserDefaults.standard.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .throttled
        #else
        .standard
        #endif
    }

    var maxBatchSize: Int {
        switch self {
        case .throttled: 1
        case .standard: 3
        case .fast: 10
        }
    }

    var maxPagesPerChunk: Int {
        switch self {
        case .throttled: 30
        case .standard: 60
        case .fast: 150
        }
    }

    private var maxMegabytesPerChunk: Int {
        switch self {
        case .throttled: 10
        case .standard: 40
        case .fast: 100
        }
    }

    var maxBytesPerChunk: Int { maxMegabytesPerChunk * 1024 * 1024 }

    var maxConcurrentTransfers: Int {
        switch self {
        case .throttled: 1
        case .standard: 3
        case .fast: 6
        }
    }

    #if DEBUG
    var menuTitle: String {
        let name = switch self {
        case .throttled: "限速"
        case .standard: "标准"
        case .fast: "满速"
        }
        return "\(name)（batch=\(maxBatchSize), chunk≤\(maxPagesPerChunk)p/\(maxMegabytesPerChunk)MB, transfers=\(maxConcurrentTransfers)）"
    }
    #endif
}

nonisolated extension PdfConversionProgress.Stage {
    var label: String {
        switch self {
        case .localParsing: "本地解析中"
        case .uploading: "正在上传"
        case .parsing: "MinerU 解析中"
        case .building: "正在生成 EPUB"
        }
    }
}

nonisolated extension PdfConversionProgress {
    var stageLabel: String { stage.label }
}

nonisolated enum PdfToEpub {
    @TaskLocal static var progressHandler: (@Sendable (PdfConversionProgress) -> Void)?

    static func isCancellation(_ error: any Error) -> Bool {
        if case MinerUError.cancelled = error { return true }
        return error is CancellationError
    }

    private static func resolveToken(_ token: String?) async -> String? {
        if let token { return token }
        #if REDE_TESTING
        return await MinerUTokenStore.token()
        #else
        return MinerUTokenStore.token()
        #endif
    }

    @concurrent
    static func convert(
        _ data: Data, title: String, token: String? = nil, client: MinerUClient? = nil,
        cacheRoot: URL? = nil,
        onProgress: (@Sendable (PdfConversionProgress) -> Void)? = nil
    ) async throws -> Data {
        let onProgress = progressHandler ?? onProgress
        let speed = PdfConversionSpeed.current
        let cacheRoot = cacheRoot ?? PdfConversionCache.defaultRoot
        PdfConversionCache.pruneExpired(in: cacheRoot)
        guard let value = await resolveToken(token)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { throw MinerUError.missingToken }
        let document = try PdfSplitter.open(data)
        let info = PdfSplitter.inspect(document)
        let merged: PdfMergedDocument
        let session: PdfConversionCache.Session?
        let chunkCount: Int

        func building(_ fraction: Double) {
            onProgress?(PdfConversionProgress(stage: .building, completedPages: info.pageCount, totalPages: info.pageCount,
                                               completedChunks: chunkCount, totalChunks: chunkCount, fraction: fraction))
        }

        let localProgress: @Sendable (Int, Int) -> Void = { completed, total in
            onProgress?(PdfConversionProgress(
                stage: .localParsing, completedPages: completed, totalPages: total,
                completedChunks: completed == total ? 1 : 0, totalChunks: 1,
                fraction: 0.02 + 0.86 * Double(completed) / Double(max(1, total))
            ))
        }

        if NativePdfParser.canParseNatively(document) {
            session = nil
            chunkCount = 1
            localProgress(0, info.pageCount)
            merged = try NativePdfParser.parse(document, sectionStarts: info.sectionStarts, onProgress: localProgress)
        } else {
            onProgress?(PdfConversionProgress(stage: .uploading, completedPages: 0, totalPages: info.pageCount,
                                               completedChunks: 0, totalChunks: 0, fraction: 0))
            let chunks = try PdfSplitter.split(
                document, data: data, maxPagesPerChunk: speed.maxPagesPerChunk, maxBytesPerChunk: speed.maxBytesPerChunk
            )
            onProgress?(PdfConversionProgress(stage: .uploading, completedPages: 0, totalPages: info.pageCount,
                                               completedChunks: 0, totalChunks: chunks.count, fraction: 0.05))
            let modelVersion = MinerUModelVersion.vlm.rawValue
            let cache = PdfConversionCache.Session(pdfData: data, modelVersion: modelVersion, chunks: chunks, root: cacheRoot)
            let archives = try await (client ?? MinerUClient()).parseChunks(
                chunks, token: value, modelVersion: modelVersion,
                maxBatchSize: speed.maxBatchSize,
                maxConcurrentUploads: speed.maxConcurrentTransfers,
                maxConcurrentDownloads: speed.maxConcurrentTransfers,
                cache: cache
            ) { update in
                onProgress?(PdfConversionProgress(
                    stage: update.stage, completedPages: update.completedPages, totalPages: update.totalPages,
                    completedChunks: update.completedChunks, totalChunks: update.totalChunks,
                    fraction: 0.05 + 0.85 * update.fraction
                ))
            }
            session = cache
            chunkCount = chunks.count
            merged = try MinerUResultMerger.merge(archives, sectionStarts: info.sectionStarts)
        }
        building(0.90)
        try Task.checkCancellation()
        building(0.94)
        let book = try PdfBookBuilder.build(info: info, merged: merged, fallbackTitle: title)
        building(0.97)
        let epub = try PdfEpubPackager.package(book)
        let parsed = try parseEpub(epub)
        guard !parsed.model.spine.isEmpty, parsed.model.spine.count == book.chapters.count,
              !parsed.model.toc.isEmpty else { throw LibraryError.emptyContent }
        try Task.checkCancellation()
        session?.clear()
        building(1)
        return epub
    }
}
