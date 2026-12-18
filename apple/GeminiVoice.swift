import SwiftUI

#if os(macOS)
  import AppKit
  final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  }
#endif

let ink = Color(red: 0.042, green: 0.067, blue: 0.096)
let mint = Color(red: 0.41, green: 0.94, blue: 0.83)
let secondaryInk = Color(red: 0.66, green: 0.72, blue: 0.78)

#if !APP_TEST
  @main
#endif
struct GeminiVoice: App {
  #if os(macOS)
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
  #endif
  var body: some Scene {
    #if os(macOS)
      Window("声途 · Gemini Live", id: "main") {
        Dashboard().frame(minWidth: 440, minHeight: 635)
      }.defaultSize(width: 484, height: 712).windowStyle(.hiddenTitleBar)
    #else
      WindowGroup { Dashboard() }
    #endif
  }
}

struct Signal: View {
  let moving: Bool
  let level: Double
  let color: Color
  var body: some View {
    TimelineView(.animation(minimumInterval: 0.05, paused: !moving)) { time in
      let t = moving ? time.date.timeIntervalSinceReferenceDate * 4 : 0
      Canvas { ctx, size in
        let d = min(size.width, size.height)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        for s in [0.98, 0.82, 0.67] {
          let r = d * s / 2
          let circle = Path(
            ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
          ctx.stroke(circle, with: .color(color.opacity((1.04 - s) * 0.79)), lineWidth: 1)
        }
        for i in -9...9 {
          let x = Double(i)
          let h =
            (0.035 + (0.40 - abs(x) * 0.039) * (0.27 + 0.73 * abs(cos(t * 0.86 + x * 0.64)))
              * (0.72 + level * 0.5))
            * d
          let rect = CGRect(
            x: center.x + d * x * 0.026 - d * 0.007, y: center.y - h / 2, width: d * 0.014,
            height: h)
          let wave = Path(roundedRect: rect, cornerRadius: d * 0.007)
          ctx.fill(wave, with: .color(color.opacity(0.96 - abs(x) * 0.045)))
        }
      }
    }
    .background(
      RadialGradient(
        colors: [color.opacity(0.18), color.opacity(0)], center: .center, startRadius: 5,
        endRadius: 107)
    )
    .clipShape(Circle())
    .accessibilityHidden(true)
  }
}

struct Dashboard: View {
  #if os(iOS)
    @ObservedObject var launch = LaunchRequest.shared
    private func runRequest() {
      guard scene == .active, launch.consume(), !chat.busy, !chat.settings else { return }
      chat.start()
    }
  #endif
  @StateObject var chat = Conversation()
  @Environment(\.scenePhase) private var scene
  var color: Color {
    if chat.muted { return .orange }
    return chat.phase == .answering || chat.phase == .preview
      ? Color(red: 0.62, green: 0.75, blue: 1) : mint
  }
  var status: String {
    if chat.muted && chat.phase == .listening { return "麦克风已静音" }
    switch chat.phase {
    case .idle: return chat.hasKey ? "准备好对话了" : "你好，我是声途"
    case .connecting: return "正在连接…"
    case .listening: return "我在听"
    case .answering: return "正在回答"
    case .preview: return "本机试听"
    }
  }
  var hint: String {
    if !chat.note.isEmpty { return chat.note }
    switch chat.phase {
    case .idle: return chat.hasKey ? "点击下方按钮，说出你的问题。" : "填入 Gemini API Key，或先试听设备声音。"
    case .connecting: return "正在准备音频和加密连接。"
    default: return chat.route
    }
  }
  var body: some View {
    GeometryReader { layout in
      let compact = layout.size.height < 640
      let wide = layout.size.height < 405
      VStack(spacing: compact ? 10 : 18) {
        HStack(spacing: 11) {
          Image(systemName: "waveform").font(.title2.bold()).foregroundStyle(mint)
          Text("声途").font(.title2.bold())
          Text("Gemini Live").font(.callout).foregroundStyle(secondaryInk)
          Spacer()
          Button {
            chat.settings = true
          } label: {
            Image(systemName: "slider.horizontal.3").font(.title3)
              .frame(width: 44, height: 44).background(.white.opacity(0.07), in: Circle())
          }.disabled(chat.busy).accessibilityLabel("设置")
        }
        if !wide {
          Spacer(minLength: 0)
          Signal(moving: chat.busy && !chat.muted, level: chat.meter, color: color)
            .frame(width: compact ? 152 : 236, height: compact ? 152 : 236)
        }
        VStack(spacing: 7) {
          Text(status).font(.system(size: compact ? 24 : 29, weight: .semibold, design: .rounded))
          Text(hint).font(.callout).foregroundStyle(chat.note.isEmpty ? secondaryInk : color)
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        if chat.heard.isEmpty && chat.answer.isEmpty && !chat.busy && !wide {
          Spacer(minLength: 0)
          HStack(spacing: 18) {
            Label("麦克风关闭", systemImage: "mic.slash")
            Capsule().fill(secondaryInk.opacity(0.45)).frame(width: 1, height: 13)
            Label("尚未连接", systemImage: "network")
          }.font(.callout).foregroundStyle(secondaryInk)
          Spacer(minLength: 0)
        } else if !wide || !chat.heard.isEmpty || !chat.answer.isEmpty {
          ScrollViewReader { proxy in
            ScrollView {
              VStack(alignment: .leading, spacing: 9) {
                if chat.heard.isEmpty && chat.answer.isEmpty {
                  Label(
                    chat.live ? "对话转写会显示在这里" : "麦克风关闭",
                    systemImage: chat.live ? "text.bubble" : "mic.slash"
                  )
                  .foregroundStyle(secondaryInk).font(.callout).padding(.vertical, 8)
                }
                if !chat.heard.isEmpty {
                  Text("你").font(.caption.bold()).foregroundStyle(secondaryInk)
                  Text(chat.heard).font(.body)
                }
                if !chat.answer.isEmpty {
                  Text(chat.phase == .preview || chat.note.hasPrefix("试听") ? "系统试听" : "Gemini")
                    .foregroundStyle(mint).font(.caption.bold())
                  Text(chat.answer).font(.body).lineSpacing(4)
                }
                Color.clear.frame(height: 1).id("end")
              }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(
                .horizontal, 16
              ).padding(.top, 12)
            }
            .onChange(of: chat.answer) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: chat.heard) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 18))
        } else {
          Spacer(minLength: 0)
        }
        HStack(spacing: 12) {
          if chat.live {
            Button {
              chat.toggleMute()
            } label: {
              Image(systemName: chat.muted ? "mic.slash.fill" : "mic.fill").font(.title3)
                .frame(width: 55, height: 55).background(.white.opacity(0.09), in: Circle())
            }.accessibilityLabel(chat.muted ? "取消静音" : "静音")
          }
          if chat.phase == .answering {
            Button {
              chat.skip()
            } label: {
              Text("打断").font(.headline).frame(width: 76, height: 55)
                .background(.white.opacity(0.09), in: Capsule())
            }
          }
          Button {
            chat.busy ? chat.stop() : chat.start()
          } label: {
            Label(
              chat.busy ? "结束" : (chat.hasKey ? "开始对话" : "配置密钥"),
              systemImage: chat.busy ? "stop.fill" : (chat.hasKey ? "mic.fill" : "key.fill")
            )
            .font(.headline).foregroundStyle(ink).frame(maxWidth: .infinity, minHeight: 55)
            .background(chat.busy ? Color(red: 1, green: 0.60, blue: 0.55) : mint, in: Capsule())
          }
        }
        if !wide {
          HStack {
            if chat.busy {
              Text(
                chat.live
                  ? String(
                    format: "%02d:%02d  ·  已完成 %d / %d 轮", chat.elapsed / 60, chat.elapsed % 60,
                    chat.turns, LiveWire.turns) : chat.phase.rawValue
              )
              .monospacedDigit()
            } else {
              Button {
                chat.preview()
              } label: {
                Label("本机试听", systemImage: "speaker.wave.2")
              }.foregroundStyle(mint)
              Spacer()
              if !chat.heard.isEmpty || !chat.answer.isEmpty {
                Button {
                  chat.reset()
                } label: {
                  Label("清除记录", systemImage: "trash")
                }
              } else {
                Text("每次最多 2 分钟 · 4 轮")
              }
            }
          }.font(.callout).foregroundStyle(secondaryInk).frame(height: 28)
        }
      }
      .frame(maxWidth: 620).padding(.horizontal, compact ? 18 : 26).padding(
        .vertical, compact ? 10 : 22
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(
      LinearGradient(
        colors: [Color(red: 0.055, green: 0.105, blue: 0.135), ink], startPoint: .topLeading,
        endPoint: .bottom
      ).ignoresSafeArea()
    )
    .foregroundStyle(.white).buttonStyle(.plain).preferredColorScheme(.dark)
    .sheet(isPresented: $chat.settings) { Preferences(chat: chat) }
    .onAppear { chat.restore() }
    #if os(iOS)
      .onChange(of: launch.request, initial: true) { _, _ in runRequest() }
    #endif
    .onDisappear { if chat.busy { chat.stop() } }
    .onChange(of: scene) { _, state in
      #if os(iOS)
        if state == .active { runRequest() }
        if state == .background && chat.busy { chat.stop("已进入后台，对话已结束。") }
      #endif
    }
  }
}

struct Preferences: View {
  @ObservedObject var chat: Conversation
  @Environment(\.dismiss) var dismiss
  @State private var key = ""
  @State private var remember = false
  @State private var bluetooth = true
  @State private var issue = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack {
        Text("语音设置").font(.title2.bold())
        Spacer()
        Button("取消") { dismiss() }
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Text("Gemini API Key").font(.headline)
          SecureField("在此粘贴密钥", text: $key).textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
          Link(
            "从 Google AI Studio 获取密钥 ↗",
            destination: URL(string: "https://aistudio.google.com/apikey")!)
          Toggle("保存在本机钥匙串", isOn: $remember)
          #if os(iOS)
            Toggle("优先使用蓝牙通话设备", isOn: $bluetooth)
            Text("若系统未提供蓝牙通话通道，可能会使用手机麦克风。开始后请确认屏幕上的音频设备。").foregroundStyle(.secondary)
          #endif
          Divider()
          Text("在线对话会把语音发送给 Google，可能产生 API 费用。转写仅保留在当前窗口。请在停车后设置和测试。")
          Text("当前版本仅支持语音问答，不控制车辆。单次限制无法替代 Google 项目消费上限。").foregroundStyle(.secondary)
          Link("查看支持地区与服务条件 ↗", destination: URL(string: "https://aistudio.google.com/docs/terms")!)
          if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
      HStack {
        if chat.hasKey {
          Button("移除密钥", role: .destructive) {
            key = ""
            remember = false
            save()
          }
        }
        Spacer()
        Button("完成") { save() }.buttonStyle(.borderedProminent).disabled(
          key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }.padding(24).preferredColorScheme(.dark)
      #if os(macOS)
        .frame(width: 435, height: 460)
      #endif
      .onAppear {
        key = chat.key
        remember = chat.remember
        bluetooth = chat.bluetooth
      }
  }
  private func save() {
    let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.contains(where: { $0.isWhitespace }) || value.count > 512 {
      issue = "密钥格式异常，请重新粘贴。"
      return
    }
    if (remember || chat.remember) && !Vault.store(remember ? value : "") {
      issue = "钥匙串操作失败。请检查授权或取消保存。"
      return
    }
    chat.key = value
    chat.remember = remember
    chat.bluetooth = bluetooth
    chat.reset()
    dismiss()
  }
}
