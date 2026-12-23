namespace Negaflow.Shell.Develop;

/// <summary>
/// 미리 준비할 이웃의 차례입니다. 필름스트립에 보이는 차례에서, 넘기던 방향의 다음 사진을 먼저
/// 고릅니다. macOS <c>noteSelectionStep</c> · <c>neighborToPrepare</c> 와 같은 규칙입니다.
/// </summary>
public sealed class NeighborPreviewOrder
{
    private int step = 1;

    public void NoteSelection(IReadOnlyList<string> order, string? previousId, string selectedId)
    {
        ArgumentNullException.ThrowIfNull(order);
        int from = IndexOf(order, previousId);
        int to = IndexOf(order, selectedId);
        if (from < 0 || to < 0 || from == to)
        {
            return;
        }
        step = to > from ? 1 : -1;
    }

    /// <summary>가까운 이웃입니다. 넘기던 쪽이 먼저이고 되돌아갈 쪽이 뒤입니다.</summary>
    public IReadOnlyList<string> Around(IReadOnlyList<string> order, string currentId)
    {
        ArgumentNullException.ThrowIfNull(order);
        int index = IndexOf(order, currentId);
        if (index < 0)
        {
            return [];
        }
        List<string> neighbors = [];
        foreach (int target in (ReadOnlySpan<int>)[index + step, index - step])
        {
            if (target >= 0 && target < order.Count)
            {
                neighbors.Add(order[target]);
            }
        }
        return neighbors;
    }

    private static int IndexOf(IReadOnlyList<string> order, string? id)
    {
        for (int index = 0; id is not null && index < order.Count; ++index)
        {
            if (string.Equals(order[index], id, StringComparison.Ordinal))
            {
                return index;
            }
        }
        return -1;
    }
}
