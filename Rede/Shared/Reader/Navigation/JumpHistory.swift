import Foundation
import Observation

struct JumpEntry {
    let position: ReadingPosition
    let chapterTitle: String?
    let page: Int?
    let pageCount: Int?
}

@Observable
final class JumpHistory {
    static let maxEntries = 50

    private(set) var backStack: [JumpEntry] = []
    private(set) var forwardStack: [JumpEntry] = []

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }
    var lastBack: JumpEntry? { backStack.last }
    var lastForward: JumpEntry? { forwardStack.last }

    func record(_ entry: JumpEntry) {
        push(entry, onto: &backStack)
        forwardStack.removeAll()
    }

    func goBack(from current: JumpEntry?) -> JumpEntry? {
        guard let target = backStack.popLast() else { return nil }
        if let current { push(current, onto: &forwardStack) }
        return target
    }

    func goForward(from current: JumpEntry?) -> JumpEntry? {
        guard let target = forwardStack.popLast() else { return nil }
        if let current { push(current, onto: &backStack) }
        return target
    }

    func clear() {
        backStack.removeAll()
        forwardStack.removeAll()
    }

    private func push(_ entry: JumpEntry, onto stack: inout [JumpEntry]) {
        if let last = stack.last, isSameLocation(last.position, entry.position) {
            stack[stack.count - 1] = entry
            return
        }
        stack.append(entry)
        if stack.count > Self.maxEntries {
            stack.removeFirst(stack.count - Self.maxEntries)
        }
    }

    private func isSameLocation(_ lhs: ReadingPosition, _ rhs: ReadingPosition) -> Bool {
        lhs.chapter == rhs.chapter && lhs.offset == rhs.offset
    }
}
