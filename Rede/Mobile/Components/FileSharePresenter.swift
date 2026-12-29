import SwiftUI
import UIKit

struct SharedFile: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let folder: URL

    static func temporary(data: Data, filename: String) throws -> SharedFile {
        let folder = URL.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(component: filename)
        do {
            try data.write(to: url, options: .atomic)
            return SharedFile(url: url, folder: folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: folder)
    }
}

extension View {
    func fileSharePresenter(file: Binding<SharedFile?>) -> some View {
        background(FileShareAnchor(file: file))
    }
}

private struct FileShareAnchor: UIViewRepresentable {
    @Binding var file: SharedFile?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        guard let current = file, context.coordinator.presentedID != current.id else { return }
        guard let presenter = uiView.nearestViewController() else { return }
        context.coordinator.presentedID = current.id
        present(current, from: uiView, presenter: presenter, coordinator: context.coordinator)
    }

    private func present(
        _ current: SharedFile,
        from anchorView: UIView,
        presenter: UIViewController,
        coordinator: Coordinator
    ) {
        let activity = UIActivityViewController(activityItems: [current.url], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = anchorView
            popover.sourceRect = anchorView.bounds
        }
        activity.completionWithItemsHandler = { _, _, _, _ in
            Task { @MainActor in
                current.cleanup()
                if coordinator.presentedID == current.id {
                    coordinator.presentedID = nil
                }
                if file?.id == current.id {
                    file = nil
                }
            }
        }
        var host = presenter
        while let next = host.presentedViewController, !next.isBeingDismissed {
            host = next
        }
        if let dismissing = host.presentedViewController, let transition = dismissing.transitionCoordinator {
            transition.animate(alongsideTransition: nil) { _ in
                Task { @MainActor in
                    guard file?.id == current.id, host.presentedViewController == nil else {
                        if file?.id == current.id {
                            current.cleanup()
                            coordinator.presentedID = nil
                            file = nil
                        }
                        return
                    }
                    host.present(activity, animated: true)
                }
            }
        } else {
            host.present(activity, animated: true)
        }
    }

    final class Coordinator {
        var presentedID: UUID?
    }
}

private extension UIView {
    func nearestViewController() -> UIViewController? {
        var responder: UIResponder? = next
        while let current = responder {
            if let controller = current as? UIViewController {
                return controller
            }
            responder = current.next
        }
        return nil
    }
}
