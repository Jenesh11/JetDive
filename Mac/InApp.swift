import AppKit

// Prefer a section of the active workspace to an identically named Mac app.
// Explicit application names and "launch" remain global shortcuts.
enum InApp {
  static let instagramInbox = "https://www.instagram.com/direct/inbox/"
  static let inboxLabels = ["messages", "direct messages", "inbox", "chats", "dms", "messenger"]
  static func intent(_ input: String, contextual: Bool) -> Step? {
    let text = Desktop.normalize(input).lowercased()
    if text.range(
      of:
        #"^(?:open|go to|show me|take me to) (?:my |the )?(?:(?:instagram|insta gram)(?:'s)? (?:messages|dms|inbox|direct messages)|(?:messages|dms|direct messages|inbox) (?:in|on|of) (?:my )?instagram|instagram (?:and |then |and then )?(?:open|go to) (?:my |the )?messages)$"#,
      options: .regularExpression) != nil
    {
      return Step("open", instagramInbox)
    }
    if text.range(
      of:
        #"^(?:like|heart) (?:it|(?:(?:this|that|the|a|current|visible|first|top) )+(?:instagram )?(?:post|reel|photo|video|picture))(?: (?:on|in) (?:my )?(?:instagram|feed|screen)(?: feed)?)?$"#,
      options: .regularExpression) != nil
    {
      return Step("reaction", "Like")
    }
    guard contextual,
      let prefix = text.range(
        of: #"^(?:open|show me|show|go to|navigate to|take me to|switch to) (?:my |the )?"#,
        options: .regularExpression)
    else { return nil }
    var value = String(text[prefix.upperBound...])
    for suffix in [" in it", " here", " in this app", " on this page", " tab", " section"]
    where value.hasSuffix(suffix) {
      value.removeLast(suffix.count)
    }
    if inboxLabels.contains(value) || ["dm", "dm's", "direct message", "messaging"].contains(value)
    {
      return Step("section", "Messages")
    }
    if [
      "settings", "notifications", "profile", "activity", "contacts", "photos", "notes",
      "preferences", "bookmarks", "saved", "reels", "explore", "home", "calendar", "friends",
      "account", "library", "history", "favorites",
    ].contains(value) {
      return Step("section", value)
    }
    // Unfamiliar section names can be resolved against the current UI without
    // teaching the planner an app's vocabulary. Never mask an explicit app launch.
    guard text != value, !value.isEmpty, value.count <= 64,
      Desktop.route(input) == nil, !value.contains("://"),
      value.range(
        of: #"\b(then|and|in|on|via|from|with|app|website)\b"#, options: .regularExpression) == nil
    else { return nil }
    return Step("lookup", value)
  }

  static func matches(_ step: Step, in items: [Control]) -> [Control] {
    let names = step.value == "Messages" ? inboxLabels : [step.value.lowercased()]
    let candidates = items.filter { item in
      let name = item.title.lowercased().replacingOccurrences(
        of: #"^(?:\(?\d+\+?\)?\s+)|(?:[, ]+\(?\d+\+?\)?(?: new| unread)?(?: messages?)?)$"#,
        with: "", options: .regularExpression)
      return names.contains(name)
        || (step.action == "reaction" && name == step.value.lowercased() + " post")
    }
    if step.action == "lookup" {
      return candidates.filter {
        ["Tab", "Link", "Row", "MenuItem"].contains($0.role)
          && !ActionPolicy.handoff(Step("press", $0.id), title: $0.title, app: nil)
      }
    }
    let primary = candidates.filter {
      ["Button", "Link", "Tab", "MenuItem", "CheckBox"].contains($0.role)
    }
    if !primary.isEmpty { return primary }
    // Some web buttons expose a label only on the child SVG image.
    let images = candidates.filter { $0.role == "Image" }
    if !images.isEmpty { return images }
    return step.action == "reaction" ? [] : candidates.filter { $0.role == "Screen text" }
  }
}

extension Session {
  // Returns false only when it is safe to hand the untouched task to the planner.
  func tryInApp(
    _ step: Step, goal: String, initial: NSRunningApplication?, currentSite: Desktop.Site
  ) async throws -> Bool {
    if step.action == "pageInfo", let initial {
      try await describePage(in: initial)
      return true
    }
    let inbox = step == Step("section", "Messages")
    if inbox && currentSite == .instagram {
      try await runLocal([Step("open", InApp.instagramInbox)], initial: initial)
      return true
    }
    #if TESTING
      if let simulate {
        simulate(step)
        finish("Simulated in-app action.")
        return true
      }
    #endif
    let launchingInstagram = currentSite == .instagram && Date().timeIntervalSince(lastLaunch) < 5
    if step.action == "lookup" && (!AXIsProcessTrusted() || Self.privateApp(initial)) {
      return false
    }
    guard AXIsProcessTrusted() else { throw Issue(Access.accessibility) }
    guard let app = initial, !Self.privateApp(app) else {
      throw Issue("Bring the intended window forward.")
    }
    let pid = app.processIdentifier
    let like = step.action == "reaction"
    let requiresInstagram = goal.localizedCaseInsensitiveContains("instagram") || launchingInstagram
    phase = "Finding " + step.value
    for attempt in 0..<(step.action == "lookup" ? 1 : 3) {
      try Task.checkCancellation()
      guard target?.processIdentifier == pid else { throw Issue("The active app changed.") }
      let surface = await Task.detached { Surface.capture(pid) }.value
      guard let surface else {
        try await Task.sleep(for: .milliseconds(200))
        continue
      }
      let instagram = surface.host == "instagram.com"
      if requiresInstagram && !instagram {
        try await Task.sleep(for: .milliseconds(250))
        continue
      }
      if inbox && instagram {
        try await runLocal([Step("open", InApp.instagramInbox)], initial: app)
        return true
      }
      let items = try await controls(
        app, screen: attempt > 0 && state?.screen == true, expanded: attempt > 0)
      guard surface.unchanged(pid) else { continue }
      var choices = InApp.matches(step, in: items)
      if like {
        let liked = InApp.matches(Step("reaction", "Unlike"), in: items)
        choices += liked
        choices.sort { ($0.position?.y ?? 0) < ($1.position?.y ?? 0) }
        if goal.range(of: #"(?i)\b(?:first|top)\b"#, options: .regularExpression) != nil {
          choices = Array(choices.prefix(1))
        }
      }
      if choices.count > 1 {
        ask(
          like
            ? "Which post should I like? I found several Like buttons."
            : "Which \(step.value) control should I open?", about: goal)
        return true
      }
      if let match = choices.first {
        if like
          && (match.title.lowercased().hasPrefix("unlike")
            || Control.read(match.element, "AXSelected") as? Bool == true
            || Control.read(match.element, "AXValue") as? Bool == true)
        {
          finish("This post is already liked.")
          return true
        }
        guard
          !ActionPolicy.handoff(
            Step("press", match.id), title: match.title, app: app.bundleIdentifier),
          ActionPolicy.allowsModelAction(Step("press", match.id), goal: goal, title: match.title)
        else { return false }
        let report = try await perform(Step("press", match.id), app: app, controls: items)
        state?.inFlight = nil
        for _ in 0..<5 {
          try await Task.sleep(for: .milliseconds(170))
          guard app.isActive else { break }
          if !like, !surface.unchanged(pid),
            let changed = await Task.detached(operation: { Surface.capture(pid) }).value,
            changed.host == surface.host,
            changed.title.localizedCaseInsensitiveContains(step.value)
              || (inbox && instagram && changed.address?.path.hasPrefix("/direct/") == true)
          {
            finish("Opened \(step.value).")
            return true
          }
          let fresh = like ? await Control.visible(pid) : []
          if like
            && fresh.contains(where: { row in
              guard row.title.lowercased() == "unlike", let before = match.position,
                let after = row.position
              else { return false }
              return hypot(before.x - after.x, before.y - after.y) < 12
            })
          {
            finish("Liked the post.")
            return true
          }
          if !like && Control.read(match.element, "AXSelected") as? Bool == true {
            finish("Opened \(step.value).")
            return true
          }
        }
        finish(report, verified: false)
        return true
      }
      if step.action == "lookup" { return false }
      try await Task.sleep(for: .milliseconds(200))
    }
    if requiresInstagram {
      let active = await Task.detached { Surface.capture(pid) }.value
      guard active?.host == "instagram.com" else {
        throw Issue("I couldn’t verify the active Instagram tab. Bring that tab forward.")
      }
    }
    state?.history.append(
      "No unique local match for \(step.value). Look for the section or action in this window.")
    state?.inApp = step.action != "lookup"
    return false
  }
}
