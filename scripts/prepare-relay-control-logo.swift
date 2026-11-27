import AppKit
import Vision

// Build-time utility only. Never runs in Relay or reads pairing information.
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let source = try String(contentsOf: root.appendingPathComponent("misc/logo 1024x610.svg"), encoding: .utf8)
let marker = "data:image/png;base64,"
guard let start = source.range(of: marker), let end = source[start.upperBound...].firstIndex(of: "\""),
      let data = Data(base64Encoded: String(source[start.upperBound..<end])),
      let bitmap = NSBitmapImageRep(data: data), let original = bitmap.cgImage else {
    fatalError("Expected the supplied SVG's embedded transparent PNG")
}
let width = original.width, height = original.height
let colorSpace = CGColorSpaceCreateDeviceRGB()
let rgba = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
    bytesPerRow: width * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
rgba.draw(original, in: CGRect(x: 0, y: 0, width: width, height: height))
let pixels = rgba.data!.assumingMemoryBound(to: UInt8.self)
// Trace opacity, not the embedded PNG's white paint or hidden RGB pixels.
for i in stride(from: 0, to: width * height * 4, by: 4) {
    let opacity = pixels[i + 3]
    pixels[i] = opacity; pixels[i + 1] = opacity; pixels[i + 2] = opacity; pixels[i + 3] = 255
}
let request = VNDetectContoursRequest()
request.revision = VNDetectContourRequestRevision1
request.detectsDarkOnLight = false
request.contrastAdjustment = 1
request.maximumImageDimension = 1024
try VNImageRequestHandler(cgImage: rgba.makeImage()!).perform([request])
let observation = request.results!.first!
guard observation.topLevelContours.count == 2 else { fatalError("Expected two interlocking logo components") }
let traced = CGMutablePath()
func add(_ contour: VNContour) throws {
    traced.addPath(try contour.polygonApproximation(epsilon: 0.0005).normalizedPath)
    for child in contour.childContours { try add(child) }
}
for contour in observation.topLevelContours { try add(contour) }
var pixelTransform = CGAffineTransform(a: CGFloat(width), b: 0, c: 0, d: -CGFloat(height), tx: 0, ty: CGFloat(height))
let pixelPath = traced.copy(using: &pixelTransform)!
let bounds = pixelPath.boundingBoxOfPath
var trim = CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY)
let path = pixelPath.copy(using: &trim)!
func number(_ x: CGFloat) -> String { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), Double(x)) }
func svgPath(_ path: CGPath) -> String {
    var parts: [String] = []
    path.applyWithBlock { item in
        let e = item.pointee
        func point(_ n: Int) -> String { "\(number(e.points[n].x)) \(number(e.points[n].y))" }
        switch e.type {
        case .moveToPoint: parts.append("M\(point(0))")
        case .addLineToPoint: parts.append("L\(point(0))")
        case .addQuadCurveToPoint: parts.append("Q\(point(0)) \(point(1))")
        case .addCurveToPoint: parts.append("C\(point(0)) \(point(1)) \(point(2))")
        case .closeSubpath: parts.append("Z")
        @unknown default: fatalError("Unsupported path element")
        }
    }
    return parts.joined(separator: " ")
}
let d = svgPath(path)
let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(number(bounds.width)) \(number(bounds.height))\"><path fill=\"black\" fill-rule=\"evenodd\" d=\"\(d)\"/></svg>\n"
try svg.write(to: root.appendingPathComponent("RelayMac/Relay/Assets.xcassets/RelayLogo.imageset/RelayLogo.svg"), atomically: true, encoding: .utf8)
// Preserve the existing symbol-template IDs. Guides fit the actual artwork.
let symbolHeight: CGFloat = 424
let scale = symbolHeight / bounds.height
let symbolWidth = bounds.width * scale
let x = (3300 - symbolWidth) / 2
var symbol = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 3300 2200\"><g id=\"Guides\">"
for size in ["S", "M", "L"] {
    symbol += "<line id=\"Baseline-\(size)\" x1=\"0\" y1=\"1120\" x2=\"3300\" y2=\"1120\"/><line id=\"Capline-\(size)\" x1=\"0\" y1=\"696\" x2=\"3300\" y2=\"696\"/>"
}
symbol += "</g><g id=\"Symbols\">"
for size in ["S", "M", "L"] {
    symbol += "<g id=\"Regular-\(size)\" transform=\"translate(\(number(x)) 696) scale(\(number(scale)))\"><path fill-rule=\"evenodd\" d=\"\(d)\"/></g>"
}
symbol += "</g></svg>\n"
try symbol.write(to: root.appendingPathComponent("RelayIOS/RelayActivityShared/Assets.xcassets/RelayMark.symbolset/RelayMark.svg"), atomically: true, encoding: .utf8)
print("Traced two components; trimmed bounds \(number(bounds.width)) × \(number(bounds.height)); aspect \(number(bounds.width / bounds.height))")
