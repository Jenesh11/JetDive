import AppKit
import CoreML
import ScreenCaptureKit
import Vision

enum Access {
  static let accessibility =
    "macOS Accessibility is off for this build. In System Settings → Privacy & Security → Accessibility, enable JetDive and retry."
  static let screen =
    "Screen capture isn’t authorized for this build. Enable JetDive under System Settings → Privacy & Security → Screen & System Audio Recording, then reopen if prompted."
  static let messages =
    "macOS denied Messages automation. Enable Messages under System Settings → Privacy & Security → Automation → JetDive."
  static func voice(speech: Bool, microphone: Bool) -> String? {
    guard !speech || !microphone else { return nil }
    return "Enable JetDive in System Settings → Privacy & Security → "
      + (speech ? "Microphone." : "Speech Recognition.")
  }
  static func fileError(_ error: Error, at url: URL) -> Error {
    let e = error as NSError
    guard
      (e.domain == NSCocoaErrorDomain
        && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(e.code))
        || (e.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(e.code))
    else { return error }
    return Issue(
      "Access denied at \(url.path). Check Finder → Get Info → Sharing & Permissions and System Settings → Privacy & Security → Files & Folders → JetDive."
    )
  }
}

extension Control {
  static func attribute(_ pid: pid_t, _ key: String) -> AXUIElement? {
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.2)
    guard let raw = read(root, key), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
    return (raw as! AXUIElement)
  }
  static func focus(_ pid: pid_t) -> AXUIElement? { attribute(pid, "AXFocusedUIElement") }

  static func match(_ query: String, in items: [Control]) throws -> Control {
    let name = query.lowercased()
    let exact = items.filter { $0.title.lowercased() == name }
    let matches =
      exact.isEmpty ? items.filter { $0.title.localizedCaseInsensitiveContains(name) } : exact
    let buttons = matches.filter {
      ["Button", "Link", "MenuItem", "CheckBox", "RadioButton", "Tab"].contains($0.role)
    }
    let best = buttons.isEmpty ? matches : buttons
    guard let first = best.first else { throw Issue("Couldn’t locate “\(query)” in this window.") }
    guard best.count == 1 else {
      throw Issue("Several controls match “\(query)”. Use a more specific label.")
    }
    return first
  }

  static func fingerprint(_ controls: [Control]) -> [String] {
    controls.map { "\($0.label)@\(Int($0.position?.x ?? 0)),\(Int($0.position?.y ?? 0))" }
  }
}

// Capture one matched window only. The bitmap stays in this process and is
// discarded after recognition. Screen text is separately opt-in per task.
enum WindowText {
  static func point(_ box: CGRect, in frame: CGRect) -> CGPoint {
    CGPoint(x: frame.minX + box.midX * frame.width, y: frame.minY + (1 - box.midY) * frame.height)
  }
  static func recognize(_ image: CGImage) throws -> [(String, CGRect)] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    if let cpu = MLComputeDevice.allComputeDevices.first(where: {
      if case .cpu = $0 { return true }
      return false
    }) {
      request.setComputeDevice(cpu, for: .main)
    }
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).prefix(80).compactMap {
      guard let text = $0.topCandidates(1).first, text.confidence >= 0.65 else { return nil }
      return (String(text.string.prefix(100)), $0.boundingBox)
    }
  }
  static func read(_ pid: pid_t) async throws -> [Control] {
    guard AXIsProcessTrusted() else { throw Issue(Access.accessibility) }
    guard let window = Control.attribute(pid, "AXFocusedWindow"),
      let frame = Control.bounds(window),
      Control.focus(pid).map(Control.secure) != true
    else { throw Issue("No eligible focused window for screen text.") }
    guard CGPreflightScreenCaptureAccess() else { throw Issue(Access.screen) }
    let content = try await SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: true)
    let matches = content.windows.filter {
      $0.owningApplication?.processID == pid && $0.windowLayer == 0
        && abs($0.frame.minX - frame.minX) < 2 && abs($0.frame.minY - frame.minY) < 2
        && abs($0.frame.width - frame.width) < 2 && abs($0.frame.height - frame.height) < 2
    }
    guard matches.count == 1, let w = matches.first else {
      throw Issue("Couldn’t isolate the focused window for screen text.")
    }
    let config = SCStreamConfiguration()
    let scale = min(2, 2400 / max(frame.width, frame.height))
    config.width = Int(frame.width * scale)
    config.height = Int(frame.height * scale)
    config.showsCursor = false
    config.ignoreShadowsSingleWindow = true
    try Task.checkCancellation()
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: config)
    try Task.checkCancellation()
    let rows = try recognize(image)
    guard let current = Control.attribute(pid, "AXFocusedWindow"), CFEqual(current, window),
      Control.bounds(window) == frame, Control.focus(pid).map(Control.secure) != true
    else {
      throw Issue("The focused window changed while reading it.")
    }
    return rows.enumerated().map { i, row in
      Control(
        element: window, id: "v\(i)", role: "Screen text", title: row.0,
        position: point(row.1, in: frame))
    }
  }
}

enum PointerMotion {
  static let tag: Int64 = 0x4A_4554_4449_5645
  static func send(_ event: CGEvent, to pid: pid_t? = nil) {
    event.setIntegerValueField(.eventSourceUserData, value: tag)
    if let pid { event.postToPid(pid) } else { event.post(tap: .cghidEventTap) }
  }
  @MainActor static func move(to destination: CGPoint, in app: NSRunningApplication) async throws {
    guard let origin = CGEvent(source: nil)?.location, Control.onScreen(destination) else {
      throw Issue("The pointer target isn’t on screen.")
    }
    let frames = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 14
    for index in 1...frames {
      try Task.checkCancellation()
      let t = Double(index) / Double(frames)
      let progress = t * t * (3 - 2 * t)
      let point = CGPoint(
        x: origin.x + (destination.x - origin.x) * progress,
        y: origin.y + (destination.y - origin.y) * progress)
      guard app.isActive, NSEvent.pressedMouseButtons == 0,
        let event = CGEvent(
          mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point,
          mouseButton: .left)
      else {
        throw Issue("Pointer control interrupted.")
      }
      send(event)
      try await Task.sleep(nanoseconds: 16_000_000)
    }
  }
}

extension Control {
  @MainActor func validate(in app: NSRunningApplication) async throws -> CGPoint {
    guard let position, app.isActive else { throw Issue("Control no longer active.") }
    if id.hasPrefix("v") {
      let fresh = try await WindowText.read(app.processIdentifier)
      guard
        fresh.contains(where: { other in
          guard let p = other.position else { return false }
          return other.title == title && CFEqual(other.element, element)
            && hypot(p.x - position.x, p.y - position.y) < 4
        })
      else { throw Issue("The text moved or disappeared.") }
    } else {
      guard Self.name(element) == title, Self.center(element) == position, !Self.secure(element),
        Self.read(element, "AXEnabled") as? Bool != false
      else { throw Issue("The control moved or is disabled.") }
    }
    try Task.checkCancellation()
    guard app.isActive else { throw Issue("Focus changed.") }
    return position
  }
}

extension Control {
  static func selection(_ field: AXUIElement) -> NSRange? {
    guard !secure(field), let raw = read(field, "AXSelectedTextRange"),
      CFGetTypeID(raw) == AXValueGetTypeID()
    else { return nil }
    var range = CFRange()
    guard AXValueGetValue(raw as! AXValue, .cfRange, &range) else { return nil }
    return NSRange(location: range.location, length: range.length)
  }
  // Used only for explicit local waits. Never append field values to model context.
  static func focusContains(_ pid: pid_t, _ phrase: String) -> Bool {
    guard let field = focus(pid), !secure(field),
      ["AXTextArea", "AXTextField", "AXComboBox"].contains(read(field, "AXRole") as? String ?? ""),
      let value = read(field, "AXValue") as? String
    else { return false }
    return value.localizedCaseInsensitiveContains(phrase)
  }
  static func displayNumber(_ controls: [Control]) -> String? {
    for c in controls where c.role == "StaticText" && !secure(c.element) {
      if let raw = read(c.element, "AXValue") {
        let value = raw as? String ?? (raw as? NSNumber)?.stringValue ?? ""
        if value.contains(where: \.isNumber) { return value }
      }
    }
    return nil
  }
}
