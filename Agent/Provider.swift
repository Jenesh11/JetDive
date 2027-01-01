import Foundation

enum CLI: String {
  case codex, claude, antigravity, cursor, opencode, kiro, pi, grok

  var commands: [String] {
    switch self {
    case .cursor: return ["cursor-agent", "agent"]
    case .antigravity: return ["agy"]
    case .kiro: return ["kiro-cli"]
    default: return [rawValue]
    }
  }

  var executable: String? {
    let dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
    for command in commands {
      for dir in dirs where dir.hasPrefix("/") {
        let path = dir + "/" + command
        var directory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &directory),
          !directory.boolValue, FileManager.default.isExecutableFile(atPath: path)
        {
          return String(path)
        }
      }
    }
    return nil
  }

  func probe(in folder: URL) -> Object {
    let path = executable
    let command = path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? commands[0]
    let login: String
    switch self {
    case .pi: login = command
    case .claude, .opencode: login = command + " auth login"
    default: login = command + " login"
    }
    var result: Object = ["path": NSNull(), "signed": NSNull(), "login": login]
    guard let path else { return result }
    result["path"] = path
    let arguments: [String]
    switch self {
    case .codex: arguments = ["login", "status"]
    case .antigravity: arguments = ["login", "--status"]
    case .claude: arguments = ["auth", "status"]
    default: return result
    }
    do {
      let pipe = try Channel(path, arguments, in: folder, probe: true)
      defer { pipe.stop() }
      let text = try pipe.collect(until: ProcessInfo.processInfo.systemUptime + 6)
      let lower = text.lowercased()
      result["signed"] =
        (object(text)?["loggedIn"] as? Bool)
        ?? !["not logged in", "not signed in", "signed out", "unauthenticated"].contains(
          where: lower.contains)
    } catch Failure.provider {
      result["signed"] = false
    } catch {
      // A failed launch or timeout leaves the installation unverified.
    }
    return result
  }
}

struct Settings: Equatable {
  let cli: CLI, path: String, model: String, effort: String

  init(_ request: Object) throws {
    guard let id = (request["provider"] ?? request["warm"]) as? String,
      let cli = CLI(rawValue: id), let path = cli.executable
    else { throw Failure.closed }
    self.cli = cli
    self.path = path
    let value = (request["model"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard value.utf8.count <= 512, !value.hasPrefix("-"),
      value.rangeOfCharacter(from: .controlCharacters) == nil
    else { throw Failure.invalid }
    model = value
    let level = request["effort"] as? String ?? ""
    effort = ["medium", "high"].contains(level) ? level : "low"
  }

  var modelFlag: [String] { model.isEmpty ? [] : ["--model", model] }
}
