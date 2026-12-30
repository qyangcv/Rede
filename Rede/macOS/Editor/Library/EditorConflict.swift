import CryptoKit
import Foundation
import SwiftData

nonisolated enum EpubContentDigest {
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

extension BookFile {
    func resolvedContentDigest() -> String? {
        if let contentDigest, !contentDigest.isEmpty { return contentDigest }
        guard !data.isEmpty else { return nil }
        return EpubContentDigest.sha256(data)
    }
}

nonisolated enum EditorConflict: Equatable, Sendable {
    case bookDeleted
    case fileNotSynced
    case remoteRevisionChanged(baseDigest: String, currentDigest: String, editedAt: Date?)
    case mergerConflict(bookID: Book.ID)

    var message: String {
        switch self {
        case .bookDeleted:
            return "这本书已从书库中删除，无法原地保存，请另存为副本。"
        case .fileNotSynced:
            return "书籍文件尚未从 iCloud 同步完成，无法原地保存，请稍后再试或另存为副本。"
        case .remoteRevisionChanged:
            return "书籍内容在当前编辑会话之外已被更新，无法直接覆盖，请另存为副本或重新打开。"
        case .mergerConflict:
            return "检测到该书存在多个冲突的已编辑版本，无法自动覆盖，请先保存副本。"
        }
    }
}

enum EditorConflictDetector {
    static func detect(bookID: Book.ID, baseDigest: String, in context: ModelContext) throws -> EditorConflict? {
        let descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.id == bookID })
        let matches = try context.fetch(descriptor)
        guard !matches.isEmpty else {
            return .bookDeleted
        }
        if matches.count > 1 {
            let editedDigests = Set(matches.compactMap { book -> String? in
                guard let file = book.file, file.editedAt != nil else { return nil }
                return file.resolvedContentDigest()
            })
            if editedDigests.count > 1 {
                return .mergerConflict(bookID: bookID)
            }
        }
        guard let book = matches.first(where: { $0.file != nil }) ?? matches.first else {
            return .bookDeleted
        }
        guard let file = book.file else {
            return .fileNotSynced
        }
        guard let currentDigest = file.resolvedContentDigest() else {
            return .fileNotSynced
        }
        if currentDigest != baseDigest {
            return .remoteRevisionChanged(
                baseDigest: baseDigest,
                currentDigest: currentDigest,
                editedAt: file.editedAt
            )
        }
        return nil
    }
}
