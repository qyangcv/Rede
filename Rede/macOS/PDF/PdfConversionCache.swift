import CryptoKit
import Foundation
import OSLog

nonisolated enum PdfConversionCache {
    static let defaultRoot = AppPaths.caches.appending(path: "Rede/PDFConversion", directoryHint: .isDirectory)
    static let ttl: TimeInterval = 24 * 60 * 60
    private static let lock = NSLock()
    private static let logger = Logger(subsystem: "Rede", category: "PDFConversion")

    struct ChunkDescriptor: Codable, Sendable {
        let index: Int
        let startPage: Int
        let endPage: Int

        init(_ chunk: PdfChunk) {
            index = chunk.index
            startPage = chunk.startPage
            endPage = chunk.endPage
        }
    }

    struct BatchRecord: Codable, Sendable {
        let batchID: String
        let dataIDs: [String]
        let createdAt: Date
    }

    private struct State: Codable {
        let createdAt: Date
        var updatedAt: Date
        let modelVersion: String
        let chunks: [ChunkDescriptor]
        var batches: [BatchRecord] = []

        static func read(in directory: URL) -> Self? {
            guard let data = try? Data(contentsOf: directory.appending(component: "state.json")) else { return nil }
            return try? JSONDecoder().decode(Self.self, from: data)
        }
    }

    static func pruneExpired(in root: URL = defaultRoot, now: Date = Date()) {
        lock.withLock {
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .contentModificationDateKey]
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: Array(keys)
            ) else { return }
            for entry in entries {
                guard let values = try? entry.resourceValues(forKeys: keys), values.isDirectory == true,
                      let timestamp = State.read(in: entry)?.updatedAt ?? values.contentModificationDate,
                      now.timeIntervalSince(timestamp) >= ttl else { continue }
                try? FileManager.default.removeItem(at: entry)
            }
        }
    }

    struct Session: Sendable {
        let directory: URL
        private let modelVersion: String
        private let descriptors: [ChunkDescriptor]

        init(pdfData: Data, modelVersion: String, chunks: [PdfChunk], root: URL = defaultRoot) {
            self.modelVersion = modelVersion
            descriptors = chunks.map(ChunkDescriptor.init)
            let ranges = descriptors.map { "\($0.index):\($0.startPage):\($0.endPage)" }.joined(separator: ",")
            var hash = SHA256()
            hash.update(data: pdfData)
            hash.update(data: Data(SHA256.hash(data: Data(modelVersion.utf8))))
            hash.update(data: Data(SHA256.hash(data: Data(ranges.utf8))))
            let key = hash.finalize().map { String(format: "%02x", $0) }.joined()
            directory = root.appending(component: key, directoryHint: .isDirectory)
        }

        private func archiveURL(for chunk: PdfChunk) -> URL {
            directory.appending(component: "chunk_\(chunk.index).zip")
        }

        func loadArchive(for chunk: PdfChunk) -> MinerUChunkArchive? {
            lock.withLock {
                guard let data = try? Data(contentsOf: archiveURL(for: chunk)),
                      data.starts(with: MinerUChunkArchive.zipSignature) else { return nil }
                return MinerUChunkArchive(chunk: chunk, zipData: data)
            }
        }

        func saveArchive(_ archive: MinerUChunkArchive) {
            update { _ in
                try archive.zipData.write(to: archiveURL(for: archive.chunk), options: .atomic)
            }
        }

        func activeBatches(now: Date = Date()) -> [BatchRecord] {
            lock.withLock {
                State.read(in: directory)?.batches.filter { now.timeIntervalSince($0.createdAt) < ttl } ?? []
            }
        }

        func recordBatch(batchID: String, dataIDs: [String], now: Date = Date()) {
            update(now: now) { state in
                state.batches.removeAll { $0.batchID == batchID }
                state.batches.append(BatchRecord(batchID: batchID, dataIDs: dataIDs, createdAt: now))
            }
        }

        func removeBatch(batchID: String) {
            update { state in
                state.batches.removeAll { $0.batchID == batchID }
            }
        }

        private func update(now: Date = Date(), _ change: (inout State) throws -> Void) {
            lock.withLock {
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    var state = State.read(in: directory) ?? State(
                        createdAt: now, updatedAt: now, modelVersion: modelVersion, chunks: descriptors
                    )
                    state.batches.removeAll { now.timeIntervalSince($0.createdAt) >= ttl }
                    try change(&state)
                    state.updatedAt = now
                    try JSONEncoder().encode(state).write(to: directory.appending(component: "state.json"), options: .atomic)
                } catch {
                    logger.error("Failed to save PDF conversion cache: \(error.localizedDescription)")
                }
            }
        }

        func clear() {
            lock.withLock {
                try? FileManager.default.removeItem(at: directory)
            }
        }
    }
}
