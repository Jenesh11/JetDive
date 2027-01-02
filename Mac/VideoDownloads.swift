import AppKit

extension Session {
  func startVideo(_ value: String, popular: Bool = false, cuts: ResolveTimeline? = nil) {
    guard !savingVideo else {
      toast("A download is already running.", attention: true)
      return
    }
    let browser = target
    result = ""
    videoStatus = "Reading video link"
    if value == "current" || value == "clipboard" { videoLink = "" }
    savingVideo = true
    watchEscape?(true)
    let start = Date()
    videoJob = Task { [self] in
      var failed = false
      do {
        let file: URL
        if popular {
          let (movie, selection) = try await VideoSaver.popular(value) { [weak self] status in
            if !Task.isCancelled { self?.videoStatus = status }
          }
          file = movie
          videoLink = selection.link ?? ""
          log(
            "Selected YouTube video",
            "\(selection.channel ?? "") · \(selection.views ?? 0) views · \(selection.compared ?? 0) matches · "
              + videoLink, "film")
        } else {
          let url: URL
          switch value {
          case "current": url = try await VideoSource.current(browser)
          case "clipboard":
            url = try VideoSource.validate(NSPasteboard.general.string(forType: .string) ?? "")
          default: url = try VideoSource.validate(value)
          }
          try Task.checkCancellation()
          videoLink = url.absoluteString
          log("Save MP4", url.host ?? "Video", "arrow.down.circle")
          file = try await VideoSaver.save(url) { [weak self] message in
            guard let self, !Task.isCancelled else { return }
            self.videoStatus = message
          }
        }
        savedVideos.insert(file, at: 0)
        videoStatus = "Verified MP4 saved at " + file.path
        if let cuts {
          try Task.checkCancellation()
          log("Verified MP4", file.path, "film")
          savingVideo = false
          videoJob = nil
          continueVideo(
            (cuts.render ? "Clip and export last video in Resolve" : "Clip last video in Resolve")
              + (cuts.ranges.isEmpty ? "" : ": " + cuts.ranges))
          return
        }
      } catch {
        failed = true
        videoStatus = Task.isCancelled ? "Download cancelled." : error.localizedDescription
      }
      savingVideo = false
      videoJob = nil
      watchEscape?(busy || listening)
      log(
        failed ? "Video stopped" : "Video saved", videoStatus,
        failed ? "exclamationmark.circle" : "checkmark.circle", since: start)
      if !busy {
        result = videoStatus
        toast(videoStatus, attention: failed)
        showNote?(videoStatus, "topTrailing", false)
      }
      drainQueue()
    }
  }
  func cancelVideo() {
    videoJob?.cancel()
  }
}
