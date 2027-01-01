import SwiftUI

extension Session {
  func toggleScreenText() {
    guard !busy else { return }
    readScreen.toggle()
    if readScreen && !CGPreflightScreenCaptureAccess() && !CGRequestScreenCaptureAccess() {
      readScreen = false
      toast(Access.screen, attention: true)
      result = Access.screen
    }
  }
}

// The panel stays one row tall, including while typing, listening and running.
// Only long confirmations need a separate, explicitly opened review surface.
struct FloatingView: View {
  @EnvironmentObject var s: Session
  @State private var details = false
  @FocusState private var typing: Bool
  private var reviewing: Bool { !s.pending.isEmpty }
  private var hasDraft: Bool { !s.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  private var status: String {
    if s.paused { return s.banner.isEmpty ? "Paused · Resume or update" : s.banner }
    if s.busy { return s.phase }
    if !s.banner.isEmpty { return s.banner }
    if s.savingVideo { return s.videoStatus }
    if s.listening { return s.micReady ? "Listening…" : "Starting microphone…" }
    return "Ask JetDive"
  }
  private var shortReview: Bool {
    !s.pending.contains("\n")
      && (s.pending as NSString).size(withAttributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .medium)
      ]).width < 295
  }

  var body: some View {
    HStack(spacing: 7) {
      Menu {
        Button("Open JetDive") { s.showWindow?(.assistant) }
        Button("Activity") { s.showWindow?(.activity) }
        Button("Settings…") { s.showWindow?(.settings) }
        Divider()
        Toggle("Share controls with " + s.provider.title, isOn: $s.share).disabled(s.busy)
        Menu("Provider") {
          ForEach(Provider.all) { provider in
            Button((s.selected == provider.id ? "✓ " : "") + provider.title) {
              s.selected = provider.id
            }
          }
        }.disabled(s.busy)
        Toggle(
          "Read window text locally",
          isOn: Binding(get: { s.readScreen }, set: { _ in s.toggleScreenText() })
        ).disabled(s.busy)
        if s.share || s.readScreen {
          Text("Sharing includes recognized text when both options are on.")
        }
        if s.verification { Button("Verify Antigravity…") { s.showWindow?(.assistant) } }
      } label: {
        Image(systemName: "paperplane.fill")
      }
      .menuStyle(.borderlessButton).menuIndicator(.hidden)
      .frame(width: 22, height: 26)
      .accessibilityLabel("JetDive options")
      .overlay {
        ZStack {
          Capsule().fill(Color.paper)
          Jet().frame(width: 19, height: 19)
        }.allowsHitTesting(false)
      }
      .overlay(alignment: .bottomTrailing) {
        if s.state?.share ?? s.share {
          Circle().fill(Color.live).frame(width: 6, height: 6).allowsHitTesting(false)
        }
      }
      if reviewing {
        Text(verbatim: s.pending).font(.system(size: 12, weight: .medium)).lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading).help(s.pending)
        Button(shortReview ? "Confirm" : "Review") {
          if shortReview { s.approve(confirmed: true) } else { details = true }
        }.buttonStyle(ActionStyle(primary: true, small: true))
          .popover(isPresented: $details) {
            Feedback().environmentObject(s).padding(14).frame(width: 380)
          }
      } else {
        TextField(
          "", text: $s.draft,
          prompt: Text(verbatim: status).foregroundColor(
            s.bannerWarning && !s.banner.isEmpty ? .stone : .dim)
        )
        .textFieldStyle(.plain).lineLimit(1).font(.system(size: 13, weight: .medium))
        .focused($typing).accessibilityLabel("Task").help(status)
        .onSubmit {
          if hasDraft {
            typing = false
            s.run()
          }
        }
        .frame(maxWidth: .infinity)
        if s.listening {
          HStack(spacing: 2) {
            ForEach([8, 16, 11], id: \.self) { height in
              Capsule().fill(Color.live).frame(width: 2, height: 3 + s.level * CGFloat(height))
            }
          }.frame(width: 12)
        }
        Mic(size: 26)
        if hasDraft {
          CircleButton(
            icon: "arrow.up", help: "Run task · Return", color: .accentInk, ink: .white, size: 26
          ) {
            typing = false
            s.run()
          }
        } else if s.busy {
          CircleButton(
            icon: s.paused ? "play.fill" : "pause.fill", help: s.paused ? "Resume" : "Pause",
            size: 26
          ) {
            if s.paused { s.resume() } else { s.pause() }
          }
        }
      }
      if s.busy || s.savingVideo {
        CircleButton(icon: "stop.fill", help: "Stop · Esc", color: .ink, ink: .white, size: 26) {
          s.stop()
        }
      }
    }
    .padding(.leading, 11).padding(.trailing, 6)
    .frame(width: reviewing ? 466 : s.busy || !s.banner.isEmpty || hasDraft ? 346 : 270, height: 38)
    .background(Color.paper, in: Capsule())
    .background(Color.paper.opacity(0.9), in: Capsule())
    .overlay(Capsule().strokeBorder(typing ? Color.stone.opacity(0.55) : Color.line))
    .preferredColorScheme(.light).foregroundStyle(Color.ink)
    .onChange(of: s.pending) { _, _ in details = false }
  }
}
