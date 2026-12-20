import Foundation
import CoreText
import CryptoKit
import ZIPFoundation
import os

@Observable
final class FontStore {
    static let shared = FontStore()
    private static let log = Logger(subsystem: "Rede", category: "FontStore")
    nonisolated private static let chunkSize = 1 << 18

    private(set) var downloaded: Set<ReaderFont>
    private(set) var outdated: Set<ReaderFont>
    private(set) var received: [ReaderFont: Int] = [:]
    private(set) var failed: Set<ReaderFont> = []
    @ObservationIgnored private var tasks: [ReaderFont: Task<Void, Never>] = [:]

    enum FaceState {
        case loading(Task<Void, Never>)
        case ready(CTFontDescriptor)
        case failed
    }

    private(set) var faces: [URL: FaceState] = [:]

    func prepareFace(at url: URL) {
        guard faces[url] == nil else { return }
        faces[url] = .loading(Task {
            do {
                let descriptor = try await Self.readDescriptor(at: url)
                guard !Task.isCancelled else { return }
                faces[url] = .ready(descriptor)
            } catch {
                guard !Task.isCancelled else { return }
                Self.log.error("加载字体 \(url.lastPathComponent) 失败：\(error)")
                faces[url] = .failed
            }
        })
    }

    @concurrent nonisolated
    private static func readDescriptor(at url: URL) async throws -> CTFontDescriptor {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let descriptor = CTFontManagerCreateFontDescriptorFromData(data as CFData) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return descriptor
    }

    private func invalidateFaces(for font: ReaderFont) {
        for face in font.package?.faces ?? [] {
            let url = font.directory.appending(component: face.file)
            if case .loading(let task) = faces.removeValue(forKey: url) { task.cancel() }
        }
    }

    private init() {
        let installed = ReaderFont.allCases.filter {
            $0.package != nil && FileManager.default.fileExists(atPath: $0.directory.path(percentEncoded: false))
        }
        downloaded = Set(installed)
        outdated = Set(installed.filter { $0.installedRevision != $0.package?.revision })
    }

    func download(_ font: ReaderFont) {
        guard let package = font.package, tasks[font] == nil,
              !downloaded.contains(font) || outdated.contains(font) else { return }
        failed.remove(font)
        received[font] = 0
        tasks[font] = Task {
            do {
                try await install(font, from: package)
                invalidateFaces(for: font)
                downloaded.insert(font)
                outdated.remove(font)
            } catch where Task.isCancelled {
            } catch {
                Self.log.error("下载 \(font.rawValue) 失败：\(error)")
                failed.insert(font)
            }
            received[font] = nil
            tasks[font] = nil
        }
    }

    func cancel(_ font: ReaderFont) {
        tasks[font]?.cancel()
    }

    func delete(_ font: ReaderFont) {
        do {
            try removeDownloaded(font)
        } catch {
            Self.log.error("删除 \(font.rawValue) 失败：\(error)")
        }
    }

    func removeDownloaded(_ font: ReaderFont) throws {
        guard font.package != nil, downloaded.contains(font) else { throw CocoaError(.fileNoSuchFile) }
        guard tasks[font] == nil else { throw CocoaError(.fileLocking) }
        try FileManager.default.removeItem(at: font.directory)
        invalidateFaces(for: font)
        downloaded.remove(font)
        outdated.remove(font)
        failed.remove(font)
        if Settings.shared.readerStyle.font == font {
            Settings.shared.readerStyle.font = .original
        }
    }

    private func install(_ font: ReaderFont, from package: FontPackage) async throws {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        for asset in package.assets {
            let target = staging.appending(component: asset.url.lastPathComponent)
            try await Self.fetch(asset.url, to: target, sha256: asset.sha256) { bytes in
                self.received[font, default: 0] += bytes
            }
            if asset.url.pathExtension == "zip" {
                try await Self.unzip(target, into: staging)
                try fm.removeItem(at: target)
            }
        }
        guard package.faces.allSatisfy({ fm.fileExists(atPath: staging.appending(component: $0.file).path(percentEncoded: false)) })
        else { throw CocoaError(.fileNoSuchFile) }
        try Data(package.revision.utf8).write(to: staging.appending(component: FontPackage.revisionFile))

        try? fm.removeItem(at: font.directory)
        try fm.createDirectory(at: AppPaths.fonts, withIntermediateDirectories: true)
        try fm.moveItem(at: staging, to: font.directory)
    }

    @concurrent nonisolated
    private static func unzip(_ zip: URL, into directory: URL) async throws {
        try FileManager.default.unzipItem(at: zip, to: directory)
    }

    @concurrent nonisolated
    private static func fetch(_ url: URL, to destination: URL, sha256: String,
                              onProgress: @MainActor @escaping (Int) -> Void) async throws {
        let (bytes, response) = try await URLSession.shared.bytes(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }

        FileManager.default.createFile(atPath: destination.path(percentEncoded: false), contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var hasher = SHA256()
        var iterator = bytes.makeAsyncIterator()
        var buffer = Data(capacity: chunkSize)
        var finished = false
        while !finished {
            buffer.removeAll(keepingCapacity: true)
            while buffer.count < chunkSize, let byte = try await iterator.next() {
                buffer.append(byte)
            }
            finished = buffer.count < chunkSize
            try handle.write(contentsOf: buffer)
            hasher.update(data: buffer)
            await onProgress(buffer.count)
        }

        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == sha256 else { throw URLError(.cannotDecodeContentData) }
    }
}
