import XCTest
import CoreImage
import ImageIO
@testable import Chromabase

final class ExportMetadataPolicyTests: XCTestCase {
    func testPoliciesFilterActualTIFFMetadataByCategory() throws {
        let metadata = sourceMetadata()
        let expectations: [(ExportMetadataPolicy, Bool, Bool, Bool)] = [
            (.all, true, true, true),
            (.removeLocation, false, true, true),
            (.copyrightOnly, false, true, false),
            (.minimal, false, false, false),
        ]

        for (policy, hasLocation, hasCopyright, hasCamera) in expectations {
            let url = temporaryURL("metadata-\(policy.rawValue).tif")
            defer { try? FileManager.default.removeItem(at: url) }
            try ExportEngine.write(
                CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8)),
                to: url,
                format: .tiff16,
                using: CIContext(),
                metadata: ExportMeta(
                    sourceMetadata: metadata,
                    metadataPolicy: policy
                ),
                options: ExportOptions(metadataPolicy: policy)
            )

            let properties = try imageProperties(url)
            let tiff = dictionary(properties[kCGImagePropertyTIFFDictionary])
            let exif = dictionary(properties[kCGImagePropertyExifDictionary])
            let iptc = dictionary(properties[kCGImagePropertyIPTCDictionary])
            let gps = dictionary(properties[kCGImagePropertyGPSDictionary])
            XCTAssertEqual(!gps.isEmpty, hasLocation, policy.rawValue)
            XCTAssertEqual(iptc[kCGImagePropertyIPTCCity as String] != nil, hasLocation, policy.rawValue)
            XCTAssertEqual(
                iptc[kCGImagePropertyIPTCCopyrightNotice as String] as? String == "Copyright 2026",
                hasCopyright,
                policy.rawValue
            )
            XCTAssertEqual(
                tiff[kCGImagePropertyTIFFMake as String] as? String == "Source Camera"
                    || exif["Make"] as? String == "Source Camera",
                hasCamera,
                policy.rawValue
            )
        }
    }

    func testSidecarXMPUsesSameFilteredMetadataPolicy() {
        let source = sourceMetadata()
        for policy in ExportMetadataPolicy.allCases {
            var sidecar = Sidecar(
                filmType: .colorNegative,
                parameters: DevelopParameters()
            )
            sidecar.exportMetadataPolicy = policy
            sidecar.exportSourceMetadata = source.filtered(for: policy)
            let packet = sidecar.xmpPacket()

            XCTAssertTrue(packet.contains("negaflow:ExportMetadataPolicy=\"\(policy.rawValue)\""))
            XCTAssertEqual(packet.contains("photoshop:City=\"Seoul\""), policy == .all)
            XCTAssertEqual(
                packet.contains("dc:rights=\"Copyright 2026\""),
                policy == .all || policy == .removeLocation || policy == .copyrightOnly
            )
            XCTAssertEqual(packet.contains("tiff:Make=\"Source Camera\""), policy == .all || policy == .removeLocation)
            XCTAssertEqual(packet.contains("exif:GPSLatitude=\"37,30.000000N\""), policy == .all)
        }
    }

    /// 남위·서경·해수면 아래가 XMP 를 거쳐도 그대로여야 한다. 십진수만 적으면 북위·동경으로 읽힌다.
    func testXMPKeepsHemispheresAndDepthWhenReadBack() throws {
        func written(_ gps: [CFString: ExportSourceMetadata.Value]) throws -> [CFString: Any] {
            var sidecar = Sidecar(filmType: .colorNegative, parameters: DevelopParameters())
            sidecar.exportSourceMetadata = ExportSourceMetadata(
                gps: Dictionary(uniqueKeysWithValues: gps.map { ($0.key as String, $0.value) }))
            let xmp = try XCTUnwrap(CGImageMetadataCreateFromXMPData(Data(sidecar.xmpPacket().utf8) as CFData))
            let pixel = try XCTUnwrap(ChromabaseEngine.sharedLinearRenderContext.createCGImage(
                CIImage(color: .blue), from: CGRect(x: 0, y: 0, width: 4, height: 4)))
            let data = NSMutableData()
            let output = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImageAndMetadata(output, pixel, xmp, nil)
            XCTAssertTrue(CGImageDestinationFinalize(output))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data, nil))
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            return properties?[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
        }
        for (latitude, north, longitude, east) in [
            (33.8688, "S", 70.6693, "W"), (37.5, "N", 127.0, "E"), (59.9999999999, "N", 179.9999999999, "W"),
        ] {
            let gps = try written([
                kCGImagePropertyGPSLatitude: .number(latitude), kCGImagePropertyGPSLatitudeRef: .string(north),
                kCGImagePropertyGPSLongitude: .number(longitude), kCGImagePropertyGPSLongitudeRef: .string(east),
                kCGImagePropertyGPSAltitude: .number(12.5), kCGImagePropertyGPSAltitudeRef: .integer(1),
            ])
            XCTAssertEqual(try XCTUnwrap(gps[kCGImagePropertyGPSLatitude] as? Double), latitude, accuracy: 1e-6)
            XCTAssertEqual(gps[kCGImagePropertyGPSLatitudeRef] as? String, north)
            XCTAssertEqual(try XCTUnwrap(gps[kCGImagePropertyGPSLongitude] as? Double), longitude, accuracy: 1e-6)
            XCTAssertEqual(gps[kCGImagePropertyGPSLongitudeRef] as? String, east)
            XCTAssertEqual(try XCTUnwrap(gps[kCGImagePropertyGPSAltitude] as? Double), 12.5, accuracy: 1e-3)
            XCTAssertEqual(gps[kCGImagePropertyGPSAltitudeRef] as? Int, 1)
        }
        // 방위를 모르면 틀린 쪽으로 읽히느니 적지 않는다.
        XCTAssertNil(try written([kCGImagePropertyGPSLatitude: .number(33.8)])[kCGImagePropertyGPSLatitude])
    }

    func testJPEGLocationRemovalAffectsActualEncodedMetadata() throws {
        for policy in [ExportMetadataPolicy.all, .removeLocation] {
            let url = temporaryURL("metadata-\(policy.rawValue).jpg")
            defer { try? FileManager.default.removeItem(at: url) }
            try ExportEngine.write(
                CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16)),
                to: url,
                format: .jpeg,
                using: CIContext(),
                metadata: ExportMeta(
                    sourceMetadata: sourceMetadata(),
                    metadataPolicy: policy
                ),
                options: ExportOptions(metadataPolicy: policy)
            )

            let properties = try imageProperties(url)
            let iptc = dictionary(properties[kCGImagePropertyIPTCDictionary])
            let gps = dictionary(properties[kCGImagePropertyGPSDictionary])
            XCTAssertEqual(!gps.isEmpty, policy == .all)
            XCTAssertEqual(
                iptc[kCGImagePropertyIPTCCity as String] as? String == "Seoul",
                policy == .all
            )
            XCTAssertEqual(
                iptc[kCGImagePropertyIPTCCopyrightNotice as String] as? String,
                "Copyright 2026"
            )
        }
    }

    func testLegacyOptionsAndSidecarEncodingDefaultToMinimalPolicy() throws {
        let legacyOptions = Data(#"{"colorSpace":"sRGB","dpi":0}"#.utf8)
        XCTAssertEqual(
            try JSONDecoder().decode(ExportOptions.self, from: legacyOptions).metadataPolicy,
            .minimal
        )

        let legacyEncoding = Data(#"{"colorSpace":"sRGB","dpi":0,"jpegQuality":0.95,"preserveAlpha":false,"tiffBitDepth":16,"tiffCompression":"none"}"#.utf8)
        XCTAssertNil(
            try JSONDecoder().decode(Sidecar.ExportEncodingInfo.self, from: legacyEncoding)
                .metadataPolicy
        )
    }

    private func sourceMetadata() -> ExportSourceMetadata {
        ExportSourceMetadata(
            tiff: [
                kCGImagePropertyTIFFMake as String: .string("Source Camera"),
                kCGImagePropertyTIFFArtist as String: .string("Photographer"),
                kCGImagePropertyTIFFCopyright as String: .string("Copyright 2026"),
            ],
            exif: [
                kCGImagePropertyExifLensModel as String: .string("Source Lens"),
            ],
            iptc: [
                kCGImagePropertyIPTCObjectName as String: .string("Frame Title"),
                kCGImagePropertyIPTCCity as String: .string("Seoul"),
                kCGImagePropertyIPTCCopyrightNotice as String: .string("Copyright 2026"),
            ],
            gps: [
                kCGImagePropertyGPSLatitude as String: .number(37.5),
                kCGImagePropertyGPSLatitudeRef as String: .string("N"),
                kCGImagePropertyGPSLongitude as String: .number(127.0),
                kCGImagePropertyGPSLongitudeRef as String: .string("E"),
            ]
        )
    }

    private func imageProperties(_ url: URL) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        )
    }

    private func dictionary(_ value: Any?) -> [String: Any] {
        value as? [String: Any] ?? [:]
    }

    private func temporaryURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("negaflow-\(UUID().uuidString)-\(name)")
    }
}
