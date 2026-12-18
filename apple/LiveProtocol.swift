import Foundation

enum LiveError: LocalizedError {
  case note(String)
  var errorDescription: String? {
    switch self {
    case .note(let message): return message
    }
  }
}

enum LiveWire {
  static let model = "gemini-live-1"
  static let limit = 120
  static let turns = 4
  static let endpoint = URL(
    string:
      "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
  )!
  static func encode(_ object: [String: Any]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
  }

  static func setup() throws -> String {
    try encode([
      "setup": [
        "model": "models/" + model,
        "generationConfig": ["responseModalities": ["AUDIO"]],
        "systemInstruction": [
          "parts": [
            [
              "text":
                "你是 Gemini 中文语音助手。用普通话简洁、自然地回答，通常一两句。你无法看到周围、定位、查询车辆或操控设备。不要假装完成操作。"
            ]
          ]
        ],
        "inputAudioTranscription": [String: String](),
        "outputAudioTranscription": [String: String](),
      ]
    ])
  }
  static func audio(_ pcm: Data) throws -> String {
    try encode([
      "realtimeInput": [
        "audio": ["data": pcm.base64EncodedString(), "mimeType": "audio/pcm;rate=16000"]
      ]
    ])
  }
  enum Event: Equatable {
    case ready, interrupted, finish
    case heard(String), text(String), sound(Data)
  }
  static func parse(_ data: Data) throws -> [Event] {
    typealias Object = [String: Any]
    guard let obj = try JSONSerialization.jsonObject(with: data) as? Object else {
      throw LiveError.note("服务返回了无法识别的消息。")
    }
    if let error = obj["error"] as? Object {
      switch error["code"] as? Int {
      case 400, 401, 403: throw LiveError.note("请检查 API Key、模型访问权限和服务地区。")
      case 429: throw LiveError.note("已达到用量或请求上限，请在 AI Studio 查看额度。")
      default: throw LiveError.note("Gemini 暂时不可用，请稍后重试。")
      }
    }
    if obj["goAway"] != nil { throw LiveError.note("服务端即将关闭本次会话，请重新开始。") }
    if obj["setupComplete"] != nil { return [.ready] }
    guard let content = obj["serverContent"] as? Object else { return [] }
    var events: [Event] = []
    if content["interrupted"] as? Bool == true { events.append(.interrupted) }
    if let heard = (content["inputTranscription"] as? Object)?["text"] as? String {
      events.append(.heard(heard))
    }
    if !events.contains(.interrupted) {
      if let text = (content["outputTranscription"] as? Object)?["text"] as? String {
        events.append(.text(text))
      }
      let turn = content["modelTurn"] as? Object
      for part in (turn?["parts"] as? [Object]) ?? [] {
        guard let blob = part["inlineData"] as? Object else { continue }
        let mime = (blob["mimeType"] as? String ?? "").lowercased().replacingOccurrences(
          of: " ", with: "")
        guard ["audio/pcm;rate=24000", "audio/pcm"].contains(mime),
          let b64 = blob["data"] as? String, let audio = Data(base64Encoded: b64),
          !audio.isEmpty, audio.count.isMultiple(of: 2)
        else {
          throw LiveError.note("语音格式不受支持，已停止播放。")
        }
        events.append(.sound(audio))
      }
    }
    if content["turnComplete"] as? Bool == true { events.append(.finish) }
    return events
  }
}
