import AVFoundation
import AppKit
import SwiftUI

@main struct Check {
  @MainActor static func main() async throws {
    let args = CommandLine.arguments
    guard args.count == 3, let port = UInt16(args[1]) else {
      fatalError("mock server port and PNG path required")
    }
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    let sample = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
    sample.frameLength = 4800
    for i in 0..<4800 {
      sample.floatChannelData![0][i] = Float(0.4 * sin(Double(i) * 2 * Double.pi * 440 / 48000))
    }
    let converter = try MicEncoder(format)
    let pcm = converter.convert(sample)!
    precondition((3150...3200).contains(pcm.count))
    for hz: Double in [8000, 16000, 24000, 44100, 48000] {
      let fmt = AVAudioFormat(standardFormatWithSampleRate: hz, channels: 1)!
      let n = AVAudioFrameCount(hz / 10)
      let block = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n)!
      block.frameLength = n
      block.floatChannelData![0].update(repeating: 0, count: Int(n))
      let encoder = try MicEncoder(fmt)
      let count = (0..<10).reduce(0) { v, _ in v + (encoder.convert(block)?.count ?? 0) }
      precondition((31900...32100).contains(count))
    }
    let ws = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)")!)
    ws.resume()
    try await ws.send(.string(LiveWire.setup()))
    func read() async throws -> [LiveWire.Event] {
      switch try await ws.receive() {
      case .data(let d): return try LiveWire.parse(d)
      case .string(let s): return try LiveWire.parse(Data(s.utf8))
      @unknown default: fatalError()
      }
    }
    let ready = try await read()
    precondition(ready == [.ready])
    try await ws.send(.string(LiveWire.audio(pcm)))
    let events = try await read()
    precondition(
      events.count == 4 && events[0] == .heard("测试") && events[1] == .text("你好")
        && events[3] == .finish)
    guard case .sound(let reply) = events[2], let float = SoundIO.floats(reply) else {
      fatalError()
    }
    precondition(float.frameLength == 2400 && float.floatChannelData![0][1] < 0)
    let cancelled = try await read()
    precondition(cancelled == [.interrupted])
    ws.cancel(with: .normalClosure, reason: nil)
    let bad = Data(
      #"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm","data":"AA=="}}]}}}"#
        .utf8)
    precondition((try? LiveWire.parse(bad)) == nil)
    let error = Data(#"{"error":{"code":403,"message":"secret"}}"#.utf8)
    do {
      _ = try LiveWire.parse(error)
      fatalError()
    } catch { precondition(!error.localizedDescription.contains("secret")) }
    print("Swift mock round trip, sample rates, cancellation and invalid messages OK")
    _ = NSApplication.shared
    let view = NSHostingView(rootView: Dashboard().frame(width: 484, height: 712))
    view.setFrameSize(NSSize(width: 484, height: 712))
    let window = NSWindow(
      contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = view
    window.displayIfNeeded()
    view.layoutSubtreeIfNeeded()
    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: args[2]))
  }
}
