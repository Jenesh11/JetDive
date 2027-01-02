import AppKit
import Carbon
import SwiftUI

final class HUD: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  override func cancelOperation(_ sender: Any?) {
    (NSApp.delegate as? AppDelegate)?.escape()
  }
}
struct Pointer: View {
  let text: String
  var labelOnLeft = false

  var body: some View {
    let tip = Image(systemName: "cursorarrow")
      .font(.system(size: 20, weight: .bold))
      .foregroundStyle(Color.white)
      .shadow(color: .black.opacity(0.75), radius: 2)
      .frame(width: 20, height: 24, alignment: .topLeading)
    let label = Text(verbatim: text)
      .font(.system(size: 10, weight: .semibold))
      .foregroundStyle(.white)
      .lineLimit(1)
      .padding(.horizontal, 7)
      .padding(.vertical, 3)
      .background(Color.accentInk, in: Capsule())

    HStack(alignment: .top, spacing: 3) {
      if labelOnLeft {
        label.padding(.top, 5)
        tip
      } else {
        tip
        label.padding(.top, 5)
      }
    }.fixedSize().accessibilityHidden(true)
  }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  let s = Session()
  var main: NSWindow!, bar: NSStatusItem!, panel: HUD!, pointer: NSPanel!
  private var micKey: EventHotKeyRef?, escKey: EventHotKeyRef?, handler: EventHandlerRef?
  private var horizontalCenter: CGFloat?
  private var replyPanel: ScreenNotePanel?
  private var pointerToken = UUID()
  private var agentPosition: CGPoint?
  private let anchorKey = WidgetPreferences.horizontalCenterKey
  func hidePointer() {
    pointerToken = UUID()
    pointer.orderOut(nil)
  }
  func applicationWillFinishLaunching(_ notification: Notification) {
    s.previous = NSWorkspace.shared.frontmostApplication
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
    s.refreshAccess()
    if CommandLine.arguments.contains("--check-access") {
      print("JetDive Accessibility=\(s.trusted) ScreenCapture=\(CGPreflightScreenCaptureAccess())")
      fflush(stdout)
    }
    if CommandLine.arguments.contains("--check-browser") {
      // One-shot diagnostic for the default browser. Do not log page text,
      // recipients, titles, URLs, or screenshots.
      Task {
        for _ in 0..<60 {
          if AXIsProcessTrusted() { break }
          try? await Task.sleep(for: .seconds(1))
        }
        guard AXIsProcessTrusted(),
          let url = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.org/")!),
          let browser = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL == url }),
          Surface.isBrowser(browser)
        else { print("Browser check unavailable. Accessibility=\(AXIsProcessTrusted())"); fflush(stdout); return }
        let pid = browser.processIdentifier
        let result = await Task.detached {
          guard let page = Surface.capture(pid) else { return "Browser window unavailable." }
          let count = Control.scan(page, expanded: true).count
          return "Browser check: page=\(page.document != nil) address=\(page.address != nil) controls=\(count) toolbar=\(Surface.locationBar(page.window) != nil)"
        }.value
        print(result)
        fflush(stdout)
      }
    }
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(
      self, selector: #selector(activated), name: NSWorkspace.didActivateApplicationNotification,
      object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(screenChanged),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    buildMenus()
    main = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 918, height: 626),
      styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    main.title = "JetDive"
    main.titleVisibility = .hidden
    main.titlebarAppearsTransparent = true
    main.isMovableByWindowBackground = true
    main.isReleasedWhenClosed = false
    main.appearance = NSAppearance(named: .aqua)
    main.minSize = NSSize(width: 835, height: 610)
    main.backgroundColor = NSColor(Color.paper)
    let host = NSHostingView(rootView: Companion().environmentObject(s))
    host.sizingOptions = []
    main.contentView = host
    main.center()
    main.setFrameAutosaveName("Companion")
    panel = HUD(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.title = "JetDive widget"
    panel.setAccessibilityIdentifier("jetdive.widget.panel")
    panel.level = .statusBar
    panel.hidesOnDeactivate = false
    panel.isFloatingPanel = true
    panel.isOpaque = false
    panel.isMovable = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.collectionBehavior = [
      .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
    ]
    let floating = NSHostingView(rootView: FloatingView(
      onHorizontalDrag: { [weak self] delta in self?.moveWidget(by: delta) },
      onHorizontalDragEnded: { [weak self] in self?.saveWidgetPosition() }
    ).environmentObject(s).fixedSize())
    floating.sizingOptions = [.intrinsicContentSize]
    panel.contentView = floating
    if let saved = UserDefaults.standard.object(forKey: anchorKey) as? Double, saved.isFinite {
      horizontalCenter = saved
    } else if let old = UserDefaults.standard.string(forKey: "widgetTop") {
      let point = NSPointFromString(old)
      if NSScreen.screens.first?.frame.contains(point) == true { horizontalCenter = point.x }
      UserDefaults.standard.removeObject(forKey: "widgetTop")
    }
    pointer = NSPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    pointer.level = .popUpMenu
    pointer.hidesOnDeactivate = false
    pointer.isOpaque = false
    pointer.backgroundColor = .clear
    pointer.ignoresMouseEvents = true
    pointer.setAccessibilityElement(false)
    pointer.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    s.showWindow = { [weak self] in self?.show($0) }
    s.refreshWidget = { [weak self] in DispatchQueue.main.async { self?.layout() } }
    ScreenNoteManager.shared.widgetFrameProvider = { [weak self] in
      guard let panel = self?.panel, panel.isVisible else { return nil }
      return panel.frame
    }
    s.showNote = { [weak self] text, placement, explicit in
      ScreenNoteManager.shared.show(
        body: String(text.prefix(4000)),
        placementName: placement,
        styleName: !explicit && self?.s.bannerWarning == true ? "warning" : nil,
        id: explicit ? UUID().uuidString : "latestOutcome")
    }
    s.dismissNotes = { ScreenNoteManager.shared.dismissAll() }
    s.showReply = { [weak self] text in self?.showReply(text) }
    s.clearPointer = { [weak self] in self?.hidePointer() }
    s.fly = { [weak self] in self?.animate($0, $1) }
    PointerMotion.present = { [weak self] point, label in
      guard let self, self.s.showArrow else { return false }
      self.animate(point, label)
      return true
    }
    s.resetPosition = { [weak self] in
      self?.s.widget = true
      self?.recenter()
    }
    s.watchEscape = { [weak self] in self?.bindEscape($0) }
    bindHotkeys()
    if CommandLine.arguments.contains("--settings") || !UserDefaults.standard.bool(forKey: "setupShown") {
      UserDefaults.standard.set(true, forKey: "setupShown")
      show(.settings)
    } else if !s.widget {
      show(.assistant)
    }
    layout()
    s.scan()
  }
  @objc func activated(_ sender: Notification) {
    if let app = sender.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
      app.processIdentifier != getpid(), app.activationPolicy == .regular
    {
      s.previous = app
    }
  }
  func applicationDidBecomeActive(_ notification: Notification) {
    if s.page == .settings { s.refreshAccess() }
    if s.page == .providers { s.scan() }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show(s.page)
    return true
  }
  func applicationWillTerminate(_ notification: Notification) {
    s.stop()
    s.clearStandby()
  }
  @objc func showAssistant() { show(.assistant) }
  @objc func providers() {
    show(.providers)
    s.scan()
  }
  @objc func settings() { show(.settings) }
  @objc func toggle() { s.widget.toggle() }
  @objc func dictate() { s.mic() }
  @objc func escape() {
    if s.busy || s.listening || s.savingVideo { s.stop() } else { panel.resignKey() }
  }
  func show(_ page: Page) {
    s.page = page
    main.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  @objc func screenChanged() { layout() }

  @objc func recenter() {
    horizontalCenter = nil
    UserDefaults.standard.removeObject(forKey: anchorKey)
    layout()
  }

  func moveWidget(by delta: CGFloat) {
    guard delta.isFinite else { return }
    horizontalCenter = panel.frame.midX + delta
    layout()
    horizontalCenter = panel.frame.midX
  }

  func saveWidgetPosition() {
    if let horizontalCenter { UserDefaults.standard.set(horizontalCenter, forKey: anchorKey) }
  }

  func layout() {
    guard panel != nil, s.widget, let view = panel.contentView else {
      panel?.orderOut(nil)
      replyPanel?.orderOut(nil)
      return
    }
    guard let screen = NSScreen.screens.first else { return }
    let raw = view.intrinsicContentSize
    let size = NSSize(width: ceil(raw.width), height: ceil(raw.height))
    guard size.width > 5 && size.height > 5 else { return }
    let rect = WidgetLayout.frame(for: size, on: screen, centerX: horizontalCenter)
    if panel.frame != rect { panel.setFrame(rect, display: true) }
    if !panel.isVisible { panel.orderFrontRegardless() }
    layoutReply()
  }

  private func showReply(_ text: String) {
    if replyPanel == nil {
      replyPanel = ScreenNotePanel(noteID: "reply", title: "JetDive reply") { [weak self] in
        self?.dismissReply()
      }
    }
    let host = ScreenNoteHostingView(rootView: WidgetReply(text: text) { [weak self] in
      self?.dismissReply()
    })
    host.sizingOptions = [.intrinsicContentSize]
    replyPanel?.contentView = host
    layoutReply()
  }

  private func dismissReply() {
    replyPanel?.orderOut(nil)
    replyPanel?.close()
    replyPanel = nil
  }

  private func layoutReply() {
    guard let replyPanel, let host = replyPanel.contentView,
      panel.isVisible, let screen = panel.screen
    else { return }
    let size = host.fittingSize
    let frame = ScreenNoteManager.frame(
      for: size, placement: .nearWidget, safeArea: screen.visibleFrame.insetBy(dx: 8, dy: 8),
      widgetFrame: panel.frame, spacing: 5)
    if replyPanel.frame != frame { replyPanel.setFrame(frame, display: true) }
    if !replyPanel.isVisible { replyPanel.orderFrontRegardless() }

  }
  func animate(_ point: CGPoint?, _ title: String) {
    guard let mainDisplay = NSScreen.screens.first else { return }
    let widgetAnchor = CGPoint(x: panel.frame.midX, y: panel.frame.minY - 18)
    let fallback = panel.isVisible ? widgetAnchor : CGPoint(
      x: mainDisplay.visibleFrame.midX, y: mainDisplay.visibleFrame.maxY - 45)
    let destination = point.map { CGPoint(x: $0.x, y: mainDisplay.frame.maxY - $0.y) }
      ?? CGPoint(x: fallback.x + 58, y: fallback.y - 29)
    let screen = NSScreen.screens.first(where: { $0.frame.contains(destination) }) ?? mainDisplay
    let label = title.isEmpty ? "Click" : String(title.prefix(25))
    let measured = (label as NSString).size(withAttributes: [
      .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
    ]).width
    let left = destination.x + measured + 42 > screen.frame.maxX
    let host = NSHostingView(rootView: Pointer(text: label, labelOnLeft: left))
    let size = host.fittingSize
    let tipOffset = left ? size.width - 20 : 0
    func frame(at p: CGPoint) -> NSRect {
      NSRect(
        x: p.x - tipOffset, y: p.y - size.height + 1, width: size.width, height: size.height)
    }
    let start = agentPosition ?? fallback
    let end = frame(at: destination)
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    pointer.contentView = host
    pointer.setFrame(reduceMotion ? end : frame(at: start), display: true)
    pointer.orderFrontRegardless()
    agentPosition = destination
    if !reduceMotion {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.18
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        pointer.animator().setFrame(end, display: true)
      }
    }
    pointerToken = UUID()
    let token = pointerToken
    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
      guard let self, token == self.pointerToken else { return }
      self.pointer.orderOut(nil)
    }
  }
  func buildMenus() {
    let top = NSMenu()
    func actions() -> NSMenu {
      let m = NSMenu()
      for (title, selector, key) in [
        ("Open JetDive", #selector(showAssistant), "1"),
        ("Show or Hide Widget", #selector(toggle), "2"), ("Dictate", #selector(dictate), ""),
        ("Stop", #selector(escape), "."),
        ("Providers…", #selector(providers), "3"),
        ("Settings…", #selector(settings), ","),
      ] {
        let item = m.addItem(withTitle: title, action: selector, keyEquivalent: key)
        item.target = self
      }
      m.addItem(.separator())
      m.addItem(
        withTitle: "Quit JetDive", action: #selector(NSApplication.terminate(_:)),
        keyEquivalent: "q")
      return m
    }
    top.addItem(withTitle: "JetDive", action: nil, keyEquivalent: "").submenu = actions()
    let edit = NSMenu(title: "Edit")
    for (name, action, key) in [
      ("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
      ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a"),
    ] { edit.addItem(withTitle: name, action: NSSelectorFromString(action), keyEquivalent: key) }
    top.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
    let window = NSMenu(title: "Window")
    window.addItem(
      withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    window.addItem(
      withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    top.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = window
    NSApp.mainMenu = top
    NSApp.windowsMenu = window
    bar = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    bar.button?.image = NSImage(
      systemSymbolName: "paperplane.fill", accessibilityDescription: "JetDive")
    bar.menu = actions()
  }
  func bindHotkeys() {
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, _ in
        var id = EventHotKeyID()
        guard
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr
        else { return OSStatus(eventNotHandledErr) }
        let key = id.id
        DispatchQueue.main.async {
          guard let delegate = NSApp.delegate as? AppDelegate else { return }
          if key == 1 { delegate.dictate() } else { delegate.escape() }
        }
        return noErr
      }, 1, &spec, nil, &handler)
    s.hotkey =
      RegisterEventHotKey(
        UInt32(kVK_Space), UInt32(optionKey | shiftKey),
        EventHotKeyID(signature: 0x4A45_5444, id: 1), GetApplicationEventTarget(), 0, &micKey)
      == noErr
  }
  func bindEscape(_ bind: Bool) {
    if bind && escKey == nil {
      RegisterEventHotKey(
        UInt32(kVK_Escape), 0, EventHotKeyID(signature: 0x4A45_5444, id: 2),
        GetApplicationEventTarget(), 0, &escKey)
    } else if !bind, let key = escKey {
      UnregisterEventHotKey(key)
      escKey = nil
    }
  }
}
#if !TESTING
  @main enum JetDiveApp {
    @MainActor static func main() {
      let app = NSApplication.shared
      let delegate = AppDelegate()
      app.delegate = delegate
      withExtendedLifetime(delegate) { app.run() }
    }
  }
#endif
