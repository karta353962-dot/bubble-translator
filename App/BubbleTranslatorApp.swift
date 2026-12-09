import SwiftUI

@main
struct BubbleTranslatorApp: App {
    @StateObject private var controller = LiveTranslationController()

    var body: some Scene {
        WindowGroup {
            DevConsoleView()
                .environmentObject(controller)
                // 取得 Apple 機翻的 TranslationSession（隱形、常駐）
                .background(AppleTranslationHost())
        }
    }
}
