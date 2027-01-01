import AppKit
import ApplicationServices
import Carbon

/// Only direct local commands or the Resolve panel can enter this dispatcher.
/// It never accepts key codes or executable instructions from a model.
enum ResolveEdit: String, CaseIterable, Identifiable {
  case split, marker, transition, markIn, markOut, clearMarks, insert, overwrite, trimStart,
    trimEnd, enable, link, play, stop, back, forward, previous, next, start, end, undo, redo,
    editPage, colorPage, deliverPage
  var id: String { rawValue }
  var title: String { phrases[0].prefix(1).uppercased() + phrases[0].dropFirst() }
  var phrases: [String] {
    switch self {
    case .split:
      return [
        "split clip", "split the clip", "split this clip", "cut here", "cut the clip",
        "split at playhead", "split at the playhead", "cut at the playhead", "add edit",
        "split here", "blade the clip",
      ]
    case .marker:
      return ["add marker", "mark here", "add a marker", "drop a marker", "place a marker"]
    case .transition:
      return [
        "add transition", "add a transition", "add a cross dissolve", "add video transition",
        "apply default transition", "add a video transition",
      ]
    case .markIn: return ["mark in", "set in point", "set the in point", "mark in point"]
    case .markOut: return ["mark out", "set out point", "set the out point", "mark out point"]
    case .clearMarks: return ["clear in and out", "clear marks", "clear in and out points"]
    case .insert: return ["insert clip", "insert the clip", "insert at playhead"]
    case .overwrite: return ["overwrite clip", "overwrite the clip"]
    case .trimStart:
      return [
        "trim start to playhead", "trim the start to the playhead", "trim start",
        "trim the beginning", "ripple start to playhead",
      ]
    case .trimEnd:
      return [
        "trim end to playhead", "trim the end to the playhead", "trim end", "trim the end",
        "ripple end to playhead",
      ]
    case .enable: return ["toggle clip", "toggle clip enabled", "toggle selected clip"]
    case .link: return ["link clips", "toggle linked clips", "link selected clips"]
    case .play:
      return ["play timeline", "play", "play the video", "play the timeline", "play forward"]
    case .stop:
      return [
        "pause playback", "pause", "pause the video", "pause timeline", "stop playback",
        "stop the video",
      ]
    case .back: return ["previous frame", "one frame back", "go back one frame", "back one frame"]
    case .forward:
      return ["next frame", "one frame forward", "go forward one frame", "forward one frame"]
    case .previous:
      return ["previous edit", "previous clip", "go to the previous clip", "previous cut"]
    case .next: return ["next edit", "next clip", "go to the next clip", "next cut"]
    case .start: return ["timeline start", "go to the beginning", "start of timeline"]
    case .end: return ["timeline end", "go to the end", "end of timeline"]
    case .undo: return ["undo edit", "undo", "undo that", "undo last edit"]
    case .redo: return ["redo edit", "redo", "redo that"]
    case .editPage:
      return ["edit page", "open edit page", "switch to the edit page", "go to the edit page"]
    case .deliverPage:
      return ["deliver page", "open deliver page", "go to the deliver page", "open export page"]
    case .colorPage:
      return ["color page", "open color page", "switch to the color page", "go to the color page"]
    }
  }
  static func parse(_ input: String, active: Bool) -> Self? {
    var phrase = input.lowercased().replacingOccurrences(of: "da vinci", with: "davinci")
    var allowed = active
    for app in ["davinci resolve", "resolve", "davinci"] {
      for prefix in ["in " + app + " ", "in " + app + ", ", app + " ", app + ", "]
      where phrase.hasPrefix(prefix) {
        phrase = String(phrase.dropFirst(prefix.count))
        allowed = true
      }
      if phrase.hasSuffix(" in " + app) {
        phrase = String(phrase.dropLast(app.count + 4))
        allowed = true
      }
    }
    guard allowed else { return nil }
    return allCases.first { $0.phrases.contains(phrase) }
  }
  static func isResolve(_ app: NSRunningApplication?) -> Bool {
    guard let id = app?.bundleIdentifier?.lowercased() else { return false }
    return [
      "com.blackmagic-design.davinciresolvelite", "com.blackmagic-design.davinciresolve",
      "com.blackmagic-design.davinciresolvestudio",
    ].contains(id)
  }
  var menus: [String] {
    switch self {
    case .split: return ["Split Clip", "Razor"]
    case .marker: return ["Add Marker"]
    case .transition:
      return ["Add Video Only Transition", "Add Video Transition", "Add Transition"]
    case .markIn: return ["Mark In"]
    case .markOut: return ["Mark Out"]
    case .clearMarks: return ["Clear In and Out", "Clear In and Out Points"]
    case .insert: return ["Insert"]
    case .overwrite: return ["Overwrite"]
    case .trimStart: return ["Ripple Start to Playhead", "Ripple Start to Current Time"]
    case .trimEnd: return ["Ripple End to Playhead", "Ripple End to Current Time"]
    case .enable: return ["Enable Clip"]
    case .link: return ["Link Clips"]
    case .undo: return ["Undo"]
    case .redo: return ["Redo"]
    default: return []
    }
  }
  var shortcut: (Int, CGEventFlags)? {
    switch self {
    case .split: return (kVK_ANSI_B, .maskCommand)
    case .marker: return (kVK_ANSI_M, [])
    case .transition: return (kVK_ANSI_T, .maskCommand)
    case .markIn: return (kVK_ANSI_I, [])
    case .markOut: return (kVK_ANSI_O, [])
    case .clearMarks: return (kVK_ANSI_X, .maskAlternate)
    case .insert: return (kVK_F9, [])
    case .overwrite: return (kVK_F10, [])
    case .enable: return (kVK_ANSI_D, [])
    case .link: return (kVK_ANSI_L, [.maskAlternate, .maskCommand])
    case .play: return (kVK_ANSI_L, [])
    case .stop: return (kVK_ANSI_K, [])
    case .back: return (kVK_LeftArrow, [])
    case .forward: return (kVK_RightArrow, [])
    case .previous: return (kVK_UpArrow, [])
    case .next: return (kVK_DownArrow, [])
    case .start: return (kVK_Home, [])
    case .end: return (kVK_End, [])
    case .undo: return (kVK_ANSI_Z, .maskCommand)
    case .redo: return (kVK_ANSI_Z, [.maskShift, .maskCommand])
    case .editPage: return (kVK_ANSI_4, .maskShift)
    case .deliverPage: return (kVK_ANSI_8, .maskShift)
    case .colorPage: return (kVK_ANSI_6, .maskShift)
    case .trimStart, .trimEnd: return nil
    }
  }
  private func menuItem(_ app: AXUIElement) -> AXUIElement? {
    guard !menus.isEmpty, let bar = Control.read(app, "AXMenuBar"),
      CFGetTypeID(bar) == AXUIElementGetTypeID()
    else { return nil }
    let start = ProcessInfo.processInfo.systemUptime
    func visit(_ element: AXUIElement, _ depth: Int) -> AXUIElement? {
      guard depth <= 6, ProcessInfo.processInfo.systemUptime - start < 0.45,
        let children = Control.read(element, "AXChildren") as? [AXUIElement]
      else { return nil }
      for e in children {
        let name = Control.name(e).replacingOccurrences(of: "&", with: "")
        if depth == 0 && !["Edit", "Trim", "Timeline", "Clip", "Mark", "Playback"].contains(name) {
          continue
        }
        if menus.contains(name), Control.read(e, "AXRole") as? String == "AXMenuItem" { return e }
        if let item = visit(e, depth + 1) { return item }
      }
      return nil
    }
    return visit(bar as! AXUIElement, 0)
  }
  @MainActor func apply(to preferred: NSRunningApplication?) async throws {
    let current =
      Self.isResolve(preferred)
      ? preferred : NSWorkspace.shared.runningApplications.first(where: Self.isResolve)
    guard let app = current, !app.isTerminated else {
      throw Issue("Open a project and select a timeline in DaVinci Resolve first.")
    }
    guard AXIsProcessTrusted() else {
      throw Issue(Access.accessibility)
    }
    if !app.isActive {
      app.activate(options: [])
      try await Task.sleep(nanoseconds: 250_000_000)
    }
    try Task.checkCancellation()
    guard app.isActive else {
      throw Issue("Bring the Resolve timeline to the front and try again.")
    }
    let target = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(target, 0.25)
    guard let window = Control.read(target, "AXFocusedWindow"),
      CFGetTypeID(window) == AXUIElementGetTypeID()
    else { throw Issue("Select a timeline in Resolve first.") }
    let win = window as! AXUIElement
    guard Control.read(win, "AXModal") as? Bool != true,
      !Control.name(win).lowercased().contains("project manager")
    else { throw Issue("Close the dialog and select a Resolve timeline.") }
    if let focus = Control.read(target, "AXFocusedUIElement"),
      CFGetTypeID(focus) == AXUIElementGetTypeID()
    {
      let el = focus as! AXUIElement
      if Control.secure(el)
        || ["AXTextField", "AXTextArea", "AXComboBox"].contains(
          Control.read(el, "AXRole") as? String ?? "")
      {
        throw Issue("A text field is active. Select the timeline in Resolve.")
      }
    }
    if let item = menuItem(target) {
      guard app.isActive, Control.read(item, "AXEnabled") as? Bool != false,
        AXUIElementPerformAction(item, "AXPress" as CFString) == .success
      else { throw Issue("Resolve can’t apply this edit to the current selection.") }
      return
    }
    guard app.isActive, let (key, flags) = shortcut else {
      throw Issue("This edit requires its English Resolve menu. Select the clip on the Edit page.")
    }
    for down in [true, false] {
      guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: down)
      else { throw Issue("Couldn’t send the Resolve shortcut.") }
      event.flags = flags
      PointerMotion.send(event, to: app.processIdentifier)
    }
  }
}
