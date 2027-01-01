import AVFoundation
import AppKit
import SwiftUI

@main enum Tests {
  @MainActor static func main() async throws {
    _ = NSApplication.shared
    let dir = URL(fileURLWithPath: CommandLine.arguments[1])
    func save<V: View>(_ view: V, _ name: String) throws {
      if name != "icon" {
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let w = NSWindow(
          contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
          backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .aqua)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.contentView = host
        w.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        w.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let bitmap = NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(
          to: dir.appendingPathComponent(name + ".png"))
        w.orderOut(nil)
        return
      }
      let render = ImageRenderer(content: view)
      guard let img = render.cgImage else { throw Issue("Rendering failed") }
      let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!
      try png.write(to: dir.appendingPathComponent(name + ".png"))
      print("Rendered", name, img.width, img.height)
    }
    try save(AppIcon(), "icon")
    if CommandLine.arguments.contains("--icon") { return }
    if CommandLine.arguments.contains("--speech") {
      let session = Session()
      session.selected = "pi"
      session.alwaysAllow = true
      session.autoRun = true
      session.continuous = true
      session.listening = true
      session.micReady = true
      var actions = [Step]()
      session.simulate = {
        actions.append($0)
        print("Action:", $0.action, $0.value)
        fflush(stdout)
      }
      session.voice.startFixture { text, final in
        print("Heard:", text, final)
        fflush(stdout)
        session.transcript(text, final: final)
      } fail: { error in
        print(error)
        exit(1)
      }
      for (i, name) in ["portal", "youtube", "search", "video"].enumerated() {
        let file = try AVAudioFile(forReading: dir.appendingPathComponent(name + ".aiff"))
        let format = file.processingFormat
        func send(_ b: AVAudioPCMBuffer) async throws {
          session.voice.appendFixture(b)
          try await Task.sleep(nanoseconds: UInt64(1e9 * Double(b.frameLength) / format.sampleRate))
          session.speechTick()
        }
        while file.framePosition < file.length {
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048)!
          try file.read(into: buffer)
          session.meterFixture()
          try await send(buffer)
        }
        // Real silence in the same stream, longer than the former idle timeout.
        let seconds: Double = (i == 1 && !CommandLine.arguments.contains("--short")) ? 23 : 2.5
        let start = Date()
        while Date().timeIntervalSince(start) < seconds {
          let silent = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048)!
          silent.frameLength = 2048
          memset(silent.floatChannelData![0], 0, 2048 * 4)
          try await send(silent)
        }
        print("Listening after", seconds, session.listening)
        fflush(stdout)
      }
      session.stop()
      if actions != [
        Step("open", "https://uims.cuchd.in/"), Step("open", "https://www.youtube.com"),
        Step("youtube", "GTSX"), Step("video", "current"),
      ] {
        print("unexpected:", actions)
        exit(2)
      }
      print("Continuous speech test passed")
      return
    }
    precondition(Desktop.route("Now I open YouTube") == Step("open", "https://www.youtube.com"))
    precondition(Desktop.route("Search for GTSX", site: .youtube) == Step("youtube", "GTSX"))
    precondition(
      Desktop.route("Search for coffee on Google", site: .youtube) == Step("search", "coffee"))
    precondition(Desktop.route("Open Downloads") == Step("open", "Downloads"))
    precondition(Desktop.route("Open Calculator")?.action == "open")
    precondition(Desktop.route("Open https://example.org")?.action == "open")
    precondition(Desktop.route("open file:///etc") == nil)
    precondition(Desktop.route("Open ../Calculator") == nil)
    precondition(Desktop.route("Open Downloads and then do more") == nil)
    precondition(Desktop.route("scroll up")?.value == "up")
    precondition(Installation.quote("don't") == "'don'\\''t'")
    precondition(Provider.all.count == 8)
    for text in [
      "Can you open YouTube and search for blue sky?", "Search YouTube for blue sky",
      "Search for blue sky on YouTube", "Please search on YouTube for blue sky",
    ] {
      precondition(Desktop.route(text) == Step("youtube", "blue sky"))
    }
    precondition(Desktop.route("Hey JetDive, look up C++ videos") == Step("search", "C++ videos"))
    precondition(Desktop.speechDelay("Can you open YouTube and search for") == nil)
    precondition(Desktop.speechDelay("Search for blue sky") == 0.58)
    precondition(Desktop.corrected("Open Safari actually open Calculator") == "open Calculator")
    if case .link(let u) = Desktop.search("c++ videos & more", video: true) {
      precondition(
        u.absoluteString
          == "https://www.youtube.com/results?search_query=c%2B%2B%20videos%20%26%20more")
    } else {
      throw Issue("Expected search URL")
    }
    try await checkVideo(dir)
    let s = Session()
    s.continuous = true
    s.autoRun = true
    s.alwaysAllow = true
    s.widget = true
    s.selected = "codex"
    for p in Provider.all { s.checks[p.id] = Installation(path: nil, signed: nil, login: p.cli) }
    s.checks["codex"] = Installation(path: "/test/codex", signed: true, login: "codex login")
    for page in Page.allCases {
      s.page = page
      try save(Companion().environmentObject(s).frame(width: 918, height: 626), page.rawValue)
    }
    let live = NSHostingView(rootView: FloatingView().environmentObject(s).fixedSize())
    live.sizingOptions = [.intrinsicContentSize]
    let panel = HUD(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.contentView = live
    panel.setFrame(
      NSRect(origin: NSPoint(x: -20000, y: -20000), size: live.intrinsicContentSize), display: true)
    panel.orderBack(nil)
    for name in ["Floating", "Typing", "Review"] {
      s.draft = name == "Typing" ? "Open Calculator" : ""
      if name == "Review" {
        s.busy = true
        s.pending = "Safari · Press “New Tab · Button”"
        s.phase = "Review action"
      }
      let view = FloatingView().environmentObject(s).fixedSize()
      let host = NSHostingView(rootView: view)
      await Task.yield()
      print(name, host.intrinsicContentSize, "live", live.intrinsicContentSize)
      try await Task.sleep(nanoseconds: 140_000_000)
      print("after run loop", live.intrinsicContentSize)
      fflush(stdout)
      if ceil(live.intrinsicContentSize.width) != ceil(host.intrinsicContentSize.width)
        || ceil(live.intrinsicContentSize.height) != ceil(host.intrinsicContentSize.height)
      {
        throw Issue("Stale widget size")
      }
      panel.setContentSize(live.intrinsicContentSize)
      precondition(host.intrinsicContentSize.width <= 500 && host.intrinsicContentSize.height <= 40)
      try save(view, name)
    }
    s.stop()
    s.result = ""
    s.autoRun = true
    s.listening = true
    s.micReady = true
    s.level = 0.75
    s.transcript("Search YouTube for blue sky", final: false)
    try save(FloatingView().environmentObject(s).fixedSize(), "Speech")
    s.transcript("Cancel", final: true)
    precondition(s.listening && s.draft.isEmpty)
    s.transcript("Stop listening", final: true)
    precondition(!s.listening && !s.busy && s.draft.isEmpty)
    s.selected = "antigravity"
    s.verification = true
    s.result =
      "Google needs to verify this Antigravity account. Open agy, send “hello” and follow Google’s prompt. Then retry."
    try save(FloatingView().environmentObject(s).fixedSize(), "Recovery")
    try save(Pointer(text: "Search"), "Pointer")
    s.toast("Verified MP4 saved at /Users/example/Downloads/JetDive/blue sky.mp4")
    try save(FloatingView().environmentObject(s).fixedSize(), "Outcome")
    let testProvider = Provider.all.last!
    guard let info = await PipeClient.probe(testProvider), let path = info.path,
      path == dir.appendingPathComponent("pi").path
    else { throw Issue("Missing simulated Pi") }
    let client = try PipeClient()
    let request: [String: Any] = [
      "provider": "pi", "model": "", "first": true, "context": ["goal": "Test"],
    ]
    let step = try await client.send(request)
    precondition(step == Step("open", "Downloads"))
    client.close()
    s.stop()
    s.selected = "pi"
    s.checks["pi"] = info
    s.alwaysAllow = false
    s.listening = true
    s.micReady = true
    s.transcript("Could you help me", final: false)
    s.speechTick()
    precondition(!s.busy)
    try await Task.sleep(nanoseconds: 950_000_000)
    s.speechTick()
    precondition(s.busy && s.listening)
    for _ in 0..<150 {
      if !s.pending.isEmpty { break }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    precondition(s.pending == "Open Downloads")
    s.transcript("Always allow", final: true)
    precondition(!s.alwaysAllow && s.pending == "Open Downloads")
    s.transcript("Allow once", final: true)
    precondition(!s.alwaysAllow && s.pending == "Open Downloads")
    s.share = true
    s.readScreen = true
    s.selected = "codex"
    precondition(!s.busy && s.state == nil && !s.share && !s.readScreen)
    s.selected = "pi"
    s.stop()
    precondition(!s.busy && s.pending.isEmpty)
    s.alwaysAllow = true
    var actions = [Step]()
    s.simulate = { actions.append($0) }
    try await checkTasks(s)
    precondition(actions.isEmpty)
    s.run("Test recovery · search for JetDive fixture")
    for _ in 0..<300 {
      if !s.busy { break }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    print("Planner recovery", s.result, actions)
    precondition(
      actions == [Step("search", "JetDive fixture")] && s.result.contains("couldn’t verify"))
    actions = []
    s.run("Test automatic permission")
    for _ in 0..<120 {
      if !actions.isEmpty || !s.pending.isEmpty { break }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    precondition(s.pending.isEmpty && actions == [Step("open", "Downloads")])
    s.stop()
    actions = []
    s.listening = true
    s.micReady = true
    for cmd in [
      "I want you to open CUIMS portal, Chandigarh University portal", "Now open YouTube",
      "Search for G T S X in it", "Open browser and search for YouTube",
    ] {
      s.transcript(cmd, final: true)
      try await Task.sleep(nanoseconds: 120_000_000)
      print(cmd, actions.last as Any)
      precondition(s.listening && !s.busy && s.pending.isEmpty && s.draft.isEmpty)
    }
    precondition(
      actions == [
        Step("open", "https://uims.cuchd.in/"), Step("open", "https://www.youtube.com"),
        Step("youtube", "GTSX"), Step("search", "YouTube"),
      ])
    precondition(Desktop.route("Open the Chandigarh University portal") == actions.first)
    precondition(Desktop.route("In DaVinci Resolve split the clip") == Step("resolve", "split"))
    precondition(Desktop.route("Add a marker", resolveActive: true) == Step("resolve", "marker"))
    precondition(Desktop.route("Split clip") == nil)
    for edit in ResolveEdit.allCases {
      precondition(Desktop.route("In Resolve " + edit.title) == Step("resolve", edit.rawValue))
    }
    s.transcript("stop listening", final: true)
    precondition(!s.listening)
    print(
      "Swift checks passed, including automatic and manual approvals, continuous commands and all Resolve mappings"
    )
  }
}
