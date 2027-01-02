import Foundation

struct ScreenNoteRequest {
  let text: String
  let placement: String

  private static let anchor = [
    "top left": "topLeading", "top right": "topTrailing", "center": "center",
    "bottom left": "bottomLeading", "bottom right": "bottomTrailing",
    "top center": "topCenter", "bottom center": "bottomCenter", "near the widget": "nearWidget",
  ]
  private static let request = #"(?i)^(?:write|leave|show|put|display|add)(?: me)? (?:a |an |the )?(?:on-screen )?note\b"#

  static func requested(by goal: String) -> Bool {
    Desktop.commandText(goal).range(of: request, options: .regularExpression) != nil
  }

  static func parse(_ goal: String) -> ScreenNoteRequest? {
    let phrase = Desktop.commandText(goal)
    guard let prefix = phrase.range(of: request, options: .regularExpression) else { return nil }
    let tail = phrase[prefix.upperBound...]
    guard let separator = tail.range(
      of: #"(?i)(?:\s*:\s*|\s+(?:saying|that says)\s+)"#, options: .regularExpression)
    else { return nil }
    let location = tail[..<separator.lowerBound].lowercased()
    let body = tail[separator.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
    guard !body.isEmpty, body.utf8.count <= 4000 else { return nil }
    let placement = anchor.keys.sorted { $0.count > $1.count }
      .first { location.contains($0) }.flatMap { anchor[$0] }
    return ScreenNoteRequest(text: body, placement: placement ?? "topTrailing")
  }

  static func decode(_ value: String) -> ScreenNoteRequest {
    let parts = value.split(separator: "\n", maxSplits: 1)
    guard parts.count == 2, anchor.values.contains(String(parts[0])) else {
      return ScreenNoteRequest(text: value, placement: "topTrailing")
    }
    return ScreenNoteRequest(text: String(parts[1]), placement: String(parts[0]))
  }
}
