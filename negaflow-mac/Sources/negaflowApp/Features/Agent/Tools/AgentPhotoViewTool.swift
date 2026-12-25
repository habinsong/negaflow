import AppKit
import Chromabase

/// 사진을 그림과 수치로 본다. 기본은 화면 아래 필름스트립이 쓰는 썸네일이라 원본을 다시 풀지 않는다.
@MainActor
struct AgentPhotoViewTool: AgentTool {
    let name = "photo_view"
    let model: AppModel
    let photos: AgentPhotoIndex

    private enum Size: String, CaseIterable { case thumbnail, large }

    private static let largeEdge = 1_024

    func effect(of arguments: AgentArguments) -> AgentToolEffect { .read }

    func run(_ arguments: AgentArguments) async throws -> AgentReply {
        let frames = try photos.resolve(arguments)
        let report = AgentPhotoReport(model: model)
        let sliders = ["sliders": AgentDevelopFields.sliders]
        if try arguments.value("size", as: Size.self) == .large {
            guard frames.count == 1 else { throw AgentToolError("size large takes one photo") }
            guard model.isSourceAvailable(frames[0]) else {
                throw AgentToolError("the original file is missing; size thumbnail still works")
            }
            let image = try await largeImage(frames[0])
            let described = await report.describe(frames, [frames[0].id: image])
            return AgentReply(
                .compact(["photos": .array(described), "sliders": AgentDevelopFields.sliders]),
                images: [try AgentImageEncoder.jpeg(image, longEdge: Self.largeEdge)]
            )
        }
        guard frames.count <= AgentPhotoReport.maximumPhotos else {
            throw AgentToolError("look at \(AgentPhotoReport.maximumPhotos) photos or fewer at once")
        }
        let reply = try await report.reply(for: frames, adding: sliders)
        guard !reply.images.isEmpty else { throw AgentToolError("these photos have no thumbnail yet; try again in a moment") }
        return reply
    }

    private func largeImage(_ frame: ScanFrame) async throws -> CGImage {
        if frame.developedImage == nil || !frame.developedIsSettled { await AgentRendering(model: model).settle(frame) }
        guard let image = (frame.developedImage ?? frame.thumbnailImage).flatMap(HistogramSampler.cgImage) else {
            throw AgentToolError("this photo could not be rendered")
        }
        return image
    }
}
