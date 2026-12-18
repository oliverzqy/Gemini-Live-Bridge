#if os(iOS)
  import AppIntents
  import SwiftUI

  @MainActor final class LaunchRequest: ObservableObject {
    static let shared = LaunchRequest()
    @Published var request: Date?
    func consume() -> Bool {
      guard let request else { return false }
      self.request = nil
      return Date().timeIntervalSince(request) < 15
    }
  }

  struct StartConversation: AppIntent {
    static var title: LocalizedStringResource = "开始语音对话"
    static var description = IntentDescription("打开声途，使用麦克风与 Gemini 对话。需要已配置的 API Key。")
    static var openAppWhenRun: Bool { true }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @MainActor func perform() async throws -> some IntentResult {
      LaunchRequest.shared.request = Date()
      return .result()
    }
  }

  struct VoiceShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
      AppShortcut(
        intent: StartConversation(),
        phrases: ["用\(.applicationName)开始对话", "打开\(.applicationName)语音助手"], shortTitle: "开始语音对话",
        systemImageName: "waveform")
    }
  }
#endif
