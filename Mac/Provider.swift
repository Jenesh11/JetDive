import AppKit

struct Provider: Identifiable {
  let id: String, title: String, cli: String, url: String, symbol: String
  init(_ id: String, _ title: String, _ cli: String, _ url: String, _ symbol: String) {
    self.id = id
    self.title = title
    self.cli = cli
    self.url = url
    self.symbol = symbol
  }
  static let all = [
    Provider("codex", "ChatGPT", "codex", "https://developers.openai.com/codex/cli/", "command"),
    Provider(
      "claude", "Claude Code", "claude", "https://code.claude.com/docs/en/quickstart",
      "sun.max.fill"),
    Provider("antigravity", "Antigravity", "agy", "https://antigravity.google/", "mountain.2.fill"),
    Provider("cursor", "Cursor", "cursor-agent", "https://cursor.com/cli", "cube.fill"),
    Provider("opencode", "OpenCode", "opencode", "https://opencode.ai/docs/", "terminal.fill"),
    Provider("grok", "Grok", "grok", "https://x.ai/cli", "circle.slash"),
    Provider("kiro", "Kiro", "kiro-cli", "https://kiro.dev/docs/cli/", "bolt.horizontal.fill"),
    Provider("pi", "Pi", "pi", "https://pi.dev/", "function"),
  ]
}
struct Installation: Decodable {
  var path: String?
  var signed: Bool?
  var login: String
  var label: String {
    if path == nil { return "Not found" }
    return signed.map { $0 ? "Signed in" : "Signed out" } ?? "Installed"
  }
  static func quote(_ token: String) -> String {
    "'" + token.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
  func signIn(verification: Bool = false) throws {
    guard let path, FileManager.default.isExecutableFile(atPath: path) else {
      throw Issue("CLI missing. Refresh Providers.")
    }
    let args =
      verification
      ? ""
      : login.split(separator: " ").dropFirst().map { Self.quote(String($0)) }.joined(
        separator: " ")
    let script = FileManager.default.temporaryDirectory.appendingPathComponent(
      "JetDive-\(UUID().uuidString).command")
    let note =
      verification
      ? "echo 'Enter hello in Antigravity and complete the verification prompt. Then retry in JetDive.'"
      : login == "pi" ? "echo 'In Pi, enter /login and choose a provider.'" : ""
    let body = """
      #!/bin/zsh
      /bin/rm -f -- "$0"
      cd "$HOME" || exit 1
      \(note)
      exec \(Self.quote(path)) \(args)
      """
    try Data(body.utf8).write(to: script, options: .withoutOverwriting)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    guard NSWorkspace.shared.open(script) else {
      try? FileManager.default.removeItem(at: script)
      throw Issue("Couldn’t open Terminal.")
    }
  }
}
struct VerificationNeeded: Error {}
struct Issue: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
struct Step: Codable, Equatable {
  var action: String, value: String
  init(_ action: String, _ value: String) {
    self.action = action
    self.value = value
  }
}
final class PipeClient: @unchecked Sendable {
  private let task = Process(), input = Pipe(), output = Pipe()
  private let writer = DispatchQueue(label: "app.jetdive.requests")
  static var environment: [String: String] {
    let allowed = Set(["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "SHELL"])
    var env = ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    var dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    dirs += [
      ".local/bin", ".opencode/bin", ".bun/bin", ".npm-global/bin", ".grok/bin", ".antigravity/bin",
      ".kiro/bin", ".volta/bin", "Library/pnpm", ".cargo/bin",
    ].map { home + "/" + $0 }
    let nvm = home + "/.nvm/versions/node/"
    dirs += ((try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? []).sorted {
      $0.compare($1, options: .numeric) == .orderedDescending
    }.map { nvm + $0 + "/bin" }
    dirs += [
      "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS",
      "/Applications/Codex.app/Contents/Resources",
    ]
    #if TESTING
      env["PATH"] = CommandLine.arguments[1] + ":/usr/bin:/bin"
    #else
      env["PATH"] = dirs.joined(separator: ":")
    #endif
    return env
  }
  init(_ arguments: [String] = []) throws {
    guard let binary = Bundle.main.url(forAuxiliaryExecutable: "jetdive-agent") else {
      throw Issue("JetDive helper missing. Rebuild or reinstall the app.")
    }
    task.executableURL = binary
    task.arguments = arguments
    task.environment = Self.environment
    task.standardInput = input
    task.standardOutput = output
    task.standardError = FileHandle.nullDevice
    task.currentDirectoryURL = FileManager.default.temporaryDirectory
    try task.run()
  }
  static func probe(_ provider: Provider) async -> Installation? {
    await Task.detached(priority: .utility) {
      guard let client = try? PipeClient([provider.id]) else { return nil as Installation? }
      defer { client.close() }
      guard let data = try? client.output.fileHandleForReading.readToEnd() else { return nil }
      return try? JSONDecoder().decode(Installation.self, from: data)
    }.value
  }
  func send(_ request: [String: Any]) async throws -> Step {
    var data = try JSONSerialization.data(withJSONObject: request)
    data.append(10)
    let packet = data
    return try await withCheckedThrowingContinuation { continuation in
      writer.async { [self] in
        do {
          try input.fileHandleForWriting.write(contentsOf: packet)
          var line = Data()
          while line.count < 65536 {
            let part = output.fileHandleForReading.availableData
            if part.isEmpty { throw Issue("The provider stopped unexpectedly.") }
            line.append(part)
            if line.last == 10 { break }
          }
          if let dict = try JSONSerialization.jsonObject(with: line) as? [String: String],
            let error = dict["error"]
          {
            if dict["code"] == "verify" { throw VerificationNeeded() }
            throw Issue(error)
          }
          continuation.resume(returning: try JSONDecoder().decode(Step.self, from: line))
        } catch { continuation.resume(throwing: error) }
      }
    }
  }
  func close() {
    try? input.fileHandleForWriting.close()
    let process = task
    DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
      if process.isRunning { process.terminate() }
    }
  }
}
