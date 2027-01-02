import AVFoundation
import Accelerate
import AppKit
import CoreAudio
import CoreMedia
import Speech

/// Keeps the audio tap alive across phrases and brief recoveries. The recognition
/// request can be replaced on the main thread while CoreAudio delivers buffers.
private final class AudioFeed: @unchecked Sendable {
  private let lock = NSLock()
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var buffering = false
  private var pending = [AVAudioPCMBuffer]()
  private var pendingFrames: AVAudioFrameCount = 0
  private var pendingFormat: AVAudioFormat?
  private var lastBufferAt: Date = .distantPast
  private var hasReceivedBuffer = false
  private var lastMeterDispatch: CFAbsoluteTime = 0
  private var peakMeter: Double = 0

  func set(_ next: SFSpeechAudioBufferRecognitionRequest?) {
    lock.lock()
    let previous = request
    request = next
    buffering = false
    let queued = next == nil ? [] : pending
    pending.removeAll()
    pendingFrames = 0
    pendingFormat = nil
    if let next {
      for buffer in queued { next.append(buffer) }
    }
    lock.unlock()
    previous?.endAudio()
  }

  /// Detaches the ended/failed request and briefly buffers only newly arriving
  /// frames (up to ~2 seconds) so speech spoken during recovery isn't clipped.
  func beginBuffering() {
    lock.lock()
    let previous = request
    request = nil
    buffering = true
    lock.unlock()
    previous?.endAudio()
  }

  func clear() {
    lock.lock()
    let previous = request
    request = nil
    buffering = false
    pending.removeAll()
    pendingFrames = 0
    pendingFormat = nil
    hasReceivedBuffer = false
    lastBufferAt = .distantPast
    lastMeterDispatch = 0
    peakMeter = 0
    lock.unlock()
    previous?.endAudio()
  }

  func resetStreamClock() {
    lock.lock()
    pending.removeAll()
    pendingFrames = 0
    pendingFormat = nil
    hasReceivedBuffer = false
    lastBufferAt = Date()
    lastMeterDispatch = 0
    peakMeter = 0
    lock.unlock()
  }

  func streamStats() -> (lastBufferAt: Date, hasReceivedBuffer: Bool) {
    lock.lock()
    let stats = (lastBufferAt, hasReceivedBuffer)
    lock.unlock()
    return stats
  }

  func append(_ buffer: AVAudioPCMBuffer) {
    guard buffer.frameLength > 0, buffer.format.sampleRate > 0, buffer.format.channelCount > 0
    else { return }
    lock.lock()
    lastBufferAt = Date()
    hasReceivedBuffer = true
    if let request {
      request.append(buffer)
      lock.unlock()
      return
    }
    if buffering, let copy = Self.copyBuffer(buffer) {
      if let format = pendingFormat, !Self.formatsCompatible(format, copy.format) {
        pending.removeAll()
        pendingFrames = 0
      }
      pendingFormat = copy.format
      let limit = AVAudioFrameCount(max(16_000, min(192_000, copy.format.sampleRate * 2.0)))
      pending.append(copy)
      pendingFrames += copy.frameLength
      while pendingFrames > limit, !pending.isEmpty {
        let removed = pending.removeFirst()
        pendingFrames -= min(pendingFrames, removed.frameLength)
      }
    }
    lock.unlock()
  }

  /// Coalesces meter updates on the main queue while preserving transient peaks.
  func recordMeter(_ strength: Double) -> Double? {
    let clamped = strength.isFinite ? min(1, max(0, strength)) : 0
    let now = CFAbsoluteTimeGetCurrent()
    lock.lock()
    peakMeter = max(peakMeter, clamped)
    let interval = peakMeter > 0.2 ? 0.02 : 0.04
    guard now - lastMeterDispatch >= interval else {
      lock.unlock()
      return nil
    }
    let output = peakMeter
    peakMeter = 0
    lastMeterDispatch = now
    lock.unlock()
    return output
  }

  private static func formatsCompatible(_ a: AVAudioFormat, _ b: AVAudioFormat) -> Bool {
    a.sampleRate == b.sampleRate && a.channelCount == b.channelCount
      && a.commonFormat == b.commonFormat && a.isInterleaved == b.isInterleaved
  }

  private static func copyBuffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
    guard source.frameLength > 0,
      let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength)
    else { return nil }
    copy.frameLength = source.frameLength
    let srcList = UnsafeMutableAudioBufferListPointer(
      UnsafeMutablePointer(mutating: source.audioBufferList))
    let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
    guard srcList.count == dstList.count else { return nil }
    for i in 0..<srcList.count {
      let byteCount = Int(srcList[i].mDataByteSize)
      guard byteCount > 0, let srcData = srcList[i].mData, let dstData = dstList[i].mData,
        byteCount <= Int(dstList[i].mDataByteSize)
      else { return nil }
      memcpy(dstData, srcData, byteCount)
      dstList[i].mDataByteSize = srcList[i].mDataByteSize
    }
    return copy
  }

  static func meterLevel(for buffer: AVAudioPCMBuffer) -> Double {
    let frames = Int(buffer.frameLength)
    guard frames > 0 else { return 0 }
    let channels = max(1, Int(buffer.format.channelCount))
    let stride = buffer.stride
    var maxRMS: Double = 0
    if let planes = buffer.floatChannelData {
      let count = buffer.format.isInterleaved ? 1 : channels
      for ch in 0..<count {
        var rms: Float = 0
        vDSP_rmsqv(planes[ch], vDSP_Stride(stride), &rms, vDSP_Length(frames))
        if rms.isFinite { maxRMS = max(maxRMS, Double(rms)) }
      }
    } else if let planes = buffer.int16ChannelData {
      let count = buffer.format.isInterleaved ? 1 : channels
      for ch in 0..<count {
        let data = planes[ch]
        var sum: Double = 0
        var i = 0
        while i < frames {
          let sample = Double(data[i * stride]) / 32768.0
          sum += sample * sample
          i += 1
        }
        maxRMS = max(maxRMS, (sum / Double(frames)).squareRoot())
      }
    } else if let planes = buffer.int32ChannelData {
      let count = buffer.format.isInterleaved ? 1 : channels
      for ch in 0..<count {
        let data = planes[ch]
        var sum: Double = 0
        var i = 0
        while i < frames {
          let sample = Double(data[i * stride]) / 2147483648.0
          sum += sample * sample
          i += 1
        }
        maxRMS = max(maxRMS, (sum / Double(frames)).squareRoot())
      }
    } else {
      return 0
    }
    guard maxRMS.isFinite else { return 0 }
    return min(1, max(0, (20 * log10(max(0.00001, maxRMS)) + 54) / 39))
  }
}

private final class RecognizerDelegate: NSObject, SFSpeechRecognizerDelegate, @unchecked Sendable {
  private weak var owner: Voice?
  init(owner: Voice) { self.owner = owner }

  func speechRecognizer(
    _ speechRecognizer: SFSpeechRecognizer, availabilityDidChange available: Bool
  ) {
    let sourceID = ObjectIdentifier(speechRecognizer)
    Task { @MainActor [weak self] in
      guard let owner = self?.owner else { return }
      owner.handleAvailability(available, sourceID: sourceID)
    }
  }
}

private enum AudioSetupError: LocalizedError {
  case noInput
  case bluetoothOnly
  var errorDescription: String? {
    switch self {
    case .noInput:
      return "No microphone is available. Connect or select an input device in System Settings → Sound."
    case .bluetoothOnly:
      return "Only a Bluetooth microphone is available. Enable Bluetooth microphone in JetDive Settings or connect another input."
    }
  }
}

// Capture an explicit input. Playback device and output-volume changes are independent.
private final class MicrophoneCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
  private static let queue = DispatchQueue(label: "app.jetdive.microphone", qos: .userInitiated)
  private let session = AVCaptureSession()
  private let feed: AudioFeed
  private let meter: @Sendable (Double) -> Void
  private let interrupted: @Sendable () -> Void
  private var observers = [NSObjectProtocol]()

  init(feed: AudioFeed, meter: @escaping @Sendable (Double) -> Void,
    interrupted: @escaping @Sendable () -> Void
  ) {
    self.feed = feed
    self.meter = meter
    self.interrupted = interrupted
  }

  func start(allowBluetooth: Bool) async throws {
    try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
      Self.queue.async {
        do {
          try self.configure(allowBluetooth: allowBluetooth)
          self.feed.resetStreamClock()
          self.session.startRunning()
          guard self.session.isRunning else { throw AudioSetupError.noInput }
          reply.resume()
        } catch {
          reply.resume(throwing: error)
        }
      }
    }
  }

  private func configure(allowBluetooth: Bool) throws {
    guard let preferred = AVCaptureDevice.default(for: .audio) else {
      throw AudioSetupError.noInput
    }
    let bluetooth = [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE]
      .contains(UInt32(bitPattern: preferred.transportType))
    let microphone: AVCaptureDevice
    if bluetooth && !allowBluetooth {
      let inputs = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices
      guard let local = inputs.first(where: { UInt32(bitPattern: $0.transportType) == kAudioDeviceTransportTypeBuiltIn })
        ?? inputs.first(where: {
          ![kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE]
            .contains(UInt32(bitPattern: $0.transportType))
        })
      else { throw AudioSetupError.bluetoothOnly }
      microphone = local
    } else {
      microphone = preferred
    }
    let input = try AVCaptureDeviceInput(device: microphone)
    let output = AVCaptureAudioDataOutput()
    output.audioSettings = [
      AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
    ]
    guard session.canAddInput(input) else { throw AudioSetupError.noInput }
    session.addInput(input)
    guard session.canAddOutput(output) else { throw AudioSetupError.noInput }
    output.setSampleBufferDelegate(self, queue: Self.queue)
    session.addOutput(output)
    let center = NotificationCenter.default
    for (name, object) in [
      (AVCaptureSession.runtimeErrorNotification, session as NSObject),
      (AVCaptureDevice.wasDisconnectedNotification, microphone as NSObject),
    ] {
      observers.append(center.addObserver(forName: name, object: object, queue: nil) {
        [interrupted] _ in interrupted()
      })
    }
  }

  func stop() {
    Self.queue.async {
      for observer in self.observers { NotificationCenter.default.removeObserver(observer) }
      self.observers.removeAll()
      for case let output as AVCaptureAudioDataOutput in self.session.outputs {
        output.setSampleBufferDelegate(nil, queue: nil)
      }
      self.session.stopRunning()
    }
  }

  func captureOutput(
    _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
  ) {
    let count = CMSampleBufferGetNumSamples(sampleBuffer)
    guard count > 0, count <= Int(Int32.max),
      let description = CMSampleBufferGetFormatDescription(sampleBuffer),
      let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description),
      let format = AVAudioFormat(streamDescription: stream), format.channelCount > 0,
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
    else { return }
    buffer.frameLength = AVAudioFrameCount(count)
    guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
      sampleBuffer, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList) == noErr
    else { return }
    feed.append(buffer)
    if let level = feed.recordMeter(AudioFeed.meterLevel(for: buffer)) { meter(level) }
  }
}

@MainActor final class Voice {
  private static let maxServiceRetries = 8
  private static let maxAudioRetries = 3
  static let bluetoothMicrophoneKey = "useBluetoothMicrophone"
  private static let idlePhraseRotationSeconds: TimeInterval = 45
  private static let availabilityTimeoutSeconds: TimeInterval = 60
  private static let audioStallThresholdSeconds: TimeInterval = 3.5

  // Share in-flight authorization prompts across overlapping start() calls.
  private static var speechAuthTask: Task<SFSpeechRecognizerAuthorizationStatus, Never>?
  private static var micAuthTask: Task<Bool, Never>?

  private var recognizer: SFSpeechRecognizer?
  private var recognizerLocale: Locale?
  private lazy var recognizerDelegate = RecognizerDelegate(owner: self)
  private var capture: MicrophoneCapture?
  private var captureID: UUID?
  private var audioRecoveryAttempts = [TimeInterval]()
  private var sleepObserver: NSObjectProtocol?
  private var wakeObserver: NSObjectProtocol?
  private var job: SFSpeechRecognitionTask?
  private var token = UUID(), phrase = UUID()
  private let feed = AudioFeed()
  private var update: ((String, Bool) -> Void)?
  private var meter: ((Double) -> Void)?
  private var failure: ((String) -> Void)?
  private var status: ((String) -> Void)?
  private var active = false
  private var usesMicrophone = false
  private var sleeping = false
  private var needsRecognizerRefresh = false
  private var awaitingAvailability = false
  private var unavailableSince: Date?
  private var recoveryBackoffUntil: Date = .distantPast
  private var emptyFinals = 0
  private var serviceRetries = 0
  private var began = Date()
  private var lastText = ""
  private var restart: Task<Void, Never>?
  private var audioRestart: Task<Void, Never>?
  private var healthTask: Task<Void, Never>?
  private var availabilityTask: Task<Void, Never>?

  deinit {
    restart?.cancel()
    audioRestart?.cancel()
    healthTask?.cancel()
    availabilityTask?.cancel()
    if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
    if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    feed.clear()
    job?.cancel()
    recognizer?.delegate = nil
    capture?.stop()
  }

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
    active = false
    usesMicrophone = false
    sleeping = false
    needsRecognizerRefresh = false
    awaitingAvailability = false
    unavailableSince = nil
    recoveryBackoffUntil = .distantPast
    restart?.cancel()
    restart = nil
    audioRestart?.cancel()
    audioRestart = nil
    healthTask?.cancel()
    healthTask = nil
    availabilityTask?.cancel()
    availabilityTask = nil
    removeWorkspaceObservers()
    stopCapture()
    feed.clear()
    let oldJob = job
    job = nil
    oldJob?.cancel()
    recognizer?.delegate = nil
    recognizer = nil
    recognizerLocale = nil
    update = nil
    meter = nil
    failure = nil
    status = nil
    lastText = ""
    emptyFinals = 0
    serviceRetries = 0
    audioRecoveryAttempts.removeAll()
  }

  #if TESTING
    func startFixture(receive: @escaping (String, Bool) -> Void, fail: @escaping (String) -> Void) {
      stop()
      let lookup = Self.makeRecognizer(preferring: Locale.current)
      guard let selected = lookup.recognizer ?? SFSpeechRecognizer(locale: Locale.current) else {
        fail(lookup.error ?? Self.unavailableMessage(hasOnDeviceSupport: false))
        return
      }
      active = true
      usesMicrophone = false
      update = receive
      failure = fail
      attachRecognizer(selected)
      startHealthMonitor(token: token)
      nextPhrase()
    }
    func appendFixture(_ b: AVAudioPCMBuffer) { feed.append(b) }
  #endif

  func nextPhrase() {
    guard active else { return }
    let sessionToken = token
    restart?.cancel()
    restart = nil
    let id = UUID()
    phrase = id
    lastText = ""
    began = Date()
    let oldJob = job
    job = nil
    feed.beginBuffering()
    oldJob?.cancel()

    if sleeping || audioRestart != nil {
      feed.beginBuffering()
      return
    }
    let remainingBackoff = recoveryBackoffUntil.timeIntervalSinceNow
    if remainingBackoff > 0.01 {
      feed.beginBuffering()
      scheduleRestart(delay: remainingBackoff, sessionToken: sessionToken)
      return
    }
    if awaitingAvailability {
      feed.beginBuffering()
      waitForAvailability(sessionToken: sessionToken)
      return
    }

    if needsRecognizerRefresh || recognizer == nil || recognizer?.isAvailable == false {
      let lookup = Self.makeRecognizer(preferring: recognizerLocale)
      if let refreshed = lookup.recognizer {
        needsRecognizerRefresh = false
        attachRecognizer(refreshed)
      } else {
        needsRecognizerRefresh = true
        feed.beginBuffering()
        waitForAvailability(sessionToken: sessionToken)
        return
      }
    }

    guard let recognizer else { return }
    if usesMicrophone && capture == nil {
      feed.beginBuffering()
      return
    }

    let req = Self.request()
    feed.set(req)
    job = recognizer.recognitionTask(with: req) { [weak self] result, error in
      DispatchQueue.main.async {
        guard let self, self.active, self.token == sessionToken, self.phrase == id else { return }
        if let result {
          self.status?("Listening…")
          let raw = result.bestTranscription.formattedString
          let words = raw.isEmpty && result.isFinal ? self.lastText : raw
          if !words.isEmpty {
            self.lastText = words
            self.serviceRetries = 0
            self.emptyFinals = 0
            self.recoveryBackoffUntil = .distantPast
          }
          self.update?(words, result.isFinal)
          guard self.active, self.token == sessionToken, self.phrase == id else { return }
          if result.isFinal {
            self.job = nil
            let elapsed = Date().timeIntervalSince(self.began)
            if words.isEmpty && elapsed < 0.5 {
              self.emptyFinals += 1
              let delay =
                self.emptyFinals <= 2
                ? 0.12
                : min(2.0, 0.15 * pow(2.0, Double(min(self.emptyFinals - 3, 4))))
              self.feed.beginBuffering()
              self.recoveryBackoffUntil = Date().addingTimeInterval(delay)
              self.scheduleRestart(delay: delay, sessionToken: sessionToken)
              return
            }
            if elapsed >= 2.0 {
              self.emptyFinals = 0
              self.serviceRetries = 0
            }
            self.recoveryBackoffUntil = .distantPast
            self.nextPhrase()
            return
          }
        }
        if let err = error as NSError? {
          self.handleRecognitionError(err, phrase: id, sessionToken: sessionToken)
        }
      }
    }
  }

  /// Checks Speech Recognition and Microphone authorization without prompting.
  /// Returns an actionable message when access is denied or restricted, or nil when authorized.
  static func currentAccessIssue() -> String? {
    permissionMessage(
      speech: SFSpeechRecognizer.authorizationStatus(),
      microphone: AVCaptureDevice.authorizationStatus(for: .audio))
  }

  /// Requests Speech Recognition (and, if authorized, Microphone) access for onboarding
  /// without starting microphone capture or recognition task. Reuses any in-flight prompt
  /// and never re-prompts once denied or restricted. Returns an actionable message on failure.
  static func requestAccess() async -> String? {
    let speech = await requestSpeechAuthorizationIfNeeded()
    let micStatus: AVAuthorizationStatus
    if speech == .authorized {
      micStatus = await requestMicrophoneAuthorizationIfNeeded()
    } else {
      micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    }
    return permissionMessage(speech: speech, microphone: micStatus)
  }

  func start(
    update: @escaping (String, Bool) -> Void, meter: @escaping (Double) -> Void,
    fail: @escaping (String) -> Void, status: ((String) -> Void)? = nil
  ) async {
    stop()
    let id = token
    let speech = await Self.requestSpeechAuthorizationIfNeeded()
    guard active == false, token == id else { return }
    let micStatus: AVAuthorizationStatus
    if speech == .authorized {
      micStatus = await Self.requestMicrophoneAuthorizationIfNeeded()
    } else {
      micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    }
    guard active == false, token == id else { return }
    if let message = Self.permissionMessage(speech: speech, microphone: micStatus) {
      fail(message)
      return
    }
    let lookup = Self.makeRecognizer(preferring: nil)
    guard let selected = lookup.recognizer else {
      fail(lookup.error ?? Self.unavailableMessage(hasOnDeviceSupport: false))
      return
    }
    active = true
    usesMicrophone = true
    self.update = update
    self.meter = meter
    failure = fail
    self.status = status
    installWorkspaceObservers(token: id)
    attachRecognizer(selected)
    do {
      try await startCapture(token: id)
    } catch {
      if token == id && !sleeping { failAndStop(Self.actionableAudioError(error)) }
      return
    }
    guard token == id, active, !sleeping else { return }
    startHealthMonitor(token: id)
    nextPhrase()
    self.status?("Listening…")
  }

  // MARK: - Permissions

  private static func requestSpeechAuthorizationIfNeeded() async
    -> SFSpeechRecognizerAuthorizationStatus
  {
    let current = SFSpeechRecognizer.authorizationStatus()
    guard current == .notDetermined else { return current }
    if let inFlight = speechAuthTask {
      return await inFlight.value
    }
    let task = Task<SFSpeechRecognizerAuthorizationStatus, Never> { @MainActor in
      await withCheckedContinuation { continuation in
        SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
      }
    }
    speechAuthTask = task
    let result = await task.value
    if speechAuthTask == task { speechAuthTask = nil }
    return result
  }

  private static func requestMicrophoneAuthorizationIfNeeded() async -> AVAuthorizationStatus {
    let current = AVCaptureDevice.authorizationStatus(for: .audio)
    guard current == .notDetermined else { return current }
    if let inFlight = micAuthTask {
      return await inFlight.value ? .authorized : AVCaptureDevice.authorizationStatus(for: .audio)
    }
    let task = Task<Bool, Never> { @MainActor in
      await AVCaptureDevice.requestAccess(for: .audio)
    }
    micAuthTask = task
    let granted = await task.value
    if micAuthTask == task { micAuthTask = nil }
    return granted ? .authorized : AVCaptureDevice.authorizationStatus(for: .audio)
  }

  private static func permissionMessage(
    speech: SFSpeechRecognizerAuthorizationStatus, microphone: AVAuthorizationStatus
  ) -> String? {
    let speechOK = speech == .authorized
    let micOK = microphone == .authorized
    if speechOK && micOK { return nil }
    if speech == .restricted && microphone == .restricted {
      return
        "Speech Recognition and Microphone access are restricted on this Mac. Check Screen Time or device management settings."
    }
    if speech == .restricted {
      return
        "Speech Recognition is restricted on this Mac. Check Screen Time or device management settings."
    }
    if microphone == .restricted {
      return
        "Microphone access is restricted on this Mac. Check Screen Time or device management settings."
    }
    if !speechOK && !micOK {
      return
        "Enable JetDive in System Settings → Privacy & Security → Speech Recognition and Microphone."
    }
    return Access.voice(speech: speechOK, microphone: micOK)
  }

  private static func currentPermissionError() -> String? {
    currentAccessIssue()
  }

  // MARK: - Recognizer lifecycle

  private static func makeRecognizer(preferring preferred: Locale?) -> (
    recognizer: SFSpeechRecognizer?, error: String?
  ) {
    var candidates = [Locale]()
    var seen = Set<String>()
    for locale in [preferred, Locale.current, Locale(identifier: "en_IN"), Locale(identifier: "en_US")]
      .compactMap({ $0 })
    {
      let key = locale.identifier.replacingOccurrences(of: "-", with: "_").lowercased()
      if seen.insert(key).inserted { candidates.append(locale) }
    }
    var foundOnDevice = false
    for locale in candidates {
      guard let candidate = SFSpeechRecognizer(locale: locale) else { continue }
      if candidate.supportsOnDeviceRecognition {
        foundOnDevice = true
        if candidate.isAvailable {
          return (candidate, nil)
        }
      }
    }
    return (nil, unavailableMessage(hasOnDeviceSupport: foundOnDevice))
  }

  private static func unavailableMessage(hasOnDeviceSupport: Bool) -> String {
    if hasOnDeviceSupport {
      return
        "On-device speech is temporarily unavailable. Check Dictation under Keyboard in System Settings and try again."
    }
    return
      "On-device speech isn’t installed for this language. Enable Dictation under Keyboard in System Settings."
  }

  private func attachRecognizer(_ next: SFSpeechRecognizer) {
    recognizer?.delegate = nil
    recognizer = next
    recognizerLocale = next.locale
    next.delegate = recognizerDelegate
  }

  fileprivate func handleAvailability(_ available: Bool, sourceID: ObjectIdentifier) {
    guard active, let recognizer, ObjectIdentifier(recognizer) == sourceID else { return }
    let sessionToken = token
    if !available {
      awaitingAvailability = true
      if unavailableSince == nil { unavailableSince = Date() }
      feed.beginBuffering()
      restart?.cancel()
      restart = nil
      status?("Speech recognition is temporarily unavailable — waiting to resume…")
      waitForAvailability(sessionToken: sessionToken)
      return
    }
    let wasWaiting = awaitingAvailability
    awaitingAvailability = false
    unavailableSince = nil
    availabilityTask?.cancel()
    availabilityTask = nil
    serviceRetries = 0
    recoveryBackoffUntil = .distantPast
    if wasWaiting { status?("Listening…") }
    if !sleeping && job == nil && restart == nil && audioRestart == nil {
      nextPhrase()
    }
  }

  private func waitForAvailability(sessionToken: UUID) {
    awaitingAvailability = true
    if unavailableSince == nil { unavailableSince = Date() }
    guard availabilityTask == nil else { return }
    availabilityTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        guard !Task.isCancelled, let self, self.active, self.token == sessionToken else { return }
        guard !self.sleeping else { continue }
        if self.usesMicrophone, let message = Self.currentPermissionError() {
          self.failAndStop(message)
          return
        }
        let lookup = Self.makeRecognizer(preferring: self.recognizerLocale)
        if let recovered = lookup.recognizer {
          self.attachRecognizer(recovered)
          self.needsRecognizerRefresh = false
          self.awaitingAvailability = false
          self.unavailableSince = nil
          self.availabilityTask = nil
          self.serviceRetries = 0
          self.recoveryBackoffUntil = .distantPast
          self.status?("Listening…")
          if self.audioRestart == nil && self.job == nil && self.restart == nil {
            self.nextPhrase()
          }
          return
        }
        if let since = self.unavailableSince,
          Date().timeIntervalSince(since) >= Self.availabilityTimeoutSeconds
        {
          self.failAndStop(lookup.error ?? Self.unavailableMessage(hasOnDeviceSupport: false))
          return
        }
      }
    }
  }

  // MARK: - Error recovery

  private func handleRecognitionError(
    _ err: NSError, phrase id: UUID, sessionToken: UUID
  ) {
    job = nil
    if usesMicrophone, let message = Self.currentPermissionError() {
      failAndStop(message)
      return
    }
    let domain = err.domain
    let code = err.code
    let elapsed = Date().timeIntervalSince(began)

    if domain == "kAFAssistantErrorDomain" && code == 1700 {
      failAndStop(
        Self.currentPermissionError()
          ?? "Speech Recognition permission is required. Enable JetDive in System Settings → Privacy & Security → Speech Recognition."
      )
      return
    }
    if domain == "kLSRErrorDomain" && code == 102 {
      failAndStop(
        "On-device speech assets aren’t installed for this language. Enable Dictation under Keyboard in System Settings."
      )
      return
    }
    if domain == "kLSRErrorDomain" && code == 201 {
      failAndStop(
        "Dictation is disabled. Turn on Dictation under Keyboard in System Settings."
      )
      return
    }

    // Error 1110 ("no speech detected") is normal during quiet stretches; never fail on it.
    if code == 1110 {
      let delay: TimeInterval
      if elapsed > 3.0 {
        emptyFinals = 0
        delay = 0.12
      } else {
        emptyFinals += 1
        delay = min(2.0, 0.15 * pow(2.0, Double(min(emptyFinals - 1, 4))))
      }

      feed.beginBuffering()
      recoveryBackoffUntil = Date().addingTimeInterval(delay)
      guard flushPendingText(phrase: id, sessionToken: sessionToken) else { return }
      scheduleRestart(delay: delay, sessionToken: sessionToken)
      return
    }

    let isXPCError = domain == NSCocoaErrorDomain && [4097, 4099, 4101].contains(code)
    let isTransientSpeechError =
      [203, 209, 216, 300, 301, 1100, 1101, 1107].contains(code) || isXPCError || elapsed > 35.0
    if isTransientSpeechError {
      let refresh = [300, 1101, 1107].contains(code) || isXPCError || serviceRetries >= 1
      if refresh { needsRecognizerRefresh = true }
      if elapsed > 3.0 {
        serviceRetries = 0
      } else {
        serviceRetries += 1
      }
      let baseDelay = min(4.0, 0.15 * pow(2.0, Double(min(max(serviceRetries - 1, 0), 5))))
      let delay = code == 1100 ? max(0.3, baseDelay) : baseDelay
      feed.beginBuffering()

      if awaitingAvailability || recognizer?.isAvailable == false {
        guard flushPendingText(phrase: id, sessionToken: sessionToken) else { return }
        waitForAvailability(sessionToken: sessionToken)
        return
      }
      if serviceRetries > Self.maxServiceRetries {
        let lookup = Self.makeRecognizer(preferring: recognizerLocale)
        if lookup.recognizer == nil {
          failAndStop(lookup.error ?? Self.unavailableMessage(hasOnDeviceSupport: false))
        } else {
          failAndStop(
            "Speech recognition stopped (\(err.localizedDescription)). Check Dictation under Keyboard in System Settings."
          )
        }
        return
      }
      if serviceRetries == 2 { status?("Reconnecting speech recognition…") }
      recoveryBackoffUntil = Date().addingTimeInterval(delay)
      guard flushPendingText(phrase: id, sessionToken: sessionToken) else { return }
      scheduleRestart(delay: delay, sessionToken: sessionToken)
      return
    }

    // Retry unrecognized errors briefly before surfacing them, in case of a one-off OS glitch.
    if serviceRetries < 2 {
      serviceRetries += 1
      needsRecognizerRefresh = true
      let delay = 0.3 * Double(serviceRetries)
      feed.beginBuffering()
      recoveryBackoffUntil = Date().addingTimeInterval(delay)
      guard flushPendingText(phrase: id, sessionToken: sessionToken) else { return }
      scheduleRestart(delay: delay, sessionToken: sessionToken)
      return
    }

    failAndStop(err.localizedDescription)
  }

  private func flushPendingText(phrase id: UUID, sessionToken: UUID) -> Bool {
    let pendingText = lastText
    lastText = ""
    guard !pendingText.isEmpty && !sleeping else { return true }
    update?(pendingText, true)
    return active && token == sessionToken && phrase == id
  }

  private func scheduleRestart(delay: TimeInterval, sessionToken: UUID) {
    restart?.cancel()
    let expectedPhrase = phrase
    let nanos = UInt64(max(0.05, delay) * 1_000_000_000)
    restart = Task { [weak self] in
      try? await Task.sleep(nanoseconds: nanos)
      guard !Task.isCancelled, let self, self.active, self.token == sessionToken,
        self.phrase == expectedPhrase
      else { return }
      self.restart = nil
      self.recoveryBackoffUntil = .distantPast
      guard !self.sleeping, self.audioRestart == nil else { return }
      self.nextPhrase()
    }
  }

  private func startCapture(token id: UUID) async throws {
    stopCapture()
    let source = UUID()
    captureID = source
    feed.beginBuffering()
    let capture = MicrophoneCapture(feed: feed) { [weak self] level in
      Task { @MainActor [weak self] in
        guard let self, self.active, self.token == id, self.captureID == source else { return }
        self.meter?(level)
      }
    } interrupted: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.token == id, self.captureID == source, self.healthTask != nil else { return }
        self.scheduleAudioRecovery()
      }
    }
    self.capture = capture
    try await capture.start(
      allowBluetooth: UserDefaults.standard.bool(forKey: Self.bluetoothMicrophoneKey))
    // A running capture may still be negotiating the selected device.
    for _ in 0..<75 {
      guard active, token == id, captureID == source, !sleeping else { throw CancellationError() }
      if feed.streamStats().hasReceivedBuffer { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw Issue("The microphone opened but did not deliver audio.")
  }

  private func stopCapture() {
    captureID = nil
    capture?.stop()
    capture = nil
  }

  private func scheduleAudioRecovery() {
    guard active, usesMicrophone, !sleeping, audioRestart == nil else { return }
    let id = token
    let now = ProcessInfo.processInfo.systemUptime
    audioRecoveryAttempts.removeAll { now - $0 > 30 }
    guard audioRecoveryAttempts.count < Self.maxAudioRetries else {
      failAndStop("The microphone connection is unstable. Check your input device in System Settings → Sound.")
      return
    }
    audioRecoveryAttempts.append(now)
    restart?.cancel()
    restart = nil
    let words = lastText
    lastText = ""
    phrase = UUID()
    feed.beginBuffering()
    job?.cancel()
    job = nil
    stopCapture()
    meter?(0)
    status?("Reconnecting…")
    let delay = [500, 1000, 2000][audioRecoveryAttempts.count - 1]
    audioRestart = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(delay))
      guard !Task.isCancelled, let self, self.active, self.token == id, !self.sleeping else { return }
      do {
        if let message = Self.currentPermissionError() { throw Issue(message) }
        try await self.startCapture(token: id)
        guard !Task.isCancelled, self.active, self.token == id, !self.sleeping else { return }
        self.audioRestart = nil
        self.recoveryBackoffUntil = .distantPast
        self.startHealthMonitor(token: id)
        self.nextPhrase()
        if self.job != nil { self.status?("Listening…") }
      } catch {
        guard !Task.isCancelled, self.active, self.token == id, !self.sleeping else { return }
        self.audioRestart = nil
        if error is AudioSetupError || Self.currentPermissionError() != nil {
          self.failAndStop(Self.actionableAudioError(error))
        } else {
          self.scheduleAudioRecovery()
        }
      }
    }
    if !words.isEmpty { update?(words, true) }
  }

  private static func actionableAudioError(_ error: Error) -> String {
    if let setup = error as? AudioSetupError, let description = setup.errorDescription {
      return description
    }
    return
      "Microphone audio stopped (\(error.localizedDescription)). Check your input device in System Settings → Sound."
  }

  // MARK: - Sleep / wake and health watchdog

  private func installWorkspaceObservers(token id: UUID) {
    removeWorkspaceObservers()
    let center = NSWorkspace.shared.notificationCenter
    sleepObserver = center.addObserver(
      forName: NSWorkspace.willSleepNotification, object: nil, queue: nil
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self, self.active, self.token == id, self.usesMicrophone else { return }
        self.handleSleep()
      }
    }
    wakeObserver = center.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self, self.active, self.token == id, self.usesMicrophone else { return }
        self.handleWake()
      }
    }
  }

  private func removeWorkspaceObservers() {
    let center = NSWorkspace.shared.notificationCenter
    if let sleepObserver {
      center.removeObserver(sleepObserver)
      self.sleepObserver = nil
    }
    if let wakeObserver {
      center.removeObserver(wakeObserver)
      self.wakeObserver = nil
    }
  }

  private func handleSleep() {
    guard !sleeping else { return }
    sleeping = true
    restart?.cancel()
    restart = nil
    audioRestart?.cancel()
    audioRestart = nil
    availabilityTask?.cancel()
    availabilityTask = nil
    phrase = UUID()
    lastText = ""
    let oldJob = job
    job = nil
    feed.beginBuffering()
    oldJob?.cancel()
    feed.clear()
    stopCapture()
    recognizer?.delegate = nil
    recognizer = nil
    needsRecognizerRefresh = true
    awaitingAvailability = false
    unavailableSince = nil
    status?("Waiting for Mac to wake…")
  }

  private func handleWake() {
    guard sleeping else { return }
    sleeping = false
    audioRecoveryAttempts.removeAll()
    serviceRetries = 0
    emptyFinals = 0
    recoveryBackoffUntil = .distantPast
    needsRecognizerRefresh = true
    scheduleAudioRecovery()
  }

  private func startHealthMonitor(token id: UUID) {
    healthTask?.cancel()
    healthTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        guard !Task.isCancelled, let self, self.active, self.token == id else { return }
        guard !self.sleeping else { continue }
        if self.usesMicrophone {
          if let message = Self.currentPermissionError() {
            self.failAndStop(message)
            return
          }
          if self.audioRestart == nil,
            Date().timeIntervalSince(self.feed.streamStats().lastBufferAt) > Self.audioStallThresholdSeconds
          {
            self.scheduleAudioRecovery()
            continue
          }
        }
        // Proactively rotate idle recognition tasks before Apple's ~1 minute limit.
        if self.job != nil, self.lastText.isEmpty, self.restart == nil, self.audioRestart == nil,
          !self.awaitingAvailability,
          Date().timeIntervalSince(self.began) > Self.idlePhraseRotationSeconds
        {
          self.nextPhrase()
        }
      }
    }
  }

  private func failAndStop(_ message: String) {
    let callback = failure
    stop()
    callback?(message)
  }
}
