import Foundation
import SwiftData
import os

nonisolated struct AIQuoteAnchor: Codable, Equatable, Sendable {
    let text: String
    let chapter: Int
    let start: Int
    let end: Int
    let chapterTitle: String?
}

@Model
final class AIConversation {
    var id: String = UUID().uuidString
    var bookID: String = ""
    var title: String = ""
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now
    var anchorChapter: Int?
    var anchorOffset: Int?
    var titleMessageCount: Int = 0
    var titleAnchorChapter: Int?
    var coordinateVersion: String?

    init(id: String = UUID().uuidString, bookID: String, title: String = "",
         createdAt: Date = .now, updatedAt: Date = .now,
         anchorChapter: Int? = nil, anchorOffset: Int? = nil,
         titleMessageCount: Int = 0, titleAnchorChapter: Int? = nil,
         coordinateVersion: String? = nil) {
        self.id = id
        self.bookID = bookID
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.anchorChapter = anchorChapter
        self.anchorOffset = anchorOffset
        self.titleMessageCount = titleMessageCount
        self.titleAnchorChapter = titleAnchorChapter
        self.coordinateVersion = coordinateVersion
    }
}

@Model
final class AIMessage {
    enum Role: String, Sendable {
        case user
        case assistant
    }

    enum Status: String, Sendable {
        case completed
        case incomplete
        case failed
    }

    var id: String = UUID().uuidString
    var bookID: String = ""
    var conversationID: String = ""
    var roleRaw: String = Role.user.rawValue
    var content: String = ""
    var reasoning: String?
    var quotedText: String?
    var anchorChapter: Int?
    var anchorStart: Int?
    var anchorEnd: Int?
    var model: String?
    var statusRaw: String = Status.completed.rawValue
    var createdAt: Date = Date.now
    var orderIndex: Int = 0
    var coordinateVersion: String?

    init(id: String = UUID().uuidString, bookID: String, conversationID: String,
         role: Role, content: String, reasoning: String? = nil,
         quotedText: String? = nil, anchorChapter: Int? = nil,
         anchorStart: Int? = nil, anchorEnd: Int? = nil,
         model: String? = nil, status: Status = .completed,
         createdAt: Date = .now, orderIndex: Int = 0,
         coordinateVersion: String? = nil) {
        self.id = id
        self.bookID = bookID
        self.conversationID = conversationID
        self.roleRaw = role.rawValue
        self.content = content
        self.reasoning = reasoning
        self.quotedText = quotedText
        self.anchorChapter = anchorChapter
        self.anchorStart = anchorStart
        self.anchorEnd = anchorEnd
        self.model = model
        self.statusRaw = status.rawValue
        self.createdAt = createdAt
        self.orderIndex = orderIndex
        self.coordinateVersion = coordinateVersion
    }

    var role: Role { Role(rawValue: roleRaw) ?? .user }
    var status: Status { Status(rawValue: statusRaw) ?? .completed }

    func quoteAnchor(chapterTitle: (Int, Int) -> String? = { _, _ in nil }) -> AIQuoteAnchor? {
        guard let quotedText, !quotedText.isEmpty,
              let anchorChapter, let anchorStart, let anchorEnd else { return nil }
        return AIQuoteAnchor(
            text: quotedText,
            chapter: anchorChapter,
            start: anchorStart,
            end: anchorEnd,
            chapterTitle: chapterTitle(anchorChapter, anchorStart)
        )
    }

    func quoteAnchor(matching coordinateVersion: String?,
                     chapterTitle: (Int, Int) -> String? = { _, _ in nil }) -> AIQuoteAnchor? {
        guard self.coordinateVersion == coordinateVersion else { return nil }
        return quoteAnchor(chapterTitle: chapterTitle)
    }
}

@Model
final class AISyncedSettings {
    var id: String = "default"
    var aiEnabled: Bool = false
    var aiProviderID: String = "deepseek"
    var aiModelID: String = ""
    var aiReasoningEffortRaw: String = "high"
    var aiFontSizeRaw: String = "follow"
    var updatedAt: Date = Date.distantPast

    init(
        id: String = "default",
        aiEnabled: Bool = false,
        aiProviderID: String = "deepseek",
        aiModelID: String = "",
        aiReasoningEffortRaw: String = "high",
        aiFontSizeRaw: String = "follow",
        updatedAt: Date = .now
    ) {
        self.id = id
        self.aiEnabled = aiEnabled
        self.aiProviderID = aiProviderID
        self.aiModelID = aiModelID
        self.aiReasoningEffortRaw = aiReasoningEffortRaw
        self.aiFontSizeRaw = aiFontSizeRaw
        self.updatedAt = updatedAt
    }
}

@Model
final class AIProviderRecord {
    var id: String = ""
    var isCustom: Bool = false
    var isDeleted: Bool = false
    var isRemoved: Bool = false
    var name: String = ""
    var wireProtocolRaw: String = AIWireProtocol.responses.rawValue
    var baseURL: String = ""
    var endpointID: String = ""
    var isEnabled: Bool = true
    var customModelsJSON: String = ""
    var hiddenModelsJSON: String = ""
    var updatedAt: Date = Date.distantPast

    init(
        id: String = "",
        isCustom: Bool = false,
        isDeleted: Bool = false,
        isRemoved: Bool = false,
        name: String = "",
        wireProtocolRaw: String = AIWireProtocol.responses.rawValue,
        baseURL: String = "",
        endpointID: String = "",
        isEnabled: Bool = true,
        customModelsJSON: String = "",
        hiddenModelsJSON: String = "",
        updatedAt: Date = .now
    ) {
        self.id = id
        self.isCustom = isCustom
        self.isDeleted = isDeleted || isRemoved
        self.isRemoved = isRemoved || isDeleted
        self.name = name
        self.wireProtocolRaw = wireProtocolRaw
        self.baseURL = baseURL
        self.endpointID = endpointID
        self.isEnabled = isEnabled
        self.customModelsJSON = customModelsJSON
        self.hiddenModelsJSON = hiddenModelsJSON
        self.updatedAt = updatedAt
    }

    var isTombstoned: Bool {
        isRemoved || isDeleted
    }
}

final class AIStore {
    private static let log = Logger(subsystem: "Rede", category: "AIStore")

    private let bookID: String
    private let context: ModelContext

    init(bookID: String, context: ModelContext) {
        self.bookID = bookID
        self.context = context
    }

    func conversations() -> [AIConversation]? {
        let id = bookID
        let descriptor = FetchDescriptor<AIConversation>(
            predicate: #Predicate { $0.bookID == id },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        do {
            return try context.fetch(descriptor)
        } catch {
            Self.log.error("加载 AI 会话失败：\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func messages(in conversationID: String) -> [AIMessage] {
        let cid = conversationID
        let descriptor = FetchDescriptor<AIMessage>(
            predicate: #Predicate { $0.conversationID == cid },
            sortBy: [SortDescriptor(\.orderIndex), SortDescriptor(\.createdAt)]
        )
        do {
            return try context.fetch(descriptor)
        } catch {
            Self.log.error("加载 AI 消息失败：\(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    @discardableResult
    func createConversation(title: String = "", anchorChapter: Int? = nil, anchorOffset: Int? = nil) -> AIConversation {
        let conversation = AIConversation(bookID: bookID, title: title,
                                          anchorChapter: anchorChapter, anchorOffset: anchorOffset,
                                          coordinateVersion: currentCoordinateVersion())
        context.insert(conversation)
        save()
        return conversation
    }

    @discardableResult
    func appendMessage(id: String = UUID().uuidString, to conversation: AIConversation, role: AIMessage.Role, content: String,
                       reasoning: String? = nil, quote: AIQuoteAnchor? = nil,
                       model: String? = nil, status: AIMessage.Status = .completed,
                       orderIndex: Int) -> AIMessage {
        let message = AIMessage(
            id: id,
            bookID: bookID,
            conversationID: conversation.id,
            role: role,
            content: content,
            reasoning: reasoning?.isEmpty == true ? nil : reasoning,
            quotedText: quote?.text,
            anchorChapter: quote?.chapter,
            anchorStart: quote?.start,
            anchorEnd: quote?.end,
            model: model,
            status: status,
            orderIndex: orderIndex,
            coordinateVersion: currentCoordinateVersion()
        )
        context.insert(message)
        conversation.updatedAt = .now
        if conversation.title.isEmpty, role == .user {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            conversation.title = String(trimmed.prefix(24))
        }
        save()
        return message
    }

    private func currentCoordinateVersion() -> String? {
        let id = bookID
        var descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor).first)?.file?.coordinateVersion
    }

    func updateTitle(_ title: String, messageCount: Int, anchorChapter: Int?, for conversation: AIConversation) {
        conversation.title = title
        recordTitleCheck(messageCount: messageCount, anchorChapter: anchorChapter, for: conversation)
    }

    func recordTitleCheck(messageCount: Int, anchorChapter: Int?, for conversation: AIConversation) {
        conversation.titleMessageCount = messageCount
        conversation.titleAnchorChapter = anchorChapter
        save()
    }

    func deleteConversation(_ conversation: AIConversation) {
        let cid = conversation.id
        let descriptor = FetchDescriptor<AIMessage>(
            predicate: #Predicate { $0.conversationID == cid }
        )
        if let messages = try? context.fetch(descriptor) {
            for message in messages { context.delete(message) }
        }
        context.delete(conversation)
        save()
    }

    static func removeAll(bookID: String, from context: ModelContext) throws {
        let conversations = try context.fetch(FetchDescriptor<AIConversation>(
            predicate: #Predicate { $0.bookID == bookID }))
        for conversation in conversations { context.delete(conversation) }
        let messages = try context.fetch(FetchDescriptor<AIMessage>(
            predicate: #Predicate { $0.bookID == bookID }))
        for message in messages { context.delete(message) }
    }

    private func save() {
        do {
            try context.save()
        } catch {
            Self.log.error("保存 AI 数据失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
