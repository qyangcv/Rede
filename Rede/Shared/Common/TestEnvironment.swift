#if REDE_TESTING
import SwiftData
import SwiftUI

nonisolated enum TestEnvironment {
    enum Action: String {
        case seed, resume, cleanup
    }

    static let action: Action = {
        guard let name = ProcessInfo.processInfo.environment["REDE_TEST_ACTION"],
              let action = Action(rawValue: name) else {
            fatalError("Invalid REDE_TEST_ACTION")
        }
        return action
    }()

    static let root: URL = {
        guard let value = ProcessInfo.processInfo.environment["REDE_TEST_SESSION"],
              let session = UUID(uuidString: value) else {
            fatalError("Invalid REDE_TEST_SESSION")
        }
        return URL.temporaryDirectory.appending(components: "Rede-Tests", session.uuidString,
                                                directoryHint: .isDirectory)
    }()

    @MainActor
    static func progress(chapter: String?, page: PageInfo) -> String {
        "\(chapter ?? "") 第 \(page.page + 1) 页，共 \(page.pageCount) 页，\(page.excerpt)"
    }

    @MainActor
    static func prepare() {
        let domain = "dev.qyang.Rede.testing"
        precondition(Bundle.main.bundleIdentifier == domain)
        switch action {
        case .seed:
            precondition(!FileManager.default.fileExists(atPath: root.path))
            UserDefaults.standard.removePersistentDomain(forName: domain)
            let settings = Settings.shared
            settings.iCloudSync = false
            settings.appearance = .light
            #if os(macOS)
            settings.useMetadataTitle = true
            #else
            settings.showsStatus = false
            if !CommandLine.arguments.contains("--measure-animations") { settings.pageTransition = .none }
            #endif
        case .resume:
            precondition(FileManager.default.fileExists(atPath: AppPaths.store.path))
            if ProcessInfo.processInfo.environment["REDE_AI_SCENARIO"] == "legacy" {
                do {
                    try AIConfigurationProbe.seedLegacyAI()
                } catch {
                    fatalError("Failed to seed legacy AI settings: \(error)")
                }
            }
        case .cleanup:
            if FileManager.default.fileExists(atPath: root.path) {
                do {
                    try FileManager.default.removeItem(at: root)
                } catch {
                    fatalError("Cannot remove test session \(root): \(error)")
                }
            }
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
    }
}

struct TestLibraryView: View {
    @State private var ready = TestEnvironment.action == .resume

    var body: some View {
        if TestEnvironment.action == .cleanup {
            Text("已清理")
        } else if let scenario = ProcessInfo.processInfo.environment["REDE_AI_SCENARIO"] {
            AIConfigurationProbe(scenario: scenario)
        } else {
            #if os(macOS)
            if let scenario = ProcessInfo.processInfo.environment["REDE_PDF_SCENARIO"] {
                PdfConversionProbe(scenario: scenario)
            } else {
                library
            }
            #else
            library
            #endif
        }
    }

    @ViewBuilder private var library: some View {
        if ready {
            LibraryView()
                .modelContainer(.library)
        } else {
            ProgressView()
                .task {
                    do {
                        let context = ModelContainer.library.mainContext
                        let category = try BookCategories.create(
                            named: "沿海城市与古代航海路线的历史地理研究资料汇编", in: context)
                        try await BookImporter.importBook(from: fixture("Large", "txt"), into: context)
                        try await BookImporter.importBook(from: fixture("Sample", "epub"),
                                                          into: context, category: category)
                        ready = true
                    } catch {
                        fatalError("Cannot seed test library: \(error)")
                    }
                }
        }
    }

    private func fixture(_ name: String, _ ext: String) -> URL {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Fixtures") else {
            fatalError("Missing fixture \(name).\(ext)")
        }
        return url
    }
}
#endif
