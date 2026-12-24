import AppKit
import Chromabase
import ImageIO
import UniformTypeIdentifiers

/// 사진을 눈으로 보거나 수치로 잰다. 기본은 화면 아래 필름스트립이 쓰는 썸네일이라 원본을 다시 풀지 않는다.
@MainActor
struct AgentPhotoViewTool: AgentTool {
    let name = "photo_view"
    let model: AppModel
    let photos: AgentPhotoIndex

    private enum Mode: String, CaseIterable { case look, measure }
    private enum Size: String, CaseIterable { case thumbnail, large }

    static let largeEdge = 1_024
    static let sheetColumns = 4
    static let maximumSheetPhotos = 16

    func effect(of arguments: AgentArguments) -> AgentToolEffect { .read }

    func run(_ arguments: AgentArguments) async throws -> AgentReply {
        let frames = try photos.resolve(arguments)
        if try arguments.value("mode", as: Mode.self) == .measure { return try await measure(frames) }
        if try arguments.value("size", as: Size.self) == .large {
            guard frames.count == 1 else { throw AgentToolError("size large takes one photo") }
            guard model.isSourceAvailable(frames[0]) else {
                throw AgentToolError("the original file is missing; size thumbnail still works")
            }
            let image = try await largeImage(frames[0])
            return AgentReply(caption(frames), images: [try AgentImageEncoder.jpeg(image, longEdge: Self.largeEdge)])
        }
        guard frames.count <= Self.maximumSheetPhotos else {
            throw AgentToolError("look at \(Self.maximumSheetPhotos) photos or fewer at once")
        }
        let thumbnails = await loadThumbnails(frames)
        let missing = frames.filter { thumbnails[$0.id] == nil }
        guard missing.count < frames.count else { throw AgentToolError("these photos have no thumbnail yet; try again in a moment") }
        let images = frames.compactMap { frame in thumbnails[frame.id].map { (frame, $0) } }
        // 여러 장은 한 장의 판으로 묶는다. 이미지 하나 값으로 읽는다.
        let image = images.count == 1
            ? try AgentImageEncoder.jpeg(images[0].1, longEdge: 512)
            : try AgentImageEncoder.sheet(images.map(\.1), columns: Self.sheetColumns)
        return AgentReply(caption(images.map(\.0)), images: [image])
    }

    private func caption(_ frames: [ScanFrame]) -> AgentJSON {
        [
            "order": .array(frames.map { .string(AgentPhotoIndex.reference($0.id)) }),
            "columns": AgentJSON(min(frames.count, Self.sheetColumns)),
        ]
    }

    private func loadThumbnails(_ frames: [ScanFrame]) async -> [UUID: CGImage] {
        let missing = frames.filter { $0.thumbnailImage == nil }
        if !missing.isEmpty { await model.loadThumbnailsFromDisk(for: missing).value }
        for frame in missing where frame.thumbnailImage == nil { await AgentRendering(model: model).settle(frame) }
        var images: [UUID: CGImage] = [:]
        for frame in frames {
            images[frame.id] = (frame.thumbnailImage ?? frame.developedImage).flatMap(HistogramSampler.cgImage)
        }
        return images
    }

    private func largeImage(_ frame: ScanFrame) async throws -> CGImage {
        if frame.developedImage == nil || !frame.developedIsSettled { await AgentRendering(model: model).settle(frame) }
        guard let image = (frame.developedImage ?? frame.thumbnailImage).flatMap(HistogramSampler.cgImage) else {
            throw AgentToolError("this photo could not be rendered")
        }
        return image
    }

    /// 밝기·채널 분포를 글자로 준다. 이미지보다 훨씬 짧고 색을 정확히 비교할 수 있다.
    private func measure(_ frames: [ScanFrame]) async throws -> AgentReply {
        guard frames.count <= 40 else { throw AgentToolError("measure at most 40 photos at once") }
        let thumbnails = await loadThumbnails(frames)
        let sources = frames.map { frame in
            (AgentPhotoIndex.reference(frame.id), frame.developedImage.flatMap(HistogramSampler.cgImage) ?? thumbnails[frame.id])
        }
        let results = await Task.detached(priority: .userInitiated) {
            sources.map { id, image in image.flatMap(HistogramSampler.compute).map { AgentHistogramReport.describe($0, id: id) } }
        }.value
        return AgentReply(.array(results.compactMap { $0 }))
    }
}

enum AgentHistogramReport {
    static func describe(_ bins: HistogramBins, id: String) -> AgentJSON {
        func percentile(_ counts: [Int], _ fraction: Double) -> Int {
            let total = counts.reduce(0, +)
            guard total > 0 else { return 0 }
            var seen = 0
            for (index, count) in counts.enumerated() {
                seen += count
                if Double(seen) >= Double(total) * fraction { return index * 256 / counts.count + 128 / counts.count }
            }
            return 255
        }
        func mean(_ counts: [Int]) -> Int {
            let total = counts.reduce(0, +)
            guard total > 0 else { return 0 }
            let sum = counts.enumerated().reduce(0) { $0 + $1.element * ($1.offset * 256 / counts.count + 128 / counts.count) }
            return sum / total
        }
        func share(_ count: Int) -> AgentJSON {
            .number((Double(count) / Double(max(bins.totalPixels, 1)) * 1_000).rounded() / 10)
        }
        let shadows = [bins.shadowClipCounts.red, bins.shadowClipCounts.green, bins.shadowClipCounts.blue]
        let highlights = [bins.highlightClipCounts.red, bins.highlightClipCounts.green, bins.highlightClipCounts.blue]
        return [
            "id": .string(id),
            "luma_percentiles_1_5_25_50_75_95_99": .array([0.01, 0.05, 0.25, 0.5, 0.75, 0.95, 0.99].map {
                AgentJSON(percentile(bins.luma, $0))
            }),
            "mean_rgb": .array([bins.r, bins.g, bins.b].map { AgentJSON(mean($0)) }),
            "median_rgb": .array([bins.r, bins.g, bins.b].map { AgentJSON(percentile($0, 0.5)) }),
            "black_clip_percent_rgb": .array(shadows.map(share)),
            "white_clip_percent_rgb": .array(highlights.map(share)),
        ]
    }
}

enum AgentImageEncoder {
    static func jpeg(_ image: CGImage, longEdge: Int) throws -> AgentImage {
        let scale = min(1, Double(longEdge) / Double(max(image.width, image.height)))
        let size = CGSize(width: (Double(image.width) * scale).rounded(), height: (Double(image.height) * scale).rounded())
        return try draw(size) { $0.draw(image, in: CGRect(origin: .zero, size: size)) }
    }

    static func sheet(_ images: [CGImage], columns: Int) throws -> AgentImage {
        let columns = min(columns, images.count), cell = 256.0, gap = 6.0
        let rows = (images.count + columns - 1) / columns
        let size = CGSize(width: Double(columns) * (cell + gap) - gap, height: Double(rows) * (cell + gap) - gap)
        return try draw(size) { context in
            for (index, image) in images.enumerated() {
                let scale = min(cell / Double(image.width), cell / Double(image.height))
                let width = Double(image.width) * scale, height = Double(image.height) * scale
                let x = Double(index % columns) * (cell + gap) + (cell - width) / 2
                let top = Double(index / columns) * (cell + gap) + (cell - height) / 2
                context.draw(image, in: CGRect(x: x, y: size.height - top - height, width: width, height: height))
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
