import ReaderKit
import SwiftUI

private struct PreviewApplication: App {
    var body: some Scene {
        Window("UeoRead · 模型选择预览", id: "models") { ModelPreview() }
            .windowResizability(.contentSize)
    }
}

@main
enum UeoRead {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains("--preview-models") ||
            Bundle.main.bundleIdentifier != "org.ueoread.native" {
            PreviewApplication.main()
        } else {
            MacReaderApplication.run()
        }
    }
}
