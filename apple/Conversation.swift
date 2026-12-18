import AVFoundation
import Foundation
import Security
import SwiftUI

#if os(iOS)
  import UIKit
#endif

enum Vault {
  static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.geminilivebridge.client",
      kSecAttrAccount as String: "live-api",
    ]
  }
  static func read() -> String {
    var q = query
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
      let data = item as? Data
    else { return "" }
    return String(decoding: data, as: UTF8.self)
  }
  static func store(_ key: String) -> Bool {
    if key.isEmpty {
      let result = SecItemDelete(query as CFDictionary)
      return result == errSecSuccess || result == errSecItemNotFound
    }
    var fields = [kSecValueData as String: Data(key.utf8)] as [String: Any]
    fields[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    let result = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
    if result == errSecItemNotFound {
      return SecItemAdd(query.merging(fields) { $1 } as CFDictionary, nil) == errSecSuccess
    }
    return result == errSecSuccess
  }
}

@MainActor final class Conversation: ObservableObject {
  enum Phase: String {
    case idle = "待机"
    case connecting = "连接中"
    case listening = "正在听"
    case answering = "回答中"
    case preview = "本机试听"
  }
  @Published var phase: Phase = .idle
  @Published var settings = false
  @Published var key = ""
  @Published var heard = ""
  @Published var answer = ""
  @Published var note = ""
  @Published var route = ""
  @Published var turns = 0
  @Published var elapsed = 0
  @Published var muted = false
  @Published var meter: Double = 0
  @AppStorage("preferBluetooth") var bluetooth = true
  @AppStorage("rememberKey") var remember = false
  private var socket: URLSessionWebSocketTask?
  private var session: URLSession?
  private var engine: SoundIO?
  private var stream: AsyncStream<Data>.Continuation?
  private var reader: Task<Void, Never>?
  private var sender: Task<Void, Never>?
  private var timer: Task<Void, Never>?
  private var synth: AVSpeechSynthesizer?
  private var epoch = UUID()
  private var complete = false
  private var discard = false
  private var nextTurn = false
  private var outstanding = false
  private var queued = Data()
  private var openedAt = Date()
  private var lastInput = Date()
  var live: Bool { phase == .answering || phase == .listening }
  var busy: Bool { phase != .idle }
  var hasKey: Bool { !key.isEmpty }
  func restore() { if remember && key.isEmpty { key = Vault.read() } }

  func start() {
    guard !busy else { return }
    restore()
    guard hasKey else {
      settings = true
      return
    }
    reset()
    phase = .connecting
    let id = UUID()
    epoch = id
    reader = Task { [weak self] in
      guard let self else { return }
      guard await SoundIO.permission() else {
        if id == self.epoch { self.stop("请在系统隐私设置中允许麦克风访问。") }
        return
      }
      guard id == self.epoch else { return }
      do { try await self.receive(id) } catch {
        if id == self.epoch {
          self.stop((error as? LiveError)?.errorDescription ?? "连接中断，请检查网络、服务地区和 Gemini API Key。")
        }
      }
    }
  }

  private func receive(_ id: UUID) async throws {
    var req = URLRequest(url: LiveWire.endpoint, timeoutInterval: 15)
    req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCache = nil
    let session = URLSession(configuration: config)
    self.session = session
    let ws = session.webSocketTask(with: req)
    ws.maximumMessageSize = 8_388_608
    socket = ws
    openedAt = Date()
    timer = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard let self, self.epoch == id else { return }
        let t = Int(Date().timeIntervalSince(self.openedAt))
        if self.phase == .connecting && t >= 15 {
          self.stop("连接超时，请核对网络、服务地区与密钥。")
          return
        }
        if t >= LiveWire.limit {
          self.stop("本次已到两分钟，连接已结束。")
          return
        }
        if self.live { self.elapsed = t }
      }
    }
    ws.resume()
    try await ws.send(.string(LiveWire.setup()))
    while id == epoch {
      let packet = try await ws.receive()
      guard id == epoch else { return }
      let data: Data
      switch packet {
      case .string(let value): data = Data(value.utf8)
      case .data(let value): data = value
      @unknown default: continue
      }
      for event in try LiveWire.parse(data) {
        if id != epoch { return }
        try consume(event, id, ws)
      }
    }
  }
  private func listen(_ id: UUID, _ ws: URLSessionWebSocketTask) throws {
    guard phase == .connecting else { return }
    let audio = SoundIO()
    engine = audio
    audio.onLost = { [weak self] in
      guard let self, self.epoch == id else { return }
      self.stop("系统音频设备已变化，请重新开始。")
    }
    audio.onDrain = { [weak self] in
      guard let self, self.epoch == id else { return }
      self.resumeAfterPlayback()
    }
    let queue = AsyncStream<Data>(bufferingPolicy: .bufferingNewest(16)) { stream = $0 }
    try audio.start(useBluetooth: bluetooth) { [weak self] data in
      Task { @MainActor in
        guard let self, self.epoch == id else { return }
        self.microphone(data)
      }
    }
    route = audio.route
    #if os(iOS)
      UIApplication.shared.isIdleTimerDisabled = true
    #endif
    phase = .listening
    sender = Task { [weak self] in
      do {
        for await pcm in queue {
          guard let self, self.epoch == id else { return }
          if self.muted || self.phase != .listening { continue }
          try await ws.send(.string(LiveWire.audio(pcm)))
        }
      } catch { if self?.epoch == id { self?.stop("音频发送失败，请重试。") } }
    }
  }

  private func microphone(_ data: Data) {
    guard phase == .listening, !muted, Date() > lastInput else { return }
    queued.append(data)
    while queued.count >= 1600 {
      let frame = Data(queued.prefix(1600))
      queued.removeFirst(1600)
      let maxValue = frame.withUnsafeBytes { raw in
        stride(from: 0, to: raw.count, by: 8).reduce(0) {
          max($0, abs(Int(raw.loadUnaligned(fromByteOffset: $1, as: Int16.self))))
        }
      }
      meter = min(1, Double(maxValue) / 6500)
      stream?.yield(frame)
    }
  }
  private func consume(_ event: LiveWire.Event, _ id: UUID, _ ws: URLSessionWebSocketTask) throws {
    if event == .ready {
      try listen(id, ws)
      return
    }
    if nextTurn {
      switch event {
      case .heard, .text, .sound:
        heard = ""
        answer = ""
        nextTurn = false
      default: break
      }
    }
    switch event {
    case .ready: break
    case .heard(let text): heard += text
    case .text(let text): if !discard { answer += text }
    case .sound(let data):
      guard !discard else { return }
      phase = .answering
      outstanding = true
      queued.removeAll()
      meter = 0
      try engine?.play(data)
    case .interrupted:
      engine?.flush()
      complete = false
      outstanding = false
      discard = false
      nextTurn = true
      phase = .listening
    case .finish:
      complete = true
      resumeAfterPlayback()
    }
  }

  private func resumeAfterPlayback() {
    guard complete && engine?.playing != true else { return }
    complete = false
    if outstanding || !heard.isEmpty || !answer.isEmpty { turns += 1 }
    if turns >= LiveWire.turns {
      stop("已完成四轮对话，连接已结束。")
      return
    }
    outstanding = false
    nextTurn = true
    discard = false
    phase = .listening
    lastInput = Date().addingTimeInterval(0.2)
  }

  func skip() {
    engine?.flush()
    discard = true
    phase = .listening
    lastInput = Date().addingTimeInterval(0.15)
    resumeAfterPlayback()
  }
  func toggleMute() {
    muted.toggle()
    queued.removeAll()
    meter = 0
  }
  func reset() {
    heard = ""
    answer = ""
    note = ""
    route = ""
    turns = 0
    elapsed = 0
    meter = 0
    complete = false
    discard = false
    nextTurn = false
    outstanding = false
    muted = false
    queued.removeAll()
  }
  func stop(_ reason: String = "") {
    epoch = UUID()
    stream?.finish()
    stream = nil
    reader?.cancel()
    reader = nil
    timer?.cancel()
    timer = nil
    sender?.cancel()
    sender = nil
    engine?.stop()
    engine = nil
    synth?.stopSpeaking(at: .immediate)
    synth = nil
    socket?.cancel(with: .goingAway, reason: nil)
    socket = nil
    session?.invalidateAndCancel()
    session = nil
    phase = .idle
    meter = 0
    muted = false
    route = ""
    note = reason
    queued.removeAll()
    #if os(iOS)
      UIApplication.shared.isIdleTimerDisabled = false
    #endif
  }

  func preview() {
    guard !busy else { return }
    reset()
    phase = .preview
    route = "系统语音 · 不录音"
    answer = "你好，语音助手已就绪。这是本机试听。"
    let speech = AVSpeechSynthesizer()
    synth = speech
    let sample = AVSpeechUtterance(string: answer)
    sample.voice = AVSpeechSynthesisVoice(language: "zh-CN")
    speech.speak(sample)
    let id = epoch
    timer = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 700_000_000)
      while speech.isSpeaking && !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 200_000_000)
      }
      if self?.epoch == id { self?.stop("试听结束，未调用 Gemini。") }
    }
  }
}
