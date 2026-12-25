#if REDE_TESTING
import Foundation
import SwiftData

@MainActor
func checkAIModelPreferences() throws -> [String] {
    var failures: [String] = []
    func expect(_ condition: Bool, _ reason: String) {
        if !condition { failures.append(reason) }
    }

    func device() throws -> ModelContainer {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: AIModelPreferenceRecord.self, configurations: config)
    }

    func records(_ device: ModelContainer) throws -> [Data] {
        try device.mainContext.save()
        return try device.mainContext.fetch(FetchDescriptor<AIModelPreferenceRecord>()).map(\.payload)
    }

    let mac = try device()
    let phone = try device()
    func receive(_ data: [Data], on device: ModelContainer) throws -> AIModelPreferences {
        for payload in data {
            device.mainContext.insert(AIModelPreferenceRecord(payload: payload))
        }
        try device.mainContext.save()
        let writer = device === mac ? 1 : device === phone ? 2 : 3
        let prefs = AIModelPreferences(writer: "00000000-0000-0000-0000-00000000000\(writer)")
        prefs.load(in: device.mainContext)
        return prefs
    }

    let a = try receive([], on: mac)
    let key = "custom-abc"
    let old = Date(timeIntervalSince1970: 100)
    let newer = old.addingTimeInterval(10)
    expect(a.preferred == nil && a.selected(key: key).isEmpty, "新设备应无偏好")
    a.seed(key: key, selected: ["A", "B"], timestamp: old)
    a.seed(key: "kimi", selected: [], timestamp: old)
    a.seedDefault(providerID: key, modelID: "A", timestamp: old)
    let initial = try records(mac)
    let b = try receive(initial, on: phone)
    expect(b.selected(key: key) == ["A", "B"] && b.preferred?.modelID == "A", "旧版勾选和默认模型应可迁移到新设备")

    a.set(key: key, ids: ["A"], selected: false)
    a.set(key: "kimi.intl", ids: ["M"], selected: true)
    b.set(key: key, ids: ["C"], selected: true)
    let left = try records(mac)
    let right = try records(phone)
    let merged = try receive(right + [Data(), Data([0xff])], on: mac)
    let reverse = try receive(Array(left.reversed()) + initial, on: phone)
    for p in [merged, reverse] {
        expect(p.selected(key: key) == ["B", "C"], "离线增减、乱序、重放或损坏记录丢失勾选")
        expect(p.selected(key: "kimi").isEmpty && p.selected(key: "kimi.intl") == ["M"], "站点之间勾选串扰")
        expect(p.preferred?.providerID == key && p.preferred?.modelID == "A", "取消勾选不应重写默认模型")
    }

    merged.set(key: key, ids: ["B", "C"], selected: false)
    reverse.set(key: key, ids: ["B"], selected: false)
    reverse.set(key: key, ids: ["B"], selected: true)
    reverse.setDefault(providerID: key, modelID: "B")
    let concurrent = try records(phone)
    let empty = try receive(concurrent, on: mac)
    expect(empty.selected(key: key).isEmpty, "同一模型并发操作应以取消勾选为准")
    expect(empty.preferred?.modelID == "B", "用户主动更换默认模型应同步")
    empty.seed(key: key, selected: ["A", "B", "C", "D"], timestamp: newer)
    empty.seedDefault(providerID: "kimi", modelID: "M", timestamp: newer)
    expect(empty.selected(key: key).isEmpty && empty.preferred?.modelID == "B", "旧版迁移不应覆盖明确清空或主动选择")
    empty.set(key: key, ids: ["B"], selected: true)
    expect(empty.selected(key: key) == ["B"], "合并后应能重新勾选")
    empty.deleteProvider(id: key)
    let fresh = try device()
    let deleted = try receive(Array(try records(mac).reversed()) + concurrent + initial, on: fresh)
    expect(deleted.preferred?.providerID == "deepseek" && deleted.preferred?.modelID == "", "删除默认提供商应清除偏好")
    expect(deleted.selected(key: key).isEmpty && deleted.selected(key: "kimi.intl") == ["M"], "旧记录重放不应复活已删除提供商或影响其他站点")

    let other = try device()
    let offline = AIModelPreferences()
    offline.load(in: other.mainContext)
    offline.seed(key: "tencent", selected: ["X", "Y"], timestamp: newer)
    offline.seed(key: "kimi", selected: ["unexpected"], timestamp: newer)
    offline.set(key: "kimi", ids: ["new"], selected: true)
    deleted.seed(key: "kimi", selected: ["known"], timestamp: newer)
    deleted.set(key: "kimi", ids: ["known"], selected: false)
    deleted.confirm(key: "kimi")
    deleted.seed(key: "tencent", selected: ["X"], timestamp: old)
    deleted.set(key: "tencent", ids: ["X"], selected: false)
    deleted.seed(key: "zhipu", selected: ["Q"], timestamp: old)
    deleted.seed(key: "zhipu", selected: [], timestamp: newer)
    expect(deleted.selected(key: "zhipu").isEmpty, "迁移应采用较新的旧版取消记录")
    deleted.setDefault(providerID: "custom-left", modelID: "L")
    offline.setDefault(providerID: "custom-right", modelID: "R")
    let joined = try receive(records(other), on: fresh)
    expect(joined.selected(key: "tencent").isEmpty, "延迟到达的旧版目录不应补回新模型")
    expect(joined.selected(key: "kimi") == ["new"] && !joined.needsReview(key: "kimi"),
           "确认过的目录应保留其他设备的主动勾选，排除旧版隐式勾选")
    if let winner = joined.preferred {
        joined.deleteProvider(id: winner.providerID)
        expect(joined.preferred?.modelID == "", "删除并发选出的默认提供商不应恢复已落败的偏好")
    } else {
        failures.append("并发设置默认模型后未解析出可用偏好")
    }
    return failures
}

private nonisolated struct RequestEcho: AIStreamingClient {
    func stream(_ request: AIStreamRequest) -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.textDelta("\(request.model)/\(request.reasoningEffort?.rawValue ?? "-")"))
            continuation.yield(.completed)
            continuation.finish()
        }
    }

    func search(_ arguments: String, request: AIStreamRequest) async throws -> String {
        throw AIClientError.invalidResponse
    }
}

@MainActor
func checkAISending(provider: CustomAIProvider) async -> String {
    let session = AISession(client: RequestEcho())
    let book = Book(id: "send", name: "测试", author: "")
    session.bind(book: book, context: ModelContainer.library.mainContext)
    let snapshot = AIBookSnapshot(
        bookID: book.id, title: book.name, author: "", toc: [], currentBreadcrumb: nil,
        currentChapter: nil, currentOffset: nil, progressText: nil, epubData: Data(),
        spine: [], tocAnchors: [], conversion: nil, annotations: []
    )
    let catalog = AIModelCatalog.shared
    let settings = Settings.shared
    for (hidden, expected) in [(true, "B/-"), (false, "A/max")] {
        catalog.setModelHidden(hidden, modelID: "A", for: provider)
        session.send("提问", snapshot: snapshot)
        let deadline = ContinuousClock.now + .seconds(2)
        while session.draft.isStreaming && ContinuousClock.now < deadline { await Task.yield() }
        guard !session.draft.isStreaming, session.messages.last?.content == expected else {
            return "请求模型或思考强度不符合预期 \(expected)"
        }
        guard settings.aiProviderID == provider.id, settings.aiModelID == "A",
              settings.aiReasoningEffort == .max else { return "发送时覆盖默认偏好" }
    }
    catalog.setModelsHidden(true, modelIDs: ["A", "B"], for: provider)
    session.startNewConversation()
    let quote = AIQuoteAnchor(text: "原文", chapter: 0, start: 0, end: 2, chapterTitle: nil)
    session.attachQuote(quote)
    session.draft.inputText = "草稿"
    session.send(session.draft.inputText, snapshot: snapshot)
    guard session.currentConversation == nil, session.draft.errorMessage != nil, session.draft.needsModelConfiguration,
          session.draft.inputText == "草稿", session.draft.quote == quote else { return "无可用模型时应提示并保留草稿和引用" }
    return "ok"
}
#endif
