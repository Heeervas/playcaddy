using System.Globalization;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization.Metadata;

namespace PlayCaddy.Import;

/// <summary>
/// Tolerant field access. A missing field or an unexpected type yields null instead of throwing,
/// so records written by other Playnite or extension versions still import.
/// </summary>
public static class JsonFields
{
    public static readonly JsonSerializerOptions Compact = CreateOptions(indented: false);
    public static readonly JsonSerializerOptions Indented = CreateOptions(indented: true);

    public static JsonNode? Find(JsonObject source, string name)
    {
        if (source.TryGetPropertyValue(name, out JsonNode? exact))
        {
            return exact;
        }

        foreach (KeyValuePair<string, JsonNode?> property in source)
        {
            if (string.Equals(property.Key, name, StringComparison.OrdinalIgnoreCase))
            {
                return property.Value;
            }
        }

        return null;
    }

    public static string? String(JsonObject source, string name)
    {
        string? text = (Find(source, name) as JsonValue)?.ToString();
        return string.IsNullOrEmpty(text) ? null : text;
    }

    public static long? Int64(JsonObject source, string name)
    {
        bool isNumber = decimal.TryParse(
            String(source, name),
            NumberStyles.Float,
            CultureInfo.InvariantCulture,
            out decimal number);

        if (!isNumber || number < long.MinValue || number > long.MaxValue)
        {
            return null;
        }

        return (long)decimal.Truncate(number);
    }

    public static double? Double(JsonObject source, string name)
    {
        bool isNumber = double.TryParse(
            String(source, name),
            NumberStyles.Float,
            CultureInfo.InvariantCulture,
            out double number);

        return isNumber && double.IsFinite(number) ? number : null;
    }

    public static bool Boolean(JsonObject source, string name)
    {
        return bool.TryParse(String(source, name), out bool value) && value;
    }

    /// <summary>Dates without an offset are read as UTC so results do not depend on the host time zone.</summary>
    public static DateTime? Date(JsonObject source, string name)
    {
        bool isDate = DateTime.TryParse(
            String(source, name),
            CultureInfo.InvariantCulture,
            DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal,
            out DateTime value);

        return isDate ? value : null;
    }

    public static string? IsoDate(JsonObject source, string name)
    {
        return Date(source, name) is { } value ? ToIso(value) : null;
    }

    public static string ToIso(DateTime value)
    {
        return value.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture);
    }

    public static string? GuidField(JsonObject source, string name)
    {
        return NormalizeGuid(String(source, name));
    }

    public static IEnumerable<string> GuidArray(JsonObject source, string name)
    {
        if (Find(source, name) is not JsonArray values)
        {
            yield break;
        }

        foreach (JsonNode? value in values)
        {
            if (NormalizeGuid((value as JsonValue)?.ToString()) is { } guid)
            {
                yield return guid;
            }
        }
    }

    public static IEnumerable<JsonObject> Objects(JsonObject source, string name)
    {
        return Find(source, name) is JsonArray values ? values.OfType<JsonObject>() : [];
    }

    /// <summary>One spelling for every GUID (lowercase, dashed); the all-zero GUID means "not set".</summary>
    public static string? NormalizeGuid(string? text)
    {
        return Guid.TryParse(text, out Guid guid) && guid != Guid.Empty ? guid.ToString("D") : null;
    }

    private static JsonSerializerOptions CreateOptions(bool indented)
    {
        return new JsonSerializerOptions
        {
            WriteIndented = indented,
            Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
            PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower,
            TypeInfoResolver = new DefaultJsonTypeInfoResolver(),
        };
    }
}
