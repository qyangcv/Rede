import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import ZIPFoundation

@Observable
final class LibraryActions {
    var isImporting = false
    var importProgress: ImportProgress?
    var bookToEdit: Book?
    var bookToShowInfo: Book?
    var errors: [String] = []
    fileprivate var shareItem: ShareItem?

    func perform(_ action: () throws -> Void) {
        do { try action() }
        catch { errors.append(error.localizedDescription) }
    }

    func share(_ books: [Book]) {
        perform { shareItem = try ShareItem(books: books.filter { $0.file != nil }) }
    }

    func shareAnnotations(_ books: [Book], in context: ModelContext) {
        perform {
            let documents = books.compactMap { AnnotationExport.Document(book: $0, in: context) }
            guard !documents.isEmpty else {
                throw AnnotationExportError.empty(multiple: books.count > 1)
            }
            shareItem = try ShareItem(documents: documents)
        }
    }

    func delete(_ books: [Book], in context: ModelContext) {
        withAnimation {
            for book in books {
                do { try BookRemover.remove(book, from: context) }
                catch { errors.append("\(book.name)：\(error.localizedDescription)") }
            }
        }
    }
}

struct LibrarySheets: ViewModifier {
    @Bindable var actions: LibraryActions
    let category: BookCategory?
    let open: (Book) -> Void
    @Environment(\.modelContext) private var modelContext

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $actions.isImporting, allowedContentTypes: BookImporter.supportedContentTypes,
                          allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): importBooks(urls)
                case .failure(let error): actions.errors.append(error.localizedDescription)
                }
            }
            .sheet(item: $actions.bookToEdit) { book in
                BookInfoEditor(book: book, onSave: { actions.perform { try modelContext.save() } })
            }
            .sheet(item: $actions.bookToShowInfo) { book in
                BookInfoView(book: book)
            }
            .sheet(item: $actions.shareItem) { item in
                ActivityView(items: [item.url]) {
                    if actions.shareItem?.id == item.id { actions.shareItem = nil }
                }
                .presentationDetents([.medium, .large])
                .presentationBackground(Color(uiColor: .systemGroupedBackground))
                .ignoresSafeArea()
            }
            .onChange(of: actions.shareItem?.folder) { oldFolder, _ in
                if let oldFolder { try? FileManager.default.removeItem(at: oldFolder) }
            }
            .onOpenURL { url in
                Task {
                    ImportProgress.begin(&actions.importProgress, count: 1)
                    defer { ImportProgress.advance(&actions.importProgress) }
                    do {
                        open(try await BookImporter.importBook(from: url, into: modelContext))
                    } catch {
                        actions.errors.append("\(url.lastPathComponent)：\(error.localizedDescription)")
                    }
                }
            }
    }

    private func importBooks(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        ImportProgress.begin(&actions.importProgress, count: urls.count)
        Task {
            let newErrors = await BookImporter.importBooks(from: urls, into: modelContext, category: category) {
                ImportProgress.advance(&actions.importProgress)
            }
            actions.errors += newErrors
        }
    }
}

private struct ShareItem: Identifiable {
    let url: URL
    let folder: URL
    var id: URL { url }

    init?(books: [Book]) throws {
        guard let first = books.first else { return nil }
        folder = URL.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        let content = books.count == 1 ? folder : folder.appending(component: "Rede 分享", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
            if books.count == 1 {
                url = content.appending(component: first.exportName)
                try first.epubData().write(to: url)
            } else {
                var batch = BookExport(folder: content)
                for book in books {
                    try batch.write(book.epubData(), named: book.exportName)
                }
                url = folder.appending(component: content.lastPathComponent + ".zip")
                try FileManager.default.zipItem(at: content, to: url, compressionMethod: .none)
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    init?(documents: [AnnotationExport.Document]) throws {
        guard let first = documents.first else { return nil }
        folder = URL.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        let content = documents.count == 1 ? folder : folder.appending(component: "Rede 笔记", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
            if documents.count == 1 {
                url = content.appending(component: first.filename)
                try first.data().write(to: url, options: .atomic)
            } else {
                var batch = AnnotationFileExport(folder: content)
                for document in documents {
                    try batch.write(document.data(), named: document.filename)
                }
                url = folder.appending(component: content.lastPathComponent + ".zip")
                try FileManager.default.zipItem(at: content, to: url, compressionMethod: .none)
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}
