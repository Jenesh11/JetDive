import AppKit

// Only explicit user instructions enter this path. Never split a URL, a message
// or a single literal "Type:" request into actions.
enum LocalFlow {
  static func parse(_ text: String) -> [Step]? {
    guard !text.contains("://"), !text.lowercased().hasPrefix("type: ") else { return nil }
    let words = text.replacingOccurrences(
      of: #"(?i),?\s+(?:and\s+)?then\s+"#, with: "\n", options: .regularExpression)
    let pieces = words.components(separatedBy: "\n")
    guard (2...20).contains(pieces.count), !text.contains("\n") else { return nil }
    var steps = [Step]()
    for (index, phrase) in pieces.enumerated() {
      let step: Step
      if ["create a new document", "new document", "create a new text document"].contains(
        phrase.lowercased())
      {
        step = Step("newDocument", "TextEdit")
      } else if phrase.lowercased().hasPrefix("type ") {
        guard let typed = Desktop.route("Type: " + phrase.dropFirst(5)) else { return nil }
        step = typed
      } else if let routed = Desktop.route(phrase) {
        step = routed
      } else {
        return nil
      }
      switch step.action {
      case "open": guard case .app = Destination.resolve(step.value) else { return nil }
      case "press", "point", "wait", "scroll": break
      case "type", "newDocument": guard index > 0 else { return nil }
      default: return nil
      }
      steps.append(step)
    }
    return steps
  }

  static func calculatorKey(_ control: Control, app: NSRunningApplication?) -> Bool {
    guard app?.bundleIdentifier == "com.apple.calculator", control.role == "Button" else {
      return false
    }
    return [
      "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "Add", "Subtract", "Multiply", "Divide",
      "Equals", "Point", "All Clear", "Clear",
    ].contains(control.title)
  }
}

extension Session {
  func runLocal(_ steps: [Step], initial: NSRunningApplication?) async throws {
    var app = initial
    let start = state?.nextStep ?? 0
    guard steps.indices.contains(start) else { throw Issue("Task changed. Start a new request.") }
    if let pid = state?.pinned, pid != app?.processIdentifier, steps[start].action != "open" {
      pause()
      toast("Return to the original app before resuming.", attention: true)
      return
    }
    for i in start..<steps.count {
      try Task.checkCancellation()
      let step = steps[i]
      let name = "\(i+1)/\(steps.count) · " + step.action.capitalized
      if steps.count > 1 {
        phase = name
        log(name, step.value, "list.number")
      }
      if step.action != "open" { state?.pinned = app?.processIdentifier }
      let report = try await performLocal(step, app: app)
      try Task.checkCancellation()
      state?.inFlight = nil
      state?.nextStep = i + 1
      state?.history.append(report)
      if i == steps.count - 1 {
        let verified =
          ["point", "wait", "type", "reveal", "newDocument"].contains(step.action)
          || report.hasPrefix("Opened ") || report.hasPrefix("Calculator shows ")
        finish((steps.count > 1 ? "\(steps.count) steps · " : "") + report, verified: verified)
        return
      }
      if step.action == "open", case .app(let url) = Destination.resolve(step.value) {
        guard
          let launched = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path
          })
        else { throw Issue("The launched app is no longer running.") }
        state?.pinned = launched.processIdentifier
        app = launched
        for _ in 0..<25 {
          try await Task.sleep(nanoseconds: 100_000_000)
          if launched.isActive
            && (!AXIsProcessTrusted()
              || Control.attribute(launched.processIdentifier, "AXFocusedWindow") != nil)
          {
            break
          }
        }
      }
      guard let app, target?.processIdentifier == app.processIdentifier else {
        pause()
        return
      }
    }
  }

  private func performLocal(_ instruction: Step, app: NSRunningApplication?) async throws -> String
  {
    var step = instruction
    var items = [Control]()
    var expected: AXUIElement?
    if ["press", "point", "wait", "type", "scroll"].contains(step.action), let app,
      !app.isActive, !Self.privateApp(app), target?.processIdentifier == app.processIdentifier
    {
      app.activate(options: [])
      try await Task.sleep(nanoseconds: 200_000_000)
    }
    if step.action == "newDocument" {
      guard let app, app.bundleIdentifier == "com.apple.TextEdit", app.isActive else {
        throw Issue("Open TextEdit before creating a document.")
      }
      guard AXIsProcessTrusted() else { throw Issue(Access.accessibility) }
      let pid = app.processIdentifier
      let old = Control.attribute(pid, "AXFocusedWindow")
      state?.inFlight = "New document"
      try Desktop.post(Step("key", "cmd+n"), pid: pid)
      for _ in 0..<25 {
        try await Task.sleep(nanoseconds: 100_000_000)
        guard app.isActive else { throw Issue("TextEdit lost focus. Check for a new document.") }
        if let win = Control.attribute(pid, "AXFocusedWindow"),
          old.map({ !CFEqual($0, win) }) ?? true,
          let field = Control.focus(pid), !Control.secure(field),
          Control.read(field, "AXRole") as? String == "AXTextArea",
          Control.read(field, "AXValue") as? String == ""
        {
          return "Verified a blank TextEdit document."
        }
      }
      throw Issue("Couldn’t verify a new blank TextEdit document. Nothing was typed.")
    }
    if ["point", "press"].contains(step.action) {
      phase = "Finding " + step.value
      guard let app else { throw Issue("Bring the target app to the front.") }
      var match: Control?
      for attempt in 0..<4 {
        items = try await controls(app, screen: state?.screen == true)
        do {
          match = try Control.match(step.value, in: items)
          break
        } catch {
          if attempt == 3 {
            throw Issue((app.localizedName ?? "App") + " · " + error.localizedDescription)
          }
          try await Task.sleep(nanoseconds: 180_000_000)
        }
      }
      guard let match else { throw Issue("Control missing.") }
      step.value = match.id
      if step.action == "press" {
        guard !ActionPolicy.handoff(step, title: match.title, app: app.bundleIdentifier) else {
          throw Issue("Review and complete “" + match.title + "” yourself in the target app.")
        }
        if !alwaysAllow || !LocalFlow.calculatorKey(match, app: app) {
          try await review(
            try describe(step, app: app, control: match, consent: true), protected: true)
        }
      }
    }
    if step.action == "resolve", ["overwrite", "trimStart", "trimEnd"].contains(step.value) {
      try await review(
        "Apply “" + (ResolveEdit(rawValue: step.value)?.title ?? step.value)
          + "” to the current selection in DaVinci Resolve?", protected: true)
    }
    if step.action == "type" {
      guard let app, !Self.privateApp(app),
        !ActionPolicy.handoff(step, title: "", app: app.bundleIdentifier)
      else {
        throw Issue("Select an ordinary text field. For Messages use Draft to or Send to.")
      }
      guard AXIsProcessTrusted() else { throw Issue(Access.accessibility) }
      guard let field = Control.focus(app.processIdentifier), !Control.secure(field) else {
        throw Issue("Focus an ordinary text field first.")
      }
      expected = field
      let selection = Control.selection(field)
      try await review(try describe(step, app: app, control: nil, consent: true), protected: true)
      guard Control.selection(field) == selection else {
        throw Issue("Selection changed. Nothing was typed.")
      }
    }
    let text = try await perform(step, app: app, controls: items, expectedFocus: expected)
    try Task.checkCancellation()
    if step.action == "press", let app {
      phase = "Checking result"
      let before = Control.fingerprint(items.filter { !$0.id.hasPrefix("v") })
      for _ in 0..<4 {
        try await Task.sleep(nanoseconds: 120_000_000)
        let fresh = await Control.visible(app.processIdentifier)
        try Task.checkCancellation()
        if app.bundleIdentifier == "com.apple.calculator", let number = Control.displayNumber(fresh)
        {
          return "Calculator shows " + number
        }
        if !fresh.isEmpty && Control.fingerprint(fresh) != before {
          return "Pressed the control. The window changed. Check the result."
        }
      }
    }
    return text
  }
}
