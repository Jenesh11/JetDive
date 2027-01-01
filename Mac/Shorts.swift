import AVFoundation
import AppKit
import CoreImage

// Local vertical export using the same motion scoring as the desktop Resolve workflow.
enum Shorts {
  static let canvas = CGRect(x: 0, y: 0, width: 1080, height: 1920)
  static func overlay(series: String, title: String, credit: String, index: Int) throws -> CIImage {
    let image = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 1080, pixelsHigh: 1920, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    let lime = NSColor(srgbRed: 0.85, green: 1, blue: 0.36, alpha: 1)
    func label(
      _ str: String, y: CGFloat, size: CGFloat, color: NSColor, weight: NSFont.Weight,
      spacing: CGFloat = 0
    ) {
      var attrs: [NSAttributedString.Key: Any] = [
        .foregroundColor: color, .kern: spacing,
        .font: NSFont.systemFont(ofSize: size, weight: weight),
      ]
      let text = str as NSString
      let width = text.size(withAttributes: attrs).width
      if width > 910 {
        attrs[.font] = NSFont.systemFont(ofSize: size * 895 / width, weight: weight)
      }
      text.draw(
        at: CGPoint(x: (1080 - text.size(withAttributes: attrs).width) / 2, y: y),
        withAttributes: attrs)
    }
    label(
      series.uppercased() + "   /   0" + String(index + 1), y: 1715, size: 35, color: lime,
      weight: .bold, spacing: 4)
    let lines = title.components(separatedBy: "|")
    label(lines[0], y: 1598, size: 90, color: .white, weight: .black, spacing: -3)
    label(lines.last!, y: 1506, size: 90, color: lime, weight: .black, spacing: -3)
    label(credit, y: 354, size: 32, color: .white, weight: .semibold, spacing: 1)
    guard let out = image.cgImage else { throw Issue("Could not draw title.") }
    return CIImage(cgImage: out)
  }
  static func render(
    source: URL, series: String, titles: [String], folder: URL,
    update: @escaping @Sendable (String) async -> Void
  ) async throws -> URL {
    guard titles.count == 3, titles.allSatisfy({ $0.components(separatedBy: "|").count == 2 })
    else { throw Issue("Provide three two-line titles.") }
    let movie = AVURLAsset(url: source)
    guard !(try await movie.load(.hasProtectedContent)),
      let video = try await movie.loadTracks(withMediaType: .video).first,
      try await video.load(.preferredTransform) == .identity,
      try await video.load(.naturalSize).width >= video.load(.naturalSize).height
    else { throw Issue("Expected an unprotected landscape source.") }
    let seconds = try await movie.load(.duration).seconds
    guard seconds >= 60 else { throw Issue("Use a source at least one minute long.") }
    let note = try String(contentsOf: source.appendingPathExtension("txt"), encoding: .utf8)
    let lines = note.components(separatedBy: "\n")
    guard lines.count >= 5, lines[3].contains("Creative Commons Attribution") else {
      throw Issue("Expected a credited JetDive download.")
    }
    await update("Scoring nine sections for sustained motion")
    let shots = try await ShotSelection.pick(movie, seconds: seconds, bands: 9)
    let stage = folder.appendingPathComponent(".shorts-" + UUID().uuidString)
    let fm = FileManager.default
    try fm.createDirectory(at: stage, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: stage) }
    var description =
      lines.prefix(5).joined(separator: "\n")
      + "\n\nEdited excerpts. Vertical crop, English titles, no audio.\n"
    for index in 0..<3 {
      try Task.checkCancellation()
      let title = titles[index]
      let name = "Short 0" + String(index + 1)
      await update(name + " · " + title.replacingOccurrences(of: "|", with: " "))
      let composition = AVMutableComposition()
      guard
        let track = composition.addMutableTrack(
          withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
      else { throw Issue("Track unavailable") }
      description += "\n" + name + " · " + title.replacingOccurrences(of: "|", with: " ") + "\n"
      for (start, end) in shots[index * 3..<index * 3 + 3] {
        let time = CMTime(seconds: start, preferredTimescale: 600)
        try track.insertTimeRange(
          CMTimeRange(start: time, duration: CMTime(seconds: end - start, preferredTimescale: 600)),
          of: video, at: composition.duration)
        description += String(format: "%.2f–%.2f seconds\n", start, end)
      }
      let label = try overlay(
        series: series, title: title, credit: "Footage  /  " + String(lines[1].prefix(40)),
        index: index)
      let filter = AVMutableVideoComposition(
        asset: composition,
        applyingCIFiltersWithHandler: { request in
          let src = request.sourceImage
          let bounds = src.extent
          func centered(_ height: CGFloat) -> CIImage {
            let scale = height / bounds.height
            return src.transformed(
              by: CGAffineTransform(
                a: scale, b: 0, c: 0, d: scale, tx: 540 - bounds.midX * scale,
                ty: 960 - bounds.midY * scale))
          }
          let bg = centered(1920).clampedToExtent().applyingGaussianBlur(sigma: 38).cropped(
            to: canvas)
          let shade = CIImage(color: CIColor(red: 0.025, green: 0.04, blue: 0.07, alpha: 0.78))
            .cropped(to: canvas)
          let action = centered(984).cropped(to: CGRect(x: 0, y: 468, width: 1080, height: 984))
          let elapsed = min(1, max(0, request.compositionTime.seconds / 15))
          let bar = CIImage(color: CIColor(red: 0.85, green: 1, blue: 0.36)).cropped(
            to: CGRect(x: 0, y: 460, width: max(1, 1080 * elapsed), height: 8))
          let frame = label.composited(
            over: bar.composited(over: action.composited(over: shade.composited(over: bg))))
          request.finish(with: frame.cropped(to: canvas), context: nil)
        })
      filter.renderSize = canvas.size
      filter.frameDuration = CMTime(value: 1, timescale: 30)
      let dest = stage.appendingPathComponent(name + ".mp4")
      guard
        let encoder = AVAssetExportSession(
          asset: composition, presetName: AVAssetExportPresetHighestQuality)
      else { throw Issue("Encoder unavailable") }
      encoder.videoComposition = filter
      encoder.outputFileType = .mp4
      encoder.outputURL = dest
      encoder.shouldOptimizeForNetworkUse = true
      await withTaskCancellationHandler {
        await encoder.export()
      } onCancel: {
        encoder.cancelExport()
      }
      try Task.checkCancellation()
      guard encoder.status == .completed else { throw encoder.error ?? Issue("Encoding failed.") }
      let result = AVURLAsset(url: dest)
      guard try await result.load(.isPlayable),
        abs(try await result.load(.duration).seconds - 15) < 0.1,
        let output = try await result.loadTracks(withMediaType: .video).first,
        try await output.load(.naturalSize) == canvas.size,
        try await result.loadTracks(withMediaType: .audio).isEmpty
      else { throw Issue("Invalid output tracks or duration.") }
      let reader = AVAssetImageGenerator(asset: result)
      for t in [1, 7, 13] {
        _ = try await reader.image(at: CMTime(seconds: Double(t), preferredTimescale: 600))
      }
    }
    try description.write(
      to: stage.appendingPathComponent("Credits and cuts.txt"), atomically: true, encoding: .utf8)
    try Task.checkCancellation()
    let out = folder.appendingPathComponent("YouTube Shorts " + UUID().uuidString.prefix(6))
    try fm.moveItem(at: stage, to: out)
    return out
  }
}
