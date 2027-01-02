import AppKit
import ApplicationServices
import Carbon
import CryptoKit

/// Native visible-UI and Accessibility automation for Discord desktop on macOS.
/// Uses only standard macOS Accessibility and window APIs—never Discord internal
/// APIs, tokens, credentials, browser injection, or automated sign-in.
/// Callers own explicit user authorization before invoking `send(_:)`.
enum Discord {
  static let bundleIdentifiers: Set<String> = [
    "com.hnc.Discord",
    "com.hnc.DiscordPTB",
    "com.hnc.DiscordCanary",
  ]
  static let maxTargetLength = 100
  static let maxMessageCharacters = 2000
  static let maxMessageUTF8Bytes = 8000
  static let defaultCooldownSeconds: TimeInterval = 300
  static let defaultUnverifiedCooldownSeconds: TimeInterval = 600

  private static let orderedBundleIDs = [
    "com.hnc.Discord",
    "com.hnc.DiscordPTB",
    "com.hnc.DiscordCanary",
  ]

  // MARK: - Public Types

  enum ChannelKind: String, Codable, Equatable, Sendable {
    case channel
    case directMessage
    case unknown
  }

  enum ChannelMatchKind: String, Equatable, Sendable {
    case server
    case channel
  }

  enum MatchRank: Int, Comparable, Equatable, Sendable {
    case normalized = 1
    case exact = 2
    static func < (lhs: MatchRank, rhs: MatchRank) -> Bool { lhs.rawValue < rhs.rawValue }
  }

  struct Target: Equatable, Hashable, Codable, Sendable {
    let server: String?
    let channel: String?

    init(server: String? = nil, channel: String? = nil) throws {
      let cleanServer = try server.map { raw -> String in
        guard let value = Discord.normalizeTargetComponent(raw, stripLeadingHash: false) else {
          throw Issue("Provide a valid Discord server name (no control characters, max 100 chars).")
        }
        return value
      }
      let cleanChannel = try channel.map { raw -> String in
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.hasPrefix("@") else {
          throw Issue("Use a server channel name (for example #general), not a @mention or DM.")
        }
        guard let value = Discord.normalizeTargetComponent(trimmed, stripLeadingHash: true) else {
          throw Issue("Provide a valid Discord channel name (no control characters, max 100 chars).")
        }
        return value
      }
      guard cleanServer != nil || cleanChannel != nil else {
        throw Issue("Specify a Discord server, channel, or both.")
      }
      self.server = cleanServer
      self.channel = cleanChannel
    }

    var displayName: String {
      switch (server, channel) {
      case (let s?, let c?): return "\(s) / #\(c)"
      case (nil, let c?): return "#\(c)"
      case (let s?, nil): return s
      case (nil, nil): return "Discord"
      }
    }

    func matches(
      server candidateServer: String?,
      channel candidateChannel: String?,
      channelKind: ChannelKind
    ) -> Bool {
      if let server {
        guard let candidateServer, Discord.equalsIgnoringCase(server, candidateServer) else {
          return false
        }
      }
      if let channel {
        guard channelKind == .channel,
          let candidateChannel,
          Discord.equalsIgnoringCase(channel, candidateChannel)
        else { return false }
      }
      return true
    }
  }

  struct SendRequest: Equatable, Sendable {
    let text: String
    let expectedTarget: Target?

    init(text: String, expectedTarget: Target? = nil) throws {
      self.text = try Discord.validateMessageText(text)
      self.expectedTarget = expectedTarget
    }
  }

  enum Command: Equatable, Sendable {
    case navigate(Target)
    case send(SendRequest)
  }

  struct Snapshot: Equatable, Sendable {
    let pid: pid_t
    let bundleIdentifier: String
    let windowTitle: String
    let server: String?
    let channel: String?
    let channelKind: ChannelKind
    let composerLabel: String?
    let composerTarget: String?
    let composerServer: String?
    let composerChannelKind: ChannelKind
    let composerEnabled: Bool
    let composerReadable: Bool
    let composerEmpty: Bool
    let isComposerFocused: Bool
    let isSecureContext: Bool
    let isModal: Bool
    let isAuthScreen: Bool
    let isAutocompleteVisible: Bool
    let hasErrorBanner: Bool
    let timestamp: Date

    var destinationMatchesComposer: Bool {
      guard let titleTarget = channel, let composerTarget, !composerTarget.isEmpty else {
        return false
      }
      guard Discord.equalsIgnoringCase(titleTarget, composerTarget) else { return false }
      if channelKind != .unknown && composerChannelKind != .unknown {
        guard channelKind == composerChannelKind else { return false }
      }
      if let server, let composerServer {
        guard Discord.equalsIgnoringCase(server, composerServer) else { return false }
      }
      return true
    }

    var destinationDisplay: String {
      let targetLabel: String
      if let channel, !channel.isEmpty {
        targetLabel = channelKind == .directMessage ? "@\(channel)" : "#\(channel)"
      } else if let composerTarget, !composerTarget.isEmpty {
        targetLabel =
          composerChannelKind == .directMessage ? "@\(composerTarget)" : "#\(composerTarget)"
      } else {
        targetLabel = Discord.stripUnreadPrefix(Discord.stripDiscordSuffix(windowTitle))
      }
      let resolvedServer = server ?? composerServer
      if let resolvedServer, !resolvedServer.isEmpty {
        return "\(resolvedServer) / \(targetLabel)"
      }
      return targetLabel.isEmpty ? "Discord" : targetLabel
    }
  }

  /// Captures a verified destination snapshot without retaining live AXUIElements.
  struct PreparedSend: Equatable, Sendable {
    let requestID: UUID
    let text: String
    let textSHA256: String
    let destinationKey: String
    let pid: pid_t
    let bundleIdentifier: String
    let normalizedWindowTitle: String
    let windowTitle: String
    let server: String?
    let channel: String?
    let channelKind: ChannelKind
    let composerLabel: String
    let composerTarget: String
    let composerFingerprint: String
    let expectedTarget: Target?
    let preparedAt: Date

    var destinationDisplay: String {
      let label = channelKind == .directMessage ? "@\(composerTarget)" : "#\(composerTarget)"
      if let server, !server.isEmpty { return "\(server) / \(label)" }
      return label
    }
  }

  enum NavigationStatus: String, Equatable, Sendable {
    case alreadyAtDestination
    case verified
    case dispatched
  }

  struct NavigationResult: Equatable, Sendable {
    let status: NavigationStatus
    let target: Target
    let method: String
    let windowTitle: String
    let server: String?
    let channel: String?
    let composerLabel: String?
    let summary: String

    var isVerified: Bool { status == .alreadyAtDestination || status == .verified }
  }

  enum ReceiptState: String, Codable, Equatable, Sendable {
    case insertingText
    case textNotConfirmed
    case textConfirmed
    case dispatchingReturn
    case dispatched
    case composerCleared

    var blocksRetry: Bool {
      switch self {
      case .insertingText, .textNotConfirmed, .textConfirmed, .dispatchingReturn, .dispatched,
        .composerCleared:
        return true
      }
    }

    var isActiveMutation: Bool {
      self == .insertingText || self == .dispatchingReturn
    }

    var isReturnDispatched: Bool {
      self == .dispatchingReturn || self == .dispatched || self == .composerCleared
    }
  }

  struct SendReceipt: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let destinationKey: String
    let destinationDisplay: String
    let textSHA256: String
    let textLength: Int
    let pid: pid_t
    let bundleIdentifier: String
    var state: ReceiptState
    let createdAt: Date
    var updatedAt: Date
    var note: String

    var isTerminalDispatched: Bool { state.isReturnDispatched }
  }

  enum SendVerification: String, Equatable, Sendable {
    case composerCleared
    case dispatched
  }

  struct SendResult: Equatable, Sendable {
    let receipt: SendReceipt
    let status: SendVerification
    let isComposerCleared: Bool
    /// Always false: JetDive never reads Discord's API or message history to confirm delivery.
    let isDeliveryVerified: Bool
    let summary: String
  }

  enum DuplicateError: LocalizedError, Equatable {
    case requestAlreadyUsed(UUID)
    case inFlight(destinationDisplay: String, state: ReceiptState)
    case recentUnverified(destinationDisplay: String, state: ReceiptState, ageSeconds: Int)
    case recentComposerCleared(destinationDisplay: String, ageSeconds: Int)

    var errorDescription: String? {
      switch self {
      case .requestAlreadyUsed(let id):
        return
          "This Discord send request (\(String(id.uuidString.prefix(8)))) was already dispatched. Create a new request if you intend to send again."
      case .inFlight(let destination, _):
        return
          "A send to \(destination) is already in progress. Check Discord before trying again."
      case .recentUnverified(let destination, let state, let age):
        let reason: String
        switch state {
        case .textNotConfirmed, .textConfirmed:
          reason = "text was entered but not confirmed sent"
        default:
          reason = "send was dispatched without confirmation"
        }
        return
          "Blocked duplicate send to \(destination) (\(reason) \(age)s ago). Check the conversation before retrying."
      case .recentComposerCleared(let destination, let age):
        return
          "Blocked duplicate send to \(destination) (the same message cleared the composer \(age)s ago). Check Discord before sending it again."
      }
    }
  }

  /// In-memory receipt store keyed by request ID and SHA-256 hash of (destination, text).
  /// Never stores plaintext message bodies.
  @MainActor final class ReceiptStore {
    static let shared = ReceiptStore()

    private let cooldownSeconds: TimeInterval
    private let unverifiedCooldownSeconds: TimeInterval
    private let maxEntries: Int
    private let now: () -> Date
    private var entries = [UUID: SendReceipt]()
    private var order = [UUID]()
    private var usedRequestIDs = Set<UUID>()
    private var usedOrder = [UUID]()

    init(
      cooldownSeconds: TimeInterval = Discord.defaultCooldownSeconds,
      unverifiedCooldownSeconds: TimeInterval = Discord.defaultUnverifiedCooldownSeconds,
      maxEntries: Int = 200,
      now: @escaping () -> Date = Date.init
    ) {
      self.cooldownSeconds = max(0, cooldownSeconds)
      self.unverifiedCooldownSeconds = max(cooldownSeconds, unverifiedCooldownSeconds)
      self.maxEntries = max(1, maxEntries)
      self.now = now
    }

    func checkEligible(
      requestID: UUID,
      destinationKey: String,
      destinationDisplay: String,
      textSHA256: String
    ) throws {
      if usedRequestIDs.contains(requestID) {
        throw DuplicateError.requestAlreadyUsed(requestID)
      }
      let currentTime = now()
      for id in order.reversed() {
        guard let existing = entries[id],
          existing.destinationKey == destinationKey,
          existing.textSHA256 == textSHA256
        else { continue }
        if existing.state.isActiveMutation {
          throw DuplicateError.inFlight(destinationDisplay: destinationDisplay, state: existing.state)
        }
        let age = max(0, currentTime.timeIntervalSince(existing.updatedAt))
        if existing.state == .composerCleared {
          if age < cooldownSeconds {
            throw DuplicateError.recentComposerCleared(
              destinationDisplay: destinationDisplay, ageSeconds: Int(age))
          }
        } else if existing.state.blocksRetry && age < unverifiedCooldownSeconds {
          throw DuplicateError.recentUnverified(
            destinationDisplay: destinationDisplay, state: existing.state, ageSeconds: Int(age))
        }
      }
    }

    func begin(
      requestID: UUID,
      destinationKey: String,
      destinationDisplay: String,
      textSHA256: String,
      textLength: Int,
      pid: pid_t,
      bundleIdentifier: String
    ) throws -> SendReceipt {
      try checkEligible(
        requestID: requestID,
        destinationKey: destinationKey,
        destinationDisplay: destinationDisplay,
        textSHA256: textSHA256)
      let ts = now()
      let receipt = SendReceipt(
        id: requestID,
        destinationKey: destinationKey,
        destinationDisplay: destinationDisplay,
        textSHA256: textSHA256,
        textLength: textLength,
        pid: pid,
        bundleIdentifier: bundleIdentifier,
        state: .insertingText,
        createdAt: ts,
        updatedAt: ts,
        note: "Inserting exact text into composer.")
      entries[requestID] = receipt
      order.append(requestID)
      usedRequestIDs.insert(requestID)
      usedOrder.append(requestID)
      prune()
      return receipt
    }

    @discardableResult
    func update(_ id: UUID, state: ReceiptState, note: String) -> SendReceipt? {
      guard var receipt = entries[id] else { return nil }
      receipt.state = state
      receipt.updatedAt = now()
      receipt.note = note
      entries[id] = receipt
      return receipt
    }

    func receipt(for id: UUID) -> SendReceipt? { entries[id] }
    func allReceipts() -> [SendReceipt] { order.compactMap { entries[$0] } }

    /// Clears a prior non-active receipt so a user who checked Discord can deliberately retry.
    /// Does not permit replaying the same `requestID`.
    func acknowledgeManualCheck(id: UUID) {
      guard let receipt = entries[id], !receipt.state.isActiveMutation else { return }
      entries.removeValue(forKey: id)
      order.removeAll { $0 == id }
    }

    func reset() {
      entries.removeAll()
      order.removeAll()
      usedRequestIDs.removeAll()
      usedOrder.removeAll()
    }

    private func prune() {
      while order.count > maxEntries {
        guard
          let index = order.firstIndex(where: { id in
            entries[id]?.state.isActiveMutation != true
          })
        else { break }
        let removed = order.remove(at: index)
        entries.removeValue(forKey: removed)
      }
      let maxUsed = max(maxEntries * 4, 256)
      while usedOrder.count > maxUsed {
        let removed = usedOrder.removeFirst()
        if entries[removed] == nil {
          usedRequestIDs.remove(removed)
        }
      }
    }
  }

  // MARK: - App Resolution

  static func isDiscord(_ app: NSRunningApplication?) -> Bool {
    guard let id = app?.bundleIdentifier else { return false }
    return bundleIdentifiers.contains(id)
  }

  private static func runningApp(preferred: NSRunningApplication? = nil) -> NSRunningApplication? {
    if let preferred, isDiscord(preferred), !preferred.isTerminated {
      return preferred
    }
    let matches = NSWorkspace.shared.runningApplications.filter {
      isDiscord($0) && !$0.isTerminated
    }
    return matches.count == 1 ? matches[0] : nil
  }

  static func resolveApp(preferred: NSRunningApplication? = nil) throws -> NSRunningApplication {
    if let preferred, isDiscord(preferred), !preferred.isTerminated {
      return preferred
    }
    let matches = NSWorkspace.shared.runningApplications.filter {
      isDiscord($0) && !$0.isTerminated
    }
    if matches.isEmpty {
      throw Issue("Discord isn’t running. Open Discord first and try again.")
    }
    guard matches.count == 1 else {
      throw Issue("Multiple Discord apps are running. Bring the intended Discord window to the front and retry.")
    }
    return matches[0]
  }

  // MARK: - Pure Validation & Parsing

  static func normalizeTargetComponent(_ raw: String, stripLeadingHash: Bool) -> String? {
    var value = stripInvisible(raw).trimmingCharacters(in: .whitespacesAndNewlines)
    if stripLeadingHash && value.hasPrefix("#") {
      value = String(value.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard !value.isEmpty, value.count <= maxTargetLength,
      !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    else { return nil }
    return value
  }

  static func validateMessageText(_ text: String) throws -> String {
    guard !text.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw Issue("Message text can’t be empty.")
    }
    guard text.count <= maxMessageCharacters, text.utf8.count <= maxMessageUTF8Bytes else {
      throw Issue("Discord message exceeds the 2,000 character limit.")
    }
    guard !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
      throw Issue(
        "Discord send only accepts single-line text without control characters or line breaks.")
    }
    return text
  }

  static func sha256Hex(_ text: String) -> String {
    let digest = SHA256.hash(data: Data(text.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  static func destinationKey(
    bundleIdentifier: String,
    server: String?,
    channel: String,
    channelKind: ChannelKind
  ) -> String {
    let normServer = (server ?? "").lowercased()
    let normChannel = channel.lowercased()
    return "\(bundleIdentifier.lowercased())|\(normServer)|\(channelKind.rawValue)|\(normChannel)"
  }

  /// Parses explicit user-authorized Discord navigation and send phrases.
  /// Supports `:` as well as ` saying ` / ` that says `, preserving exact message text verbatim.
  static func parse(_ input: String, active: Bool = false) -> Command? {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let stripped = Desktop.commandText(trimmed)
    if let send = parseSend(stripped, active: active) ?? parseInlineSend(stripped, active: active) {
      return .send(send)
    }
    if let target = parseNavigation(stripped, active: active) { return .navigate(target) }
    return nil
  }

  static func isMessageCommand(_ text: String, active: Bool) -> Bool {
    let command = Desktop.commandText(text)
    guard command.range(
      of: #"(?i)^(?:(?:in |on )?discord[ ,]+)?(?:send|post|reply)\b"#,
      options: .regularExpression) != nil
    else { return false }
    return active || command.range(of: #"(?i)\bdiscord\b"#, options: .regularExpression) != nil
  }

  private static func parseInlineSend(_ text: String, active: Bool) -> SendRequest? {
    let prefix = #"(?i)^(?:(?:in |on )?discord[ ,]+)?(?:send|post|reply with)\s+"#
    guard let command = text.range(of: prefix, options: .regularExpression) else { return nil }
    let rest = String(text[command.upperBound...])
    let location = #"(?:here|(?:in|to) (?:this|the) (?:discord )?(?:chat|channel|conversation)|(?:in|on) discord)"#
    let suffix = #"(?i)\s+\#(location)(?: on my behalf)?[.!?]*$"#
    let destination = rest.range(of: suffix, options: .regularExpression)
    let explicitDiscord = text[..<command.upperBound].lowercased().contains("discord")
      || destination.map { rest[$0].lowercased().contains("discord") } == true
    guard active || explicitDiscord else { return nil }

    var body = destination.map { String(rest[..<$0.lowerBound]) } ?? rest
    body = body.replacingOccurrences(
      of: #"(?i)^here[:,]?\s+"#, with: "", options: .regularExpression)
    if let envelope = body.wholeMatch(of: try! Regex(#"[“"](.+)[”"]"#)),
      let quoted = envelope[1].substring
    {
      return try? SendRequest(text: String(quoted))
    }

    // An unnamed recipient, existing content or another app needs an explicit destination or literal.
    let ambiguous = #"(?i)^(?:a |an |the |my |this |that |these |those )?(?:message|text|file|photo|video|attachment|draft|reply|email|link)\b|^(?:a|an|the|my|it|me|us|him|her|them|this|that|these|those|here|to|in|on|via|with)(?:[[:punct:]]*$|\s)|\s+(?:to|in|on|via)\s+|\b(?:and then|then|on my behalf)\b"#
    guard !body.hasPrefix("#"), !body.hasPrefix("@"),
      body.range(of: ambiguous, options: .regularExpression) == nil
    else { return nil }
    return try? SendRequest(text: body)
  }

  private static func splitSend(_ text: String) -> (head: String, body: String)? {
    let separators = [" that says ", " saying ", ":"]
    var bestRange: Range<String.Index>?
    var bestSeparator = ""
    for separator in separators {
      if let range = text.range(of: separator, options: .caseInsensitive) {
        if bestRange == nil || range.lowerBound < bestRange!.lowerBound {
          bestRange = range
          bestSeparator = separator
        }
      }
    }
    guard let range = bestRange else { return nil }
    let head = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
    let rawTail = text[range.upperBound...]
    let body: String
    if bestSeparator == ":" && rawTail.hasPrefix(" ") {
      body = String(rawTail.dropFirst())
    } else {
      body = String(rawTail)
    }
    return (head, body)
  }

  private static func parseSend(_ text: String, active: Bool) -> SendRequest? {
    guard let parts = splitSend(text) else { return nil }
    let head = parts.head
    let body = parts.body
    let lowerHead = head.lowercased()
    if head.isEmpty || lowerHead.contains("://") { return nil }

    // Reject negated or informational queries.
    for blocked in ["tell me", "how to", "explain", "don't", "do not", "never "] {
      if lowerHead.hasPrefix(blocked) { return nil }
    }

    // Direct current-composer sends explicitly naming Discord.
    let currentDiscordHeads = [
      "send in discord",
      "send message in discord",
      "send a message in discord",
      "send on discord",
      "send message on discord",
      "send a message on discord",
      "send a message here in discord",
      "send a message here on discord",
      "send message here in discord",
      "send message here on discord",
      "send here in discord",
      "send here on discord",
      "send in this chat in discord",
      "send in this chat on discord",
      "send message in this chat in discord",
      "send message in this chat on discord",
      "send a message in this chat in discord",
      "send a message in this chat on discord",
      "discord send",
      "discord send message",
      "discord send a message",
      "in discord send",
      "in discord send message",
      "in discord send a message",
      "in discord send a message here",
      "in discord send a message in this chat",
      "on discord send",
      "on discord send message",
      "on discord send a message",
      "on discord send a message here",
      "on discord send a message in this chat",
      "in discord, send",
      "on discord, send",
      "in discord, send a message",
      "on discord, send a message",
      "in discord, send a message here",
      "on discord, send a message here",
      "in discord, send a message in this chat",
      "on discord, send a message in this chat",
    ]
    if currentDiscordHeads.contains(lowerHead) {
      return try? SendRequest(text: body, expectedTarget: nil)
    }

    // Current-composer send when Discord is already frontmost.
    if active
      && [
        "send here", "send message here", "send a message here",
        "send in this chat", "send message in this chat", "send a message in this chat",
        "send in this channel", "send message in this channel", "send a message in this channel",
        "send a message",
      ].contains(lowerHead)
    {
      return try? SendRequest(text: body, expectedTarget: nil)
    }

    // Destination-asserted Discord sends:
    // "send to #general in Test Server on discord: ..."
    // "send a message to #general saying ..." (when active)
    // "send to Test Server / #general in discord: ..."
    // "in discord send to #general: ..."
    let patterns: [(String, Bool)] = [
      (#"(?i)^send(?: (?:a )?message)?(?: to| in) (.+?) (?:in|on) discord$"#, false),
      (#"(?i)^(?:in|on) discord,? send(?: (?:a )?message)?(?: to| in) (.+)$"#, false),
      (#"(?i)^discord send(?: (?:a )?message)?(?: to| in) (.+)$"#, false),
      (#"(?i)^send(?: (?:a )?message)?(?: to| in) (.+)$"#, true),
    ]
    for (pattern, requiresActive) in patterns {
      if requiresActive && !active { continue }
      guard let regex = try? Regex(pattern),
        let match = head.wholeMatch(of: regex),
        let rawDest = match[1].substring
      else { continue }
      let destText = String(rawDest).trimmingCharacters(in: .whitespaces)
      // Avoid intercepting iMessage/email/phone requests when Discord happens to be frontmost.
      if requiresActive {
        if destText.contains("@") || destText.hasPrefix("+")
          || destText.lowercased().contains("imessage")
          || destText.lowercased().contains("slack")
          || destText.lowercased().contains("teams")
        {
          continue
        }
        guard isExplicitActiveClause(destText) else { continue }
      }
      if let target = parseTargetClause(destText) {
        return try? SendRequest(text: body, expectedTarget: target)
      }
    }
    return nil
  }

  private static func isExplicitActiveClause(_ clause: String) -> Bool {
    let lower = clause.lowercased()
    let nonDiscordServers = [
      "web server", "local server", "ssh server", "http server", "file server", "mail server",
      "proxy server", "database server",
    ]
    if nonDiscordServers.contains(where: lower.hasSuffix) { return false }
    return clause.hasPrefix("#")
      || clause.contains(" / #")
      || clause.contains(" > #")
      || lower.hasPrefix("channel ")
      || lower.hasPrefix("the channel ")
      || lower.hasPrefix("server ")
      || lower.hasPrefix("the server ")
      || lower.hasPrefix("my server ")
      || lower.hasSuffix(" server")
      || lower.hasSuffix(" servo")
      || lower.hasSuffix(" channel")
  }

  private static func parseNavigation(_ text: String, active: Bool) -> Target? {
    let cleaned = text.trimmingCharacters(in: CharacterSet(charactersIn: " .?!"))
    let lower = cleaned.lowercased()
    guard !lower.contains("://") else { return nil }
    // Refuse compound multi-step strings so navigation never silently drops a follow-on action.
    if lower.range(
      of: #"\b(?:and then|then|and) (?:send|type|click|press|post|reply|call|join|message|delete)\b"#,
      options: .regularExpression) != nil
    {
      return nil
    }
    if lower.contains(":") { return nil }

    let verb = #"(?:open|go to|switch to|navigate to|show|jump to)"#
    let patterns: [(String, Bool)] = [
      (#"(?i)^\#(verb) (.+?) (?:in|on) discord$"#, false),
      (#"(?i)^(?:in|on) discord,? \#(verb) (.+)$"#, false),
      (#"(?i)^discord \#(verb) (.+)$"#, false),
      (#"(?i)^\#(verb) (.+)$"#, true),
    ]
    for (pattern, requiresActive) in patterns {
      if requiresActive && !active { continue }
      guard let regex = try? Regex(pattern),
        let match = cleaned.wholeMatch(of: regex),
        let rawClause = match[1].substring
      else { continue }
      let clause = String(rawClause).trimmingCharacters(in: .whitespaces)
      if requiresActive && !isExplicitActiveClause(clause) { continue }
      if let target = parseTargetClause(clause) { return target }
    }
    return nil
  }

  private static func stripServerSpeechSuffix(_ raw: String) -> String {
    var value = raw.trimmingCharacters(in: .whitespaces)
    let lower = value.lowercased()
    let hasDeterminer = lower.hasPrefix("my ") || lower.hasPrefix("the ")
    let suffixPattern = hasDeterminer ? #"(?i)\s+(?:server|servo)$"# : #"(?i)\s+servo$"#
    if let range = value.range(of: suffixPattern, options: .regularExpression) {
      let stripped = String(value[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
      if !stripped.isEmpty { value = stripped }
      if hasDeterminer {
        for prefix in ["my ", "the "] where value.lowercased().hasPrefix(prefix) {
          let withoutPrefix = String(value.dropFirst(prefix.count)).trimmingCharacters(
            in: .whitespaces)
          if !withoutPrefix.isEmpty { value = withoutPrefix }
          break
        }
      }
    }
    return value
  }

  private static func parseTargetClause(_ raw: String) -> Target? {
    let clause = raw.trimmingCharacters(in: .whitespaces)
    guard !clause.isEmpty, !clause.hasPrefix("@") else { return nil }
    let lower = clause.lowercased()
    if ["discord", "the discord", "discord app"].contains(lower) { return nil }

    // "server Test Server" / "my server Test Server"
    if let match = clause.wholeMatch(
      of: try! Regex(#"(?i)^(?:the |my )?server (.+)$"#)),
      let server = match[1].substring
    {
      return try? Target(server: String(server), channel: nil)
    }

    // "channel general in [my] Test Server [server|servo]" or "#general in Test Server"
    if let match = clause.wholeMatch(
      of: try! Regex(#"(?i)^(?:the )?(?:channel )?(#?[^\s#][^/]*?) (?:in|on) (?:(?:the |my )?server )?(.+)$"#)),
      let channel = match[1].substring,
      let server = match[2].substring
    {
      let rawServer = String(server).trimmingCharacters(in: .whitespaces)
      let c = String(channel).trimmingCharacters(in: .whitespaces)
      if rawServer.lowercased() == "discord" {
        return try? Target(server: nil, channel: c)
      }
      let s = stripServerSpeechSuffix(rawServer)
      if !s.isEmpty && !c.isEmpty && !c.lowercased().hasPrefix("server ") {
        return try? Target(server: s, channel: c)
      }
    }

    // "Test Server / #general" or "Test Server > #general"
    for separator in [" / ", " > "] {
      if let range = clause.range(of: separator) {
        let server = String(clause[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        let right = String(clause[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        let channel = right.replacingOccurrences(
          of: #"(?i)^(?:the )?channel "#, with: "", options: .regularExpression)
        if !server.isEmpty && !channel.isEmpty {
          return try? Target(server: server, channel: channel)
        }
      }
    }

    // "Test Server #general" (unambiguous because channel has leading #)
    if let match = clause.wholeMatch(of: try! Regex(#"^(.+?) (#[^\s#]+)$"#)),
      let server = match[1].substring,
      let channel = match[2].substring
    {
      return try? Target(server: String(server), channel: String(channel))
    }

    // "my lazy devs servo" / "lazy devs server" (handles voice recognition "servo" for "server")
    if let match = clause.wholeMatch(
      of: try! Regex(#"(?i)^(?:(?:my|the) )?([^#/>]+?) (?:server|servo)$"#)),
      let server = match[1].substring
    {
      let cleaned = String(server).trimmingCharacters(in: .whitespaces)
      if !cleaned.isEmpty {
        return try? Target(server: cleaned, channel: nil)
      }
    }

    if let match = clause.wholeMatch(
      of: try! Regex(#"(?i)^(?:the )?(.+?) channel$"#)),
      let channel = match[1].substring
    {
      return try? Target(channel: String(channel))
    }

    // "channel general" or "#general"
    if let match = clause.wholeMatch(
      of: try! Regex(#"(?i)^(?:the )?channel (.+)$"#)),
      let channel = match[1].substring
    {
      return try? Target(server: nil, channel: String(channel))
    }
    if clause.hasPrefix("#") && !clause.contains(" ") {
      return try? Target(server: nil, channel: clause)
    }

    return nil
  }

  // MARK: - Window, Composer & Label Parsing

  static func stripInvisible(_ text: String) -> String {
    text.unicodeScalars.filter { scalar in
      ![0x200B, 0x200C, 0x200D, 0xFEFF].contains(scalar.value)
    }.map(String.init).joined()
  }

  static func stripUnreadPrefix(_ text: String) -> String {
    var s = stripInvisible(text).trimmingCharacters(in: .whitespacesAndNewlines)
    let patterns = [
      #"^\([0-9]+\+?\)\s*"#,
      #"^[•●▪]\s*"#,
      #"^\*\s+"#,
    ]
    var changed = true
    while changed {
      changed = false
      for pattern in patterns {
        if let range = s.range(of: pattern, options: .regularExpression) {
          s.removeSubrange(range)
          s = s.trimmingCharacters(in: .whitespaces)
          changed = true
        }
      }
    }
    return s
  }

  static func stripDiscordSuffix(_ raw: String) -> String {
    var s = stripInvisible(raw).trimmingCharacters(in: .whitespacesAndNewlines)
    for suffix in [
      " - Discord PTB", " — Discord PTB", " - Discord Canary", " — Discord Canary",
      " - Discord", " — Discord", " | Discord PTB", " | Discord Canary", " | Discord",
    ] {
      if s.lowercased().hasSuffix(suffix.lowercased()) {
        s = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        break
      }
    }
    return s
  }

  static func parseWindowTitle(_ raw: String) -> (
    server: String?, channel: String?, channelKind: ChannelKind
  ) {
    var bare = stripUnreadPrefix(stripDiscordSuffix(raw))
    if let prefix = bare.range(
      of: #"(?i)^discord(?: ptb| canary)? \| "#, options: .regularExpression)
    {
      bare.removeSubrange(prefix)
    }
    guard !bare.isEmpty else { return (nil, nil, .unknown) }
    let nonChatTitles: Set<String> = [
      "discord", "discord ptb", "discord canary", "friends", "nitro", "shop", "settings",
      "message requests", "family center", "checking for updates", "updater", "discover",
    ]
    if nonChatTitles.contains(bare.lowercased()) { return (nil, nil, .unknown) }

    if bare.contains(" | ") {
      let parts = bare.components(separatedBy: " | ").map {
        $0.trimmingCharacters(in: .whitespaces)
      }.filter { !$0.isEmpty }
      if let first = parts.first {
        if first.hasPrefix("#") && first.count > 1 {
          let ch = String(first.dropFirst()).trimmingCharacters(in: .whitespaces)
          let server = parts.count >= 2 ? parts.last : nil
          if !ch.isEmpty { return (server, ch, .channel) }
        }
        if first.hasPrefix("@") && first.count > 1 {
          return (nil, String(first.dropFirst()), .directMessage)
        }
      }
      return (nil, nil, .unknown)
    }

    if bare.hasPrefix("#"), let sep = bare.range(of: " - ") {
      let ch = String(bare[bare.index(after: bare.startIndex)..<sep.lowerBound]).trimmingCharacters(
        in: .whitespaces)
      let server = String(bare[sep.upperBound...]).trimmingCharacters(in: .whitespaces)
      if !ch.isEmpty {
        return (server.isEmpty ? nil : server, ch, .channel)
      }
    }

    if bare.hasPrefix("#") {
      let channel = String(bare.dropFirst()).trimmingCharacters(in: .whitespaces)
      if !channel.isEmpty { return (nil, channel, .channel) }
    }
    if bare.hasPrefix("@") && bare.count > 1 {
      return (nil, String(bare.dropFirst()), .directMessage)
    }
    return (nil, nil, .unknown)
  }

  static func verifiedDM(_ title: String, composer: String?, kind: ChannelKind) -> String? {
    guard kind == .directMessage, let composer else { return nil }
    let name = stripUnreadPrefix(stripDiscordSuffix(title)).replacingOccurrences(
      of: #"(?i)^discord(?: ptb| canary)? \| "#, with: "", options: .regularExpression)
    return equalsIgnoringCase(name, composer) ? composer : nil
  }

  static func parseComposerLabel(_ raw: String) -> (
    target: String?, server: String?, channelKind: ChannelKind, readOnly: Bool
  ) {
    let label = stripInvisible(raw).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !label.isEmpty else { return (nil, nil, .unknown, false) }
    let lower = label.lowercased()
    if lower.contains("do not have permission to send")
      || lower.contains("read-only")
      || lower.contains("cannot send messages")
      || lower.hasPrefix("search")
      || lower.contains("find or start a conversation")
      || lower.contains("where would you like to go")
      || lower.hasPrefix("filter")
    {
      let isReadOnly =
        lower.contains("do not have permission to send")
        || lower.contains("read-only")
        || lower.contains("cannot send messages")
      return (nil, nil, .unknown, isReadOnly)
    }

    if let match = label.wholeMatch(
      of: try! Regex(#"(?i)^(?:message|send a message in) #\s*(.+?)(?: in (.+))?$"#)),
      let ch = match[1].substring
    {
      let server = match[2].substring.map { String($0).trimmingCharacters(in: .whitespaces) }
      let channel = String(ch).trimmingCharacters(in: .whitespaces)
      return (channel.isEmpty ? nil : channel, server?.isEmpty == true ? nil : server, .channel, false)
    }
    if let match = label.wholeMatch(of: try! Regex(#"(?i)^message (@.+)$"#)),
      let dm = match[1].substring
    {
      let name = String(dm.dropFirst()).trimmingCharacters(in: .whitespaces)
      return (name.isEmpty ? nil : name, nil, .directMessage, false)
    }
    return (nil, nil, .unknown, false)
  }

  static func isComposerValueEmpty(_ value: String?, placeholder: String?) -> Bool {
    guard let value else { return false }
    if value.isEmpty || value == "\n" { return true }
    if let placeholder, !placeholder.isEmpty, value == placeholder { return true }
    return false
  }

  static func composerMatchesExactText(
    _ rawValue: String?,
    expected: String,
    placeholder: String?
  ) -> Bool {
    guard let rawValue else { return false }
    let normalized = rawValue.replacingOccurrences(of: "\r\n", with: "\n")
    let stripped = normalized.hasSuffix("\n") ? String(normalized.dropLast()) : normalized
    if let placeholder, !placeholder.isEmpty, placeholder != expected, stripped == placeholder {
      return false
    }
    return stripped == expected
  }

  static func isVoiceOrStageLabel(_ raw: String) -> Bool {
    let lower = stripInvisible(raw).lowercased()
    let markers = [
      "voice channel", "stage channel", "video channel", "voice connected", "join voice",
      "connect to voice", "disconnect from voice", "mute microphone", "deafen",
      "channel settings", "edit channel", "create channel", "invite to channel",
      "server settings", "server boost", "add a server", "explore discoverable",
      "direct messages", "create dm", "threads browser",
    ]
    return markers.contains(where: lower.contains)
  }

  static func normalizedLabelForMatch(_ raw: String, kind: ChannelMatchKind) -> String {
    var s = stripUnreadPrefix(raw)
    if kind == .channel && s.hasPrefix("#") {
      s = String(s.dropFirst())
    }
    let prefixes = [
      "text channel, ", "text channel ", "announcement channel, ", "news channel, ",
      "unread, ", "muted, ", "locked, ",
    ]
    var changed = true
    while changed {
      changed = false
      let lower = s.lowercased()
      for prefix in prefixes where lower.hasPrefix(prefix) {
        s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        changed = true
      }
      if kind == .channel && s.hasPrefix("#") {
        s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
        changed = true
      }
    }
    let suffixPatterns = [
      #"(?i),\s*\d+\s+(?:unread|mentions?|notifications?)$"#,
      #"(?i),\s*(?:unread|muted|selected|active|text channel|announcement channel|news channel|rules channel|channel)$"#,
      #"(?i)\s*\((?:text channel|announcement channel|news channel|rules channel|selected|current|active|unread)\)$"#,
      #"(?i)\s+\d+\s+mentions?$"#,
      #"(?i)\s+unread$"#,
    ]
    changed = true
    while changed {
      changed = false
      for pattern in suffixPatterns {
        if let range = s.range(of: pattern, options: .regularExpression) {
          s.removeSubrange(range)
          s = s.trimmingCharacters(in: .whitespaces)
          changed = true
        }
      }
    }
    return s
  }

  static func matchSidebarCandidate(
    label: String,
    role: String,
    expected: String,
    kind: ChannelMatchKind
  ) -> MatchRank? {
    let allowedRoles: Set<String> = [
      "AXButton", "AXLink", "AXRow", "AXCell", "AXOutlineRow", "AXListItem",
      "AXMenuItem", "AXTab", "AXRadioButton", "AXGroup", "AXStaticText",
    ]
    guard allowedRoles.contains(role) else { return nil }
    let trimmed = stripInvisible(label).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !isVoiceOrStageLabel(trimmed) else { return nil }
    let target = kind == .channel ? (expected.hasPrefix("#") ? String(expected.dropFirst()) : expected) : expected
    let comparableRaw =
      kind == .channel && trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
    if equalsIgnoringCase(comparableRaw, target) { return .exact }
    let normalized = normalizedLabelForMatch(trimmed, kind: kind)
    if equalsIgnoringCase(normalized, target) { return .normalized }
    return nil
  }

  static func matchQuickSwitcherCandidate(labels: [String], target: Target) -> MatchRank? {
    let combined = labels.map { stripInvisible($0).trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard !combined.isEmpty else { return nil }
    let joined = combined.joined(separator: " | ")
    guard !isVoiceOrStageLabel(joined) else { return nil }
    // Avoid selecting DM rows when navigating to a server channel.
    if target.server != nil || target.channel != nil {
      if combined.contains(where: { $0.hasPrefix("@") }) { return nil }
    }
    if let channel = target.channel {
      let hasChannel = combined.contains { part in
        let norm = normalizedLabelForMatch(part, kind: .channel)
        if equalsIgnoringCase(norm, channel) { return true }
        return part.lowercased().hasPrefix("#" + channel.lowercased() + " ")
          || part.lowercased().hasPrefix("#" + channel.lowercased() + ",")
      }
      guard hasChannel else { return nil }
    }
    if let server = target.server {
      let hasServer = combined.contains { part in
        let norm = normalizedLabelForMatch(part, kind: .server)
        return equalsIgnoringCase(norm, server)
          || part.localizedCaseInsensitiveContains(", " + server)
          || part.localizedCaseInsensitiveContains(" | " + server)
      }
      guard hasServer else { return nil }
    }
    let exactMatch = combined.count == 1
      && target.server == nil
      && target.channel.map {
        equalsIgnoringCase(normalizedLabelForMatch(combined[0], kind: .channel), $0)
      } == true
    return exactMatch ? .exact : .normalized
  }

  static func isAuthScreenIndicator(
    windowTitle: String,
    labels: [String],
    hasComposer: Bool,
    hasSecureField: Bool
  ) -> Bool {
    if hasSecureField { return true }
    if hasComposer { return false }
    let authPhrases = [
      "log in", "login", "sign in", "welcome back", "enter your email or phone",
      "two-factor authentication", "multi-factor authentication", "verification code",
      "verify you are human", "hcaptcha", "captcha", "scan with discord mobile",
      "checking for updates", "downloading update",
    ]
    let lowerTitle = stripDiscordSuffix(windowTitle).lowercased()
    if authPhrases.contains(where: lowerTitle.contains) { return true }
    return labels.contains { label in
      let lower = label.lowercased()
      return authPhrases.contains(where: lower.contains)
    }
  }

  /// Splits text into chunks of at most `maxUnits` UTF-16 code units without breaking characters.
  static func safeUTF16Chunks(_ text: String, maxUnits: Int = 16) -> [String] {
    let limit = max(1, maxUnits)
    var chunks = [String]()
    var current = ""
    var count = 0
    for ch in text {
      let units = ch.utf16.count
      if units > limit {
        if !current.isEmpty {
          chunks.append(current)
          current = ""
          count = 0
        }
        var scalarChunk = ""
        var scalarUnits = 0
        for scalar in ch.unicodeScalars {
          let su = scalar.utf16.count
          if scalarUnits > 0 && scalarUnits + su > limit {
            chunks.append(scalarChunk)
            scalarChunk = ""
            scalarUnits = 0
          }
          scalarChunk.unicodeScalars.append(scalar)
          scalarUnits += su
        }
        if !scalarChunk.isEmpty { chunks.append(scalarChunk) }
        continue
      }
      if count > 0 && count + units > limit {
        chunks.append(current)
        current = ""
        count = 0
      }
      current.append(ch)
      count += units
    }
    if !current.isEmpty { chunks.append(current) }
    return chunks
  }

  private static func equalsIgnoringCase(_ a: String, _ b: String) -> Bool {
    stripInvisible(a).caseInsensitiveCompare(stripInvisible(b)) == .orderedSame
  }

  // MARK: - Live Accessibility Observation

  @MainActor static func observe(preferred: NSRunningApplication? = nil) async throws -> Snapshot {
    try Task.checkCancellation()
    guard AXIsProcessTrusted() else { throw Issue(Access.accessibility) }
    let app = try resolveApp(preferred: preferred)
    try await activateAndWait(app)
    let ctx = try captureContext(for: app)
    return ctx.snapshot
  }

  // MARK: - Navigation (Bounded, Focus-Verified)

  @MainActor static func navigate(
    to target: Target,
    preferred: NSRunningApplication? = nil,
    launchIfNeeded: Bool = false,
    allowQuickSwitcher: Bool = true,
    allowScreenText: Bool = false,
    animatePointer: Bool = true
  ) async throws -> NavigationResult {
    try Task.checkCancellation()
    guard AXIsProcessTrusted() else { throw Issue(Access.accessibility) }
    let app = try await acquireApp(preferred: preferred, launchIfNeeded: launchIfNeeded)
    try await activateAndWait(app)

    var ctx = try captureContext(for: app)
    try guardNavigable(ctx.snapshot)

    if matchesTarget(ctx.snapshot, target: target, window: ctx.window) {
      return NavigationResult(
        status: .alreadyAtDestination,
        target: target,
        method: "current",
        windowTitle: ctx.snapshot.windowTitle,
        server: ctx.snapshot.server,
        channel: ctx.snapshot.channel,
        composerLabel: ctx.snapshot.composerLabel,
        summary: "Already in Discord · \(ctx.snapshot.destinationDisplay).")
    }

    // Step 1: Switch server via visible server sidebar when needed.
    if let server = target.server, !serverMatches(ctx.snapshot, window: ctx.window, server: server) {
      let nodes = scanTree(root: ctx.window, skipMessages: true)
      let candidates = findSidebarCandidates(in: nodes, expected: server, kind: .server)
      if candidates.count > 1 {
        throw Issue(
          "Multiple Discord servers match “\(server)”. Use the full server name before navigating.")
      }
      if let serverNode = candidates.first {
        try await pressNode(
          serverNode, in: app, window: ctx.window, animatePointer: animatePointer)
        let confirmed = try await waitUntil(timeout: 2.4) {
          guard app.isActive, !app.isTerminated,
            let fresh = try? captureContext(for: app)
          else { return false }
          ctx = fresh
          return serverMatches(fresh.snapshot, window: fresh.window, server: server)
        }
        if !confirmed {
          return NavigationResult(
            status: .dispatched,
            target: target,
            method: "sidebar",
            windowTitle: ctx.snapshot.windowTitle,
            server: ctx.snapshot.server,
            channel: ctx.snapshot.channel,
            composerLabel: ctx.snapshot.composerLabel,
            summary:
              "Dispatched selection of server “\(server)” in Discord, but couldn’t verify the switch. Check Discord before retrying.")
        }
        if target.channel == nil {
          return NavigationResult(
            status: .verified,
            target: target,
            method: "sidebar",
            windowTitle: ctx.snapshot.windowTitle,
            server: ctx.snapshot.server,
            channel: ctx.snapshot.channel,
            composerLabel: ctx.snapshot.composerLabel,
            summary: "Verified Discord server “\(server)”.")
        }
      }
    } else if target.channel == nil, let server = target.server {
      return NavigationResult(
        status: .verified,
        target: target,
        method: "current",
        windowTitle: ctx.snapshot.windowTitle,
        server: ctx.snapshot.server ?? server,
        channel: ctx.snapshot.channel,
        composerLabel: ctx.snapshot.composerLabel,
        summary: "Verified Discord server “\(server)”.")
    }

    // Step 2: Switch channel via visible channel sidebar when server requirement is satisfied.
    if let channel = target.channel {
      let serverSatisfied =
        target.server.map { serverMatches(ctx.snapshot, window: ctx.window, server: $0) } ?? true
      if serverSatisfied {
        let nodes = scanTree(root: ctx.window, skipMessages: true)
        let candidates = findSidebarCandidates(
          in: nodes, expected: channel, kind: .channel, excludeServerRail: true)
        if candidates.count > 1 {
          throw Issue(
            "Multiple visible Discord channels match “#\(channel)”. Specify the server or select it manually.")
        }
        if let channelNode = candidates.first {
            try await pressNode(
            channelNode, in: app, window: ctx.window, animatePointer: animatePointer)
          let confirmed = try await waitUntil(timeout: 2.4) {
            guard app.isActive, !app.isTerminated,
              let fresh = try? captureContext(for: app)
            else { return false }
            ctx = fresh
            return matchesTarget(fresh.snapshot, target: target, window: fresh.window)
          }
          if confirmed {
            return NavigationResult(
              status: .verified,
              target: target,
              method: "sidebar",
              windowTitle: ctx.snapshot.windowTitle,
              server: ctx.snapshot.server,
              channel: ctx.snapshot.channel,
              composerLabel: ctx.snapshot.composerLabel,
              summary: "Verified Discord destination \(ctx.snapshot.destinationDisplay).")
          }
          return NavigationResult(
            status: .dispatched,
            target: target,
            method: "sidebar",
            windowTitle: ctx.snapshot.windowTitle,
            server: ctx.snapshot.server,
            channel: ctx.snapshot.channel,
            composerLabel: ctx.snapshot.composerLabel,
            summary:
              "Dispatched navigation to \(target.displayName), but Discord didn’t confirm the destination. Check Discord before retrying.")
        }
      }
    }

    // The sidebar path returns immediately if a selection is unverified.
    if allowQuickSwitcher {
      if let result = try await navigateViaQuickSwitcher(
        target: target, app: app, initialWindow: ctx.window, animatePointer: animatePointer)
      {
        return result
      }
    }

    // Step 4: Optional opt-in OCR fallback for channel name strictly in the left sidebar.
    if allowScreenText, let channel = target.channel {
      let serverSatisfied =
        target.server.map { serverMatches(ctx.snapshot, window: ctx.window, server: $0) } ?? true
      if serverSatisfied, CGPreflightScreenCaptureAccess(), !ctx.snapshot.isSecureContext,
        let frame = Control.bounds(ctx.window)
      {
        let sidebarMaxX = frame.minX + min(360, frame.width * 0.40)
        let sidebarMinX = frame.minX + 60
        let labels = try await WindowText.read(app.processIdentifier)
        try Task.checkCancellation()
        let matches = labels.filter { item in
          guard let pt = item.position, pt.x >= sidebarMinX, pt.x <= sidebarMaxX else {
            return false
          }
          return matchSidebarCandidate(
            label: item.title, role: "AXStaticText", expected: channel, kind: .channel) != nil
        }
        guard matches.count <= 1 else {
          throw Issue(
            "Multiple sidebar labels match “#\(channel)”. Select the channel manually in Discord.")
        }
        if let hit = matches.first {
          let pt = try await hit.validate(in: app)
          if animatePointer { try await PointerMotion.move(to: pt, in: app, label: hit.title) }
          _ = try await hit.validate(in: app)
          try hit.clickIfUnchanged(at: pt, in: app)
          let confirmed = try await waitUntil(timeout: 2.4) {
            guard app.isActive, !app.isTerminated,
              let fresh = try? captureContext(for: app)
            else { return false }
            ctx = fresh
            return matchesTarget(fresh.snapshot, target: target, window: fresh.window)
          }
          return NavigationResult(
            status: confirmed ? .verified : .dispatched,
            target: target,
            method: "screenText",
            windowTitle: ctx.snapshot.windowTitle,
            server: ctx.snapshot.server,
            channel: ctx.snapshot.channel,
            composerLabel: ctx.snapshot.composerLabel,
            summary: confirmed
              ? "Verified Discord destination \(ctx.snapshot.destinationDisplay)."
              : "Dispatched sidebar click for \(target.displayName), but Discord didn’t confirm the destination.")
        }
      }
    }

    throw Issue(
      "Couldn’t locate \(target.displayName) in Discord’s visible UI. Make sure Discord is signed in and the server/channel is visible.")
  }

  // MARK: - Prepare & Send Exact Text (Focus/Destination-Checked, Receipt-Guarded)

  /// Validates Discord focus, destination agreement, empty composer, and duplicate receipt rules.
  /// The caller's exact user-stated send command is the authorization; focus, destination,
  /// exact readback, autocomplete, and receipt guards remain enforced by `send(_:)`.
  @MainActor static func prepareSend(
    _ request: SendRequest,
    preferred: NSRunningApplication? = nil,
    receipts: ReceiptStore? = nil
  ) async throws -> PreparedSend {
    try Task.checkCancellation()
    guard AXIsProcessTrusted() else { throw Issue(Access.accessibility) }
    let store = receipts ?? .shared
    let app = try resolveApp(preferred: preferred)
    try await activateAndWait(app)

    let ctx = try captureContext(for: app)
    try validateSendSnapshot(ctx.snapshot, expectedTarget: request.expectedTarget)
    guard let composer = ctx.composer,
      let composerLabel = ctx.snapshot.composerLabel,
      let composerTarget = ctx.snapshot.composerTarget
    else {
      throw Issue("Couldn’t verify the Discord message composer. Focus the channel composer and retry.")
    }

    let resolvedChannel = ctx.snapshot.channel ?? composerTarget
    let resolvedServer = ctx.snapshot.server ?? ctx.snapshot.composerServer
    let resolvedKind =
      ctx.snapshot.channelKind != .unknown ? ctx.snapshot.channelKind : ctx.snapshot.composerChannelKind
    let destKey = destinationKey(
      bundleIdentifier: ctx.snapshot.bundleIdentifier,
      server: resolvedServer,
      channel: resolvedChannel,
      channelKind: resolvedKind)
    let hash = sha256Hex(request.text)
    let requestID = UUID()
    try store.checkEligible(
      requestID: requestID,
      destinationKey: destKey,
      destinationDisplay: ctx.snapshot.destinationDisplay,
      textSHA256: hash)

    return PreparedSend(
      requestID: requestID,
      text: request.text,
      textSHA256: hash,
      destinationKey: destKey,
      pid: app.processIdentifier,
      bundleIdentifier: ctx.snapshot.bundleIdentifier,
      normalizedWindowTitle: stripUnreadPrefix(ctx.snapshot.windowTitle),
      windowTitle: ctx.snapshot.windowTitle,
      server: resolvedServer,
      channel: resolvedChannel,
      channelKind: resolvedKind,
      composerLabel: composerLabel,
      composerTarget: composerTarget,
      composerFingerprint: elementFingerprint(composer),
      expectedTarget: request.expectedTarget,
      preparedAt: Date())
  }

  /// Sends exact user-authorized text after re-verifying window, focus, destination, composer
  /// emptiness, exact text readback, absence of autocomplete popups, and receipt eligibility.
  @MainActor static func send(
    _ prepared: PreparedSend,
    preferred: NSRunningApplication? = nil,
    receipts: ReceiptStore? = nil,
    animatePointer: Bool = true
  ) async throws -> SendResult {
    try Task.checkCancellation()
    guard AXIsProcessTrusted() else { throw Issue(Access.accessibility) }
    let receipts = receipts ?? .shared
    guard sha256Hex(prepared.text) == prepared.textSHA256 else {
      throw Issue("Prepared Discord message failed integrity verification. Nothing was sent.")
    }
    _ = try validateMessageText(prepared.text)

    let app = try resolveApp(preferred: preferred)
    guard app.processIdentifier == prepared.pid,
      app.bundleIdentifier == prepared.bundleIdentifier
    else {
      throw Issue("Discord changed or restarted before sending. Nothing was sent.")
    }
    try await activateAndWait(app)

    let initialCtx = try captureContext(for: app)
    try verifyPreparedMatch(initialCtx, against: prepared, requireEmptyComposer: true)
    guard let window = initialCtx.window as AXUIElement?,
      let composer = initialCtx.composer
    else {
      throw Issue("Discord composer isn’t available. Nothing was sent.")
    }

    // Ensure focus is explicitly inside the verified composer element before mutating it.
    if !initialCtx.snapshot.isComposerFocused {
      let focusResult = AXUIElementSetAttributeValue(composer, "AXFocused" as CFString, kCFBooleanTrue)
      if focusResult != .success, let point = Control.center(composer),
        let activeWindow = Control.attribute(prepared.pid, "AXFocusedWindow"), CFEqual(activeWindow, window) {
        let field = Control(element: composer, id: "composer", role: "TextArea",
          title: Control.name(composer), position: point)
        try field.clickIfUnchanged(at: point, in: app)
      }
      try await Task.sleep(nanoseconds: 100_000_000)
      try Task.checkCancellation()
      let refocused = try captureContext(for: app)
      guard CFEqual(refocused.window, window),
        let activeComposer = refocused.composer,
        CFEqual(activeComposer, composer),
        refocused.snapshot.isComposerFocused
      else {
        throw Issue("Couldn’t verify focus in the Discord message composer. Nothing was sent.")
      }
      try verifyPreparedMatch(refocused, against: prepared, requireEmptyComposer: true)
    }

    if animatePointer, let pt = Control.center(composer), Control.onScreen(pt) {
      try? await PointerMotion.move(to: pt, in: app, label: "Message")
    }

    // Record receipt BEFORE inserting any text so duplicate retries are blocked immediately.
    var receipt = try receipts.begin(
      requestID: prepared.requestID,
      destinationKey: prepared.destinationKey,
      destinationDisplay: prepared.destinationDisplay,
      textSHA256: prepared.textSHA256,
      textLength: prepared.text.count,
      pid: app.processIdentifier,
      bundleIdentifier: prepared.bundleIdentifier)

    do {
      try await insertExactText(
        prepared.text,
        into: composer,
        in: app,
        window: window,
        prepared: prepared)
    } catch {
      receipts.update(
        receipt.id,
        state: .textNotConfirmed,
        note: "Text insertion stopped or couldn’t be verified. Return was NOT pressed.")
      throw error
    }

    // Wait boundedly for exact composer readback before pressing Return.
    let readbackOK = try await waitUntil(timeout: 0.65, stepNanoseconds: 80_000_000) {
      guard app.isActive, !app.isTerminated else { return false }
      guard let currentWin = Control.attribute(app.processIdentifier, "AXFocusedWindow"),
        CFEqual(currentWin, window),
        let focused = Control.focus(app.processIdentifier),
        CFEqual(focused, composer),
        !Control.secure(focused)
      else { return false }
      let rawValue = Control.read(composer, "AXValue") as? String
      let placeholder = Control.read(composer, "AXPlaceholderValue") as? String
      return composerMatchesExactText(rawValue, expected: prepared.text, placeholder: placeholder)
    }
    guard readbackOK else {
      receipts.update(
        receipt.id,
        state: .textNotConfirmed,
        note: "Composer readback didn’t exactly match authorized text. Return was NOT pressed.")
      throw Issue(
        "Text was entered into the Discord composer, but exact readback couldn’t be verified. Nothing was sent—check the composer before retrying.")
    }

    receipts.update(receipt.id, state: .textConfirmed, note: "Exact text verified in composer.")

    // Final pre-Return safety gate: focus, window, destination, exact text, no autocomplete/modal.
    try Task.checkCancellation()
    let preSend = try captureContext(for: app)
    guard CFEqual(preSend.window, window),
      let currentComposer = preSend.composer,
      CFEqual(currentComposer, composer),
      preSend.snapshot.isComposerFocused
    else {
      receipts.update(
        receipt.id,
        state: .textNotConfirmed,
        note: "Focus or composer changed before Return. Return was NOT pressed.")
      throw Issue("Discord focus changed before sending. Nothing was sent—check the composer.")
    }
    try verifyPreparedMatch(preSend, against: prepared, requireEmptyComposer: false)
    let rawPreSend = Control.read(composer, "AXValue") as? String
    let preSendPlaceholder = Control.read(composer, "AXPlaceholderValue") as? String
    guard composerMatchesExactText(rawPreSend, expected: prepared.text, placeholder: preSendPlaceholder)
    else {
      receipts.update(
        receipt.id,
        state: .textNotConfirmed,
        note: "Composer text changed before Return. Return was NOT pressed.")
      throw Issue("Discord composer text changed before sending. Nothing was sent.")
    }

    // Mark return dispatch BEFORE posting Return so any failure/interruption prevents retry.
    receipts.update(
      receipt.id,
      state: .dispatchingReturn,
      note: "Dispatching Return key to verified Discord composer.")
    try Desktop.post(Step("key", "return"), pid: app.processIdentifier)
    receipt =
      receipts.update(
        receipt.id,
        state: .dispatched,
        note: "Return dispatched. Checking composer clearing (server delivery is not verified).")
      ?? receipt

    // Bounded post-send check: only distinguishes composer cleared vs dispatched.
    var cleared = false
    var errorSeen = false
    let deadline = Date().addingTimeInterval(1.2)
    while Date() < deadline {
      try await Task.sleep(nanoseconds: 120_000_000)
      try Task.checkCancellation()
      guard app.isActive, !app.isTerminated,
        let after = try? captureContext(for: app),
        CFEqual(after.window, window),
        sameNormalizedTitle(after.snapshot.windowTitle, prepared.normalizedWindowTitle)
      else { break }
      if after.snapshot.hasErrorBanner {
        errorSeen = true
        break
      }
      if after.snapshot.composerReadable && after.snapshot.composerEmpty {
        cleared = true
        break
      }
    }

    if cleared && !errorSeen {
      receipt =
        receipts.update(
          receipt.id,
          state: .composerCleared,
          note: "Composer cleared on pinned destination. Discord server delivery is not verified.")
        ?? receipt
      return SendResult(
        receipt: receipt,
        status: .composerCleared,
        isComposerCleared: true,
        isDeliveryVerified: false,
        summary:
          "Discord composer cleared for \(prepared.destinationDisplay). Server delivery wasn’t verified.")
    }

    let note =
      errorSeen
      ? "Return dispatched, and Discord displayed an error or rate-limit banner. Do not retry blindly."
      : "Return dispatched, but composer clearing wasn’t verified. Check Discord before retrying."
    receipt = receipts.update(receipt.id, state: .dispatched, note: note) ?? receipt
    return SendResult(
      receipt: receipt,
      status: .dispatched,
      isComposerCleared: false,
      isDeliveryVerified: false,
      summary: errorSeen
        ? "Return was dispatched in \(prepared.destinationDisplay), but Discord showed an error or notice. Check Discord before retrying."
        : "Return was dispatched in \(prepared.destinationDisplay), but composer clearing wasn’t verified. Check Discord before retrying.")
  }

  // MARK: - Internal Text Insertion

  @MainActor private static func insertExactText(
    _ text: String,
    into composer: AXUIElement,
    in app: NSRunningApplication,
    window: AXUIElement,
    prepared: PreparedSend
  ) async throws {
    let pid = app.processIdentifier
    try verifyLiveInsertionTarget(composer: composer, in: app, window: window, prepared: prepared)
    if text.utf16.count <= 20 {
      try Desktop.post(Step("type", text), pid: pid)
      return
    }
    // For > 20 UTF-16 units, try AXSelectedText first; never fall back on ambiguous errors.
    let setResult = Desktop.insertSelection(text, field: composer)
    if setResult == .success { return }
    guard setResult == .attributeUnsupported || setResult == .actionUnsupported else {
      throw Issue(
        "Discord didn’t confirm text insertion (AX error \(setResult.rawValue)). Check the composer before retrying.")
    }
    for chunk in safeUTF16Chunks(text, maxUnits: 16) {
      try Task.checkCancellation()
      try verifyLiveInsertionTarget(composer: composer, in: app, window: window, prepared: prepared)
      let units = Array(chunk.utf16)
      guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
        let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
      else {
        throw Issue("Keyboard input unavailable. Check the Discord composer before retrying.")
      }
      down.flags = []
      up.flags = []
      down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
      PointerMotion.send(down, to: pid)
      PointerMotion.send(up, to: pid)
      try await Task.sleep(nanoseconds: 8_000_000)
    }
  }

  @MainActor private static func verifyLiveInsertionTarget(
    composer: AXUIElement,
    in app: NSRunningApplication,
    window: AXUIElement,
    prepared: PreparedSend
  ) throws {
    guard AXIsProcessTrusted() else { throw Issue(Access.accessibility) }
    guard app.isActive, !app.isTerminated, isDiscord(app),
      let currentWin = Control.attribute(app.processIdentifier, "AXFocusedWindow"),
      CFEqual(currentWin, window),
      let focused = Control.focus(app.processIdentifier),
      CFEqual(focused, composer),
      !Control.secure(focused)
    else {
      throw Issue("Discord focus changed while entering text. Stopped before sending.")
    }
    let currentTitle = Control.read(currentWin, "AXTitle") as? String ?? ""
    guard sameNormalizedTitle(currentTitle, prepared.normalizedWindowTitle) else {
      throw Issue("Discord destination changed while entering text. Stopped before sending.")
    }
  }

  // MARK: - Internal Quick Switcher Navigation

  @MainActor private static func navigateViaQuickSwitcher(
    target: Target,
    app: NSRunningApplication,
    initialWindow: AXUIElement,
    animatePointer: Bool
  ) async throws -> NavigationResult? {
    let pid = app.processIdentifier
    guard app.isActive, !app.isTerminated,
      let currentWin = Control.attribute(pid, "AXFocusedWindow"),
      CFEqual(currentWin, initialWindow),
      Control.read(currentWin, "AXModal") as? Bool != true
    else { return nil }

    // Open Discord's native Quick Switcher (Cmd+K).
    for down in [true, false] {
      guard
        let event = CGEvent(
          keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_K), keyDown: down)
      else { return nil }
      event.flags = .maskCommand
      PointerMotion.send(event, to: pid)
    }

    var switcherInput: AXUIElement?
    let opened = try await waitUntil(timeout: 1.5, stepNanoseconds: 120_000_000) {
      guard app.isActive, !app.isTerminated,
        let focused = Control.focus(pid),
        !Control.secure(focused),
        isQuickSwitcherInput(focused)
      else { return false }
      switcherInput = focused
      return true
    }
    guard opened, let input = switcherInput else { return nil }

    let query = target.channel.map { "#\($0)" } ?? target.server.map { "*\($0)" } ?? ""
    guard !query.isEmpty else {
      dismissQuickSwitcherIfFocused(input, pid: pid, app: app)
      return nil
    }
    try verifyQuickSwitcherFocus(input, pid: pid, app: app)
    try insertQuickSwitcherQuery(query, into: input, pid: pid, app: app)
    try await Task.sleep(nanoseconds: 450_000_000)
    try Task.checkCancellation()
    try verifyQuickSwitcherFocus(input, pid: pid, app: app)

    guard let switcherRoot = quickSwitcherContainer(from: input, pid: pid) else {
      dismissQuickSwitcherIfFocused(input, pid: pid, app: app)
      return nil
    }
    let nodes = scanTree(root: switcherRoot, maxNodes: 260, maxDuration: 0.45, skipMessages: false)
    let rowCandidates = nodes.filter { node in
      ["AXRow", "AXListItem", "AXLink", "AXButton", "AXOption", "AXMenuItem"].contains(node.role)
        && !CFEqual(node.element, input)
    }
    var ranked = [(AXNode, MatchRank)]()
    for node in rowCandidates {
      let rowLabels = collectInlineLabels(node.element, maxNodes: 16)
      if let rank = matchQuickSwitcherCandidate(labels: rowLabels, target: target) {
        ranked.append((node, rank))
      }
    }
    // Prefer rows that aren't strict ancestors/duplicates of another matching row.
    let bestRank = ranked.map(\.1).max()
    let best = bestRank.map { rank in ranked.filter { $0.1 == rank }.map(\.0) } ?? []
    let leafMatches = best.filter { node in
      !best.contains { other in
        !CFEqual(other.element, node.element) && isSameOrDescendant(other.element, of: node.element)
      }
    }

    guard leafMatches.count == 1, let match = leafMatches.first else {
      dismissQuickSwitcherIfFocused(input, pid: pid, app: app)
      if leafMatches.count > 1 {
        throw Issue(
          "Multiple Quick Switcher results match \(target.displayName). Specify both server and channel.")
      }
      return nil
    }

    guard let activeWin = Control.attribute(pid, "AXFocusedWindow") else {
      dismissQuickSwitcherIfFocused(input, pid: pid, app: app)
      return nil
    }
    try await pressNode(match, in: app, window: activeWin, animatePointer: animatePointer)
    var latest: LiveContext?
    let confirmed = try await waitUntil(timeout: 2.4) {
      guard app.isActive, !app.isTerminated,
        let fresh = try? captureContext(for: app)
      else { return false }
      latest = fresh
      return matchesTarget(fresh.snapshot, target: target, window: fresh.window)
    }
    return NavigationResult(
      status: confirmed ? .verified : .dispatched,
      target: target,
      method: "quickSwitcher",
      windowTitle: latest?.snapshot.windowTitle ?? "",
      server: latest?.snapshot.server,
      channel: latest?.snapshot.channel,
      composerLabel: latest?.snapshot.composerLabel,
      summary: confirmed
        ? "Verified Discord destination \(latest?.snapshot.destinationDisplay ?? target.displayName)."
        : "Dispatched Quick Switcher selection for \(target.displayName), but Discord didn’t confirm the destination.")
  }

  private static func isQuickSwitcherInput(_ element: AXUIElement) -> Bool {
    let role = Control.read(element, "AXRole") as? String ?? ""
    guard ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) else { return false }
    let labels = readLabels(element).map { $0.lowercased() }
    return labels.contains { $0.contains("where would you like to go") }
  }

  @MainActor private static func verifyQuickSwitcherFocus(
    _ input: AXUIElement, pid: pid_t, app: NSRunningApplication
  ) throws {
    guard app.isActive, !app.isTerminated,
      let focused = Control.focus(pid),
      CFEqual(focused, input),
      !Control.secure(focused),
      isQuickSwitcherInput(focused)
    else {
      throw Issue("Discord Quick Switcher lost focus. Stopped before navigating.")
    }
  }

  @MainActor private static func insertQuickSwitcherQuery(
    _ query: String, into input: AXUIElement, pid: pid_t, app: NSRunningApplication
  ) throws {
    if query.utf16.count <= 20 {
      try Desktop.post(Step("type", query), pid: pid)
      return
    }
    let result = Desktop.insertSelection(query, field: input)
    if result == .success { return }
    guard result == .attributeUnsupported || result == .actionUnsupported else {
      throw Issue("Couldn’t type into Discord Quick Switcher.")
    }
    for chunk in safeUTF16Chunks(query, maxUnits: 16) {
      try verifyQuickSwitcherFocus(input, pid: pid, app: app)
      try Desktop.post(Step("type", chunk), pid: pid)
    }
  }

  @MainActor private static func dismissQuickSwitcherIfFocused(
    _ input: AXUIElement, pid: pid_t, app: NSRunningApplication
  ) {
    guard app.isActive, let focused = Control.focus(pid),
      CFEqual(focused, input), isQuickSwitcherInput(focused)
    else { return }
    try? Desktop.post(Step("key", "escape"), pid: pid)
  }

  private static func quickSwitcherContainer(from input: AXUIElement, pid: pid_t) -> AXUIElement? {
    var cursor: AXUIElement? = input
    for _ in 0..<8 {
      guard let node = cursor,
        let parentRaw = Control.read(node, "AXParent"),
        CFGetTypeID(parentRaw) == AXUIElementGetTypeID()
      else { break }
      let parent = parentRaw as! AXUIElement
      let role = Control.read(parent, "AXRole") as? String ?? ""
      let subrole = Control.read(parent, "AXSubrole") as? String ?? ""
      if role == "AXDialog" || subrole == "AXDialog" || role == "AXSheet" || role == "AXPopover"
        || role == "AXWindow"
      {
        return parent
      }
      cursor = parent
    }
    return Control.attribute(pid, "AXFocusedWindow")
  }

  // MARK: - Accessibility Tree Helpers

  private struct LiveContext {
    let app: NSRunningApplication
    let window: AXUIElement
    let composer: AXUIElement?
    let snapshot: Snapshot
  }

  private struct AXNode {
    let element: AXUIElement
    let role: String
    let labels: [String]
    let frame: CGRect?
    let inServerRail: Bool
    let inChannelSidebar: Bool
    let isAlert: Bool
    let isSecure: Bool
  }

  private struct AXElementBox: Hashable {
    let element: AXUIElement
    static func == (lhs: AXElementBox, rhs: AXElementBox) -> Bool {
      CFEqual(lhs.element, rhs.element)
    }
    func hash(into hasher: inout Hasher) {
      hasher.combine(CFHash(element))
    }
  }

  @MainActor private static func captureContext(for app: NSRunningApplication) throws -> LiveContext {
    let pid = app.processIdentifier
    guard let bundleID = app.bundleIdentifier, bundleIdentifiers.contains(bundleID) else {
      throw Issue("The frontmost app isn’t Discord.")
    }
    guard let window = Control.attribute(pid, "AXFocusedWindow") else {
      throw Issue("No focused Discord window was found.")
    }
    let windowTitle = Control.read(window, "AXTitle") as? String ?? ""
    let isModal = Control.read(window, "AXModal") as? Bool == true
    let focused = Control.focus(pid)
    let focusedSecure = focused.map(Control.secure) ?? false

    let parsedTitle = parseWindowTitle(windowTitle)
    let content = Surface.webArea(window, pid: pid) ?? window
    let nodes = scanTree(root: content, maxNodes: 950, maxDepth: 40, maxDuration: 0.8, skipMessages: true)
    let hasSecureNode = focusedSecure || nodes.contains(where: \.isSecure)

    // Identify the active message composer strictly by editable role and Discord composer labels.
    var composer: AXUIElement?
    var composerLabels = [String]()
    var parsedComposer: (target: String?, server: String?, channelKind: ChannelKind, readOnly: Bool) =
      (nil, nil, .unknown, false)

    let composerCandidates = nodes.filter { node in
      ["AXTextArea", "AXTextField", "AXComboBox"].contains(node.role)
        && !Control.secure(node.element)
    }
    for candidate in composerCandidates {
      for label in candidate.labels {
        let parsed = parseComposerLabel(label)
        if parsed.target != nil || parsed.readOnly {
          composer = candidate.element
          composerLabels = candidate.labels
          parsedComposer = parsed
          break
        }
      }
      if composer != nil { break }
    }
    // Also check focused element directly in case it wasn't reached within the bounded scan.
    if composer == nil, let focused, !focusedSecure,
      ["AXTextArea", "AXTextField", "AXComboBox"].contains(
        Control.read(focused, "AXRole") as? String ?? "")
    {
      let labels = readLabels(focused)
      for label in labels {
        let parsed = parseComposerLabel(label)
        if parsed.target != nil || parsed.readOnly {
          composer = focused
          composerLabels = labels
          parsedComposer = parsed
          break
        }
      }
    }

    let composerLabel = composerLabels.first(where: { parseComposerLabel($0).target != nil })
      ?? composerLabels.first
    let composerEnabled = composer.map {
      Control.read($0, "AXEnabled") as? Bool != false && !parsedComposer.readOnly
    } ?? false
    let rawValue = composer.flatMap { Control.read($0, "AXValue") as? String }
    let placeholder = composer.flatMap { Control.read($0, "AXPlaceholderValue") as? String }
    let composerReadable = rawValue != nil
    let composerEmpty = composer != nil ? isComposerValueEmpty(rawValue, placeholder: placeholder) : false
    let isComposerFocused =
      composer.flatMap { comp in focused.map { CFEqual(comp, $0) } } ?? false

    let allLabels = nodes.flatMap(\.labels)
    let isAuth = isAuthScreenIndicator(
      windowTitle: windowTitle,
      labels: allLabels,
      hasComposer: composer != nil && parsedComposer.target != nil,
      hasSecureField: hasSecureNode)
    let autocomplete = detectAutocomplete(in: nodes, composer: composer, window: window)
    let errorBanner = detectErrorBanner(in: nodes)

    let snapshot = Snapshot(
      pid: pid,
      bundleIdentifier: bundleID,
      windowTitle: windowTitle,
      server: parsedTitle.server,
      channel: parsedTitle.channel ?? verifiedDM(windowTitle, composer: parsedComposer.target, kind: parsedComposer.channelKind),
      channelKind: parsedTitle.channelKind,
      composerLabel: composerLabel,
      composerTarget: parsedComposer.target,
      composerServer: parsedComposer.server,
      composerChannelKind: parsedComposer.channelKind,
      composerEnabled: composerEnabled,
      composerReadable: composerReadable,
      composerEmpty: composerEmpty,
      isComposerFocused: isComposerFocused,
      isSecureContext: hasSecureNode,
      isModal: isModal,
      isAuthScreen: isAuth,
      isAutocompleteVisible: autocomplete,
      hasErrorBanner: errorBanner,
      timestamp: Date())
    return LiveContext(app: app, window: window, composer: composer, snapshot: snapshot)
  }

  private static func scanTree(
    root: AXUIElement,
    maxNodes: Int = 550,
    maxChildren: Int = 120,
    maxDepth: Int = 24,
    maxDuration: TimeInterval = 0.65,
    skipMessages: Bool
  ) -> [AXNode] {
    var visited = Set<AXElementBox>()
    var queue = [(element: AXUIElement, depth: Int, inServerRail: Bool, inChannelSidebar: Bool)]()
    queue.append((root, 0, false, false))
    var results = [AXNode]()
    var index = 0
    let start = ProcessInfo.processInfo.systemUptime
    let rootFrame = Control.bounds(root)

    while index < queue.count && results.count < maxNodes && index < maxNodes * 2
      && ProcessInfo.processInfo.systemUptime - start < maxDuration
    {
      let item = queue[index]
      index += 1
      let box = AXElementBox(element: item.element)
      guard visited.insert(box).inserted else { continue }
      if Control.read(item.element, "AXHidden") as? Bool == true { continue }

      let role = Control.read(item.element, "AXRole") as? String ?? ""
      if role == "AXMenuBar" || role == "AXMenu" { continue }

      let secure = Control.secure(item.element)
      let labels = secure ? [] : readLabels(item.element)
      if skipMessages && isMessageHistoryContainer(role: role, labels: labels) {
        continue
      }
      let frame = Control.bounds(item.element)
      let lowerLabels = labels.map { $0.lowercased() }
      let isServerContainer =
        item.inServerRail
        || lowerLabels.contains { $0 == "servers" || $0.contains("servers sidebar") }
        || (frame.flatMap { f in rootFrame.map { f.minX - $0.minX < 84 && f.width < 92 } } ?? false)
      let isChannelContainer =
        item.inChannelSidebar
        || lowerLabels.contains { $0.contains("channels") || $0.contains("channel list") }
      let roleDesc = (Control.read(item.element, "AXRoleDescription") as? String ?? "").lowercased()
      let isAlert = role == "AXAlert" || roleDesc == "alert"

      results.append(
        AXNode(
          element: item.element,
          role: role,
          labels: labels,
          frame: frame,
          inServerRail: isServerContainer,
          inChannelSidebar: isChannelContainer,
          isAlert: isAlert, isSecure: secure))

      guard item.depth < maxDepth, !secure else { continue }
      var children: CFArray?
      if AXUIElementCopyAttributeValues(
        item.element, "AXChildren" as CFString, 0, maxChildren, &children) == .success,
        let rows = children as? [AXUIElement]
      {
        for child in rows {
          queue.append((child, item.depth + 1, isServerContainer, isChannelContainer))
        }
      }
    }
    return results
  }

  private static func isMessageHistoryContainer(role: String, labels: [String]) -> Bool {
    guard ["AXList", "AXGroup", "AXRegion", "AXScrollArea", "AXOutline"].contains(role)
      || role == "AXWebArea"
    else { return false }
    if role == "AXWebArea" { return false }
    return labels.contains { label in
      let lower = label.lowercased()
      return lower.hasPrefix("messages in ")
        || lower == "messages list"
        || lower == "message list"
        || lower.contains("chat messages")
    }
  }

  private static func readLabels(_ element: AXUIElement) -> [String] {
    guard !Control.secure(element) else { return [] }
    var out = [String]()
    for key in ["AXTitle", "AXDescription", "AXPlaceholderValue", "AXHelp"] {
      if let value = Control.read(element, key) as? String {
        let trimmed = stripInvisible(value).trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
          let capped = String(trimmed.prefix(256))
          if !out.contains(capped) { out.append(capped) }
        }
      }
    }
    if (Control.read(element, "AXRole") as? String) == "AXStaticText",
      let value = Control.read(element, "AXValue") as? String
    {
      let trimmed = stripInvisible(value).trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty {
        let capped = String(trimmed.prefix(256))
        if !out.contains(capped) { out.append(capped) }
      }
    }
    return out
  }

  private static func collectInlineLabels(_ root: AXUIElement, maxNodes: Int) -> [String] {
    var queue = [root]
    var visited = Set<AXElementBox>()
    var out = [String]()
    var i = 0
    while i < queue.count && i < maxNodes {
      let node = queue[i]
      i += 1
      guard visited.insert(AXElementBox(element: node)).inserted else { continue }
      for label in readLabels(node) where !out.contains(label) {
        out.append(label)
      }
      var children: CFArray?
      if AXUIElementCopyAttributeValues(node, "AXChildren" as CFString, 0, 20, &children)
        == .success,
        let rows = children as? [AXUIElement]
      {
        queue.append(contentsOf: rows)
      }
    }
    return out
  }

  private static func findSidebarCandidates(
    in nodes: [AXNode],
    expected: String,
    kind: ChannelMatchKind,
    excludeServerRail: Bool = false
  ) -> [AXNode] {
    let interactiveRoles: Set<String> = [
      "AXButton", "AXLink", "AXRow", "AXCell", "AXOutlineRow", "AXListItem",
      "AXMenuItem", "AXTab", "AXRadioButton",
    ]
    var ranked = [(AXNode, MatchRank, Int)]()
    for node in nodes {
      if excludeServerRail && node.inServerRail && !node.inChannelSidebar { continue }
      if kind == .server && node.inChannelSidebar && !node.inServerRail { continue }
      var bestNodeRank: MatchRank?
      for label in node.labels {
        if let rank = matchSidebarCandidate(
          label: label, role: node.role, expected: expected, kind: kind)
        {
          bestNodeRank = max(bestNodeRank ?? rank, rank)
        }
      }
      guard let rank = bestNodeRank else { continue }
      var score = 0
      if interactiveRoles.contains(node.role) { score += 4 }
      if kind == .server && node.inServerRail { score += 3 }
      if kind == .channel && node.inChannelSidebar { score += 3 }
      if node.frame != nil { score += 1 }
      ranked.append((node, rank, score))
    }
    // Prefer interactive controls when available so passive duplicate AXStaticText labels don't cause false ambiguity.
    let interactiveOnly = ranked.filter { interactiveRoles.contains($0.0.role) }
    let pool = interactiveOnly.isEmpty ? ranked : interactiveOnly
    guard let topRank = pool.map(\.1).max() else { return [] }
    let rankFiltered = pool.filter { $0.1 == topRank }
    guard let topScore = rankFiltered.map(\.2).max() else { return [] }
    let best = rankFiltered.filter { $0.2 == topScore }.map(\.0)
    // Deduplicate nested elements representing the same clickable row/link.
    return best.filter { node in
      !best.contains { other in
        !CFEqual(other.element, node.element) && isSameOrDescendant(node.element, of: other.element)
      }
    }
  }

  private static func detectAutocomplete(
    in nodes: [AXNode], composer: AXUIElement?, window: AXUIElement
  ) -> Bool {
    let composerFrame = composer.flatMap(Control.bounds)
    for node in nodes {
      if node.role == "AXPopover" || node.role == "AXList" || node.role == "AXMenu" {
        let lowerLabels = node.labels.map { $0.lowercased() }
        if lowerLabels.contains(where: {
          $0.contains("autocomplete") || $0.contains("emoji") || $0.contains("matching")
            || $0.contains("slash command") || $0.contains("commands matching")
            || $0.contains("users matching") || $0.contains("channels matching")
        }) {
          return true
        }
        // Check a compact popup positioned directly above the composer (not a sidebar or feed).
        if let composerFrame, let frame = node.frame,
          !node.inChannelSidebar, !node.inServerRail,
          node.role == "AXList" || node.role == "AXPopover",
          frame.height <= 360,
          abs(frame.minX - composerFrame.minX) < 120,
          frame.maxY <= composerFrame.minY + 12,
          composerFrame.minY - frame.maxY < 60,
          Control.sameWindow(node.element, window)
        {
          return true
        }
      }
    }
    return false
  }

  private static func detectErrorBanner(in nodes: [AXNode]) -> Bool {
    let errorMarkers = [
      "message failed to send", "failed to send", "could not be delivered",
      "you are sending messages too fast", "slowmode is enabled",
      "you do not have permission to send", "connection lost", "rate limited",
      "too many messages",
    ]
    return nodes.contains { node in
      guard node.isAlert else { return false }
      return node.labels.contains { label in
        let lower = label.lowercased()
        return errorMarkers.contains(where: lower.contains)
      }
    }
  }

  private static func serverMatches(_ snapshot: Snapshot, window: AXUIElement, server: String) -> Bool {
    if let current = snapshot.server, equalsIgnoringCase(current, server) { return true }
    if let current = snapshot.composerServer, equalsIgnoringCase(current, server) { return true }
    // If window title lacks a server segment (e.g., server overview), inspect selected server rail item.
    let nodes = scanTree(root: window, maxNodes: 180, maxDuration: 0.3, skipMessages: true)
    return nodes.contains { node in
      guard node.inServerRail else { return false }
      let selected =
        (Control.read(node.element, "AXSelected") as? NSNumber)?.boolValue == true
        || node.labels.contains {
          $0.localizedCaseInsensitiveContains("(selected)")
            || $0.localizedCaseInsensitiveContains("(current)")
        }
      guard selected else { return false }
      return node.labels.contains {
        matchSidebarCandidate(label: $0, role: node.role, expected: server, kind: .server) != nil
      }
    }
  }

  private static func matchesTarget(_ snapshot: Snapshot, target: Target, window: AXUIElement) -> Bool {
    if let server = target.server, !serverMatches(snapshot, window: window, server: server) {
      return false
    }
    if let channel = target.channel {
      guard snapshot.channelKind == .channel,
        let currentChannel = snapshot.channel,
        equalsIgnoringCase(currentChannel, channel)
      else { return false }
      if let composerTarget = snapshot.composerTarget {
        guard snapshot.composerChannelKind == .channel,
          equalsIgnoringCase(composerTarget, channel)
        else { return false }
      }
    }
    return true
  }

  // MARK: - Verification Guards

  private static func guardNavigable(_ snapshot: Snapshot) throws {
    if snapshot.isSecureContext || snapshot.isAuthScreen {
      throw Issue(
        "Sign in or complete verification directly in Discord before using JetDive navigation.")
    }
    if snapshot.isModal {
      throw Issue("Close the open dialog in Discord before navigating.")
    }
  }

  private static func validateSendSnapshot(_ snapshot: Snapshot, expectedTarget: Target?) throws {
    if snapshot.isSecureContext || snapshot.isAuthScreen {
      throw Issue(
        "Sign in or complete verification directly in Discord before sending any message.")
    }
    if snapshot.isModal {
      throw Issue("Close the open dialog in Discord before sending a message.")
    }
    guard snapshot.channel != nil, snapshot.composerTarget != nil else {
      throw Issue(
        "Couldn’t positively identify the active Discord destination from both window title and composer.")
    }
    guard snapshot.destinationMatchesComposer else {
      throw Issue(
        "Discord’s window title and composer destination don’t match. Nothing was sent.")
    }
    if let expectedTarget {
      guard
        expectedTarget.matches(
          server: snapshot.server ?? snapshot.composerServer,
          channel: snapshot.channel,
          channelKind: snapshot.channelKind)
      else {
        throw Issue(
          "Discord is currently on \(snapshot.destinationDisplay), not \(expectedTarget.displayName). Navigate there first.")
      }
    }
    guard snapshot.composerEnabled else {
      throw Issue("The Discord message composer is disabled or read-only.")
    }
    guard snapshot.composerReadable else {
      throw Issue("Couldn’t read the Discord composer state safely. Nothing was sent.")
    }
    guard snapshot.composerEmpty else {
      throw Issue(
        "The Discord composer already contains draft text. Clear or send it manually first.")
    }
    guard !snapshot.isAutocompleteVisible else {
      throw Issue("Close the Discord autocomplete popup before sending.")
    }
  }

  private static func verifyPreparedMatch(
    _ ctx: LiveContext,
    against prepared: PreparedSend,
    requireEmptyComposer: Bool
  ) throws {
    let snapshot = ctx.snapshot
    guard snapshot.pid == prepared.pid,
      snapshot.bundleIdentifier == prepared.bundleIdentifier
    else {
      throw Issue("Discord process changed. Nothing was sent.")
    }
    if snapshot.isSecureContext || snapshot.isAuthScreen || snapshot.isModal {
      throw Issue("Discord window entered a modal, secure, or sign-in state. Nothing was sent.")
    }
    guard sameNormalizedTitle(snapshot.windowTitle, prepared.normalizedWindowTitle) else {
      throw Issue(
        "Discord window changed from \(prepared.destinationDisplay) to \(snapshot.destinationDisplay). Nothing was sent.")
    }
    guard snapshot.destinationMatchesComposer,
      snapshot.composerLabel == prepared.composerLabel,
      let comp = ctx.composer,
      elementFingerprint(comp) == prepared.composerFingerprint
    else {
      throw Issue("Discord composer changed. Nothing was sent.")
    }
    guard snapshot.composerEnabled else {
      throw Issue("Discord composer became disabled or read-only. Nothing was sent.")
    }
    if requireEmptyComposer {
      guard snapshot.composerReadable && snapshot.composerEmpty else {
        throw Issue("Discord composer is no longer empty. Nothing was sent.")
      }
    }
    guard !snapshot.isAutocompleteVisible else {
      throw Issue("A Discord autocomplete popup is open. Finish or dismiss it manually.")
    }
    if let expected = prepared.expectedTarget {
      guard
        expected.matches(
          server: snapshot.server ?? snapshot.composerServer,
          channel: snapshot.channel,
          channelKind: snapshot.channelKind)
      else {
        throw Issue("Discord destination no longer matches \(expected.displayName). Nothing was sent.")
      }
    }
  }

  private static func sameNormalizedTitle(_ lhs: String, _ rhs: String) -> Bool {
    stripUnreadPrefix(lhs) == stripUnreadPrefix(rhs)
  }

  private static func elementFingerprint(_ element: AXUIElement) -> String {
    let role = Control.read(element, "AXRole") as? String ?? ""
    let identifier = Control.read(element, "AXIdentifier") as? String ?? ""
    let desc = Control.read(element, "AXDescription") as? String ?? ""
    let placeholder = Control.read(element, "AXPlaceholderValue") as? String ?? ""
    return "\(role)|\(identifier)|\(desc)|\(placeholder)"
  }

  // MARK: - App Activation & Press Helpers

  @MainActor private static func acquireApp(
    preferred: NSRunningApplication?, launchIfNeeded: Bool
  ) async throws -> NSRunningApplication {
    if let existing = try? resolveApp(preferred: preferred) {
      return existing
    }
    let matches = NSWorkspace.shared.runningApplications.filter {
      isDiscord($0) && !$0.isTerminated
    }
    if matches.count > 1 {
      throw Issue(
        "Multiple Discord apps are running. Bring the intended Discord window to the front and retry.")
    }
    guard launchIfNeeded else {
      throw Issue("Discord isn’t running. Open Discord first and try again.")
    }
    guard
      let url = orderedBundleIDs.compactMap({
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
      }).first
    else {
      throw Issue("Discord desktop isn’t installed on this Mac.")
    }
    try await Destination.app(url).launch()
    var launched: NSRunningApplication?
    let ok = try await waitUntil(timeout: 8.0, stepNanoseconds: 200_000_000) {
      if let app = runningApp(preferred: preferred), app.isFinishedLaunching {
        launched = app
        return Control.attribute(app.processIdentifier, "AXFocusedWindow") != nil
      }
      return false
    }
    guard ok, let launched else {
      throw Issue("Discord launch was requested, but no window could be verified yet.")
    }
    return launched
  }

  @MainActor private static func activateAndWait(_ app: NSRunningApplication) async throws {
    guard !app.isTerminated else { throw Issue("Discord is no longer running.") }
    if !app.isActive {
      NSApp.yieldActivation(to: app)
      app.activate(options: [])
      let active = try await waitUntil(timeout: 2.25, stepNanoseconds: 150_000_000) {
        !app.isTerminated && app.isActive
          && Control.attribute(app.processIdentifier, "AXFocusedWindow") != nil
      }
      guard active else {
        throw Issue("Bring Discord to the front and try again.")
      }
    }
    try Task.checkCancellation()
    guard app.isActive, !app.isTerminated, isDiscord(app) else {
      throw Issue("Discord lost focus. Try again.")
    }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.2)
    let attribute = "AXManualAccessibility"
    if Control.read(root, attribute) as? Bool != true,
      AXUIElementSetAttributeValue(root, attribute as CFString, kCFBooleanTrue) == .success
    {
      try await Task.sleep(nanoseconds: 150_000_000)
      guard app.isActive else { throw Issue("Discord lost focus. Try again.") }
    }
  }

  @MainActor private static func pressNode(
    _ node: AXNode,
    in app: NSRunningApplication,
    window: AXUIElement,
    animatePointer: Bool
  ) async throws {
    try Task.checkCancellation()
    guard AXIsProcessTrusted() else { throw Issue(Access.accessibility) }
    guard app.isActive, !app.isTerminated, isDiscord(app),
      let currentWin = Control.attribute(app.processIdentifier, "AXFocusedWindow"),
      CFEqual(currentWin, window),
      !Control.secure(node.element),
      Control.read(node.element, "AXEnabled") as? Bool != false
    else {
      throw Issue("Discord window or control changed before selection.")
    }

    let originalCenter = Control.center(node.element)
    let originalTitle = Control.name(node.element)
    if animatePointer, let pt = originalCenter, Control.onScreen(pt) {
      try await PointerMotion.move(to: pt, in: app, label: originalTitle)
    }

    try Task.checkCancellation()
    guard app.isActive,
      let latestWin = Control.attribute(app.processIdentifier, "AXFocusedWindow"),
      CFEqual(latestWin, window),
      !Control.secure(node.element),
      Control.read(node.element, "AXEnabled") as? Bool != false,
      Control.center(node.element) == originalCenter,
      Control.name(node.element) == originalTitle
    else {
      throw Issue("Discord control moved or changed before selection.")
    }

    let result = AXUIElementPerformAction(node.element, "AXPress" as CFString)
    if result == .success { return }
    guard result == .actionUnsupported else { throw UnconfirmedPress() }

    guard let pt = originalCenter, Control.onScreen(pt) else {
      throw Issue("Discord control isn’t on screen.")
    }
    let shortRole = String(node.role.dropFirst(2))
    let standardClickRoles: Set<String> = [
      "Button", "Link", "CheckBox", "RadioButton", "PopUpButton", "MenuItem", "Tab",
    ]
    if standardClickRoles.contains(shortRole), !originalTitle.isEmpty {
      let control = Control(
        element: node.element, id: "d0", role: shortRole, title: originalTitle, position: pt)
      try control.clickIfUnchanged(at: pt, in: app)
      return
    }
    // Container rows/items (AXRow, AXListItem, AXCell, AXOutlineRow) verify exact element or descendant hit.
    var hit: AXUIElement?
    var owner: pid_t = 0
    guard
      AXUIElementCopyElementAtPosition(
        AXUIElementCreateSystemWide(), Float(pt.x), Float(pt.y), &hit) == .success,
      let hit,
      AXUIElementGetPid(hit, &owner) == .success,
      owner == app.processIdentifier,
      !Control.secure(hit),
      Control.sameWindow(hit, window),
      CFEqual(hit, node.element) || isSameOrDescendant(hit, of: node.element),
      app.isActive,
      let down = CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: pt,
        mouseButton: .left),
      let up = CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)
    else {
      throw Issue("Couldn’t verify the Discord control under the pointer.")
    }
    try Task.checkCancellation()
    PointerMotion.send(down, to: app.processIdentifier)
    PointerMotion.send(up, to: app.processIdentifier)
  }

  private static func isSameOrDescendant(_ node: AXUIElement, of ancestor: AXUIElement) -> Bool {
    if CFEqual(node, ancestor) { return true }
    var cursor: AXUIElement? = node
    for _ in 0..<12 {
      guard let current = cursor,
        let parentRaw = Control.read(current, "AXParent"),
        CFGetTypeID(parentRaw) == AXUIElementGetTypeID()
      else { return false }
      let parent = parentRaw as! AXUIElement
      if CFEqual(parent, ancestor) { return true }
      cursor = parent
    }
    return false
  }

  @MainActor private static func waitUntil(
    timeout: TimeInterval,
    stepNanoseconds: UInt64 = 150_000_000,
    _ predicate: () -> Bool
  ) async throws -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    if predicate() { return true }
    while Date() < deadline {
      try await Task.sleep(nanoseconds: stepNanoseconds)
      try Task.checkCancellation()
      if predicate() { return true }
    }
    return predicate()
  }
}
