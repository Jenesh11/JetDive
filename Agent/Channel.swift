import Darwin
import Foundation

typealias Object = [String: Any]

func encode(_ obj: Object) throws -> String {
  let data = try JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])
  return String(decoding: data, as: UTF8.self)
}

func object(_ text: String) -> Object? {
  (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? Object
}

enum Failure: Error {
  case disconnected, timeout, invalid, closed
  case provider(String)
}

// Only one request is in flight. Watch the app's pipe during reads *and* writes,
// including when a CLI is starting up and has not yet consumed any input.
final class Channel {
  private let child = Process()
  private let input = Pipe(), output = Pipe()
  private var buffer = Data()
  private let watchParent: Bool
  private var stopped = false
  var active: Bool { child.isRunning && !stopped }

  init(_ executable: String, _ arguments: [String], in folder: URL, probe: Bool = false) throws {
    watchParent = !probe
    child.executableURL = URL(fileURLWithPath: executable)
    child.currentDirectoryURL = folder
    child.arguments = arguments
    child.standardInput = input
    child.standardOutput = output
    child.standardError = probe ? output : FileHandle.nullDevice
    // CLI sign-in uses the user's profile. Keep unrelated secrets and loader settings out.
    let allowed = Set(["PATH", "HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "SHELL"])
    child.environment = ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) }
    try child.run()
    let fd = input.fileHandleForWriting.fileDescriptor
    guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) != -1 else {
      stop()
      throw Failure.closed
    }
  }

  func stop() {
    guard !stopped else { return }
    stopped = true
    endInput()
    if child.isRunning {
      child.terminate()
      for _ in 0..<12 where child.isRunning { usleep(10_000) }
      if child.isRunning { kill(child.processIdentifier, SIGKILL) }
    }
    try? output.fileHandleForReading.close()
  }

  deinit { stop() }

  func endInput() { try? input.fileHandleForWriting.close() }

  private func wait(_ fd: Int32, _ mode: Int32, until deadline: TimeInterval) throws {
    var sources = [
      pollfd(fd: fd, events: Int16(mode), revents: 0),
      pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0),
    ]
    while true {
      let remaining = deadline - ProcessInfo.processInfo.systemUptime
      guard remaining > 0 else { throw Failure.timeout }
      let count = poll(&sources, watchParent ? 2 : 1, Int32(remaining * 1000) + 1)
      if count < 0 && errno == EINTR { continue }
      if count < 0 { throw Failure.closed }
      if count == 0 { throw Failure.timeout }
      if sources[1].revents != 0 { throw Failure.disconnected }
      return
    }
  }

  func send(_ line: String, until deadline: TimeInterval) throws {
    let fd = input.fileHandleForWriting.fileDescriptor
    let packet = Data((line + "\n").utf8)
    try packet.withUnsafeBytes { bytes in
      var offset = 0
      while offset < bytes.count {
        try wait(fd, POLLOUT, until: deadline)
        let n = write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
        if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
        guard n > 0 else { throw Failure.closed }
        offset += n
      }
    }
  }

  func line(until deadline: TimeInterval) throws -> String? {
    let fd = output.fileHandleForReading.fileDescriptor
    var start = buffer.startIndex
    while true {
      if let end = buffer[start...].firstIndex(of: 10) {
        let text = String(decoding: buffer[..<end], as: UTF8.self)
        buffer.removeSubrange(...end)
        return text
      }
      guard buffer.count < 4_194_304 else { throw Failure.invalid }
      try wait(fd, POLLIN, until: deadline)
      var chunk = [UInt8](repeating: 0, count: 16384)
      let n = read(fd, &chunk, chunk.count)
      if n < 0 && errno == EINTR { continue }
      guard n >= 0 else { throw Failure.closed }
      if n == 0 {
        defer { buffer.removeAll() }
        return buffer.isEmpty ? nil : String(decoding: buffer, as: UTF8.self)
      }
      let previous = buffer.count
      buffer.append(contentsOf: chunk.prefix(n))
      start = buffer.startIndex + previous
    }
  }

  func collect(until deadline: TimeInterval) throws -> String {
    endInput()
    var lines: [String] = []
    var size = 0
    while let text = try line(until: deadline) {
      size += text.utf8.count + 1
      guard size <= 131072 else { throw Failure.invalid }
      lines.append(text)
    }
    let text = lines.joined(separator: "\n")
    while child.isRunning {
      guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.timeout }
      usleep(5000)
    }
    if child.terminationStatus != 0 { throw Failure.provider(text) }
    return text
  }
}
