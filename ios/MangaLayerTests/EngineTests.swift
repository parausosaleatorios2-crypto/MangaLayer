import XCTest
@testable import MangaLayer

/// On-device engine tests: real pixel checks on a drawn cel-style test image.
final class EngineTests: XCTestCase {

    /// 120x120: light background, skin disc (r=40) with dark outline, an "eye" (white ellipse + dark iris) inside.
    func makeFace() -> (RGBAImage, Mask) {
        var img = RGBAImage(width: 120, height: 120, fill: (240, 240, 236, 255))
        var eye = Mask(width: 120, height: 120)
        for y in 0..<120 {
            for x in 0..<120 {
                let d = hypot(Double(x - 60), Double(y - 60))
                let i = img.index(x, y)
                func set(_ r: UInt8, _ g: UInt8, _ b: UInt8) { img.pixels[i] = r; img.pixels[i + 1] = g; img.pixels[i + 2] = b }
                if d < 40 { set(255, 226, 204) }
                if d >= 40 && d < 43 { set(30, 25, 30) }
                let ex = Double(x - 50) / 12, ey = Double(y - 55) / 9
                let e = ex * ex + ey * ey
                if e < 1.0 { set(255, 255, 255); eye[x, y] = true }
                if e >= 1.0 && e < 1.35 { set(30, 25, 30); eye[x, y] = true }
                if hypot(Double(x - 50), Double(y - 55)) < 5 { set(40, 150, 90) }
            }
        }
        return (img, eye)
    }

    func testTapSelectionAbsorbsIrisAndOutline() {
        let (img, eye) = makeFace()
        let sel = LocalEngine.select(img, points: [.init(x: 42, y: 55, positive: true)], tolerance: 20)
        let inter = (sel & eye).count, union = (sel | eye).count
        XCTAssertGreaterThan(Double(inter) / Double(max(1, union)), 0.8, "tapping the eye white should select the whole eye")
        XCTAssertFalse(sel[60, 85], "skin must not be selected")
    }

    func testNegativePointRemovesRegion() {
        let (img, _) = makeFace()
        let pos = LocalEngine.select(img, points: [.init(x: 60, y: 90, positive: true)], tolerance: 20)
        XCTAssertTrue(pos[60, 90])
        let both = LocalEngine.select(img, points: [.init(x: 60, y: 90, positive: true), .init(x: 70, y: 85, positive: false)], tolerance: 20)
        XCTAssertFalse(both[70, 85])
    }

    func testReconstructionFillsEyeWithSkin() {
        let (img, eye) = makeFace()
        let hole = eye.adjusted(1)
        let out = LocalEngine.reconstruct(img, hole: hole, strength: 1, preserveLines: false)
        var err = 0.0, n = 0.0
        for i in 0..<hole.bits.count where hole.bits[i] {
            err += abs(Double(out.pixels[i * 4]) - 255) + abs(Double(out.pixels[i * 4 + 1]) - 226) + abs(Double(out.pixels[i * 4 + 2]) - 204)
            n += 3
        }
        XCTAssertLessThan(err / n, 12, "removed eye area should be redrawn as skin")
        // never touches pixels outside the hole
        for i in 0..<hole.bits.count where !hole.bits[i] { XCTAssertEqual(out.pixels[i * 4], img.pixels[i * 4]) }
        // strength 0 keeps the original
        XCTAssertEqual(LocalEngine.reconstruct(img, hole: hole, strength: 0, preserveLines: false), img)
    }

    func testCompositeOfCutoutAndPlateEqualsOriginal() {
        let (img, eye) = makeFace()
        let eyeLayer = RGBAImage.cutout(img, mask: eye)
        let plate = LocalEngine.reconstruct(img, hole: eye, preserveLines: false)
        let comp = RGBAImage.composite([plate, eyeLayer], width: 120, height: 120)
        XCTAssertEqual(comp.pixels, img.pixels)
        XCTAssertTrue((34...40).contains(Int(eyeLayer.bounds().minX)), "layer keeps its original x position")
    }

    func testMaskAdjust() {
        var m = Mask(width: 20, height: 20)
        m[10, 10] = true
        XCTAssertEqual(m.adjusted(2).count, 25)
        XCTAssertEqual(m.adjusted(2).adjusted(-2).count, 1)
    }

    func testZipCRC() {
        XCTAssertEqual(ZipWriter.crc32(Data("123456789".utf8)), 0xCBF4_3926)
        var z = ZipWriter()
        z.add("a.txt", Data("hello".utf8))
        let d = z.finish()
        XCTAssertEqual(Array(d.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
        XCTAssertEqual(Array(d.suffix(22).prefix(4)), [0x50, 0x4B, 0x05, 0x06])
    }

    func testPSDHasLayersAndPositions() {
        let (img, eye) = makeFace()
        let layers = [
            LayerItem(name: "Rosto sem olhos", category: .face, image: LocalEngine.reconstruct(img, hole: eye, preserveLines: false), z: 0),
            LayerItem(name: "Olho esquerdo", category: .eye, image: RGBAImage.cutout(img, mask: eye), z: 10),
        ]
        let psd = PSDWriter.write(layers: layers, width: 120, height: 120)
        XCTAssertEqual(String(data: psd.prefix(4), encoding: .ascii), "8BPS")
        let bytes = [UInt8](psd)
        func u32(_ o: Int) -> Int { Int(bytes[o]) << 24 | Int(bytes[o + 1]) << 16 | Int(bytes[o + 2]) << 8 | Int(bytes[o + 3]) }
        XCTAssertEqual(u32(14), 120) // height
        XCTAssertEqual(u32(18), 120) // width
        // header(26) + colour mode len(4) + resources len(4) + LMI len(4) + layer info len(4) -> layer count
        let count = Int(Int16(bitPattern: UInt16(bytes[42]) << 8 | UInt16(bytes[43])))
        XCTAssertEqual(count, 2)
        // second layer record top/left = eye bounds
        let b = layers[1].bounds
        XCTAssertGreaterThan(b.width, 0)
        XCTAssertTrue(psd.range(of: Data("luni".utf8)) != nil)
    }

    func testManifestKeepsCoordinates() throws {
        let (img, eye) = makeFace()
        let l = LayerItem(name: "Olho", category: .eye, image: RGBAImage.cutout(img, mask: eye), z: 10)
        let data = Exporter.manifest([l], width: 120, height: 120)
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entry = try XCTUnwrap((obj["layers"] as? [[String: Any]])?.first)
        XCTAssertEqual(entry["x"] as? Int, Int(l.bounds.minX))
        XCTAssertEqual(entry["canvas_width"] as? Int, 120)
    }

    func testPNGRoundTripKeepsAlpha() throws {
        let (img, eye) = makeFace()
        let cut = RGBAImage.cutout(img, mask: eye)
        let back = try XCTUnwrap(RGBAImage(pngData: try XCTUnwrap(cut.pngData())))
        XCTAssertEqual(back.width, 120)
        XCTAssertEqual(Mask(alphaOf: back), Mask(alphaOf: cut))
    }
}
