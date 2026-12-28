using System.Globalization;
using System.Text.Json;

namespace PlayCaddy.Mcp;

internal sealed class ToolException(string message) : Exception(message) { }

internal sealed record Field(string Type, int? Maximum = null, string[]? Choices = null)
{
    public object Schema()
    {
        var schema = new Dictionary<string, object> { ["type"] = Type };
        if (Type == "string")
        {
            schema["maxLength"] = 256;
        }
        if (Type == "integer")
        {
            schema["minimum"] = 1;
        }
        if (Maximum.HasValue)
        {
            schema["maximum"] = Maximum.Value;
        }
        if (Choices != null)
        {
            schema["enum"] = Choices;
        }
        return schema;
    }

    public bool Accepts(string key, JsonElement value) => Type switch
    {
        "boolean" => value.ValueKind is JsonValueKind.True or JsonValueKind.False,
        "integer" => value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out long n) &&
            n >= 1 && (key == "limit" || !Maximum.HasValue || n <= Maximum.Value),
        "string" => value.ValueKind == JsonValueKind.String && value.GetString() is { Length: <= 256 } s &&
            !s.Contains('\0') && (Choices == null || Choices.Contains(s)),
        _ => false
    };
}

internal sealed record Tool(string Description, Dictionary<string, Field> Fields,
    Func<Library, JsonElement, object> Execute, params string[] Required)
{
    public void Validate(JsonElement args)
    {
        if (args.ValueKind != JsonValueKind.Object)
        {
            throw new ToolException("Expected an arguments object.");
        }
        foreach (var key in Required)
        {
            if (!args.TryGetProperty(key, out _))
            {
                throw new ToolException($"Missing {key}.");
            }
        }
        foreach (var arg in args.EnumerateObject())
        {
            if (!Fields.TryGetValue(arg.Name, out var field) || !field.Accepts(arg.Name, arg.Value))
            {
                throw new ToolException("Invalid tool arguments. Check names, types and allowed values in tools/list.");
            }
        }
        if (args.Text("month_prefix") is string month &&
            !DateTime.TryParseExact(month, "yyyy-MM", CultureInfo.InvariantCulture, DateTimeStyles.None, out _))
        {
            throw new ToolException("Expected month_prefix in YYYY-MM format.");
        }
    }
}

internal static class Tools
{
    private static readonly Field TextField = new("string");
    private static readonly Field Flag = new("boolean");

    internal static readonly Dictionary<string, Tool> All = new()
    {
        ["playcaddy_search_games"] = new("Search titles and sorting names. Combine exact filters; hidden games excluded by default.",
            new()
            {
                ["query"] = TextField, ["installed_only"] = Flag, ["favorite_only"] = Flag, ["include_hidden"] = Flag,
                ["store"] = TextField, ["genre"] = TextField, ["tag"] = TextField, ["completion_status"] = TextField,
                ["sort_by"] = new("string", Choices: [.. Library.SortOrders.Keys]), ["limit"] = new("integer", 100)
            }, (db, args) => db.Search(args)),
        ["playcaddy_get_game"] = new("Get game metadata, links, media roles, progress and recent sessions by numeric game ID.",
            new() { ["game_id"] = new("integer") }, (db, args) => db.Detail(args.GetProperty("game_id").GetInt64()), "game_id"),
        ["playcaddy_library_stats"] = new("Library totals and leaders, plus session activity for month_prefix (YYYY-MM; default UTC month).",
            new() { ["include_hidden"] = Flag, ["month_prefix"] = TextField }, (db, args) => db.Stats(args)),
        ["playcaddy_wrapped_year"] = new("Available years, session totals and top nine games in the selected year across the library.",
            new() { ["year"] = new("integer", 9999) }, (db, args) => db.Wrapped(args.GetProperty("year").GetInt32()), "year"),
        ["playcaddy_list_collections"] = new("List collections and ordered games. Optional exact kind (playlist, listicle, filter_preset) and name.",
            new() { ["kind"] = TextField, ["collection_name"] = TextField }, (db, args) => db.Collections(args)),
        ["playcaddy_play_next"] = new("Recommend visible games played under 30 minutes using genre/tag affinity, ratings and HLTB duration.",
            new() { ["installed_only"] = Flag, ["limit"] = new("integer", 25) }, (db, args) => db.PlayNext(args)),
        ["playcaddy_achievements_recent"] = new("Most recent dated unlocks across the library, newest first.",
            new() { ["limit"] = new("integer", 30) }, (db, args) => db.Recent(args))
    };

    internal static IEnumerable<object> List() => All.Select(pair => new
    {
        name = pair.Key,
        description = pair.Value.Description,
        inputSchema = new
        {
            type = "object",
            properties = pair.Value.Fields.ToDictionary(f => f.Key, f => f.Value.Schema()),
            required = pair.Value.Required,
            additionalProperties = false
        },
        annotations = new { readOnlyHint = true, openWorldHint = false }
    });

    internal static string? Text(this JsonElement obj, string key) =>
        obj.ValueKind == JsonValueKind.Object && obj.TryGetProperty(key, out var field) && field.ValueKind == JsonValueKind.String
            ? field.GetString() : null;

    internal static bool Flagged(this JsonElement obj, string key) => obj.TryGetProperty(key, out var el) && el.GetBoolean();

    internal static long Limit(this JsonElement obj, int fallback, int maximum) =>
        obj.TryGetProperty("limit", out var el) ? Math.Min(el.GetInt64(), maximum) : fallback;
}
