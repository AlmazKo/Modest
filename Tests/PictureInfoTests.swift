import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import Modest

/// The picture's info: the file's facts, the image's, and the metadata blocks a file carries.
final class PictureInfoTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("modest-info-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func photo(_ name: String, type: UTType, _ properties: [CFString: Any]) -> URL {
        let url = folder.appendingPathComponent(name)
        let context = CGContext(data: nil, width: 32, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let file = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(file, context.makeImage()!, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(file))
        return url
    }

    private func rows(_ sections: [PictureInfo.Section], _ title: String) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (sections.first { $0.title == title }?.rows ?? []).map { ($0.name, $0.value) })
    }

    func testAPhotographTellsItsFileItsImageAndWhatTheCameraWrote() {
        let url = photo("shot.jpg", type: .jpeg, [
            kCGImagePropertyDPIWidth: 240, kCGImagePropertyDPIHeight: 240,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifExposureTime: 1.0 / 250, kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifFocalLength: 35.0,
                                             kCGImagePropertyExifLensModel: "XF35mm"] as [CFString: Any],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "X-T5"] as [CFString: Any],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 25.1972, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 55.27438, kCGImagePropertyGPSLongitudeRef: "E"] as [CFString: Any]])
        let info = PictureInfo.read(url)
        XCTAssertEqual(Array(info.map(\.title).prefix(2)), ["File", "Image"])
        XCTAssertEqual(rows(info, "File")["Name"], "shot.jpg")
        XCTAssertEqual(rows(info, "File")["Kind"], "JPEG")
        XCTAssertNotNil(rows(info, "File")["Size"])
        XCTAssertNotNil(rows(info, "File")["Modified"])
        XCTAssertEqual(rows(info, "Image")["Dimensions"], "32 × 20 px")
        XCTAssertEqual(rows(info, "Image")["Resolution"], "240 dpi")
        XCTAssertEqual(rows(info, "Image")["Color Model"], "RGB")
        XCTAssertEqual(rows(info, "Exif")["Exposure Time"], "1/250 s")
        XCTAssertEqual(rows(info, "Exif")["F Number"], "f/2.8")
        XCTAssertEqual(rows(info, "Exif")["Focal Length"], "35 mm")
        XCTAssertEqual(rows(info, "Exif")["Lens Model"], "XF35mm")
        XCTAssertEqual(rows(info, "TIFF")["Model"], "X-T5")
        XCTAssertEqual(rows(info, "GPS")["Place"], "25.19720° N, 55.27438° E")
        XCTAssertEqual(info.first { $0.title == "GPS" }?.rows.first?.name, "Place")
        XCTAssertEqual(info.first { $0.title == "GPS" }?.rows.first?.link?.absoluteString, "maps://?ll=25.197200,55.274380&q=25.197200,55.274380")
        XCTAssertNil(info.first { $0.title == "Exif" }?.rows.first?.link)
    }

    func testThePlaceLeadsToMapsWithSouthAndWestBelowZero() {
        let place = PictureInfo.place(["Latitude": 33.8688, "LatitudeRef": "S", "Longitude": 70.6693, "LongitudeRef": "W"])
        XCTAssertEqual(place?.text, "33.86880° S, 70.66930° W")
        XCTAssertEqual(place?.map?.absoluteString, "maps://?ll=-33.868800,-70.669300&q=-33.868800,-70.669300")
        XCTAssertNil(PictureInfo.place(["Latitude": 33.8]))                       // half a place is none
        XCTAssertNil(PictureInfo.place(["Latitude": 133.0, "Longitude": 10.0]))   // nor is one off the globe
        let sections = [PictureInfo.Section(title: "GPS", rows: [.init(name: "Place", value: "1° N, 2° E", link: URL(string: "maps://?ll=1,2"))])]
        XCTAssertEqual(PictureInfo.summary(sections), "GPS: Place = 1° N, 2° E -> maps://?ll=1,2")
    }

    func testAPictureWithNoMetadataStillTellsItsFileAndImage() {
        let info = PictureInfo.read(photo("plain.png", type: .png, [:]))
        XCTAssertEqual(rows(info, "File")["Kind"], "PNG")
        XCTAssertEqual(rows(info, "Image")["Dimensions"], "32 × 20 px")
        XCTAssertNil(info.first { $0.title == "GPS" })   // (the system writes a PNG an Exif block of its own)
    }

    func testAFileThatIsNoPictureTellsOnlyTheFile() {
        let url = folder.appendingPathComponent("broken.png")
        try? Data("not a picture".utf8).write(to: url)
        XCTAssertEqual(PictureInfo.read(url).map(\.title), ["File"])
        XCTAssertEqual(PictureInfo.read(folder.appendingPathComponent("absent.png")).first?.rows.first?.value, "absent.png")
    }

    func testBinaryPictureProbeLeavesMislabeledTextEditable() throws {
        let url = photo("small.png", type: .png, [:])
        XCTAssertTrue(PictureSource.binary(url))
        try Data("plain text".utf8).write(to: url)
        XCTAssertFalse(PictureSource.binary(url))
        try XCTUnwrap("wide text".data(using: .utf16LittleEndian)).write(to: url)
        XCTAssertFalse(PictureSource.binary(url))
    }

    func testImageAndTilePixelBudgetsAreCheckedBeforeAllocation() throws {
        let url = photo("small.png", type: .png, [:])
        XCTAssertNotNil(PictureSource.read(url, density: 1, maxPixels: 32 * 20))
        XCTAssertNil(PictureSource.read(url, density: 1, maxPixels: 32 * 20 - 1))
        let source = PictureSource()
        XCTAssertNil(source.bitmap(x: 0, y: 0, w: 8001, h: 8000, zoom: 1))
        XCTAssertNil(source.bitmap(x: 0, y: 0, w: Int.max, h: Int.max, zoom: 1))
    }

    func testTheFormatsNamesAreSpelledInWords() {
        XCTAssertEqual(PictureInfo.words("ExposureTime"), "Exposure Time")
        XCTAssertEqual(PictureInfo.words("ISOSpeedRatings"), "ISO Speed Ratings")
        XCTAssertEqual(PictureInfo.words("FNumber"), "F Number")
        XCTAssertEqual(PictureInfo.words("XResolution"), "X Resolution")
        XCTAssertEqual(PictureInfo.words("Model"), "Model")
        XCTAssertEqual(PictureInfo.words("GPSVersion"), "GPS Version")
    }

    func testValuesAreShownAsALineOfText() {
        XCTAssertEqual(PictureInfo.shown(2.0, named: "ExposureTime"), "2 s")
        XCTAssertTrue(PictureInfo.shown(Double.leastNonzeroMagnitude, named: "ExposureTime").hasSuffix(" s"))
        var nested: Any = "deep"
        for _ in 0..<40 { nested = [nested] }
        XCTAssertEqual(PictureInfo.shown(nested), "…")
        XCTAssertEqual(PictureInfo.shown([1, 0, 2]), "1, 0, 2")
        XCTAssertEqual(PictureInfo.shown(Data(count: 12)), "12 bytes")
        XCTAssertEqual(PictureInfo.shown(true as NSNumber), "Yes")
        XCTAssertEqual(PictureInfo.shown(25.1972), "25.1972")
        XCTAssertEqual(PictureInfo.shown(["LensModel": "A", "Aperture": 2]), "Aperture: 2; Lens Model: A")
        XCTAssertEqual(PictureInfo.shown(String(repeating: "x", count: 400), named: "").count, 400)   // a text is the file's: whole
        XCTAssertEqual(PictureInfo.shown(Array(repeating: 1, count: 400)).count, 301)
    }

    func testTheDumpLineNamesEverySectionAndRow() {
        let sections = [PictureInfo.Section(title: "File", rows: [.init(name: "Name", value: "a.png"), .init(name: "Kind", value: "PNG")]),
                        PictureInfo.Section(title: "Image", rows: [.init(name: "Dimensions", value: "1 × 1 px")])]
        XCTAssertEqual(PictureInfo.summary(sections), "File: Name = a.png; Kind = PNG | Image: Dimensions = 1 × 1 px")
    }
}
