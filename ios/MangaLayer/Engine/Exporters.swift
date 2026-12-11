import Foundation

// MARK: - Big-endian writer

struct BEWriter {
    var data = Data()
    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func u16(_ v: UInt16) { data.append(UInt8(v >> 8)); data.append(UInt8(v & 0xFF)) }
    mutating func i16(_ v: Int16) { u16(UInt16(bitPattern: v)) }
    mutating func u32(_ v: UInt32) { for s in stride(from: 24, through: 0, by: -8) { data.append(UInt8((v >> UInt32(s)) & 0xFF)) } }
    mutating func i32(_ v: Int32) { u32(UInt32(bitPattern: v)) }
    mutating func bytes(_ b: [UInt8]) { data.append(contentsOf: b) }
    mutating func bytes(_ d: Data) { data.append(d) }
    mutating func ascii(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
}

// MARK: - PSD

/// Layered Photoshop document: one raster layer per MangaLayer layer (RLE, 8-bit RGBA),
/// original positions, visibility, Unicode names (luni) and a flattened composite.
enum PSDWriter {
    static func packBits(_ row: ArraySlice<UInt8>) -> [UInt8] {
        let r = Array(row)
        var out: [UInt8] = []
        var i = 0
        let n = r.count
        while i < n {
            var j = i
            while j + 1 < n && r[j + 1] == r[i] && j - i < 127 { j += 1 }
            let run = j - i + 1
            if run >= 3 {
                out.append(UInt8((257 - run) & 0xFF)); out.append(r[i]); i = j + 1; continue
            }
            let start = i
            i += 1
            while i < n && i - start < 128 {
                if i + 2 < n && r[i] == r[i + 1] && r[i + 1] == r[i + 2] { break }
                i += 1
            }
            out.append(UInt8(i - start - 1))
            out.append(contentsOf: r[start..<i])
        }
        return out
    }

    static func rleChannel(_ plane: [UInt8], width: Int, height: Int) -> Data {
        var w = BEWriter()
        w.u16(1)
        var rows: [[UInt8]] = []
        for y in 0..<height { rows.append(packBits(plane[(y * width)..<((y + 1) * width)])) }
        for r in rows { w.u16(UInt16(r.count)) }
        for r in rows { w.bytes(r) }
        return w.data
    }

    static func plane(_ img: RGBAImage, channel: Int) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: img.count)
        for i in 0..<img.count { p[i] = img.pixels[i * 4 + channel] }
        return p
    }

    static func pascalName(_ s: String) -> [UInt8] {
        let ascii = Array(s.folding(options: .diacriticInsensitive, locale: .current).unicodeScalars
            .filter { $0.isASCII }.map { UInt8($0.value) }.prefix(255))
        var b: [UInt8] = [UInt8(ascii.count)] + ascii
        while b.count % 4 != 0 { b.append(0) }
        return b
    }

    static func luni(_ s: String) -> Data {
        var body = BEWriter()
        let utf16 = Array(s.utf16)
        body.u32(UInt32(utf16.count))
        for c in utf16 { body.u16(c) }
        while body.data.count % 4 != 0 { body.u8(0) }
        var w = BEWriter()
        w.ascii("8BIMluni")
        w.u32(UInt32(body.data.count))
        w.bytes(body.data)
        return w.data
    }

    static func write(layers: [LayerItem], width: Int, height: Int) -> Data {
        let ordered = layers.filter { !$0.image.isEmpty }.sorted { $0.z < $1.z }
        var records = BEWriter()
        var channelData = BEWriter()
        for l in ordered {
            let b = l.bounds
            let crop = l.image.crop(b)
            var channels: [(Int16, Data)] = []
            for (cid, ch) in [(Int16(-1), 3), (Int16(0), 0), (Int16(1), 1), (Int16(2), 2)] {
                channels.append((cid, rleChannel(plane(crop, channel: ch), width: crop.width, height: crop.height)))
            }
            records.i32(Int32(b.minY)); records.i32(Int32(b.minX)); records.i32(Int32(b.maxY)); records.i32(Int32(b.maxX))
            records.u16(UInt16(channels.count))
            for (cid, d) in channels { records.i16(cid); records.u32(UInt32(d.count)) }
            records.ascii("8BIMnorm")
            records.u8(255); records.u8(0); records.u8(l.visible ? 0 : 2); records.u8(0)
            var extra = BEWriter()
            extra.u32(0); extra.u32(0)
            extra.bytes(pascalName(l.name))
            extra.bytes(luni(l.name))
            records.u32(UInt32(extra.data.count))
            records.bytes(extra.data)
            for (_, d) in channels { channelData.bytes(d) }
        }
        var layerInfo = BEWriter()
        layerInfo.i16(Int16(ordered.count))
        layerInfo.bytes(records.data)
        layerInfo.bytes(channelData.data)
        if layerInfo.data.count % 2 == 1 { layerInfo.u8(0) }

        var out = BEWriter()
        out.ascii("8BPS"); out.u16(1); out.bytes([UInt8](repeating: 0, count: 6))
        out.u16(4); out.u32(UInt32(height)); out.u32(UInt32(width)); out.u16(8); out.u16(3)
        out.u32(0); out.u32(0)
        out.u32(UInt32(layerInfo.data.count + 8))
        out.u32(UInt32(layerInfo.data.count))
        out.bytes(layerInfo.data)
        out.u32(0)
        let comp = RGBAImage.composite(ordered.filter(\.visible).map(\.image), width: width, height: height)
        out.u16(1)
        let rows: [[[UInt8]]] = (0..<4).map { ch in
            let p = plane(comp, channel: ch)
            return (0..<height).map { y in packBits(p[(y * width)..<((y + 1) * width)]) }
        }
        for ch in rows { for r in ch { out.u16(UInt16(r.count)) } }
        for ch in rows { for r in ch { out.bytes(r) } }
        return out.data
    }
}

// MARK: - ZIP (store method, no compression – PNGs are already compressed)

struct ZipWriter {
    private var body = Data()
    private var central = Data()
    private var count: UInt16 = 0

    static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        d.withUnsafeBytes { raw in
            for b in raw.bindMemory(to: UInt8.self) { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFF_FFFF
    }

    private func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
    private func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)] }

    mutating func add(_ path: String, _ data: Data) {
        let name = Array(path.utf8)
        let crc = ZipWriter.crc32(data)
        let offset = UInt32(body.count)
        var local: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
        local += le16(20) + le16(0x0800) + le16(0) + le16(0) + le16(0x21)
        local += le32(crc) + le32(UInt32(data.count)) + le32(UInt32(data.count)) + le16(UInt16(name.count)) + le16(0)
        body.append(contentsOf: local); body.append(contentsOf: name); body.append(data)
        var c: [UInt8] = [0x50, 0x4B, 0x01, 0x02]
        c += le16(20) + le16(20) + le16(0x0800) + le16(0) + le16(0) + le16(0x21)
        c += le32(crc) + le32(UInt32(data.count)) + le32(UInt32(data.count)) + le16(UInt16(name.count))
        c += le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(offset)
        central.append(contentsOf: c); central.append(contentsOf: name)
        count += 1
    }

    func finish() -> Data {
        var out = body
        let cdOffset = UInt32(out.count)
        out.append(central)
        var end: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
        end += le16(0) + le16(0) + le16(count) + le16(count) + le32(UInt32(central.count)) + le32(cdOffset) + le16(0)
        out.append(contentsOf: end)
        return out
    }
}

// MARK: - Bundle export

enum ExportFormat: String, CaseIterable, Identifiable {
    case psd, png, manifest, preview, sprites
    var id: String { rawValue }
    var title: String {
        switch self {
        case .psd: "PSD em camadas"; case .png: "PNGs transparentes"; case .manifest: "Manifesto JSON"
        case .preview: "Prévia"; case .sprites: "Sprite sheet"
        }
    }
    var icon: String {
        switch self {
        case .psd: "square.3.layers.3d"; case .png: "photo.stack"; case .manifest: "curlybraces"; case .preview: "eye"; case .sprites: "square.grid.3x3"
        }
    }
}

enum Exporter {
    static func slug(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
        let mapped = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "_" }
        let joined = String(mapped).split(separator: "_").joined(separator: "_")
        return joined.isEmpty ? "camada" : joined
    }

    static func fileNames(_ layers: [LayerItem]) -> [String: String] {
        var used = Set<String>(), out: [String: String] = [:]
        for (i, l) in layers.sorted(by: { $0.z < $1.z }).enumerated() {
            var n = String(format: "%02d_%@", i, slug(l.name)), k = 2
            while used.contains(n) { n = String(format: "%02d_%@_%d", i, slug(l.name), k); k += 1 }
            used.insert(n)
            out[l.id] = "layers/\(n).png"
        }
        return out
    }

    static func manifest(_ layers: [LayerItem], width: Int, height: Int) -> Data {
        let names = fileNames(layers)
        var entries: [[String: Any]] = []
        for l in layers.sorted(by: { $0.z < $1.z }) {
            let b = l.bounds
            var e: [String: Any] = [:]
            e["id"] = l.id
            e["name"] = l.name
            e["category"] = l.category.rawValue
            e["x"] = Int(b.minX)
            e["y"] = Int(b.minY)
            e["width"] = Int(b.width)
            e["height"] = Int(b.height)
            e["canvas_width"] = width
            e["canvas_height"] = height
            e["z_order"] = l.z
            e["visible"] = l.visible
            e["locked"] = l.locked
            e["reconstructed"] = l.reconstruction != .original
            e["reconstruction_status"] = l.reconstruction.rawValue
            e["group"] = l.group.map { $0 as Any } ?? NSNull()
            e["parent_id"] = l.parentID.map { $0 as Any } ?? NSNull()
            e["mask_edited"] = l.maskEdited
            e["source"] = l.source
            e["file"] = names[l.id] ?? ""
            entries.append(e)
        }
        let obj: [String: Any] = ["format": "mangalayer.manifest", "version": 1, "canvas": ["width": width, "height": height],
                                  "coordinate_system": "origin top-left, pixels; every PNG is full-canvas",
                                  "side_convention": "left/right = image side (viewer perspective)", "layers": entries]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    static func spriteSheet(_ layers: [LayerItem]) -> (Data, Data) {
        let items = layers.filter { $0.visible && !$0.image.isEmpty }.sorted { $0.z < $1.z }
        let crops = items.map { ($0, $0.bounds, $0.image.crop($0.bounds)) }
        let maxW = max(1024, (crops.map { $0.2.width }.max() ?? 1) + 4)
        var x = 0, y = 0, rowH = 0
        var places: [(LayerItem, CGRect, RGBAImage, Int, Int)] = []
        for c in crops.sorted(by: { $0.2.height > $1.2.height }) {
            if x + c.2.width + 2 > maxW { x = 0; y += rowH + 2; rowH = 0 }
            places.append((c.0, c.1, c.2, x, y))
            x += c.2.width + 2
            rowH = max(rowH, c.2.height)
        }
        var sheet = RGBAImage(width: maxW, height: max(1, y + rowH))
        var frames: [[String: Any]] = []
        for (l, b, img, sx, sy) in places {
            for row in 0..<img.height {
                let src = row * img.width * 4, dst = ((sy + row) * maxW + sx) * 4
                sheet.pixels.replaceSubrange(dst..<(dst + img.width * 4), with: img.pixels[src..<(src + img.width * 4)])
            }
            frames.append(["id": l.id, "name": l.name, "frame": ["x": sx, "y": sy, "w": img.width, "h": img.height],
                           "source": ["x": Int(b.minX), "y": Int(b.minY)], "z_order": l.z])
        }
        let atlas = (try? JSONSerialization.data(withJSONObject: ["frames": frames], options: [.prettyPrinted])) ?? Data()
        return (sheet.pngData() ?? Data(), atlas)
    }

    /// Writes the requested formats to a temporary folder and returns shareable file URLs.
    static func export(layers: [LayerItem], width: Int, height: Int, name: String, formats: Set<ExportFormat>,
                       zip: Bool) throws -> [URL] {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("MangaLayerExport-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let stem = slug(name)
        var files: [(String, Data)] = []
        if formats.contains(.png) {
            let names = fileNames(layers)
            for l in layers { if let d = l.image.pngData() { files.append((names[l.id]!, d)) } }
        }
        if formats.contains(.manifest) { files.append(("manifest.json", manifest(layers, width: width, height: height))) }
        if formats.contains(.psd) { files.append(("\(stem).psd", PSDWriter.write(layers: layers, width: width, height: height))) }
        if formats.contains(.preview) {
            let comp = RGBAImage.composite(layers.filter(\.visible).sorted { $0.z < $1.z }.map(\.image), width: width, height: height)
            if let d = comp.pngData() { files.append(("preview.png", d)) }
        }
        if formats.contains(.sprites) {
            let (sheet, atlas) = spriteSheet(layers)
            files.append(("spritesheet.png", sheet)); files.append(("spritesheet.json", atlas))
        }
        if zip {
            var z = ZipWriter()
            for (p, d) in files { z.add(p, d) }
            let url = base.appendingPathComponent("\(stem)_camadas.zip")
            try z.finish().write(to: url)
            return [url]
        }
        var urls: [URL] = []
        for (p, d) in files {
            let url = base.appendingPathComponent(p)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try d.write(to: url)
            urls.append(url)
        }
        return urls
    }
}
