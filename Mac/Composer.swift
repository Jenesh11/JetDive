import SwiftUI

struct ActionStyle: ButtonStyle {
  var primary = false
  var small = false
  @State private var hover = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: small ? 12 : 13, weight: .semibold))
      .padding(.horizontal, small ? 10 : 14).frame(height: small ? 28 : 34)
      .foregroundStyle(primary ? Color.white : .ink)
      .background(
        primary ? Color.accentInk : Color.ink.opacity(hover ? 0.10 : 0.055),
        in: RoundedRectangle(cornerRadius: 9)
      )
      .brightness(configuration.isPressed ? -0.12 : (hover ? 0.045 : 0))
      .onHover { hover = $0 }
  }
}
struct CircleButton: View {
  var icon: String, help: String
  var color: Color = Color.ink.opacity(0.09), ink: Color = .ink, size: CGFloat = 32
  let action: () -> Void
  @State var over = false
  var body: some View {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: size * 0.43, weight: .semibold)).foregroundStyle(
        ink
      )
      .frame(width: size, height: size).background(color, in: Circle()).brightness(over ? 0.1 : 0)
    }.buttonStyle(.plain).onHover { over = $0 }.help(help).accessibilityLabel(help)
  }
}
struct Mic: View {
  @EnvironmentObject var s: Session
  var size: CGFloat = 34
  var body: some View {
    CircleButton(
      icon: s.listening ? "waveform" : "mic.fill",
      help: s.listening ? "Stop listening" : "Speak · ⌥⇧Space",
      color: s.listening ? .live : Color.ink.opacity(0.09), ink: s.listening ? .white : .ink,
      size: size
    ) { s.mic() }
  }
}
struct ProviderMenu: View {
  @EnvironmentObject var s: Session
  var body: some View {
    Menu {
      ForEach(Provider.all) { p in
        Button {
          s.selected = p.id
        } label: {
          Label(p.title, systemImage: p.id == s.selected ? "checkmark" : p.symbol)
        }
      }
      Divider()
      Button("Manage providers…") { s.showWindow?(.providers) }
    } label: {
      HStack(spacing: 6) {
        Circle().fill(s.checks[s.selected]?.signed == true ? Color.live : .stone).frame(
          width: 6, height: 6)
        Text(s.provider.title).lineLimit(1)
        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
      }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 9).frame(height: 28)
        .background(Color.ink.opacity(0.065), in: Capsule())
    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(s.busy)
  }
}
struct Composer: View {
  @EnvironmentObject var s: Session
  var compact = false
  @FocusState private var focus: Bool
  var body: some View {
    VStack(alignment: .leading, spacing: compact ? 8 : 15) {
      if s.listening {
        HStack(spacing: 9) {
          HStack(spacing: 3) {
            ForEach(0..<9, id: \.self) { i in
              Capsule().fill(Color.live).frame(
                width: 3, height: 4 + s.level * Double([9, 21, 12, 24, 16, 11, 23, 19, 9][i]))
            }
          }.frame(height: 28).animation(.easeOut(duration: 0.07), value: s.level)
          Text(s.voiceStatus.isEmpty ? "Listening" : s.voiceStatus)
          .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.accentInk)
          Spacer()
          Button("Stop listening") { s.endVoice() }.buttonStyle(.plain).font(.caption)
            .foregroundStyle(
              Color.dim)
        }
      }
      TextField(
        "", text: $s.draft,
        prompt: Text(
          s.listening
            ? "Listening…" : (s.busy || s.savingVideo ? "Queue a command…" : "Ask JetDive to do something…")
        ).foregroundColor(.dim), axis: .vertical
      )
      .textFieldStyle(.plain).font(.system(size: compact ? 15 : 18))
      .lineLimit(1...(compact ? 2 : 3)).focused($focus)
      .onKeyPress(.return) {
        if NSEvent.modifierFlags.contains(.shift) { return .ignored }
        s.run()
        return .handled
      }
      .accessibilityLabel("Task")
      .frame(minHeight: compact ? 26 : 38, alignment: .topLeading)
      HStack(spacing: compact ? 8 : 12) {
        ProviderMenu()
        Spacer(minLength: 0)
        Mic(size: compact ? 30 : 36)
        if s.busy {
          CircleButton(
            icon: "stop.fill", help: "Stop · Esc", color: .red.opacity(0.8), size: compact ? 30 : 36
          ) { s.stop() }
        }
        CircleButton(
          icon: "arrow.up",
          help: s.busy || s.savingVideo ? "Queue command" : "Run command · Return",
          color: .accentInk, ink: .white, size: compact ? 30 : 36
        ) { s.run() }
        .disabled(s.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }.padding(compact ? 12 : 19)
      .background(Color.panel, in: RoundedRectangle(cornerRadius: compact ? 15 : 20))
      .overlay(
        RoundedRectangle(cornerRadius: compact ? 15 : 20).strokeBorder(
          focus ? Color.stone.opacity(0.48) : Color.line)
      )
      .onAppear { if compact { DispatchQueue.main.async { focus = true } } }
  }
}
struct Feedback: View {
  @EnvironmentObject var s: Session
  var compact = false
  var body: some View {
    if s.busy || s.savingVideo {
      HStack(spacing: 9) {
        ProgressView().controlSize(.small)
        Text(s.busy ? s.phase : s.videoStatus).lineLimit(1)
        Spacer()
        if s.queuedCount > 0 {
          Text("\(s.queuedCount) queued").foregroundStyle(Color.dim).font(.caption)
        }
        Button("Stop") { s.run("cancel task") }.buttonStyle(ActionStyle(small: true))
      }.frame(height: 26)
    } else if s.verification && !s.result.isEmpty {
      VStack(alignment: .leading, spacing: 9) {
        HStack {
          Label("Verify Antigravity", systemImage: "person.badge.shield.checkmark").foregroundStyle(
            Color.accentInk
          ).font(.headline)
          Spacer()
          Button {
            s.result = ""
          } label: {
            Image(systemName: "xmark")
          }.buttonStyle(.plain)
        }
        Text(s.result).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        HStack {
          Button("Open agy ↗") { s.verifyAccount() }.buttonStyle(
            ActionStyle(primary: true, small: true))
          Button("Retry") {
            s.selected = "antigravity"
            s.run(s.retryGoal)
          }.buttonStyle(ActionStyle(small: true))
        }
      }
    } else if !s.result.isEmpty {
      HStack(alignment: .top, spacing: 10) {
        Jet().frame(width: 19, height: 19)
        ScrollView {
          Text(verbatim: s.result).textSelection(.enabled).lineSpacing(3).frame(
            maxWidth: .infinity, alignment: .leading
          ).fixedSize(horizontal: false, vertical: true)
        }.frame(maxHeight: compact ? 76 : 112)
        Button {
          s.result = ""
        } label: {
          Image(systemName: "xmark")
        }.buttonStyle(.plain).foregroundStyle(Color.dim)
      }
    }
  }
}
