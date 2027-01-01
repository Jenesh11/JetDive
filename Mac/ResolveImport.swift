import AVFoundation
import AppKit
import ApplicationServices
import Carbon

/// Direct user commands only. Never import into whichever project happens to
/// have focus. Each run creates a fresh local project and pins its name and PID.
struct ResolveImport {
  let file: URL
  let content: Data
  var project = "JetDive " + String(UUID().uuidString.prefix(8))
  var pid: pid_t?
  var stage = 0
  var requestedAccess = false
  var outputName: String { project + " Highlights" }
  var destination: URL {
    file.deletingLastPathComponent().appendingPathComponent(outputName + ".mov")
  }
  static func validMovie(_ url: URL, expected: Double) async -> Bool {
    let movie = AVURLAsset(url: url)
    do {
      guard try await movie.load(.isPlayable),
        abs(try await movie.load(.duration).seconds - expected) < 0.12,
        !(try await movie.loadTracks(withMediaType: .video)).isEmpty
      else { return false }
      let reader = AVAssetImageGenerator(asset: movie)
      reader.maximumSize = CGSize(width: 160, height: 90)
      for position in [0.05, 0.5, 0.95] {
        try Task.checkCancellation()
        _ = try await reader.image(
          at: CMTime(seconds: expected * position, preferredTimescale: 600))
      }
      return true
    } catch { return false }
  }
  let expectedDuration: Double

  init(file: URL) throws {
    self.file = file
    content = try Data(contentsOf: file)
    let doc = try XMLDocument(data: content, options: .nodeLoadExternalEntitiesNever)
    guard let t = try doc.nodes(forXPath: "//sequence/@duration").first?.stringValue,
      let duration = Self.seconds(t), duration > 0
    else { throw Issue("Invalid timeline duration.") }
    expectedDuration = duration
  }
  static func matchesExport(_ fragments: [String], seconds: Double) -> Bool {
    guard seconds.isFinite, seconds > 0, seconds < 86400 else { return false }
    let value = fragments.joined(separator: " ").lowercased()
      .replacingOccurrences(of: #"[^a-z0-9.]+"#, with: " ", options: .regularExpression)
    // Qt can concatenate adjacent labels, or expose each as a separate child.
    let compact = value.replacingOccurrences(of: " ", with: "")
    let text = " " + value + " "
    guard compact.contains("h.264master"), compact.contains("filenamejetdivehighlightsduration"),
      compact.contains("videocodech.264"),
      !["upload", "youtube", "vimeo", "dropbox", "tiktok", "publish"].contains(
        where: compact.contains)
    else { return false }
    let duration = Int(seconds.rounded())
    let clock = String(
      format: "%02d %02d %02d", duration / 3600, (duration / 60) % 60, duration % 60)
    return compact.contains("duration" + String(duration) + "saudio")
      || text.contains(" duration " + String(duration) + "s ")
      || text.contains(" duration " + String(duration) + " s ")
      || text.contains(" duration " + clock + " ")
      || text.contains(" duration " + String(duration / 60) + "m " + String(duration % 60) + "s ")
  }
  static func generatedProject(_ name: String) -> Bool {
    name.wholeMatch(of: try! Regex(#"JetDive [0-9A-F]{8}"#)) != nil
  }
  static func seconds(_ value: String) -> Double? {
    let parts = value.dropLast().split(separator: "/")
    guard value.hasSuffix("s"), parts.count == 2, let count = Double(parts[0]),
      let scale = Double(parts[1]), scale > 0, count.isFinite
    else { return nil }
    return count / scale
  }
  static func durationMatches(_ timecode: String, expected: Double) -> Bool {
    let fields = timecode.replacingOccurrences(of: ";", with: ":").components(separatedBy: ":")
    guard fields.count == 4, let h = Double(fields[0]), let m = Double(fields[1]),
      let s = Double(fields[2]), Int(fields[3]) != nil
    else { return false }
    return abs(h * 3600 + m * 60 + s - expected) < 1
  }
}

@MainActor private struct ResolveUI {
  let app: NSRunningApplication
  var pid: pid_t { app.processIdentifier }
  var window: AXUIElement? {
    guard let main = Control.attribute(pid, "AXFocusedWindow") else { return nil }
    if let focus = Control.focus(pid), string(focus, "AXIdentifier") == "PathTextField",
      let sheet = Control.read(focus, "AXWindow"), CFGetTypeID(sheet) == AXUIElementGetTypeID()
    {
      return (sheet as! AXUIElement)
    }
    return main
  }
  func exportDetails(_ dialog: AXUIElement) -> [String] {
    var labels = [String]()
    var queue = [dialog]
    var i = 0
    while i < queue.count && i < 100 {
      let node = queue[i]
      i += 1
      if ["AXMenuBar", "AXMenu", "AXWebArea"].contains(string(node, "AXRole")) { continue }
      for key in ["AXValue", "AXTitle", "AXDescription", "AXHelp"] {
        let attr = Control.read(node, key)
        let value = (attr as? String) ?? (attr as? NSAttributedString)?.string ?? ""
        if !value.isEmpty && !labels.contains(value) { labels.append(value) }
      }
      queue.append(contentsOf: children(node).prefix(50))
    }
    return labels
  }
  func generatedProject() -> String? {
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.25)
    let windows = Control.read(root, "AXWindows") as? [AXUIElement] ?? []
    let names = Set(windows.map(Control.name).filter(ResolveImport.generatedProject))
    return names.count == 1 ? names.first : nil
  }
  func item(_ win: AXUIElement, _ file: URL) -> AXUIElement? {
    find(win, "AXImage") {
      [
        Control.name($0), string($0, "AXIdentifier"), string($0, "AXDescription"),
        string($0, "AXTitle"),
      ].contains(file.lastPathComponent)
    }
  }
  func selected(_ e: AXUIElement) -> Bool {
    if (Control.read(e, "AXSelected") as? NSNumber)?.boolValue == true { return true }
    if let parent = Control.read(e, "AXParent"), CFGetTypeID(parent) == AXUIElementGetTypeID(),
      let items = Control.read(parent as! AXUIElement, "AXSelectedChildren") as? [AXUIElement]
    {
      return items.contains { CFEqual(e, $0) }
    }
    return false
  }
  func selectFile(_ e: AXUIElement, win: AXUIElement) async throws {
    try checked()
    if selected(e) { return }
    _ = AXUIElementSetAttributeValue(e, "AXSelected" as CFString, kCFBooleanTrue)
    try await Task.sleep(nanoseconds: 180_000_000)
    if selected(e) { return }
    guard let p = Control.center(e), Control.onScreen(p) else { return }
    try await PointerMotion.move(to: p, in: app)
    try checked()
    var hit: AXUIElement?
    guard let current = window, CFEqual(current, win),
      AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit)
        == .success,
      let hit, CFEqual(hit, e)
    else { return }
    for kind in [CGEventType.leftMouseDown, .leftMouseUp] {
      guard
        let event = CGEvent(
          mouseEventSource: nil, mouseType: kind, mouseCursorPosition: p, mouseButton: .left)
      else { return }
      event.setIntegerValueField(.mouseEventClickState, value: 1)
      PointerMotion.send(event)
    }
    try await Task.sleep(nanoseconds: 250_000_000)
  }
  func folderShown(_ win: AXUIElement, _ file: URL) -> Bool {
    find(win, "AXPopUpButton") {
      string($0, "AXIdentifier") == "where popup"
        && [string($0, "AXValue"), string($0, "AXTitle")].contains(
          file.deletingLastPathComponent().lastPathComponent)
    } != nil
  }
  func checked() throws {
    try Task.checkCancellation()
    guard AXIsProcessTrusted() else { throw Issue(Access.accessibility) }
    guard app.isActive, ResolveEdit.isResolve(app), !app.isTerminated else {
      throw Issue("Resolve lost focus. Review its window before continuing.")
    }
  }
  func string(_ e: AXUIElement, _ key: String) -> String { Control.read(e, key) as? String ?? "" }
  func children(_ e: AXUIElement) -> [AXUIElement] {
    Control.read(e, "AXChildren") as? [AXUIElement] ?? []
  }
  func find(_ root: AXUIElement, _ role: String, _ predicate: (AXUIElement) -> Bool) -> AXUIElement?
  {
    var list = [root]
    var i = 0
    let started = ProcessInfo.processInfo.systemUptime
    while i < list.count && i < 320 && ProcessInfo.processInfo.systemUptime - started < 0.55 {
      let node = list[i]
      i += 1
      let kind = string(node, "AXRole")
      if kind == role && predicate(node) { return node }
      if !["AXMenuBar", "AXWebArea"].contains(kind) {
        list.append(contentsOf: children(node).prefix(100))
      }
    }
    return nil
  }
  func named(_ root: AXUIElement, _ role: String, _ name: String) -> AXUIElement? {
    find(root, role) { Control.name($0) == name }
  }
  func wait(_ label: String, _ condition: (AXUIElement) -> Bool) async throws -> AXUIElement {
    let end = Date().addingTimeInterval(30)
    while Date() < end {
      try checked()
      if let win = window, condition(win) { return win }
      try await Task.sleep(nanoseconds: 180_000_000)
    }
    throw Issue("Resolve didn’t confirm " + label + ". Check the current dialog.")
  }
  func press(_ element: AXUIElement?, in win: AXUIElement, move: Bool = true) async throws {
    guard let element, Control.read(element, "AXEnabled") as? Bool != false else {
      throw Issue("Resolve control unavailable. Check the current window.")
    }
    try checked()
    if move, let p = Control.center(element), Control.onScreen(p) {
      try await PointerMotion.move(to: p, in: app)
    }
    try checked()
    guard let current = window, CFEqual(current, win),
      Control.read(element, "AXEnabled") as? Bool != false,
      AXUIElementPerformAction(element, "AXPress" as CFString) == .success
    else { throw UnconfirmedPress() }
  }
  func menu(_ names: [String], in win: AXUIElement) async throws {
    guard var current = Control.attribute(pid, "AXMenuBar") else {
      throw Issue("No Resolve menu bar.")
    }
    for name in names {
      guard
        let item = children(current).first(where: {
          Control.name($0).replacingOccurrences(of: "&", with: "").replacingOccurrences(
            of: "...", with: "…") == name
        })
      else { throw Issue("Missing Resolve menu item “" + name + "”.") }
      if name == names.last {
        try await press(item, in: win, move: false)
        return
      }
      guard let menu = children(item).first(where: { string($0, "AXRole") == "AXMenu" }) else {
        throw Issue("Resolve submenu unavailable.")
      }
      current = menu
    }
  }
  func key(_ code: Int, flags: CGEventFlags = []) throws {
    try checked()
    guard Control.focus(pid).map(Control.secure) != true else {
      throw Issue("Secure input active.")
    }
    for down in [true, false] {
      guard let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)
      else {
        throw Issue("Key unavailable.")
      }
      e.flags = flags
      PointerMotion.send(e)
    }
  }
  func fill(_ field: AXUIElement?, with value: String) throws {
    try checked()
    guard let field, !Control.secure(field), string(field, "AXRole") == "AXTextField",
      AXUIElementSetAttributeValue(field, "AXValue" as CFString, value as CFString) == .success,
      string(field, "AXValue") == value
    else { throw Issue("Resolve didn’t accept the field value.") }
  }
}

extension Session {
  func importCuts(_ file: URL, render: Bool, resumeExport: Bool = false) async throws {
    if state?.resolveImport == nil { state?.resolveImport = try ResolveImport(file: file) }
    guard var run = state?.resolveImport else { throw CancellationError() }
    guard AXIsProcessTrusted() else {
      if !run.requestedAccess {
        run.requestedAccess = true
        state?.resolveImport = run
        _ = AXIsProcessTrustedWithOptions(
          [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
      }
      log("Timeline ready", file.path, "film")
      pause()
      phase = "Enable Accessibility · Resume"
      toast(Access.accessibility + " Then press Resume.", attention: true)
      return
    }
    if !alwaysAllow && run.stage == 0 {
      try await review(
        resumeExport
          ? "Resume the open local JetDive Highlights export"
          : "Create a new local Resolve project and import " + file.lastPathComponent,
        protected: false)
    }
    trackInput?(true)
    phase = "Connecting to Resolve"
    let ws = NSWorkspace.shared
    let app: NSRunningApplication
    if let running = ws.runningApplications.first(where: ResolveEdit.isResolve) {
      app = running
    } else if run.pid == nil,
      let url = ws.urlForApplication(
        withBundleIdentifier: "com.blackmagic-design.DaVinciResolveLite")
        ?? ws.urlForApplication(withBundleIdentifier: "com.blackmagic-design.DaVinciResolve")
    {
      app = try await ws.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    } else {
      throw Issue("Couldn’t find the Resolve app for this task.")
    }
    try Task.checkCancellation()
    guard ResolveEdit.isResolve(app), run.pid == nil || run.pid == app.processIdentifier else {
      throw Issue("Resolve restarted. Check the project before trying again.")
    }
    run.pid = app.processIdentifier
    state?.resolveImport = run
    if !app.isActive {
      NSApp.yieldActivation(to: app)
      app.activate(options: [])
    }
    for _ in 0..<80 {
      if app.isActive && app.isFinishedLaunching { break }
      try await Task.sleep(nanoseconds: 200_000_000)
    }
    if !app.isActive, let url = app.bundleURL {
      try Task.checkCancellation()
      let config = NSWorkspace.OpenConfiguration()
      config.activates = true
      _ = try await ws.openApplication(at: url, configuration: config)
      try await Task.sleep(nanoseconds: 500_000_000)
    }
    let ui = ResolveUI(app: app)
    func advance(_ stage: Int) {
      run.stage = stage
      state?.resolveImport = run
      log("Resolve step " + String(stage), phase, "film")
    }
    if run.stage == 0 && resumeExport {
      phase = "Finding the open Quick Export dialog"
      _ = try await ui.wait("Quick Export for JetDive Highlights") {
        ui.named($0, "AXButton", "Export") != nil && ui.named($0, "AXButton", "Cancel") != nil
      }
      guard let project = ui.generatedProject() else {
        throw Issue("Couldn’t identify a single JetDive project in Resolve. Export stopped.")
      }
      run.project = project
      advance(8)
    }
    if run.stage == 0, let win = ui.window, Control.name(win) == "Select files to import",
      let name = ui.generatedProject(), ui.folderShown(win, file)
    {
      run.project = name
      phase = "Resuming timeline import"
      advance(3)
    }
    if run.stage == 0 {
      phase = "Creating a local project"
      let win = try await ui.wait("the project window") {
        Control.name($0) == "Project Manager" || ui.named($0, "AXButton", "Quick Export") != nil
      }
      if Control.name(win) == "Project Manager" {
        guard let local = ui.named(win, "AXCheckBox", "Local"),
          (Control.read(local, "AXValue") as? NSNumber)?.boolValue == true
        else {
          throw Issue("Select the Local project library in Resolve.")
        }
        try await ui.press(ui.named(win, "AXButton", "New Project"), in: win)
      } else {
        guard Control.read(win, "AXEdited") as? Bool != true,
          Control.name(win).hasPrefix("JetDive ")
        else {
          throw Issue(
            "Open Resolve’s Local Project Manager first. The current project was left alone.")
        }
        try await ui.menu(["File", "New Project…"], in: win)
      }
      advance(1)
    }
    if run.stage == 1 {
      let win = try await ui.wait("New Project") { Control.name($0) == "Create New Project" }
      let field = ui.find(win, "AXTextField") {
        ui.string($0, "AXValue").hasPrefix("New Project") || ui.string($0, "AXValue") == run.project
      }
      try ui.fill(field, with: run.project)
      try await ui.press(ui.named(win, "AXButton", "Create"), in: win)
      advance(2)
    }
    if run.stage == 2 {
      phase = "Opening timeline import"
      let win = try await ui.wait("the new project") { Control.name($0) == run.project }
      try await ui.menu(["File", "Import", "Timeline…"], in: win)
      advance(3)
    }
    if run.stage == 3 {
      phase = "Selecting the timeline file"
      let picker = try await ui.wait("the file picker") {
        Control.name($0) == "Select files to import"
      }
      try await Task.sleep(nanoseconds: 700_000_000)
      if ui.folderShown(picker, file), let icon = ui.item(picker, file) {
        try await ui.selectFile(icon, win: picker)
      }
      if let icon = ui.item(picker, file), ui.selected(icon) {
        advance(5)
      } else {
        try ui.key(kVK_ANSI_G, flags: [.maskCommand, .maskShift])
        advance(4)
      }
    }
    if run.stage == 4 {
      let win = try await ui.wait("Go to Folder") {
        ui.find($0, "AXTextField") { ui.string($0, "AXIdentifier") == "PathTextField" } != nil
      }
      let field = ui.find(win, "AXTextField") { ui.string($0, "AXIdentifier") == "PathTextField" }
      try ui.fill(field, with: file.path)
      try await Task.sleep(nanoseconds: 350_000_000)
      guard let field, let focused = Control.focus(ui.pid), CFEqual(field, focused),
        ui.string(field, "AXValue") == file.path
      else { throw Issue("Check the file picker path.") }
      try ui.key(kVK_Return)
      advance(5)
    }
    if run.stage == 5 {
      let win = try await ui.wait("the selected timeline") { root in
        if Control.name(root) == "Import a Timeline From File" { return true }
        return
          Control.name(root) == "Select files to import"
          && ui.item(root, file).map(ui.selected) == true
      }
      guard try Data(contentsOf: file) == run.content else { throw Issue("Timeline changed.") }
      if Control.name(win) == "Select files to import" {
        try await ui.press(ui.named(win, "AXButton", "Import"), in: win)
      }
      advance(6)
    }
    if run.stage == 6 {
      phase = "Checking the source and cuts"
      let win = try await ui.wait("timeline settings") {
        Control.name($0) == "Import a Timeline From File"
      }
      guard try Data(contentsOf: file) == run.content,
        ui.find(win, "AXTextField", { ui.string($0, "AXValue") == file.path }) != nil,
        ui.find(win, "AXTextField", { ui.string($0, "AXValue") == "JetDive Highlights" }) != nil,
        let automatic = ui.named(
          win, "AXCheckBox", "Automatically import source clips into media pool"),
        (Control.read(automatic, "AXValue") as? NSNumber)?.boolValue == true
      else { throw Issue("Resolve’s source or timeline settings didn’t match.") }
      try await ui.press(ui.named(win, "AXButton", "Ok"), in: win)
      advance(7)
    }
    if run.stage == 7 {
      phase = "Verifying Resolve timeline"
      let win = try await ui.wait("the imported duration") { root in
        Control.name(root) == run.project
          && ui.find(root, "AXTextField") {
            ui.string($0, "AXDescription") == "Duration"
              && ResolveImport.durationMatches(
                ui.string($0, "AXValue"), expected: run.expectedDuration)
          } != nil
      }
      try await ui.menu(["File", "Save Project"], in: win)
      try await Task.sleep(nanoseconds: 400_000_000)
      try ui.checked()
      guard let current = ui.window, Control.name(current) == run.project else {
        throw Issue("Check the save dialog in Resolve.")
      }
      if !render {
        finish(
          "Verified timeline in Resolve project " + run.project + ". Timeline file at " + file.path)
        return
      }
      phase = "Opening Quick Export"
      try await ui.press(ui.named(current, "AXButton", "Quick Export"), in: current)
      advance(8)
    }
    if run.stage == 8 {
      phase = "Checking local H.264 export"
      let dialog = try await ui.wait(
        "the local H.264 Master preset, JetDive Highlights and its duration"
      ) { win in
        ui.named(win, "AXButton", "Export") != nil
          && ResolveImport.matchesExport(ui.exportDetails(win), seconds: run.expectedDuration)
      }
      try await Task.sleep(nanoseconds: 350_000_000)
      guard ResolveImport.matchesExport(ui.exportDetails(dialog), seconds: run.expectedDuration),
        ui.generatedProject() == run.project,
        !FileManager.default.fileExists(atPath: run.destination.path)
      else { throw Issue("Project, export settings or output changed. Export stopped.") }
      try await ui.press(ui.named(dialog, "AXButton", "Export"), in: dialog)
      advance(9)
    }
    func saveWindow(_ w: AXUIElement) -> Bool {
      Control.name(w).hasPrefix("Choose Export Path")
        && ui.find(w, "AXTextField") { ui.string($0, "AXIdentifier") == "saveAsNameTextField" }
          != nil
    }
    if run.stage == 9 {
      phase = "Choosing a new render file"
      let w = try await ui.wait("the Save dialog", saveWindow)
      try ui.fill(
        ui.find(w, "AXTextField") { ui.string($0, "AXIdentifier") == "saveAsNameTextField" },
        with: run.outputName)
      try await Task.sleep(nanoseconds: 500_000_000)
      if ui.folderShown(w, file) {
        advance(11)
      } else {
        try ui.key(kVK_ANSI_G, flags: [.maskCommand, .maskShift])
        advance(10)
      }
    }
    if run.stage == 10 {
      let w = try await ui.wait("the export folder field") {
        ui.find($0, "AXTextField") { ui.string($0, "AXIdentifier") == "PathTextField" } != nil
      }
      let path = file.deletingLastPathComponent().path + "/"
      let field = ui.find(w, "AXTextField") { ui.string($0, "AXIdentifier") == "PathTextField" }
      try ui.fill(field, with: path)
      try await Task.sleep(nanoseconds: 450_000_000)
      guard let field, let focus = Control.focus(ui.pid), CFEqual(field, focus),
        ui.string(field, "AXValue") == path
      else { throw Issue("Could not verify the export folder.") }
      try ui.key(kVK_Return)
      advance(11)
    }
    if run.stage == 11 {
      let w = try await ui.wait("the JetDive output folder") { w in
        saveWindow(w) && ui.folderShown(w, file)
      }
      guard
        ui.find(
          w, "AXTextField",
          {
            ui.string($0, "AXIdentifier") == "saveAsNameTextField"
              && ui.string($0, "AXValue") == run.outputName
          }) != nil,
        !FileManager.default.fileExists(atPath: run.destination.path)
      else { throw Issue("Unexpected export name or existing file. Stopped.") }
      try await ui.press(ui.named(w, "AXButton", "Save"), in: w)
      advance(12)
    }
    phase = "Waiting for Resolve’s render"
    let deadline = Date().addingTimeInterval(600)
    while Date() < deadline {
      try await Task.sleep(nanoseconds: 700_000_000)
      if FileManager.default.fileExists(atPath: run.destination.path),
        await ResolveImport.validMovie(run.destination, expected: run.expectedDuration)
      {
        try Task.checkCancellation()
        finish("Verified Resolve export at " + run.destination.path)
        return
      }
      if let front = ui.window, let progress = ui.find(front, "AXProgressIndicator", { _ in true }),
        let value = Control.read(progress, "AXValue") as? NSNumber
      {
        phase = "Resolve rendering · " + value.stringValue + "%"
      } else if let front = ui.window, ui.named(front, "AXButton", "Replace") != nil {
        throw Issue("Resolve requested overwrite. No replacement authorized.")
      }
    }
    throw Issue("No verified render appeared at " + run.destination.path)
  }
}
