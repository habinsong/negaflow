using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Negaflow.Shell.Agent;

/// <summary>
/// 에이전트 플러그인과 주고받는 JSON 을 다루는 도우미. macOS AgentJSON 과 같은 규칙입니다.
/// </summary>
public static class AgentJson
{
    private static readonly JsonWriterOptions Compact = new()
    {
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    /// <summary>키를 정렬해 씁니다. 같은 상태는 항상 같은 글자라야 모델 쪽 캐시가 맞습니다.</summary>
    public static string Text(JsonNode? value)
    {
        using MemoryStream stream = new();
        using (Utf8JsonWriter writer = new(stream, Compact))
        {
            Write(writer, value);
        }
        return Encoding.UTF8.GetString(stream.GetBuffer(), 0, (int)stream.Length);
    }

    private static void Write(Utf8JsonWriter writer, JsonNode? value)
    {
        switch (value)
        {
            case null:
                writer.WriteNullValue();
                break;
            case JsonObject fields:
                writer.WriteStartObject();
                foreach ((string key, JsonNode? field) in fields.OrderBy(pair => pair.Key, StringComparer.Ordinal))
                {
                    writer.WritePropertyName(key);
                    Write(writer, field);
                }
                writer.WriteEndObject();
                break;
            case JsonArray values:
                writer.WriteStartArray();
                foreach (JsonNode? item in values)
                {
                    Write(writer, item);
                }
                writer.WriteEndArray();
                break;
            default:
                // 1.0 과 1 이 섞이면 같은 상태가 다른 글자가 됩니다.
                if (Number(value) is { } number && number == Math.Truncate(number) && Math.Abs(number) < 1e15)
                {
                    writer.WriteNumberValue((long)number);
                }
                else
                {
                    value.WriteTo(writer);
                }
                break;
        }
    }

    public static double? Number(JsonNode? value)
    {
        if (value is not JsonValue scalar || scalar.GetValueKind() != JsonValueKind.Number)
        {
            return null;
        }
        return scalar.TryGetValue(out double number) ? number
            : scalar.TryGetValue(out decimal exact) ? (double)exact
            : scalar.TryGetValue(out long integer) ? integer
            : scalar.TryGetValue(out int small) ? small
            : double.TryParse(
                scalar.ToJsonString(),
                System.Globalization.NumberStyles.Float,
                System.Globalization.CultureInfo.InvariantCulture,
                out double parsed) ? parsed : null;
    }

    public static string? String(JsonNode? value) =>
        value is JsonValue scalar && scalar.GetValueKind() == JsonValueKind.String
            ? scalar.GetValue<string>()
            : null;

    public static bool? Bool(JsonNode? value) => value is JsonValue scalar
        ? scalar.GetValueKind() switch
        {
            JsonValueKind.True => true,
            JsonValueKind.False => false,
            _ => null,
        }
        : null;

    /// <summary>
    /// 객체는 키마다 겹치고 나머지는 통째로 바꿉니다. <c>null</c> 은 그 키를 지워 기본값으로 되돌립니다.
    /// </summary>
    public static JsonNode? Merge(JsonNode? value, JsonNode? change)
    {
        if (value is not JsonObject fields || change is not JsonObject changes)
        {
            return change?.DeepClone();
        }
        JsonObject merged = (JsonObject)fields.DeepClone();
        foreach ((string key, JsonNode? field) in changes)
        {
            if (field is null)
            {
                _ = merged.Remove(key);
                continue;
            }
            merged[key] = merged[key] is { } current ? Merge(current, field) : field.DeepClone();
        }
        return merged;
    }

    /// <summary><paramref name="original"/> 과 다른 값만 남깁니다. 같으면 null 입니다.</summary>
    public static JsonNode? Difference(JsonNode? value, JsonNode? original)
    {
        if (JsonNode.DeepEquals(value, original))
        {
            return null;
        }
        if (value is not JsonObject fields || original is not JsonObject originals)
        {
            return value?.DeepClone();
        }
        JsonObject changed = [];
        foreach ((string key, JsonNode? field) in fields)
        {
            JsonNode? difference = originals.ContainsKey(key)
                ? Difference(field, originals[key])
                : field?.DeepClone();
            if (difference is not null)
            {
                changed[key] = difference;
            }
        }
        return changed.Count == 0 ? null : changed;
    }

    /// <summary>소수 넷째 자리까지만 씁니다. 토큰만 늘리는 자릿수를 뺍니다.</summary>
    public static JsonNode? Rounded(JsonNode? value) => value switch
    {
        JsonObject fields => new JsonObject(fields.Select(pair =>
            KeyValuePair.Create(pair.Key, Rounded(pair.Value)))),
        JsonArray values => new JsonArray([.. values.Select(Rounded)]),
        _ when Number(value) is { } number => JsonValue.Create(Math.Round(number, 4)),
        _ => value?.DeepClone(),
    };

    /// <summary>값이 있는 칸만 담습니다.</summary>
    public static JsonObject Fields(params ReadOnlySpan<(string Key, JsonNode? Value)> fields)
    {
        JsonObject result = [];
        foreach ((string key, JsonNode? value) in fields)
        {
            if (value is not null)
            {
                result[key] = value;
            }
        }
        return result;
    }

    public static JsonArray Array(IEnumerable<string> values) =>
        new([.. values.Select(value => (JsonNode?)JsonValue.Create(value))]);

    public static JsonArray Array(IEnumerable<JsonNode?> values) => new([.. values]);

    public static JsonArray Numbers(params ReadOnlySpan<double> values)
    {
        JsonArray result = [];
        foreach (double value in values)
        {
            result.Add(JsonValue.Create(value));
        }
        return result;
    }

    /// <summary>참일 때만 true 를 씁니다.</summary>
    public static JsonNode? Flag(bool value) => value ? JsonValue.Create(true) : null;

    /// <summary>열거형 이름을 JSON 표기(camelCase)로 씁니다.</summary>
    public static string Name<TEnum>(TEnum value) where TEnum : struct, Enum =>
        JsonNamingPolicy.CamelCase.ConvertName(value.ToString());
}
