import AVFoundation
import Foundation

/// Writes a new, video-only FCPXML. Resolve remains responsible for import and render.
struct ResolveTimeline {
  let ranges: String
  var render = false
  var resumeExport = false
  static func latestTimeline(in folder: URL = VideoSaver.folder) throws -> URL {
    let keys: Set<URLResourceKey> = [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey,
    ]
    let urls = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: Array(keys))
    let candidates = urls.compactMap { url -> (URL, Date)? in
      guard url.pathExtension == "fcpxml", url.lastPathComponent.contains(" Highlights"),
        let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true,
        v.isSymbolicLink == false, (v.fileSize ?? Int.max) < 64000,
        let date = v.creationDate
      else { return nil }
      return (url, date)
    }
    guard let last = candidates.max(by: { $0.1 < $1.1 })?.0,
      let xml = try? String(contentsOf: last, encoding: .utf8),
      xml.contains(#"<project name="JetDive Highlights">"#), !xml.contains("<!ENTITY")
    else { throw Issue("No recent JetDive timeline was found.") }
    return last
  }
  static func recentDownload(in directory: URL = VideoSaver.folder) -> URL? {
    // Only recognize JetDive's own attributed outputs in the fixed download folder.
    let fm = FileManager.default
    let keys: Set<URLResourceKey> = [
      .isRegularFileKey, .isSymbolicLinkKey, .creationDateKey, .fileSizeKey,
    ]
    guard
      let files = try? fm.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: Array(keys),
        options: .skipsHiddenFiles)
    else { return nil }
    return files.compactMap { file -> (URL, Date)? in
      let credit = file.appendingPathExtension("txt")
      guard file.pathExtension == "mp4",
        let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true,
        info.isSymbolicLink == false, let date = info.creationDate,
        let note = try? credit.resourceValues(forKeys: keys), note.isRegularFile == true,
        note.isSymbolicLink == false, (note.fileSize ?? Int.max) < 8192,
        let text = try? String(contentsOf: credit, encoding: .utf8),
        text.contains("Picture-only copy for editing."),
        text.contains("https://www.youtube.com/watch?v=")
      else { return nil }
      return (file, date)
    }.max { $0.1 < $1.1 }?.0
  }
  static func chain(_ goal: String) -> (Step, Self)? {
    let pattern =
      #"(?i)^(.+?) (?:and then|and|then) (?:clip|do clipping with) (?:it|that vid(?:eo)?|the video) (?:in|on) ((?:da ?vinci )?resolve(?: and export)?(?:\s*:.*)?)$"#
    guard let match = goal.wholeMatch(of: try! Regex(pattern)),
      let request = match[1].substring, let suffix = match[2].substring,
      let step = VideoSource.command(String(request)), step.action == "popular",
      let cuts = parse("clip last video in " + suffix)
    else { return nil }
    return (step, cuts)
  }
  static func parse(_ goal: String) -> Self? {
    if goal.lowercased() == "resume resolve export" {
      return Self(ranges: "", render: true, resumeExport: true)
    }
    let prefix =
      #"(?i)^clip (and export )?(?:the )?last (?:video|download) in (?:da ?vinci )?resolve( and export)?(?:\s*:\s*(.*))?$"#
    guard let match = goal.wholeMatch(of: try! Regex(prefix)) else { return nil }
    return Self(
      ranges: String(match[3].substring ?? ""),
      render: match[1].substring != nil || match[2].substring != nil)
  }

  func write(last: URL?, to folder: URL = VideoSaver.folder) async throws -> URL {
    guard let last else { throw Issue("Download a video first in this session.") }
    let asset = AVURLAsset(url: last)
    guard !(try await asset.load(.hasProtectedContent)), try await asset.load(.isPlayable),
      let track = try await asset.loadTracks(withMediaType: .video).first
    else { throw Issue("Choose an unprotected, playable video.") }
    let seconds = try await asset.load(.duration).seconds
    let size = try await track.load(.naturalSize)
    let fps = Double(try await track.load(.nominalFrameRate))
    guard seconds.isFinite, seconds > 0, seconds < 86400,
      fps.isFinite, (1...120).contains(fps), size.width > 0, size.height > 0
    else { throw Issue("Unsupported video dimensions, duration or frame rate.") }
    let rate = Int(fps.rounded())
    let fractional = abs(fps - Double(rate) * 1000 / 1001) < abs(fps - Double(rate))
    let scale = fractional ? rate * 1000 : rate
    let unit = fractional ? 1001 : 1
    func frames(_ value: Double) -> Int { Int((value * Double(scale) / Double(unit)).rounded()) }
    func time(_ frame: Int) -> String { "\(frame * unit)/\(scale)s" }
    var cuts = [(Int, Int)]()
    if ranges.isEmpty {
      cuts = try await ShotSelection.pick(asset, seconds: seconds).map {
        (frames($0.0), frames($0.1))
      }
    } else {
      for pair in ranges.split(separator: ",", omittingEmptySubsequences: false) {
        let parts = pair.components(separatedBy: "-").map {
          $0.trimmingCharacters(in: .whitespaces)
        }
        guard parts.count == 2, let a = Double(parts[0]), let b = Double(parts[1]),
          a >= 0, b > a, b <= seconds, cuts.count < 50
        else {
          throw Issue("Use up to 50 ranges in seconds, such as 2-6, 10-15. Check the video length.")
        }
        cuts.append((frames(a), frames(b)))
      }
    }
    var offset = 0
    var spine = ""
    for (i, cut) in cuts.enumerated() {
      let length = cut.1 - cut.0
      guard length > 0 else { throw Issue("Each cut needs at least one frame.") }
      spine += """
        <asset-clip name="Shot \(i+1)" ref="r2" offset="\(time(offset))" start="\(time(cut.0))" duration="\(time(length))" format="r1" videoRole="video"/>
        """
      offset += length
    }
    let src = last.absoluteString.replacingOccurrences(of: "&", with: "&amp;")
    let xml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <!DOCTYPE fcpxml>
      <fcpxml version="1.9">
        <resources>
          <format id="r1" frameDuration="\(time(1))" width="\(Int(size.width))" height="\(Int(size.height))" colorSpace="1-1-1 (Rec. 709)"/>
          <asset id="r2" name="JetDive source" start="0s" duration="\(time(frames(seconds)))" hasVideo="1" format="r1">
            <media-rep kind="original-media" src="\(src)"/>
          </asset>
        </resources>
        <library><event name="JetDive"><project name="JetDive Highlights">
          <sequence format="r1" duration="\(time(offset))" tcStart="0s" tcFormat="NDF"><spine>\(spine)</spine></sequence>
        </project></event></library>
      </fcpxml>
      """
    let data = Data(xml.utf8)
    let doc = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
    guard try doc.nodes(forXPath: "//asset-clip").count == cuts.count else {
      throw Issue("Timeline verification failed.")
    }
    try Task.checkCancellation()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let name = String(last.deletingPathExtension().lastPathComponent.prefix(40))
    for i in 1...999 {
      let dest = folder.appendingPathComponent(
        name + " Highlights" + (i == 1 ? "" : " (\(i))") + ".fcpxml")
      do {
        try data.write(to: dest, options: .withoutOverwriting)
        guard try Data(contentsOf: dest) == data else { throw Issue("Timeline readback failed.") }
        return dest
      } catch CocoaError.fileWriteFileExists { continue } catch {
        throw Access.fileError(error, at: dest)
      }
    }
    throw Issue("Too many timelines with this name.")
  }
}
