import AVFoundation
import AppKit

extension Tests {
  @MainActor static func checkVideo(_ dir: URL) async throws {
    precondition(Desktop.route("Download a GTA 6 video from YouTube") == Step("popular", "GTA 6"))
    precondition(Desktop.route("Download a viral gta 6 vid from yt") == Step("popular", "gta 6"))
    precondition(Desktop.route("Download this video from YouTube") == Step("video", "current"))
    precondition(
      Desktop.route("Can you download this video using yt to mp4 from different websites?")
        == Step("video", "current"))
    precondition(Desktop.route("Download this YouTube video as MP4") == Step("video", "current"))
    precondition(Desktop.route("Save the video from my clipboard") == Step("video", "clipboard"))
    precondition(
      Desktop.route("download https://fixture.example/demo.mp4")
        == Step("video", "https://fixture.example/demo.mp4"))
    precondition(Desktop.route("Cancel download") == Step("cancelVideo", ""))
    precondition(Desktop.route("How do I download a video?") == nil)
    for bad in [
      "file:///etc/passwd", "http://example.org/movie.mp4", "https://me@example.com/test",
      "https://youtube.com/playlist?list=abc",
    ] {
      precondition((try? VideoSource.validate(bad)) == nil)
    }
    let item = try VideoSource.validate("https://youtu.be/0123456789a?si=test&t=1")
    precondition(item.absoluteString == "https://www.youtube.com/watch?v=0123456789a")
    let link = VideoSource.website("https://converter.example/?video={url}", video: item)!
    precondition(
      URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
        == item.absoluteString)
    let fm = FileManager.default
    let scratch = dir.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: scratch) }
    let sample = VideoSaver.tools.appendingPathComponent("sample.mp4")
    if fm.fileExists(atPath: sample.path) { try fm.removeItem(at: sample) }
    let writer = try AVAssetWriter(outputURL: sample, fileType: .mp4)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 90,
      ])
    let adapter = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input, sourcePixelBufferAttributes: nil)
    writer.add(input)
    guard writer.startWriting() else { throw writer.error! }
    writer.startSession(atSourceTime: .zero)
    for n in 0..<12 {
      var buffer: CVPixelBuffer?
      CVPixelBufferCreate(nil, 160, 90, kCVPixelFormatType_32BGRA, nil, &buffer)
      let b = buffer!
      CVPixelBufferLockBaseAddress(b, [])
      memset(CVPixelBufferGetBaseAddress(b), Int32(n * 20), CVPixelBufferGetBytesPerRow(b) * 90)
      CVPixelBufferUnlockBaseAddress(b, [])
      while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
      precondition(adapter.append(b, withPresentationTime: CMTime(value: Int64(n), timescale: 12)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    if let error = writer.error { throw error }
    let audio = scratch.appendingPathComponent("silence.m4a")
    do {
      let file = try AVAudioFile(
        forWriting: audio,
        settings: [
          AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1,
        ])
      let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100)!
      b.frameLength = 44100
      memset(b.floatChannelData![0], 0, 44100 * 4)
      try file.write(from: b)
    }
    let result = scratch.appendingPathComponent("output.mp4")
    try await VideoSaver.assemble([sample, audio], into: result)
    let chain = ResolveTimeline.chain(
      "Download a GTA 6 video from YouTube then clip it in Resolve: 0-0.25, 0.5-1")!
    precondition(chain.0 == Step("popular", "GTA 6"))
    let cuts = try await chain.1.write(last: sample, to: scratch)
    let xml = try XMLDocument(contentsOf: cuts)
    let clips = try xml.nodes(forXPath: "//asset-clip")
    precondition(clips.count == 2)
    let offset = try clips[1].nodes(forXPath: "@offset").first?.stringValue
    precondition(offset == "3/12s")
    let automatic = try await ResolveTimeline.parse("Clip last video in Resolve")!.write(
      last: sample, to: scratch)
    let autoCuts = try XMLDocument(contentsOf: automatic).nodes(forXPath: "//asset-clip")
    precondition(autoCuts.count == 6 && cuts != automatic)
    precondition(ResolveTimeline.parse("Clip and export last video in Resolve")?.render == true)
    precondition(ResolveTimeline.parse("Clip last video in Resolve")?.render == false)
    precondition(
      ResolveTimeline.chain(
        "Download a GTA 6 video from YouTube then clip it in Resolve and export")?.1.render == true)
    let valid = await ResolveImport.validMovie(result, expected: 1)
    let wrong = await ResolveImport.validMovie(result, expected: 30)
    precondition(valid && !wrong)
    precondition(ResolveImport.generatedProject("JetDive 1024ABCD"))
    precondition(!ResolveImport.generatedProject("JetDive GTA 6 Highlights"))
    precondition(!ResolveImport.generatedProject("JetDive 1024ABCD external"))
    let exportInfo = [
      "Quick Export", "H.264 Master", "Filename", "JetDive Highlights",
      "Duration 30s Audio Stereo Resolution 1920 x 1080 Frame Rate 60 fps Video Codec H.264 Audio Codec AAC",
    ]
    precondition(ResolveImport.matchesExport(exportInfo, seconds: 30))
    precondition(ResolveImport.matchesExport([exportInfo.joined()], seconds: 30))
    precondition(ResolveImport.matchesExport([exportInfo.joined(separator: "\n")], seconds: 30))
    precondition(!ResolveImport.matchesExport(exportInfo + ["Upload"], seconds: 30))
    precondition(!ResolveImport.matchesExport(exportInfo, seconds: 99))
    precondition(!ResolveImport.matchesExport(Array(exportInfo.dropFirst(2)), seconds: 30))
    precondition(ResolveTimeline.parse("Resume Resolve export")?.resumeExport == true)
    let latest = try ResolveTimeline.latestTimeline(in: scratch)
    precondition([cuts.path, automatic.path].contains(latest.path))
    let run = try ResolveImport(file: cuts)
    precondition(run.expectedDuration == 0.75)
    precondition(ResolveImport.durationMatches("00:00:30:00", expected: 30))
    precondition(!ResolveImport.durationMatches("00:00:00:00", expected: 30))
    precondition(!ResolveImport.durationMatches("invalid", expected: 30))
    precondition(
      ResolveTimeline.chain("Download a GTA 6 vid from yt and then clip it in DaVinci Resolve")?.1
        .ranges == "")
    precondition(ResolveTimeline.chain("Download a playlist and then clip it in Resolve") == nil)
    let still: [UInt8] = [0, 0, 0]
    let moving: [UInt8] = [50, 50, 50]
    precondition(
      ShotSelection.score([still, moving, still]) > ShotSelection.score([still, still, moving]))
    precondition(ResolveTimeline.recentDownload(in: scratch) == nil)
    try "Picture-only copy for editing.\nhttps://www.youtube.com/watch?v=0123456789a".write(
      to: result.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
    precondition(ResolveTimeline.recentDownload(in: scratch)?.path == result.path)
    let badCuts = try? await ResolveTimeline(ranges: "2-3").write(last: sample, to: scratch)
    precondition(badCuts == nil)
    try await VideoSaver.verifyTiming(sample, expected: 1)
    do {
      try await VideoSaver.verifyTiming(sample, expected: 10)
      preconditionFailure("Unrelated durations must fail")
    } catch { precondition(error.localizedDescription.contains("duration")) }
    print("Verified topic routing, time checks and editable Resolve cuts")
    let audioTracks = try await AVURLAsset(url: result).loadTracks(withMediaType: .audio)
    precondition(audioTracks.count == 1)
    let edit = MovieExport.parse("Trim last video from 0.25 to 0.75 seconds")!
    let trimmed = try await edit.save(last: result, to: scratch)
    let duration = try await AVURLAsset(url: trimmed).load(.duration).seconds
    precondition(abs(duration - 0.5) < 0.1 && fm.fileExists(atPath: result.path))
    precondition(
      MovieExport.parse("Export /tmp/movie file.mov as MP4")?.file == "/tmp/movie file.mov")
    let invalid = MovieExport.parse("Trim last video from 1 to 0")!
    do {
      _ = try await invalid.save(last: result, to: scratch)
      preconditionFailure("Invalid time range")
    } catch { precondition(error.localizedDescription.contains("time range")) }
    print("Verified trimmed MP4", duration, "seconds")
    for name in ["first", "first", "alternate"] {
      var messages = [String]()
      let source = try VideoSource.validate("https://fixture.example/" + name + ".mp4")
      let file = try await VideoSaver.save(source, to: scratch) { message in
        messages.append(message)
      }
      print("Video", file.lastPathComponent, messages)
      precondition(file.pathExtension == "mp4")
      if name == "alternate" { precondition(messages.contains("Trying another format")) }
    }
    precondition(fm.fileExists(atPath: scratch.appendingPathComponent("first (2).mp4").path))
    let slow = Task {
      try await VideoSaver.save(URL(string: "https://fixture.example/slow.mp4")!, to: scratch) {
        _ in
      }
    }
    try await Task.sleep(nanoseconds: 300_000_000)
    slow.cancel()
    do {
      _ = try await slow.value
      throw Issue("Expected cancellation")
    } catch is CancellationError {}
    print(
      "Verified video selection, metadata, two-track mux, fallback, unique names and cancellation")
  }
}
