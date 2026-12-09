import SwiftUI

@main
struct BubbleTranslatorApp: App {
    @StateObject private var controller = LiveTranslationController()

    var body: some Scene {
        WindowGroup {
            DevConsoleView()
                .environmentObject(controller)
        }
    }
}
