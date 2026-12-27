using System.Globalization;
using System.Text.Json.Nodes;
using LiteDB;

namespace PlayCaddy.Import;

public static class PlayniteDatabases
{
    public const string Games = "games";
    public const string FilterPresets = "filterpresets";

    /// <summary>Lookup databases that become rows in <c>terms</c>, with their term kind.</summary>
    public static readonly IReadOnlyDictionary<string, string> TermKinds = new Dictionary<string, string>
    {
        ["platforms"] = "platform",
        ["genres"] = "genre",
        ["tags"] = "tag",
        ["categories"] = "category",
        ["companies"] = "company",
        ["series"] = "series",
        ["sources"] = "source",
        ["features"] = "feature",
        ["regions"] = "region",
        ["ageratings"] = "age_rating",
        ["completionstatuses"] = "completion_status",
    };

    /// <summary>Databases without a dedicated table; each record is kept whole in <c>settings</c>.</summary>
    public static readonly IReadOnlyList<string> KeptAsSettings =
        ["emulators", "importexclusions", "scanners", "tools"];

    public static readonly IReadOnlyList<string> All =
        [Games, .. TermKinds.Keys, FilterPresets, .. KeptAsSettings];
}

/// <summary>Reads snapshot copies as untyped documents; no Playnite class or collection name is assumed.</summary>
public static class PlayniteReader
{
    private static readonly (string Field, string Database, string Role)[] TermFields =
    [
        ("PlatformIds", "platforms", "platform"),
        ("GenreIds", "genres", "genre"),
        ("TagIds", "tags", "tag"),
        ("CategoryIds", "categories", "category"),
        ("DeveloperIds", "companies", "developer"),
        ("PublisherIds", "companies", "publisher"),
        ("SeriesIds", "series", "series"),
        ("FeatureIds", "features", "feature"),
        ("RegionIds", "regions", "region"),
        ("AgeRatingIds", "ageratings", "age_rating"),
        ("SourceId", "sources", "source"),
        ("CompletionStatusId", "completionstatuses", "completion_status"),
    ];

    public static PlayniteLibrary Read(string snapshotDirectory)
    {
        var databases = new Dictionary<string, SourceDatabase>();
        foreach (string name in PlayniteDatabases.All)
        {
            databases[name] = ReadDatabase(Path.Combine(snapshotDirectory, name + ".db"));
        }

        SourceDatabase games = databases[PlayniteDatabases.Games];
        if (!games.IsPresent)
        {
            throw new ImportException("games.db was not found in the Playnite library folder.");
        }

        return new PlayniteLibrary(databases, games.Items.Select(ToGame).ToList());
    }

    private static SourceDatabase ReadDatabase(string path)
    {
        var items = new List<SourceItem>();
        var settings = new List<SourceItem>();
        if (!File.Exists(path))
        {
            return new SourceDatabase(false, items, settings);
        }

        try
        {
            // Exclusive rather than read-only: LiteDB may need to replay a journal, and this is our copy.
            var connection = new ConnectionString { Filename = path, Mode = LiteDB.FileMode.Exclusive };
            using var database = new LiteDatabase(connection);

            foreach (string collection in database.GetCollectionNames().ToList())
            {
                bool isConfiguration = collection.EndsWith("Settings", StringComparison.OrdinalIgnoreCase);
                List<SourceItem> target = isConfiguration ? settings : items;

                foreach (BsonDocument document in database.GetCollection(collection).FindAll())
                {
                    target.Add(ToItem(collection, document));
                }
            }
        }
        catch (LiteException exception)
        {
            throw new ImportException($"{Path.GetFileName(path)} could not be read: {exception.Message}", exception);
        }

        return new SourceDatabase(true, items, settings);
    }

    private static SourceItem ToItem(string collection, BsonDocument document)
    {
        JsonObject raw = ToJsonObject(document);
        string id = JsonFields.String(raw, "_id") ?? "";
        string name = JsonFields.String(raw, "Name") ?? "";
        return new SourceItem(collection, JsonFields.NormalizeGuid(id) ?? id, name, raw);
    }

    private static PlayniteGame ToGame(SourceItem item)
    {
        JsonObject raw = item.Raw;
        return new PlayniteGame
        {
            LegacyGuid = item.Id,
            Name = item.Name,
            // Manually added games carry the all-zero plugin id.
            PluginId = JsonFields.GuidField(raw, "PluginId") ?? Guid.Empty.ToString("D"),
            GameId = JsonFields.String(raw, "GameId") ?? "",
            SortingName = JsonFields.String(raw, "SortingName"),
            Description = JsonFields.String(raw, "Description"),
            Notes = JsonFields.String(raw, "Notes"),
            InstallDirectory = JsonFields.String(raw, "InstallDirectory"),
            IsInstalled = JsonFields.Boolean(raw, "IsInstalled"),
            IsHidden = JsonFields.Boolean(raw, "Hidden"),
            IsFavorite = JsonFields.Boolean(raw, "Favorite"),
            PlaytimeSeconds = JsonFields.Int64(raw, "Playtime") ?? 0,
            PlayCount = JsonFields.Int64(raw, "PlayCount") ?? 0,
            LastActivity = JsonFields.IsoDate(raw, "LastActivity"),
            Added = JsonFields.IsoDate(raw, "Added"),
            Modified = JsonFields.IsoDate(raw, "Modified"),
            ReleaseDate = ReadReleaseDate(raw),
            UserScore = JsonFields.Int64(raw, "UserScore"),
            CriticScore = JsonFields.Int64(raw, "CriticScore"),
            CommunityScore = JsonFields.Int64(raw, "CommunityScore"),
            InstallSize = JsonFields.Int64(raw, "InstallSize"),
            CoverImage = JsonFields.String(raw, "CoverImage"),
            BackgroundImage = JsonFields.String(raw, "BackgroundImage"),
            Icon = JsonFields.String(raw, "Icon"),
            RomsJson = JsonFields.Find(raw, "Roms")?.ToJsonString(JsonFields.Compact),
            LinksJson = JsonFields.Find(raw, "Links")?.ToJsonString(JsonFields.Compact),
            Actions = JsonFields.Objects(raw, "GameActions").ToList(),
            Terms = ReadTerms(raw),
        };
    }

    private static List<TermReference> ReadTerms(JsonObject raw)
    {
        var terms = new List<TermReference>();
        foreach ((string field, string database, string role) in TermFields)
        {
            IEnumerable<string> guids = JsonFields.GuidArray(raw, field);
            if (JsonFields.GuidField(raw, field) is { } single)
            {
                guids = [single];
            }

            terms.AddRange(guids.Distinct().Select(guid => new TermReference(role, database, guid)));
        }

        return terms;
    }

    /// <summary>
    /// Playnite 10 stores "2015-5-19", "2015-5" or "2015"; older libraries store a DateTime.
    /// The result keeps the known precision: yyyy, yyyy-MM or yyyy-MM-dd.
    /// </summary>
    private static string? ReadReleaseDate(JsonObject raw)
    {
        string? text = JsonFields.String(raw, "ReleaseDate");
        if (text is null)
        {
            return null;
        }

        if (text.Contains('T'))
        {
            // The DateTime was local midnight, so its calendar date is only right in local time.
            DateTime? date = JsonFields.Date(raw, "ReleaseDate");
            return date?.ToLocalTime().ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
        }

        return string.Join('-', text.Split('-').Select(part => part.PadLeft(2, '0')));
    }

    private static JsonObject ToJsonObject(BsonDocument document)
    {
        var result = new JsonObject();
        foreach (string key in document.Keys)
        {
            result[key] = ToJson(document[key]);
        }

        return result;
    }

    private static JsonNode? ToJson(BsonValue value)
    {
        switch (value.Type)
        {
            case BsonType.Document:
                return ToJsonObject(value.AsDocument);
            case BsonType.Array:
                var array = new JsonArray();
                foreach (BsonValue element in value.AsArray)
                {
                    array.Add(ToJson(element));
                }

                return array;
            case BsonType.Int32:
            case BsonType.Int64:
                return JsonValue.Create(value.AsInt64);
            case BsonType.Double when double.IsFinite(value.AsDouble):
                return JsonValue.Create(value.AsDouble);
            case BsonType.Decimal:
                return JsonValue.Create(value.AsDecimal);
            case BsonType.Boolean:
                return JsonValue.Create(value.AsBoolean);
            case BsonType.String:
                return JsonValue.Create(value.AsString);
            case BsonType.Guid:
                return JsonValue.Create(value.AsGuid.ToString("D"));
            case BsonType.DateTime:
                return JsonValue.Create(JsonFields.ToIso(value.AsDateTime));
            case BsonType.Binary:
                return JsonValue.Create(Convert.ToBase64String(value.AsBinary));
            case BsonType.ObjectId:
                return JsonValue.Create(value.AsObjectId.ToString());
            default:
                return null;
        }
    }
}
