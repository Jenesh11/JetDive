import AppKit
import SwiftUI

enum Page: String, CaseIterable {
  case assistant = "Assistant"
  case activity = "Activity"
  case providers = "Providers"
  case settings = "Settings"
  var icon: String {
    switch self {
    case .assistant: return "paperplane.fill"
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
  @Published var notice = ""
  @Published var listening = false
  @Published var busy = false
  @Published var banner = ""
  var bannerWarning = false
  var bannerJob: Task<Void, Never>?
  @Published var state: TaskState?
  var clearPointer: (() -> Void)?
  @Published var checks = [String: Installation]()
  @Published var checking = false
  @Published var events = [Entry]()
  @Published var trusted = false
  @Published var screenAuthorized = false
  func refreshAccess() {
    trusted = AXIsProcessTrusted()
    screenAuthorized = CGPreflightScreenCaptureAccess()
  }
  func requestScreenAccess() {
    refreshAccess()
    guard !screenAuthorized else { return }
    if !UserDefaults.standard.bool(forKey: "requestedScreenCapture") {
      UserDefaults.standard.set(true, forKey: "requestedScreenCapture")
      screenAuthorized = CGRequestScreenCaptureAccess()
    } else {
      NSWorkspace.shared.open(
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
  }
  @Published var hotkey = true
  @Published var selected = UserDefaults.standard.string(forKey: "provider") ?? "codex" {
    didSet {
      if oldValue != selected {
        if busy || savingVideo { cancelWork() }
        conversation.removeAll()
        question = nil
        clearStandby()
        primed?.close()
        primed = nil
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
  @Published var shareControls = UserDefaults.standard.bool(forKey: "shareControls") {
    didSet {
      UserDefaults.standard.set(shareControls, forKey: "shareControls")
      if !shareControls {
        state?.share = false
        state?.screen = false
        conversation.removeAll()
        question = nil
        if client != nil { cancelWork() }
      }
    }
  }
  @Published var shareScreenText = UserDefaults.standard.bool(forKey: "shareScreenText") {
    didSet {
      UserDefaults.standard.set(shareScreenText, forKey: "shareScreenText")
      if !shareScreenText, state?.screen == true { cancelWork() }
    }
  }
  @Published var setupComplete = UserDefaults.standard.bool(forKey: "setupComplete") {
    didSet { UserDefaults.standard.set(setupComplete, forKey: "setupComplete") }
  }
  @Published private(set) var queuedCount = 0
  private struct Request {
    let text: String
    var discordTitle: String?
    var chatSurface: Surface?
    var blockedSend = false
  }
  private var queued = [Request]()
  private var conversation = [[String: String]]()
  private var question: (goal: String, text: String)?
  private(set) var site = Desktop.Site.other
  private(set) var lastLaunch = Date.distantPast
  private var lastTargetPID: pid_t?
  private var lastWebURL: URL?
  var showNote: ((String, String, Bool) -> Void)?
  var showReply: ((String) -> Void)?
  var dismissNotes: (() -> Void)?
  #if TESTING
    func meterFixture() { lastSound = Date() }
    var simulate: ((Step) -> Void)?
    let simulateWeb = BrowserFixture()
  #endif
  @Published var level: Double = 0
  @Published var micReady = false
  @Published var voiceStatus = ""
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
    if !busy {
      result = ""
      verification = false
    }
    speechPrefix = draft.isEmpty ? "" : draft + " "
    speechWords = ""
    micReady = false
    voiceStatus = "Starting microphone…"
    listening = true
    watchEscape?(true)
    let id = UUID()
    sessionID = id
    Task { [self] in
      guard listening, sessionID == id else { return }
      await voice.start { [weak self] text, final in
        guard let self, self.sessionID == id else { return }
        self.transcript(text, final: final)
      } meter: { [weak self] value in
        guard let self, self.sessionID == id, self.listening else { return }
        level += (value - level) * (value > level ? 0.42 : 0.23)
        if value > 0.2 { lastSound = Date() }
      } fail: { [weak self] error in
        guard let self, self.sessionID == id else { return }
        speechWords = ""
        endVoice()
        result = error
        toast(error, attention: true)
        showNote?(error, "topTrailing", false)
      } status: { [weak self] status in
        guard let self, self.sessionID == id, voiceStatus != status else { return }
        voiceStatus = status
        micReady = status == "Listening…"
        if !micReady { level = 0 }
      }
      guard listening, sessionID == id else { return }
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
      speechWords = text
      draft = speechPrefix + text
      lastWords = Date()
      // Connect while the user is speaking. Only the final transcript goes to the model.
      if standby == nil, primed == nil, !busy, !savingVideo, selected == "antigravity",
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
    guard !speechWords.isEmpty, stable > 0.24, let delay = Desktop.speechDelay(draft)
    else { return }
    if Date().timeIntervalSince(lastSound) >= delay {
      submitSpeech()
    }
  }
  func submitSpeech() {
    guard listening else { return }
    guard !speechWords.isEmpty else { return }
    let transcript = speechPrefix + speechWords
    let literal = Desktop.commandText(transcript).lowercased()
    let preservesText = ["send", "text", "reply", "message", "type", "draft", "discord", "post", "dm"].contains {
      literal.hasPrefix($0 + " ") || literal.hasPrefix($0 + ":")
    } || ScreenNoteRequest.requested(by: transcript)
    let final = preservesText ? transcript : Desktop.corrected(transcript)
    let command = Desktop.normalize(speechWords).lowercased()
    speechWords = ""
    speechPrefix = ""
    draft = ""
    lastWords = Date()
    lastSound = Date()
    if ["stop listening", "mute microphone", "turn off the mic", "end session"].contains(command) {
      endVoice()
      return
    }
    voice.nextPhrase()
    if Desktop.speechDelay(final) != nil { run(final) }
  }
  func endVoice() {
    if !speechWords.isEmpty { draft = "" }
    speechWords = ""
    speechPrefix = ""
    sessionID = UUID()
    speechTimer?.cancel()
    speechTimer = nil
    primed?.close()
    primed = nil
    voice.stop()
    listening = false
    micReady = false
    level = 0
    voiceStatus = ""
    watchEscape?(busy || savingVideo)
  }

  func stop() {
    cancelWork()
    endVoice()
  }

  private func cancelWork() {
    queued.removeAll()
    queuedCount = 0
    question = nil
    cancelVideo()
    stopTask()
  }

  private func stopTask() {
    clearPointer?()
    bannerJob?.cancel()
    banner = ""
    generation = UUID()
    job?.cancel()
    job = nil
    client?.close()
    client = nil
    state = nil
    if busy {
      log("Stopped", phase, "stop.circle")
      result = "Stopped."
    }
    busy = false
    phase = ""
    watchEscape?(listening || savingVideo)
  }

  func finish(
    _ text: String, error: Bool = false, verified: Bool = true, showOutcome: Bool = true,
    reply: Bool = false
  ) {
    let privateRequest = state?.privateRequest == true
    let stateWasNavigation = state?.inApp == true || state?.changesDiscordDestination == true
      || state?.direct == false && state.map { TaskState.actionGoal($0.goal) } == true
    if let checkpoint = state, !privateRequest {
      conversation.append([
        "request": String(checkpoint.goal.prefix(700)), "outcome": String(text.prefix(1200)),
      ])
      if conversation.count > 12 { conversation.removeFirst() }
    }
    state = nil
    toast(text, attention: error || !verified)
    if reply {
      showReply?(text)
    } else if showOutcome {
      showNote?(text, "topTrailing", false)
    }
    if error { clearPointer?() }
    if error || (reply && question != nil) || (!verified && stateWasNavigation) {
      // A failed navigation must not redirect a queued send into the old conversation.
      for i in queued.indices {
        if Desktop.route(queued[i].text)?.action == "open" { break }
        if ChatRequest.parse(queued[i].text) != nil || Discord.isMessageCommand(queued[i].text, active: true) {
          queued[i].blockedSend = true
        }
      }
    }
    result = text
    phase = ""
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
      error ? "Needs attention" : verified ? "Completed" : "Dispatched",
      privateRequest ? "Message request" : text,
      error ? "exclamationmark.circle" : verified ? "checkmark.circle" : "paperplane.circle",
      since: started)
    drainQueue()
  }

  func drainQueue() {
    guard !queued.isEmpty else { return }
    Task { [weak self] in
      guard let self, !busy, !savingVideo, !queued.isEmpty else { return }
      let next = queued.removeFirst()
      queuedCount = queued.count
      start(next)
    }
  }

  func run(_ supplied: String? = nil) {
    let goal = (supplied ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !goal.isEmpty else { return }
    if supplied == nil && listening && !speechWords.isEmpty {
      speechWords = ""
      speechPrefix = ""
      voice.nextPhrase()
    }
    let command = Desktop.normalize(goal).lowercased()
    if ["stop", "stop task", "stop the task", "cancel", "cancel task", "never mind", "scratch that"].contains(command) {
      draft = ""
      cancelWork()
      return
    }
    if ["stop listening", "mute microphone", "turn off the mic", "end session"].contains(command) {
      endVoice()
      return
    }
    if ["dismiss the note", "close the note", "dismiss note"].contains(command) {
      dismissNotes?()
      return
    }
    draft = ""
    if busy || savingVideo || !queued.isEmpty {
      if Desktop.route(goal)?.action == "cancelVideo" { cancelVideo(); return }
      var request = Request(text: goal)
      if queued.isEmpty, state?.changesDiscordDestination != true, Discord.isDiscord(target),
        case .send(let send)? = Discord.parse(goal, active: true), send.expectedTarget == nil,
        let app = target
      {
        guard let window = Control.attribute(app.processIdentifier, "AXFocusedWindow"),
          let title = Control.read(window, "AXTitle") as? String, !title.isEmpty
        else {
          showNote?("Couldn’t identify the current Discord conversation. Specify the channel.", "topTrailing", false)
          return
        }
        request.discordTitle = Discord.stripUnreadPrefix(title)
      }
      if queued.isEmpty, state?.changesDiscordDestination != true, !Discord.isDiscord(target),
        let app = target, ChatRequest.parse(goal) != nil, MessageRequest.parse(goal)?.address == nil,
        state?.inApp != true, state?.direct == true, AXIsProcessTrusted(), !Self.privateApp(app) {
        request.chatSurface = Surface.capture(app.processIdentifier)
        request.blockedSend = request.chatSurface == nil
      }
      queued.append(request)
      queuedCount = queued.count
      toast("Queued · \(queuedCount) waiting")
      drainQueue()
      return
    }
    start(Request(text: goal))
  }

  func continueVideo(_ goal: String) {
    start(Request(text: goal))
  }

  private func start(_ request: Request) {
    let goal = request.text
    if let note = ScreenNoteRequest.parse(goal) {
      showNote?(note.text, note.placement, true)
      result = note.text
      log("Note displayed", "On-screen note", "note.text")
      drainQueue()
      return
    }
    let command = Desktop.commandText(goal)
    let front = target
    let justOpened = Date().timeIntervalSince(lastLaunch) < 4
    var usePrevious = (front != nil && front?.processIdentifier == lastTargetPID) || (justOpened && front == nil)
    #if TESTING
      if simulate != nil { usePrevious = true }
    #endif
    let currentSite: Desktop.Site = usePrevious ? site : .other
    let browser = Surface.isBrowser(front)
    let contextual = browser || currentSite != .other || Discord.isDiscord(front)
      || (front?.bundleIdentifier != "com.apple.finder" && !Self.privateApp(front)
        && (!conversation.isEmpty || goal.lowercased().hasPrefix("now ")))
    var section = InApp.intent(goal, contextual: contextual)
    if browser && BrowserNavigation.isPageQuestion(goal) { section = Step("pageInfo", "") }
    let videoSearch = BrowserNavigation.searchFollowUp(goal, site: currentSite, section: section)
    if videoSearch != nil { section = nil }
    var discordActive = Discord.isDiscord(front)
    #if TESTING
      if simulate != nil { discordActive = currentSite == .discord }
    #endif
    let parsedChat = ChatRequest.parse(command)
    var discord = Discord.parse(command, active: discordActive)
    if discord != nil { section = nil }
    let apple = MessageRequest.parse(command)
    if request.blockedSend, apple?.address == nil {
      result = "The previous step didn’t finish. Check the open chat before sending."
      showReply?(result)
      drainQueue()
      return
    }
    if discord == nil, discordActive, let parsedChat, parsedChat.recipient == nil,
      parsedChat.service == nil || parsedChat.service == "discord",
      let send = try? Discord.SendRequest(text: parsedChat.body) {
      discord = .send(send)
    }
    if browser && !Discord.isDiscord(front), parsedChat?.service == "discord",
      case .send(let send) = discord, send.expectedTarget == nil { discord = nil }
    let chat = discord == nil && apple?.address == nil && apple?.send != false
      && !discordActive && front?.bundleIdentifier?.lowercased() != "com.apple.mobilesms"
      ? parsedChat : nil
    let message = discord == nil && chat == nil ? apple : nil
    if discord == nil, chat == nil, message?.address == nil,
      Discord.isMessageCommand(command, active: discordActive) {
      let guidance = "Say “Send hi” in an open Discord chat, or “Send to #channel saying” followed by your message."
      result = guidance
      showReply?(guidance)
      drainQueue()
      return
    }
    if discord == nil, chat == nil, message == nil,
      command.range(of: #"(?i)^(?:send|reply|dm|message)\b"#, options: .regularExpression) != nil {
      result = "What exact text should I send? In the open chat, say “Send a message saying” followed by the text."
      showReply?(result)
      drainQueue()
      return
    }
    let timeline = ResolveTimeline.parse(Desktop.normalize(goal))
    let chain = ResolveTimeline.chain(Desktop.normalize(goal))
    let movie = MovieExport.parse(goal)
    let sequence = section == nil && chat == nil && timeline == nil && message == nil && movie == nil && discord == nil
      ? LocalFlow.parse(goal) : nil
    let route =
      chain?.0 ?? videoSearch
      ?? (section?.action == "open" ? section : nil)
      ?? (section == nil && chat == nil && timeline == nil && sequence == nil && message == nil && movie == nil && discord == nil
        ? Desktop.route(goal, site: currentSite, resolveActive: ResolveEdit.isResolve(target)) : nil)
    if let route, ["video", "popular", "cancelVideo"].contains(route.action) {
      #if TESTING
        if let simulate {
          simulate(route)
          drainQueue()
          return
        }
      #endif
      verification = false
      if route.action == "cancelVideo" {
        cancelVideo()
        drainQueue()
      } else {
        startVideo(route.value, popular: route.action == "popular", cuts: chain?.1)
      }
      return
    }
    let direct =
      chat != nil || section != nil || timeline != nil || sequence != nil || route != nil || message != nil || movie != nil || discord != nil
    let clarification = question
    question = nil
    let task: String
    if !direct, !TaskState.actionGoal(goal), let clarification {
      task = clarification.goal + "\nQuestion: " + clarification.text + "\nUser reply: " + goal
    } else {
      task = goal
    }
    let privateRequest: Bool
    let changesDiscordDestination: Bool
    switch discord {
    case .send(let request):
      privateRequest = true
      changesDiscordDestination = request.expectedTarget != nil
    case .navigate:
      privateRequest = false
      changesDiscordDestination = true
    case nil:
      privateRequest = message != nil || chat != nil
      changesDiscordDestination = route?.action == "open" && route?.value.lowercased() == "discord"
    }
    if shareControls && shareScreenText { refreshAccess() }
    let checkpoint = TaskState(
      goal: task, share: shareControls, screen: shareControls && shareScreenText && screenAuthorized,
      inApp: section?.action == "section" || section?.action == "reaction", direct: direct, privateRequest: privateRequest, changesDiscordDestination: changesDiscordDestination)
    let local = sequence ?? route.map { [$0] }
    let prior = conversation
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
    generation = UUID()
    state = checkpoint
    primed?.close()
    primed = nil
    client = prepared
    result = ""
    verification = false
    busy = true
    watchEscape?(true)
    phase = "Starting"
    started = Date()
    log("New task", privateRequest ? "Message request" : task, "paperplane")
    let token = generation
    let active = provider
    let initialTarget = target
    clientID = active.id
    let model = (models[active.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    job = Task {
      do {
        try Task.checkCancellation()
        if let chat {
          try await sendChat(chat, initial: initialTarget, queuedSurface: request.chatSurface)
          return
        }
        if let section, section.action != "open" {
          if try await tryInApp(section, goal: goal, initial: initialTarget, currentSite: currentSite) { return }
          state?.direct = false
        }
        if let discord {
          try await runDiscord(discord, initial: initialTarget, expectedTitle: request.discordTitle)
          return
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
          phase = "Checking Messages"
          #if TESTING
            if let simulate {
              simulate(Step("iMessage", message.body))
              finish("Messages accepted the request.", verified: false)
              return
            }
          #endif
          let receipt = try await message.submit()
          try Task.checkCancellation()
          finish(receipt, verified: false)
          return
        }
        if let timeline {
          if timeline.resumeExport {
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
          return
        }
        finish(error.localizedDescription, error: true)
      }
    }
  }
  private func runDiscord(
    _ command: Discord.Command, initial: NSRunningApplication?, expectedTitle: String?
  ) async throws {
    switch command {
    case .navigate(let destination):
      phase = "Finding \(destination.displayName)"
      #if TESTING
        if let simulate {
          simulate(Step("discordNavigate", destination.displayName))
          site = .discord
          finish("Opened \(destination.displayName) in Discord.")
          return
        }
      #endif
      let outcome = try await Discord.navigate(to: destination, preferred: initial,
        launchIfNeeded: true, animatePointer: showArrow)
      try Task.checkCancellation()
      site = .discord
      finish(outcome.summary, verified: outcome.isVerified)
    case .send(let request):
      phase = "Checking Discord destination"
      #if TESTING
        if let simulate {
          simulate(Step("discordSend", request.text))
          finish("Submitted to Discord.", verified: false)
          return
        }
      #endif
      let checked: Discord.SendRequest
      if let destination = request.expectedTarget {
        guard let channel = destination.channel else {
          throw Issue("Name the Discord channel as well as the server. No message was sent.")
        }
        let server: String
        if let named = destination.server {
          server = named
        } else {
          guard Discord.isDiscord(initial) else {
            throw Issue("Name the Discord server and channel. No message was sent.")
          }
          let current = try await Discord.observe(preferred: initial)
          guard let named = current.server ?? current.composerServer else {
            throw Issue("Couldn’t identify the current Discord server. Name it with the channel.")
          }
          server = named
        }
        let pinned = try Discord.Target(server: server, channel: channel)
        let navigation = try await Discord.navigate(
          to: pinned, preferred: initial, launchIfNeeded: true, animatePointer: showArrow)
        guard navigation.isVerified else {
          throw Issue("Couldn’t verify \(pinned.displayName) in Discord. No message was sent.")
        }
        checked = try Discord.SendRequest(text: request.text, expectedTarget: pinned)
      } else {
        guard Discord.isDiscord(initial) else {
          throw Issue("Open the intended Discord conversation or name the channel. No message was sent.")
        }
        checked = request
      }
      let prepared = try await Discord.prepareSend(checked, preferred: initial)
      if let expectedTitle, expectedTitle != prepared.normalizedWindowTitle {
        throw Issue("The Discord conversation changed while this command was queued. No message was sent.")
      }
      try Task.checkCancellation()
      phase = "Sending in Discord"
      let outcome = try await Discord.send(prepared, preferred: initial, animatePointer: showArrow)
      try Task.checkCancellation()
      site = .discord
      finish(outcome.summary, verified: outcome.isDeliveryVerified)
    }
  }

  func ask(_ text: String, about goal: String) {
    question = (goal, text)
    finish(text, reply: true)
  }

  static func privateApp(_ app: NSRunningApplication?) -> Bool {
    guard let id = app?.bundleIdentifier?.lowercased() else { return true }
    return [
      "password", "keychain", "1password", "bitwarden", "terminal", "iterm", "warp-terminal",
      "jetdive", "systempreferences", "securityagent", "authorizationhost", "scripteditor",
      "automator",
    ].contains(where: id.contains)
  }
  func describe(_ step: Step, app: NSRunningApplication?, control: Control?) throws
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
      let value = ["press", "point"].contains(step.action) ? control!.label : step.value
      return "\(name) · \(step.action.capitalized) “\(value)”"
    }
  }
  private func remember(_ step: Step, url: URL? = nil) {
    switch step.action {
    case "open": site = .opened(step.value)
    case "search": site = .google
    case "youtube": site = .youtube
    default: return
    }
    lastWebURL = url
    lastLaunch = Date()
    lastTargetPID = target?.processIdentifier
  }
  func perform(
    _ step: Step, app: NSRunningApplication?, controls: [Control],
    expectedFocus: AXUIElement? = nil, summary: String? = nil
  ) async throws -> String {
    try Task.checkCancellation()
    phase = step.action.capitalized
    let start = Date()
    #if TESTING
      if let simulate, !["open", "search", "youtube"].contains(step.action) {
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
      else { throw Issue("Couldn’t open \(step.value). Check that it’s installed or use a valid link.") }
      #if TESTING
        if let simulate {
          simulate(step)
          let web: Bool
          if case .link(let url) = dest { web = !url.isFileURL } else { web = false }
          if !web {
            remember(step)
            if case .app = dest { return "Opened " + step.value + "." }
            return "Simulated " + step.value
          }
        }
      #endif
      if showArrow { fly?(nil, step.action == "open" ? "Open" : "Search") }
      state?.inFlight = summary ?? (step.action + " " + step.value)
      if case .link(let url) = dest, !url.isFileURL {
        let following = BrowserNavigation.sameSite(lastWebURL, url)
          && (app?.processIdentifier == lastTargetPID || Date().timeIntervalSince(lastLaunch) < 5)
        let report = try await openWeb(url, app: app, continuation: following || state?.inApp == true)
        try Task.checkCancellation()
        remember(step, url: url)
        log(phase, report, "cursorarrow", since: start)
        return report
      }
      try await dest.launch()
      if case .app(let url) = dest, step.value.caseInsensitiveCompare("Discord") == .orderedSame {
        for _ in 0..<20 {
          if target?.bundleURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() { break }
          try await Task.sleep(for: .milliseconds(80))
        }
        guard Discord.isDiscord(target) else { throw Issue("Discord launched but isn’t frontmost yet.") }
      }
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
        let initialWindow = Control.attribute(pid, "AXFocusedWindow")
        let initialField = Control.focus(pid)
        let selection = initialField.flatMap(Control.selection)
        var number: String?
        for _ in 0..<30 {
          try Task.checkCancellation()
          guard app.isActive else {
            throw Issue("The target window changed while waiting for \(step.value).")
          }
          let observed = try await self.controls(app, screen: state?.screen == true)
          guard app.isActive, let initialWindow,
            let currentWindow = Control.attribute(pid, "AXFocusedWindow"),
            CFEqual(initialWindow, currentWindow)
          else { throw Issue("The target window changed while waiting for \(step.value).") }
          let display =
            app.bundleIdentifier == "com.apple.calculator" ? Control.displayNumber(observed) : nil
          let localWait = state?.direct == true
          if let selection, let initialField, Control.selection(initialField) != selection {
            throw Issue("The target window changed while waiting for \(step.value).")
          }
          if let number, let display, number != display && display != step.value {
            throw Issue("The target window changed while waiting for \(step.value).")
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
        guard let window = Control.attribute(pid, "AXFocusedWindow"),
          Control.read(c.element, "AXWindow").map({ CFEqual(window, $0) }) ?? true
        else { throw Issue("The control is outside the focused window.") }
        let center = try await c.validate(in: app)
        if step.action == "point" {
          fly?(center, c.title)
          return "Highlighted “" + c.title + "”."
        }
        try await PointerMotion.move(to: center, in: app, label: c.title)
        _ = try await c.validate(in: app)
        guard let current = Control.attribute(pid, "AXFocusedWindow"), CFEqual(window, current)
        else { throw Issue("The focused window changed. Nothing was pressed.") }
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
