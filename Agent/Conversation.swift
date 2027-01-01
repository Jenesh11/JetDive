import Foundation

final class Conversation {
  private let folder: URL
  private var rpc: RPC?
  private var stream: Channel?
  private var grokID: String?
  private var current: Settings?

  init(in folder: URL) { self.folder = folder }

  func close() {
    stream?.stop()
    stream = nil
    rpc?.channel.stop()
    rpc = nil
    current = nil
    grokID = nil
  }

  private func connect(_ s: Settings, until deadline: TimeInterval) throws -> RPC {
    if let rpc, rpc.channel.active, current?.cli == s.cli { return rpc }
    close()
    let args =
      s.cli == .codex
      ? [
        "app-server", "--listen", "stdio://", "-c", "notify=[]", "-c", "web_search=\"disabled\"",
        "--disable", "apps", "--disable", "plugins", "--disable", "shell_tool",
      ]
      : ["acp"]
    let pipe = try Channel(s.path, args, in: folder)
    let client = try RPC(pipe, codex: s.cli == .codex, until: deadline)
    rpc = client
    current = s
    return client
  }

  func respond(_ request: Object) throws -> Object {
    let s = try Settings(request)
    let now = ProcessInfo.processInfo.systemUptime
    if request["warm"] != nil {
      guard s.cli == .antigravity else { throw Failure.invalid }
      _ = try connect(s, until: now + 8)
      return ["action": "ready", "value": s.cli.rawValue]
    }
    guard let context = request["context"] as? Object, let first = request["first"] as? Bool,
      context["goal"] is String
    else { throw Failure.invalid }
    let deadline = now + 90
    if current?.cli != s.cli { close() }
    let fresh = first || current != s
    switch s.cli {
    case .pi, .grok, .claude:
      if fresh { close() }
    default:
      let reconnect = rpc?.channel.active != true
      let client = try connect(s, until: deadline)
      if fresh || reconnect { try client.begin(s, in: folder, until: deadline) }
    }
    current = s
    var prompt = try encode(context)
    for _ in 0..<2 {
      let reply = try answer(prompt, using: s, until: deadline)
      if let result = try? Planner.validate(reply) { return result }
      if let notice = Planner.notice(reply) { return notice }
      if reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        throw Failure.provider("")
      }
      prompt += "\nUse only one JSON object with action and value. No commentary."
    }
    throw Failure.invalid
  }

  private func answer(_ prompt: String, using s: Settings, until deadline: TimeInterval) throws
    -> String
  {
    switch s.cli {
    case .pi:
      let args = ["--print", "--no-tools", "--thinking", s.effort] + s.modelFlag
      let pipe = try Channel(s.path, args, in: folder)
      defer { pipe.stop() }
      try pipe.send(Planner.instructions + "\n" + prompt, until: deadline)
      return try pipe.collect(until: deadline)
    case .grok:
      let file = folder.appendingPathComponent(UUID().uuidString)
      try Data(prompt.utf8).write(to: file, options: .withoutOverwriting)
      defer { try? FileManager.default.removeItem(at: file) }
      let id = grokID ?? UUID().uuidString.lowercased()
      let session =
        grokID == nil
        ? ["--session-id", id, "--system-prompt-override", Planner.instructions] : ["--resume", id]
      let args =
        [
          "--tools", "", "--disable-web-search", "--no-memory", "--no-plan", "--no-subagents",
          "--reasoning-effort", s.effort, "--prompt-file", file.path,
        ] + session + s.modelFlag
      let pipe = try Channel(s.path, args, in: folder)
      defer { pipe.stop() }
      let reply = try pipe.collect(until: deadline)
      grokID = id
      return reply
    case .claude:
      if stream?.active != true {
        let args =
          [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json",
            "--verbose", "--tools", "", "--strict-mcp-config", "--disable-slash-commands",
            "--no-session-persistence", "--system-prompt", Planner.instructions,
            "--effort", s.effort,
          ] + s.modelFlag
        stream = try Channel(s.path, args, in: folder)
      }
      guard let stream else { throw Failure.closed }
      let packet: Object = ["type": "user", "message": ["role": "user", "content": prompt]]
      try stream.send(encode(packet), until: deadline)
      while let line = try stream.line(until: deadline) {
        guard let event = object(line), event["type"] as? String == "result" else { continue }
        guard event["is_error"] as? Bool != true else { throw Failure.provider(line) }
        return event["result"] as? String ?? ""
      }
      throw Failure.closed
    default:
      guard let rpc else { throw Failure.closed }
      return try rpc.ask(prompt, settings: s, until: deadline)
    }
  }
}
