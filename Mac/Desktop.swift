import AppKit
import ApplicationServices
import Carbon

struct UnconfirmedPress: LocalizedError {
  var errorDescription: String? {
    "The app didn’t confirm the press. Check its state before trying again."
  }
}
struct Control {
  // Never replay an ambiguous AXPress. Only fall back when the action is explicitly unsupported.
  @MainActor func clickIfUnchanged(at p: CGPoint, in app: NSRunningApplication) throws {
    var hit: AXUIElement?
    let visual = id.hasPrefix("v")
    var owner: pid_t = 0
    guard
      visual
        || ["Button", "Link", "Image", "TextField", "TextArea", "CheckBox", "RadioButton", "PopUpButton", "MenuItem", "Tab"].contains(
          role),
      !title.isEmpty, visual || (Self.center(element) == p && Self.name(element) == title),
      AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit)
        == .success,
      let hit, AXUIElementGetPid(hit, &owner) == .success, owner == app.processIdentifier,
      !Self.secure(hit), visual ? Self.sameWindow(hit, element) : Self.isInside(hit, element),
      app.isActive,
      let down = CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left
      ),
      let up = CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)
    else { throw Issue("Couldn’t identify the same control under the pointer.") }
    try Task.checkCancellation()
    PointerMotion.send(down, to: app.processIdentifier)
    PointerMotion.send(up, to: app.processIdentifier)
  }
  static func isInside(_ hit: AXUIElement, _ element: AXUIElement) -> Bool {
    var child: AXUIElement? = hit
    for _ in 0..<8 {
      guard let current = child else { break }
      if CFEqual(current, element) { return true }
      child = Surface.parent(current)
    }
    return false
  }
  static func sameWindow(_ hit: AXUIElement, _ window: AXUIElement) -> Bool {
    guard let raw = read(hit, "AXWindow") else { return false }
    return CFEqual(raw, window)
  }
  let element: AXUIElement, id: String, role: String, title: String, position: CGPoint?
  var label: String { title.isEmpty ? role : "\(title) · \(role)" }
  static func read(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, key as CFString, &result) == .success else { return nil }
    return result
  }
  static func center(_ e: AXUIElement) -> CGPoint? {
    guard let frame = bounds(e) else { return nil }
    return CGPoint(x: frame.midX, y: frame.midY)
  }
  static func bounds(_ e: AXUIElement) -> CGRect? {
    guard let p = read(e, "AXPosition"), let s = read(e, "AXSize") else { return nil }
    return bounds(p, s)
  }
  static func bounds(_ p: CFTypeRef, _ s: CFTypeRef) -> CGRect? {
    guard CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
    else { return nil }
    var pt = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &pt),
      AXValueGetValue(s as! AXValue, .cgSize, &size), size.width > 0, size.height > 0
    else { return nil }
    return CGRect(origin: pt, size: size)
  }
  static func name(_ e: AXUIElement) -> String {
    for key in ["AXTitle", "AXDescription", "AXPlaceholderValue", "AXHelp"] {
      if let value = read(e, key) as? String, !value.isEmpty { return String(value.prefix(96)) }
    }
    if read(e, "AXRole") as? String == "AXStaticText", let value = read(e, "AXValue") as? String {
      return String(value.prefix(96))
    }
    return ""
  }
  static func secure(_ e: AXUIElement) -> Bool {
    (read(e, "AXSubrole") as? String) == "AXSecureTextField"
  }
  static func visible(_ pid: pid_t, expanded: Bool = false, surface: Surface? = nil) async -> [Control] {
    await Task.detached(priority: .userInitiated) {
      guard pid > 0, AXIsProcessTrusted() else { return [] }
      guard let surface = surface ?? Surface.capture(pid) else { return [] }
      return scan(surface, expanded: expanded)
    }.value
  }
  static func onScreen(_ p: CGPoint) -> Bool {
    var count: UInt32 = 0
    var display: CGDirectDisplayID = 0
    CGGetDisplaysWithPoint(p, 1, &display, &count)
    return count > 0
  }
}
enum Destination {
  case app(URL)
  case link(URL)
  static func resolve(_ value: String) -> Destination? {
    let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if let url = URL(string: name), url.scheme?.lowercased() == "https", let host = url.host,
      !host.isEmpty, url.user == nil, url.password == nil, !name.contains(" ")
    {
      return .link(url)
    }
    if name.contains("."), !name.contains(" "), !name.hasPrefix("."), !name.hasSuffix("."),
      !name.contains("/"), !name.contains(":"),
      !name.contains("@"), !name.hasSuffix(".app"),
      let url = URL(string: "https://" + name), url.host != nil
    {
      return .link(url)
    }
    guard !name.contains("/"), !name.contains(":"), !name.isEmpty, name != ".." else { return nil }
    if name.caseInsensitiveCompare("Discord") == .orderedSame,
      let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.hnc.Discord")
    {
      return .app(url)
    }
    let home = FileManager.default.homeDirectoryForCurrentUser
    if let dir = ["Downloads", "Desktop", "Documents", "Pictures", "Music", "Movies"].first(where: {
      $0.caseInsensitiveCompare(name) == .orderedSame
    }) {
      return .link(home.appendingPathComponent(dir, isDirectory: true))
    }
    let base =
      [
        "chrome": "Google Chrome", "settings": "System Settings", "finder": "Finder",
        "terminal": "Terminal",
      ][name.lowercased()] ?? name
    let file = base.hasSuffix(".app") ? base : base + ".app"
    for path in [
      "/System/Applications", "/Applications", "/System/Applications/Utilities",
      "/System/Library/CoreServices", "/Applications/Utilities", home.path + "/Applications",
    ] {
      let url = URL(fileURLWithPath: path).appendingPathComponent(file)
      if FileManager.default.fileExists(atPath: url.path), Bundle(url: url)?.executableURL != nil {
        return .app(url)
      }
    }
    return nil
  }
  @MainActor func launch() async throws {
    switch self {
    case .app(let url):
      let running = try await NSWorkspace.shared.openApplication(
        at: url, configuration: NSWorkspace.OpenConfiguration())
      guard !running.isTerminated,
        running.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path
      else { throw Issue("Launch requested but the expected app could not be verified.") }
    case .link(let url):
      if !NSWorkspace.shared.open(url) { throw Issue("Couldn’t open \(url.lastPathComponent).") }
    }
  }
}
enum Desktop {
  static func commandText(_ text: String) -> String {
    var phrase = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let fillers = [
      "now", "and then", "then", "hey jetdive", "hey jet dive", "jetdive", "jet dive",
      "okay", "ok", "please", "can you", "could you", "would you", "i want you to", "just", "actually", "instead",
    ]
    while let filler = fillers.first(where: {
      phrase.lowercased().hasPrefix($0 + " ") || phrase.lowercased().hasPrefix($0 + ",")
    }) {
      phrase = String(phrase.dropFirst(filler.count)).trimmingCharacters(
        in: CharacterSet(charactersIn: " ,"))
    }
    return phrase
  }
  static func normalize(_ text: String) -> String {
    var phrase = commandText(text)
    // The recognizer can insert a pronoun after a short lead-in ("now I open").
    if ["i open ", "i search ", "i launch "].contains(where: phrase.lowercased().hasPrefix) {
      phrase = String(phrase.dropFirst(2))
    }
    if !phrase.contains("://") {
      phrase = phrase.trimmingCharacters(in: CharacterSet(charactersIn: " .?!"))
    }
    return phrase
  }
  static func corrected(_ text: String) -> String {
    for marker in ["actually ", "actually, ", "no instead ", "no, instead "] {
      if let pos = text.range(of: marker, options: [.backwards, .caseInsensitive]),
        pos.lowerBound > text.startIndex
      {
        let tail = String(text[pos.upperBound...])
        if route(tail) != nil { return tail }
      }
    }
    return text
  }
  enum Site: String {
    case youtube, google, github, cuims, discord, instagram, other
    static func opened(_ destination: String) -> Site {
      let host = URL(string: destination)?.host?.lowercased() ?? destination.lowercased()
      switch host {
      case "youtube.com", "www.youtube.com", "m.youtube.com", "youtube", "youtu.be": return .youtube
      case "www.google.com", "google.com", "google": return .google
      case "github.com", "github": return .github
      case "uims.cuchd.in": return .cuims
      case "instagram.com", "www.instagram.com", "instagram": return .instagram
      case "discord", "discord.app": return .discord
      default: return .other
      }
    }
  }
  static func route(_ input: String, site: Site = .other, resolveActive: Bool = false) -> Step? {
    if input.lowercased().hasPrefix("type: ") {
      let literal = String(input.dropFirst(6))
      if literal.utf8.count <= 2048 && !literal.isEmpty
        && !literal.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
      {
        return Step("type", literal)
      }
    }
    let text = normalize(input)
    let lower = text.lowercased()
    for prefix in ["reveal ", "show in finder ", "locate "] where lower.hasPrefix(prefix) {
      let path = String(text.dropFirst(prefix.count)).trimmingCharacters(
        in: CharacterSet(charactersIn: "\""))
      if path.hasPrefix("~/") || path.hasPrefix("/") || path.lowercased() == "last video" {
        return Step("reveal", path)
      }
    }
    if lower.range(
      of:
        #"\b(?:and then|then|and) (?:click|press|open|download|play|send|type|save|edit|export|select|wait|scroll)\b"#,
      options: .regularExpression) != nil
    {
      return nil
    }
    for (prefix, action) in [
      ("point to ", "point"), ("highlight ", "point"), ("click ", "press"), ("wait for ", "wait"),
    ] where lower.hasPrefix(prefix) {
      var label = String(text.dropFirst(prefix.count))
      if label.lowercased().hasPrefix("the ") { label = String(label.dropFirst(4)) }
      if label.lowercased().hasSuffix(" button") { label = String(label.dropLast(7)) }
      if !label.isEmpty { return Step(action, label) }
    }
    if let video = VideoSource.command(text) { return video }
    if let edit = ResolveEdit.parse(lower, active: resolveActive) {
      return Step("resolve", edit.rawValue)
    }
    let sites = [
      "youtube": "https://www.youtube.com", "you tube": "https://www.youtube.com",
      "google": "https://www.google.com", "browser": "https://www.google.com",
      "my browser": "https://www.google.com",
      "the browser": "https://www.google.com", "github": "https://github.com",
      "linkedin": "https://www.linkedin.com", "instagram": "https://www.instagram.com/",
      "insta gram": "https://www.instagram.com/", "imessage": "Messages",
      "apple messages": "Messages", "messages app": "Messages", "imessages": "Messages",
      "gmail": "https://mail.google.com", "chatgpt": "https://chatgpt.com",
    ]
    let opening = ["open ", "launch ", "show me ", "go to ", "start ", "take me to "]
    for prefix in opening where lower.hasPrefix(prefix) {
      var value = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
      if value.lowercased().hasPrefix("the ") { value = String(value.dropFirst(4)) }
      let canonical = value.lowercased().filter { $0.isLetter || $0.isNumber }
      if [
        "cuims", "cuimsportal", "cuimslogin", "cuimsstudentportal",
        "cuimsportalchandigarhuniversityportal", "cuimschandigarhuniversityportal",
        "chandigarhuniversityportal", "chandigarhuniversitystudentportal",
        "chandigarhuniversitycuimsportal", "cuportal", "cuimsportalchandigarhuniversity",
        "cuimswebsite", "cuimsstudentlogin",
      ].contains(canonical) {
        return Step("open", "https://uims.cuchd.in/")
      }
      if ["davinci", "davinciresolve", "resolve", "davinciresolvestudio"].contains(canonical) {
        return Step("open", "DaVinci Resolve")
      }
      if let site = sites[value.lowercased()] { return Step("open", site) }
      if let sep = value.range(
        of: #"\s*,?\s+(?:(?:and|then)\s+)?(?:then\s+)?(?:search|look up|find)(?:\s+for)?\s+"#,
        options: [.regularExpression, .caseInsensitive])
      {
        let app = String(value[..<sep.lowerBound]).lowercased().trimmingCharacters(
          in: CharacterSet(charactersIn: " ,"))
        let q = String(value[sep.upperBound...])
        if [
          "browser", "a browser", "my browser", "web browser", "google", "google chrome", "chrome",
          "safari", "brave", "youtube", "you tube", "github",
        ].contains(app) {
          let site: Site =
            ["youtube", "you tube"].contains(app) ? .youtube : app == "github" ? .github : .google
          return route("search for " + q + " in it", site: site)
        }
      }
      if value.caseInsensitiveCompare("Discord") == .orderedSame { return Step("open", "Discord") }
      if Destination.resolve(value) != nil { return Step("open", value) }
    }
    let yt = [
      "search on youtube for ", "search youtube for ", "youtube search for ", "youtube search ",
      "search youtube ", "find on youtube ",
    ]
    let web = [
      "search the web for ", "search google for ", "search on google for ", "search for ",
      "look up ", "search ", "google ", "find ",
    ]
    for prefix in yt + web where lower.hasPrefix(prefix) {
      var query = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
      let followUp = ["search ", "search for ", "find "].contains(prefix) && site == .youtube
      var target: Site = (yt.contains(prefix) || followUp) ? .youtube : .google
      if let suffix = [
        " on youtube", " on you tube", " on google", " on github", " on the web", " in it",
        " on it", " in there", " over there", " there",
      ].first(where: query.lowercased().hasSuffix) {
        if suffix.contains("you") {
          target = .youtube
        } else if suffix.contains("github") {
          target = .github
        } else if suffix.contains("google") || suffix.contains("web") {
          target = .google
        } else {
          target = site
        }
        query = String(query.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
      }
      if prefix == "find " && target == .google { return nil }
      if query.isEmpty
        || ["for", "the web for", "youtube for", "google for"].contains(query.lowercased())
      {
        return nil
      }
      if query.lowercased().filter({ $0.isLetter }) == "gtsx" { query = "GTSX" }
      if target == .github {
        var u = URLComponents(string: "https://github.com/search")!
        u.queryItems = [URLQueryItem(name: "q", value: query)]
        return Step("open", u.url!.absoluteString)
      }
      if target == .instagram || target == .cuims || target == .other || target == .discord { return nil }
      return Step(target == .youtube ? "youtube" : "search", query)
    }
    if ["scroll down", "scroll up"].contains(lower) {
      return Step("scroll", String(lower.dropFirst(7)))
    }
    return nil
  }

  static func search(_ text: String, video: Bool = false) -> Destination {
    var u = URLComponents(
      string: video ? "https://www.youtube.com/results" : "https://www.google.com/search")!
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
    u.percentEncodedQuery =
      (video ? "search_query=" : "q=")
      + (text.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
    return .link(u.url!)
  }
  static func speechDelay(_ input: String) -> Double? {
    let text = normalize(input).lowercased()
    if text.isEmpty
      || [
        "can you", "please", "could you", "download", "download the", "open", "go to", "search",
        "google", "search for",
        "search youtube", "look up", "open the", "i want to", "i want you to", "hey jetdive",
      ].contains(text)
      || [" for", " and", " on", " the", " about", " then", " to", " search", " actually"].contains(
        where: text.hasSuffix)
    {
      return nil
    }
    if text.range(
      of: #"^(?:send|send a message|send a text|message|reply|discord send|in discord send|post)\b"#,
      options: .regularExpression) != nil
    {
      return 1.35
    }
    if let local = route(text) { return local.action == "scroll" ? 0.4 : 0.58 }
    return 0.88
  }

  static func insertSelection(_ text: String, field: AXUIElement) -> AXError {
    var settable = DarwinBoolean(false)
    let attribute = "AXSelectedText" as CFString
    let status = AXUIElementIsAttributeSettable(field, attribute, &settable)
    if status == .success && !settable.boolValue { return .attributeUnsupported }
    return AXUIElementSetAttributeValue(field, attribute, text as CFString)
  }

  static func post(_ step: Step, pid: pid_t) throws {
    guard AXIsProcessTrusted() else { throw Issue(Access.accessibility) }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.25)
    if step.action == "scroll" {
      guard let window = Control.attribute(pid, "AXFocusedWindow"),
        let point = Control.center(window), Control.onScreen(point),
        let event = CGEvent(
          scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
          wheel1: step.value == "up" ? 8 : -8, wheel2: 0, wheel3: 0)
      else { throw Issue("No visible target window to scroll.") }
      event.location = point
      PointerMotion.send(event, to: pid)
      return
    }
    guard let raw = Control.read(app, "AXFocusedUIElement"),
      CFGetTypeID(raw) == AXUIElementGetTypeID()
    else { throw Issue("Focus a field in the target app and try again.") }
    let field = raw as! AXUIElement
    guard !Control.secure(field) else { throw Issue("JetDive skips secure fields.") }
    if step.action == "type" {
      guard
        ["AXTextField", "AXTextArea", "AXComboBox"].contains(
          Control.read(field, "AXRole") as? String ?? "")
      else { throw Issue("Focus an editable field first.") }
      let result = insertSelection(step.value, field: field)
      if result == .attributeUnsupported || result == .actionUnsupported {
        for chunk in Discord.safeUTF16Chunks(step.value) {
          let chars = Array(chunk.utf16)
          try Task.checkCancellation()
          guard let current = Control.focus(pid), CFEqual(current, field), !Control.secure(current),
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
            let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
            let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
          else { throw Issue("Focus changed during text insertion. Check the draft.") }
          down.flags = []
          up.flags = []
          down.keyboardSetUnicodeString(stringLength: chars.count, unicodeString: chars)
          PointerMotion.send(down, to: pid)
          PointerMotion.send(up, to: pid)
        }
      } else if result != .success {
        throw Issue("Text insertion wasn’t confirmed. Check the field before retrying.")
      }
      return
    }
    let map: [String: CGKeyCode] = [
      "return": 36, "space": 49, "tab": 48, "escape": 53, "cmd+l": 37, "cmd+a": 0, "cmd+f": 3,
      "cmd+t": 17, "cmd+n": 45, "cmd+s": 1,
    ]
    guard step.action == "key", let code = map[step.value] else { throw Issue("Unsupported key.") }
    for down in [true, false] {
      guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else {
        throw Issue("Keyboard input unavailable.")
      }
      event.flags = step.value.hasPrefix("cmd+") ? .maskCommand : []
      PointerMotion.send(event, to: pid)
    }
  }
}
