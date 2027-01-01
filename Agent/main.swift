import Darwin
import Foundation

func emit(_ value: Object) throws {
  try FileHandle.standardOutput.write(contentsOf: Data((try encode(value) + "\n").utf8))
}

func run() throws {
  let fs = FileManager.default
  let folder = fs.temporaryDirectory.appendingPathComponent("JetDive-" + UUID().uuidString)
  try fs.createDirectory(
    at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? fs.removeItem(at: folder) }
  if CommandLine.arguments.count > 1 {
    guard let cli = CLI(rawValue: CommandLine.arguments[1]) else { throw Failure.invalid }
    try emit(cli.probe(in: folder))
    return
  }
  let conversation = Conversation(in: folder)
  defer { conversation.close() }
  while let line = readLine() {
    do {
      guard let request = object(line) else { throw Failure.invalid }
      try emit(conversation.respond(request))
    } catch Failure.disconnected {
      return
    } catch {
      conversation.close()
      try emit(Planner.report(error))
    }
  }
}

signal(SIGPIPE, SIG_IGN)
umask(0o077)
do { try run() } catch { exit(1) }
