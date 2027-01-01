import Foundation

// Both protocols send notifications between request and response. Keep the
// response ID separate from the session ID so stale messages cannot become steps.
final class RPC {
  let channel: Channel
  private let codex: Bool
  private var sequence = 0
  private var session = ""
  private var turn = ""
  private var text = ""
  private var complete = false

  init(_ channel: Channel, codex: Bool, until deadline: TimeInterval) throws {
    self.channel = channel
    self.codex = codex
    let client = ["name": "JetDive", "title": "JetDive", "version": "0.4.0"]
    var hello: Object = ["clientInfo": client]
    if codex {
      hello["capabilities"] = ["experimentalApi": false]
    } else {
      hello["protocolVersion"] = 1
      hello["clientCapabilities"] = Object()
    }
    _ = try request("initialize", hello, until: deadline)
    if codex {
      try channel.send(encode(["method": "initialized"]), until: deadline)
    }
  }

  func begin(_ settings: Settings, in folder: URL, until deadline: TimeInterval) throws {
    if codex {
      var args: Object = [
        "cwd": folder.path, "sandbox": "read-only", "approvalPolicy": "never",
        "ephemeral": true, "baseInstructions": Planner.instructions,
      ]
      if !settings.model.isEmpty { args["model"] = settings.model }
      let info = try request("thread/start", args, until: deadline)
      guard let id = (info["thread"] as? Object)?["id"] as? String, !id.isEmpty else {
        throw Failure.closed
      }
      session = id
    } else {
      let info = try request(
        "session/new", ["cwd": folder.path, "mcpServers": [Object]()], until: deadline)
      guard let id = info["sessionId"] as? String, !id.isEmpty else { throw Failure.closed }
      session = id
      if !settings.model.isEmpty {
        _ = try request(
          "session/set_model", ["sessionId": id, "modelId": settings.model], until: deadline)
      }
      // Only send a reasoning level when the server explicitly offers that setting.
      let options = info["configOptions"] as? [Object] ?? []
      for field in options where field["category"] as? String == "thought_level" {
        if let key = field["id"] as? String, let choices = field["options"] as? [Object],
          choices.contains(where: { $0["value"] as? String == settings.effort })
        {
          _ = try request(
            "session/set_config_option",
            ["sessionId": id, "configId": key, "value": settings.effort], until: deadline)
        }
      }
    }
  }

  func ask(_ prompt: String, settings: Settings, until deadline: TimeInterval) throws -> String {
    text = ""
    complete = false
    turn = ""
    if codex {
      let args: Object = [
        "threadId": session, "effort": settings.effort,
        "input": [["type": "text", "text": prompt]],
      ]
      let reply = try request("turn/start", args, until: deadline)
      turn = (reply["turn"] as? Object)?["id"] as? String ?? ""
      while !complete { _ = try receive(until: deadline) }
    } else {
      let args: Object = [
        "sessionId": session,
        "prompt": [["type": "text", "text": Planner.instructions + "\n" + prompt]],
      ]
      let reply = try request("session/prompt", args, until: deadline)
      guard reply["stopReason"] as? String == "end_turn" else { throw Failure.invalid }
    }
    return text
  }

  private func request(_ method: String, _ params: Object, until deadline: TimeInterval) throws
    -> Object
  {
    sequence += 1
    var packet: Object = ["id": sequence, "method": method, "params": params]
    if !codex { packet["jsonrpc"] = "2.0" }
    try channel.send(encode(packet), until: deadline)
    while true {
      guard let reply = try receive(until: deadline), reply["id"] as? Int == sequence else {
        continue
      }
      if let error = reply["error"] as? Object { throw Failure.provider(try encode(error)) }
      return reply["result"] as? Object ?? [:]
    }
  }

  private func receive(until deadline: TimeInterval) throws -> Object? {
    guard let line = try channel.line(until: deadline) else { throw Failure.closed }
    guard let packet = object(line) else { return nil }
    guard let method = packet["method"] as? String else { return packet }
    if let id = packet["id"] {
      var denial: Object = ["id": id]
      if !codex { denial["jsonrpc"] = "2.0" }
      if !codex && method == "session/request_permission" {
        denial["result"] = ["outcome": ["outcome": "cancelled"]]
      } else {
        denial["error"] = ["code": -32601, "message": "JetDive does not provide tools"]
      }
      try channel.send(encode(denial), until: deadline)
      return nil
    }
    guard let params = packet["params"] as? Object else { return nil }
    if codex {
      guard params["threadId"] as? String == session else { return nil }
      let item = params["turn"] as? Object
      if !turn.isEmpty, let id = (params["turnId"] ?? item?["id"]) as? String, id != turn {
        return nil
      }
      switch method {
      case "item/agentMessage/delta": text += params["delta"] as? String ?? ""
      case "item/completed":
        if let message = params["item"] as? Object, message["type"] as? String == "agentMessage",
          let final = message["text"] as? String
        {
          text = final
        }
      case "turn/completed":
        guard item?["status"] as? String == "completed" else { throw Failure.provider(line) }
        complete = true
      default: break
      }
    } else if method == "session/update", params["sessionId"] as? String == session,
      let update = params["update"] as? Object,
      update["sessionUpdate"] as? String == "agent_message_chunk",
      let content = update["content"] as? Object, content["type"] as? String == "text"
    {
      text += content["text"] as? String ?? ""
    }
    guard text.utf8.count <= 131072 else { throw Failure.invalid }
    return nil
  }
}
