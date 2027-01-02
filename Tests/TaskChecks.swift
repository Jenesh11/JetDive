import AppKit
import SwiftUI

extension Tests {
  @MainActor static func checkTasks(_ session: Session) async throws {
    precondition(Access.voice(speech: true, microphone: true) == nil)
    precondition(Access.voice(speech: true, microphone: false)?.contains("Microphone") == true)
    precondition(
      Access.voice(speech: false, microphone: true)?.contains("Speech Recognition") == true)
    let path = URL(fileURLWithPath: "/example.mp4")
    precondition(
      Access.fileError(CocoaError(.fileWriteNoPermission), at: path).localizedDescription.contains(
        "Files & Folders"))
    precondition(
      !Access.fileError(CocoaError(.fileNoSuchFile), at: path).localizedDescription.contains(
        "Files & Folders"))
    precondition(
      LocalFlow.parse(
        "Open Calculator then click 7 then click Add then click 5 then click Equals then wait for 12"
      ) == [
        Step("open", "Calculator"), Step("press", "7"), Step("press", "Add"), Step("press", "5"),
        Step("press", "Equals"), Step("wait", "12"),
      ])
    precondition(
      LocalFlow.parse("Open TextEdit and then type: Test 482 then wait for Test 482")?.count == 3)
    precondition(LocalFlow.parse("Type: Test then click Send") == nil)
    precondition(LocalFlow.parse("Open Calculator then send a message") == nil)
    precondition(Desktop.route("Type: Hello, world!") == Step("type", "Hello, world!"))
    precondition(
      Desktop.route("Reveal ~/Movies/My Project.mov") == Step("reveal", "~/Movies/My Project.mov"))
    precondition(Desktop.route("point to the Save button") == Step("point", "Save"))
    precondition(Desktop.route("search YouTube for birds then download it") == nil)
    let element = AXUIElementCreateApplication(getpid())
    let button = Control(
      element: element, id: "e0", role: "Button", title: "Export", position: CGPoint(x: 4, y: 5))
    let label = Control(
      element: element, id: "e1", role: "StaticText", title: "Export",
      position: CGPoint(x: 15, y: 5))
    let found = try Control.match("export", in: [label, button])
    precondition(found.id == "e0")
    precondition((try? Control.match("Export", in: [button, button])) == nil)
    precondition(Control.fingerprint([button]) != Control.fingerprint([label]))
    precondition(
      WindowText.point(
        CGRect(x: 0.2, y: 0.1, width: 0.2, height: 0.2),
        in: CGRect(x: -500, y: 30, width: 500, height: 400)) == CGPoint(x: -350, y: 350))
    let sample = ImageRenderer(
      content: Text("Export Complete").font(.system(size: 44)).padding(24).foregroundStyle(.black)
        .background(Color.white))
    let lines = try WindowText.recognize(sample.cgImage!)
    precondition(lines.contains(where: { $0.0.contains("Export") }))
    precondition(ActionPolicy.allowsModelAction(Step("press", "e1"), goal: "Click Next", title: "Next"))
    precondition(!ActionPolicy.allowsModelAction(Step("type", "private"), goal: "Read a page"))
    precondition(!ActionPolicy.allowsModelAction(Step("key", "return"), goal: "Press Return"))
    precondition(!ActionPolicy.allowsModelAction(Step("open", "https://example.org/?q=private"), goal: "Open example.org"))
    precondition(ActionPolicy.handoff(Step("press", "e4"), title: "Send now", app: "browser"))
    precondition(ActionPolicy.handoff(Step("key", "return"), title: "", app: "com.apple.MobileSMS"))
    let draft = MessageRequest.parse("Draft a message to Alex saying Meet at six!")!
    precondition(draft.body == "Meet at six!" && draft.address == nil && !draft.send)
    let send = MessageRequest.parse("Send to +15555550100: Meet at six!")!
    precondition(send.send && send.address == "+15555550100" && send.body == "Meet at six!")
    precondition(MessageRequest.parse("Tell me how to send a message") == nil)
    var error: NSDictionary?
    guard let script = NSAppleScript(source: MessageRequest.source),
      script.compileAndReturnError(&error)
    else {
      throw Issue("AppleScript compile failed: " + String(describing: error))
    }
    precondition(InApp.intent("Now open messages", contextual: true) == Step("section", "Messages"))
    precondition(InApp.intent("Open Messages", contextual: false) == nil)
    precondition(InApp.intent("Open release board", contextual: true) == Step("lookup", "release board"))
    precondition(InApp.intent("Launch Notes", contextual: true) == nil)
    precondition(InApp.intent("Open Calculator", contextual: true) == nil)
    precondition(InApp.intent("Open iMessage", contextual: true) == nil)
    precondition(Desktop.route("Open iMessage") == Step("open", "Messages"))
    precondition(Desktop.route("Open Instagram") == Step("open", "https://www.instagram.com/"))
    precondition(InApp.intent("Open Instagram then open messages", contextual: false) == Step("open", InApp.instagramInbox))
    precondition(InApp.intent("Now like the post on my Instagram feed", contextual: true) == Step("reaction", "Like"))
    precondition(InApp.intent("Do not like this post", contextual: true) == nil)
    precondition(TaskState.observationClaim("I can’t see the Instagram page"))
    precondition(!TaskState.observationClaim("Which conversation?"))
    precondition(!ActionPolicy.allowsModelAction(Step("press", "e0"), goal: "Open messages", title: "Like"))
    precondition(ActionPolicy.allowsModelAction(Step("press", "e0"), goal: "Like this post", title: "Like"))
    precondition(!ActionPolicy.handoff(Step("press", "e0"), title: "View post", app: "browser"))
    precondition(ActionPolicy.handoff(Step("press", "e0"), title: "Publish post", app: "browser"))
    func item(_ title: String, role: String = "Button") -> Control {
      Control(element: element, id: "e100", role: role, title: title, position: CGPoint(x: 9, y: 14))
    }
    let inbox = Step("section", "Messages")
    let inboxItems = [item("Messages", role: "StaticText"), item("Messages, 3 unread", role: "Link")]
    precondition(InApp.matches(inbox, in: inboxItems).map(\.role) == ["Link"])
    precondition(InApp.matches(Step("reaction", "Like"), in: [item("Unlike"), item("Likes")]).isEmpty)
    let many = Array(repeating: label, count: 120) + [item("Like", role: "Button")]
    let labels = Session.modelLabels(many, expanded: false)
    precondition(labels.first?["label"] == "Like · Button" && labels.first?["center"] == "9,14")
    precondition(Surface.host(URL(string: "https://www.instagram.com/direct/t/1/?x=2")) == "instagram.com")
    precondition(ChatRequest.isThread(host: "instagram.com", path: "/direct/t/1234"))
    precondition(!ChatRequest.isThread(host: "instagram.com", path: "/direct/inbox"))
    precondition(!ChatRequest.isThread(host: "instagram.com.example.org", path: "/direct/t/1234"))
    precondition(ChatRequest.acceptsDraft(value: "Hi!\n", expected: "Hi!"))
    precondition(!ChatRequest.acceptsDraft(value: "Hi!!", expected: "Hi!"))
    precondition(!ChatRequest.acceptsDraft(value: nil, expected: ""))
    precondition(!ChatRequest.acceptsDraft(value: "existing draft", expected: ""))
    let instagram = ChatRequest(body: "Hello", service: "instagram")
    precondition(!instagram.matchesService(host: "instagram.com.example.org", nativeName: nil))
    precondition(instagram.matchesService(host: "instagram.com", nativeName: nil))
    precondition(!instagram.matchesService(host: "", nativeName: "Discord"))
    precondition(ChatRequest.isComposer(item("Message…", role: "TextArea")))
    precondition(!ChatRequest.isComposer(item("Search Messages", role: "TextField")))
    precondition(!ChatRequest.isComposer(item("Add a comment…", role: "TextArea")))
    precondition(!ChatRequest.isSendButton(item("Send", role: "StaticText")))
    for text in ["Send Hi!", "Now send Hi! in this chat", "Send a message saying Hi!", "Reply with Hi!", "Send him a message saying Hi!", "Reply to her with Hi!", "Send him Hi!"] {
      precondition(ChatRequest.parse(text) == ChatRequest(body: "Hi!"), text)
    }
    precondition(ChatRequest.parse("Send a message on Instagram saying Hello!") == ChatRequest(body: "Hello!", service: "instagram"))
    precondition(ChatRequest.parse("On Instagram, send “meet me in ten”") == ChatRequest(body: "meet me in ten", service: "instagram"))
    precondition(ChatRequest.parse("Send a message saying Meet me on Instagram") == ChatRequest(body: "Meet me on Instagram"))
    let named = ChatRequest.parse("Send hi to Alex")!
    precondition(named.recipient == "Alex" && !named.matchesRecipient(["Alexandra", "Message"]))
    precondition(named.matchesRecipient(["Alex"]))
    precondition(ChatRequest.parse("Send that file") == nil)
    precondition(ChatRequest.parse("Don't send hello") == nil)
    precondition(ChatRequest.parse("Send a message here") == nil)
    precondition(Discord.verifiedDM("Discord | Alex", composer: "Alex", kind: .directMessage) == "Alex")
    precondition(Discord.verifiedDM("Discord | Alex", composer: "Other", kind: .directMessage) == nil)
    precondition(BrowserNavigation.isPageQuestion("Can you see Instagram?"))
    precondition(BrowserNavigation.isPageQuestion("Check this tab"))
    precondition(!BrowserNavigation.isPageQuestion("Can you see the post and like it?"))
    let nav = Session()
    nav.simulate = { _ in }
    nav.listening = true
    func issueVoice(_ commands: [String]) async throws {
      for cmd in commands { nav.transcript(cmd, final: true) }
      for _ in 0..<100 where nav.busy || nav.queuedCount > 0 {
        try await Task.sleep(for: .milliseconds(20))
      }
      precondition(!nav.busy && nav.queuedCount == 0)
    }
    let tabs = nav.simulateWeb
    try await issueVoice(["Open Instagram", "Now open messages", "Open Instagram messages"])
    precondition(tabs.history == [.launch, .reuse, .alreadyThere], String(describing: tabs.history))
    precondition(tabs.tabs.count == 1 && tabs.tabs[0].absoluteString == InApp.instagramInbox)
    try await issueVoice(["Open YouTube", "Search for GTA", "Now open GTA 6"])
    precondition(tabs.history.suffix(3) == [.launch, .reuse, .reuse], String(describing: tabs.history))
    precondition(tabs.tabs.count == 2 && tabs.tabs.last?.absoluteString == "https://www.youtube.com/results?search_query=GTA%206")
    tabs.failNavigation = true
    try await issueVoice(["Search for racing"])
    precondition(tabs.tabs.count == 2 && tabs.history.last == .reuse && nav.result == "Tab changed")
    tabs.failNavigation = false
    tabs.tabs[1] = URL(string: "https://example.org/")!
    try await issueVoice(["Search for racing"])
    precondition(tabs.tabs.count == 2 && tabs.history.last == .changed && tabs.tabs[1].host == "example.org")
    precondition(Surface.locationURL("instagram.com/direct/inbox/")?.host == "instagram.com")
    precondition(Surface.locationURL("chrome://newtab") == nil)
    precondition(Surface.locationURL("not a URL") == nil)
    precondition(!BrowserNavigation.sameSite(URL(string: "https://instagram.com.example.org"), URL(string: InApp.instagramInbox)!))
    precondition(!ActionPolicy.allowsModelAction(Step("key","cmd+t"), goal: "Open messages"))
    precondition(ActionPolicy.allowsModelAction(Step("key","cmd+t"), goal: "Open a new tab"))
    nav.stop()
    print("Verified current-tab navigation, repeat requests, tab-switch and failed-navigation handling")
    let follow = Session()
    var actions = [Step]()
    follow.simulate = { actions.append($0) }
    follow.listening = true
    for command in ["Open Instagram", "Now open messages", "Send a message here saying Hello!", "Open iMessage"] {
      follow.transcript(command, final: true)
    }
    for _ in 0..<150 where follow.busy || follow.queuedCount > 0 { try await Task.sleep(for: .milliseconds(20)) }
    precondition(actions == [Step("open", "https://www.instagram.com/"), Step("open", InApp.instagramInbox),
      Step("chatSend", "Hello!"), Step("open", "Messages")], String(describing: actions))
    precondition(!follow.events.contains { $0.detail.contains("Hello!") })
    follow.run("Open Discord")
    follow.run("Send him a message saying Exact words!")
    follow.run("Open Instagram")
    follow.run("Reply with Hello!")
    for _ in 0..<150 where follow.busy || follow.queuedCount > 0 { try await Task.sleep(for: .milliseconds(20)) }
    precondition(actions.suffix(4) == [Step("open", "Discord"), Step("discordSend", "Exact words!"),
      Step("open", "https://www.instagram.com/"), Step("chatSend", "Hello!")], String(describing: actions))
    follow.busy = true
    follow.state = TaskState(goal: "Open wrong chat", share: false, screen: false, inApp: true)
    follow.run("Send hi")
    follow.finish("Couldn’t find chat", error: true)
    for _ in 0..<50 where follow.busy || follow.queuedCount > 0 { try await Task.sleep(for: .milliseconds(20)) }
    precondition(actions.count == 8 && follow.result.contains("previous step"))
    follow.stop()
    print("Verified page-aware navigation, chat routing, explicit app switching, label priority and reaction checks")
    let s = session
    var dispatched = [Step]()
    let savedSimulation = s.simulate
    s.simulate = { dispatched.append($0) }
    defer {
      s.simulate = savedSimulation
      s.showNote = nil
      s.showReply = nil
    }
    s.run("Send to +15555550100: Test only")
    for _ in 0..<100 where s.busy { try await Task.sleep(nanoseconds: 20_000_000) }
    precondition(dispatched == [Step("iMessage", "Test only")])
    s.run("Draft a message to Alex saying Meet at six!")
    for _ in 0..<100 where s.busy { try await Task.sleep(nanoseconds: 20_000_000) }
    precondition(s.result == draft.draft)
    s.run("Find the delayed planner fixture")
    s.listening = true
    s.transcript("Now open Discord", final: false)
    precondition(s.busy && s.queuedCount == 0)
    s.transcript("Now open Discord", final: true)
    s.transcript("Now go to my Lazy Devs servo", final: true)
    s.transcript("Now send Hi! in this chat", final: true)
    precondition(s.busy && s.queuedCount == 3)
    for _ in 0..<150 where s.busy || s.queuedCount > 0 {
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    precondition(s.listening && !s.busy && s.queuedCount == 0)
    precondition(dispatched.map(\.action) == ["iMessage", "open", "open", "discordNavigate", "discordSend"], String(describing: dispatched) + s.result)
    precondition(dispatched.last?.value == "Hi!")
    precondition(
      Discord.parse("Go to the general channel", active: true)
        == Discord.parse("Go to #general", active: true))
    precondition(Discord.parse("Don't send in Discord: one") == nil)
    precondition(Discord.parse("Send to +15555550100: iMessage", active: true) == nil)
    let hello = try Discord.SendRequest(text: "Hi!")
    for command in ["send Hi!", "send Hi! to the chat", "post Hi! in this channel", "reply with Hi!"] {
      precondition(Discord.parse(command, active: true) == .send(hello))
    }
    precondition(Discord.parse("Send Hi!") == nil)
    precondition(Discord.parse("Send Hi! on Discord") == .send(hello))
    precondition(Discord.parse("Send Hi! to Alex", active: true) == nil)
    precondition(Discord.parse("Send that file", active: true) == nil)
    precondition(Discord.parse("Send #general: Hi!", active: true) == nil)
    let quoted = try Discord.SendRequest(text: "Meet me in ten.")
    precondition(Discord.parse("Send \"Meet me in ten.\"", active: true) == .send(quoted))
    let title = Discord.parseWindowTitle("(1) Discord | # ⌢ • chat | Lazy Devs")
    let composer = Discord.parseComposerLabel("Message #⌢ • chat")
    precondition(title.channel == composer.target && title.channel == "⌢ • chat")
    precondition(title.server == "Lazy Devs" && title.channelKind == composer.channelKind)
    var guidance: String?
    s.showReply = { guidance = $0 }
    s.transcript("Send a message here", final: true)
    precondition(guidance?.contains("Send hi") == true && dispatched.count == 5)
    var shown: (String, String, Bool)?
    s.showNote = { shown = ($0, $1, $2) }
    s.run("Leave a note at the bottom left saying Review is complete.")
    precondition(shown?.0 == "Review is complete." && shown?.1 == "bottomLeading" && shown?.2 == true)
    s.run("Find the delayed planner fixture")
    s.run("Open Downloads")
    s.run("cancel task")
    try await Task.sleep(nanoseconds: 400_000_000)
    precondition(!s.busy && s.queuedCount == 0 && s.state == nil && s.banner.isEmpty)
    precondition(s.listening)
    s.stop()
    s.state = TaskState(goal: "Wait for Export", share: false, screen: false)
    try await s.verify(Step("wait", "Export"), before: [], app: nil, report: "Found Export")
    precondition(s.state?.proof == "Found Export")
    try await s.verify(Step("press", "e1"), before: [], app: nil, report: "Dispatched")
    precondition(s.state?.proof == nil && s.state?.lastObservation.contains("unverified") == true)
    s.stop()
    s.toast("Old")
    s.toast("New", attention: true)
    precondition(s.banner == "New" && s.bannerWarning)
    s.stop()
    precondition(s.banner.isEmpty)
    s.toast("Expires")
    try await Task.sleep(nanoseconds: 4_300_000_000)
    precondition(s.banner.isEmpty)
    s.run("Create something in a fixture")
    for _ in 0..<150 {
      if !s.busy { break }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    precondition(!s.busy && !s.result.contains("permission") && !s.result.contains("successfully"))
    var reply: String?
    s.showReply = { reply = $0 }
    shown = nil
    s.run("Find the clarification fixture")
    for _ in 0..<100 where s.busy { try await Task.sleep(nanoseconds: 20_000_000) }
    precondition(reply == "Which city?" && shown == nil)
    s.run("Pune")
    for _ in 0..<100 where s.busy { try await Task.sleep(nanoseconds: 20_000_000) }
    precondition(s.result.contains("Open Downloads") && shown?.0 == s.result)
    shown = nil
    s.run("Fixture conversation")
    for _ in 0..<100 where s.busy { try await Task.sleep(nanoseconds: 20_000_000) }
    precondition(s.result == "Hello from the fixture" && reply == s.result && shown == nil)
    s.run("What was your last reply?")
    for _ in 0..<100 where s.busy { try await Task.sleep(nanoseconds: 20_000_000) }
    precondition(s.result == "I said hello")
    s.stop()
    print(
      "Verified permissions, OCR, Discord parsing, ordered follow-ups, notes, cancellation and completion checks"
    )
  }
}
