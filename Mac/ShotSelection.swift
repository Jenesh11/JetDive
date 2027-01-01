import AVFoundation
import CoreGraphics

/// Compare candidate shots within time bands. Keep chronological coverage
/// while favoring sustained motion over a single flash or static end credits.
enum ShotSelection {
  static func score(_ samples: [[UInt8]]) -> Double {
    guard samples.count >= 3, let first = samples.first, !first.isEmpty,
      samples.allSatisfy({ $0.count == first.count })
    else { return -1 }
    var motion = [Double]()
    for (a, b) in zip(samples, samples.dropFirst()) {
      let delta = zip(a, b).reduce(0) { $0 + min(60, abs(Int($1.0) - Int($1.1))) }
      motion.append(Double(delta) / Double(first.count))
    }
    let minimum = motion.min() ?? 0
    let average = motion.reduce(0, +) / Double(motion.count)
    return minimum * 0.65 + average * 0.35
  }

  static func pick(_ asset: AVAsset, seconds: Double, bands: Int = 6) async throws -> [(
    Double, Double
  )] {
    guard (1...24).contains(bands), seconds.isFinite, seconds > 0 else {
      throw Issue("Invalid selection range.")
    }
    let length = min(5, seconds / Double(bands + 2))
    let width = seconds * 0.90 / Double(bands)
    let reader = AVAssetImageGenerator(asset: asset)
    reader.appliesPreferredTrackTransform = true
    reader.maximumSize = CGSize(width: 144, height: 90)
    reader.requestedTimeToleranceBefore = CMTime(seconds: 0.14, preferredTimescale: 600)
    reader.requestedTimeToleranceAfter = reader.requestedTimeToleranceBefore
    var cuts = [(Double, Double)]()
    for band in 0..<bands {
      let origin = seconds * 0.04 + Double(band) * width
      var best = origin + (width - length) / 2
      var high = -1.0
      if seconds > 12 {
        for fraction in [0.5, 0.08, 0.92] {
          let start = origin + fraction * (width - length)
          var samples = [[UInt8]]()
          for position in [0.15, 0.5, 0.85] {
            try Task.checkCancellation()
            let t = CMTime(seconds: start + length * position, preferredTimescale: 600)
            guard let frame = try? await reader.image(at: t).image else { break }
            var pixels = [UInt8](repeating: 0, count: 64 * 36)
            pixels.withUnsafeMutableBytes { bytes in
              let context = CGContext(
                data: bytes.baseAddress, width: 64, height: 36,
                bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue)
              context?.draw(frame, in: CGRect(x: 0, y: 0, width: 64, height: 36))
            }
            samples.append(pixels)
          }
          let value = score(samples)
          if value > high {
            high = value
            best = start
          }
        }
        guard high >= 0 else { throw Issue("Couldn’t decode enough frames to select shots.") }
      }
      cuts.append((best, best + length))
    }
    try Task.checkCancellation()
    return cuts
  }
}
