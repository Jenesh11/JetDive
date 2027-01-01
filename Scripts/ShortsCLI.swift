import Foundation

struct Issue: LocalizedError {
  let message: String
  init(_ value: String) { message = value }
  var errorDescription: String? { message }
}
@main struct ShortsCLI {
  static func main() async {
    let args = CommandLine.arguments
    guard args.count == 6 else {
      print("Usage: shorts.sh credited.mp4 series 'line|line' 'line|line' 'line|line'")
      exit(2)
    }
    do {
      let source = URL(fileURLWithPath: args[1])
      let folder = try await Shorts.render(
        source: source, series: args[2], titles: Array(args.dropFirst(3)),
        folder: source.deletingLastPathComponent()
      ) { print($0) }
      print("Verified", folder.path)
    } catch {
      print(error.localizedDescription)
      exit(1)
    }
  }
}
