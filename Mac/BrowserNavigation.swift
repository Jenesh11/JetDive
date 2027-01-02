import AppKit

// The only decision point for web URLs, including planner actions. Failure to
// change the active tab must never turn into a second Workspace.open call.
enum BrowserNavigation {
  enum Route: Equatable {
    case launch, reuse, alreadyThere, changed
  }

  static func sameSite(_ left: URL?, _ right: URL) -> Bool {
    guard let left, !Surface.host(left).isEmpty else { return false }
    guard left.port == right.port else { return false }
    if Surface.host(left) == Surface.host(right) { return true }
    return Desktop.Site.opened(left.absoluteString) == .youtube
      && Desktop.Site.opened(right.absoluteString) == .youtube
  }

  static func reached(_ actual: URL?, _ destination: URL) -> Bool {
    guard let actual, sameSite(actual, destination), actual.scheme == destination.scheme,
      actual.path == destination.path, actual.fragment == destination.fragment
    else { return false }
    let expected = URLComponents(url: destination, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let found = URLComponents(url: actual, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return expected.allSatisfy(found.contains)
  }

  static func route(active: URL?, destination: URL, continuation: Bool, newTab: Bool) -> Route {
    if newTab { return .launch }
    if reached(active, destination) { return .alreadyThere }
    if sameSite(active, destination) { return .reuse }
    return continuation ? .changed : .launch
  }

  static func explicitlyNew(_ goal: String) -> Bool {
    Desktop.normalize(goal).range(
      of: #"(?i)\b(?:in (?:a |another )?new tab|open (?:a )?new tab)\b"#,
      options: .regularExpression) != nil
  }

  static func searchFollowUp(_ input: String, site: Desktop.Site, section: Step?) -> Step? {
    guard site == .youtube, section?.action == "lookup" else { return nil }
    let command = Desktop.normalize(input)
    guard let prefix = command.range(of: #"(?i)^open\s+"#, options: .regularExpression) else {
      return nil
    }
    let query = String(command[prefix.upperBound...])
    guard
      query.range(
        of:
          #"(?i)\b(video|result|channel|playlist|shorts|first|second|third|this|that|it|subscriptions|watch later)\b"#,
        options: .regularExpression) == nil
    else { return nil }
    return Step("youtube", query)
  }

  @MainActor static func current(_ app: NSRunningApplication) async throws -> Surface? {
    let pid = app.processIdentifier
    let result = await Task.detached(priority: .userInitiated) { Surface.capture(pid) }.value
    try Task.checkCancellation()
    return result
  }

  // Cmd-L selects the browser's own address field. Check its ancestry, window,
  // original host and exact new value before posting one Return to the browser.
  @MainActor static func navigate(
    _ destination: URL, in app: NSRunningApplication,
    surface: Surface
  ) async throws -> Bool {
    let pid = app.processIdentifier
    let window = surface.window
    func validWindow() -> Bool {
      app.isActive && Control.attribute(pid, "AXFocusedWindow").map { CFEqual($0, window) } == true
    }
    guard Surface.isBrowser(app), destination.scheme == "https", destination.user == nil,
      destination.password == nil, validWindow(), surface.unchanged(pid),
      sameSite(surface.address, destination), Control.focus(pid).map(Control.secure) != true
    else { throw Issue("The active page changed. I left the tab untouched.") }

    try Task.checkCancellation()
    // Prefer a native, same-window navigation link when the page exposes one.
    // Ignore links in page content that lack a matching navigation label.
    if destination.absoluteString == InApp.instagramInbox, surface.document != nil {
      let controls = await Control.visible(pid)
      let links = InApp.matches(Step("section", "Messages"), in: controls).filter { row in
        row.role == "Link" && reached(Surface.url(Control.read(row.element, "AXURL")), destination)
          && Control.sameWindow(row.element, window)
      }
      if links.count == 1, let link = links.first, validWindow(), surface.unchanged(pid),
        let point = try? await link.validate(in: app)
      {
        try await PointerMotion.move(to: point, in: app, label: "Messages")
        _ = try await link.validate(in: app)
        guard validWindow(), surface.unchanged(pid),
          reached(Surface.url(Control.read(link.element, "AXURL")), destination)
        else { throw Issue("The Messages link changed.") }
        let action = AXUIElementPerformAction(link.element, "AXPress" as CFString)
        if action == .success { return try await waitForPage() }
        if action != .actionUnsupported { throw UnconfirmedPress() }
      }
    }
    func waitForPage() async throws -> Bool {
      for _ in 0..<14 {
        try await Task.sleep(for: .milliseconds(130))
        guard validWindow() else { return false }
        if let page = try await current(app), CFEqual(window, page.window),
          reached(page.address, destination)
        {
          return true
        }
      }
      return false
    }
    guard validWindow(), surface.unchanged(pid) else { throw Issue("The active tab changed.") }
    try Task.checkCancellation()
    try Desktop.post(Step("key", "cmd+l"), pid: pid)
    var location: AXUIElement?
    for _ in 0..<15 {
      try await Task.sleep(for: .milliseconds(50))
      guard validWindow() else { break }
      if let field = Control.focus(pid), Surface.isLocationField(field, window: window) {
        location = field
        break
      }
    }
    guard let location, validWindow(),
      let original = Surface.locationURL(Control.read(location, "AXValue") as? String),
      sameSite(original, destination), surface.unchanged(pid)
    else { throw Issue("I couldn’t verify the active tab’s address bar. No new tab was opened.") }
    func stillFocused() -> Bool {
      validWindow() && Control.focus(pid).map { CFEqual($0, location) } == true
    }
    try Task.checkCancellation()
    guard stillFocused() else { throw Issue("The active tab changed.") }
    let value = destination.absoluteString
    var settable = DarwinBoolean(false)
    let status = AXUIElementIsAttributeSettable(location, "AXValue" as CFString, &settable)
    let result =
      status == .success && !settable.boolValue
      ? AXError.attributeUnsupported
      : AXUIElementSetAttributeValue(location, "AXValue" as CFString, value as CFString)
    if result == .attributeUnsupported || result == .actionUnsupported {
      guard stillFocused() else { throw Issue("Address field changed.") }
      try Desktop.post(Step("type", value), pid: pid)
    } else if result != .success {
      throw Issue("The browser didn’t accept the address. No new tab was opened.")
    }
    for _ in 0..<12 {
      try await Task.sleep(for: .milliseconds(50))
      guard stillFocused() else { break }
      if Control.read(location, "AXValue") as? String == value {
        try Task.checkCancellation()
        guard stillFocused() else { break }
        try Desktop.post(Step("key", "return"), pid: pid)
        return try await waitForPage()
      }
    }
    throw Issue("I couldn’t verify the new address, so I didn’t press Return.")
  }
}

#if TESTING
  @MainActor final class BrowserFixture {
    var tabs: [URL] = []
    var history: [BrowserNavigation.Route] = []
    var failNavigation = false
    func dispatch(_ route: BrowserNavigation.Route, to url: URL) throws -> String {
      history.append(route)
      switch route {
      case .launch: tabs.append(url)
      case .alreadyThere: break
      case .reuse:
        guard !failNavigation, !tabs.isEmpty else { throw Issue("Tab changed") }
        tabs[tabs.count - 1] = url
      case .changed: throw Issue("Tab changed")
      }
      return route == .launch ? "Simulated URL" : "Opened " + Surface.host(url)
    }
  }
#endif

extension Session {
  @MainActor func openWeb(_ url: URL, app: NSRunningApplication?, continuation: Bool) async throws
    -> String
  {
    let newTab = BrowserNavigation.explicitlyNew(state?.goal ?? "")
    var simulated = false
    #if TESTING
      simulated = simulate != nil
    #endif
    var page: Surface?
    if !simulated, !newTab, let app, Surface.isBrowser(app), AXIsProcessTrusted() {
      let attempts = continuation && Date().timeIntervalSince(lastLaunch) < 5 ? 8 : 1
      for index in 0..<attempts {
        if index > 0 { try await Task.sleep(for: .milliseconds(160)) }
        page = try await BrowserNavigation.current(app)
        guard target?.processIdentifier == app.processIdentifier else {
          throw Issue("The active browser changed.")
        }
        if BrowserNavigation.sameSite(page?.address, url) { break }
      }
    }
    var active = page?.address
    #if TESTING
      if simulated { active = simulateWeb.tabs.last }
    #endif
    let route = BrowserNavigation.route(
      active: active, destination: url, continuation: continuation, newTab: newTab)
    if CommandLine.arguments.contains("--check-browser") {
      print("Navigation: \(route) · source identified=\(active != nil)")
      fflush(stdout)
    }
    #if TESTING
      if simulated { return try simulateWeb.dispatch(route, to: url) }
    #endif
    let host = Surface.host(url)
    switch route {
    case .changed:
      if !AXIsProcessTrusted() { throw Issue(Access.accessibility) }
      throw Issue("I couldn’t verify the current \(host) tab. No new tab was opened.")
    case .alreadyThere:
      return "Opened \(host) · already on this page."
    case .reuse:
      guard let app, let page else { throw Issue("The current tab is unavailable.") }
      if !app.isActive {
        NSApp.yieldActivation(to: app)
        app.activate(options: [])
        try await Task.sleep(for: .milliseconds(200))
      }
      phase = "Navigating current tab"
      let confirmed = try await BrowserNavigation.navigate(url, in: app, surface: page)
      if CommandLine.arguments.contains("--check-browser") {
        print("Current tab destination verified=\(confirmed)")
        fflush(stdout)
      }
      return confirmed
        ? "Opened \(host) in the current tab."
        : "Navigation requested in this tab. The new page isn’t verified yet."
    case .launch:
      try Task.checkCancellation()
      try await Destination.link(url).launch()
      for _ in 0..<15 where !Surface.isBrowser(target) {
        try await Task.sleep(for: .milliseconds(80))
      }
      return "Sent to the browser · " + host
    }
  }
}

extension BrowserNavigation {
  static func isPageQuestion(_ input: String) -> Bool {
    let text = Desktop.normalize(input).lowercased()
    return text.range(
      of:
        #"^(?:check (?:this|the|my) tab|(?:what|which) (?:site|page|tab|website) (?:is open|am i on|are we on)|(?:do you )?see (?:the |my |this )?(?:instagram|youtube|current|browser|open|page|screen|tab)(?: page| tab| screen)?)$"#,
      options: .regularExpression) != nil
  }
}

extension Session {
  func describePage(in app: NSRunningApplication) async throws {
    guard AXIsProcessTrusted() else { throw Issue(Access.accessibility) }
    phase = "Reading the active tab"
    for attempt in 0..<3 {
      if attempt > 0 { try await Task.sleep(for: .milliseconds(200)) }
      guard let page = try await BrowserNavigation.current(app), !page.host.isEmpty else {
        continue
      }
      let items = try await controls(
        app, screen: state?.screen == true && attempt > 0, expanded: attempt > 0)
      guard page.unchanged(app.processIdentifier) else { continue }
      let buttons = items.filter {
        ["Button", "Link", "Tab"].contains($0.role) && !$0.title.isEmpty
      }
      let labels = buttons.prefix(4).map(\.title).joined(separator: ", ")
      let location =
        page.address?.path.hasPrefix("/direct/") == true && page.host == "instagram.com"
        ? "Instagram Messages" : page.host
      if page.document != nil && !buttons.isEmpty {
        state?.privateRequest = true
        finish(
          "The active tab is \(location). I can read controls including \(labels).", reply: true)
        return
      }
      if attempt == 2 {
        let ocr = items.filter { $0.role == "Screen text" }.count
        finish(
          "The active tab is \(location). "
            + (ocr > 0
              ? "I can read \(ocr) lines of screen text."
              : "The browser hasn’t exposed the page controls yet."),
          reply: true)
        return
      }
    }
    throw Issue("I couldn’t identify the active browser tab.")
  }
}
