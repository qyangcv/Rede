import Foundation
import os
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum ReaderToolState {
    static let annotationKindKey = "Rede.Reader.AnnotationKind"

    static func searchKey(_ bookID: String) -> String {
        "Rede.Reader.Search.\(bookID)"
    }

    nonisolated struct Input: Codable, Sendable {
        var text = ""
        var quote: AIQuoteAnchor?
    }

    nonisolated struct Chat: Codable, Sendable {
        enum Selection: Codable, Sendable {
            case automatic
            case new(Input)
            case conversation(String)
        }

        var selection: Selection = .automatic
        var unsent: [Input] = []
        var drafts: [String: Input] = [:]
    }

    private static let directory = AppPaths.root.appending(component: ".drafts", directoryHint: .isDirectory)
    private static let queue: DispatchQueue = {
        let queue = DispatchQueue(label: "Rede.Reader.Drafts", qos: .utility)
        #if os(macOS)
        let notification = NSApplication.willTerminateNotification
        #else
        let notification = UIApplication.didEnterBackgroundNotification
        #endif
        _ = NotificationCenter.default.addObserver(forName: notification, object: nil, queue: .main) { _ in
            queue.sync {}
        }
        return queue
    }()
    nonisolated private static let log = Logger(subsystem: "Rede", category: "ReaderToolState")

    private static func file(_ bookID: String) -> URL {
        directory.appending(component: "\(bookID).json")
    }

    static func chat(for bookID: String) -> Chat {
        let url = file(bookID)
        return queue.sync {
            do {
                return try JSONDecoder().decode(Chat.self, from: Data(contentsOf: url))
            } catch CocoaError.fileReadNoSuchFile {
                return Chat()
            } catch {
                log.error("读取会话状态失败：\(error.localizedDescription, privacy: .public)")
                return Chat()
            }
        }
    }

    static func save(_ chat: Chat, for bookID: String) {
        let url = file(bookID)
        queue.async {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(chat).write(to: url, options: .atomic)
            } catch {
                log.error("保存会话状态失败：\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    static func remove(_ bookID: String) {
        UserDefaults.standard.removeObject(forKey: searchKey(bookID))
        let url = file(bookID)
        queue.sync {
            do {
                try FileManager.default.removeItem(at: url)
            } catch CocoaError.fileNoSuchFile {
            } catch {
                log.error("删除会话状态失败：\(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
