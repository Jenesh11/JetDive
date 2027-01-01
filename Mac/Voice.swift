import AVFoundation
import Accelerate
import Speech

/// Keeps the audio tap alive across phrases. The recognition request can be
/// replaced on the main thread while the hardware thread is delivering audio.
private final class AudioFeed: @unchecked Sendable {
  private let lock = NSLock()
  private var request: SFSpeechAudioBufferRecognitionRequest?
  func set(_ next: SFSpeechAudioBufferRecognitionRequest?) {
    lock.lock()
    let previous = request
    request = next
    lock.unlock()
    previous?.endAudio()
  }
  func append(_ buffer: AVAudioPCMBuffer) {
    lock.lock()
    request?.append(buffer)
    lock.unlock()
  }
}

@MainActor final class Voice {
  private var recognizer: SFSpeechRecognizer?
  private var engine: AVAudioEngine?
  private var job: SFSpeechRecognitionTask?
  private var token = UUID(), phrase = UUID()
  private let feed = AudioFeed()
  private var update: ((String, Bool) -> Void)?
  private var failure: ((String) -> Void)?
  private var retries = 0
  private var began = Date()
  private var lastText = ""
  private var restart: Task<Void, Never>?
  static func request() -> SFSpeechAudioBufferRecognitionRequest {
    let req = SFSpeechAudioBufferRecognitionRequest()
    req.taskHint = .dictation
    req.contextualStrings = [
      "YouTube", "JetDive", "Safari", "Open Downloads", "Antigravity", "Search for", "Google",
      "Calculator", "OpenCode", "CUIMS", "Chandigarh University", "GTSX", "DaVinci Resolve",
      "split the clip", "mark in", "mark out", "playhead",
    ]
    req.requiresOnDeviceRecognition = true
    req.shouldReportPartialResults = true
    return req
  }
  func stop() {
    token = UUID()
    phrase = UUID()
    restart?.cancel()
    restart = nil
    if let engine {
      engine.stop()
      engine.inputNode.removeTap(onBus: 0)
    }
    engine = nil
    feed.set(nil)
    job?.cancel()
    job = nil
    recognizer = nil
    update = nil
    failure = nil
    retries = 0
  }
  #if TESTING
    func startFixture(receive: @escaping (String, Bool) -> Void, fail: @escaping (String) -> Void) {
      stop()
      recognizer = SFSpeechRecognizer(locale: Locale.current)
      update = receive
      failure = fail
      nextPhrase()
    }
    func appendFixture(_ b: AVAudioPCMBuffer) { feed.append(b) }
  #endif
  func nextPhrase() {
    guard let recognizer else { return }
    restart?.cancel()
    restart = nil
    let id = UUID()
    phrase = id
    lastText = ""
    began = Date()
    let req = Self.request()
    feed.set(req)
    job?.cancel()
    job = recognizer.recognitionTask(with: req) { [weak self] result, error in
      DispatchQueue.main.async {
        guard let self, self.phrase == id else { return }
        if let result {
          let words = result.bestTranscription.formattedString
          if !words.isEmpty {
            self.lastText = words
            self.retries = 0
          }
          self.update?(words, result.isFinal)
          if self.phrase != id { return }
          if result.isFinal {
            self.nextPhrase()
            return
          }
        }
        if let err = error as NSError? {
          // Speech ends individual jobs during long quiet stretches.
          if err.code == 1110 || err.code == 203 || err.code == 1101
            || Date().timeIntervalSince(self.began) > 40
          {
            self.retries = Date().timeIntervalSince(self.began) > 3 ? 0 : self.retries + 1
            if self.retries <= 4 {
              if !self.lastText.isEmpty { self.update?(self.lastText, true) }
              guard self.phrase == id else { return }
              self.restart = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled, self?.phrase == id else { return }
                self?.nextPhrase()
              }
              return
            }
          }
          self.failure?(err.localizedDescription)
        }
      }
    }
  }
  func start(
    update: @escaping (String, Bool) -> Void, meter: @escaping (Double) -> Void,
    fail: @escaping (String) -> Void
  ) async {
    stop()
    let id = token
    var speech = SFSpeechRecognizer.authorizationStatus()
    if speech == .notDetermined {
      speech = await withCheckedContinuation { continuation in
        SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
      }
    }
    guard token == id else { return }
    var mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    if speech == .authorized && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
      mic = await AVCaptureDevice.requestAccess(for: .audio)
    }
    guard token == id else { return }
    if let message = Access.voice(speech: speech == .authorized, microphone: mic) {
      fail(message)
      return
    }
    let languages = [Locale.current, Locale(identifier: "en_IN"), Locale(identifier: "en_US")]
    guard
      let recognizer = languages.compactMap({ SFSpeechRecognizer(locale: $0) }).first(where: {
        $0.supportsOnDeviceRecognition && $0.isAvailable
      })
    else {
      fail("On-device speech is unavailable. Check Dictation under Keyboard in System Settings.")
      return
    }
    let audio = AVAudioEngine()
    let input = audio.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.channelCount > 0, format.sampleRate > 0 else {
      fail("No microphone is available.")
      return
    }
    self.update = update
    failure = fail
    self.recognizer = recognizer
    engine = audio
    nextPhrase()
    let sink = feed
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
      sink.append(buffer)
      if let data = buffer.floatChannelData?.pointee, buffer.frameLength > 0 {
        var rms: Float = 0
        vDSP_rmsqv(data, 1, &rms, vDSP_Length(buffer.frameLength))
        let strength = min(1, max(0, (20 * log10(max(0.00001, Double(rms))) + 54) / 39))
        DispatchQueue.main.async { if self?.token == id { meter(strength) } }
      }
    }
    do {
      audio.prepare()
      try audio.start()
    } catch { fail(error.localizedDescription) }
  }
}
