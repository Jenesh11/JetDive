import AppKit

extension Session {
  func plan(_ pipe: PipeClient, goal: String, prior: String, provider: Provider, model: String)
    async throws
  {
    var challenged = false
    for turn in 0..<24 {
      try Task.checkCancellation()
      guard let checkpoint = state else { throw CancellationError() }
      let app = target
      let eligible = app != nil && !Self.privateApp(app)
      let sharing = checkpoint.share && eligible
      let ax = sharing ? AXIsProcessTrusted() : false
      phase = "Observing · \(turn + 1)"
      let items = ax ? try await controls(app, screen: checkpoint.screen) : []
      try Task.checkCancellation()
      let focus = ax ? app.flatMap { Control.focus($0.processIdentifier) } : nil
      let selection = focus.flatMap(Control.selection)
      let window =
        ax ? app.flatMap { Control.attribute($0.processIdentifier, "AXFocusedWindow") } : nil
      let context: [String: Any] = [
        "goal": goal, "plan": checkpoint.plan, "results": Array(checkpoint.history.suffix(32)),
        "controls": items.map { ["id": $0.id, "label": $0.label] },
        "lastSite": site.rawValue, "relatedPreviousRequest": prior,
        "app": sharing ? app?.localizedName ?? "" : "Private",
        "inspection": !checkpoint.share
          ? "off, request inspect if needed"
          : !eligible
            ? "private or no target"
            : !ax ? "Accessibility disabled" : items.isEmpty ? "no labels exposed" : "available",
        "focus": focus.flatMap { Control.secure($0) ? nil : Control.read($0, "AXRole") as? String }
          ?? "",
      ]
      phase =
        "Step \(turn + 1) · \(checkpoint.plan.isEmpty ? provider.title : String(checkpoint.plan.prefix(45)))"
      let start = Date()
      let step = try await pipe.send([
        "provider": provider.id, "model": model, "effort": effort, "context": context,
        "first": turn == 0,
      ])
      try Task.checkCancellation()
      if let focus, let selection, Control.selection(focus) != selection {
        pause()
        return
      }
      log(provider.title, step.action.capitalized, "sparkles", since: start)
      if step.action == "plan" {
        guard checkpoint.plan.isEmpty else {
          throw Issue("The provider repeated its plan without acting.")
        }
        state?.plan = String(step.value.prefix(300))
        log("Plan", step.value, "list.number")
        continue
      }
      if step.action == "ask" && !TaskState.permissionClaim(step.value) {
        finish(step.value, error: true)
        return
      }
      if step.action == "done" || step.action == "ask" {
        if !checkpoint.needsEvidence
          && (!TaskState.permissionClaim(step.value) || goal.lowercased().contains("permission"))
        {
          lastAnswer = step.value
          finish(step.value)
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
        try await review(
          "Download this public video to Downloads/JetDive? Confirm you have permission.\n"
            + url.absoluteString, protected: true)
        guard target?.processIdentifier == app.processIdentifier,
          try await VideoSource.current(app) == url
        else {
          throw Issue("The tab changed before the download. Nothing was saved.")
        }
        try Task.checkCancellation()
        finish("Starting MP4 download. Watch Video downloads for verification.", verified: false)
        startVideo(url.absoluteString)
        return
      }
      let needsControls = ["press", "point", "type", "wait", "key", "inspect"].contains(step.action)
      if needsControls && !checkpoint.share {
        guard !checkpoint.asked else { throw Issue("Control sharing was already requested.") }
        let details =
          checkpoint.screen
          ? "app names, control labels and recognized window text" : "app names and control labels"
        try await review(
          "Share foreground \(details) with \(provider.title) for this task? This includes later app switches. No screenshots.",
          protected: true)
        state?.asked = true
        state?.share = true
        continue
      }
      if needsControls && sharing && !ax { throw Issue(Access.accessibility) }
      if step.action == "inspect" {
        guard !checkpoint.asked else {
          throw Issue("Inspection is already active. No additional controls were found.")
        }
        state?.asked = true
        state?.history.append(
          "Inspection already active. Use current labels, another route or ask.")
        continue
      }
      let control = items.first { $0.id == step.value }
      if checkpoint.failed.contains(step) {
        throw Issue("The provider repeated a failed action. " + (checkpoint.history.last ?? ""))
      }
      let label: String
      do {
        label = try describe(step, app: app, control: control, consent: sharing)
      } catch {
        guard ["open", "press", "point"].contains(step.action) && checkpoint.failed.count < 4 else {
          throw error
        }
        recordFailure(step, error)
        continue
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
      let protected =
        ActionPolicy.review(step, goal: goal, title: control?.title ?? "")
        || control?.id.hasPrefix("v") == true
      if protected || !alwaysAllow { try await review(label, protected: protected) }
      try Task.checkCancellation()
      if needsControls, let app {
        guard target?.processIdentifier == app.processIdentifier, let window,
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
    pause()
    toast("Step limit reached · Review Activity before resuming.", attention: true)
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
