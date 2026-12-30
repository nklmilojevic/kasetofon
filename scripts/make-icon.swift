import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: alpha
    )
}

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func gradient(_ context: CGContext, _ colors: [UInt32], from: CGPoint, to: CGPoint) {
    let stops = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map { color($0) } as CFArray, locations: nil)!
    context.drawLinearGradient(stops, start: from, end: to, options: [])
}

func reel(_ context: CGContext, center: CGPoint, tape: CGFloat) {
    context.setFillColor(color(0x4A2F22))
    context.fillEllipse(in: CGRect(x: center.x - tape, y: center.y - tape, width: tape * 2, height: tape * 2))
    context.setFillColor(color(0xF6EEDF))
    context.fillEllipse(in: CGRect(x: center.x - 40, y: center.y - 40, width: 80, height: 80))
    context.setFillColor(color(0x1D1F24))
    context.fillEllipse(in: CGRect(x: center.x - 19, y: center.y - 19, width: 38, height: 38))
    context.setFillColor(color(0xF6EEDF))
    for index in 0..<6 {
        context.saveGState()
        context.translateBy(x: center.x, y: center.y)
        context.rotate(by: CGFloat(index) * .pi / 3)
        context.fill(CGRect(x: -4, y: 11, width: 8, height: 12))
        context.restoreGState()
    }
}

func draw(_ context: CGContext) {
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.32))
    context.addPath(rounded(plate, 186))
    context.setFillColor(color(0xF2622E))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(rounded(plate, 186))
    context.clip()
    gradient(context, [0xFFB04A, 0xF2622E, 0xD9342B], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))
    context.restoreGState()

    let body = CGRect(x: 178, y: 296, width: 668, height: 432)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: color(0x5A1206, 0.45))
    context.addPath(rounded(body, 40))
    context.setFillColor(color(0x24262C))
    context.fillPath()
    context.restoreGState()
    context.saveGState()
    context.addPath(rounded(body, 40))
    context.clip()
    gradient(context, [0x34373F, 0x1F2126], from: CGPoint(x: 512, y: body.maxY), to: CGPoint(x: 512, y: body.minY))
    context.restoreGState()

    let label = CGRect(x: 222, y: 424, width: 580, height: 262)
    context.addPath(rounded(label, 22))
    context.setFillColor(color(0xF6EEDF))
    context.fillPath()
    for (index, hex) in [0xD9342B, 0xF2622E, 0xFFB04A].enumerated() {
        context.setFillColor(color(UInt32(hex)))
        context.fill(CGRect(x: label.minX, y: 636 - CGFloat(index) * 22, width: label.width, height: 16))
    }

    let window = CGRect(x: 322, y: 448, width: 380, height: 116)
    context.saveGState()
    context.addPath(rounded(window, 58))
    context.clip()
    context.setFillColor(color(0x1D1F24))
    context.fill(window)
    reel(context, center: CGPoint(x: 394, y: 506), tape: 74)
    reel(context, center: CGPoint(x: 630, y: 506), tape: 52)
    context.restoreGState()

    let base = CGMutablePath()
    base.move(to: CGPoint(x: 286, y: body.minY))
    base.addLine(to: CGPoint(x: 738, y: body.minY))
    base.addLine(to: CGPoint(x: 698, y: 388))
    base.addLine(to: CGPoint(x: 326, y: 388))
    base.closeSubpath()
    context.addPath(base)
    context.setFillColor(color(0x3A3D46))
    context.fillPath()
    context.setFillColor(color(0x15161A))
    for x in [386.0, 638.0] {
        context.fillEllipse(in: CGRect(x: x - 13, y: 329, width: 26, height: 26))
    }
    for x in [470.0, 554.0] {
        context.addPath(rounded(CGRect(x: x - 12, y: 330, width: 24, height: 24), 5))
        context.fillPath()
    }

    context.setFillColor(color(0x4A4E59))
    for point in [CGPoint(x: 208, y: 698), CGPoint(x: 816, y: 698), CGPoint(x: 208, y: 326), CGPoint(x: 816, y: 326)] {
        context.fillEllipse(in: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
    }
}

func render(pixels: Int, to url: URL) throws {
    let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.interpolationQuality = .high
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    draw(context)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    try render(pixels: points, to: output.appendingPathComponent("icon_\(points)x\(points).png"))
    try render(pixels: points * 2, to: output.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
print(output.path)
