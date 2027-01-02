import AppKit
import SwiftUI

enum WidgetGlassStyle: String, CaseIterable, Identifiable, Codable, Sendable {
  case regular
  case clear

  var id: String { rawValue }

  var title: String {
    switch self {
    case .regular: return "Regular Glass"
    case .clear: return "Clear Glass"
    }
  }
}

enum WidgetPreferences {
  static let glassStyleKey = "widgetGlassStyle"
  static let horizontalCenterKey = "widgetCenterX"
}

enum WidgetLayout {
  static let height: CGFloat = 30
  static let width: CGFloat = 204

  static func frame(for size: NSSize, on screen: NSScreen, centerX: CGFloat?) -> NSRect {
    let area = screen.visibleFrame.insetBy(dx: 10, dy: 10)
    let center = centerX ?? area.midX
    return NSRect(
      x: max(area.minX, min(center - size.width / 2, area.maxX - size.width)),
      y: area.maxY - size.height, width: size.width, height: size.height)
  }
}

// MARK: - Adaptive Palette

private enum WidgetPalette {
  static func ink(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color(hex: 0xF5F2EC) : Color(hex: 0x26231F)
  }

  static func secondary(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color(hex: 0xD1CBC0) : Color(hex: 0x57524A)
  }

  static func divider(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color.white.opacity(0.18) : Color.ink.opacity(0.14)
  }

  static func grip(_ scheme: ColorScheme, hovered: Bool) -> Color {
    if scheme == .dark {
      return Color.white.opacity(hovered ? 0.62 : 0.34)
    }
    return Color.ink.opacity(hovered ? 0.56 : 0.28)
  }

  static func apertureFill(_ scheme: ColorScheme, style: WidgetGlassStyle) -> Color {
    switch (scheme, style) {
    case (.dark, .regular): return Color.white.opacity(0.12)
    case (.dark, .clear): return Color.black.opacity(0.28)
    case (_, .regular): return Color.paper.opacity(0.72)
    case (_, .clear): return Color.paper.opacity(0.54)
    }
  }

  static func controlFill(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color.white.opacity(0.14) : Color.ink.opacity(0.085)
  }

  static func controlHoverFill(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color.white.opacity(0.24) : Color.ink.opacity(0.15)
  }

  static func border(
    _ scheme: ColorScheme, style: WidgetGlassStyle, listening: Bool, warning: Bool, typing: Bool
  ) -> Color {
    if warning { return .orange.opacity(0.55) }
    if typing || listening { return Color.live.opacity(0.48) }
    return (scheme == .dark ? Color.white : Color.ink).opacity(style == .clear ? 0.2 : 0.15)
  }

  static func glassTint(_ scheme: ColorScheme, style: WidgetGlassStyle) -> Color {
    if scheme == .dark { return .black.opacity(style == .clear ? 0.13 : 0.18) }
    return Color.paper.opacity(style == .clear ? 0.10 : 0.24)
  }

  static func fallbackTint(_ scheme: ColorScheme, style: WidgetGlassStyle) -> Color {
    if scheme == .dark { return .black.opacity(style == .clear ? 0.18 : 0.30) }
    return Color.paper.opacity(style == .clear ? 0.27 : 0.44)
  }

  static func accentFill(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color(hex: 0xBDDCCB) : Color.accentInk
  }

  static func accentInk(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? Color(hex: 0x172920) : .white
  }

}

// MARK: - Genuine Liquid Glass (macOS 26+) & Visual Effect Fallback

private struct LegacyVisualEffectSurface: NSViewRepresentable {
  let style: WidgetGlassStyle
  let scheme: ColorScheme

  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.blendingMode = .behindWindow
    view.state = .active
    view.isEmphasized = false
    view.wantsLayer = true
    apply(to: view)
    return view
  }

  func updateNSView(_ view: NSVisualEffectView, context: Context) {
    apply(to: view)
  }

  private func apply(to view: NSVisualEffectView) {
    switch (style, scheme) {
    case (.clear, _):
      view.material = .menu
    case (.regular, .dark):
      view.material = .hudWindow
    case (.regular, _):
      view.material = .popover
    }
    view.layer?.cornerRadius = WidgetLayout.height / 2
    view.layer?.cornerCurve = .continuous
    view.layer?.masksToBounds = true
  }
}

private struct WidgetGlassCapsuleModifier: ViewModifier {
  let style: WidgetGlassStyle
  let scheme: ColorScheme
  let listening: Bool
  let warning: Bool
  let typing: Bool

  func body(content: Content) -> some View {
    let shape = Capsule(style: .continuous)
    let borderColor = WidgetPalette.border(
      scheme, style: style, listening: listening, warning: warning, typing: typing
    )

    if #available(macOS 26.0, *) {
      let glassVariant: Glass = style == .clear ? .clear : .regular
      let tintedGlass = glassVariant
        .tint(WidgetPalette.glassTint(scheme, style: style))
        .interactive()
      GlassEffectContainer(spacing: 6) {
        content
          .glassEffect(tintedGlass, in: shape)
          .overlay(
            shape.strokeBorder(
              LinearGradient(
                colors: [
                  Color.white.opacity(scheme == .dark ? 0.22 : (style == .clear ? 0.45 : 0.36)),
                  borderColor.opacity(listening || warning || typing ? 0.95 : 0.65),
                ],
                startPoint: .top,
                endPoint: .bottom
              ),
              lineWidth: listening || warning || typing ? 1.1 : 0.75
            )
            .allowsHitTesting(false)
          )
      }
    } else {
      content
        .background {
          ZStack {
            LegacyVisualEffectSurface(style: style, scheme: scheme)
            WidgetPalette.fallbackTint(scheme, style: style)
          }
          .clipShape(shape)
        }
        .overlay(
          shape.strokeBorder(
            LinearGradient(
              colors: [
                Color.white.opacity(scheme == .dark ? 0.24 : 0.65),
                borderColor,
              ],
              startPoint: .top,
              endPoint: .bottom
            ),
            lineWidth: listening || warning || typing ? 1.15 : 0.9
          )
          .allowsHitTesting(false)
        )
    }
  }
}

private final class OpenHandCursorRectView: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .openHand)
  }
}

private struct WidgetOpenHandCursor: NSViewRepresentable {
  func makeNSView(context: Context) -> OpenHandCursorRectView { OpenHandCursorRectView() }
  func updateNSView(_ nsView: OpenHandCursorRectView, context: Context) {
    nsView.window?.invalidateCursorRects(for: nsView)
  }
}

// MARK: - Widget Subcomponents

private struct WidgetGripHandle: View {
  let scheme: ColorScheme
  let hovered: Bool

  var body: some View {
    VStack(spacing: 2.5) {
      ForEach(0..<3, id: \.self) { _ in
        HStack(spacing: 2) {
          Circle().frame(width: 2, height: 2)
          Circle().frame(width: 2, height: 2)
        }
      }
    }
    .foregroundStyle(WidgetPalette.grip(scheme, hovered: hovered))
    .frame(width: 8, height: 22)
    .background(WidgetOpenHandCursor())
    .contentShape(Rectangle())
    .accessibilityHidden(true)
  }
}

private struct WidgetActionButton: View {
  let icon: String
  let help: String
  var accessibilityIdentifier: String?
  var accessibilityHint: String?
  var fill: Color
  var hoverFill: Color
  var ink: Color
  var size: CGFloat = 25
  var iconScale: CGFloat = 0.44
  let action: () -> Void

  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Image(systemName: icon)
        .font(.system(size: size * iconScale, weight: .semibold))
        .foregroundStyle(ink)
        .frame(width: size, height: size)
        .background(hovered ? hoverFill : fill, in: Circle())
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .help(help)
    .accessibilityLabel(help)
    .modifier(OptionalAccessibilityHint(hint: accessibilityHint))
    .modifier(OptionalAccessibilityID(identifier: accessibilityIdentifier))
  }
}

private struct OptionalAccessibilityHint: ViewModifier {
  let hint: String?
  func body(content: Content) -> some View {
    if let hint { content.accessibilityHint(hint) } else { content }
  }
}

private struct OptionalAccessibilityID: ViewModifier {
  let identifier: String?
  func body(content: Content) -> some View {
    if let identifier { content.accessibilityIdentifier(identifier) } else { content }
  }
}

private struct WidgetVoiceMeter: View {
  let level: Double
  let color: Color

  var body: some View {
    HStack(spacing: 2) {
      ForEach([7.0, 14.0, 11.0, 6.0], id: \.self) { peak in
        Capsule(style: .continuous)
          .fill(color)
          .frame(width: 2, height: 3 + max(0, min(1, level)) * peak)
      }
    }
    .frame(width: 14, height: 18)
    .animation(.easeOut(duration: 0.08), value: level)
    .accessibilityHidden(true)
  }
}

// MARK: - Compact Notch-Adjacent Floating Widget

struct FloatingView: View {
  @EnvironmentObject var s: Session
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage(WidgetPreferences.glassStyleKey) private var glassStyleRaw =
    WidgetGlassStyle.regular.rawValue

  var onHorizontalDrag: ((CGFloat) -> Void)? = nil
  var onHorizontalDragEnded: (() -> Void)? = nil

  @State private var gripHovered = false
  @State private var previousMouseX: CGFloat?
  @FocusState private var typing: Bool

  private var glassStyle: WidgetGlassStyle {
    WidgetGlassStyle(rawValue: glassStyleRaw) ?? .regular
  }

  private var hasDraft: Bool { !s.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  private var showWarning: Bool { s.bannerWarning && !s.banner.isEmpty }
  private var status: String {
    if s.busy || s.savingVideo {
      return s.queuedCount > 0 ? "Queued: \(s.queuedCount)" : "Working…"
    }
    if showWarning { return "See note" }
    if s.listening { return s.micReady ? "Listening…" : "Connecting…" }
    return "Ask JetDive"
  }

  private var promptColor: Color {
    if showWarning {
      return scheme == .dark ? Color(hex: 0xDF9F5E) : Color(hex: 0x8F561E)
    }
    return WidgetPalette.secondary(scheme)
  }

  private var liveColor: Color {
    scheme == .dark ? Color(hex: 0x6AB092) : Color.live
  }

  private var horizontalDragGesture: some Gesture {
    DragGesture(minimumDistance: 3, coordinateSpace: .global)
      .onChanged { _ in
        let x = NSEvent.mouseLocation.x
        if let previousMouseX {
          onHorizontalDrag?(x - previousMouseX)
        } else {
          NSCursor.closedHand.push()
        }
        previousMouseX = x
      }
      .onEnded { _ in
        finishDrag()
      }
  }

  private func finishDrag() {
    guard previousMouseX != nil else { return }
    previousMouseX = nil
    NSCursor.pop()
    onHorizontalDragEnded?()
  }

  private func hideAction() {
    typing = false
    s.widget = false
  }

  var body: some View {
    HStack(spacing: 4) {
      // Tactile horizontal drag grip.
      WidgetGripHandle(scheme: scheme, hovered: gripHovered || previousMouseX != nil)
        .help("Drag left or right to reposition")
        .onHover { gripHovered = $0 }
        .gesture(horizontalDragGesture)

      // JetDive emblem & options menu.
      Menu {
        Button("Open JetDive") { s.showWindow?(.assistant) }
        Button("Activity") { s.showWindow?(.activity) }
        Button("Settings…") { s.showWindow?(.settings) }
        Divider()
        if s.verification { Button("Verify Antigravity…") { s.showWindow?(.assistant) } }
        Divider()
        Menu("Glass Style") {
          ForEach(WidgetGlassStyle.allCases) { style in
            Button((glassStyle == style ? "✓ " : "") + style.title) {
              glassStyleRaw = style.rawValue
            }
          }
        }
        Button("Center Widget") {
          s.resetPosition?()
        }
        Button("Hide Widget") {
          hideAction()
        }
      } label: {
        Image(systemName: "paperplane.fill")
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .frame(width: 20, height: 20)
      .accessibilityLabel("JetDive options")
      .accessibilityIdentifier("jetdive.widget.options")
      .overlay {
        ZStack {
          Circle()
            .fill(WidgetPalette.apertureFill(scheme, style: glassStyle))
          Circle()
            .strokeBorder(
              s.listening
                ? liveColor.opacity(0.85)
                : WidgetPalette.border(
                  scheme, style: glassStyle, listening: false, warning: false, typing: false),
              lineWidth: s.listening ? 1.25 : 0.75
            )
          Jet().frame(width: 13, height: 13)
        }
        .allowsHitTesting(false)
      }
      .overlay(alignment: .bottomTrailing) {
        if s.state?.share ?? s.shareControls {
          Circle()
            .fill(liveColor)
            .frame(width: 6.5, height: 6.5)
            .overlay(Circle().strokeBorder(Color.white.opacity(0.8), lineWidth: 0.75))
            .allowsHitTesting(false)
        }
      }

      // Slim instrument-panel separator.
      Capsule(style: .continuous)
        .fill(WidgetPalette.divider(scheme))
        .frame(width: 1, height: 14)
        .accessibilityHidden(true)

      TextField(
        "",
        text: $s.draft,
        prompt: Text(verbatim: status).foregroundColor(promptColor)
      )
      .textFieldStyle(.plain)
      .lineLimit(1)
      .font(.system(size: 11.5, weight: .medium))
      .foregroundStyle(WidgetPalette.ink(scheme))
      .focused($typing)
      .accessibilityLabel("Task")
      .help(status)
      .onSubmit {
        if hasDraft {
          typing = false
          s.run()
        }
      }
      .frame(maxWidth: .infinity)

      Group {
        if hasDraft && typing {
          WidgetActionButton(
            icon: "arrow.up", help: "Run task · Return",
            accessibilityIdentifier: "jetdive.widget.run",
            fill: WidgetPalette.accentFill(scheme), hoverFill: WidgetPalette.accentFill(scheme),
            ink: WidgetPalette.accentInk(scheme), size: 18
          ) {
            typing = false
            s.run()
          }
        } else if s.busy || s.savingVideo {
          WidgetActionButton(
            icon: "stop.fill", help: "Stop task",
            accessibilityIdentifier: "jetdive.widget.stop",
            fill: WidgetPalette.controlFill(scheme), hoverFill: WidgetPalette.controlHoverFill(scheme),
            ink: WidgetPalette.ink(scheme), size: 18
          ) { s.run("cancel task") }
        } else {
          Color.clear.accessibilityHidden(true)
        }
      }
      .frame(width: 18, height: 18)

      Button { s.mic() } label: {
        ZStack {
          Circle().fill(s.listening ? liveColor : WidgetPalette.controlFill(scheme))
          Image(systemName: "mic.fill")
            .font(.system(size: 10, weight: .semibold))
            .opacity(s.listening ? 0 : 1)
          WidgetVoiceMeter(level: s.micReady ? s.level : 0, color: .white)
            .opacity(s.listening ? 1 : 0)
        }
        .frame(width: 22, height: 22)
      }
      .buttonStyle(.plain)
      .help(s.listening ? "Stop listening" : "Start listening")
      .accessibilityLabel(s.listening ? "Stop listening" : "Start listening")
      .accessibilityIdentifier("jetdive.widget.mic")
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: s.listening)

      // Hide/minimize control: hides the widget without muting or restarting the voice loop.
      WidgetActionButton(
        icon: "xmark",
        help: s.listening ? "Hide widget · keeps voice running" : "Hide widget",
        accessibilityIdentifier: "jetdive.widget.hide",
        accessibilityHint: "Hides the floating widget without muting or restarting voice.",
        fill: WidgetPalette.controlFill(scheme).opacity(0.72),
        hoverFill: WidgetPalette.controlHoverFill(scheme),
        ink: WidgetPalette.secondary(scheme),
        size: 18,
        iconScale: 0.48,
        action: hideAction
      )
    }
    .padding(.horizontal, 5)
    .frame(width: WidgetLayout.width, height: WidgetLayout.height)
    .background {
      // Pure SwiftUI drag surface behind controls so buttons, menu, and text field keep priority.
      Color.clear
        .contentShape(Capsule(style: .continuous))
        .gesture(horizontalDragGesture)
    }
    .modifier(
      WidgetGlassCapsuleModifier(
        style: glassStyle,
        scheme: scheme,
        listening: s.listening,
        warning: showWarning,
        typing: typing
      )
    )
    .foregroundStyle(WidgetPalette.ink(scheme))
    .onDisappear { finishDrag() }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("JetDive floating widget")
  }
}

struct WidgetReply: View {
  static let width: CGFloat = 188
  let text: String
  let close: () -> Void

  private var textHeight: CGFloat {
    let bounds = (text as NSString).boundingRect(
      with: NSSize(width: Self.width - 42, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium)])
    return max(16, ceil(bounds.height) + 2)
  }

  var body: some View {
    HStack(alignment: .top, spacing: 6) {
      Group {
        if textHeight > 100 {
          ScrollView { response }.frame(height: 100)
        } else {
          response
        }
      }
      Button(action: close) {
        Image(systemName: "xmark")
          .font(.system(size: 9, weight: .semibold))
          .frame(width: 18, height: 18)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(.secondary)
      .accessibilityLabel("Dismiss reply")
    }
    .padding(8)
    .frame(width: Self.width)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.08)))
    .accessibilityElement(children: .contain)
    .accessibilityLabel("JetDive reply")
  }

  private var response: some View {
    Text(verbatim: text)
      .font(.system(size: 11, weight: .medium))
      .textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
  }
}
