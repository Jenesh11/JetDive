import AppKit

// Owned by the main actor. Keep outcomes, never live AX references.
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
  var asked = false
  var inApp = false
  var direct = false
  var privateRequest = false
  var changesDiscordDestination = false

  static func actionGoal(_ text: String) -> Bool {
    Desktop.normalize(text).range(
      of:
        #"(?i)^(?:open|navigate|go to|take me to|like|unlike|heart|react|follow|unfollow|reply|comment|tap|view|show|find|search|look up|click|press|point|highlight|type|enter|save|export|edit|download|send|post|message|text|launch|start|create|make|move|copy|rename|delete|share|scroll|play|trim|split|select|wait|upload|switch|close|turn|change|set|add|check|run)\b"#,
      options: .regularExpression) != nil
  }
  static func permissionClaim(_ text: String) -> Bool {
    let lower = text.lowercased()
    return [
      "permission", "no access", "don’t have access", "don't have access", "cannot access",
      "can't access", "can't control", "cannot control", "enable accessibility", "screen recording",
    ].contains(where: lower.contains)
  }
  static func observationClaim(_ text: String) -> Bool {
    let lower = text.lowercased().replacingOccurrences(of: "’", with: "'")
    return lower.range(of: #"\b(can't|cannot|couldn't|unable to|don't|didn't|do not) (?:currently |directly )?(?:see|find|locate|identify|view|observe|detect|read|interact|open|access)\b|\b(?:isn't|not) visible\b"#, options: .regularExpression) != nil
  }
  var needsEvidence: Bool { !dispatched.isEmpty || !failed.isEmpty || Self.actionGoal(goal) }
}

enum ActionPolicy {
  static func allowsModelAction(_ step: Step, goal: String, title: String = "") -> Bool {
    let explicit = TaskState.actionGoal(goal)
    switch step.action {
    case "search", "youtube", "wait", "point", "inspect": return true
    case "open":
      guard let destination = Destination.resolve(step.value) else { return true }
      if case .link(let url) = destination, !url.isFileURL {
        return goal.localizedCaseInsensitiveContains(step.value)
          || (explicit && url.query == nil && url.fragment == nil)
      }
      return explicit
    case "type":
      return explicit && goal.localizedCaseInsensitiveContains(step.value)
    case "press":
      guard explicit, !title.isEmpty else { return false }
      if ["like", "like post", "unlike", "follow", "unfollow"].contains(title.lowercased()) {
        let verb = title.lowercased().components(separatedBy: " ")[0]
        let command = Desktop.normalize(goal).lowercased()
        return command.hasPrefix(verb + " ") || command == verb
          || command == "click " + verb || (verb == "like" && command.hasPrefix("heart "))
      }
      return true
    case "key":
      if step.value == "cmd+t" { return BrowserNavigation.explicitlyNew(goal) }
      return explicit && ["tab", "escape", "cmd+l", "cmd+f"].contains(step.value)
    case "scroll": return explicit
    default: return false
    }
  }

  static func handoff(_ step: Step, title: String, app: String?) -> Bool {
    guard ["press", "key", "type"].contains(step.action) else { return false }
    if ["com.apple.mobilesms", "com.apple.mail"].contains(app?.lowercased() ?? "") { return true }
    if app?.lowercased().hasPrefix("com.hnc.discord") == true && step.action == "key" {
      return true
    }
    guard step.action == "press" else { return false }
    if title.range(of: #"(?i)^(?:view|open|go to|like|unlike) (?:this |the )?post$"#, options: .regularExpression) != nil { return false }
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
  func controls(_ app: NSRunningApplication?, screen: Bool, expanded: Bool = false, surface: Surface? = nil) async throws -> [Control] {
    guard let app, !Self.privateApp(app) else { throw Issue("Bring a supported app to the front.") }
    trusted = AXIsProcessTrusted()
    guard trusted else { throw Issue(Access.accessibility) }
    let pid = app.processIdentifier
    var items = await Control.visible(pid, expanded: expanded, surface: surface)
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
      throw Issue("The target changed while observing. Return to the intended window and retry.")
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
