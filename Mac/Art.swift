import SwiftUI

extension Color {
  init(hex: Int) {
    self.init(
      .sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
      blue: Double(hex & 255) / 255)
  }
  static let ink = Color(hex: 0x302D29), accentInk = Color(hex: 0x49443B),
    stone = Color(hex: 0x75634F),
    panel = Color(hex: 0xFFFFFE), rail = Color(hex: 0xF3F1EB), paper = Color(hex: 0xFCFBF8),
    dim = Color(hex: 0x716E67), quiet = Color(hex: 0xEBE8E0), line = Color(hex: 0xE5E1D9),
    live = Color(hex: 0x39745C)
}
func polygon(_ points: [(Double, Double)]) -> Path {
  var p = Path()
  for (i, v) in points.enumerated() {
    if i == 0 {
      p.move(to: CGPoint(x: v.0, y: v.1))
    } else {
      p.addLine(to: CGPoint(x: v.0, y: v.1))
    }
  }
  p.closeSubpath()
  return p
}
struct Jet: View {
  var body: some View {
    Canvas { c, size in
      c.scaleBy(x: size.width / 100, y: size.height / 100)
      func paint(_ points: [(Double, Double)], _ top: Int, _ base: Int) {
        c.fill(
          polygon(points),
          with: .linearGradient(
            Gradient(colors: [Color(hex: top), Color(hex: base)]), startPoint: CGPoint(x: 83, y: 8),
            endPoint: CGPoint(x: 30, y: 91)))
      }
      let shape = polygon([(3, 42), (96, 4), (68, 96), (44, 64), (25, 78), (29, 55)])
      c.stroke(
        shape, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 5, lineJoin: .round)
      )
      paint([(3, 42), (96, 4), (68, 96), (44, 64), (25, 78), (29, 55)], 0x27251F, 0x554D43)
      paint([(3, 42), (96, 4), (29, 55)], 0x463E32, 0x978D79)
      paint([(29, 55), (96, 4), (39, 62), (25, 78)], 0xFFFEFB, 0xD1C8B5)
      paint([(39, 62), (96, 4), (68, 96)], 0x554F42, 0x211F1C)
      paint([(39, 62), (96, 4), (61, 53)], 0xA59A81, 0x877961)
    }.aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
  }
}
struct AppIcon: View {
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 190, style: .continuous).fill(
        LinearGradient(
          colors: [.white, .paper, Color(hex: 0xDCD6C8)], startPoint: .topTrailing,
          endPoint: .bottomLeading)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 190, style: .continuous).strokeBorder(.white, lineWidth: 7)
      )
      .shadow(color: .black.opacity(0.24), radius: 17, y: 16).padding(85)
      Jet().padding(207).shadow(color: .ink.opacity(0.20), radius: 19, y: 20)
    }.frame(width: 1024, height: 1024)
  }
}
struct Airflow: View {
  var body: some View {
    Canvas { ctx, size in
      let w = size.width
      let h = size.height
      for i in 0..<30 {
        let t = CGFloat(i) / 29
        var curve = Path()
        curve.move(to: CGPoint(x: w * 0.08, y: h * (0.72 + t * 0.17)))
        curve.addCurve(
          to: CGPoint(x: w * 0.81, y: h * (0.46 + t * 0.16)),
          control1: CGPoint(x: w * 0.55, y: h * (1.36 - t * 0.12)),
          control2: CGPoint(x: w * (0.40 + t * 0.21), y: h * (-0.39 + t * 1.37)))
        curve.addCurve(
          to: CGPoint(x: w * 1.04, y: h * (0.33 + t * 0.51)),
          control1: CGPoint(x: w * 0.96, y: h * (0.57 - t * 0.28)),
          control2: CGPoint(x: w * 0.94, y: h * (0.17 + t * 0.51)))
        ctx.stroke(
          curve,
          with: .linearGradient(
            Gradient(colors: [
              .clear, Color(hex: 0xB9AB90).opacity(0.65), Color(hex: 0xDED5C1).opacity(0.3),
            ]), startPoint: CGPoint(x: w * 0.22, y: 0), endPoint: CGPoint(x: w, y: 0)),
          lineWidth: 0.6)
      }
    }.accessibilityHidden(true)
  }
}
