import Foundation

nonisolated enum EditorOpenTarget: Equatable, Sendable {
    case chapter(index: Int, offset: Int?)
    case path(String, fragment: String?)
}
