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
    precondition(ActionPolicy.review(Step("press", "e1"), goal: "next", title: "Next page"))
    precondition(ActionPolicy.review(Step("open", "https://example.org"), goal: "open https://example.org"))
    precondition(ActionPolicy.review(Step("open", "Terminal"), goal: "read a page"))
    precondition(ActionPolicy.review(Step("type", "private"), goal: "read a page"))
    precondition(ActionPolicy.review(Step("key", "return"), goal: "read a page"))
    precondition(ActionPolicy.review(Step("search", "hidden data"), goal: "read a page"))
    precondition(ActionPolicy.handoff(Step("press", "e4"), title: "Send now", app: "browser"))
    precondition(ActionPolicy.handoff(Step("key", "return"), title: "", app: "com.apple.MobileSMS"))
    let draft = MessageRequest.parse("Draft a message to Alex saying Meet at six!")!
    precondition(draft.body == "Meet at six!" && draft.address == nil && !draft.send)
    let send = MessageRequest.parse("Send to +15555550100: Meet at six!")!
    precondition(send.send && send.address == "+15555550100" && send.review.contains(send.body))
    precondition(MessageRequest.parse("Tell me how to send a message") == nil)
    var error: NSDictionary?
    guard let script = NSAppleScript(source: MessageRequest.source),
      script.compileAndReturnError(&error)
    else {
      throw Issue("AppleScript compile failed: " + String(describing: error))
    }
    let s = session
    s.alwaysAllow = true
    s.run("Send to +15555550100: Test only")
    for _ in 0..<100 where s.pending.isEmpty && s.busy {
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    guard s.protectedReview && s.pending.contains("Test only") else {
      throw Issue("Missing send review " + s.result + " / " + s.phase + " / " + s.pending)
    }
    s.approve()
    s.listening = true
    s.transcript("Always allow", final: true)
    precondition(s.protectedReview && !s.pending.isEmpty)
    s.stop()
    s.run("Draft a message to Alex saying Meet at six!")
    for _ in 0..<100 where s.busy { try await Task.sleep(nanoseconds: 20_000_000) }
    precondition(s.result == draft.draft)
    s.run("Test delayed planner")
    s.takeOver(synthetic: true)
    precondition(!s.paused)
    try await Task.sleep(nanoseconds: 100_000_000)
    s.takeOver()
    precondition(s.busy && s.paused && s.state?.goal == "Test delayed planner")
    s.resume()
    precondition(s.busy && !s.paused)
    s.listening = true
    s.transcript("Pause task", final: true)
    precondition(s.paused)
    s.transcript("Resume task", final: true)
    precondition(s.busy && !s.paused)
    s.run("Use the smaller one")
    precondition(
      s.state?.goal.contains("Test delayed planner") == true
        && s.state?.goal.contains("smaller") == true)
    s.stop()
    try await Task.sleep(nanoseconds: 400_000_000)
    precondition(!s.busy && s.pending.isEmpty && s.state == nil && s.banner.isEmpty)
    var checkpoint = TaskState(goal: "Edit", share: true, screen: false)
    checkpoint.inFlight = "Press Save"
    checkpoint.interrupt()
    checkpoint.correct("Use MP4")
    precondition(
      checkpoint.dispatched == ["Press Save"] && checkpoint.history.last!.contains("Never repeat"))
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
    s.run("Fixture conversation")
    for _ in 0..<100 where s.busy { try await Task.sleep(nanoseconds: 20_000_000) }
    precondition(s.result == "Hello from the fixture")
    s.run("What was your last reply?")
    for _ in 0..<100 where s.busy { try await Task.sleep(nanoseconds: 20_000_000) }
    precondition(s.result == "I said hello")
    s.stop()
    print(
      "Verified permissions, OCR, target matching, protected reviews, handoff, pause, correction, cancellation and false completion guard"
    )
  }
}
