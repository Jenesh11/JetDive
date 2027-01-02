import AppKit

// Only the user's utterance supplies the message. The provider never chooses
// recipients, message bodies, or a submission key.
struct ChatRequest: Equatable {
  var body: String
  var recipient: String?
  var service: String?

  static func parse(_ input: String) -> ChatRequest? {
    var text = Desktop.commandText(input)
    var service: String?
    let platform = #"(?:instagram|discord|whatsapp|slack|telegram|messenger|teams)"#
    if let prefix = text.range(
      of: #"(?i)^(?:on|in) (\#(platform))[, ]+"#, options: .regularExpression)
    {
      service = String(text[prefix]).split(whereSeparator: { $0 == " " || $0 == "," }).last?
        .lowercased()
      text.removeSubrange(prefix)
    }
    guard
      let verb = text.range(
        of: #"(?i)^(?:send|reply(?: back)?(?: with)?|message|dm|text)(?:[:,]?\s+)"#,
        options: .regularExpression)
    else { return nil }
    let action = text[verb].lowercased()
    var rest = String(text[verb.upperBound...])
    let currentPerson = rest.range(
      of: #"(?i)^(?:to )?(?:him|her|them) (?:with )?"#, options: .regularExpression)
    if let currentPerson { rest.removeSubrange(currentPerson) }
    let tail = #"(?i)\s+(?:in|on|via) (\#(platform))(?: on my behalf)?[.!?]*$"#
    let hasLiteralBody =
      rest.range(
        of: #"(?i)(?:^|\s)(?:saying|that says|which says|with the text)\s+|:\s+"#,
        options: .regularExpression) != nil
    if !hasLiteralBody, let match = rest.firstMatch(of: try! Regex(tail)),
      let name = match[1].substring
    {
      guard service == nil || service == name.lowercased() else { return nil }
      service = name.lowercased()
      rest.removeSubrange(match.range)
    }
    let here =
      #"(?:here|(?:in|to) (?:this|the|this current|the current) (?:chat|channel|conversation|thread|dm)|(?:to )?(?:him|her|them))"#
    var recipient: String?
    var literal = false
    if let separator = rest.range(
      of: #"(?i)(?:\s+(?:saying|that says|which says|with the text)\s+|:\s+)"#,
      options: .regularExpression)
    {
      var head = String(rest[..<separator.lowerBound])
      rest = String(rest[separator.upperBound...])
      head = head.replacingOccurrences(
        of: #"(?i)^(?:(?:a |the )?(?:text|message|dm)\b\s*)"#, with: "", options: .regularExpression
      )
      if let match = head.firstMatch(of: try! Regex(#"(?i)(?:^|\s)(?:in|on|via) (\#(platform))$"#)),
        let name = match[1].substring
      {
        guard service == nil || service == name.lowercased() else { return nil }
        service = name.lowercased()
        head.removeSubrange(match.range)
      }
      if !head.isEmpty && head.range(of: #"(?i)^\#(here)$"#, options: .regularExpression) == nil {
        if head.lowercased().hasPrefix("to ") {
          head.removeFirst(3)
        } else if action.hasPrefix("send") {
          return nil
        }
        recipient = head
      }
      literal = true
    } else {
      if let suffix = rest.range(
        of: #"(?i)\s+\#(here)(?: on my behalf)?[.!?]*$"#, options: .regularExpression)
      {
        rest.removeSubrange(suffix)
      }
      if let to = rest.range(of: #"(?i)\s+to\s+@?[\p{L}\p{N}_.-]+$"#, options: .regularExpression) {
        recipient = String(rest[to].dropFirst(4))
        rest.removeSubrange(to)
      }
      if let lead = rest.range(
        of: #"(?i)^(?:(?:a |the )?(?:message|text|dm)\s+)?(?:saying|that says|here[:,]?)\s+"#,
        options: .regularExpression)
      {
        rest.removeSubrange(lead)
        literal = true
      }
      guard currentPerson != nil || action.hasPrefix("send") || action.hasPrefix("reply") else {
        return nil
      }
    }
    if let recipient {
      guard
        recipient.range(
          of: #"^@?[\p{L}\p{N}_.-]+(?: [\p{L}\p{N}_.-]+){0,3}$"#, options: .regularExpression)
          != nil,
        !["me", "it", "someone", "everyone", "all", "myself"].contains(recipient.lowercased())
      else { return nil }
    }
    if let quoted = rest.wholeMatch(of: try! Regex(#"[“"](.+)[”"][.!?]?"#)),
      let content = quoted[1].substring
    {
      rest = String(content)
      literal = true
    }
    if !literal {
      let ambiguous =
        #"(?i)^(?:(?:a|an|the|my|this|that|these|those) )?(?:message|text|file|photo|video|attachment|draft|reply|email|link|post|money|payment|something|anything)\b|^(?:a|an|the|my|it|me|us|him|her|them|this|that|these|those|here|to|in|on|via|with|some|another|all)\b|\s+(?:to|in|on|via)\s+|\b(?:and then|then|on my behalf)\b"#
      guard rest.range(of: ambiguous, options: .regularExpression) == nil,
        !rest.hasPrefix("#"), !rest.hasPrefix("@")
      else { return nil }
    }
    guard !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, rest.count <= 2000,
      rest.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    else { return nil }
    return ChatRequest(body: rest, recipient: recipient, service: service)
  }

  func matchesService(host: String, nativeName: String?) -> Bool {
    guard let service else { return true }
    if let nativeName { return service == nativeName.lowercased() }
    let domain = service == "teams" ? "teams.microsoft.com" : service + ".com"
    return host == domain || host.hasSuffix("." + domain)
  }

  static func isComposer(_ item: Control) -> Bool {
    guard ["TextArea", "TextField"].contains(item.role) else { return false }
    let label = item.title.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .…"))
    return label.range(
      of:
        #"^(?:(?:type|write|send|enter|compose) (?:a |your )?(?:new )?)?(?:message|chat message|direct message)(?: (?:to |in |@|#).+)?$"#,
      options: .regularExpression) != nil
  }

  static func isSendButton(_ item: Control) -> Bool {
    item.role == "Button"
      && ["send", "send message", "send a message", "send (enter)"].contains(
        item.title.lowercased())
  }
  static func acceptsDraft(value: String?, expected: String) -> Bool {
    guard let value else { return false }
    return value == expected || value == expected + "\n"
  }

  static func isThread(host: String, path: String) -> Bool {
    switch host {
    case "instagram.com":
      return path.range(of: #"^/direct/t/[^/]+/?$"#, options: .regularExpression) != nil
    case "discord.com":
      return path.range(of: #"^/channels/(?:@me|\d+)/\d+/?$"#, options: .regularExpression) != nil
    default: return false
    }
  }

  func matchesRecipient(_ labels: [String]) -> Bool {
    guard let recipient else { return true }
    let expected = recipient.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "@"))
    return labels.contains {
      let name = $0.lowercased().replacingOccurrences(
        of: #"^(?:(?:send a )?message (?:to )?)?@?"#, with: "", options: .regularExpression)
      return name == expected
    }
  }
}

extension Session {
  func sendChat(_ request: ChatRequest, initial: NSRunningApplication?, queuedSurface: Surface?)
    async throws
  {
    #if TESTING
      if let simulate {
        simulate(Step("chatSend", request.body))
        finish("Simulated chat submission.", verified: false)
        return
      }
    #endif
    guard AXIsProcessTrusted() else { throw Issue(Access.accessibility) }
    guard let app = initial, !Self.privateApp(app), !Discord.isDiscord(app),
      !["com.apple.mobilesms", "com.apple.mail"].contains(app.bundleIdentifier?.lowercased() ?? ""),
      target?.processIdentifier == app.processIdentifier
    else { throw Issue("Open the intended chat before sending.") }
    let pid = app.processIdentifier
    if !app.isActive {
      app.activate(options: [])
      try await Task.sleep(for: .milliseconds(180))
    }
    phase = "Checking conversation"
    guard app.isActive, queuedSurface?.unchanged(pid) != false,
      let surface = await Task.detached(operation: { Surface.capture(pid) }).value,
      !surface.title.isEmpty, Control.read(surface.window, "AXModal") as? Bool != true
    else {
      throw Issue("The chat window changed or is unavailable. Nothing sent.")
    }
    if let queuedSurface {
      guard CFEqual(queuedSurface.window, surface.window), queuedSurface.address == surface.address,
        queuedSurface.unchanged(pid)
      else { throw Issue("The conversation changed. Nothing sent.") }
    }
    let browser = Surface.isBrowser(app)
    if browser && surface.address?.scheme?.lowercased() != "https" {
      throw Issue("I couldn’t verify a secure chat address in the active tab. Nothing sent.")
    }
    let service = browser ? surface.host : app.localizedName?.lowercased() ?? ""
    guard !service.isEmpty,
      request.matchesService(host: surface.host, nativeName: browser ? nil : service)
    else {
      throw Issue("Bring the requested messaging app or tab forward. Nothing sent.")
    }
    let thread = ChatRequest.isThread(host: surface.host, path: surface.address?.path ?? "")
    let items = try await controls(app, screen: false, expanded: true)
    if request.recipient != nil, browser, let document = surface.address,
      !thread && ["instagram.com", "discord.com"].contains(surface.host)
    {
      let candidates = items.filter { item in
        guard item.role == "Link", request.matchesRecipient([item.title]),
          let url = Surface.url(Control.read(item.element, "AXURL"))
        else { return false }
        return url.host == document.host && ChatRequest.isThread(host: surface.host, path: url.path)
      }
      guard candidates.count == 1, let link = candidates.first,
        let destination = Surface.url(Control.read(link.element, "AXURL")),
        surface.unchanged(pid)
      else {
        throw Issue(
          "I couldn’t identify one conversation for that name. Open the chat and say “Send” followed by the text."
        )
      }
      phase = "Opening conversation"
      _ = try await perform(Step("press", link.id), app: app, controls: items)
      state?.inFlight = nil
      for _ in 0..<12 {
        try await Task.sleep(for: .milliseconds(180))
        guard app.isActive else { break }
        if let next = await Task.detached(operation: { Surface.capture(pid) }).value,
          next.host == surface.host, next.address?.path == destination.path
        {
          try await Task.sleep(for: .milliseconds(250))
          // The exact name was bound to this thread link before navigation.
          var pinned = request
          pinned.recipient = nil
          try await sendChat(pinned, initial: app, queuedSurface: next)
          return
        }
      }
      throw Issue("The selected conversation didn’t open. Nothing sent.")
    }
    if ["instagram.com", "discord.com"].contains(surface.host), !thread {
      throw Issue("Open a conversation in Messages first. No message was sent.")
    }
    var composers = items.filter(ChatRequest.isComposer)
    if composers.isEmpty, thread, let focused = Control.focus(pid),
      let item = items.first(where: { CFEqual($0.element, focused) }),
      item.role == "TextArea", item.title.isEmpty,
      let box = Control.bounds(surface.window), let point = item.position,
      point.y > box.minY + 0.65 * box.height
    {
      // Contenteditable web composers can lose the placeholder when already focused.
      composers = [item]
    }
    guard composers.count == 1, let field = composers.first, !Control.secure(field.element),
      let center = field.position, Control.read(field.element, "AXEnabled") as? Bool != false
    else {
      throw Issue(
        "I need one visible message field. Open the conversation and focus its message box.")
    }
    let titles =
      surface.title.components(separatedBy: " • ") + [field.title]
      + items.filter { row in
        guard row.role == "Heading", let point = row.position,
          let frame = Control.bounds(field.element)
        else { return false }
        return point.x >= frame.minX - 40 && point.x <= frame.maxX + 40 && point.y < center.y
      }.map(\.title)
    guard request.matchesRecipient(titles) else {
      throw Issue("The open chat doesn’t identify the requested recipient. Nothing sent.")
    }
    let composer = field.element
    guard let composerFrame = Control.bounds(composer) else { throw Issue("Message box moved.") }
    func validate(_ expected: String, focused: Bool = true) throws {
      try Task.checkCancellation()
      guard app.isActive, surface.unchanged(pid), Control.sameWindow(composer, surface.window),
        !Control.secure(composer),
        Control.name(composer) == field.title
          || (thread && !expected.isEmpty && Control.name(composer).isEmpty),
        Control.read(composer, "AXEnabled") as? Bool != false,
        !focused || Control.focus(pid).map({ CFEqual($0, composer) }) == true,
        ChatRequest.acceptsDraft(
          value: Control.read(composer, "AXValue") as? String, expected: expected)
      else {
        throw Issue("The chat, focus or draft changed. I stopped before submitting.")
      }
    }
    try validate("", focused: false)
    try await PointerMotion.move(to: center, in: app, label: "Message")
    try validate("", focused: false)
    if Control.focus(pid).map({ CFEqual($0, composer) }) != true {
      _ = AXUIElementSetAttributeValue(composer, "AXFocused" as CFString, kCFBooleanTrue)
      try await Task.sleep(for: .milliseconds(100))
      if Control.focus(pid).map({ CFEqual($0, composer) }) != true {
        try validate("", focused: false)
        try field.clickIfUnchanged(at: center, in: app)
        try await Task.sleep(for: .milliseconds(120))
      }
    }
    try validate("")
    let destination = Discord.sha256Hex(
      service + "|" + (surface.address?.path ?? surface.title) + "|" + field.title)
    let receipts = Discord.ReceiptStore.shared
    let receipt = try receipts.begin(
      requestID: UUID(), destinationKey: destination,
      destinationDisplay: "this conversation", textSHA256: Discord.sha256Hex(request.body),
      textLength: request.body.count, pid: pid, bundleIdentifier: app.bundleIdentifier ?? "")
    do {
      phase = "Entering message"
      try validate("")
      try Desktop.post(Step("type", request.body), pid: pid)
      for _ in 0..<10 {
        try await Task.sleep(for: .milliseconds(80))
        if (try? validate(request.body)) != nil { break }
      }
      try validate(request.body)
      let updated = try await controls(app, screen: false, expanded: true)
      let buttons = updated.filter(ChatRequest.isSendButton).filter {
        guard let p = $0.position else { return false }
        return abs(p.y - center.y) < 70 && p.x >= composerFrame.minX - 100
          && p.x <= composerFrame.maxX + 120
      }
      guard !updated.contains(where: { ["Menu", "Popover", "ListBox"].contains($0.role) }) else {
        throw Issue("Close the suggestion menu before sending. The draft is still in the chat.")
      }
      try validate(request.body)
      guard let current = await Task.detached(operation: { Surface.capture(pid) }).value,
        current.address == surface.address, CFEqual(current.window, surface.window)
      else { throw Issue("The conversation changed. Check the draft.") }
      try validate(request.body)
      phase = "Sending"
      if buttons.count == 1, let button = buttons.first {
        guard Control.sameWindow(button.element, surface.window) else {
          throw Issue("Send button changed windows.")
        }
        let point = try await button.validate(in: app)
        try await PointerMotion.move(to: point, in: app, label: "Send")
        _ = try await button.validate(in: app)
        try validate(request.body)
        let result = AXUIElementPerformAction(button.element, "AXPress" as CFString)
        if result == .actionUnsupported {
          try button.clickIfUnchanged(at: point, in: app)
        } else if result != .success {
          throw UnconfirmedPress()
        }
      } else if buttons.isEmpty && thread {
        try Desktop.post(Step("key", "return"), pid: pid)
      } else {
        throw Issue("I entered the draft but couldn’t identify a single Send button.")
      }
    } catch {
      receipts.update(
        receipt.id, state: error is UnconfirmedPress ? .dispatched : .textNotConfirmed,
        note: "Submission incomplete or unconfirmed.")
      throw error
    }
    receipts.update(receipt.id, state: .dispatched, note: "Submitted once.")
    for _ in 0..<8 {
      try await Task.sleep(for: .milliseconds(120))
      if (try? validate("", focused: false)) != nil {
        receipts.update(receipt.id, state: .composerCleared, note: "Composer cleared.")
        finish("Submitted in \(service). The message field cleared.", verified: false)
        return
      }
    }
    finish("Submitted once in \(service). Check the chat before retrying.", verified: false)
  }
}
