import AVFoundation
import Foundation

// The converter runs on the tap's serial callback. It never touches UI state.
final class MicEncoder {
  private let target = AVAudioFormat(
    commonFormat: .pcmFormatInt16, sampleRate: 16000,
    channels: 1, interleaved: false)!
  private let converter: AVAudioConverter
  init(_ format: AVAudioFormat) throws {
    guard format.sampleRate > 0, format.channelCount > 0,
      let converter = AVAudioConverter(from: format, to: target)
    else {
      throw LiveError.note("没有可用的麦克风，请检查音频输入。")
    }
    self.converter = converter
  }
  func convert(_ source: AVAudioPCMBuffer) -> Data? {
    // Bluetooth and aggregate devices can supply much larger buffers than requested.
    // Bound converter input to avoid retaining the tail of a final oversized packet.
    if source.frameLength > 1024 {
      guard let part = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: 1024) else {
        return nil
      }
      let stride = Int(source.format.streamDescription.pointee.mBytesPerFrame)
      let src = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
      let dst = UnsafeMutableAudioBufferListPointer(part.mutableAudioBufferList)
      var all = Data()
      var offset: AVAudioFrameCount = 0
      while offset < source.frameLength {
        part.frameLength = min(1024, source.frameLength - offset)
        for index in src.indices {
          guard let into = dst[index].mData, let from = src[index].mData else { return nil }
          memcpy(into, from.advanced(by: Int(offset) * stride), Int(part.frameLength) * stride)
        }
        if let data = convert(part) { all.append(data) }
        offset += part.frameLength
      }
      return all.isEmpty ? nil : all
    }
    let capacity =
      AVAudioFrameCount(ceil(Double(source.frameLength) * 16000 / source.format.sampleRate)) + 64
    guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
      return nil
    }
    var delivered = false
    var error: NSError?
    let status = converter.convert(to: output, error: &error) { _, flags in
      if delivered {
        flags.pointee = .noDataNow
        return nil
      }
      delivered = true
      flags.pointee = .haveData
      return source
    }
    guard status != .error, error == nil, output.frameLength > 0,
      let ptr = output.int16ChannelData?[0]
    else { return nil }
    return Data(bytes: ptr, count: Int(output.frameLength) * 2)
  }
}

@MainActor final class SoundIO {
  private let engine = AVAudioEngine()
  private let player = AVAudioPlayerNode()
  private let outputFormat = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
  private var installed = false
  private var generation = 0
  private var pending = 0
  private var interruption: NSObjectProtocol?
  var onDrain: (() -> Void)?
  var onLost: (() -> Void)?
  var playing: Bool { pending > 0 }

  static func permission() async -> Bool {
    await withCheckedContinuation { answer in
      AVCaptureDevice.requestAccess(for: .audio) { answer.resume(returning: $0) }
    }
  }
  var route: String {
    #if os(iOS)
      let path = AVAudioSession.sharedInstance().currentRoute
      let ports = [path.inputs.first?.portName, path.outputs.first?.portName].compactMap { $0 }
      return ports.first == ports.last ? (ports.first ?? "系统音频") : ports.joined(separator: " → ")
    #else
      return "Mac 系统音频"
    #endif
  }

  func start(useBluetooth: Bool, send: @escaping (Data) -> Void) throws {
    #if os(iOS)
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(
        .playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
      try session.setActive(true)
      let preferred: AVAudioSession.Port = useBluetooth ? .bluetoothHFP : .builtInMic
      if let port = session.availableInputs?.first(where: { $0.portType == preferred }) {
        try session.setPreferredInput(port)
      }
    #endif
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    let encoder = try MicEncoder(format)
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: outputFormat)
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
      if let data = encoder.convert(buffer) { send(data) }
    }
    installed = true
    engine.prepare()
    try engine.start()
    interruption = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.onLost?() }
    }
  }

  static func floats(_ pcm: Data) -> AVAudioPCMBuffer? {
    let count = pcm.count / 2
    let fmt = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    guard count > 0,
      let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(count)),
      let samples = buf.floatChannelData?[0]
    else { return nil }
    buf.frameLength = AVAudioFrameCount(count)
    pcm.withUnsafeBytes { ptr in
      for i in 0..<count {
        let value = ptr.loadUnaligned(fromByteOffset: 2 * i, as: Int16.self)
        samples[i] = Float(Int16(littleEndian: value)) / 32768
      }
    }
    return buf
  }
  func play(_ pcm: Data) throws {
    guard engine.isRunning, let buffer = Self.floats(pcm) else {
      throw LiveError.note("音频设备已断开，请重新连接。")
    }
    pending += 1
    let id = generation
    player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
      Task { @MainActor in
        guard let self, id == self.generation else { return }
        self.pending -= 1
        if self.pending == 0 { self.onDrain?() }
      }
    }
    if !player.isPlaying { player.play() }
  }
  func flush() {
    generation += 1
    pending = 0
    if installed { player.stop() }
  }
  func stop() {
    if let interruption { NotificationCenter.default.removeObserver(interruption) }
    interruption = nil
    flush()
    if installed {
      engine.inputNode.removeTap(onBus: 0)
      installed = false
    }
    engine.stop()
    #if os(iOS)
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    #endif
  }
}
