import SwiftUI
import UIKit

/// 管理从 AppIntent、相册测试或剪贴板触发的全屏原位翻译任务
@MainActor
final class TranslationCoordinator: ObservableObject {
    static let shared = TranslationCoordinator()

    struct PendingRequest: Identifiable {
        let id = UUID()
        let image: UIImage
        let targetLanguage: TranslationLanguage
    }

    @Published var activeRequest: PendingRequest?

    private init() {}

    func openInteractiveTranslation(image: UIImage, targetLanguage: TranslationLanguage) {
        activeRequest = PendingRequest(image: image, targetLanguage: targetLanguage)
    }

    func dismiss() {
        activeRequest = nil
    }
}

@main
struct ScreenTranslateApp: App {
    @StateObject private var settings = AppSettings.shared
    @StateObject private var coordinator = TranslationCoordinator.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(settings)
                .environmentObject(coordinator)
                .fullScreenCover(item: $coordinator.activeRequest) { request in
                    InPlaceOverlayView(
                        sourceImage: request.image,
                        initialTargetLanguage: request.targetLanguage,
                        onDismiss: {
                            coordinator.dismiss()
                        }
                    )
                    .environmentObject(settings)
                }
        }
    }
}
