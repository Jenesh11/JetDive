import SwiftUI

extension Session {
  func startVideo(_ value: String, popular: Bool = false, cuts: ResolveTimeline? = nil) {
    guard !savingVideo else {
      showWindow?(.videos)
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
        if let cuts, !busy {
          try Task.checkCancellation()
          log("Verified MP4", file.path, "film")
          savingVideo = false
          videoJob = nil
          run(
            (cuts.render ? "Clip and export last video in Resolve" : "Clip last video in Resolve")
              + (cuts.ranges.isEmpty ? "" : ": " + cuts.ranges))
          return
        } else if cuts != nil {
          videoStatus += ". Another task is active. Say Clip last video in Resolve to continue."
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
      }
    }
  }
  func cancelVideo() {
    videoJob?.cancel()
  }
}

struct VideoDownloads: View {
  @EnvironmentObject var s: Session
  @AppStorage("converterTemplate") var converter = ""
  @State var expanded = false
  var customURL: URL? {
    guard let url = try? VideoSource.validate(s.videoLink) else { return nil }
    return VideoSource.website(converter, video: url)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      VStack(alignment: .leading, spacing: 15) {
        HStack(spacing: 12) {
          Image(systemName: "film.stack").font(.system(size: 24)).foregroundStyle(Color.stone)
          VStack(alignment: .leading, spacing: 4) {
            Text("Save as MP4").font(.system(size: 16, weight: .semibold))
            Text("YouTube or another supported site").foregroundStyle(Color.dim)
          }
          Spacer()
          Label("Downloads / JetDive", systemImage: "folder").font(.caption).foregroundStyle(
            Color.dim)
        }
        HStack {
          TextField("Paste a video link", text: $s.videoLink).textFieldStyle(.plain)
            .onSubmit { if !s.videoLink.isEmpty && !s.savingVideo { s.startVideo(s.videoLink) } }
            .disabled(s.savingVideo)
          if !s.videoLink.isEmpty && !s.savingVideo {
            Button {
              s.videoLink = ""
              s.videoStatus = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
            }.buttonStyle(.plain).foregroundStyle(Color.dim).help("Clear link")
          }
        }.padding(12).background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
        HStack {
          if s.savingVideo {
            ProgressView().controlSize(.small)
            Text(s.videoStatus)
            Spacer()
            Button("Cancel") { s.cancelVideo() }.buttonStyle(ActionStyle())
          } else {
            Button {
              s.startVideo("current")
            } label: {
              Label("Save current tab", systemImage: "macwindow")
            }.buttonStyle(ActionStyle())
            Spacer()
            Button {
              s.startVideo(s.videoLink)
            } label: {
              Label("Download MP4", systemImage: "arrow.down")
            }.buttonStyle(ActionStyle(primary: true)).disabled(s.videoLink.isEmpty)
          }
        }
        if !s.savingVideo && !s.videoStatus.isEmpty {
          Text(s.videoStatus).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
      }.padding(20).card()
      Label("While watching a video, say “Download this video as MP4”.", systemImage: "waveform")
        .foregroundStyle(Color.dim)
      if let latest = s.savedVideos.first {
        HStack {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.live)
          Text(latest.lastPathComponent).lineLimit(1).truncationMode(.middle)
          Spacer()
          Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([latest]) }
            .buttonStyle(ActionStyle(small: true))
        }.padding(14).card()
      }
      DisclosureGroup(isExpanded: $expanded) {
        VStack(alignment: .leading, spacing: 10) {
          Text(
            "Enter your preferred site’s HTTPS address with {url} in the query. Opening the site shares this video link with it. Complete the download there."
          ).foregroundStyle(Color.dim).fixedSize(horizontal: false, vertical: true)
          TextField("https://example.org/convert?video={url}", text: $converter).textFieldStyle(
            .roundedBorder)
          Button("Open converter ↗") { if let customURL { NSWorkspace.shared.open(customURL) } }
            .buttonStyle(ActionStyle(small: true)).disabled(customURL == nil || s.savingVideo)
        }.padding(.top, 8)
      } label: {
        Text("Use a converter website").fontWeight(.medium)
      }.padding(16).card()
      Text(
        "Save only videos you have permission to download. JetDive tries local methods first. It doesn’t use browser cookies or send links to converter sites automatically."
      ).font(.callout).foregroundStyle(Color.dim).fixedSize(horizontal: false, vertical: true)
        .lineSpacing(3)
      if !VideoSaver.packagesInstalled {
        Text("Run Scripts/setup-video.sh in the JetDive source folder to enable downloads.")
          .foregroundStyle(Color.stone).textSelection(.enabled)
      }
      if VideoSaver.binary("python3") == nil || VideoSaver.binary("node") == nil {
        Text("For full video support install Python 3.10+ and Node.js 22+.").foregroundStyle(
          Color.stone)
      }
    }
  }
}
