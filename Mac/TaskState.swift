import AppKit

// Owned by the main actor. A suspended task keeps outcomes, never live AX references.
struct TaskState {
  var goal: String
  var share: Bool
  var screen: Bool
  var history = [String]()
  var failed = [Step]()
  var dispatched = [String]()
  var plan = ""
  var inFlight: String?
  var proof: String?
  var lastObservation = ""
  var direct: String?
  var asked = false
  var nextStep = 0
  var pinned: pid_t?
  var resolveImport: ResolveImport?

  mutating func interrupt() {
    if let inFlight {
      history.append("Interrupted after dispatch of \(inFlight). Check state. Never repeat it.")
      dispatched.append(inFlight)
      self.inFlight = nil
      proof = nil
    }
  }

  mutating func correct(_ text: String) {
    goal = String((goal + "\nCorrection (takes precedence): " + text).suffix(8000))
    plan = ""
    failed.removeAll()
    proof = nil
    lastObservation = ""
  }

  static func actionGoal(_ text: String) -> Bool {
    Desktop.normalize(text).range(
      of:
        #"(?i)^(?:open|navigate|go to|show|find|search|look up|click|press|point|highlight|type|enter|save|export|edit|download|send|post|message|text|launch|start|create|make|move|copy|rename|delete|share|scroll|play|trim|split|select|wait|upload|switch|close|turn|change|set|add|check|run)\b"#,
      options: .regularExpression) != nil
  }
  static func permissionClaim(_ text: String) -> Bool {
    let lower = text.lowercased()
    return [
      "permission", "no access", "don’t have access", "don't have access", "cannot access",
      "can't access", "can't control", "cannot control", "enable accessibility", "screen recording",
    ].contains(where: lower.contains)
  }
  var needsEvidence: Bool { !dispatched.isEmpty || !failed.isEmpty || Self.actionGoal(goal) }
}

enum ActionPolicy {
  static func review(_ step: Step, goal: String, title: String = "") -> Bool {
    switch step.action {
    case "wait", "point", "scroll": return false
    case "search", "youtube":
      return !goal.localizedCaseInsensitiveContains(step.value)
        || !["search", "find", "look up", "google"].contains(where: goal.lowercased().contains)
    case "open":
      guard let destination = Destination.resolve(step.value) else { return true }
      if case .link(let url) = destination { return !url.isFileURL }
      return !goal.localizedCaseInsensitiveContains(step.value)
    case "key", "press":
      // A label alone cannot tell us what a button or shortcut will do.
      return true
    default: return true
    }
  }
  static func handoff(_ step: Step, title: String, app: String?) -> Bool {
    guard ["press", "key", "type"].contains(step.action) else { return false }
    if ["com.apple.mobilesms", "com.apple.mail"].contains(app?.lowercased() ?? "") { return true }
    guard step.action == "press" else { return false }
    return title.range(
      of:
        #"(?i)\b(send|post|publish|purchase|buy|pay|transfer|share|allow|authorize|grant|erase|delete|install|password|sign in|confirm order)\b"#,
      options: .regularExpression) != nil
  }
}

extension Session {
  func toast(_ text: String, attention: Bool = false) {
    bannerJob?.cancel()
    banner = String(text.replacingOccurrences(of: "\n", with: " ").prefix(170))
    bannerWarning = attention
    bannerJob = Task { [weak self] in
      try? await Task.sleep(nanoseconds: attention ? 7_000_000_000 : 4_000_000_000)
      guard !Task.isCancelled else { return }
      self?.banner = ""
    }
  }
  func review(_ text: String, protected: Bool) async throws {
    try Task.checkCancellation()
    protectedReview = protected
    phase = "Review action"
    pending = text
    if !widget { showWindow?(.assistant) }
    let approved = await withCheckedContinuation { approval = $0 }
    guard approved else { throw CancellationError() }
    try Task.checkCancellation()
  }

  func takeOver(synthetic: Bool = false) {
    guard busy, !paused, pending.isEmpty, !synthetic else { return }
    pause()
  }

  func pause() {
    guard busy, !paused else { return }
    state?.interrupt()
    cancelRun()
    paused = true
    phase = "Paused"
    log("Paused", "Ready for a correction or Resume.", "pause.circle")
    toast("Paused · Resume or give a correction")
  }
  func resume() {
    guard paused, let state else { return }
    run(state.direct ?? state.goal, resuming: true)
  }

  func controls(_ app: NSRunningApplication?, screen: Bool) async throws -> [Control] {
    guard let app, !Self.privateApp(app) else { throw Issue("Bring a supported app to the front.") }
    trusted = AXIsProcessTrusted()
    guard trusted else { throw Issue(Access.accessibility) }
    let pid = app.processIdentifier
    var items = await Control.visible(pid)
    try Task.checkCancellation()
    if screen {
      do {
        let labels = try await WindowText.read(pid)
        items += labels.filter { item in !items.contains(where: { $0.title == item.title }) }
      } catch {
        try Task.checkCancellation()
        guard !items.isEmpty else { throw error }
        state?.screen = false
        log("Using Accessibility", error.localizedDescription)
        toast(error.localizedDescription, attention: true)
      }
    }
    try Task.checkCancellation()
    guard target?.processIdentifier == pid else {
      throw Issue("The target changed while observing. Resume in the intended window.")
    }
    return items
  }

  func verify(_ step: Step, before: [Control], app: NSRunningApplication?, report: String)
    async throws
  {
    phase = "Checking result"
    state?.proof = nil
    state?.lastObservation = ""
    if ["wait", "point", "type"].contains(step.action) || report.hasPrefix("Opened ") {
      state?.proof = report
    } else if state?.share == true {
      let prior = Control.fingerprint(before)
      for _ in 0..<6 {
        try await Task.sleep(nanoseconds: 170_000_000)
        guard let current = target, !Self.privateApp(current) else { break }
        let now = await Control.visible(current.processIdentifier)
        try Task.checkCancellation()
        if !now.isEmpty
          && (current.processIdentifier != app?.processIdentifier
            || Control.fingerprint(now) != prior)
        {
          state?.lastObservation =
            "Window or controls changed. Check the new labels against the goal."
          break
        }
      }
    } else {
      try await Task.sleep(nanoseconds: 250_000_000)
    }
    if state?.proof == nil && state?.lastObservation.isEmpty == true {
      state?.lastObservation = "Outcome unverified. Do not replay. Use wait or inspect."
    }
    let evidence = state?.proof ?? state?.lastObservation ?? ""
    state?.history.append(evidence)
    log("Checked", evidence, "eye")
  }
}
