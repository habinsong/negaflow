using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Text.Json.Nodes;
using Negaflow.Catalog;

namespace Negaflow.Shell;

/// <summary>
/// 사진 행 하나를 읽은 결과를 그 행이 살아 있는 동안 들고 있습니다.
/// </summary>
/// <remarks>
/// 목록에 들어간 행은 제자리에서 고치지 않고 늘 새 객체로 갈아 끼웁니다. 그래서 같은 객체면
/// 같은 내용이고, 편집 한 번에 다시 읽을 사진은 바뀐 한 장뿐입니다. 예전에는 슬라이더 한 칸마다
/// 카탈로그 전체를 JSON 으로 다시 쓰고 다시 읽었습니다.
/// </remarks>
internal sealed class LibraryFrameProjectionCache
{
    private readonly ConditionalWeakTable<JsonObject, Entry> entries = [];

    /// <summary><paramref name="repairs"/> 에는 이번에 새로 되돌린 것만 더합니다.</summary>
    internal Entry Read(JsonObject payload, List<string> repairs)
    {
        if (entries.TryGetValue(payload, out Entry? known))
        {
            return known;
        }
        LibraryFrameReadResult read = Parse(payload);
        // 필드 하나가 규격을 벗어났다고 사진이 목록에서 사라져서는 안 됩니다. macOS 처럼
        // 그 필드만 되돌리고 다시 읽습니다 - 되돌린 값은 payload 에 남아 다음 저장에
        // 그대로 실립니다. 깨진 필드가 둘 이상이면 하나씩 이어서 되돌립니다.
        List<string> repaired = [];
        while (read.Frame is null &&
            LibraryFrameRepair.TryRepair(payload, read.Error, out string action) &&
            !repaired.Contains(action))
        {
            repaired.Add(action);
            read = Parse(payload);
        }
        if (read.Frame is not null)
        {
            repairs.AddRange(repaired);
        }
        var entry = new Entry(
            read,
            payload.TryGetPropertyValue("hasDefectEdits", out JsonNode? node) &&
                node is JsonValue value && value.TryGetValue(out bool declared) && declared);
        entries.Add(payload, entry);
        return entry;
    }

    private static LibraryFrameReadResult Parse(JsonObject payload)
    {
        using JsonDocument document = JsonDocument.Parse(CatalogJson.SerializeCanonical(payload));
        return LibraryFrameReader.Read(document.RootElement);
    }

    internal sealed class Entry(LibraryFrameReadResult read, bool declaresDefectEdits)
    {
        private LibraryFrameSnapshot? projected;

        internal LibraryFrameReadResult Read { get; } = read;

        internal bool DeclaresDefectEdits { get; } = declaresDefectEdits;

        /// <summary>결함 기록과 그 차례를 얹은 사진입니다. 그대로면 앞서 만든 것을 돌려줍니다.</summary>
        internal LibraryFrameSnapshot WithDefects(
            LibraryFrameSnapshot frame,
            DefectRecipeSnapshot? recipe,
            ulong revision)
        {
            bool pending = DeclaresDefectEdits && recipe is null;
            if (projected is { } known &&
                ReferenceEquals(known.DefectRecipe, recipe) &&
                known.DefectRestorePending == pending &&
                known.DefectRecipeRevision == revision)
            {
                return known;
            }
            projected = frame with
            {
                DefectRecipe = recipe,
                DefectRestorePending = pending,
                DefectRecipeRevision = revision,
            };
            return projected;
        }
    }
}
