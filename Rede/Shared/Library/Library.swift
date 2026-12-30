import Foundation
import SwiftData
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

enum CloudSync {
    static let container = "iCloud.dev.qyang.Rede"
    #if REDE_TESTING
    static let isActive = false
    #else
    static let isActive = Settings.shared.iCloudSync
    #endif
}

enum LibrarySchema {
    static let models: [any PersistentModel.Type] = [Book.self, BookFile.self, BookCategory.self,
                                                  Annotation.self, ReadingSpan.self,
                                                  AIConversation.self, AIMessage.self,
                                                  AISyncedSettings.self, AIProviderRecord.self,
                                                  AIModelPreferenceRecord.self, Essay.self]
}

@Model
final class Book {
    var id: String = ""
    var name: String = ""
    var author: String = ""
    var displayAuthor: String { EpubMetadata.decodedAuthor(author) }
    var date: Date = Date.now
    var position: ReadingPosition?
    var positionCoordinateVersion: String?
    var chapterLengths: [Int] = []
    var wordCount: Int?
    var textStatsDigest: String?
    var lastRead: Date?
    var category: BookCategory?
    var categoryUpdatedAt: Date?
    var isFavorite: Bool = false
    var favoriteUpdatedAt: Date?
    var sourceFormat: String?
    var chineseConversionRaw: String?
    @Attribute(.externalStorage) var cover: Data?
    @Relationship(deleteRule: .cascade, inverse: \BookFile.book) var file: BookFile?

    init(id: String, name: String, author: String, date: Date = .now) {
        self.id = id
        self.name = name
        self.author = author
        self.date = date
    }

    var progress: Double? {
        guard positionCoordinateVersion == file?.coordinateVersion else { return nil }
        return position.flatMap { progress(chapter: $0.chapter, offset: $0.offset) }
    }

    var progressText: String? {
        progress?.formatted(.percent.precision(.fractionLength(0...1)).rounded(rule: .down))
    }

    func progress(chapter: Int, offset: Int) -> Double? {
        guard chapter < chapterLengths.count else { return nil }
        let total = chapterLengths.reduce(0, +)
        guard total > 0 else { return nil }
        let read = chapterLengths[..<chapter].reduce(0, +) + max(offset, 0)
        return min(Double(read) / Double(total), 1)
    }
    var exportName: String {
        name.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-") + ".epub"
    }

    func epubData() throws -> Data {
        guard let data = file?.data else { throw LibraryError.fileNotSynced }
        return data
    }

    func epub() throws -> EpubBook {
        try parseEpub(epubData())
    }

    var contentKey: String {
        guard let file, file.editedAt != nil, let digest = file.contentDigest, !digest.isEmpty else {
            return id
        }
        return "\(id)-\(digest.prefix(12))"
    }

    func assign(to category: BookCategory?) {
        guard self.category?.id != category?.id else { return }
        self.category = category
        categoryUpdatedAt = .now
    }

    func setFavorite(_ favorite: Bool) {
        guard isFavorite != favorite else { return }
        isFavorite = favorite
        favoriteUpdatedAt = .now
    }

    var chineseConversion: ChineseConversion? {
        get { chineseConversionRaw.flatMap(ChineseConversion.init(rawValue:)) }
        set { chineseConversionRaw = newValue?.rawValue }
    }
}

struct BookExport {
    let folder: URL
    private var writtenNames: Set<String> = []

    init(folder: URL) {
        self.folder = folder
    }

    mutating func write(_ data: Data, named name: String) throws {
        let stem = (name as NSString).deletingPathExtension
        var number = 1
        while true {
            let candidate = number == 1 ? name : "\(stem) (\(number)).epub"
            number += 1
            let key = candidate.lowercased()
            guard !writtenNames.contains(key) else { continue }
            do {
                try data.write(to: folder.appending(component: candidate), options: .withoutOverwriting)
                writtenNames.insert(key)
                return
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
    }
}

struct BookDetails {
    struct Field: Identifiable {
        let label: String
        let value: String
        var id: String { label }
    }

    struct Section: Identifiable {
        let id: String
        let fields: [Field]
    }

    let metadata: EpubMetadata?
    let fileSize: Int?
    let readingTime: Duration?

    init(book: Book, in context: ModelContext) {
        readingTime = try? context.readingTime(of: book)
        ChapterLengthIndexer.shared.ensure(book, in: context)
        let data = try? book.epubData()
        metadata = try? data.map(parseEpub)?.model.metadata
        fileSize = data?.count
    }

    static func sections(for book: Book, details: BookDetails?) -> [Section] {
        let epubFormat = details?.metadata?.version.map { "EPUB \($0)" } ?? "EPUB"
        let format: String? = switch book.sourceFormat {
        case nil:
            details?.metadata?.version.map { "EPUB \($0)" }
        case "epub":
            epubFormat
        case let source?:
            "\(source.uppercased()) → \(epubFormat)"
        }
        let groups: [(String, [(String, String?)])] = [
            ("metadata", [
                ("书名", book.name),
                ("作者", book.displayAuthor),
                ("出版社", details?.metadata?.publisher),
                ("出版日期", details?.metadata?.date),
                ("ISBN", details?.metadata?.isbn),
                ("格式", format),
                ("文件大小", details?.fileSize.map { Int64($0).formatted(.byteCount(style: .file)) }),
                ("字数", book.wordCount?.formatted()),
            ]),
            ("reading", [
                ("分类", book.category?.name),
                ("添加日期", book.date.formatted(date: .abbreviated, time: .shortened)),
                ("最后阅读", book.lastRead?.formatted(date: .abbreviated, time: .shortened)),
                ("阅读时长", details?.readingTime?.readingText),
            ]),
        ]
        return groups.compactMap { id, values in
            let fields = values.compactMap { label, value -> Field? in
                guard let value, !value.isEmpty else { return nil }
                return Field(label: label, value: value)
            }
            return fields.isEmpty ? nil : Section(id: id, fields: fields)
        }
    }
}

@Model
final class BookCategory {
    var id: UUID = UUID()
    var name: String = ""
    var createdAt: Date = Date.now
    var sortIndex: Int = 0
    @Relationship(deleteRule: .nullify, inverse: \Book.category) var books: [Book]?

    init(name: String) {
        self.name = name
    }
}

enum BookCategories {
    struct Selection {
        let commonID: UUID?
        let canRemove: Bool

        init(_ books: [Book]) {
            let firstID = books.first?.category?.id
            if let firstID {
                commonID = books.dropFirst().allSatisfy { $0.category?.id == firstID } ? firstID : nil
                canRemove = true
            } else {
                commonID = nil
                canRemove = books.dropFirst().contains { $0.category != nil }
            }
        }
    }

    static let libraryName = "我的书库"
    static let favoritesName = "收藏"
    nonisolated static let sortDescriptors = [SortDescriptor(\BookCategory.sortIndex),
                                              SortDescriptor(\BookCategory.createdAt),
                                              SortDescriptor(\BookCategory.id)]

    static func create(named name: String, books: [Book] = [], in context: ModelContext) throws -> BookCategory {
        let category = BookCategory(name: try validatedName(name, in: context))
        var descriptor = FetchDescriptor<BookCategory>(sortBy: [SortDescriptor(\.sortIndex, order: .reverse)])
        descriptor.fetchLimit = 1
        category.sortIndex = (try context.fetch(descriptor).first?.sortIndex ?? -1) + 1
        context.insert(category)
        for book in books { book.assign(to: category) }
        try context.save()
        return category
    }

    static func reorder(_ categories: [BookCategory], in context: ModelContext) throws {
        for (index, category) in categories.enumerated() where category.sortIndex != index {
            category.sortIndex = index
        }
        try context.save()
    }

    static func rename(_ category: BookCategory, to name: String, in context: ModelContext) throws {
        category.name = try validatedName(name, excluding: category.id, in: context)
        try context.save()
    }

    static func assign(_ books: [Book], to category: BookCategory?, in context: ModelContext) throws {
        for book in books { book.assign(to: category) }
        try context.save()
    }

    static func remove(_ category: BookCategory, from context: ModelContext) throws {
        for book in category.books ?? [] { book.assign(to: nil) }
        context.delete(category)
        try context.save()
    }

    private static func validatedName(_ name: String, excluding id: UUID? = nil,
                                      in context: ModelContext) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw CategoryError.emptyName }
        let categories = try context.fetch(FetchDescriptor<BookCategory>())
        guard name.localizedCaseInsensitiveCompare(libraryName) != .orderedSame,
              name.localizedCaseInsensitiveCompare(favoritesName) != .orderedSame,
              !categories.contains(where: {
                  $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
              }) else { throw CategoryError.duplicateName }
        return name
    }
}

enum CategoryError: LocalizedError {
    case emptyName
    case duplicateName

    var errorDescription: String? {
        switch self {
        case .emptyName: "请输入分类名称"
        case .duplicateName: "已存在同名分类，请使用其他名称"
        }
    }
}

@Model
final class BookFile {
    @Attribute(.externalStorage) var data = Data()
    var contentDigest: String?
    var editedAt: Date?
    var coordinateVersion: String?
    var book: Book?

    init(data: Data) {
        self.data = data
    }
}

nonisolated enum LibraryError: LocalizedError {
    case fileNotSynced
    case emptyContent

    var errorDescription: String? {
        switch self {
        case .fileNotSynced: "书籍尚未从 iCloud 下载完成，请稍后再试"
        case .emptyContent: "书籍内容为空"
        }
    }
}

extension ModelContainer {
    static let library: ModelContainer = {
        do {
            try FileManager.default.createDirectory(at: AppPaths.library,
                                                    withIntermediateDirectories: true)
            let configuration = ModelConfiguration(
                url: AppPaths.store,
                cloudKitDatabase: CloudSync.isActive ? .private(CloudSync.container) : .none)
            return try ModelContainer(for: Schema(LibrarySchema.models), configurations: configuration)
        } catch {
            fatalError("无法创建数据库：\(error)")
        }
    }()
}

struct ImportProgress: Equatable {
    var completed: Int
    var total: Int

    static func begin(_ progress: inout ImportProgress?, count: Int) {
        if var current = progress {
            current.total += count
            progress = current
        } else {
            progress = ImportProgress(completed: 0, total: count)
        }
    }

    static func advance(_ progress: inout ImportProgress?) {
        guard var current = progress else { return }
        current.completed += 1
        progress = current.completed >= current.total ? nil : current
    }
}

enum BookImporter {
    #if os(macOS)
    typealias PDFProgressHandler = @Sendable (PdfConversionProgress) -> Void
    #else
    typealias PDFProgressHandler = @Sendable (Never) -> Void
    #endif
    nonisolated private static let coverSize = 600
    private static let supportedExtensions: Set<String> = ["epub", "azw3", "mobi", "txt"]

    static var supportedContentTypes: [UTType] {
        var types: [UTType] = [.epub, .plainText]
        #if os(macOS)
        if Settings.shared.pdfConversionEnabled { types.append(.pdf) }
        #endif
        if let azw3 = UTType(filenameExtension: "azw3") { types.append(azw3) }
        if let mobi = UTType(filenameExtension: "mobi") { types.append(mobi) }
        return types
    }

    nonisolated private struct PreparedBook: Sendable {
        let id: String
        let name: String
        let author: String
        let sourceFormat: String?
        let cover: Data?
        let epubData: Data
    }

    static func supports(_ url: URL) -> Bool {
        let fileExtension = url.pathExtension.lowercased()
        #if os(macOS)
        if fileExtension == "pdf" { return Settings.shared.pdfConversionEnabled }
        #endif
        return supportedExtensions.contains(fileExtension)
    }

    static func importBooks(
        from urls: [URL],
        into context: ModelContext,
        category: BookCategory?,
        onStep: (() -> Void)? = nil
    ) async -> [String] {
        var errors: [String] = []
        for url in urls {
            do {
                try await importBook(from: url, into: context, category: category)
            } catch {
                errors.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
            onStep?()
        }
        return errors
    }

    @discardableResult
    static func importBook(from source: URL, into context: ModelContext,
                           category: BookCategory? = nil, onPDFProgress: PDFProgressHandler? = nil) async throws -> Book {
        #if os(macOS)
        if source.pathExtension.lowercased() == "pdf" && !Settings.shared.pdfConversionEnabled {
            throw MinerUError.disabled
        }
        #endif
        let (id, rawData) = try await readSource(source)
        try Task.checkCancellation()
        let existing = FetchDescriptor<Book>(predicate: #Predicate { $0.id == id })
        if let book = try context.fetch(existing).first {
            if let category { try BookCategories.assign([book], to: category, in: context) }
            return book
        }

        #if os(macOS)
        let useMetadataTitle = Settings.shared.useMetadataTitle
        #else
        let useMetadataTitle = true
        #endif

        let prepared = try await buildBook(id: id, rawData: rawData, source: source,
                                           useMetadataTitle: useMetadataTitle, onPDFProgress: onPDFProgress)
        try Task.checkCancellation()
        let book = Book(id: prepared.id,
                        name: prepared.name,
                        author: prepared.author)
        book.sourceFormat = prepared.sourceFormat
        book.cover = prepared.cover
        book.file = BookFile(data: prepared.epubData)

        context.insert(book)
        book.assign(to: category)
        try context.save()
        ChapterLengthIndexer.shared.ensure(book, in: context)
        return book
    }

    @concurrent
    nonisolated private static func readSource(_ source: URL) async throws -> (id: String, rawData: Data) {
        let granted = source.startAccessingSecurityScopedResource()
        defer { if granted { source.stopAccessingSecurityScopedResource() } }

        let rawData = try Data(contentsOf: source)
        return (fileID(of: rawData), rawData)
    }

    @concurrent
    nonisolated private static func buildBook(id: String, rawData: Data, source: URL,
                                              useMetadataTitle: Bool, onPDFProgress: PDFProgressHandler?) async throws -> PreparedBook {
        let fileExtension = source.pathExtension.lowercased()
        let filename = source.deletingPathExtension().lastPathComponent
        let data = try await normalizedEpubData(from: rawData, fileExtension: fileExtension,
                                                title: filename, onPDFProgress: onPDFProgress)
        let epub = try parseEpub(data)
        guard !epub.model.spine.isEmpty else { throw LibraryError.emptyContent }
        let metadataTitle = epub.model.metadata.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = useMetadataTitle
            ? (metadataTitle.isEmpty ? filename : metadataTitle)
            : (filename.isEmpty ? metadataTitle : filename)
        return PreparedBook(
            id: id,
            name: name,
            author: epub.model.metadata.author,
            sourceFormat: fileExtension.isEmpty ? nil : fileExtension,
            cover: thumbnail(of: epub),
            epubData: data
        )
    }

    nonisolated private static func normalizedEpubData(from data: Data, fileExtension: String,
                                                       title: String, onPDFProgress: PDFProgressHandler?) async throws -> Data {
        switch fileExtension {
        #if os(macOS)
        case "pdf":
            return try await PdfToEpub.convert(data, title: title, onProgress: onPDFProgress)
        #endif
        case "azw3", "mobi":
            return try MobiToEpub.convert(data)
        case "txt":
            return try TxtToEpub.convert(data, title: title)
        default:
            return data
        }
    }

    nonisolated static func fileID(of data: Data) -> String {
        SHA256.hash(data: data)
            .prefix(4)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    nonisolated static func thumbnail(of epub: EpubBook) -> Data? {
        guard let cover = epub.model.cover,
              let data = try? epub.fetcher.data(at: cover.path),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: coverSize,
              ] as CFDictionary)
        else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image,
                                   [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}

enum BookRemover {
    static func hasRelatedData(for books: [Book], in context: ModelContext) -> Bool {
        let deletingModelIDs = Set(books.map(\.persistentModelID))
        var checkedIDs: Set<String> = []
        for book in books {
            let id = book.id
            guard checkedIDs.insert(id).inserted else { continue }
            if let siblings = try? context.fetch(FetchDescriptor<Book>(predicate: #Predicate { $0.id == id })),
               siblings.contains(where: { !deletingModelIDs.contains($0.persistentModelID) && !$0.isDeleted }) {
                continue
            }
            var annotationFetch = FetchDescriptor<Annotation>(predicate: #Predicate { $0.bookID == id })
            annotationFetch.fetchLimit = 1
            if (try? context.fetchCount(annotationFetch)) ?? 0 > 0 { return true }

            var spanFetch = FetchDescriptor<ReadingSpan>(predicate: #Predicate { $0.bookID == id })
            spanFetch.fetchLimit = 1
            if (try? context.fetchCount(spanFetch)) ?? 0 > 0 { return true }

            var conversationFetch = FetchDescriptor<AIConversation>(predicate: #Predicate { $0.bookID == id })
            conversationFetch.fetchLimit = 1
            if (try? context.fetchCount(conversationFetch)) ?? 0 > 0 { return true }

            var essayFetch = FetchDescriptor<Essay>(predicate: #Predicate { $0.bookID == id })
            essayFetch.fetchLimit = 1
            if (try? context.fetchCount(essayFetch)) ?? 0 > 0 { return true }
        }
        return false
    }

    static func deleteMessage(for books: [Book], in context: ModelContext) -> String {
        guard hasRelatedData(for: books, in: context) else {
            return books.count > 1 ? "选中的书籍将被删除。" : "这本书将被删除。"
        }
        return books.count > 1
            ? "书籍的高亮、笔记、随笔、阅读记录和 AI 对话也将被删除。"
            : "本书的高亮、笔记、随笔、阅读记录和 AI 对话也将被删除。"
    }

    static func remove(_ book: Book, from context: ModelContext) throws {
        let id = book.id
        let targetModelID = book.persistentModelID
        let siblings = try context.fetch(FetchDescriptor<Book>(predicate: #Predicate { $0.id == id }))
        let hasSurvivingSibling = siblings.contains { $0.persistentModelID != targetModelID && !$0.isDeleted }
        if !hasSurvivingSibling {
            let annotations = try context.fetch(FetchDescriptor<Annotation>(
                predicate: #Predicate { $0.bookID == id }))
            for annotation in annotations { context.delete(annotation) }
            let spans = try context.fetch(FetchDescriptor<ReadingSpan>(
                predicate: #Predicate { $0.bookID == id }))
            for span in spans { context.delete(span) }
            let essays = try context.fetch(FetchDescriptor<Essay>(
                predicate: #Predicate { $0.bookID == id }))
            for essay in essays { context.delete(essay) }
            try AIStore.removeAll(bookID: id, from: context)
        }
        context.delete(book)
        try context.save()
        if !hasSurvivingSibling {
            ReaderToolState.remove(id)
            BookSearch.removeCache(id: id)
        }
    }
}

enum BookMerger {
    private(set) static var conflictingBookIDs: Set<Book.ID> = []
    private static var merging = false
    private static var needsPass = false
    private static var syncObserver: NSObjectProtocol?
    private static var deferredContext: ModelContext?

    static func scheduleIfNeeded(_ ids: [Book.ID], in context: ModelContext) {
        guard Set(ids).count < ids.count else {
            conflictingBookIDs.removeAll()
            stopWatchingSyncImport()
            return
        }
        scheduleMerge(in: context)
    }

    private static func watchSyncImport(for context: ModelContext) {
        deferredContext = context
        guard syncObserver == nil else { return }
        syncObserver = NotificationCenter.default.addObserver(
            forName: SyncMonitor.didImport, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                guard let context = deferredContext else { return }
                scheduleMerge(in: context)
            }
        }
    }

    private static func stopWatchingSyncImport() {
        deferredContext = nil
        if let syncObserver {
            NotificationCenter.default.removeObserver(syncObserver)
            self.syncObserver = nil
        }
    }

    private static func scheduleMerge(in context: ModelContext) {
        if merging {
            needsPass = true
            return
        }
        merging = true
        Task {
            while true {
                needsPass = false
                merge(in: context)
                guard needsPass else { break }
            }
            merging = false
        }
    }

    private static func merge(in context: ModelContext) {
        var idDescriptor = FetchDescriptor<Book>()
        idDescriptor.propertiesToFetch = [\Book.id]
        guard let lightweight = try? context.fetch(idDescriptor) else { return }
        var counts: [String: Int] = [:]
        for book in lightweight {
            counts[book.id, default: 0] += 1
        }
        let duplicateIDs = counts.compactMap { $0.value > 1 ? $0.key : nil }
        guard !duplicateIDs.isEmpty else {
            conflictingBookIDs.removeAll()
            stopWatchingSyncImport()
            return
        }

        guard let books = try? context.fetch(FetchDescriptor<Book>(
            predicate: #Predicate { duplicateIDs.contains($0.id) },
            sortBy: [SortDescriptor(\.date)]
        )) else { return }

        let groups = Dictionary(grouping: books, by: \.id)
        var merged = false
        var deferred = false
        var conflicts: Set<Book.ID> = []

        for (bookID, group) in groups where group.count > 1 {
            let edited = group.filter { $0.file?.editedAt != nil }
            let hasMissingFile = group.contains { $0.file == nil }
            if edited.isEmpty && !hasMissingFile {
                guard let keeper = group.first else { continue }
                for duplicate in group.dropFirst() {
                    mergeMetadata(from: duplicate, into: keeper)
                    context.delete(duplicate)
                    merged = true
                }
                continue
            }
            if hasMissingFile {
                deferred = true
                continue
            }

            var byDigest: [String: [Book]] = [:]
            var unresolvedDigest = false
            for book in edited {
                guard let digest = book.file?.contentDigest, !digest.isEmpty else {
                    unresolvedDigest = true
                    break
                }
                byDigest[digest, default: []].append(book)
            }
            if unresolvedDigest {
                deferred = true
                continue
            }

            var survivors: [Book] = []
            for (_, sameDigestBooks) in byDigest {
                let ordered = sameDigestBooks.sorted {
                    let lhs = $0.file?.editedAt ?? .distantPast
                    let rhs = $1.file?.editedAt ?? .distantPast
                    if lhs != rhs { return lhs > rhs }
                    return $0.date < $1.date
                }
                guard let keeper = ordered.first else { continue }
                for duplicate in ordered.dropFirst() {
                    mergeMetadata(from: duplicate, into: keeper)
                    context.delete(duplicate)
                    merged = true
                }
                survivors.append(keeper)
            }

            if survivors.count == 1, let keeper = survivors.first {
                for duplicate in group where duplicate.file?.editedAt == nil {
                    mergeMetadata(from: duplicate, into: keeper)
                    context.delete(duplicate)
                    merged = true
                }
            } else if survivors.count > 1 {
                conflicts.insert(bookID)
            }
        }

        conflictingBookIDs = conflicts
        if deferred || !conflicts.isEmpty {
            watchSyncImport(for: context)
        } else {
            stopWatchingSyncImport()
        }
        if merged { try? context.save() }
    }

    private static func mergeMetadata(from duplicate: Book, into keeper: Book) {
        if (duplicate.lastRead ?? .distantPast) > (keeper.lastRead ?? .distantPast) {
            if duplicate.positionCoordinateVersion == keeper.file?.coordinateVersion {
                keeper.position = duplicate.position
                keeper.positionCoordinateVersion = duplicate.positionCoordinateVersion
            }
            keeper.lastRead = duplicate.lastRead
        }
        if (duplicate.categoryUpdatedAt ?? .distantPast) > (keeper.categoryUpdatedAt ?? .distantPast) {
            keeper.category = duplicate.category
            keeper.categoryUpdatedAt = duplicate.categoryUpdatedAt
        }
        if (duplicate.favoriteUpdatedAt ?? .distantPast) > (keeper.favoriteUpdatedAt ?? .distantPast) {
            keeper.isFavorite = duplicate.isFavorite
            keeper.favoriteUpdatedAt = duplicate.favoriteUpdatedAt
        }
    }
}

extension ModelContext {
    func books(_ ids: [Book.ID]) throws -> [Book] {
        try fetch(FetchDescriptor<Book>(predicate: #Predicate { ids.contains($0.id) }))
    }
}
