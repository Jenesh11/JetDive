import AppKit
import SwiftUI

enum Page: String, CaseIterable {
  case assistant = "Assistant"
  case videos = "Video downloads"
  case editing = "DaVinci Resolve"
  case activity = "Activity"
  case providers = "Providers"
  case settings = "Settings"
  var icon: String {
    switch self {
    case .assistant: return "paperplane.fill"
    case .videos: return "arrow.down.circle"
    case .editing: return "film"
    case .activity: return "clock.arrow.circlepath"
    case .providers: return "square.stack.3d.up"
    case .settings: return "slider.horizontal.3"
    }
  }
}
struct Entry: Identifiable, Encodable {
  let id = UUID(), date = Date()
  var title: String, detail: String, icon: String
  var ms: Int?
  enum CodingKeys: String, CodingKey { case title, detail, icon, ms, date }
  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(date, forKey: .date)
    try c.encode(title, forKey: .title)
    try c.encode(detail, forKey: .detail)
    try c.encodeIfPresent(ms, forKey: .ms)
  }
}
@MainActor final class Session: ObservableObject {
  @Published var page = Page.assistant
  @Published var videoLink = ""
  @Published var videoStatus = ""
  @Published var savingVideo = false
  @Published var savedVideos = [URL]()
  var videoJob: Task<Void, Never>?
  @Published var draft = ""
  @Published var result = ""
  @Published var verification = false
  var retryGoal = ""
  func verifyAccount() {
    do {
      guard let info = checks["antigravity"] else { throw Issue("Refresh Providers first.") }
      try info.signIn(verification: true)
    } catch { result = error.localizedDescription }
  }
  @Published var phase = ""
  @Published var pending = ""
  @Published var notice = ""
  @Published var listening = false
  @Published var busy = false
  @Published var share = false
  @Published var readScreen = false
  @Published var paused = false
  @Published var protectedReview = false
  @Published var banner = ""
  var bannerWarning = false
  var bannerJob: Task<Void, Never>?
  @Published var state: TaskState?
  var clearPointer: (() -> Void)?
  var trackInput: ((Bool) -> Void)?
  var approval: CheckedContinuation<Bool, Never>?
  var lastAnswer = ""
  var lastProvider = ""
  @Published var checks = [String: Installation]()
  @Published var checking = false
  @Published var events = [Entry]()
  @Published var trusted = false
  @Published var hotkey = true
  @Published var selected = UserDefaults.standard.string(forKey: "provider") ?? "codex" {
    didSet {
      if oldValue != selected {
        // Consent and prior conversation belong to the selected provider.
        if busy { stopTask() }
        clearStandby()
        primed?.close()
        primed = nil
        share = false
        readScreen = false
        previousGoal = ""
        lastAnswer = ""
      }
      UserDefaults.standard.set(selected, forKey: "provider")
    }
  }
  @Published var models =
    UserDefaults.standard.dictionary(forKey: "models") as? [String: String] ?? [:]
  {
    didSet { UserDefaults.standard.set(models, forKey: "models") }
  }
  @Published var effort = UserDefaults.standard.string(forKey: "effort") ?? "low" {
    didSet { UserDefaults.standard.set(effort, forKey: "effort") }
  }
  @Published var widget = UserDefaults.standard.object(forKey: "widget") as? Bool ?? true {
    didSet {
      UserDefaults.standard.set(widget, forKey: "widget")
      refreshWidget?()
    }
  }
  @Published var showArrow = UserDefaults.standard.object(forKey: "arrow") as? Bool ?? true {
    didSet { UserDefaults.standard.set(showArrow, forKey: "arrow") }
  }
  var provider: Provider { Provider.all.first { $0.id == selected } ?? Provider.all[0] }
  var showWindow: ((Page) -> Void)?, refreshWidget: (() -> Void)?, resetPosition: (() -> Void)?
  var fly: ((CGPoint?, String) -> Void)?, watchEscape: ((Bool) -> Void)?
  var previous: NSRunningApplication?
  var target: NSRunningApplication? {
    let front = NSWorkspace.shared.frontmostApplication
    let candidate = front?.processIdentifier == getpid() ? previous : front
    return candidate?.isTerminated == false ? candidate : nil
  }
  private var job: Task<Void, Never>?, client: PipeClient?
  private var generation = UUID()
  private var clientID = ""
  let voice = Voice()
  private var started = Date()
  func log(_ title: String, _ detail: String, _ icon: String = "circle.fill", since: Date? = nil) {
    events.insert(
      Entry(
        title: title, detail: detail, icon: icon,
        ms: since.map { Int(Date().timeIntervalSince($0) * 1000) }), at: 0)
    if events.count > 250 { events.removeLast() }
  }
  func export() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "JetDive Activity.json"
    panel.allowedContentTypes = [.json]
    if panel.runModal() == .OK, let url = panel.url {
      do {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(events.reversed().map { $0 }).write(to: url, options: .atomic)
      } catch { notice = error.localizedDescription }
    }
  }
  func scan() {
    guard !checking else { return }
    clearStandby()
    checking = true
    Task {
      await withTaskGroup(of: (String, Installation?).self) { group in
        for p in Provider.all { group.addTask { (p.id, await PipeClient.probe(p)) } }
        for await (key, value) in group { checks[key] = value }
      }
      checking = false
    }
  }
  @Published var continuous =
    UserDefaults.standard.object(forKey: "continuousVoice") as? Bool ?? false
  {
    didSet { UserDefaults.standard.set(continuous, forKey: "continuousVoice") }
  }
  @Published var alwaysAllow = UserDefaults.standard.object(forKey: "alwaysAllow") as? Bool ?? false
  {
    didSet {
      UserDefaults.standard.set(alwaysAllow, forKey: "alwaysAllow")
      if alwaysAllow && !protectedReview && !pending.isEmpty { approve() }
    }
  }
  private(set) var site = Desktop.Site.other
  private var previousGoal = ""
  #if TESTING
    func meterFixture() { lastSound = Date() }
    var simulate: ((Step) -> Void)?
  #endif
  @Published var autoRun = UserDefaults.standard.object(forKey: "autoRun") as? Bool ?? false {
    didSet { UserDefaults.standard.set(autoRun, forKey: "autoRun") }
  }
  @Published var level: Double = 0
  @Published var micReady = false
  private var lastSound = Date.distantPast, lastWords = Date.distantPast
  private var speechWords = "", speechPrefix = ""
  private var speechTimer: Task<Void, Never>?
  // A fresh ACP session is requested for every new goal, even on a warm process.
  private var standby: PipeClient?
  private var standbyTimeout: Task<Void, Never>?
  func clearStandby() {
    standbyTimeout?.cancel()
    standbyTimeout = nil
    standby?.close()
    standby = nil
  }
  private func park(_ pipe: PipeClient) {
    clearStandby()
    standby = pipe
    standbyTimeout = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 120_000_000_000)
      if !Task.isCancelled { self?.clearStandby() }
    }
  }
  private var primed: PipeClient?
  private var primedID = ""
  private var sessionID = UUID()
  func mic() {
    if listening {
      endVoice()
      return
    }
    if !widget { showWindow?(.assistant) }
    if !busy {
      result = ""
      verification = false
    }
    speechPrefix = draft.isEmpty ? "" : draft + " "
    speechWords = ""
    micReady = false
    listening = true
    watchEscape?(true)
    let id = UUID()
    sessionID = id
    Task { [self] in
      guard listening, sessionID == id else { return }
      await voice.start { [weak self] text, final in
        self?.transcript(text, final: final)
      } meter: { [weak self] value in
        guard let self, self.listening else { return }
        level = value
        if value > 0.2 { lastSound = Date() }
      } fail: { [weak self] error in
        guard let self else { return }
        endVoice()
        result = error
        toast(error, attention: true)
        if busy || !widget {
          notice = error
          showWindow?(.assistant)
        }
      }
      guard listening, sessionID == id else { return }
      micReady = true
      lastSound = Date()
      lastWords = Date()
      speechTimer = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(nanoseconds: 70_000_000)
          guard !Task.isCancelled, let self, self.sessionID == id, self.listening else { return }
          self.speechTick()
        }
      }
    }
  }
  func transcript(_ text: String, final: Bool) {
    guard listening else { return }
    if !text.isEmpty && speechWords != text {
      if busy && pending.isEmpty { takeOver() }
      speechWords = text
      draft = speechPrefix + text
      lastWords = Date()
      // Connect while the user is speaking. Only the final transcript goes to the model.
      if standby == nil, primed == nil, autoRun, !busy, selected == "antigravity",
        checks[selected]?.signed == true,
        text.split(separator: " ").count >= 3, Desktop.route(draft) == nil,
        let pipe = try? PipeClient()
      {
        primed = pipe
        primedID = selected
        Task { _ = try? await pipe.send(["warm": "antigravity"]) }
      }
    }
    if final { submitSpeech() }
  }
  func speechTick() {
    guard listening, micReady else { return }
    let stable = Date().timeIntervalSince(lastWords)
    if !continuous && stable > 20 {
      endVoice()
      if speechWords.isEmpty {
        result = "No speech detected. Check your microphone input and try again."
      }
      return
    }
    guard autoRun, !speechWords.isEmpty, stable > 0.24, let delay = Desktop.speechDelay(draft)
    else { return }
    if Date().timeIntervalSince(lastSound) >= delay || stable > max(1.5, delay * 2) {
      submitSpeech()
    }
  }
  func submitSpeech() {
    guard listening else { return }
    let final = Desktop.corrected(draft)
    let command = Desktop.normalize(speechWords).lowercased()
    if ["stop", "stop listening", "mute microphone", "turn off the mic", "end session"].contains(
      command)
    {
      draft = ""
      stop()
      return
    }
    if busy && (["pause", "pause task"].contains(command)
      || (autoRun && ["resume", "resume task", "continue"].contains(command))) {
      if command.hasPrefix("pause") { pause() } else { resume() }
      speechWords = ""
      speechPrefix = ""
      draft = ""
      voice.nextPhrase()
      return
    }
    if !autoRun {
      endVoice()
      return
    }
    if !continuous && (speechWords.isEmpty || Desktop.speechDelay(final) == nil) {
      endVoice()
      return
    }
    let keepListening = continuous
    if keepListening {
      speechWords = ""
      speechPrefix = ""
      lastWords = Date()
      lastSound = Date()
      voice.nextPhrase()
    } else {
      endVoice()
    }
    draft = ""
    if ["cancel", "never mind", "scratch that", "cancel task"].contains(command) {
      if !busy { cancelVideo() }
      stopTask()
      return
    }
    guard !command.isEmpty, Desktop.speechDelay(final) != nil else { return }
    if !pending.isEmpty {
      toast("Review the pending action on screen or cancel it.", attention: true)
      return
    }
    run(final)
  }
  func endVoice() {
    sessionID = UUID()
    speechTimer?.cancel()
    speechTimer = nil
    primed?.close()
    primed = nil
    voice.stop()
    listening = false
    micReady = false
    level = 0
    watchEscape?(busy || savingVideo)
  }

  func stop() {
    cancelVideo()
    stopTask()
    endVoice()
  }
  func cancelRun() {
    trackInput?(false)
    clearPointer?()
    bannerJob?.cancel()
    banner = ""
    pending = ""
    protectedReview = false
    generation = UUID()
    job?.cancel()
    job = nil
    approval?.resume(returning: false)
    approval = nil
    client?.close()
    client = nil
  }
  private func stopTask() {
    cancelRun()
    state = nil
    paused = false
    if busy {
      log("Stopped", phase, "stop.circle")
      result = "Stopped."
    }
    busy = false
    pending = ""
    phase = ""
    watchEscape?(listening || savingVideo)
  }
  func approve(confirmed: Bool = false) {
    guard !protectedReview || confirmed else { return }
    protectedReview = false
    let response = approval
    approval = nil
    pending = ""
    response?.resume(returning: true)
  }
  func finish(_ text: String, error: Bool = false, verified: Bool = true) {
    trackInput?(false)
    paused = false
    state = nil
    toast(text, attention: error || !verified)
    if error { clearPointer?() }
    result = text
    phase = ""
    pending = ""
    busy = false
    watchEscape?(listening || savingVideo)
    if !error, let pipe = client, selected == "antigravity", clientID == selected {
      park(pipe)
    } else {
      client?.close()
    }
    client = nil
    job = nil
    log(
      error ? "Needs attention" : verified ? "Completed" : "Dispatched", text,
      error ? "exclamationmark.circle" : verified ? "checkmark.circle" : "paperplane.circle",
      since: started)
    if listening && !error && clientID != "" && events.dropFirst().first?.icon == "cursorarrow" {
      let token = generation
      Task { [weak self] in
        try? await Task.sleep(nanoseconds: 2_400_000_000)
        if let self, self.listening, self.generation == token, self.result == text {
          self.result = ""
        }
      }
    }
    if !widget && !NSApp.isActive { showWindow?(.assistant) }
  }
  func run(_ supplied: String? = nil, resuming: Bool = false) {
    let goal = (supplied ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !goal.isEmpty else { return }
    let normalized = Desktop.normalize(goal).lowercased()
    if busy && !resuming {
      if ["pause", "pause task"].contains(normalized) {
        draft = ""
        pause()
        return
      }
      if ["resume", "resume task", "continue"].contains(normalized) {
        draft = ""
        resume()
        return
      }
      if ["stop", "cancel", "cancel task"].contains(normalized) {
        draft = ""
        stopTask()
        return
      }
    }
    let message = MessageRequest.parse(goal)
    let timeline = ResolveTimeline.parse(Desktop.normalize(goal))
    let chain = ResolveTimeline.chain(Desktop.normalize(goal))
    let movie = MovieExport.parse(goal)
    let sequence = timeline == nil && message == nil && movie == nil ? LocalFlow.parse(goal) : nil
    let route =
      chain?.0
      ?? (timeline == nil && sequence == nil && message == nil && movie == nil
        ? Desktop.route(goal, site: site, resolveActive: ResolveEdit.isResolve(target)) : nil)
    if let route, ["video", "popular", "cancelVideo"].contains(route.action) {
      #if TESTING
        if let simulate {
          draft = ""
          simulate(route)
          return
        }
      #endif
      if busy { stopTask() }
      draft = ""
      share = false
      readScreen = false
      verification = false
      if route.action == "cancelVideo" {
        cancelVideo()
      } else {
        startVideo(route.value, popular: route.action == "popular", cuts: chain?.1)
      }
      return
    }
    let direct =
      timeline != nil || sequence != nil || route != nil || message != nil || movie != nil
    if busy && !resuming && (direct || state?.direct != nil) { stopTask() }
    let update = busy
    state?.interrupt()
    var checkpoint = state ?? TaskState(goal: goal, share: share, screen: readScreen)
    if direct { checkpoint.direct = goal }
    if update && !resuming {
      checkpoint.correct(goal)
      checkpoint.share = checkpoint.share || share
      checkpoint.screen = checkpoint.screen || readScreen
    }
    let task = checkpoint.goal
    let local = sequence ?? route.map { [$0] }
    let prior =
      !update && selected == lastProvider && !previousGoal.isEmpty && !lastAnswer.isEmpty
      ? String(previousGoal.prefix(500)) + "\n" + String(lastAnswer.prefix(800)) : ""
    previousGoal = goal
    lastProvider = selected
    lastAnswer = ""
    var prepared: PipeClient?
    if !direct, selected == "antigravity" {
      if let cached = standby {
        standbyTimeout?.cancel()
        standbyTimeout = nil
        standby = nil
        prepared = cached
      } else if primedID == selected {
        prepared = primed
        primed = nil
      }
    }
    if update { cancelRun() } else { stopTask() }
    paused = false
    state = checkpoint
    if !continuous || !autoRun {
      endVoice()
    } else if listening && !speechWords.isEmpty {
      speechWords = ""
      speechPrefix = ""
      voice.nextPhrase()
    }
    primed?.close()
    primed = nil
    client = prepared
    draft = ""
    result = ""
    verification = false
    busy = true
    watchEscape?(true)
    phase = "Starting"
    started = Date()
    log(update ? "Updated task" : "New task", task, "paperplane")
    let token = generation
    let active = provider
    let initialTarget = target
    clientID = active.id
    let model = (models[active.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    share = false
    readScreen = false
    trackInput?(timeline == nil && movie == nil && message == nil)
    job = Task {
      do {
        try Task.checkCancellation()
        if resuming, let interrupted = checkpoint.history.last,
          interrupted.hasPrefix("Interrupted after dispatch"),
          local != nil || movie != nil || message != nil
        {
          throw Issue("An action may already have run. Check the result before issuing it again.")
        }
        if let message {
          guard message.send else {
            finish(message.draft)
            return
          }
          guard message.address != nil else {
            finish(
              message.draft + "\nProvide an exact iMessage email or +country-code number to send.",
              error: true)
            return
          }
          try await review(message.review, protected: true)
          phase = "Checking Messages"
          let receipt = try await message.submit()
          try Task.checkCancellation()
          finish(receipt, verified: false)
          return
        }
        if let timeline {
          if let ready = checkpoint.resolveImport {
            try await importCuts(
              ready.file, render: timeline.render, resumeExport: timeline.resumeExport)
          } else if timeline.resumeExport {
            try await importCuts(ResolveTimeline.latestTimeline(), render: true, resumeExport: true)
          } else {
            let source = savedVideos.first ?? ResolveTimeline.recentDownload()
            phase =
              timeline.ranges.isEmpty ? "Comparing shots locally" : "Building Resolve timeline"
            let file = try await timeline.write(last: source)
            try Task.checkCancellation()
            log("Verified timeline file", file.path, "film")
            try await importCuts(file, render: timeline.render)
          }
          return
        }
        if let movie {
          phase = "Exporting MP4"
          let file = try await movie.save(last: savedVideos.first)
          try Task.checkCancellation()
          savedVideos.insert(file, at: 0)
          finish("Verified MP4 saved at " + file.path)
          return
        }
        if let local {
          try await runLocal(local, initial: initialTarget)
          return
        }
        if checks[active.id]?.path == nil || checks[active.id]?.signed == false {
          checks[active.id] = await PipeClient.probe(active)
        }
        try Task.checkCancellation()
        guard let installation = checks[active.id], installation.path != nil,
          installation.signed != false
        else {
          showWindow?(.providers)
          throw Issue("Connect \(active.title) in Providers, or try a local command.")
        }
        let pipe = try prepared ?? PipeClient()
        client = pipe
        try await plan(pipe, goal: task, prior: prior, provider: active, model: model)
      } catch {
        guard generation == token, !Task.isCancelled else { return }
        if error is VerificationNeeded, active.id == "antigravity" {
          verification = true
          retryGoal = task
          finish(
            "Google needs to verify this Antigravity account. Open agy, send “hello” and follow Google’s prompt. Then retry.",
            error: true)
          if !widget { showWindow?(.assistant) }
          return
        }
        finish(error.localizedDescription, error: true)
        if page != .assistant && page != .editing && !listening { notice = result }
      }
    }
  }
  static func privateApp(_ app: NSRunningApplication?) -> Bool {
    guard let id = app?.bundleIdentifier?.lowercased() else { return true }
    return [
      "password", "keychain", "1password", "bitwarden", "terminal", "iterm", "warp-terminal",
      "jetdive", "systempreferences", "securityagent", "authorizationhost", "scripteditor",
      "automator",
    ].contains(where: id.contains)
  }
  func describe(_ step: Step, app: NSRunningApplication?, control: Control?, consent: Bool) throws
    -> String
  {
    switch step.action {
    case "open":
      guard Destination.resolve(step.value) != nil else {
        throw Issue("I couldn’t find \(step.value) on this Mac.")
      }
      return "Open \(step.value)"
    case "youtube": return "Search YouTube for “\(step.value)”"
    case "search": return "Search Google for “\(step.value)”"
    default:
      guard !Self.privateApp(app), let name = app?.localizedName else {
        throw Issue("Switch to a supported app and try again.")
      }
      guard AXIsProcessTrusted() else {
        throw Issue(Access.accessibility)
      }
      if ["press", "point"].contains(step.action), control == nil {
        throw Issue("That control wasn’t in the latest observation.")
      }
      if step.action == "wait", !consent {
        throw Issue("Waiting for text requires Share controls.")
      }
      let value = ["press", "point"].contains(step.action) ? control!.label : step.value
      return "\(name) · \(step.action.capitalized) “\(value)”"
    }
  }
  private func remember(_ step: Step) {
    switch step.action {
    case "open": site = .opened(step.value)
    case "search": site = .google
    case "youtube": site = .youtube
    default: break
    }
  }
  func perform(
    _ step: Step, app: NSRunningApplication?, controls: [Control],
    expectedFocus: AXUIElement? = nil, summary: String? = nil
  ) async throws -> String {
    try Task.checkCancellation()
    phase = step.action.capitalized
    let start = Date()
    #if TESTING
      if let simulate {
        simulate(step)
        remember(step)
        return "Simulated " + step.value
      }
    #endif
    if step.action == "reveal" {
      let url =
        step.value.lowercased() == "last video"
        ? savedVideos.first : URL(fileURLWithPath: (step.value as NSString).expandingTildeInPath)
      guard let url else { throw Issue("No video saved in this session.") }
      do { _ = try FileManager.default.attributesOfItem(atPath: url.path) } catch {
        throw Access.fileError(error, at: url)
      }
      try Task.checkCancellation()
      NSWorkspace.shared.activateFileViewerSelecting([url])
      return "Found " + url.path + ". Requested selection in Finder."
    }
    if step.action == "resolve", let edit = ResolveEdit(rawValue: step.value) {
      state?.inFlight = edit.title
      try await edit.apply(to: app)
      let message = "Sent “" + edit.title + "” to DaVinci Resolve. Check the timeline."
      log("Resolve", message, "film", since: start)
      return message
    }
    if ["open", "search", "youtube"].contains(step.action) {
      guard
        let dest = step.action != "open"
          ? Desktop.search(step.value, video: step.action == "youtube")
          : Destination.resolve(step.value)
      else { throw Issue("Destination unavailable.") }
      if showArrow { fly?(nil, step.action == "open" ? "Open" : "Search") }
      state?.inFlight = summary ?? (step.action + " " + step.value)
      try await dest.launch()
      try Task.checkCancellation()
      remember(step)
      let status: String
      switch dest {
      case .app: status = "Opened " + step.value + "."
      case .link(let url):
        status =
          url.isFileURL ? "Asked Finder to open " + url.path : "Sent to the browser · " + step.value
      }
      log(phase, status, "cursorarrow", since: start)
      return status
    } else {
      guard let app, !app.isTerminated, !Self.privateApp(app),
        target?.processIdentifier == app.processIdentifier
      else { throw Issue("The target app changed. Nothing was sent.") }
      let pid = app.processIdentifier
      guard AXIsProcessTrusted() else { throw Issue(Access.accessibility) }
      if !app.isActive {
        app.activate(options: [])
        try await Task.sleep(nanoseconds: 220_000_000)
      }
      guard app.isActive else {
        throw Issue("Bring \(app.localizedName ?? "the target") to the front and retry.")
      }
      if step.action == "wait" {
        let initialField = Control.focus(pid)
        let selection = initialField.flatMap(Control.selection)
        var number: String?
        for _ in 0..<30 {
          try Task.checkCancellation()
          guard app.isActive else {
            pause()
            throw CancellationError()
          }
          let observed = try await self.controls(app, screen: state?.screen == true)
          guard app.isActive else {
            pause()
            throw CancellationError()
          }
          let display =
            app.bundleIdentifier == "com.apple.calculator" ? Control.displayNumber(observed) : nil
          let localWait = state?.direct != nil
          if let selection, let initialField, Control.selection(initialField) != selection {
            pause()
            throw CancellationError()
          }
          if let number, let display, number != display && display != step.value {
            pause()
            throw CancellationError()
          }
          number = display
          let numeric = app.bundleIdentifier == "com.apple.calculator" && Double(step.value) != nil
          if numeric
            ? display == step.value
            : observed.contains(where: { $0.title.localizedCaseInsensitiveContains(step.value) })
              || (localWait && Control.focusContains(pid, step.value))
          {
            return "Found \(step.value) in " + (app.localizedName ?? "the window") + "."
          }
          try await Task.sleep(nanoseconds: 200_000_000)
        }
        throw Issue("Timed out waiting for \(step.value).")
      } else if ["press", "point"].contains(step.action) {
        guard let c = controls.first(where: { $0.id == step.value }) else {
          throw Issue("Control unavailable.")
        }
        let center = try await c.validate(in: app)
        if showArrow || step.action == "point" { fly?(center, String(c.label.prefix(26))) }
        if step.action == "point" { return "Highlighted “" + c.title + "”." }
        try await PointerMotion.move(to: center, in: app)
        _ = try await c.validate(in: app)
        state?.inFlight = summary ?? ("Press " + c.label)
        let pressed: AXError =
          c.id.hasPrefix("v")
          ? .actionUnsupported : AXUIElementPerformAction(c.element, "AXPress" as CFString)
        if pressed == .actionUnsupported {
          do { try c.clickIfUnchanged(at: center, in: app) } catch {
            state?.inFlight = nil
            throw error
          }
        } else if pressed != .success {
          throw UnconfirmedPress()
        }
        return "Pressed “" + c.title + "”. Check the result in " + (app.localizedName ?? "the app")
          + "."
      } else {
        if let expectedFocus, ["type", "key"].contains(step.action) {
          guard let current = Control.focus(pid), CFEqual(current, expectedFocus),
            !Control.secure(current)
          else { throw Issue("Focus changed. Nothing was sent.") }
        }
        let field = step.action == "type" ? Control.focus(pid) : nil
        let old = field.flatMap { Control.read($0, "AXValue") as? String }
        state?.inFlight = summary ?? (step.action + " " + step.value)
        try Desktop.post(step, pid: pid)
        if showArrow { fly?(field.flatMap(Control.center), step.action.capitalized) }
        if let field {
          for _ in 0..<5 {
            try await Task.sleep(nanoseconds: 100_000_000)
            guard app.isActive, !Control.secure(field) else { break }
            if let value = Control.read(field, "AXValue") as? String, value != old,
              value.contains(step.value)
            {
              return "Verified the inserted text in " + (app.localizedName ?? "the field") + "."
            }
          }
          throw Issue(
            "Input dispatched. I couldn’t verify the text, so I stopped before entering it again.")
        }
      }
    }
    try Task.checkCancellation()
    let text = "Sent " + step.action + " · " + step.value
    log(phase, text, "cursorarrow", since: start)
    return text
  }
}
