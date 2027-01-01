import AppKit
import Carbon
import Combine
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
  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Jet().frame(width: 36, height: 36).rotationEffect(.degrees(-90))
        .shadow(color: .black.opacity(0.55), radius: 3, y: 2)
      Text(verbatim: text).font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(
        Color.paper
      )
      .padding(.horizontal, 10).padding(.vertical, 5).background(Color.accentInk, in: Capsule())
      .shadow(color: .black.opacity(0.3), radius: 3, y: 2).padding(.leading, 23)
    }.padding(6).fixedSize()
  }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  let s = Session()
  var main: NSWindow!, bar: NSStatusItem!, panel: HUD!, pointer: NSPanel!
  private var micKey: EventHotKeyRef?, escKey: EventHotKeyRef?, handler: EventHandlerRef?
  private var observer: AnyCancellable?, position: CGPoint?, moving = false
  private var pointerToken = UUID()
  private var inputMonitor: Any?
  private var localMonitor: Any?
  func monitor(_ active: Bool) {
    if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
    if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    inputMonitor = nil
    localMonitor = nil
    guard active else { return }
    inputMonitor = NSEvent.addGlobalMonitorForEvents(matching: [
      .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .rightMouseDragged,
      .mouseMoved, .scrollWheel, .keyDown,
    ]) { [weak self] event in
      let synthetic = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == PointerMotion.tag
      self?.s.takeOver(synthetic: synthetic)
    }
    localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) {
      [weak self] event in
      if event.type == .keyDown && event.keyCode == 53 {
        self?.escape()
        return nil
      }
      self?.s.takeOver()
      return event
    }
  }
  func hidePointer() {
    pointerToken = UUID()
    pointer.orderOut(nil)
  }
  private var anchorKey = "widgetTop"
  func applicationWillFinishLaunching(_ notification: Notification) {
    s.previous = NSWorkspace.shared.frontmostApplication
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(
      self, selector: #selector(activated), name: NSWorkspace.didActivateApplicationNotification,
      object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(recenter),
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
    panel.appearance = NSAppearance(named: .aqua)
    panel.level = .statusBar
    panel.hidesOnDeactivate = false
    panel.isFloatingPanel = true
    panel.isOpaque = false
    panel.isMovableByWindowBackground = true
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.collectionBehavior = [
      .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
    ]
    let floating = NSHostingView(rootView: FloatingView().environmentObject(s).fixedSize())
    floating.sizingOptions = [.intrinsicContentSize]
    panel.contentView = floating
    panel.delegate = self
    if let str = UserDefaults.standard.string(forKey: anchorKey) {
      position = NSPointFromString(str)
    }
    pointer = NSPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    pointer.level = .popUpMenu
    pointer.hidesOnDeactivate = false
    pointer.isOpaque = false
    pointer.backgroundColor = .clear
    pointer.ignoresMouseEvents = true
    pointer.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    s.showWindow = { [weak self] in self?.show($0) }
    s.refreshWidget = { [weak self] in DispatchQueue.main.async { self?.layout() } }
    s.trackInput = { [weak self] in self?.monitor($0) }
    s.clearPointer = { [weak self] in self?.hidePointer() }
    s.fly = { [weak self] in self?.animate($0, $1) }
    s.resetPosition = { [weak self] in
      self?.s.widget = true
      self?.recenter()
    }
    s.watchEscape = { [weak self] in self?.bindEscape($0) }
    observer = s.objectWillChange.sink { [weak self] _ in
      DispatchQueue.main.async { self?.layout() }
    }
    bindHotkeys()
    if !s.widget { show(.assistant) }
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
    if s.page == .settings || s.page == .editing { s.trusted = AXIsProcessTrusted() }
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
  @objc func pauseTask() { if s.paused { s.resume() } else { s.pause() } }
  @objc func dictate() { s.mic() }
  @objc func escape() {
    if s.busy || s.listening || s.savingVideo { s.stop() } else { panel.resignKey() }
  }
  func show(_ page: Page) {
    s.page = page
    main.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  func windowDidMove(_ notification: Notification) {
    guard !moving, panel.isVisible, NSEvent.pressedMouseButtons != 0 else { return }
    position = CGPoint(x: panel.frame.midX, y: panel.frame.maxY)
    UserDefaults.standard.set(NSStringFromPoint(position!), forKey: anchorKey)
  }
  @objc func recenter() {
    position = nil
    UserDefaults.standard.removeObject(forKey: anchorKey)
    layout()
  }
  func layout() {
    guard panel != nil, s.widget, let view = panel.contentView else {
      panel?.orderOut(nil)
      return
    }
    let screen =
      NSScreen.screens.first(where: { $0.frame.contains(position ?? CGPoint(x: -99999, y: -99999)) }
      ) ?? NSScreen.screens.first
    guard let area = screen?.visibleFrame.insetBy(dx: 10, dy: 10) else { return }
    let anchor = position ?? CGPoint(x: area.midX, y: area.maxY)
    let raw = view.intrinsicContentSize
    let size = NSSize(width: ceil(raw.width), height: ceil(raw.height))
    guard size.width > 5 && size.height > 5 else { return }
    let origin = CGPoint(
      x: max(area.minX, min(anchor.x - size.width / 2, area.maxX - size.width)),
      y: max(area.minY, min(area.maxY, anchor.y) - size.height))
    moving = true
    let rect = NSRect(origin: origin, size: size)
    if panel.frame != rect {
      panel.setFrame(rect, display: true)
      panel.invalidateShadow()
    }
    moving = false
    if !panel.isVisible { panel.orderFrontRegardless() }
  }
  func animate(_ point: CGPoint?, _ title: String) {
    let screen = NSScreen.screens.first?.frame ?? .zero
    let p = point.map { CGPoint(x: $0.x, y: screen.maxY - $0.y) } ?? NSEvent.mouseLocation
    let origin = CGPoint(x: p.x - 8, y: p.y + 8)
    let host = NSHostingView(rootView: Pointer(text: title))
    let size = host.fittingSize
    pointer.contentView = host
    let area = NSScreen.screens.first(where: { $0.frame.contains(p) })?.visibleFrame ?? screen
    let finish = NSRect(
      x: max(area.minX, min(area.maxX - size.width, origin.x)),
      y: max(area.minY, min(area.maxY - size.height, origin.y - size.height)), width: size.width,
      height: size.height)
    let mouse = NSEvent.mouseLocation
    let start =
      point == nil
      ? finish.offsetBy(dx: 62, dy: -45)
      : NSRect(x: mouse.x - 8, y: mouse.y + 8 - size.height, width: size.width, height: size.height)
    let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    pointer.setFrame(reduce ? finish : start, display: true)
    pointer.alphaValue = 1
    pointer.orderFrontRegardless()
    NSAnimationContext.runAnimationGroup { context in
      context.duration = reduce ? 0 : 0.21
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      pointer.animator().setFrame(finish, display: true)
    }
    pointerToken = UUID()
    let token = pointerToken
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.35) { [weak self] in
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
        ("Pause or Resume", #selector(pauseTask), ""), ("Stop", #selector(escape), "."),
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
