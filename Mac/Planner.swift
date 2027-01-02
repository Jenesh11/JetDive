import AppKit

extension Session {
  func plan(_ pipe: PipeClient, goal: String, prior: [[String: String]], provider: Provider, model: String)
    async throws
  {
    var challenged = false
    var turn = 0
    var unstableReads = 0
    var motionAttempts = [String: Int]()
    while true {
      turn += 1
      try Task.checkCancellation()
      guard let checkpoint = state else { throw CancellationError() }
      let app = target
      let eligible = app != nil && !Self.privateApp(app)
      let sharing = checkpoint.share && eligible
      let ax = sharing ? AXIsProcessTrusted() : false
      phase = "Observing · \(turn)"
      let pid = app?.processIdentifier ?? 0
      let surface = ax ? await Task.detached { Surface.capture(pid) }.value : nil
      let items = ax ? try await controls(app, screen: checkpoint.screen, expanded: checkpoint.asked, surface: surface) : []
      if ax, turn == 1 || checkpoint.asked {
        let count = items.filter { !$0.id.hasPrefix("v") }.count
        let scope = surface?.document != nil ? "Page" : "Window"
        log("Observing", "\(scope) · \(count) accessible labels · \(items.count-count) screen labels", "eye")
      }
      if let surface, !surface.unchanged(pid) {
        unstableReads += 1
        guard unstableReads <= 3 else { throw Issue("The page kept changing while I was reading it.") }
        turn -= 1
        continue
      }
      unstableReads = 0
      let labels = Self.modelLabels(items, expanded: checkpoint.asked)
      try Task.checkCancellation()
      let focus = ax ? app.flatMap { Control.focus($0.processIdentifier) } : nil
      let selection = focus.flatMap(Control.selection)
      let window =
        ax ? app.flatMap { Control.attribute($0.processIdentifier, "AXFocusedWindow") } : nil
      let context: [String: Any] = [
        "goal": goal, "plan": checkpoint.plan, "results": Array(checkpoint.history.suffix(32)),
        "controls": labels,
        "pageHost": surface?.host ?? "", "windowTitle": String((surface?.title ?? "").prefix(120)),
        "stayInApp": checkpoint.inApp, "expandedInspection": checkpoint.asked,
        "lastSite": site.rawValue, "recentConversation": prior,
        "app": sharing ? app?.localizedName ?? "" : "Private",
        "inspection": !checkpoint.share
          ? "model control sharing is disabled in JetDive Settings"
          : !eligible
            ? "private or no target"
            : !ax ? "Accessibility disabled" : items.isEmpty ? "no labels exposed" : "available",
        "focus": focus.flatMap { Control.secure($0) ? nil : Control.read($0, "AXRole") as? String }
          ?? "",
      ]
      phase =
        "Step \(turn) · \(checkpoint.plan.isEmpty ? provider.title : String(checkpoint.plan.prefix(45)))"
      let start = Date()
      let step = try await pipe.send([
        "provider": provider.id, "model": model, "effort": effort, "context": context,
        "first": turn == 1,
      ])
      try Task.checkCancellation()
      log(provider.title, step.action.capitalized, "sparkles", since: start)
      if step.action == "plan" {
        guard checkpoint.plan.isEmpty else {
          throw Issue("The provider repeated its plan without acting.")
        }
        state?.plan = String(step.value.prefix(300))
        log("Plan", step.value, "list.number")
        continue
      }
      if ["ask", "done"].contains(step.action), TaskState.observationClaim(step.value) {
        guard sharing else {
          throw Issue(checkpoint.share ? "Bring the target window forward." : "Enable model control sharing in JetDive Settings to inspect this window.")
        }
        guard ax else { throw Issue(Access.accessibility) }
        if !checkpoint.asked {
          state?.asked = true
          state?.history.append("Inspecting more controls in the current window. Find the requested target using the new labels and positions.")
          try await Task.sleep(for: .milliseconds(350))
          continue
        }
      }
      if step.action == "ask" && !TaskState.permissionClaim(step.value) {
        ask(step.value, about: goal)
        return
      }
      if step.action == "done" || step.action == "ask" {
        if !checkpoint.needsEvidence
          && (!TaskState.permissionClaim(step.value) || goal.lowercased().contains("permission"))
        {
          finish(step.value, reply: true)
          return
        }
        if let proof = checkpoint.proof {
          finish(proof)
          return
        }
        if !challenged {
          challenged = true
          state?.history.append(
            "No verified completion. Use a real action, wait for a specific outcome, request inspect, or ask for the missing detail. Never infer permissions."
          )
          continue
        }
        if let last = checkpoint.dispatched.last {
          finish("Dispatched \(last). I couldn’t verify the final result.", verified: false)
        } else if sharing && !ax {
          throw Issue(Access.accessibility)
        } else {
          throw Issue(
            "No action was confirmed. "
              + (checkpoint.history.first(where: { $0.hasPrefix("Failed") })
                ?? "Try specifying the target app and visible control."))
        }
        return
      }
      if step.action == "note" {
        let note = ScreenNoteRequest.decode(step.value)
        guard !checkpoint.needsEvidence || checkpoint.proof != nil
          || ScreenNoteRequest.requested(by: goal)
        else { throw Issue("The provider requested a note before completing the task.") }
        guard let showNote else { throw Issue("The note window is unavailable.") }
        showNote(note.text, note.placement, true)
        finish(note.text, showOutcome: false)
        return
      }
      if step.action == "download" {
        guard goal.range(of: #"(?i)\b(download|save)\b"#, options: .regularExpression) != nil,
          !savingVideo
        else {
          throw Issue(
            "For a download, request one specific video when the current transfer has finished.")
        }
        guard let app else { throw Issue("Open a single video in the browser first.") }
        let url = try await VideoSource.current(app)
        try Task.checkCancellation()
        guard target?.processIdentifier == app.processIdentifier,
          try await VideoSource.current(app) == url
        else {
          throw Issue("The tab changed before the download. Nothing was saved.")
        }
        try Task.checkCancellation()
        startVideo(url.absoluteString)
        finish("Starting MP4 download.", verified: false, showOutcome: false)
        return
      }
      let needsControls = ["press", "point", "type", "wait", "key", "inspect", "scroll"]
        .contains(step.action)
      if needsControls && !checkpoint.share {
        throw Issue("Enable model control sharing in JetDive Settings to work in this app.")
      }
      if needsControls && !eligible { throw Issue("Bring the target app to the front.") }
      if needsControls && !ax { throw Issue(Access.accessibility) }
      if step.action == "inspect" {
        guard !checkpoint.asked else {
          throw Issue("The provider repeated an inspection without making progress.")
        }
        state?.asked = true
        state?.history.append("Inspection active. Use current labels, try another action or ask.")
        continue
      }
      if checkpoint.inApp && ["open", "search", "youtube"].contains(step.action) {
        if step.action != "open" || surface?.host.isEmpty != false
          || Surface.host(URL(string: step.value)) != surface?.host {
          guard !checkpoint.failed.contains(step) else { throw Issue("I couldn’t find that section in this window.") }
          recordFailure(step, Issue("Stay in the active app. Find the requested section using the visible controls."))
          continue
        }
      }
      let control = labels.contains(where: { $0["id"] == step.value })
        ? items.first(where: { $0.id == step.value }) : nil
      if checkpoint.failed.contains(step) {
        throw Issue("The provider repeated a failed action. " + (checkpoint.history.last ?? ""))
      }
      let label: String
      do {
        label = try describe(step, app: app, control: control)
      } catch {
        guard ["open", "press", "point"].contains(step.action) && checkpoint.failed.count < 4 else {
          throw error
        }
        recordFailure(step, error)
        continue
      }
      guard ActionPolicy.allowsModelAction(step, goal: goal, title: control?.title ?? "") else {
        throw Issue("The provider suggested an action outside this request. Specify the action in a new command.")
      }
      if checkpoint.dispatched.contains(label)
        && !["scroll", "wait", "point"].contains(step.action)
      {
        throw Issue("Stopped before repeating “\(label)”. Check the current window.")
      }
      guard !ActionPolicy.handoff(step, title: control?.title ?? "", app: app?.bundleIdentifier)
      else {
        throw Issue(
          "Please review and complete “\(label)” yourself. For iMessage use Send to +number: message."
        )
      }
      if ["scroll", "wait", "point"].contains(step.action) {
        let observation = label + "\n" + Control.fingerprint(items).joined(separator: "\n")
        motionAttempts[observation, default: 0] += 1
        guard motionAttempts[observation, default: 0] <= 2 else {
          throw Issue("The provider repeated the same action without a visible change.")
        }
      }
      try Task.checkCancellation()
      let changesTab = ["open", "search", "youtube"].contains(step.action)
        && Surface.isBrowser(app) && surface != nil
      if changesTab, let app {
        guard target?.processIdentifier == app.processIdentifier,
          surface?.unchanged(app.processIdentifier) == true
        else { throw Issue("The tab changed while planning. No URL was opened.") }
      }
      if needsControls, let app {
        guard surface?.unchanged(pid) != false, target?.processIdentifier == app.processIdentifier, let window,
          let current = Control.attribute(app.processIdentifier, "AXFocusedWindow"),
          CFEqual(window, current)
        else { throw Issue("Window changed. Nothing was sent.") }
        if ["type", "key"].contains(step.action) {
          guard let focus, let current = Control.focus(app.processIdentifier),
            CFEqual(focus, current), !Control.secure(current),
            Control.selection(current) == selection
          else { throw Issue("Focus changed or is protected. Nothing was sent.") }
        }
      }
      let report: String
      do {
        report = try await perform(
          step, app: app, controls: items, expectedFocus: focus, summary: label)
        try Task.checkCancellation()
      } catch {
        try Task.checkCancellation()
        guard state?.inFlight == nil, !(error is UnconfirmedPress), checkpoint.failed.count < 4,
          ["open", "wait", "point", "press"].contains(step.action)
        else { throw error }
        recordFailure(step, error)
        continue
      }
      state?.inFlight = nil
      state?.dispatched.append(label)
      state?.history.append("Dispatched " + label)
      try await verify(step, before: items, app: app, report: report)
      challenged = false
    }
  }

  static func modelLabels(_ items: [Control], expanded: Bool) -> [[String: String]] {
    let primary = Set(["Button", "Link", "Tab", "MenuItem", "TextArea", "TextField", "CheckBox"])
    let controls = items.filter { primary.contains($0.role) }
    let text = items.filter { !primary.contains($0.role) && $0.role != "Screen text" }
    let recognized = items.filter { $0.role == "Screen text" }
    let selected = Array(controls.prefix(expanded ? 190 : 105))
      + Array(text.prefix(expanded ? 150 : 75)) + Array(recognized.prefix(expanded ? 80 : 40))
    return selected.map { item in
      var row = ["id": item.id, "label": item.label]
      if let p = item.position { row["center"] = "\(Int(p.x)),\(Int(p.y))" }
      return row
    }
  }

  private func recordFailure(_ step: Step, _ error: Error) {
    let reason =
      "Failed " + step.action + " (" + String(step.value.prefix(100)) + "). "
      + error.localizedDescription
    log("Trying another approach", reason, "arrow.triangle.2.circlepath")
    state?.proof = nil
    state?.failed.append(step)
    state?.history.append(reason)
    phase = "Trying another approach"
  }
}
