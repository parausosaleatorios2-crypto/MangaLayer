import CoreGraphics
import UIKit

/// Straight (non-premultiplied) 8-bit RGBA pixel buffer, top-left origin.
/// Every MangaLayer layer is a full-canvas RGBAImage so coordinates are never lost.
struct RGBAImage: Equatable {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int, fill: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0)) {
        self.width = width
        self.height = height
        var p = [UInt8](repeating: 0, count: width * height * 4)
        if fill != (0, 0, 0, 0) {
            for i in stride(from: 0, to: p.count, by: 4) {
                p[i] = fill.0; p[i + 1] = fill.1; p[i + 2] = fill.2; p[i + 3] = fill.3
            }
        }
        self.pixels = p
    }

    init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height * 4)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    static func == (a: RGBAImage, b: RGBAImage) -> Bool {
        a.width == b.width && a.height == b.height && a.pixels == b.pixels
    }

    var count: Int { width * height }

    @inline(__always) func index(_ x: Int, _ y: Int) -> Int { (y * width + x) * 4 }

    @inline(__always) func alpha(_ i: Int) -> UInt8 { pixels[i * 4 + 3] }

    /// Decode any CGImage into straight RGBA (un-premultiplying).
    init?(cgImage: CGImage, maxSide: Int? = nil) {
        var w = cgImage.width, h = cgImage.height
        if let maxSide, max(w, h) > maxSide {
            let s = Double(maxSide) / Double(max(w, h))
            w = max(1, Int(Double(w) * s)); h = max(1, Int(Double(h) * s))
        }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ok: Bool = buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        for i in stride(from: 0, to: buf.count, by: 4) {
            let a = Int(buf[i + 3])
            if a > 0 && a < 255 {
                buf[i] = UInt8(min(255, Int(buf[i]) * 255 / a))
                buf[i + 1] = UInt8(min(255, Int(buf[i + 1]) * 255 / a))
                buf[i + 2] = UInt8(min(255, Int(buf[i + 2]) * 255 / a))
            }
        }
        self.init(width: w, height: h, pixels: buf)
    }

    init?(uiImage: UIImage, maxSide: Int? = nil) {
        let fixed = uiImage.normalizedOrientation()
        guard let cg = fixed.cgImage else { return nil }
        self.init(cgImage: cg, maxSide: maxSide)
    }

    init?(pngData: Data) {
        guard let img = UIImage(data: pngData), let cg = img.cgImage else { return nil }
        self.init(cgImage: cg)
    }

    /// Opaque copy (flattened on white) – the "original illustration" representation.
    func flattened() -> RGBAImage {
        var out = self
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Int(pixels[i + 3])
            if a < 255 {
                out.pixels[i] = UInt8((Int(pixels[i]) * a + 255 * (255 - a)) / 255)
                out.pixels[i + 1] = UInt8((Int(pixels[i + 1]) * a + 255 * (255 - a)) / 255)
                out.pixels[i + 2] = UInt8((Int(pixels[i + 2]) * a + 255 * (255 - a)) / 255)
                out.pixels[i + 3] = 255
            }
        }
        return out
    }

    func cgImage() -> CGImage? {
        // CoreGraphics wants premultiplied data for RGBA bitmaps
        var pre = pixels
        for i in stride(from: 0, to: pre.count, by: 4) {
            let a = Int(pre[i + 3])
            if a < 255 {
                pre[i] = UInt8(Int(pre[i]) * a / 255)
                pre[i + 1] = UInt8(Int(pre[i + 1]) * a / 255)
                pre[i + 2] = UInt8(Int(pre[i + 2]) * a / 255)
            }
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let provider = CGDataProvider(data: Data(pre) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    func uiImage() -> UIImage? { cgImage().map { UIImage(cgImage: $0) } }

    func pngData() -> Data? { uiImage()?.pngData() }

    /// Tight bounds of non-transparent pixels (x, y, w, h); zero rect when empty.
    func bounds() -> CGRect {
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where pixels[(row + x) * 4 + 3] > 0 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        if maxX < 0 { return .zero }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    var isEmpty: Bool {
        stride(from: 3, to: pixels.count, by: 4).allSatisfy { pixels[$0] == 0 }
    }

    func crop(_ r: CGRect) -> RGBAImage {
        let x0 = Int(r.minX), y0 = Int(r.minY), w = Int(r.width), h = Int(r.height)
        var out = RGBAImage(width: max(1, w), height: max(1, h))
        guard w > 0, h > 0 else { return out }
        for y in 0..<h {
            let src = ((y0 + y) * width + x0) * 4
            let dst = y * w * 4
            out.pixels.replaceSubrange(dst..<(dst + w * 4), with: pixels[src..<(src + w * 4)])
        }
        return out
    }

    /// Cut out pixels of `source` where mask is true.
    static func cutout(_ source: RGBAImage, mask: Mask) -> RGBAImage {
        var out = RGBAImage(width: source.width, height: source.height)
        for i in 0..<source.count where mask.bits[i] {
            out.pixels[i * 4] = source.pixels[i * 4]
            out.pixels[i * 4 + 1] = source.pixels[i * 4 + 1]
            out.pixels[i * 4 + 2] = source.pixels[i * 4 + 2]
            out.pixels[i * 4 + 3] = source.pixels[i * 4 + 3]
        }
        return out
    }

    /// Porter-Duff over, bottom to top.
    static func composite(_ layers: [RGBAImage], width: Int, height: Int) -> RGBAImage {
        var acc = [Float](repeating: 0, count: width * height * 4)
        for l in layers where l.width == width && l.height == height {
            for i in 0..<(width * height) {
                let sa = Float(l.pixels[i * 4 + 3]) / 255
                if sa == 0 { continue }
                let da = acc[i * 4 + 3]
                let oa = sa + da * (1 - sa)
                for c in 0..<3 {
                    let s = Float(l.pixels[i * 4 + c]) / 255
                    acc[i * 4 + c] = (s * sa + acc[i * 4 + c] * da * (1 - sa)) / max(oa, 1e-6)
                }
                acc[i * 4 + 3] = oa
            }
        }
        var out = RGBAImage(width: width, height: height)
        for i in 0..<acc.count { out.pixels[i] = UInt8(max(0, min(255, acc[i] * 255 + 0.5))) }
        return out
    }
}

/// Binary selection mask, same size as the canvas.
struct Mask: Equatable {
    let width: Int
    let height: Int
    var bits: [Bool]

    init(width: Int, height: Int, value: Bool = false) {
        self.width = width
        self.height = height
        self.bits = [Bool](repeating: value, count: width * height)
    }

    init(alphaOf img: RGBAImage, threshold: UInt8 = 0) {
        self.init(width: img.width, height: img.height)
        for i in 0..<img.count { bits[i] = img.pixels[i * 4 + 3] > threshold }
    }

    var count: Int { bits.reduce(0) { $0 + ($1 ? 1 : 0) } }
    var isEmpty: Bool { !bits.contains(true) }

    subscript(x: Int, y: Int) -> Bool {
        get { bits[y * width + x] }
        set { bits[y * width + x] = newValue }
    }

    static func | (a: Mask, b: Mask) -> Mask { var o = a; for i in 0..<o.bits.count { o.bits[i] = a.bits[i] || b.bits[i] }; return o }
    static func & (a: Mask, b: Mask) -> Mask { var o = a; for i in 0..<o.bits.count { o.bits[i] = a.bits[i] && b.bits[i] }; return o }
    func inverted() -> Mask { var o = self; for i in 0..<o.bits.count { o.bits[i].toggle() }; return o }
    func subtracting(_ b: Mask) -> Mask { var o = self; for i in 0..<o.bits.count where b.bits[i] { o.bits[i] = false }; return o }

    /// Square-ish dilation (r > 0) / erosion (r < 0) using separable passes.
    func adjusted(_ r: Int) -> Mask {
        if r == 0 { return self }
        let grow = r > 0
        let rad = abs(r)
        var tmp = self
        // horizontal
        for y in 0..<height {
            var row = [Bool](repeating: !grow, count: width)
            for x in 0..<width {
                var v = !grow
                let lo = max(0, x - rad), hi = min(width - 1, x + rad)
                for k in lo...hi {
                    let b = bits[y * width + k]
                    if grow && b { v = true; break }
                    if !grow && !b { v = false; break }
                }
                row[x] = v
            }
            for x in 0..<width { tmp.bits[y * width + x] = row[x] }
        }
        var out = tmp
        for x in 0..<width {
            for y in 0..<height {
                var v = !grow
                let lo = max(0, y - rad), hi = min(height - 1, y + rad)
                for k in lo...hi {
                    let b = tmp.bits[k * width + x]
                    if grow && b { v = true; break }
                    if !grow && !b { v = false; break }
                }
                out.bits[y * width + x] = v
            }
        }
        return out
    }

    /// Paint a round brush stroke segment into the mask.
    mutating func stroke(from a: CGPoint, to b: CGPoint, radius: CGFloat, value: Bool) {
        let dist = max(1, hypot(b.x - a.x, b.y - a.y))
        let steps = Int(ceil(dist / max(1, radius * 0.4)))
        let r = Int(ceil(radius)), r2 = radius * radius
        for s in 0...steps {
            let t = CGFloat(s) / CGFloat(max(1, steps))
            let cx = a.x + (b.x - a.x) * t, cy = a.y + (b.y - a.y) * t
            let ix = Int(cx), iy = Int(cy)
            for dy in -r...r {
                let y = iy + dy
                guard y >= 0, y < height else { continue }
                for dx in -r...r {
                    let x = ix + dx
                    guard x >= 0, x < width else { continue }
                    if CGFloat(dx * dx + dy * dy) <= r2 { bits[y * width + x] = value }
                }
            }
        }
    }

    /// Visual overlay for the canvas.
    func overlay(color: (UInt8, UInt8, UInt8), alpha: UInt8 = 120) -> RGBAImage {
        var img = RGBAImage(width: width, height: height)
        for i in 0..<bits.count where bits[i] {
            img.pixels[i * 4] = color.0; img.pixels[i * 4 + 1] = color.1; img.pixels[i * 4 + 2] = color.2; img.pixels[i * 4 + 3] = alpha
        }
        return img
    }

    func pngData() -> Data? {
        var img = RGBAImage(width: width, height: height)
        for i in 0..<bits.count {
            let v: UInt8 = bits[i] ? 255 : 0
            img.pixels[i * 4] = v; img.pixels[i * 4 + 1] = v; img.pixels[i * 4 + 2] = v; img.pixels[i * 4 + 3] = 255
        }
        return img.pngData()
    }
}

extension UIImage {
    func normalizedOrientation() -> UIImage {
        if imageOrientation == .up { return self }
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in draw(in: CGRect(origin: .zero, size: size)) }
    }
}
