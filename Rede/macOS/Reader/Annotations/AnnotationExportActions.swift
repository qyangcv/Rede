import AppKit
import os

enum MacAnnotationExport {
    private static let log = Logger(subsystem: "Rede", category: "Annotation")

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func copy(_ document: AnnotationExport.Document) {
        copy(document.markdown())
    }

    static func save(_ document: AnnotationExport.Document, onError: ((String) -> Void)? = nil) {
        let data = document.data()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [AnnotationExport.contentType]
        panel.nameFieldStringValue = document.filename

        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                log.error("导出标注失败：\(error.localizedDescription, privacy: .public)")
                onError?(error.localizedDescription)
            }
        }

        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }

    static func export(_ documents: [AnnotationExport.Document], onError: ((String) -> Void)? = nil) {
        guard let first = documents.first else { return }
        if documents.count == 1 {
            save(first, onError: onError)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "导出"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        var batch = AnnotationFileExport(folder: folder)
        for document in documents {
            let filename = document.filename
            do {
                try batch.write(document.data(), named: filename)
            } catch {
                log.error("导出标注失败：\(error.localizedDescription, privacy: .public)")
                onError?("\(filename)：\(error.localizedDescription)")
            }
        }
    }
}
