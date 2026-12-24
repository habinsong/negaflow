import ImageIO

extension Sidecar {
    func exportMetadataXMPAttributes() -> [(String, String)] {
        var attributes: [(String, String)] = []
        if let exportMetadataPolicy {
            attributes.append(("negaflow:ExportMetadataPolicy", exportMetadataPolicy.rawValue))
        }
        guard let source = exportSourceMetadata else { return attributes }

        append(source.tiff, key: kCGImagePropertyTIFFMake, as: "tiff:Make", to: &attributes)
        append(source.tiff, key: kCGImagePropertyTIFFModel, as: "tiff:Model", to: &attributes)
        append(source.tiff, key: kCGImagePropertyTIFFArtist, as: "dc:creator", to: &attributes)
        append(source.tiff, key: kCGImagePropertyTIFFCopyright, as: "dc:rights", to: &attributes)
        append(source.exif, key: kCGImagePropertyExifLensModel, as: "aux:Lens", to: &attributes)
        append(source.iptc, key: kCGImagePropertyIPTCObjectName, as: "dc:title", to: &attributes)
        append(source.iptc, key: kCGImagePropertyIPTCCaptionAbstract, as: "dc:description", to: &attributes)
        append(source.iptc, key: kCGImagePropertyIPTCByline, as: "dc:creator", to: &attributes)
        append(source.iptc, key: kCGImagePropertyIPTCKeywords, as: "dc:subject", to: &attributes)
        append(source.iptc, key: kCGImagePropertyIPTCHeadline, as: "photoshop:Headline", to: &attributes)
        append(source.iptc, key: kCGImagePropertyIPTCCredit, as: "photoshop:Credit", to: &attributes)
        append(source.iptc, key: kCGImagePropertyIPTCSource, as: "photoshop:Source", to: &attributes)
        append(source.iptc, key: kCGImagePropertyIPTCCopyrightNotice, as: "dc:rights", to: &attributes)
        append(source.iptc, key: kCGImagePropertyIPTCRightsUsageTerms, as: "xmpRights:UsageTerms", to: &attributes)
        append(source.iptc, key: kCGImagePropertyIPTCCity, as: "photoshop:City", to: &attributes)
        append(source.iptc, key: kCGImagePropertyIPTCProvinceState, as: "photoshop:State", to: &attributes)
        append(source.iptc, key: kCGImagePropertyIPTCCountryPrimaryLocationName, as: "photoshop:Country", to: &attributes)
        append(source.iptc, key: kCGImagePropertyIPTCSubLocation, as: "Iptc4xmpCore:Location", to: &attributes)
        appendCoordinate(source.gps, key: kCGImagePropertyGPSLatitude, reference: kCGImagePropertyGPSLatitudeRef,
                         hemispheres: "NS", as: "exif:GPSLatitude", to: &attributes)
        appendCoordinate(source.gps, key: kCGImagePropertyGPSLongitude, reference: kCGImagePropertyGPSLongitudeRef,
                         hemispheres: "EW", as: "exif:GPSLongitude", to: &attributes)
        appendAltitude(source.gps, to: &attributes)
        return attributes
    }

    /// XMP 좌표는 `도,분N` 꼴이고 방위가 값 안에 있다. 십진수만 적으면 남위·서경이 북위·동경으로 읽힌다.
    /// 방위를 모르는 값은 어느 쪽인지 알 수 없으니 적지 않는다.
    private func appendCoordinate(
        _ values: [String: ExportSourceMetadata.Value],
        key: CFString,
        reference: CFString,
        hemispheres: String,
        as xmpKey: String,
        to attributes: inout [(String, String)]
    ) {
        guard let degrees = values[key as String]?.doubleValue, (0...180).contains(degrees),
              case .string(let text)? = values[reference as String],
              let hemisphere = text.trimmingCharacters(in: .whitespaces).uppercased().first,
              hemispheres.contains(hemisphere) else { return }
        // 분을 먼저 반올림해 60.000000 분이 나오지 않게 한다.
        let microminutes = Int((degrees * 60 * 1_000_000).rounded())
        let (whole, rest) = microminutes.quotientAndRemainder(dividingBy: 60_000_000)
        let minutes = String(format: "%d.%06d", rest / 1_000_000, rest % 1_000_000)
        attributes.append((xmpKey, "\(whole),\(minutes)\(hemisphere)"))
    }

    /// XMP 고도는 분수이고, 해수면 아래인지는 따로 적는다.
    private func appendAltitude(
        _ values: [String: ExportSourceMetadata.Value],
        to attributes: inout [(String, String)]
    ) {
        guard let meters = values[kCGImagePropertyGPSAltitude as String]?.doubleValue,
              meters.isFinite, abs(meters) < 1_000_000 else { return }
        let belowSeaLevel = meters < 0
            || values[kCGImagePropertyGPSAltitudeRef as String]?.doubleValue == 1
        attributes.append(("exif:GPSAltitude", "\(Int((abs(meters) * 1000).rounded()))/1000"))
        attributes.append(("exif:GPSAltitudeRef", belowSeaLevel ? "1" : "0"))
    }

    private func append(
        _ values: [String: ExportSourceMetadata.Value],
        key: CFString,
        as xmpKey: String,
        to attributes: inout [(String, String)]
    ) {
        guard let value = values[key as String] else { return }
        if let index = attributes.firstIndex(where: { $0.0 == xmpKey }) {
            let existing = attributes[index].1
            if existing != value.stringValue {
                attributes[index].1 = existing + ", " + value.stringValue
            }
        } else {
            attributes.append((xmpKey, value.stringValue))
        }
    }
}
