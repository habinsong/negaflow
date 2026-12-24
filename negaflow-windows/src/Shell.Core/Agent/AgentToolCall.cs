using System.Text.Json.Nodes;

namespace Negaflow.Shell.Agent;

/// <summary>
/// 모델에게 그대로 돌려줄 수 있는 실패 이유. 무엇을 고쳐 다시 부르면 되는지 적습니다.
/// </summary>
public sealed class AgentToolException(string message) : Exception(message);

public sealed record AgentReply(JsonNode Body, IReadOnlyList<byte[]> Images)
{
    public AgentReply(JsonNode body) : this(body, [])
    {
    }

    public static AgentReply Done => new(new JsonObject { ["ok"] = true });
}

/// <summary>도구 인자. 없는 값·틀린 형식을 모델이 고칠 수 있는 말로 알립니다.</summary>
public sealed class AgentArguments(JsonNode? value)
{
    public JsonObject Fields { get; } = value as JsonObject ?? [];

    public JsonNode? this[string key] => Fields[key];

    public bool Has(string key) => Fields[key] is not null;

    public string String(string key) =>
        OptionalString(key) ?? throw new AgentToolException($"{key} is required");

    public string? OptionalString(string key) =>
        AgentJson.String(Fields[key])?.Trim() is { Length: > 0 } text ? text : null;

    /// <summary>빈 문자열도 뜻이 있는 칸(제목 지우기 등)에 씁니다.</summary>
    public string? RawString(string key) => AgentJson.String(Fields[key]);

    public IReadOnlyList<string> Strings(string key) => Fields[key] switch
    {
        JsonArray values => [.. values.Select(AgentJson.String).OfType<string>()],
        { } single when AgentJson.String(single) is { } text => [text],
        _ => [],
    };

    public bool? Bool(string key) => AgentJson.Bool(Fields[key]);

    public double? Double(string key, double minimum = double.NegativeInfinity, double maximum = double.PositiveInfinity)
    {
        if (Fields[key] is not { } value)
        {
            return null;
        }
        if (AgentJson.Number(value) is not { } number || !double.IsFinite(number))
        {
            throw new AgentToolException($"{key} must be a number");
        }
        return number >= minimum && number <= maximum
            ? number
            : throw new AgentToolException(FormattableString.Invariant(
                $"{key} must be between {minimum} and {maximum}"));
    }

    public int? Int(string key, int minimum = int.MinValue, int maximum = int.MaxValue)
    {
        if (Double(key) is not { } number)
        {
            return null;
        }
        if (Math.Round(number) != number || number is < int.MinValue or > int.MaxValue)
        {
            throw new AgentToolException($"{key} must be an integer");
        }
        int integer = (int)number;
        return integer >= minimum && integer <= maximum
            ? integer
            : throw new AgentToolException($"{key} must be between {minimum} and {maximum}");
    }

    /// <summary>정해진 이름 가운데 하나를 고릅니다.</summary>
    public T? Choice<T>(string key, IReadOnlyList<(string Name, T Value)> choices) where T : struct =>
        OptionalString(key) is { } text ? Pick(key, text, choices) : null;

    public IReadOnlyList<T> Choices<T>(string key, IReadOnlyList<(string Name, T Value)> choices)
        where T : struct => [.. Strings(key).Select(text => Pick(key, text, choices))];

    private static T Pick<T>(string key, string text, IReadOnlyList<(string Name, T Value)> choices)
    {
        foreach ((string name, T value) in choices)
        {
            if (string.Equals(name, text, StringComparison.Ordinal))
            {
                return value;
            }
        }
        throw new AgentToolException($"{key} must be one of {string.Join(", ", choices.Select(choice => choice.Name))}");
    }

    public (double X, double Y)? Point(string key) => Fields[key] is { } value ? Point(value, key) : null;

    public static (double X, double Y) Point(JsonNode? value, string name) =>
        UnitNumbers(value, 2) is { } numbers
            ? (numbers[0], numbers[1])
            : throw new AgentToolException($"{name} must be [x, y] with both values between 0 and 1");

    public AgentRect? Rect(string key) => Fields[key] is { } value ? Rect(value, key) : null;

    public static AgentRect Rect(JsonNode? value, string name) =>
        UnitNumbers(value, 4) is { } numbers && numbers[2] > 0 && numbers[3] > 0 &&
        numbers[0] + numbers[2] <= 1.0001 && numbers[1] + numbers[3] <= 1.0001
            ? new AgentRect(numbers[0], numbers[1], numbers[2], numbers[3])
            : throw new AgentToolException($"{name} must be [x, y, width, height] inside 0…1");

    private static double[]? UnitNumbers(JsonNode? value, int count)
    {
        if (value is not JsonArray array || array.Count != count)
        {
            return null;
        }
        double[] numbers = new double[count];
        for (int index = 0; index < count; ++index)
        {
            if (AgentJson.Number(array[index]) is not { } number || !double.IsFinite(number) || number is < 0 or > 1)
            {
                return null;
            }
            numbers[index] = number;
        }
        return numbers;
    }
}

/// <summary>보이는 사진 위의 사각형. 왼쪽 위가 원점이고 값은 0…1 입니다.</summary>
public readonly record struct AgentRect(double X, double Y, double Width, double Height);
