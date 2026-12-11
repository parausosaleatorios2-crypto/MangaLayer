import CoreGraphics
import Foundation
import Vision

/// On-device "MangaLayer Lite" engine: works offline, no server needed.
/// - Tap selection (region growing across flat colours, stopped by lineart) with positive / negative points
/// - Lineart-aware reconstruction (push-pull membrane fill + cel-palette snap + contour continuation)
/// - Subject lifting with Apple Vision (iOS 17) for character / background separation
/// The heavy semantic decomposition (eyes, hair, clothing…) runs on the GPU backend.
enum LocalEngine {

    // MARK: Lineart

    static func luma(_ img: RGBAImage) -> [Float] {
        var out = [Float](repeating: 0, count: img.count)
        for i in 0..<img.count {
            let r = Float(img.pixels[i * 4]), g = Float(img.pixels[i * 4 + 1]), b = Float(img.pixels[i * 4 + 2])
            out[i] = 0.299 * r + 0.587 * g + 0.114 * b
        }
        return out
    }

    /// Dark, thin strokes (wide dark fills are not lines).
    static func lineart(_ img: RGBAImage, threshold: Float = 95) -> Mask {
        let w = img.width, h = img.height
        let L = luma(img)
        var dark = Mask(width: w, height: h)
        for i in 0..<img.count { dark.bits[i] = L[i] < threshold && img.pixels[i * 4 + 3] > 0 }
        // opening with radius 4 finds wide dark areas
        let wide = dark.adjusted(-4).adjusted(4)
        var lines = dark.subtracting(wide)
        // strokes drawn over dark fills: noticeably darker than a 9px neighbourhood mean
        let mean = boxBlur(L, w: w, h: h, r: 4)
        for i in 0..<img.count where wide.bits[i] && mean[i] - L[i] > 18 { lines.bits[i] = true }
        let core = wide.adjusted(-2)
        for i in 0..<img.count where L[i] < 45 && !core.bits[i] { lines.bits[i] = true }
        return lines
    }

    static func boxBlur(_ v: [Float], w: Int, h: Int, r: Int) -> [Float] {
        var tmp = [Float](repeating: 0, count: v.count), out = tmp
        for y in 0..<h {
            var acc: Float = 0
            for x in -r...r { acc += v[y * w + min(max(x, 0), w - 1)] }
            for x in 0..<w {
                tmp[y * w + x] = acc / Float(2 * r + 1)
                acc += v[y * w + min(x + r + 1, w - 1)] - v[y * w + max(x - r, 0)]
            }
        }
        for x in 0..<w {
            var acc: Float = 0
            for y in -r...r { acc += tmp[min(max(y, 0), h - 1) * w + x] }
            for y in 0..<h {
                out[y * w + x] = acc / Float(2 * r + 1)
                acc += tmp[min(y + r + 1, h - 1) * w + x] - tmp[max(y - r, 0) * w + x]
            }
        }
        return out
    }

    // MARK: Tap selection

    struct TapPoint: Equatable { var x: Int; var y: Int; var positive: Bool }

    /// Grow from each positive point through pixels whose colour is within `tolerance` of the
    /// seed colour; lineart blocks growth. Enclosed details (pupil inside an eye) and the
    /// region's own outline are absorbed. Negative points remove their local region.
    static func select(_ img: RGBAImage, points: [TapPoint], tolerance: Float = 28, lines: Mask? = nil, expand: Int = 0) -> Mask {
        let ln = lines ?? lineart(img)
        var mask = Mask(width: img.width, height: img.height)
        for p in points where p.positive { mask = mask | flood(img, x: p.x, y: p.y, tolerance: tolerance, lines: ln) }
        if mask.isEmpty { return mask }
        // absorb outline + enclosed interior
        let near = ln & mask.adjusted(3)
        var closed = mask | near
        closed = closed | holes(of: closed, limit: closed.count * 3)
        mask = closed | (ln & closed.adjusted(2))
        for p in points where !p.positive { mask = mask.subtracting(flood(img, x: p.x, y: p.y, tolerance: tolerance * 0.7, lines: ln)) }
        return expand == 0 ? mask : mask.adjusted(expand)
    }

    static func flood(_ img: RGBAImage, x: Int, y: Int, tolerance: Float, lines: Mask) -> Mask {
        let w = img.width, h = img.height
        var out = Mask(width: w, height: h)
        guard x >= 0, y >= 0, x < w, y < h else { return out }
        let s = (y * w + x) * 4
        let sr = Float(img.pixels[s]), sg = Float(img.pixels[s + 1]), sb = Float(img.pixels[s + 2])
        let tol2 = tolerance * tolerance
        if lines.bits[y * w + x] {
            // tapped a stroke: select the connected stroke
            var stack = [y * w + x]
            out.bits[y * w + x] = true
            while let i = stack.popLast() {
                let cx = i % w, cy = i / w
                for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1), (-1, -1), (1, 1), (-1, 1), (1, -1)] {
                    let nx = cx + dx, ny = cy + dy
                    guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                    let j = ny * w + nx
                    if !out.bits[j] && lines.bits[j] { out.bits[j] = true; stack.append(j) }
                }
            }
            return out
        }
        var stack = [y * w + x]
        out.bits[y * w + x] = true
        while let i = stack.popLast() {
            let cx = i % w, cy = i / w
            for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                let nx = cx + dx, ny = cy + dy
                guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                let j = ny * w + nx
                if out.bits[j] || lines.bits[j] || img.pixels[j * 4 + 3] == 0 { continue }
                let dr = Float(img.pixels[j * 4]) - sr, dg = Float(img.pixels[j * 4 + 1]) - sg, db = Float(img.pixels[j * 4 + 2]) - sb
                if dr * dr + dg * dg + db * db <= tol2 { out.bits[j] = true; stack.append(j) }
            }
        }
        return out
    }

    /// Pixels enclosed by `mask` (not reachable from the border without crossing it).
    static func holes(of mask: Mask, limit: Int = .max) -> Mask {
        let w = mask.width, h = mask.height
        var outside = Mask(width: w, height: h)
        var stack: [Int] = []
        for x in 0..<w { stack.append(x); stack.append((h - 1) * w + x) }
        for y in 0..<h { stack.append(y * w); stack.append(y * w + w - 1) }
        while let i = stack.popLast() {
            if outside.bits[i] || mask.bits[i] { continue }
            outside.bits[i] = true
            let x = i % w, y = i / w
            if x > 0 { stack.append(i - 1) }
            if x < w - 1 { stack.append(i + 1) }
            if y > 0 { stack.append(i - w) }
            if y < h - 1 { stack.append(i + w) }
        }
        var out = Mask(width: w, height: h)
        var n = 0
        for i in 0..<(w * h) where !outside.bits[i] && !mask.bits[i] { out.bits[i] = true; n += 1 }
        return n <= limit ? out : Mask(width: w, height: h)
    }

    // MARK: Reconstruction

    /// Redraws `hole` using only pixels inside `context` (default: everything else).
    /// strength 0 = keep original, 1 = full reconstruction. `variant` changes the method (regenerate).
    static func reconstruct(_ img: RGBAImage, hole: Mask, context: Mask? = nil, strength: Float = 1,
                            preserveLines: Bool = true, variant: Int = 0) -> RGBAImage {
        guard !hole.isEmpty else { return img }
        let w = img.width, h = img.height
        // working window around the hole
        var minX = w, minY = h, maxX = 0, maxY = 0
        for i in 0..<hole.bits.count where hole.bits[i] {
            let x = i % w, y = i / w
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
        let m = 40
        let x0 = max(0, minX - m), y0 = max(0, minY - m), x1 = min(w - 1, maxX + m), y1 = min(h - 1, maxY + m)
        let cw = x1 - x0 + 1, ch = y1 - y0 + 1
        let lines = lineart(img)
        var known = [Bool](repeating: false, count: cw * ch)
        var colour = [Float](repeating: 0, count: cw * ch * 3)
        var holeLocal = [Bool](repeating: false, count: cw * ch)
        let lineGrow = lines.adjusted(1)
        for y in 0..<ch {
            for x in 0..<cw {
                let gi = (y + y0) * w + (x + x0), li = y * cw + x
                holeLocal[li] = hole.bits[gi]
                let inCtx = context?.bits[gi] ?? true
                known[li] = inCtx && !hole.bits[gi] && !lineGrow.bits[gi] && img.pixels[gi * 4 + 3] > 0
                for c in 0..<3 { colour[li * 3 + c] = Float(img.pixels[gi * 4 + c]) }
            }
        }
        if !known.contains(true) {
            for i in 0..<known.count where !holeLocal[i] { known[i] = true }
        }
        var fill = pushPull(colour, known: known, w: cw, h: ch)
        if variant % 2 == 0 { celSnap(&fill, colour: colour, known: known, hole: holeLocal, w: cw, h: ch) }

        var out = img
        let a = max(0, min(1, strength))
        for y in 0..<ch {
            for x in 0..<cw where holeLocal[y * cw + x] {
                let gi = (y + y0) * w + (x + x0), li = y * cw + x
                for c in 0..<3 {
                    let v = a * fill[li * 3 + c] + (1 - a) * Float(img.pixels[gi * 4 + c])
                    out.pixels[gi * 4 + c] = UInt8(max(0, min(255, v + 0.5)))
                }
                out.pixels[gi * 4 + 3] = 255
            }
        }
        if preserveLines { continueContours(&out, lines: lines, hole: hole, context: context) }
        return out
    }

    /// Pyramid push-pull + membrane relaxation (smooth fill that follows shading gradients).
    static func pushPull(_ colour: [Float], known: [Bool], w: Int, h: Int) -> [Float] {
        var levelsC: [[Float]] = [], levelsW: [[Float]] = [], dims: [(Int, Int)] = []
        var c = colour, wt = known.map { $0 ? Float(1) : 0 }
        for i in 0..<(w * h) { for k in 0..<3 { c[i * 3 + k] *= wt[i] } }
        var cw = w, ch = h
        levelsC.append(c); levelsW.append(wt); dims.append((cw, ch))
        while cw > 2 || ch > 2 {
            let nw = (cw + 1) / 2, nh = (ch + 1) / 2
            var nc = [Float](repeating: 0, count: nw * nh * 3), nwt = [Float](repeating: 0, count: nw * nh)
            for y in 0..<ch {
                for x in 0..<cw {
                    let j = (y / 2) * nw + x / 2, i = y * cw + x
                    nwt[j] += wt[i]
                    for k in 0..<3 { nc[j * 3 + k] += c[i * 3 + k] }
                }
            }
            for j in 0..<(nw * nh) {
                let s = nwt[j]
                let norm = min(s, 1)
                if s > 0 { for k in 0..<3 { nc[j * 3 + k] = nc[j * 3 + k] / s * norm } }
                nwt[j] = norm
            }
            c = nc; wt = nwt; cw = nw; ch = nh
            levelsC.append(c); levelsW.append(wt); dims.append((cw, ch))
        }
        // pull
        var cur = [Float](repeating: 0, count: cw * ch * 3)
        for i in 0..<(cw * ch) { for k in 0..<3 { cur[i * 3 + k] = wt[i] > 0 ? c[i * 3 + k] / wt[i] : 0 } }
        var (pw, ph) = (cw, ch)
        for lvl in stride(from: levelsC.count - 2, through: 0, by: -1) {
            let (lw, lh) = dims[lvl]
            let lc = levelsC[lvl], lwt = levelsW[lvl]
            var next = [Float](repeating: 0, count: lw * lh * 3)
            for y in 0..<lh {
                for x in 0..<lw {
                    let i = y * lw + x
                    // bilinear sample of the coarser level
                    let fx = min(Float(pw - 1), max(0, (Float(x) + 0.5) / 2 - 0.5))
                    let fy = min(Float(ph - 1), max(0, (Float(y) + 0.5) / 2 - 0.5))
                    let ix = Int(fx), iy = Int(fy), ax = fx - Float(ix), ay = fy - Float(iy)
                    let ix1 = min(pw - 1, ix + 1), iy1 = min(ph - 1, iy + 1)
                    for k in 0..<3 {
                        let v00 = cur[(iy * pw + ix) * 3 + k], v10 = cur[(iy * pw + ix1) * 3 + k]
                        let v01 = cur[(iy1 * pw + ix) * 3 + k], v11 = cur[(iy1 * pw + ix1) * 3 + k]
                        let up = (v00 * (1 - ax) + v10 * ax) * (1 - ay) + (v01 * (1 - ax) + v11 * ax) * ay
                        let wv = lwt[i]
                        let own = wv > 0 ? lc[i * 3 + k] / wv : 0
                        next[i * 3 + k] = wv * own + (1 - wv) * up
                    }
                }
            }
            cur = next; pw = lw; ph = lh
        }
        // relaxation inside unknown area
        for _ in 0..<40 {
            var nxt = cur
            for y in 0..<h {
                for x in 0..<w where !known[y * w + x] {
                    let l = y * w + max(0, x - 1), r = y * w + min(w - 1, x + 1)
                    let u = max(0, y - 1) * w + x, d = min(h - 1, y + 1) * w + x
                    let i = y * w + x
                    for k in 0..<3 { nxt[i * 3 + k] = 0.25 * (cur[l * 3 + k] + cur[r * 3 + k] + cur[u * 3 + k] + cur[d * 3 + k]) }
                }
            }
            cur = nxt
        }
        return cur
    }

    /// Snap the smooth fill to the tones found on the hole boundary (restores cel shading).
    static func celSnap(_ fill: inout [Float], colour: [Float], known: [Bool], hole: [Bool], w: Int, h: Int) {
        var samples: [(Float, Float, Float)] = []
        for y in 0..<h {
            for x in 0..<w where known[y * w + x] {
                var nearHole = false
                for dy in -4...4 where !nearHole {
                    for dx in -4...4 {
                        let nx = x + dx, ny = y + dy
                        if nx >= 0, ny >= 0, nx < w, ny < h, hole[ny * w + nx] { nearHole = true; break }
                    }
                }
                if nearHole { let i = (y * w + x) * 3; samples.append((colour[i], colour[i + 1], colour[i + 2])) }
            }
        }
        guard samples.count >= 8 else { return }
        // tiny k-means (k ≤ 4)
        var centers = [samples[0], samples[samples.count / 3], samples[2 * samples.count / 3], samples[samples.count - 1]]
        for _ in 0..<8 {
            var sum = [(Float, Float, Float, Float)](repeating: (0, 0, 0, 0), count: centers.count)
            for s in samples {
                var best = 0, bd = Float.greatestFiniteMagnitude
                for (k, c) in centers.enumerated() {
                    let d = (s.0 - c.0) * (s.0 - c.0) + (s.1 - c.1) * (s.1 - c.1) + (s.2 - c.2) * (s.2 - c.2)
                    if d < bd { bd = d; best = k }
                }
                sum[best].0 += s.0; sum[best].1 += s.1; sum[best].2 += s.2; sum[best].3 += 1
            }
            for k in 0..<centers.count where sum[k].3 > 0 { centers[k] = (sum[k].0 / sum[k].3, sum[k].1 / sum[k].3, sum[k].2 / sum[k].3) }
        }
        for i in 0..<(w * h) where hole[i] {
            let f = (fill[i * 3], fill[i * 3 + 1], fill[i * 3 + 2])
            var best = centers[0], bd = Float.greatestFiniteMagnitude
            for c in centers {
                let d = (f.0 - c.0) * (f.0 - c.0) + (f.1 - c.1) * (f.1 - c.1) + (f.2 - c.2) * (f.2 - c.2)
                if d < bd { bd = d; best = c }
            }
            fill[i * 3] = 0.85 * best.0 + 0.15 * f.0
            fill[i * 3 + 1] = 0.85 * best.1 + 0.15 * f.1
            fill[i * 3 + 2] = 0.85 * best.2 + 0.15 * f.2
        }
    }

    /// Join strokes that enter the hole from opposite sides with compatible directions.
    static func continueContours(_ img: inout RGBAImage, lines: Mask, hole: Mask, context: Mask?) {
        let w = img.width
        let ring = hole.adjusted(2).subtracting(hole)
        var entries: [(CGPoint, CGVector)] = []
        var visited = Mask(width: w, height: img.height)
        for i in 0..<ring.bits.count where ring.bits[i] && lines.bits[i] && !visited.bits[i] && (context?.bits[i] ?? true) {
            // gather this stroke's pixels inside the ring
            var stack = [i], pts: [CGPoint] = []
            visited.bits[i] = true
            while let j = stack.popLast() {
                pts.append(CGPoint(x: j % w, y: j / w))
                for d in [-1, 1, -w, w] {
                    let k = j + d
                    if k >= 0, k < ring.bits.count, ring.bits[k], lines.bits[k], !visited.bits[k] { visited.bits[k] = true; stack.append(k) }
                }
            }
            guard pts.count >= 2 else { continue }
            let cx = pts.map(\.x).reduce(0, +) / CGFloat(pts.count), cy = pts.map(\.y).reduce(0, +) / CGFloat(pts.count)
            // direction from line pixels within 12 px
            var sxx: CGFloat = 0, syy: CGFloat = 0, sxy: CGFloat = 0, n: CGFloat = 0
            let r = 12
            for dy in -r...r {
                for dx in -r...r {
                    let x = Int(cx) + dx, y = Int(cy) + dy
                    guard x >= 0, y >= 0, x < w, y < img.height, lines.bits[y * w + x], !hole.bits[y * w + x] else { continue }
                    sxx += CGFloat(dx * dx); syy += CGFloat(dy * dy); sxy += CGFloat(dx * dy); n += 1
                }
            }
            guard n >= 4 else { continue }
            let angle = 0.5 * atan2(2 * sxy, sxx - syy)
            entries.append((CGPoint(x: cx, y: cy), CGVector(dx: cos(angle), dy: sin(angle))))
        }
        var used = Set<Int>()
        let cosT = cos(25.0 * .pi / 180)
        for i in 0..<entries.count where !used.contains(i) {
            var best: Int? = nil, bestScore = CGFloat(cosT)
            for j in (i + 1)..<max(i + 1, entries.count) where !used.contains(j) {
                let v = CGVector(dx: entries[j].0.x - entries[i].0.x, dy: entries[j].0.y - entries[i].0.y)
                let len = hypot(v.dx, v.dy)
                guard len > 4 else { continue }
                let u = CGVector(dx: v.dx / len, dy: v.dy / len)
                let s = min(abs(u.dx * entries[i].1.dx + u.dy * entries[i].1.dy), abs(u.dx * entries[j].1.dx + u.dy * entries[j].1.dy))
                if s > bestScore { bestScore = s; best = j }
            }
            guard let j = best else { continue }
            used.insert(i); used.insert(j)
            var seg = Mask(width: w, height: img.height)
            seg.stroke(from: entries[i].0, to: entries[j].0, radius: 1.2, value: true)
            for k in 0..<seg.bits.count where seg.bits[k] && hole.bits[k] {
                img.pixels[k * 4] = 30; img.pixels[k * 4 + 1] = 26; img.pixels[k * 4 + 2] = 32; img.pixels[k * 4 + 3] = 255
            }
        }
    }

    // MARK: Vision subject lifting (character vs background)

    static func subjectMask(_ img: RGBAImage) async throws -> Mask {
        guard let cg = img.cgImage() else { return Mask(width: img.width, height: img.height) }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        try handler.perform([request])
        guard let obs = request.results?.first else { return Mask(width: img.width, height: img.height) }
        let buffer = try obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let bw = CVPixelBufferGetWidth(buffer), bh = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return Mask(width: img.width, height: img.height) }
        var m = Mask(width: img.width, height: img.height)
        for y in 0..<img.height {
            let sy = min(bh - 1, y * bh / img.height)
            let row = base.advanced(by: sy * rowBytes).assumingMemoryBound(to: Float32.self)
            for x in 0..<img.width {
                let sx = min(bw - 1, x * bw / img.width)
                m.bits[y * img.width + x] = row[sx] > 0.5
            }
        }
        return m
    }

    /// Offline quick decomposition: character layer + reconstructed background plate.
    static func quickDecompose(_ img: RGBAImage) async throws -> [LayerItem] {
        let subject = try await subjectMask(img)
        guard !subject.isEmpty else { throw EngineError.nothingFound }
        let character = RGBAImage.cutout(img, mask: subject)
        let plate = reconstruct(img, hole: subject.adjusted(2), context: subject.adjusted(2).inverted(), preserveLines: false)
        return [
            LayerItem(name: "Fundo (reconstruído)", category: .background, image: plate, z: 0, reconstruction: .reconstructed, group: "Fundo"),
            LayerItem(name: "Personagem", category: .body, image: character, z: 10, reconstruction: .original, group: "Personagem"),
        ]
    }
}

enum EngineError: LocalizedError {
    case nothingFound, invalidImage
    var errorDescription: String? {
        switch self {
        case .nothingFound: return "Nenhum elemento encontrado. Tente tocar em outra área ou use o servidor de IA."
        case .invalidImage: return "Não foi possível ler a imagem."
        }
    }
}
