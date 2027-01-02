import SwiftUI

extension View {
  func card(_ radius: CGFloat = 16) -> some View {
    background(Color.panel, in: RoundedRectangle(cornerRadius: radius))
      .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Color.line))
  }
}
struct NavItem: View {
  @EnvironmentObject var s: Session
  let page: Page
  @State var hover = false
  var body: some View {
    Button {
      if page == .settings { s.trusted = AXIsProcessTrusted() }
      s.page = page
      if page == .providers { s.scan() }
    } label: {
      HStack(spacing: 11) {
        Image(systemName: page.icon).frame(width: 19)
        Text(page.rawValue).lineLimit(1).minimumScaleFactor(0.88)
        Spacer(minLength: 0)
        if page == .activity && s.busy { ProgressView().controlSize(.small) }
      }.font(.system(size: 14, weight: .medium)).foregroundStyle(
        s.page == page ? Color.accentInk : (hover ? .ink : .dim)
      )
      .padding(.horizontal, 13).frame(height: 41)
      .background(
        s.page == page ? Color.panel : Color.ink.opacity(hover ? 0.045 : 0),
        in: RoundedRectangle(cornerRadius: 11)
      ).contentShape(Rectangle())
    }.buttonStyle(.plain).onHover { hover = $0 }
  }
}
struct Sidebar: View {
  @EnvironmentObject var s: Session
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 10) {
        Jet().frame(width: 33, height: 33)
        Text("JetDive").font(.system(size: 23, weight: .semibold, design: .serif)).tracking(-0.7)
      }.padding(.leading, 10).padding(.bottom, 31)
      ForEach(Page.allCases, id: \.self) { page in NavItem(page: page) }
      Spacer()
      HStack(spacing: 6) {
        Image(systemName: "capsule").foregroundStyle(Color.dim)
        Text("Floating widget").fixedSize().font(.system(size: 12, weight: .medium))
        Spacer(minLength: 0)
        Toggle("", isOn: $s.widget).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(
          .accentInk
        )
        .accessibilityLabel("Floating widget")
      }.padding(.horizontal, 6)
      Divider().padding(.vertical, 11)
      HStack(spacing: 5) {

        Text("Voice").fixedSize().font(.system(size: 12))
        Spacer()
        if s.hotkey {
          ForEach(["⌥", "⇧", "Space"], id: \.self) { t in
            Text(t).fixedSize().font(.system(size: 11, weight: .medium)).padding(.horizontal, 5)
              .frame(height: 21)
              .background(Color.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
          }
        } else {
          Text("Mic only").font(.caption)
        }
      }.foregroundStyle(Color.dim).padding(.horizontal, 6)
    }.padding(.horizontal, 16).padding(.top, 55).padding(.bottom, 28).frame(width: 215).background(
      Color.rail)
  }
}
struct Assistant: View {
  @EnvironmentObject var s: Session
  var body: some View {
    ZStack(alignment: .topTrailing) {
      Airflow().frame(width: 390, height: 185).padding(.top, 13)
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 8) {
          Circle().fill(s.listening ? Color.live : .dim.opacity(0.6)).frame(width: 7, height: 7)
          Text(
            s.listening
              ? (s.micReady ? "Listening" : "Starting microphone")
              : s.busy ? "In progress" : "Ready"
          ).font(.system(size: 13, weight: .medium))
        }.foregroundStyle(Color.dim).padding(.top, 53)
        Text("How can I help?").font(.system(size: 42, weight: .medium, design: .serif)).tracking(
          -1.5
        ).padding(.top, 15)
        HStack(spacing: 8) {
          Button {
            s.mic()
          } label: {
            Label(
              s.listening ? "Stop listening" : "Start listening",
              systemImage: s.listening ? "stop.fill" : "waveform")
          }.buttonStyle(ActionStyle(primary: true))
          if s.hotkey {
            Text("⌥ ⇧ Space").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.dim)
              .padding(.leading, 4)
          }
        }.padding(.top, 15)
        Composer().shadow(color: .ink.opacity(0.055), radius: 10, y: 5).padding(.top, 23)
        if s.busy || s.savingVideo || !s.result.isEmpty {
          Feedback().padding(16).card().padding(.top, 14)
        } else {
          Text("Try a command").font(.system(size: 14, weight: .semibold)).padding(.top, 25)
            .padding(.bottom, 5)
          quick("Open Downloads", "folder", "Open Downloads")
          Divider()
          quick("Search YouTube for northern lights", "play.rectangle", "Search for northern lights on YouTube")
          Divider()
          quick("Leave an on-screen note", "note.text", "Show a note: JetDive is ready.")
        }
        Spacer(minLength: 10)
        HStack {
          Button {
            s.page = .providers
            s.scan()
          } label: {
            HStack(spacing: 7) {
              Image(systemName: s.provider.symbol)
              Text(s.provider.title).fontWeight(.medium)
              Text("·")
              Text(
                s.verification && s.selected == "antigravity"
                  ? "Verify account"
                  : s.checks[s.selected]?.label ?? (s.checking ? "Checking…" : "Providers"))
              Image(systemName: "chevron.down").font(.system(size: 9))
            }
          }
          Spacer()
        }.foregroundStyle(Color.dim).font(.system(size: 12)).buttonStyle(.plain).padding(
          .bottom, 23)
      }.padding(.horizontal, 40)
    }
  }
  func quick(_ title: String, _ icon: String, _ command: String) -> some View {
    Button {
      s.run(command)
    } label: {
      HStack(spacing: 11) {
        Image(systemName: icon).foregroundStyle(Color.stone).frame(width: 21)
        Text(title).font(.system(size: 14))
        Spacer()
        Image(systemName: "arrow.up.right").font(.system(size: 11)).foregroundStyle(Color.dim)
      }.frame(height: 40).contentShape(Rectangle())
    }.buttonStyle(.plain).help(command)
  }
}
struct EventRow: View {
  let item: Entry
  var body: some View {
    HStack(alignment: .top, spacing: 13) {
      Image(systemName: item.icon).font(.system(size: 16)).foregroundStyle(Color.accentInk).frame(
        width: 21)
      VStack(alignment: .leading, spacing: 5) {
        Text(item.title).fontWeight(.semibold)
        Text(verbatim: item.detail).foregroundStyle(Color.dim).textSelection(.enabled).fixedSize(
          horizontal: false, vertical: true)
      }
      Spacer()
      VStack(alignment: .trailing, spacing: 4) {
        Text(item.date, style: .time)
        if let ms = item.ms { Text("\(ms) ms").monospacedDigit() }
      }.font(.caption).foregroundStyle(Color.dim)
    }.padding(15).card(12)
  }
}
struct ProviderRow: View {
  @EnvironmentObject var s: Session
  let p: Provider
  var body: some View {
    let info = s.checks[p.id]
    let verify = p.id == "antigravity" && s.verification
    HStack(spacing: 12) {
      Image(systemName: p.symbol).font(.system(size: 17, weight: .medium)).frame(
        width: 36, height: 36
      )
      .foregroundStyle(s.selected == p.id ? Color.accentInk : .ink)
      .background(Color.ink.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
      VStack(alignment: .leading, spacing: 3) {
        Text(p.title).font(.system(size: 14, weight: .semibold))
        Text(p.cli).foregroundStyle(Color.dim).font(.system(size: 11, design: .monospaced))
      }.help(info?.path ?? p.cli)
      Spacer()
      Text(verify ? "Verify account" : info?.label ?? (s.checking ? "Checking…" : "Unavailable"))
        .foregroundStyle(info?.signed == true ? Color.live : .dim).font(.system(size: 12))
      if let info, info.path != nil {
        Button(verify ? "Open agy" : info.signed == true ? "Sign in again" : "Sign in") {
          do { try info.signIn(verification: verify) } catch {
            s.notice = error.localizedDescription
          }
        }.buttonStyle(ActionStyle(small: true)).help("Open \(info.login) in Terminal")
      } else {
        Button("Get CLI ↗") { NSWorkspace.shared.open(URL(string: p.url)!) }.buttonStyle(
          ActionStyle(small: true))
      }
      if s.selected == p.id {
        Label("Selected", systemImage: "checkmark").font(.system(size: 12, weight: .semibold))
          .foregroundStyle(Color.accentInk).frame(width: 87)
      } else {
        Button("Use") { s.selected = p.id }.buttonStyle(ActionStyle(small: true)).frame(width: 87)
          .disabled(s.busy)
      }
    }.padding(.horizontal, 15).frame(height: 61).card(12)
  }
}
struct Preferences: View {
  @EnvironmentObject var s: Session
  @AppStorage(WidgetPreferences.glassStyleKey) private var glass = WidgetGlassStyle.regular.rawValue
  @AppStorage(Voice.bluetoothMicrophoneKey) private var bluetoothMicrophone = false
  func label(_ title: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(title).font(.system(size: 14, weight: .semibold))
      Text(detail).font(.system(size: 12)).foregroundStyle(Color.dim).fixedSize(
        horizontal: false, vertical: true)
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      if !s.setupComplete {
        VStack(alignment: .leading, spacing: 8) {
          Text("Set up JetDive").font(.title3.weight(.semibold))
          Text("Allow desktop control and voice in macOS. Check access here after installing a new local build.")
            .foregroundStyle(Color.dim).fixedSize(horizontal: false, vertical: true)
          Button("Done") { s.setupComplete = true }.buttonStyle(ActionStyle(primary: true, small: true))
        }.padding(17).frame(maxWidth: .infinity, alignment: .leading).card()
      }
      Text("Access").font(.headline).onAppear { s.refreshAccess() }
      VStack(spacing: 13) {
        HStack {
          label(
            "Accessibility",
            s.trusted
              ? "JetDive can use desktop controls."
              : "Off for this build. Allow JetDive to read controls, click and send messages.")
          Spacer()
          Button(s.trusted ? "Manage" : "Allow access") {
            if !s.trusted && !UserDefaults.standard.bool(forKey: "requestedAccessibility") {
              UserDefaults.standard.set(true, forKey: "requestedAccessibility")
              s.trusted = AXIsProcessTrustedWithOptions(
                [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
            } else {
              NSWorkspace.shared.open(
                URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            }
          }.buttonStyle(ActionStyle(primary: !s.trusted, small: true))
        }
        Divider()
        HStack {
          label(
            "Model control sharing",
            "Allow the selected provider to receive app names, page domains, window titles and visible controls with their positions.")
          Spacer()
          Toggle("Model control sharing", isOn: $s.shareControls).labelsHidden().toggleStyle(.switch)
            .tint(.live)
        }
        Divider()
        HStack {
          label("Screen text",
            s.screenAuthorized
              ? "Include text recognized in the active window. Images stay on this Mac."
              : "Screen Recording is off for this build. Allow it to recognize text missing from app controls.")
          Spacer()
          if s.shareControls && s.shareScreenText && !s.screenAuthorized {
            Button("Allow recording") { s.requestScreenAccess() }
              .buttonStyle(ActionStyle(primary: true, small: true))
          }
          Toggle("Screen text", isOn: Binding(get: { s.shareScreenText }, set: { enabled in
            s.shareScreenText = enabled
            if enabled { s.requestScreenAccess() }
          })).labelsHidden().toggleStyle(.switch).tint(.live).disabled(!s.shareControls)
        }
        Divider()
        HStack {
          label("Voice", "Allow Microphone and Speech Recognition. Stop listening anytime from the widget or by voice.")
          Spacer()
          Button("Set up voice") {
            Task { if let issue = await Voice.requestAccess() { s.notice = issue } }
          }.buttonStyle(ActionStyle(small: true))
        }
        Divider()
        HStack {
          label("Bluetooth microphone", "Use the headset microphone when selected in macOS. Playback quality can drop while it is in use. Changes apply the next time you start listening.")
          Spacer()
          Toggle("Bluetooth microphone", isOn: $bluetoothMicrophone).labelsHidden().toggleStyle(.switch)
            .tint(.live).disabled(s.listening)
        }
        Divider()
        HStack {
          label("Messages", "Allow Apple Messages automation for sends to an exact iMessage address.")
          Spacer()
          Button("Set up Messages") {
            Task {
              do { try await MessageRequest.requestAutomation() }
              catch { s.notice = error.localizedDescription }
            }
          }.buttonStyle(ActionStyle(small: true))
        }
      }.padding(17).card()
      Text("Model").font(.headline)
      HStack(spacing: 12) {
        ProviderMenu()
        TextField(
          "CLI default model",
          text: Binding(get: { s.models[s.selected] ?? "" }, set: { s.models[s.selected] = $0 })
        ).textFieldStyle(.roundedBorder)
        Picker("Effort", selection: $s.effort) {
          ForEach(["low", "medium", "high"], id: \.self) { v in Text(v.capitalized).tag(v) }
        }.frame(width: 133)
      }.padding(16).card().disabled(s.busy)
      Text("Leave the model blank to use the CLI default. Effort applies where supported.").font(
        .caption
      ).foregroundStyle(Color.dim)
      Text("Desktop").font(.headline).padding(.top, 6).onAppear { s.trusted = AXIsProcessTrusted() }
      VStack(spacing: 15) {
        HStack {
          label("Agent cursor", "Show JetDive’s separate cursor as it moves between controls.")
          Spacer()
          Button("Preview") { s.fly?(nil, "JetDive") }.buttonStyle(ActionStyle(small: true))
          Toggle("Cursor", isOn: $s.showArrow).labelsHidden().toggleStyle(.switch).tint(.accentInk)
        }
        Divider()
        HStack {
          label("Floating widget", "Drag the widget left or right below the menu bar.")
          Spacer()
          if #available(macOS 26.0, *) {
            Picker("Glass", selection: $glass) {
              ForEach(WidgetGlassStyle.allCases) { style in Text(style.title).tag(style.rawValue) }
            }.labelsHidden().frame(width: 125)
          }
          Button("Recenter") { s.resetPosition?() }.buttonStyle(ActionStyle(small: true))
        }
      }.padding(18).card()
      label(
        "Privacy",
        "Local shortcuts run on your Mac. Other requests go to the selected CLI. Shared labels and screen text can include private content. Activity is kept in memory until you quit or clear it."
      )
      if !s.hotkey {
        Text("⌥⇧Space is in use by another app. Use the microphone button.").foregroundStyle(
          Color.stone)
      }
    }
  }
}
struct Companion: View {
  @EnvironmentObject var s: Session
  var body: some View {
    HStack(spacing: 0) {
      Sidebar()
      if s.page == .assistant {
        Assistant()
      } else {
        VStack(alignment: .leading, spacing: 17) {
          HStack {
            Text(s.page.rawValue).font(.system(size: 29, weight: .semibold, design: .default))
            Spacer()
            if s.page == .providers {
              Button(s.checking ? "Checking…" : "Refresh") { s.scan() }.buttonStyle(ActionStyle())
                .disabled(s.checking)
            }
            if s.page == .activity && !s.events.isEmpty {
              Button("Clear") { s.events = [] }.buttonStyle(ActionStyle()).disabled(s.busy)
              Button("Export JSON") { s.export() }.buttonStyle(ActionStyle(primary: true))
            }
          }
          if s.page == .providers {
            Text(
              "Sign in through the vendor’s CLI in Terminal, then refresh. Installed means the login hasn’t been verified. In Pi, enter /login. Provider usage limits apply."
            )
            .foregroundStyle(Color.dim).fixedSize(horizontal: false, vertical: true).lineSpacing(3)
          }
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
              switch s.page {
              case .providers: ForEach(Provider.all) { p in ProviderRow(p: p) }
              case .activity:
                if s.events.isEmpty {
                  ContentUnavailableView(
                    "No tasks yet", systemImage: "clock",
                    description: Text("Your actions and timings will appear here.")
                  ).padding(.top, 100)
                } else {
                  ForEach(s.events) { EventRow(item: $0) }
                }
              case .settings: Preferences()
              case .assistant: EmptyView()
              }
            }.padding(.bottom, 18)
          }
        }.padding(.horizontal, 32).padding(.top, 48).frame(
          maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
    }.background(Color.paper).preferredColorScheme(.light).foregroundStyle(Color.ink).tint(
      .accentInk
    )
    .ignoresSafeArea()
    .alert(
      "JetDive",
      isPresented: Binding(get: { !s.notice.isEmpty }, set: { if !$0 { s.notice = "" } })
    ) {
      Button("OK") { s.notice = "" }
    } message: {
      Text(s.notice)
    }
  }
}
