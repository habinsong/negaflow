import AppKit
import Chromabase
import ImageIO
import UniformTypeIdentifiers

/// 사진을 번호 붙은 판과 사진마다의 수치로 답한다. 보는 도구와 사진을 바꾸는 도구가 같이 쓴다.
@MainActor
struct AgentPhotoReport {
    static let photosPerSheet = 16
    static let maximumPhotos = 64
    static let renderingWait = Duration.seconds(60)

    let model: AppModel

    /// 다 그려질 때까지 기다렸다가 답한다. 사진이 너무 많으면 기다리지 않고 장수만 준다.
    func reply(
        for frames: [ScanFrame], adding fields: [String: AgentJSON?] = [:], report: (AgentJSON) -> Void = { _ in }
    ) async throws -> AgentReply {
        guard frames.count <= Self.maximumPhotos else {
            return AgentReply(.compact(fields.merging(["count": AgentJSON(frames.count), "rendering": true]) { $1 }))
        }
        await AgentRendering(model: model).waitUntilRendered(frames, for: Self.renderingWait, report: report)
        let thumbnails = await thumbnails(of: frames)
        let shown = frames.compactMap { thumbnails[$0.id] }
        var sheets: [AgentImage] = []
        for start in stride(from: 0, to: shown.count, by: Self.photosPerSheet) {
            sheets.append(try AgentImageEncoder.sheet(
                Array(shown[start..<min(start + Self.photosPerSheet, shown.count)]), firstNumber: start + 1
            ))
        }
        let photos = AgentJSON.array(await describe(frames, thumbnails))
        return AgentReply(.compact(fields.merging(["photos": photos]) { $1 }), images: sheets)
    }

    /// 사진마다 판의 번호, 수치, 기본값과 다른 현상 값.
    func describe(_ frames: [ScanFrame], _ images: [UUID: CGImage]) async -> [AgentJSON] {
        let pictures = frames.map { images[$0.id] }
        let measured = await Task.detached(priority: .userInitiated) {
            pictures.map { $0.flatMap(HistogramSampler.compute).map(AgentHistogramReport.describe) }
        }.value
        let rendering = AgentRendering(model: model)
        var number = 0
        return zip(frames, measured).map { frame, measured in
            if images[frame.id] != nil { number += 1 }
            let settings = AgentDevelopFields.changes(frame.params)
            return AgentJSON.compact([
                "id": .string(AgentPhotoIndex.reference(frame.id)),
                "name": .string(frame.displayName),
                "n": images[frame.id] == nil ? nil : AgentJSON(number),
                "settings": settings == [:] ? nil : settings,
                "rendering": rendering.isRendering(frame) ? true : nil,
            ]).merging(measured ?? [:])
        }
    }

    private func thumbnails(of frames: [ScanFrame]) async -> [UUID: CGImage] {
        let missing = frames.filter { $0.thumbnailImage == nil }
        if !missing.isEmpty { await model.loadThumbnailsFromDisk(for: missing).value }
        for frame in missing where frame.thumbnailImage == nil && model.isSourceAvailable(frame) {
            await AgentRendering(model: model).settle(frame)
        }
        var images: [UUID: CGImage] = [:]
        for frame in frames {
            images[frame.id] = (frame.thumbnailImage ?? frame.developedImage).flatMap(HistogramSampler.cgImage)
        }
        return images
    }
}

enum AgentHistogramReport {
    static func percentile(_ counts: [Int], _ fraction: Double) -> Int {
        let total = counts.reduce(0, +)
        guard total > 0 else { return 0 }
        var seen = 0
        for (index, count) in counts.enumerated() {
            seen += count
            if Double(seen) >= Double(total) * fraction { return index * 256 / counts.count + 128 / counts.count }
        }
        return 255
    }

    static func describe(_ bins: HistogramBins) -> AgentJSON {
        func share(_ counts: (red: Int, green: Int, blue: Int)) -> AgentJSON {
            let most = max(counts.red, counts.green, counts.blue)
            return .number((Double(most) / Double(max(bins.totalPixels, 1)) * 1_000).rounded() / 10)
        }
        return [
            "luma_5_50_95": .array([0.05, 0.5, 0.95].map { AgentJSON(percentile(bins.luma, $0)) }),
            "median_rgb": .array([bins.r, bins.g, bins.b].map { AgentJSON(percentile($0, 0.5)) }),
            "clipped_percent": [share(bins.shadowClipCounts), share(bins.highlightClipCounts)],
        ]
    }
}

enum AgentImageEncoder {
    private static let columns = 4
    private static let gap = 6.0
    private static let label = 22.0

    static func jpeg(_ image: CGImage, longEdge: Int) throws -> AgentImage {
        let scale = min(1, Double(longEdge) / Double(max(image.width, image.height)))
        let size = CGSize(width: (Double(image.width) * scale).rounded(), height: (Double(image.height) * scale).rounded())
        return try draw(size) { $0.draw(image, in: CGRect(origin: .zero, size: size)) }
    }

    /// 사진 위에 번호를 적은 판. 칸은 가장 넓은 사진과 가장 높은 사진에 맞춘다.
    static func sheet(_ images: [CGImage], firstNumber: Int) throws -> AgentImage {
        let columns = min(columns, images.count), rows = (images.count + columns - 1) / columns
        let edge = DevelopFrameRenderer.thumbnailMaxDimension
        let sizes = images.map { image in
            let scale = min(1, edge / Double(max(image.width, image.height)))
            return CGSize(width: (Double(image.width) * scale).rounded(), height: (Double(image.height) * scale).rounded())
        }
        let cell = CGSize(width: sizes.map(\.width).max() ?? edge, height: (sizes.map(\.height).max() ?? edge) + label)
        let size = CGSize(
            width: Double(columns) * (cell.width + gap) - gap, height: Double(rows) * (cell.height + gap) - gap
        )
        return try draw(size) { context in
            for (index, image) in images.enumerated() {
                let left = Double(index % columns) * (cell.width + gap)
                let top = size.height - Double(index / columns) * (cell.height + gap)
                let number = NSAttributedString(string: "\(firstNumber + index)", attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 17, weight: .bold), .foregroundColor: NSColor.white,
                ])
                context.textPosition = CGPoint(x: left + 4, y: top - label + 5)
                CTLineDraw(CTLineCreateWithAttributedString(number), context)
                context.draw(image, in: CGRect(
                    x: left, y: top - label - sizes[index].height, width: sizes[index].width, height: sizes[index].height
                ))
            }
        }
    }

    private static func draw(_ size: CGSize, _ body: (CGContext) -> Void) throws -> AgentImage {
        guard size.width >= 1, size.height >= 1, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { throw AgentToolError("the picture could not be drawn") }
        context.interpolationQuality = .high
        context.setFillColor(gray: 0.12, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        body(context)
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw AgentToolError("the picture could not be encoded")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw AgentToolError("the picture could not be encoded") }
        return AgentImage(jpeg: data as Data)
    }
}
