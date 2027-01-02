import AppKit

// The page comes from the focused window, never from a link or a background tab.
// Keep full addresses local. Providers only get the host and visible labels.
struct Surface {
  let window: AXUIElement
  let document: AXUIElement?
  let address: URL?
  let title: String
  var locationField: AXUIElement?

  var host: String { Self.host(address) }
  static func host(_ url: URL?) -> String {
    let name = url?.host?.lowercased() ?? ""
    return name.hasPrefix("www.") ? String(name.dropFirst(4)) : name
  }
  static func isBrowser(_ app: NSRunningApplication?) -> Bool {
    guard let id = app?.bundleIdentifier?.lowercased() else { return false }
    return [
      "com.apple.safari", "com.google.chrome", "com.brave.browser", "company.thebrowser.browser",
      "org.mozilla.firefox", "com.microsoft.edgemac", "com.vivaldi.vivaldi",
      "com.operasoftware.opera",
      "com.openai.atlas", "app.zen-browser.zen",
    ].contains(id)
  }
  static func url(_ raw: CFTypeRef?) -> URL? {
    let value = raw as? URL ?? (raw as? String).flatMap(URL.init(string:))
    guard let value, ["https", "http"].contains(value.scheme?.lowercased()) else { return nil }
    return value
  }
  static func parent(_ element: AXUIElement) -> AXUIElement? {
    guard let p = Control.read(element, "AXParent"), CFGetTypeID(p) == AXUIElementGetTypeID()
    else { return nil }
    return (p as! AXUIElement)
  }
  static func outerDocument(_ element: AXUIElement?, in window: AXUIElement) -> AXUIElement? {
    var node = element
    var outer: AXUIElement?
    for _ in 0..<64 {
      guard let current = node else { break }
      if CFEqual(current, window) { return outer }
      if Control.read(current, "AXRole") as? String == "AXWebArea" { outer = current }
      node = parent(current)
    }
    if let outer, Control.sameWindow(outer, window) { return outer }
    return nil
  }

  static func webArea(_ window: AXUIElement, pid: pid_t) -> AXUIElement? {
    if let focused = outerDocument(Control.focus(pid), in: window) { return focused }
    // The address bar or a tab may own focus. Hit-test the window's content
    // locally instead of walking every toolbar, bookmark and inactive tab.
    if let frame = Control.bounds(window) {
      var hit: AXUIElement?
      let app = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(app, 0.2)
      if AXUIElementCopyElementAtPosition(app, Float(frame.midX), Float(frame.midY), &hit)
        == .success,
        let document = outerDocument(hit, in: window)
      {
        return document
      }
    }
    var stack = [window]
    let deadline = ProcessInfo.processInfo.systemUptime + 0.28
    for _ in 0..<400 {
      guard let current = stack.popLast(), ProcessInfo.processInfo.systemUptime < deadline else {
        break
      }
      let role = Control.read(current, "AXRole") as? String
      if role == "AXWebArea", Control.read(current, "AXHidden") as? Bool != true,
        let box = Control.bounds(current), box.width > 80, box.height > 80
      {
        return current
      }
      if ["AXButton", "AXToolbar", "AXMenu", "AXStaticText", "AXTextField"].contains(
        role)
      {
        continue
      }
      stack.append(contentsOf: Control.children(current))
    }
    return nil
  }
  static func locationURL(_ text: String?) -> URL? {
    guard let text, !text.isEmpty, text.count < 8192,
      !text.contains(where: { $0.isWhitespace }), !text.hasPrefix("/")
    else { return nil }
    let candidate = text.contains("://") ? text : "https://" + text
    guard let address = URL(string: candidate), let host = address.host, host.contains("."),
      address.user == nil, address.password == nil, ["https", "http"].contains(address.scheme)
    else { return nil }
    return address
  }

  // Only browser chrome can be a location bar. Never trust a webpage field
  // whose author gave it an address-like accessible name.
  static func isLocationField(_ field: AXUIElement, window: AXUIElement) -> Bool {
    guard ["AXTextField", "AXComboBox"].contains(Control.read(field, "AXRole") as? String ?? ""),
      !Control.secure(field), let frame = Control.bounds(window), let box = Control.bounds(field),
      box.midY < frame.minY + min(180, frame.height * 0.35), box.midY >= frame.minY
    else { return false }
    let label = [Control.name(field), Control.read(field, "AXIdentifier") as? String ?? ""]
      .joined(separator: " ").lowercased()
    let named = ["address", "location", "smart search", "omnibox", "urlbar", "urlfield"]
      .contains(where: label.contains)
    var parent = Self.parent(field)
    var toolbar = false
    for _ in 0..<24 {
      guard let current = parent else { return false }
      if CFEqual(current, window) { return named && (toolbar || box.width > 140) }
      let role = Control.read(current, "AXRole") as? String
      if role == "AXWebArea" { return false }
      if role == "AXToolbar" { toolbar = true }
      parent = Self.parent(current)
    }
    return false
  }

  static func locationBar(_ window: AXUIElement) -> AXUIElement? {
    var queue = [window]
    let deadline = ProcessInfo.processInfo.systemUptime + 0.35
    for i in 0..<300 {
      guard i < queue.count, ProcessInfo.processInfo.systemUptime < deadline else { break }
      let node = queue[i]
      let role = Control.read(node, "AXRole") as? String
      if role == "AXWebArea" || role == "AXMenu" || role == "AXButton" || role == "AXStaticText" {
        continue
      }
      if role == "AXTextField" || role == "AXComboBox" {
        if isLocationField(node, window: window) { return node }
        continue
      }
      queue.append(contentsOf: Control.children(node).prefix(60))
    }
    return nil
  }

  static func capture(_ pid: pid_t) -> Surface? {
    guard AXIsProcessTrusted() else { return nil }
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.2)
    // Chromium can defer building its web tree until accessibility is enabled.
    // Do this before the very first observation, including URL-only reads.
    if Control.read(root, "AXManualAccessibility") as? Bool != true {
      AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }
    guard
      let window = Control.attribute(pid, "AXFocusedWindow")
        ?? Control.attribute(pid, "AXMainWindow")
    else { return nil }
    let document = webArea(window, pid: pid)
    var address =
      document.flatMap { url(Control.read($0, "AXURL")) }
      ?? url(Control.read(window, "AXDocument"))
    var location: AXUIElement?
    if address == nil, isBrowser(NSRunningApplication(processIdentifier: pid)),
      let field = locationBar(window), Control.read(field, "AXFocused") as? Bool != true
    {
      location = field
      address = locationURL(Control.read(field, "AXValue") as? String)
    }
    return Surface(
      window: window, document: document, address: address,
      title: Control.read(window, "AXTitle") as? String ?? "", locationField: location)
  }
  func unchanged(_ pid: pid_t) -> Bool {
    guard
      let windowNow = Control.attribute(pid, "AXFocusedWindow")
        ?? Control.attribute(pid, "AXMainWindow"), CFEqual(window, windowNow),
      Discord.stripUnreadPrefix(Control.read(windowNow, "AXTitle") as? String ?? "")
        == Discord.stripUnreadPrefix(title)
    else { return false }
    if let document {
      guard Control.read(document, "AXRole") as? String == "AXWebArea",
        Control.read(document, "AXHidden") as? Bool != true
      else { return false }
    }
    let current =
      document.flatMap { Self.url(Control.read($0, "AXURL")) }
      ?? Self.url(Control.read(windowNow, "AXDocument"))
    return
      (current ?? locationField.flatMap { Self.locationURL(Control.read($0, "AXValue") as? String) })
      == address
  }
}

extension Control {
  static func children(_ element: AXUIElement) -> [AXUIElement] {
    var raw: CFArray?
    guard
      AXUIElementCopyAttributeValues(element, "AXChildren" as CFString, 0, 160, &raw) == .success
    else { return [] }
    return raw as? [AXUIElement] ?? []
  }

  // One AX round trip per node instead of one per attribute. Large browser
  // toolbars must not exhaust the observation budget before the web content.
  static let observationKeys = [
    "AXRole", "AXSubrole", "AXHidden", "AXTitle", "AXDescription",
    "AXPlaceholderValue", "AXHelp", "AXPosition", "AXSize", "AXChildren",
  ]
  static func scan(_ surface: Surface, expanded: Bool) -> [Control] {
    var queue = [surface.document ?? surface.window]
    var index = 0
    var rows = [Control]()
    let frame = bounds(surface.window) ?? .infinite
    let deadline = ProcessInfo.processInfo.systemUptime + (expanded ? 1.65 : 0.85)
    let keys = observationKeys as CFArray
    while index < queue.count && index < (expanded ? 3000 : 1500)
      && ProcessInfo.processInfo.systemUptime < deadline
    {
      let element = queue[index]
      index += 1
      var raw: CFArray?
      let fields: [AnyObject]
      if AXUIElementCopyMultipleAttributeValues(element, keys, [], &raw) == .success,
        let values = raw as? [AnyObject], values.count == observationKeys.count
      {
        fields = values
      } else {
        // Custom accessibility implementations may only implement individual reads.
        fields = observationKeys.map { read(element, $0) ?? NSNull() }
      }
      guard let roleName = fields[0] as? String, fields[1] as? String != "AXSecureTextField",
        fields[2] as? Bool != true
      else { continue }
      let role = String(roleName.dropFirst(2))
      if !["TextArea", "TextField", "ComboBox"].contains(role),
        let children = fields[9] as? [AXUIElement], queue.count < 6000
      {
        queue.append(contentsOf: children.prefix(500))
      }
      guard let box = bounds(fields[7], fields[8]) else { continue }
      let center = CGPoint(x: box.midX, y: box.midY)
      guard frame.contains(center), onScreen(center) else { continue }
      var title = fields[3...6].compactMap { $0 as? String }.first(where: { !$0.isEmpty }) ?? ""
      if role == "StaticText", title.isEmpty {
        title = read(element, "AXValue") as? String ?? ""
      }
      let actionable = [
        "Button", "Link", "TextField", "TextArea", "ComboBox", "CheckBox", "RadioButton", "Tab",
      ]
      if title.isEmpty && !actionable.contains(role)
        && !["Menu", "Popover", "ListBox"].contains(role)
      {
        continue
      }
      rows.append(
        Control(
          element: element, id: "e\(rows.count)", role: role,
          title: String(title.prefix(96)), position: center))
    }
    return rows
  }
}
