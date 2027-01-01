import AVFoundation
import AppKit

enum VideoSource {
  static func command(_ text: String) -> Step? {
    let lower = text.lowercased()
    if ["stop download", "cancel download", "cancel the download", "stop downloading"].contains(
      lower)
    {
      return Step("cancelVideo", "")
    }
    guard
      lower.range(
        of: #"^(?:help me |go ahead and )?(?:download|save|convert|grab|get|fetch|export)(?:\s|$)"#,
        options: .regularExpression) != nil
    else { return nil }
    if !lower.contains("://"), !lower.contains("clipboard"), !lower.contains("playlist"),
      let match = text.wholeMatch(
        of: try! Regex(
          #"(?i)^(?:download|save|grab|get|fetch) (?:a |an |the )?(?:(?:most )?(?:viral|popular|trending) )?(?:youtube video (?:of|about|for) (.+)|(.+?) (?:vid|video)(?: from (?:youtube|yt)| on youtube))$"#
        )),
      let topic = match[1].substring ?? match[2].substring,
      !["this", "that", "current", "the", "a", "my", "open"].contains(topic.lowercased()),
      !topic.lowercased().contains("this youtube"),
      topic.count <= 140
    {
      return Step("popular", String(topic))
    }
    let link = text.split(whereSeparator: \.isWhitespace).first(where: {
      $0.lowercased().hasPrefix("https://") || $0.lowercased().hasPrefix("http://")
    }).map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".,)>\"")) }
    let video = [
      "video", "youtube", "you tube", "youtu.be", "mp4", "mp 4", "mp four", "yt to", "this clip",
      "this reel", "this short", "yt video", "yt2mp4", "yt to mp",
    ].contains(where: lower.contains)
    guard
      video || (link != nil && lower.hasPrefix("download "))
        || ["download it", "download this"].contains(lower),
      !lower.contains("mp3"), !lower.contains("audio only"), !lower.contains("playlist"),
      !lower.contains("davinci resolve"), !lower.contains("in resolve"),
      !(lower.hasPrefix("get ") && !lower.contains("mp4") && !lower.contains("download")),
      !(lower.hasPrefix("export ") && !lower.contains("youtube") && link == nil)
    else { return nil }
    if link == nil
      && ![
        "current", "clipboard", "copied", "this", "that", "the video", "it", "active tab",
        "open tab",
      ].contains(where: lower.contains)
    {
      return nil
    }
    return Step(
      "video",
      link ?? (lower.contains("clipboard") || lower.contains("copied") ? "clipboard" : "current"))
  }

  static func validate(_ text: String) throws -> URL {
    guard text.utf8.count <= 8000,
      let url = URL(
        string: text.trimmingCharacters(in: .whitespacesAndNewlines),
        encodingInvalidCharacters: false),
      url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), host.contains("."),
      !host.hasSuffix(".local"), !host.hasSuffix(".localhost"), url.user == nil,
      url.password == nil,
      url.port == nil || url.port == 443
    else { throw Issue("Paste a public HTTPS video link in Video downloads.") }
    if host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com") {
      let id =
        host == "youtu.be"
        ? url.pathComponents.dropFirst().first
        : (url.path == "/watch"
          ? URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: {
            $0.name == "v"
          })?.value
          : (["/shorts/", "/embed/", "/live/"].contains(where: url.path.hasPrefix)
            ? url.pathComponents.dropFirst(2).first : nil))
      guard let id, id.range(of: #"^[a-zA-Z0-9_-]{11}$"#, options: .regularExpression) != nil,
        let video = URL(string: "https://www.youtube.com/watch?v=" + id)
      else { throw Issue("Open one YouTube video first, or paste its link in Video downloads.") }
      return video
    }
    return url
  }

  static func website(_ template: String, video: URL) -> URL? {
    guard template.components(separatedBy: "{url}").count == 2,
      let link = video.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
      let base = URL(string: template.replacingOccurrences(of: "{url}", with: "test")),
      let url = try? validate(template.replacingOccurrences(of: "{url}", with: link)),
      base.host == url.host, url.query?.contains(link) == true
    else { return nil }
    return url
  }

  static func current(_ app: NSRunningApplication?) async throws -> URL {

    guard let id = app?.bundleIdentifier?.lowercased(), let pid = app?.processIdentifier,
      [
        "com.apple.safari", "com.google.chrome", "com.brave.browser", "company.thebrowser.browser",
        "org.mozilla.firefox", "com.microsoft.edgemac", "com.vivaldi.vivaldi",
        "com.operasoftware.opera", "com.openai.atlas",
      ].contains(id)
    else {
      throw Issue(
        "Switch to the browser tab playing the video, or paste its link in Video downloads.")
    }
    guard AXIsProcessTrusted() else {
      throw Issue(Access.accessibility + " Or paste the link in Video downloads.")
    }
    let address = await Task.detached(priority: .userInitiated) { () -> String? in
      let browser = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(browser, 0.15)
      guard
        let raw = Control.read(browser, "AXFocusedWindow") ?? Control.read(browser, "AXMainWindow"),
        CFGetTypeID(raw) == AXUIElementGetTypeID()
      else { return nil }
      let window = raw as! AXUIElement
      if let doc = Control.read(window, "AXDocument") as? String, doc.hasPrefix("https://") {
        return doc
      }
      var queue = [window]
      var i = 0
      let deadline = Date().addingTimeInterval(1.2)
      while i < queue.count && i < 250 && Date() < deadline {
        let e = queue[i]
        i += 1
        guard !Control.secure(e), Control.read(e, "AXHidden") as? Bool != true else { continue }
        let role = Control.read(e, "AXRole") as? String
        if role == "AXWebArea" {
          if let u = Control.read(e, "AXURL") as? URL, u.scheme == "https" {
            return u.absoluteString
          }
          continue
        }
        if role == "AXTextField" || role == "AXComboBox" {
          let label = Control.name(e).lowercased()
          if ["address", "location", "smart search"].contains(where: label.contains),
            let value = Control.read(e, "AXValue") as? String, !value.contains(" ")
          {
            return value.contains("://") ? value : "https://" + value
          }
        }
        if let rows = Control.read(e, "AXChildren") as? [AXUIElement] {
          queue.append(contentsOf: rows.prefix(60))
        }
      }
      return nil
    }.value
    guard let address else {
      throw Issue("The tab address wasn’t available. Paste its link in Video downloads.")
    }
    return try validate(address)
  }
}

enum VideoSaver {
  static let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("JetDive", isDirectory: true)
  static let tools = Bundle.main.resourceURL!.appendingPathComponent("Video")
  static let packages = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("JetDive/Video-2026.12.12", isDirectory: true)
  static var packagesInstalled: Bool {
    ["yt_dlp", "yt_dlp_ejs"].allSatisfy { name in
      FileManager.default.isReadableFile(atPath: packages.appendingPathComponent(name + "/__init__.py").path)
    }
  }
  static let paths =
    [".local/bin", ".pyenv/shims"].map {
      FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent($0).path
    } + ["/opt/homebrew/bin", "/usr/local/bin"]
    + ((try? FileManager.default.contentsOfDirectory(
      atPath: "/Library/Frameworks/Python.framework/Versions")) ?? []).sorted(by: >).map {
      "/Library/Frameworks/Python.framework/Versions/" + $0 + "/bin"
    }
  static func binary(_ name: String) -> String? {
    paths.map { $0 + "/" + name }.first(where: FileManager.default.isExecutableFile(atPath:))
  }
  struct Status: Decodable {
    var link: String?, channel: String?, license: String?, views: Int?, compared: Int?,
      stage: String?, duration: Double?
    var error: String?, title: String?, files: [String]?, percent: Int?, part: Int?, mb: Int?
  }
  typealias Update = @MainActor @Sendable (String) -> Void

  static func fetch(
    _ source: URL, folder: URL, alternate: Bool, popular: Bool = false, update: @escaping Update
  )
    async throws -> Status
  {
    guard packagesInstalled else {
      throw Issue("Run Scripts/setup-video.sh from the JetDive source folder to enable downloads.")
    }
    guard let python = binary("python3") else {
      throw Issue("Install Python 3.10 or newer to save videos.")
    }
    let process = Process()
    let input = Pipe()
    process.executableURL = URL(fileURLWithPath: python)
    process.arguments = [
      "-I", "-S", "-B", tools.appendingPathComponent("save.py").path,
      popular ? "popular" : alternate ? "alternate" : "primary", packages.path,
    ]
    process.environment = [
      "PATH": (paths + ["/usr/bin", "/bin"]).joined(separator: ":"), "HOME": folder.path,
      "LANG": "en_US.UTF-8", "TMPDIR": folder.path,
    ]
    process.currentDirectoryURL = folder
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.standardInput = input
    let status = folder.appendingPathComponent("status.json")
    func read() -> Status? {
      guard let data = try? Data(contentsOf: status) else { return nil }
      return try? JSONDecoder().decode(Status.self, from: data)
    }
    try Task.checkCancellation()
    try process.run()
    defer { if process.isRunning { process.terminate() } }
    try input.fileHandleForWriting.write(contentsOf: Data((source.absoluteString + "\n").utf8))
    try input.fileHandleForWriting.close()
    let deadline = Date().addingTimeInterval(3600)
    while process.isRunning {
      try await Task.sleep(nanoseconds: 250_000_000)
      guard Date() < deadline else { throw Issue("Download timed out.") }
      if let stage = read()?.stage { await update(stage) }
      if let state = read(), let mb = state.mb {
        let amount = state.percent.map { "\($0)%" } ?? "\(mb) MB"
        await update((state.part == 1 ? "Saving audio" : "Saving video") + " · " + amount)
      }
    }
    try Task.checkCancellation()
    guard let state = read() else {
      throw Issue(
        "The video tool couldn’t start. Check Python 3.10+ and run Scripts/setup-video.sh.")
    }
    if process.terminationStatus != 0 && state.error == nil { throw Issue("Download interrupted.") }
    return state
  }

  static func assemble(_ tracks: [URL], into output: URL) async throws {
    guard (1...2).contains(tracks.count) else { throw Issue("No video stream.") }
    let picture = AVURLAsset(url: tracks[0])
    let sound = tracks.count == 2 ? AVURLAsset(url: tracks[1]) : picture
    guard let v = try await picture.loadTracks(withMediaType: .video).first else {
      throw Issue("No video track.")
    }
    let a = try await sound.loadTracks(withMediaType: .audio).first
    guard tracks.count == 1 || a != nil else { throw Issue("No audio track.") }
    let composition = AVMutableComposition()
    func track(_ source: AVAssetTrack) async throws {
      guard
        let dest = composition.addMutableTrack(
          withMediaType: source.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid)
      else { throw Issue("Couldn’t add a track.") }
      try dest.insertTimeRange(try await source.load(.timeRange), of: source, at: .zero)
      dest.preferredTransform = try await source.load(.preferredTransform)
    }
    try await track(v)
    if let a { try await track(a) }
    for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality] {
      try Task.checkCancellation()
      guard let export = AVAssetExportSession(asset: composition, presetName: preset),
        export.supportedFileTypes.contains(.mp4)
      else { continue }
      export.outputURL = output
      export.outputFileType = .mp4
      export.shouldOptimizeForNetworkUse = true
      await withTaskCancellationHandler {
        await export.export()
      } onCancel: {
        export.cancelExport()
      }
      try Task.checkCancellation()
      if export.status == .completed { break }
      try? FileManager.default.removeItem(at: output)
    }
    let file = AVURLAsset(url: output)
    let time = try await file.load(.duration).seconds
    guard time.isFinite, time > 0, try await file.load(.isPlayable),
      !(try await file.loadTracks(withMediaType: .video)).isEmpty
    else { throw Issue("The saved video didn’t pass verification.") }
    if a != nil, try await file.loadTracks(withMediaType: .audio).isEmpty {
      throw Issue("Missing audio.")
    }
  }

  static func publish(_ output: URL, title: String, to directory: URL) throws -> URL {
    let name = String(
      title.unicodeScalars.filter {
        !CharacterSet.controlCharacters.union(.illegalCharacters).contains($0)
          && !"/\\:".unicodeScalars.contains($0)
      }
    ).trimmingCharacters(
      in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    var stem = String(name.prefix(92))
    while stem.utf8.count > 195 { stem.removeLast() }
    if stem.isEmpty { stem = "Video" }
    let fm = FileManager.default
    do { try fm.createDirectory(at: directory, withIntermediateDirectories: true) } catch {
      throw Access.fileError(error, at: directory)
    }
    for index in 1...10000 {
      let dest = directory.appendingPathComponent(stem + (index == 1 ? "" : " (\(index))") + ".mp4")
      if fm.fileExists(atPath: dest.path) { continue }
      do {
        try fm.moveItem(at: output, to: dest)
        return dest
      } catch CocoaError.fileWriteFileExists { continue } catch {
        throw Access.fileError(error, at: dest)
      }
    }
    throw Issue("Too many videos with that name.")
  }

  // Some fragmented MP4s acquire an extra movie-length final sample on export.
  // Only shorten it if the actual last picture agrees with the provider duration.
  static func verifyTiming(_ url: URL, expected: Double) async throws {
    let movie = AVURLAsset(url: url)
    let seconds = try await movie.load(.duration).seconds
    let error = Issue("The video duration did not match the source.")
    guard expected.isFinite, expected > 0, seconds.isFinite else { throw error }
    if abs(seconds - expected) < 1.1 { return }
    guard seconds > expected + 1,
      let track = try await movie.loadTracks(withMediaType: .video).first,
      let cursor = track.makeSampleCursor(
        presentationTimeStamp: try await track.load(.timeRange).end)
    else { throw error }
    let last = cursor.presentationTimeStamp
    guard abs(last.seconds - expected) < 1.1, last.seconds > 0,
      let export = AVAssetExportSession(asset: movie, presetName: AVAssetExportPresetPassthrough)
    else { throw error }
    let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
    defer { try? FileManager.default.removeItem(at: temp) }
    export.outputURL = temp
    export.outputFileType = .mp4
    export.timeRange = CMTimeRange(start: .zero, duration: last)
    await withTaskCancellationHandler {
      await export.export()
    } onCancel: {
      export.cancelExport()
    }
    try Task.checkCancellation()
    let result = AVURLAsset(url: temp)
    guard export.status == .completed, try await result.load(.isPlayable),
      abs(try await result.load(.duration).seconds - last.seconds) < 0.05,
      !(try await result.loadTracks(withMediaType: .video)).isEmpty
    else { throw error }
    _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
  }

  static func popular(_ topic: String, to directory: URL = folder, update: @escaping Update)
    async throws -> (URL, Status)
  {
    guard case .link(let search) = Desktop.search(topic, video: true) else {
      throw Issue("Invalid query.")
    }
    let work = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: work) }
    await update("Comparing public YouTube videos")
    let state = try await fetch(
      search, folder: work, alternate: false, popular: true, update: update)
    if state.error == "space" { throw Issue("Free disk space and try again.") }
    if state.error == "certificate" { throw Issue("Couldn’t verify YouTube’s certificate.") }
    if state.error == "no-reuse" {
      throw Issue(
        "No matching public Creative Commons video with a compatible video-only track was found.")
    }
    if state.error == "restricted" {
      throw Issue("YouTube restricted the request. No access controls were bypassed.")
    }
    guard state.error == nil, let files = state.files, files.count == 1, let track = files.first,
      track.hasPrefix("track-"), !track.contains("/"), let title = state.title,
      let duration = state.duration, let author = state.channel, let license = state.license,
      license.localizedCaseInsensitiveContains("Creative Commons Attribution"),
      let address = state.link, let source = try? VideoSource.validate(address),
      source.absoluteString == address, source.host == "www.youtube.com"
    else {
      throw Issue(
        "No verified video was returned. Check YouTube availability or try a different topic.")
    }
    await update("Verifying video and attribution")
    let output = work.appendingPathComponent("ready.mp4")
    try await assemble([work.appendingPathComponent(track)], into: output)
    try await verifyTiming(output, expected: duration)
    guard try await AVURLAsset(url: output).loadTracks(withMediaType: .audio).isEmpty else {
      throw Issue("Expected a picture-only track.")
    }
    try Task.checkCancellation()
    let file = try publish(output, title: topic + " - " + author, to: directory)
    let credit = [
      title, author, address, license, "https://creativecommons.org/licenses/by/3.0/",
      "Picture-only copy for editing. No audio downloaded.",
      "Compared \(state.compared ?? 0) matching results. Selected video had \(state.views ?? 0) views.",
    ].joined(separator: "\n")
    do {
      try Data(credit.utf8).write(
        to: file.appendingPathExtension("txt"), options: .withoutOverwriting)
    } catch {
      throw Issue(
        "Video saved at " + file.path + ". Couldn’t save credit. Source " + address + " by "
          + author)
    }
    return (file, state)
  }

  static func save(_ source: URL, to directory: URL = folder, update: @escaping Update) async throws
    -> URL
  {
    let fm = FileManager.default
    for alternate in [false, true] {
      try Task.checkCancellation()
      let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try fm.createDirectory(
        at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? fm.removeItem(at: work) }
      await update(alternate ? "Trying another format" : "Finding video streams")
      let state = try await fetch(source, folder: work, alternate: alternate, update: update)
      switch state.error {
      case "space": throw Issue("Free up space on your Mac and try again.")
      case "certificate": throw Issue("The video site’s certificate couldn’t be verified.")
      case "restricted":
        throw Issue("The site restricted this video. Check its own download option.")
      default: break
      }
      guard let files = state.files, !files.isEmpty,
        files.allSatisfy({ $0.hasPrefix("track-") && !$0.contains("/") })
      else { continue }
      await update("Preparing MP4")
      let output = work.appendingPathComponent("ready.mp4")
      do { try await assemble(files.map { work.appendingPathComponent($0) }, into: output) } catch {
        try Task.checkCancellation()
        continue
      }
      try Task.checkCancellation()
      return try publish(output, title: state.title ?? "Video", to: directory)
    }
    throw Issue(
      "No playable MP4 was available. Check the link or use a converter in Video downloads.")
  }
}
