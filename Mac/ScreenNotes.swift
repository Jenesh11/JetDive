import AppKit
import SwiftUI

enum ScreenNotePlacement: String, CaseIterable, Codable, Sendable, Identifiable {
  case topLeading
  case topCenter
  case topTrailing
  case center
  case bottomLeading
  case bottomCenter
  case bottomTrailing
  case nearWidget

  var id: String { rawValue }

  var title: String {
    switch self {
    case .topLeading: return "Top Left"
    case .topCenter: return "Top Center"
    case .topTrailing: return "Top Right"
    case .center: return "Center"
    case .bottomLeading: return "Bottom Left"
    case .bottomCenter: return "Bottom Center"
    case .bottomTrailing: return "Bottom Right"
    case .nearWidget: return "Near Widget"
    }
  }

  var isBottomAnchored: Bool {
    switch self {
    case .bottomLeading, .bottomCenter, .bottomTrailing: return true
    case .topLeading, .topCenter, .topTrailing, .center, .nearWidget: return false
    }
  }

  init?(modelValue: String?) {
    guard let raw = modelValue?.trimmingCharacters(in: .whitespacesAndNewlines),
      !raw.isEmpty
    else { return nil }
    if let exact = Self(rawValue: raw) {
      self = exact
      return
    }
    let normalized = raw.lowercased()
      .replacingOccurrences(of: "-", with: "_")
      .replacingOccurrences(of: " ", with: "_")
    switch normalized {
    case "top_leading", "topleading", "top_left", "topleft", "upper_left":
      self = .topLeading
    case "top_center", "topcenter", "top", "below_notch", "notch":
      self = .topCenter
    case "top_trailing", "toptrailing", "top_right", "topright", "upper_right":
      self = .topTrailing
    case "center", "middle", "screen_center":
      self = .center
    case "bottom_leading", "bottomleading", "bottom_left", "bottomleft", "lower_left":
      self = .bottomLeading
    case "bottom_center", "bottomcenter", "bottom":
      self = .bottomCenter
    case "bottom_trailing", "bottomtrailing", "bottom_right", "bottomright", "lower_right":
      self = .bottomTrailing
    case "near_widget", "nearwidget", "widget", "below_widget":
      self = .nearWidget
    default:
      return nil
    }
  }
}

enum ScreenNoteStyle: String, CaseIterable, Codable, Sendable, Identifiable {
  case neutral
  case info
  case success
  case warning

  var id: String { rawValue }

  init?(modelValue: String?) {
    guard let raw = modelValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      !raw.isEmpty
    else { return nil }
    switch raw {
    case "neutral", "default", "note": self = .neutral
    case "info", "information", "tip": self = .info
    case "success", "done", "ok", "verified": self = .success
    case "warning", "attention", "alert", "caution": self = .warning
    default: return nil
    }
  }

  var defaultSymbol: String {
    switch self {
    case .neutral: return "note.text"
    case .info: return "info.circle.fill"
    case .success: return "checkmark.circle.fill"
    case .warning: return "exclamationmark.triangle.fill"
    }
  }
}

struct ScreenNote: Identifiable, Sendable, Equatable {
  let id: String
  var title: String
  var body: String
  var placement: ScreenNotePlacement
  var style: ScreenNoteStyle
  var width: CGFloat?
  var dismissAfter: TimeInterval?
  var icon: String?
  var createdAt: Date

  init(
    id: String = UUID().uuidString,
    title: String = "",
    body: String,
    placement: ScreenNotePlacement = .topTrailing,
    style: ScreenNoteStyle = .neutral,
    width: CGFloat? = nil,
    dismissAfter: TimeInterval? = nil,
    icon: String? = nil,
    createdAt: Date = Date()
  ) {
    self.id = id
    self.title = title
    self.body = body
    self.placement = placement
    self.style = style
    self.width = width
    self.dismissAfter = dismissAfter
    self.icon = icon
    self.createdAt = createdAt
  }
}

// MARK: - Adaptive Solid Palette

private enum ScreenNotePalette {
  static func surface(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color(hex: 0x1F1D1A) : Color(hex: 0xFCFBF8)
  }

  static func headerSurface(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color(hex: 0x292622) : Color(hex: 0xF3F1EB)
  }

  static func primaryText(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color(hex: 0xF4F1EB) : Color(hex: 0x302D29)
  }

  static func secondaryText(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color(hex: 0xB8B2A7) : Color(hex: 0x66625B)
  }

  static func border(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color(hex: 0x433E37) : Color(hex: 0xD9D4CA)
  }

  static func divider(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color(hex: 0x35312B) : Color(hex: 0xE7E2D8)
  }

  static func closeHoverFill(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color.white.opacity(0.14) : Color.ink.opacity(0.09)
  }

  static func closeIdleFill(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color.white.opacity(0.07) : Color.ink.opacity(0.045)
  }

  static func accent(_ style: ScreenNoteStyle, scheme: ColorScheme) -> Color {
    switch (style, scheme) {
    case (.neutral, .dark): return Color(hex: 0xC2B099)
    case (.neutral, _): return Color(hex: 0x75634F)
    case (.info, .dark): return Color(hex: 0x7EB0D0)
    case (.info, _): return Color(hex: 0x3B627B)
    case (.success, .dark): return Color(hex: 0x6AB092)
    case (.success, _): return Color(hex: 0x39745C)
    case (.warning, .dark): return Color(hex: 0xDF9F5E)
    case (.warning, _): return Color(hex: 0x9C6126)
    }
  }
}

// MARK: - Hosting & Non-Activating Panel

final class ScreenNoteHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class ScreenNotePanel: NSPanel {
  let noteID: String
  private var onDismiss: (() -> Void)?

  init(noteID: String, title: String, onDismiss: @escaping () -> Void) {
    self.noteID = noteID
    self.onDismiss = onDismiss
    super.init(
      contentRect: .zero,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    self.title = title.isEmpty ? "JetDive Note" : title
    // Follow system light/dark appearance dynamically.
    appearance = nil
    level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
    hidesOnDeactivate = false
    isFloatingPanel = true
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    isMovableByWindowBackground = false
    isReleasedWhenClosed = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    setAccessibilityIdentifier("jetdive.screenNote.panel.\(noteID)")
    setAccessibilityRole(.window)
    setAccessibilitySubrole(.floatingWindow)
    setAccessibilityTitle(self.title)
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  override func cancelOperation(_ sender: Any?) {
    onDismiss?()
  }
}

// MARK: - Note Card View

struct ScreenNoteCardView: View {
  let note: ScreenNote
  let resolvedWidth: CGFloat
  let onClose: () -> Void

  @Environment(\.colorScheme) private var scheme
  @State private var closeHovered = false

  private var accent: Color { ScreenNotePalette.accent(note.style, scheme: scheme) }
  private var symbolName: String {
    if let custom = note.icon?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
      return custom
    }
    return note.style.defaultSymbol
  }
  private var hasTitle: Bool {
    !note.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
  private var closeAccessibilityLabel: String {
    hasTitle ? "Close note: \(note.title)" : "Close note"
  }
  private var needsScroll: Bool {
    let textWidth = max(120, resolvedWidth - 26)
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = 2.5
    let measured = (note.body as NSString).boundingRect(
      with: NSSize(width: textWidth, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .regular),
        .paragraphStyle: paragraph,
      ]
    )
    return ceil(measured.height) > 280
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: 8) {
        HStack(spacing: 6) {
          Image(systemName: symbolName)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(accent)
            .accessibilityHidden(true)
          Text(verbatim: hasTitle ? note.title : "JetDive Note")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(ScreenNotePalette.primaryText(scheme))
            .lineLimit(1)
            .truncationMode(.tail)
        }
        Spacer(minLength: 8)
        Button(action: onClose) {
          Image(systemName: "xmark")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(
              closeHovered
                ? ScreenNotePalette.primaryText(scheme)
                : ScreenNotePalette.secondaryText(scheme)
            )
            .frame(width: 24, height: 24)
            .background(
              closeHovered
                ? ScreenNotePalette.closeHoverFill(scheme)
                : ScreenNotePalette.closeIdleFill(scheme),
              in: Circle()
            )
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { closeHovered = $0 }
        .help(closeAccessibilityLabel)
        .accessibilityLabel(closeAccessibilityLabel)
        .accessibilityHint("Dismisses this on-screen note without affecting voice or tasks.")
        .accessibilityIdentifier("jetdive.screenNote.close")
      }
      .padding(.leading, 13)
      .padding(.trailing, 8)
      .padding(.vertical, 7)
      .background(ScreenNotePalette.headerSurface(scheme))

      Rectangle()
        .fill(ScreenNotePalette.divider(scheme))
        .frame(height: 1)

      Group {
        if needsScroll {
          ScrollView(.vertical) {
            Text(verbatim: note.body)
              .font(.system(size: 13, weight: .regular))
              .lineSpacing(2.5)
              .foregroundStyle(ScreenNotePalette.primaryText(scheme))
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
              .fixedSize(horizontal: false, vertical: true)
          }
          .frame(height: 280)
        } else {
          Text(verbatim: note.body)
            .font(.system(size: 13, weight: .regular))
            .lineSpacing(2.5)
            .foregroundStyle(ScreenNotePalette.primaryText(scheme))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(.horizontal, 13)
      .padding(.vertical, 11)
    }
    .frame(width: resolvedWidth, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .background(ScreenNotePalette.surface(scheme))
    .clipShape(shape)
    .overlay(
      shape.strokeBorder(ScreenNotePalette.border(scheme), lineWidth: 1)
    )
    .shadow(color: Color.black.opacity(scheme == .dark ? 0.42 : 0.16), radius: 14, y: 6)
    .accessibilityElement(children: .contain)
  }
}

// MARK: - Safe Placement & Panel Manager

@MainActor final class ScreenNoteManager: ObservableObject {
  static let shared = ScreenNoteManager()

  nonisolated static let defaultWidth: CGFloat = 320
  nonisolated static let minWidth: CGFloat = 240
  nonisolated static let maxWidth: CGFloat = 460
  nonisolated static let screenMargin: CGFloat = 14
  nonisolated static let stackSpacing: CGFloat = 10

  @Published private(set) var notes: [ScreenNote] = []

  /// Parent (`App.swift`) may provide the live floating widget frame for `.nearWidget`
  /// and `.topCenter` collision avoidance. Falls back to inspecting visible app windows.
  var widgetFrameProvider: (() -> NSRect?)?

  /// Upper bound on concurrently visible notes to keep the screen uncluttered.
  var maxVisibleNotes: Int = 5

  private var panels: [String: ScreenNotePanel] = [:]
  private var preferredScreens: [String: NSScreen] = [:]
  private var dismissTasks: [String: Task<Void, Never>] = [:]
  private var screenObserver: NSObjectProtocol?

  init() {
    screenObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.relayout()
      }
    }
  }

  deinit {
    if let screenObserver {
      NotificationCenter.default.removeObserver(screenObserver)
    }
  }

  // MARK: Geometry

  static func safeFrame(
    visibleFrame: NSRect,
    fullFrame: NSRect,
    safeAreaInsets: NSEdgeInsets,
    margin: CGFloat = screenMargin
  ) -> NSRect {
    let insetTopFromFull = fullFrame.maxY - visibleFrame.maxY
    let extraTopInset = max(0, safeAreaInsets.top - insetTopFromFull)
    let extraBottomInset = max(0, safeAreaInsets.bottom - (visibleFrame.minY - fullFrame.minY))
    let extraLeftInset = max(0, safeAreaInsets.left - (visibleFrame.minX - fullFrame.minX))
    let extraRightInset = max(0, safeAreaInsets.right - (fullFrame.maxX - visibleFrame.maxX))

    let minX = visibleFrame.minX + extraLeftInset + margin
    let maxX = visibleFrame.maxX - extraRightInset - margin
    let minY = visibleFrame.minY + extraBottomInset + margin
    let maxY = visibleFrame.maxY - extraTopInset - margin

    let width = max(0, maxX - minX)
    let height = max(0, maxY - minY)
    return NSRect(x: minX, y: minY, width: width, height: height)
  }

  static func safeArea(on screen: NSScreen, margin: CGFloat = screenMargin) -> NSRect {
    safeFrame(
      visibleFrame: screen.visibleFrame,
      fullFrame: screen.frame,
      safeAreaInsets: screen.safeAreaInsets,
      margin: margin
    )
  }

  static func resolvedWidth(requested: CGFloat?, in safeArea: NSRect) -> CGFloat {
    let desired = requested ?? defaultWidth
    let clamped = min(max(desired, minWidth), maxWidth)
    guard safeArea.width > 0 else { return clamped }
    return min(clamped, safeArea.width)
  }

  static func frame(
    for size: NSSize,
    placement: ScreenNotePlacement,
    safeArea: NSRect,
    existingFrames: [NSRect] = [],
    widgetFrame: NSRect? = nil,
    spacing: CGFloat = stackSpacing
  ) -> NSRect {
    guard safeArea.width > 0, safeArea.height > 0 else {
      return NSRect(origin: .zero, size: size)
    }
    let clampedSize = NSSize(
      width: min(ceil(size.width), safeArea.width),
      height: min(ceil(size.height), safeArea.height)
    )

    let baseX: CGFloat
    let baseY: CGFloat

    switch placement {
    case .topLeading:
      baseX = safeArea.minX
      baseY = safeArea.maxY - clampedSize.height
    case .topCenter:
      baseX = safeArea.midX - clampedSize.width / 2
      baseY = safeArea.maxY - clampedSize.height
    case .topTrailing:
      baseX = safeArea.maxX - clampedSize.width
      baseY = safeArea.maxY - clampedSize.height
    case .center:
      baseX = safeArea.midX - clampedSize.width / 2
      baseY = safeArea.midY - clampedSize.height / 2
    case .bottomLeading:
      baseX = safeArea.minX
      baseY = safeArea.minY
    case .bottomCenter:
      baseX = safeArea.midX - clampedSize.width / 2
      baseY = safeArea.minY
    case .bottomTrailing:
      baseX = safeArea.maxX - clampedSize.width
      baseY = safeArea.minY
    case .nearWidget:
      if let wf = widgetFrame, wf.width > 0 {
        baseX = wf.midX - clampedSize.width / 2
        baseY = wf.minY - spacing - clampedSize.height
      } else {
        baseX = safeArea.midX - clampedSize.width / 2
        baseY = safeArea.maxY - WidgetLayout.height - spacing - clampedSize.height
      }
    }

    var x = max(safeArea.minX, min(baseX, safeArea.maxX - clampedSize.width))
    var y = max(safeArea.minY, min(baseY, safeArea.maxY - clampedSize.height))

    // Avoid overlapping a visible widget at top-center or center (on short screens).
    if (placement == .topCenter || placement == .center), let wf = widgetFrame {
      let candidate = NSRect(origin: CGPoint(x: x, y: y), size: clampedSize)
      if candidate.intersects(wf.insetBy(dx: -4, dy: -4)) {
        y = max(safeArea.minY, min(wf.minY - spacing - clampedSize.height, safeArea.maxY - clampedSize.height))
      }
    }

    // Stack away from the anchored edge without overlapping already-placed notes.
    let stepDirection: CGFloat = placement.isBottomAnchored ? 1 : -1
    var rect = NSRect(origin: CGPoint(x: x, y: y), size: clampedSize)
    for _ in 0..<existingFrames.count {
      guard let hit = existingFrames.first(where: { $0.intersects(rect.insetBy(dx: -2, dy: -2)) })
      else { break }
      if stepDirection > 0 {
        y = hit.maxY + spacing
      } else {
        y = hit.minY - spacing - clampedSize.height
      }
      if y < safeArea.minY || y + clampedSize.height > safeArea.maxY {
        // Clamp back inside the safe frame if the column is full.
        y = max(safeArea.minY, min(y, safeArea.maxY - clampedSize.height))
        x = max(safeArea.minX, min(x + (placement == .topTrailing || placement == .bottomTrailing ? -20 : 20), safeArea.maxX - clampedSize.width))
        rect = NSRect(origin: CGPoint(x: x, y: y), size: clampedSize)
        break
      }
      rect = NSRect(origin: CGPoint(x: x, y: y), size: clampedSize)
    }

    rect.origin.x = max(safeArea.minX, min(rect.origin.x, safeArea.maxX - clampedSize.width))
    rect.origin.y = max(safeArea.minY, min(rect.origin.y, safeArea.maxY - clampedSize.height))
    return rect.integral
  }

  static func frame(
    for size: NSSize,
    placement: ScreenNotePlacement,
    on screen: NSScreen,
    existingFrames: [NSRect] = [],
    widgetFrame: NSRect? = nil,
    margin: CGFloat = screenMargin,
    spacing: CGFloat = stackSpacing
  ) -> NSRect {
    frame(
      for: size,
      placement: placement,
      safeArea: safeArea(on: screen, margin: margin),
      existingFrames: existingFrames,
      widgetFrame: widgetFrame,
      spacing: spacing
    )
  }

  // MARK: Public Control API

  @discardableResult
  func show(_ note: ScreenNote, on screen: NSScreen? = nil) -> String {
    let trimmedBody = note.body.trimmingCharacters(in: .whitespacesAndNewlines)
    var normalized = note
    normalized.body = trimmedBody.isEmpty ? note.body : trimmedBody

    dismissTasks[normalized.id]?.cancel()
    dismissTasks[normalized.id] = nil

    if let index = notes.firstIndex(where: { $0.id == normalized.id }) {
      notes[index] = normalized
    } else {
      notes.append(normalized)
      while notes.count > max(1, maxVisibleNotes) {
        let evicted = notes.removeFirst()
        tearDownPanel(id: evicted.id, animated: false)
      }
    }

    if let screen {
      preferredScreens[normalized.id] = screen
    } else if preferredScreens[normalized.id] == nil, let resolved = defaultScreen(for: normalized.placement) {
      preferredScreens[normalized.id] = resolved
    }

    relayout(newNoteID: panels[normalized.id] == nil ? normalized.id : nil)

    if let duration = normalized.dismissAfter, duration > 0 {
      let noteID = normalized.id
      dismissTasks[noteID] = Task { [weak self] in
        try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
        guard !Task.isCancelled else { return }
        self?.dismiss(id: noteID)
      }
    }

    return normalized.id
  }

  @discardableResult
  func show(
    title: String = "",
    body: String,
    placement: ScreenNotePlacement? = nil,
    style: ScreenNoteStyle = .neutral,
    id: String = UUID().uuidString,
    width: CGFloat? = nil,
    dismissAfter: TimeInterval? = nil,
    icon: String? = nil,
    on screen: NSScreen? = nil
  ) -> String {
    let note = ScreenNote(
      id: id,
      title: title,
      body: body,
      placement: placement ?? .topTrailing,
      style: style,
      width: width,
      dismissAfter: dismissAfter,
      icon: icon
    )
    return show(note, on: screen)
  }

  @discardableResult
  func show(
    title: String = "",
    body: String,
    placementName: String?,
    styleName: String? = nil,
    id: String = UUID().uuidString,
    width: CGFloat? = nil,
    dismissAfter: TimeInterval? = nil,
    icon: String? = nil,
    on screen: NSScreen? = nil
  ) -> String {
    let placement =
      ScreenNotePlacement(modelValue: placementName) ?? .topTrailing
    let style = ScreenNoteStyle(modelValue: styleName) ?? .neutral
    return show(
      title: title,
      body: body,
      placement: placement,
      style: style,
      id: id,
      width: width,
      dismissAfter: dismissAfter,
      icon: icon,
      on: screen
    )
  }

  func dismiss(id: String) {
    dismissTasks[id]?.cancel()
    dismissTasks[id] = nil
    preferredScreens[id] = nil
    notes.removeAll { $0.id == id }
    tearDownPanel(id: id, animated: true)
    relayout()
  }

  func dismissAll() {
    for task in dismissTasks.values { task.cancel() }
    dismissTasks.removeAll()
    preferredScreens.removeAll()
    let ids = Array(panels.keys)
    notes.removeAll()
    for id in ids {
      tearDownPanel(id: id, animated: true)
    }
  }

  func panel(for id: String) -> ScreenNotePanel? {
    panels[id]
  }

  func relayout(newNoteID: String? = nil) {
    var placedByScreen: [ObjectIdentifier: [NSRect]] = [:]
    let liveWidgetFrame = resolvedWidgetFrame()

    for note in notes {
      guard let screen = resolvedScreen(for: note) else { continue }
      let area = Self.safeArea(on: screen)
      let noteWidth = Self.resolvedWidth(requested: note.width, in: area)

      let noteID = note.id
      let panel: ScreenNotePanel
      if let existing = panels[noteID] {
        panel = existing
      } else {
        panel = ScreenNotePanel(noteID: noteID, title: note.title) { [weak self] in
          self?.dismiss(id: noteID)
        }
        panels[noteID] = panel
      }
      panel.title = note.title.isEmpty ? "JetDive Note" : note.title

      let card = ScreenNoteCardView(note: note, resolvedWidth: noteWidth) { [weak self] in
        self?.dismiss(id: noteID)
      }
      let host = ScreenNoteHostingView(rootView: card)
      host.sizingOptions = [.intrinsicContentSize]
      panel.contentView = host
      host.layoutSubtreeIfNeeded()
      let rawSize = host.fittingSize
      let size = NSSize(
        width: max(noteWidth, ceil(rawSize.width)),
        height: max(60, ceil(rawSize.height))
      )

      let screenKey = ObjectIdentifier(screen)
      let existing = placedByScreen[screenKey] ?? []
      let widgetOnScreen: NSRect? = {
        guard let wf = liveWidgetFrame, screen.frame.intersects(wf) else { return nil }
        return wf
      }()
      let targetFrame = Self.frame(
        for: size,
        placement: note.placement,
        safeArea: area,
        existingFrames: existing,
        widgetFrame: widgetOnScreen
      )
      placedByScreen[screenKey, default: []].append(targetFrame)

      let isNew = note.id == newNoteID || !panel.isVisible
      let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

      if isNew {
        panel.setFrame(targetFrame, display: true)
        panel.invalidateShadow()
        if reduceMotion {
          panel.alphaValue = 1
          panel.orderFrontRegardless()
        } else {
          panel.alphaValue = 0
          panel.orderFrontRegardless()
          NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
          }
        }
      } else if panel.frame != targetFrame {
        if reduceMotion {
          panel.setFrame(targetFrame, display: true)
          panel.invalidateShadow()
        } else {
          NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(targetFrame, display: true)
          }
          panel.invalidateShadow()
        }
      }
    }
  }

  // MARK: Helpers

  private func resolvedWidgetFrame() -> NSRect? {
    if let provided = widgetFrameProvider?(), provided.width > 0, provided.height > 0 {
      return provided
    }
    return NSApp?.windows.first { window in
      window.isVisible
        && (window.title == "JetDive widget"
          || window.accessibilityIdentifier() == "jetdive.widget.panel")
    }?.frame
  }

  private func defaultScreen(for placement: ScreenNotePlacement) -> NSScreen? {
    if placement == .nearWidget, let wf = resolvedWidgetFrame(),
      let matching = NSScreen.screens.first(where: { $0.frame.intersects(wf) })
    {
      return matching
    }
    if let matching = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) {
      return matching
    }
    return NSScreen.main ?? NSScreen.screens.first
  }

  private func resolvedScreen(for note: ScreenNote) -> NSScreen? {
    if let saved = preferredScreens[note.id], NSScreen.screens.contains(saved) {
      return saved
    }
    let fallback = defaultScreen(for: note.placement)
    if let fallback {
      preferredScreens[note.id] = fallback
    }
    return fallback
  }

  private func tearDownPanel(id: String, animated: Bool) {
    guard let panel = panels.removeValue(forKey: id) else { return }
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    guard animated, !reduceMotion, panel.isVisible else {
      panel.orderOut(nil)
      panel.close()
      return
    }
    NSAnimationContext.runAnimationGroup(
      { context in
        context.duration = 0.12
        context.timingFunction = CAMediaTimingFunction(name: .easeIn)
        panel.animator().alphaValue = 0
      },
      completionHandler: {
        Task { @MainActor in
          panel.orderOut(nil)
          panel.close()
        }
      }
    )
  }
}
