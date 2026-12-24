using System.Text.Json;
using System.Text.Json.Nodes;
using Negaflow.Catalog;
using Negaflow.Shell.Develop;

namespace Negaflow.Shell.Agent;

/// <summary>목록 한 줄에 담는 사진 정보. 기본값인 칸은 빼서 짧게 만듭니다.</summary>
internal sealed class AgentPhotoSummary(LibraryHostService library)
{
    public JsonObject Brief(LibraryFrameSnapshot photo) => AgentJson.Fields(
        ("id", AgentPhotoIndex.Reference(photo.Id)),
        ("name", LibraryFrameNaming.DisplayName(photo)),
        ("flag", photo.PickState == FramePickState.Unflagged ? null : AgentJson.Name(photo.PickState)),
        ("rating", photo.Rating == 0 ? null : photo.Rating),
        ("process", AgentDevelopNames.Text(AgentDevelopNames.Process(photo))),
        ("target", photo.DevelopTarget == DevelopTarget.Main ? null : AgentDevelopNames.Text(photo.DevelopTarget)),
        ("copy", AgentJson.Flag(photo.IsVirtualCopy)),
        ("preview", AgentJson.Flag(photo.IsPreviewScan)),
        ("ir", AgentJson.Flag(!string.IsNullOrEmpty(photo.InfraredPath))));

    public JsonObject Detail(LibraryFrameSnapshot photo)
    {
        AppMetadataOverlay? overlay = photo.AppMetadata;
        JsonObject detail = Brief(photo);
        LibrarySourceMetadata? source = photo.SourceMetadata;
        string[] collections = [.. library.Collections
            .Where(collection => collection.FrameIds.Contains(photo.Id))
            .Select(collection => collection.Name)];
        foreach ((string key, JsonNode? value) in new (string, JsonNode?)[]
        {
            ("file", photo.SourcePath),
            ("available", AgentPhotoIndex.IsAvailable(library, photo)),
            ("pixels", source is { PixelWidth: > 0, PixelHeight: > 0 } size
                ? AgentJson.Numbers(size.PixelWidth, size.PixelHeight) : null),
            ("bits", source is { BitsPerSample: > 0 } depth ? (int)depth.BitsPerSample : null),
            ("title", overlay?.Title),
            ("caption", overlay?.Caption),
            ("keywords", overlay is { Keywords.Count: > 0 } ? AgentJson.Array(overlay.Keywords) : null),
            ("copyright", overlay?.Copyright),
            ("shot", Shot(overlay?.FilmShot)),
            ("roll", library.RollFor(photo.Id)?.Name),
            ("collections", collections.Length == 0 ? null : AgentJson.Array(collections)),
            ("defect_layers", photo.DefectRecipe is { Items.Count: > 0 } recipe ? recipe.Items.Count : null),
        })
        {
            if (value is not null)
            {
                detail[key] = value;
            }
        }
        return detail;
    }

    public static JsonObject? Shot(FilmShotMetadata? shot) => shot is not { IsEmpty: false } value ? null : AgentJson.Fields(
        ("cameraMake", value.CameraMake),
        ("cameraModel", value.CameraModel),
        ("lensModel", value.LensModel),
        ("filmStock", value.FilmStock),
        ("isoSpeed", value.IsoSpeed),
        ("exposureTimeSeconds", value.ExposureTimeSeconds),
        ("fNumber", value.FNumber),
        ("focalLengthMM", value.FocalLengthMm));
}
