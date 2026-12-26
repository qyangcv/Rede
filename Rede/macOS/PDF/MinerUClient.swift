import Foundation

nonisolated enum MinerUError: LocalizedError, Sendable {
    case disabled
    case missingToken
    case invalidToken
    case rateLimited
    case fileTooLarge
    case invalidChunks
    case apiError(code: Int, message: String)
    case uploadFailed(status: Int)
    case taskFailed(chunkIndex: Int, message: String)
    case invalidResponse
    case invalidArchive
    case timeout
    case cancelled

    var errorDescription: String? {
        switch self {
        case .disabled: "请先在「PDF 转换」设置中开启 PDF 转换"
        case .missingToken: "请先在「PDF 转换」设置中填写 MinerU API Token"
        case .invalidToken: "MinerU API Token 无效或已过期，请重新获取"
        case .rateLimited: "MinerU 请求过于频繁或已达到配额上限，请稍后再试"
        case .fileTooLarge: "PDF 分片的大小或页数超过 MinerU 限制"
        case .invalidChunks: "PDF 分片的编号重复或页码范围无效"
        case .apiError(let code, let message): "MinerU 请求失败（\(code)）：\(message)"
        case .uploadFailed(let status): "PDF 分片上传失败（HTTP \(status)）"
        case .taskFailed(let index, let message): "第 \(index + 1) 个 PDF 分片解析失败：\(message)"
        case .invalidResponse: "无法识别 MinerU 返回的数据"
        case .invalidArchive: "MinerU 返回的解析结果压缩包无效"
        case .timeout: "MinerU 请求超时，请稍后再试"
        case .cancelled: "已取消 PDF 转换"
        }
    }
}

nonisolated enum MinerUModelVersion: String, Sendable {
    case vlm
}

nonisolated struct PdfConversionProgress: Sendable {
    enum Stage: Sendable, Comparable, CaseIterable {
        case localParsing, uploading, parsing, building
    }

    let stage: Stage
    let completedPages: Int
    let totalPages: Int
    let completedChunks: Int
    let totalChunks: Int
    let fraction: Double
}

nonisolated struct MinerUChunkArchive: Sendable {
    static let zipSignature: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
    let chunk: PdfChunk
    let zipData: Data
}

nonisolated struct MinerUClient: Sendable {
    static var defaultMaxBatchSize: Int { PdfConversionSpeed.current.maxBatchSize }

    private let session: URLSession
    private let baseURL: URL

    init(session: URLSession = .shared, baseURL: URL = URL(string: "https://mineru.net/api/v4")!) {
        self.session = session
        self.baseURL = baseURL
    }

    func validateToken(_ token: String) async throws {
        let request = try request("extract-results/batch/00000000-0000-0000-0000-000000000000", token: token)
        do {
            _ = try await send(request, validatingToken: true)
        } catch {
            throw Self.connectionError(error)
        }
    }

    @concurrent
    func parseChunks(
        _ chunks: [PdfChunk],
        token: String,
        modelVersion: String = MinerUModelVersion.vlm.rawValue,
        maxBatchSize: Int = Self.defaultMaxBatchSize,
        maxConcurrentUploads: Int = 3,
        maxConcurrentDownloads: Int = 3,
        cache: PdfConversionCache.Session? = nil,
        onProgress: (@Sendable (PdfConversionProgress) -> Void)? = nil
    ) async throws -> [MinerUChunkArchive] {
        guard Set(chunks.map(\.index)).count == chunks.count,
              chunks.allSatisfy({ $0.startPage >= 0 && $0.endPage >= $0.startPage }) else {
            throw MinerUError.invalidChunks
        }
        let batchSize = min(20, max(1, maxBatchSize))
        var progress = Progress(totalPages: chunks.reduce(0) { $0 + $1.pageCount },
                                totalChunks: chunks.count, onProgress: onProgress)
        do {
            try Task.checkCancellation()
            if let cache {
                for chunk in chunks {
                    try Task.checkCancellation()
                    if let archive = cache.loadArchive(for: chunk) {
                        progress.add(archive)
                        progress.report()
                    }
                }

                let byID = Dictionary(uniqueKeysWithValues: chunks.map { ($0.dataID, $0) })
                for record in cache.activeBatches() {
                    try Task.checkCancellation()
                    let batch = record.dataIDs.compactMap { byID[$0] }.filter { progress.missing($0) }
                    guard !batch.isEmpty else { continue }
                    try await poll(batch, record: record, token: token, limit: maxConcurrentDownloads,
                                   cache: cache, resuming: true, progress: &progress)
                }
            }

            let remaining = chunks.filter { progress.missing($0) }
            for offset in stride(from: 0, to: remaining.count, by: batchSize) {
                let batch = Array(remaining[offset..<min(offset + batchSize, remaining.count)])
                var uploadedPages = 0
                progress.report()
                let (id, urls) = try await createBatch(batch, token: token, modelVersion: modelVersion)
                try await transfer(Array(zip(batch, urls)), limit: maxConcurrentUploads) { chunk, url in
                    try await upload(chunk, to: url)
                    return chunk.pageCount
                } completed: { pages in
                    uploadedPages += pages
                    progress.report(pendingPages: uploadedPages)
                }

                let record = PdfConversionCache.BatchRecord(batchID: id, dataIDs: batch.map(\.dataID), createdAt: Date())
                cache?.recordBatch(batchID: id, dataIDs: record.dataIDs, now: record.createdAt)
                try await poll(batch, record: record, token: token, limit: maxConcurrentDownloads,
                               cache: cache, resuming: false, progress: &progress)
            }
            try Task.checkCancellation()
            return progress.archives.values.sorted { $0.chunk.index < $1.chunk.index }
        } catch {
            throw Self.connectionError(error)
        }
    }

    private struct Progress {
        let totalPages: Int
        let totalChunks: Int
        let onProgress: (@Sendable (PdfConversionProgress) -> Void)?
        var stage: PdfConversionProgress.Stage = .uploading
        var archives: [String: MinerUChunkArchive] = [:]
        var completedPages = 0
        private(set) var fraction = 0.0

        func missing(_ chunk: PdfChunk) -> Bool {
            archives[chunk.dataID] == nil
        }

        mutating func add(_ archive: MinerUChunkArchive) {
            stage = .parsing
            archives[archive.chunk.dataID] = archive
            completedPages += archive.chunk.pageCount
        }

        mutating func report(pendingPages: Int = 0, parsedPages: Int = 0) {
            guard let onProgress else { return }
            let weighted = Double(completedPages) + 0.1 * Double(pendingPages) + 0.8 * Double(parsedPages)
            fraction = max(fraction, weighted / Double(totalPages))
            onProgress(PdfConversionProgress(
                stage: stage, completedPages: completedPages + parsedPages, totalPages: totalPages,
                completedChunks: archives.count, totalChunks: totalChunks, fraction: fraction
            ))
        }
    }

    private struct BatchRequest: Encodable {
        struct File: Encodable {
            let name: String
            let dataId: String
            let isOcr = true
        }

        let modelVersion: String
        let language = "ch"
        let enableFormula = true
        let enableTable = true
        let files: [File]
    }

    private struct Response: Decodable {
        let code: Int
        let msg: String?
        let data: Batch?
    }

    private struct AuthenticationError: Decodable {
        let msgCode: String
    }

    private struct Batch: Decodable {
        let batchId: String?
        let fileUrls: [URL]?
        let extractResult: [ResultItem]?
    }

    private struct ResultItem: Decodable {
        struct Progress: Decodable {
            let extractedPages: Int
            let totalPages: Int
        }

        let dataId: String
        let state: String
        let errMsg: String?
        let extractProgress: Progress?
        let fullZipUrl: String?
    }

    private func request(_ path: String, token: String) throws -> URLRequest {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw MinerUError.missingToken }
        guard !value.contains(where: \.isWhitespace) else { throw MinerUError.invalidToken }
        var request = URLRequest(url: baseURL.appending(path: path), cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer \(value)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func send(_ request: URLRequest, validatingToken: Bool = false) async throws -> Batch? {
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw MinerUError.invalidResponse }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if let auth = try? decoder.decode(AuthenticationError.self, from: data),
           auth.msgCode == "A0202" || auth.msgCode == "A0211" {
            throw MinerUError.invalidToken
        }
        switch http.statusCode {
        case 401, 403: throw MinerUError.invalidToken
        case 413: throw MinerUError.fileTooLarge
        case 429: throw MinerUError.rateLimited
        case 200: break
        default: throw MinerUError.apiError(code: http.statusCode, message: "服务器返回 HTTP 错误")
        }
        guard let body = try? decoder.decode(Response.self, from: data) else { throw MinerUError.invalidResponse }
        switch body.code {
        case 0: return body.data
        case -60012 where validatingToken: return nil
        case 401, 403: throw MinerUError.invalidToken
        case 429, -60018: throw MinerUError.rateLimited
        case 413, -60005, -60006: throw MinerUError.fileTooLarge
        default: throw MinerUError.apiError(code: body.code, message: body.msg ?? "未知错误")
        }
    }

    private func createBatch(
        _ chunks: [PdfChunk], token: String, modelVersion: String
    ) async throws -> (String, [URL]) {
        var request = try request("file-urls/batch", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        request.httpBody = try encoder.encode(BatchRequest(
            modelVersion: modelVersion,
            files: chunks.map { .init(name: $0.fileName, dataId: $0.dataID) }
        ))
        guard let batch = try await send(request), let id = batch.batchId, !id.isEmpty,
              let urls = batch.fileUrls, urls.count == chunks.count,
              urls.allSatisfy({ $0.scheme == "https" && $0.host != nil }) else {
            throw MinerUError.invalidResponse
        }
        return (id, urls)
    }

    private func poll(
        _ chunks: [PdfChunk], record: PdfConversionCache.BatchRecord, token: String, limit: Int,
        cache: PdfConversionCache.Session?, resuming: Bool, progress: inout Progress
    ) async throws {
        let request = try request("extract-results/batch/\(record.batchID)", token: token)
        let deadline = ContinuousClock.now + .seconds(1800)
        var delay = 2
        var retries = 0
        var pending = Dictionary(uniqueKeysWithValues: chunks.map { ($0.dataID, $0) })
        var pages: [String: Int] = [:]
        var pendingPages = chunks.reduce(0) { $0 + $1.pageCount }
        progress.stage = .parsing
        progress.report(pendingPages: pendingPages)

        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let items: [ResultItem]
            do {
                guard let results = try await send(request)?.extractResult else { throw MinerUError.invalidResponse }
                items = results
                retries = 0
            } catch MinerUError.apiError(-60012, let message) {
                try Task.checkCancellation()
                cache?.removeBatch(batchID: record.batchID)
                if resuming { return }
                throw MinerUError.apiError(code: -60012, message: message)
            } catch where retries < 3 && Self.isTransient(error) {
                retries += 1
                try await Task.sleep(for: .seconds(delay))
                delay = min(4, delay + 1)
                continue
            }

            var ready: [(PdfChunk, URL)] = []
            var failure: MinerUError?
            for item in items {
                guard record.dataIDs.contains(item.dataId) else { throw MinerUError.invalidResponse }
                guard let chunk = pending[item.dataId] else { continue }
                switch item.state {
                case "failed":
                    failure = .taskFailed(chunkIndex: chunk.index, message: item.errMsg ?? "解析任务失败")
                case "done":
                    guard let link = item.fullZipUrl, let url = URL(string: link),
                          url.scheme == "https", url.host != nil else { throw MinerUError.invalidResponse }
                    pending.removeValue(forKey: item.dataId)
                    ready.append((chunk, url))
                    pages[item.dataId] = chunk.pageCount
                default:
                    if let value = item.extractProgress, value.totalPages > 0 {
                        let count = min(chunk.pageCount, value.totalPages, value.extractedPages)
                        pages[item.dataId] = max(pages[item.dataId, default: 0], count)
                    }
                }
            }
            progress.report(pendingPages: pendingPages, parsedPages: pages.values.reduce(0, +))
            if !ready.isEmpty {
                try await transfer(ready, limit: limit) { chunk, url in
                    let archive = try await download(chunk, from: url)
                    cache?.saveArchive(archive)
                    return archive
                } completed: { archive in
                    progress.add(archive)
                    pages.removeValue(forKey: archive.chunk.dataID)
                    pendingPages -= archive.chunk.pageCount
                    progress.report(pendingPages: pendingPages, parsedPages: pages.values.reduce(0, +))
                }
            }
            try Task.checkCancellation()
            if let failure {
                cache?.removeBatch(batchID: record.batchID)
                if resuming { return }
                throw failure
            }
            if pending.isEmpty {
                cache?.removeBatch(batchID: record.batchID)
                return
            }
            try await Task.sleep(for: .seconds(delay))
            delay = min(4, delay + 1)
        }
        throw MinerUError.timeout
    }

    private func transfer<Output: Sendable>(
        _ transfers: [(PdfChunk, URL)], limit: Int,
        operation: @escaping @Sendable (PdfChunk, URL) async throws -> Output,
        completed: (Output) -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Output.self) { group in
            for (index, transfer) in transfers.enumerated() {
                if index >= max(1, limit), let result = try await group.next() {
                    completed(result)
                }
                group.addTask { try await operation(transfer.0, transfer.1) }
            }
            for try await result in group { completed(result) }
        }
    }

    private func upload(_ chunk: PdfChunk, to url: URL) async throws {
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        assert(request.value(forHTTPHeaderField: "Content-Type") == nil)
        let (_, response) = try await session.upload(for: request, from: chunk.data)
        guard let http = response as? HTTPURLResponse else { throw MinerUError.invalidResponse }
        switch http.statusCode {
        case 200..<300: return
        case 413: throw MinerUError.fileTooLarge
        case 429: throw MinerUError.rateLimited
        default: throw MinerUError.uploadFailed(status: http.statusCode)
        }
    }

    private func download(_ chunk: PdfChunk, from url: URL) async throws -> MinerUChunkArchive {
        try Task.checkCancellation()
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw MinerUError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw MinerUError.apiError(code: http.statusCode, message: "下载解析结果失败")
        }
        guard data.starts(with: MinerUChunkArchive.zipSignature) else { throw MinerUError.invalidArchive }
        return MinerUChunkArchive(chunk: chunk, zipData: data)
    }

    private static func isTransient(_ error: Error) -> Bool {
        if case MinerUError.apiError(let code, _) = error {
            return [408, 500, 502, 503, 504].contains(code)
        }
        guard let error = error as? URLError else { return false }
        switch error.code {
        case .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
             .cannotFindHost, .dnsLookupFailed: return true
        default: return false
        }
    }

    private static func connectionError(_ error: Error) -> Error {
        if Task.isCancelled || error is CancellationError { return MinerUError.cancelled }
        switch (error as? URLError)?.code {
        case .cancelled: return MinerUError.cancelled
        case .timedOut: return MinerUError.timeout
        default: return error
        }
    }
}
