import AVFoundation
import AppKit
import Carbon

struct MessageRequest {
  let recipient: String, body: String, send: Bool
  static func parse(_ text: String) -> MessageRequest? {
    let pattern =
      #"(?i)^(draft|send|text|message)(?: (?:a |an )?(?:imessage|message|text))?(?: to)? (.{1,90}?)(?:\s*:\s+| saying | that says )(.+)$"#
    guard let m = text.wholeMatch(of: try! Regex(pattern)),
      let name = m[2].substring, let body = m[3].substring
    else { return nil }
    return MessageRequest(
      recipient: String(name).trimmingCharacters(in: .whitespaces), body: String(body),
      send: m[1].substring?.lowercased() != "draft")
  }
  var address: String? {
    if recipient.range(
      of: #"^\+[1-9][0-9]{6,14}$|^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$"#,
      options: .regularExpression) != nil
    {
      return recipient
    }
    return nil
  }
  var draft: String { "Draft for \(recipient)\n\(body)" }
  var review: String { "Send one iMessage to \(recipient)?\n\(body)" }

  // Constant script. Both arguments are Apple event data, never source.
  static let source = """
    on dispatchMessage(destination, contentText)
      tell application id "com.apple.MobileSMS"
        set servicesList to every account whose service type is iMessage and enabled is true
        if (count of servicesList) is not 1 then return "account"
        set targetAccount to item 1 of servicesList
        set targetPerson to participant destination of targetAccount
        if (handle of targetPerson as text) is not destination then return "address"
        send contentText to targetPerson
        return "accepted"
      end tell
    end dispatchMessage
    """
  @MainActor func submit() async throws -> String {
    guard send, address != nil else { throw Issue("An exact iMessage address is required.") }
    try Task.checkCancellation()
    let id = "com.apple.MobileSMS"
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
      throw Issue("Messages was not found on this Mac.")
    }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    try Task.checkCancellation()
    let status = await Task.detached {
      let target = NSAppleEventDescriptor(bundleIdentifier: id)
      return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true)
    }.value
    try Task.checkCancellation()
    if status == errAEEventNotPermitted { throw Issue(Access.messages) }
    guard status == noErr else {
      throw Issue(
        "Couldn’t check Messages automation (macOS error \(status)). No message was submitted.")
    }
    guard send, let address, let script = NSAppleScript(source: Self.source) else {
      throw Issue(
        "Use an exact iMessage email or international number including + and country code.")
    }
    let event = NSAppleEventDescriptor(
      eventClass: AEEventClass(kASAppleScriptSuite),
      eventID: AEEventID(kASSubroutineEvent), targetDescriptor: nil,
      returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
    )
    event.setParam(
      NSAppleEventDescriptor(string: "dispatchmessage"), forKeyword: AEKeyword(keyASSubroutineName))
    let args = NSAppleEventDescriptor.list()
    args.insert(NSAppleEventDescriptor(string: address), at: 1)
    args.insert(NSAppleEventDescriptor(string: body), at: 2)
    event.setParam(args, forKeyword: AEKeyword(keyDirectObject))
    try Task.checkCancellation()
    var error: NSDictionary?
    let reply = script.executeAppleEvent(event, error: &error).stringValue
    if let error {
      if error[NSAppleScript.errorNumber] as? Int == -1743 { throw Issue(Access.messages) }
      throw Issue(
        "Messages didn’t confirm the send (\(error[NSAppleScript.errorNumber] ?? "unknown error")). Check the conversation before retrying."
      )
    }
    guard reply == "accepted" else {
      throw Issue(
        "Check the exact recipient and make sure one iMessage account is enabled. No send confirmed."
      )
    }
    return "Messages accepted the request for \(address). Delivery hasn’t been verified."
  }
}

struct MovieExport {
  let file: String
  let start: Double, end: Double?
  static func parse(_ text: String) -> MovieExport? {
    let pattern =
      #"(?i)^(trim|export) (last video|last download|(?:~?/|"(?:~?/)).+?\.(?:mov|mp4|m4v)"?)(?: from ([0-9.]+)s? to ([0-9.]+)(?:s| seconds)?)?(?: as mp4)?$"#
    guard let m = text.wholeMatch(of: try! Regex(pattern)), let name = m[2].substring else {
      return nil
    }
    let start = m[3].substring.map { Double($0) ?? -1 } ?? 0
    let end = m[4].substring.map { Double($0) ?? -1 }
    guard end != nil || m[1].substring?.lowercased() == "export" else { return nil }
    return MovieExport(
      file: String(name).trimmingCharacters(in: CharacterSet(charactersIn: "\"")), start: start,
      end: end)
  }
  func save(last: URL?, to directory: URL = VideoSaver.folder) async throws -> URL {
    let source: URL
    if file.lowercased().hasPrefix("last ") {
      guard let last else {
        throw Issue("No video saved in this session. Supply the full movie path.")
      }
      source = last
    } else {
      source = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
    }
    do {
      let handle = try FileHandle(forReadingFrom: source)
      try handle.close()
    } catch { throw Access.fileError(error, at: source) }
    let asset = AVURLAsset(url: source)
    let duration = try await asset.load(.duration).seconds
    let limit = end ?? duration
    guard start.isFinite, limit.isFinite, start >= 0, limit > start, limit <= duration,
      !(try await asset.load(.hasProtectedContent)), try await asset.load(.isExportable),
      !(try await asset.loadTracks(withMediaType: .video)).isEmpty
    else {
      throw Issue("Check the time range in seconds and choose an exportable, unprotected movie.")
    }
    let audio = !(try await asset.loadTracks(withMediaType: .audio)).isEmpty
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".mp4")
    defer { try? FileManager.default.removeItem(at: url) }
    guard
      let export = AVAssetExportSession(
        asset: asset, presetName: AVAssetExportPresetHighestQuality),
      export.supportedFileTypes.contains(.mp4)
    else { throw Issue("MP4 export is unavailable for this movie.") }
    export.outputURL = url
    export.outputFileType = .mp4
    export.timeRange = CMTimeRange(
      start: CMTime(seconds: start, preferredTimescale: 600),
      end: CMTime(seconds: limit, preferredTimescale: 600))
    try Task.checkCancellation()
    await withTaskCancellationHandler {
      await export.export()
    } onCancel: {
      export.cancelExport()
    }
    try Task.checkCancellation()
    guard export.status == .completed else { throw export.error ?? Issue("Export failed.") }
    let output = AVURLAsset(url: url)
    let seconds = try await output.load(.duration).seconds
    let hasAudio = !(try await output.loadTracks(withMediaType: .audio)).isEmpty
    guard seconds > 0, abs(seconds - (limit - start)) < 0.15, try await output.load(.isPlayable),
      !(try await output.loadTracks(withMediaType: .video)).isEmpty, !audio || hasAudio
    else { throw Issue("The exported movie failed duration or track verification.") }
    try Task.checkCancellation()
    return try VideoSaver.publish(
      url, title: source.deletingPathExtension().lastPathComponent + " edit", to: directory)
  }
}
