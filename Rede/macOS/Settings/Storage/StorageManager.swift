import AppKit
import CoreServices
import Foundation
import Observation
import SwiftData
import WebKit

nonisolated struct BookContentSize: Sendable {
    let text: Int64?
    let cover: Int64
    var bytes: Int64 { (text ?? 0) + cover }
    private let bookID: PersistentIdentifier
    private let contentKey: String
    private let editedAt: Date?

    static func measure(in container: ModelContainer, reusing previous: [String: Self]) throws -> [String: Self] {
        let context = ModelContext(container)
        var result: [String: Self] = [:]
        var descriptor = FetchDescriptor<Book>()
        descriptor.propertiesToFetch = [\Book.id]
        try context.enumerate(descriptor, batchSize: 12) { book in
            try Task.checkCancellation()
            let currentKey = book.contentKey
            let currentEditedAt = book.file?.editedAt
            if let size = previous[book.id],
               size.bookID == book.persistentModelID,
               size.contentKey == currentKey,
               size.editedAt == currentEditedAt,
               let bytes = size.text, bytes > 0 {
                result[book.id] = size
            } else {
                result[book.id] = Self(text: book.file.map { Int64($0.data.count) },
                                       cover: Int64(book.cover?.count ?? 0),
                                       bookID: book.persistentModelID,
                                       contentKey: currentKey,
                                       editedAt: currentEditedAt)
            }
        }
        return result
    }
}

nonisolated enum CacheKind: String, CaseIterable, Identifiable {
    case expired = "搜索索引（旧版）"
    case indexes = "搜索索引"
    case network = "网络缓存"

    var id: Self { self }

    var detail: String {
        switch self {
        case .expired: "过期的搜索索引，不再使用"
        case .indexes: "书籍搜索索引，打开书籍时自动生成"
        case .network: "联网时产生的临时数据"
        }
    }
}

@MainActor
@Observable
final class StorageManager {
    private var usage = DiskUsage()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var stream: FSEventStreamRef?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var measureBooks = false
    @ObservationIgnored private var reloadBooks = false
    private(set) var loaded = false
    var incomplete: Bool { usage.failure != nil }
    var error: String?
    var total: Int64 { usage.total }
    var bookSizes: [String: BookContentSize] { usage.bookSizes }
    var books: Int64 { usage.books }
    var fonts: Int64 { fontSizes.values.reduce(0, +) }
    var caches: Int64 { usage.cacheSizes.values.reduce(0, +) }
    var other: Int64 { usage.other }
    var application: Int64 { usage.application }
    var expired: Int64 { size(of: .expired) }
    var fontSizes: [String: Int64] { usage.fontSizes }
    var indexSizes: [String: Int64] { usage.indexSizes }

    func size(of kind: CacheKind) -> Int64 { usage.cacheSizes[kind, default: 0] }

    isolated deinit {
        stop()
    }

    func start() {
        guard observers.isEmpty else { return }
        let names = [NSApplication.didBecomeActiveNotification, SyncMonitor.didImport, ModelContext.didSave]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if name == SyncMonitor.didImport { self?.reloadBooks = true }
                    self?.scheduleRefresh(includingBooks: true)
                }
            }
        }
        watchDirectories()
        reloadBooks = true
        requestScan(includingBooks: true)
    }

    func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        debounce?.cancel()
        debounce = nil
        scanTask?.cancel()
        scanTask = nil
        pending = false
        measureBooks = false
        reloadBooks = false
    }

    private func watchDirectories() {
        var roots = [AppPaths.root, BookSearch.cacheDirectory().deletingLastPathComponent()]
        if let id = Bundle.main.bundleIdentifier {
            roots.append(URL.cachesDirectory.appending(component: id))
            roots.append(URL.libraryDirectory.appending(components: "WebKit", id))
        }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let paths = roots.map { $0.path(percentEncoded: false) }
        guard let stream = FSEventStreamCreate(nil, { _, info, _, paths, _, _ in
            guard let info else { return }
            let changes = Unmanaged<NSArray>.fromOpaque(paths).takeUnretainedValue() as! [String]
            guard changes.contains(where: { !$0.hasSuffix("-shm") }) else { return }
            let manager = Unmanaged<StorageManager>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { manager.scheduleRefresh() }
        }, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents))
        else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        if FSEventStreamStart(stream) {
            self.stream = stream
        } else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    private func scheduleRefresh(includingBooks: Bool = false) {
        if includingBooks { measureBooks = true }
        debounce?.cancel()
        debounce = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            self?.requestScan(includingBooks: false)
        }
    }

    func refresh() async {
        guard !observers.isEmpty else { return }
        requestScan(includingBooks: true)
        await scanTask?.value
    }

    private func requestScan(includingBooks: Bool) {
        debounce?.cancel()
        debounce = nil
        if includingBooks { measureBooks = true }
        pending = true
        guard scanTask == nil else { return }
        scanTask = Task {
            guard !Task.isCancelled else { return }
            while pending {
                pending = false
                let container = measureBooks ? ModelContainer.library : nil
                let reuseSizes = !reloadBooks
                reloadBooks = false
                measureBooks = false
                let result = await DiskUsage.scan(root: AppPaths.root, container: container,
                                                  previous: usage, reuseSizes: reuseSizes)
                guard !Task.isCancelled else { return }
                usage = result
                error = result.failure.map { "部分数据未能更新：\($0)" }
                loaded = true
            }
            scanTask = nil
        }
    }

    func removeFont(_ id: String) throws {
        guard fontSizes[id] != nil else { throw CocoaError(.fileNoSuchFile) }
        if let font = ReaderFont(rawValue: id), font.package != nil {
            try FontStore.shared.removeDownloaded(font)
        } else {
            try FileManager.default.removeItem(at: AppPaths.fonts.appending(component: id))
        }
    }

    func clear(_ selection: Set<CacheKind>, ids: Set<String>? = nil) async throws {
        do {
            if selection.contains(.expired) { try BookSearch.clearExpiredCache() }
            if selection.contains(.indexes) {
                if let ids {
                    for id in ids { try BookSearch.clearCache(id: id) }
                } else {
                    try BookSearch.clearAllCaches()
                }
            }
            if selection.contains(.network) {
                URLCache.shared.removeAllCachedResponses()
                await WKWebsiteDataStore.default().removeData(
                    ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache],
                    modifiedSince: .distantPast
                )
            }
        } catch {
            await refresh()
            throw error
        }
        await refresh()
    }
}

private nonisolated struct DiskUsage: Sendable {
    var bookSizes: [String: BookContentSize] = [:]
    var books: Int64 = 0
    var total: Int64 = 0
    var application: Int64 = 0
    var fontSizes: [String: Int64] = [:]
    var indexSizes: [String: Int64] = [:]
    var cacheSizes: [CacheKind: Int64] = [:]
    var other: Int64 = 0
    var failure: String?
    var bookFailure: String?

    @concurrent
    static func scan(root: URL, container: ModelContainer?, previous: Self, reuseSizes: Bool) async -> Self {
        var result = Self()
        result.bookSizes = previous.bookSizes
        result.books = previous.books
        result.bookFailure = previous.bookFailure
        if let container {
            do {
                result.bookSizes = try BookContentSize.measure(in: container, reusing: reuseSizes ? previous.bookSizes : [:])
                result.books = result.bookSizes.values.reduce(0) { $0 + $1.bytes }
                result.bookFailure = nil
            } catch {
                result.bookFailure = "书籍 · " + error.localizedDescription
            }
        }
        guard !Task.isCancelled else { return previous }
        var files = DiskFiles()
        var libraryBytes: Int64 = 0
        result.application = files.size(Bundle.main.bundleURL)
        for url in files.children(root) {
            switch url.lastPathComponent {
            case AppPaths.library.lastPathComponent: libraryBytes = files.size(url)
            case AppPaths.fonts.lastPathComponent:
                for package in files.children(url) {
                    result.fontSizes[package.lastPathComponent] = files.size(package)
                }
            default:
                if url != AppPaths.caches { result.other += files.size(url) }
            }
        }

        let search = BookSearch.cacheDirectory()
        for url in files.children(search.deletingLastPathComponent()) {
            switch url.lastPathComponent {
            case search.lastPathComponent:
                for index in files.children(url) {
                    let bookID = BookSearch.bookID(forCacheItemName: index.lastPathComponent)
                    result.indexSizes[bookID, default: 0] += files.size(index)
                }
                result.cacheSizes[.indexes] = result.indexSizes.values.reduce(0, +)
            case BookSearch.expiredDirectory.lastPathComponent: result.cacheSizes[.expired] = files.size(url)
            default: result.other += files.size(url)
            }
        }

        if let id = Bundle.main.bundleIdentifier {
            let library = URL.libraryDirectory
            let responseBytes = Int64(URLCache.shared.currentDiskUsage)
            var responseStorage: Int64 = 0
            for entry in files.children(URL.cachesDirectory.appending(component: id)) {
                switch entry.lastPathComponent {
                case "Cache.db", "Cache.db-wal", "fsCachedData":
                    responseStorage += files.size(entry)
                case "WebKit":
                    let webKit = files.webKitUsage(entry)
                    result.cacheSizes[.network, default: 0] += webKit.cache
                    result.other += webKit.other
                default: result.other += files.size(entry)
                }
            }
            let responses = min(responseBytes, responseStorage)
            result.cacheSizes[.network, default: 0] += responses
            result.other += responseStorage - responses
            result.other += files.size(library.appending(components: "Preferences", id + ".plist"))
            result.other += files.size(library.appending(components: "HTTPStorages", id))
                + files.size(library.appending(components: "HTTPStorages", id + ".binarycookies"))
                + files.size(library.appending(components: "WebKit", id))
            if let executable = Bundle.main.executableURL?.lastPathComponent {
                let reporter = library.appending(components: "Application Support", "CrashReporter")
                for file in files.children(reporter) where file.lastPathComponent.hasPrefix(executable + "_") && file.pathExtension == "plist" {
                    result.other += files.size(file)
                }
            }
            let temporary = URL.temporaryDirectory
            var path = [CChar](repeating: 0, count: Int(PATH_MAX))
            let length = confstr(_CS_DARWIN_USER_CACHE_DIR, &path, path.count)
            let cache = length > 0 && length <= path.count ? URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil) : nil
            for prefix in ["", "com.apple.WebKit.Networking+", "com.apple.WebKit.WebContent+", "com.apple.WebKit.GPU+"] {
                result.other += files.size(temporary.appending(component: prefix + id))
                if let cache {
                    result.other += files.size(cache.appending(component: prefix + id))
                }
            }
            result.other += files.size(temporary.appending(component: id + ".savedState"))
        }
        result.total = result.application + libraryBytes + result.other
            + result.fontSizes.values.reduce(0, +) + result.cacheSizes.values.reduce(0, +)
        result.other += max(0, libraryBytes - result.books)
        result.failure = result.bookFailure ?? files.failure
        return result
    }
}

private nonisolated struct DiskFiles {
    private var links: Set<ino_t> = []
    var failure: String?

    mutating func children(_ directory: URL) -> [URL] {
        guard !Task.isCancelled, let info = metadata(directory), info.st_mode & S_IFMT == S_IFDIR else { return [] }
        do {
            return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch {
            if failure == nil { failure = directory.path(percentEncoded: false) + " · " + error.localizedDescription }
            return []
        }
    }

    mutating func size(_ url: URL) -> Int64 {
        guard let info = metadata(url) else { return 0 }
        if info.st_mode & S_IFMT == S_IFDIR {
            var bytes: Int64 = 0
            for child in children(url) { bytes += size(child) }
            return bytes
        }
        guard info.st_mode & S_IFMT == S_IFREG else { return 0 }
        if info.st_nlink > 1 && !links.insert(info.st_ino).inserted { return 0 }
        return Int64(info.st_blocks) * 512
    }

    mutating func webKitUsage(_ root: URL) -> (cache: Int64, other: Int64) {
        var cache: Int64 = 0
        var other: Int64 = 0
        for directory in children(root) {
            guard directory.lastPathComponent == "NetworkCache" else {
                other += size(directory)
                continue
            }
            for version in children(directory) {
                guard version.lastPathComponent.hasPrefix("Version ") else {
                    other += size(version)
                    continue
                }
                for item in children(version) {
                    switch item.lastPathComponent {
                    case "Blobs", "Records": cache += size(item)
                    default: other += size(item)
                    }
                }
            }
        }
        return (cache, other)
    }

    private mutating func metadata(_ url: URL) -> stat? {
        var info = stat()
        if lstat(url.path(percentEncoded: false), &info) == 0 { return info }
        let code = errno
        if code != ENOENT, failure == nil {
            failure = url.path(percentEncoded: false) + " · " + NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription
        }
        return nil
    }
}
