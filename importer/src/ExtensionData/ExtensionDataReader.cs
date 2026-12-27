using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using System.Xml;
using System.Xml.Linq;

namespace PlayCaddy.Import;

/// <summary>
/// Parses the extension formats PlayCaddy understands. The whole ExtensionsData folder is also copied
/// raw, so anything this reader skips is reported as a warning or orphan rather than lost.
/// </summary>
public sealed partial class ExtensionDataReader
{
    private const string GameActivityId = "afbb1a0d-";
    private const string SuccessStoryId = "cebe6d32-";
    private const string HowLongToBeatId = "e08cd51f-";
    private const string PlaylistId = "b0313f81-";
    private const string ListiclesId = "f353f85c-";

    /// <summary>SuccessStory dates an achievement 1982-12-15 when it is unlocked at an unknown time.</summary>
    private const int UnknownUnlockYear = 1982;

    private readonly string root;
    private readonly IReadOnlySet<string> knownGames;
    private readonly ExtensionHistory history = new();

    private ExtensionDataReader(string root, IReadOnlySet<string> knownGames)
    {
        this.root = root;
        this.knownGames = knownGames;
    }

    public static ExtensionHistory Read(string extensionsDataDirectory, IReadOnlySet<string> knownGames)
    {
        var reader = new ExtensionDataReader(extensionsDataDirectory, knownGames);
        if (Directory.Exists(extensionsDataDirectory))
        {
            reader.ReadGameFiles(GameActivityId, "GameActivity", reader.ReadSessions);
            reader.ReadGameFiles(SuccessStoryId, "SuccessStory", reader.ReadAchievements);
            reader.ReadGameFiles(HowLongToBeatId, "HowLongToBeat", reader.ReadHltb);
            reader.ReadPlaylist();
            reader.ReadListicles();
        }

        return reader.history;
    }

    /// <summary>These extensions share one layout: one "game-guid.json" file per game.</summary>
    private void ReadGameFiles(string extensionId, string dataFolder, Action<string, JsonObject> readGame)
    {
        if (FindExtension(extensionId) is not { } extension)
        {
            return;
        }

        string nested = Path.Combine(extension, dataFolder);
        string folder = Directory.Exists(nested) ? nested : extension;
        int gameFiles = 0;

        foreach (string file in Directory.EnumerateFiles(folder, "*.json").Order(StringComparer.Ordinal))
        {
            if (JsonFields.NormalizeGuid(Path.GetFileNameWithoutExtension(file)) is not { } gameGuid)
            {
                continue;
            }

            gameFiles++;
            if (!knownGames.Contains(gameGuid))
            {
                history.Orphans.Add($"{dataFolder}/{gameGuid}");
                continue;
            }

            try
            {
                if (JsonNode.Parse(File.ReadAllText(file)) is not JsonObject data)
                {
                    throw new JsonException("the file does not contain a JSON object");
                }

                readGame(gameGuid, data);
            }
            catch (Exception exception) when (exception is JsonException or ArgumentException)
            {
                history.Warnings.Add($"{dataFolder}/{gameGuid}.json was not fully parsed: {exception.Message}");
            }
        }

        if (gameFiles == 0)
        {
            history.Warnings.Add($"{dataFolder} is present but has no per-game JSON files; it was kept raw only.");
        }
    }

    private void ReadSessions(string gameGuid, JsonObject data)
    {
        var usedKeys = new Dictionary<string, int>();
        foreach (JsonObject item in JsonFields.Objects(data, "Items"))
        {
            string? startedAt = JsonFields.IsoDate(item, "DateSession");
            long? seconds = JsonFields.Int64(item, "ElapsedSeconds");
            if (startedAt is null || seconds is null)
            {
                history.Warnings.Add($"GameActivity/{gameGuid}.json has a session without a date or duration.");
                continue;
            }

            string key = MakeUnique(usedKeys, $"gameactivity:{gameGuid}:{startedAt}");
            history.Sessions.Add(new PlaySession(gameGuid, key, startedAt, seconds.Value));
        }
    }

    private void ReadAchievements(string gameGuid, JsonObject data)
    {
        var usedKeys = new Dictionary<string, int>();
        foreach (JsonObject item in JsonFields.Objects(data, "Items"))
        {
            string? name = JsonFields.String(item, "Name");
            string? identity = JsonFields.String(item, "ApiName") ?? name;
            if (identity is null)
            {
                history.Warnings.Add($"SuccessStory/{gameGuid}.json has an achievement without a name.");
                continue;
            }

            DateTime? date = JsonFields.Date(item, "DateUnlocked");
            bool isUnlocked = date is { Year: > 1 };
            bool hasRealDate = isUnlocked && date!.Value.Year != UnknownUnlockYear;

            history.Achievements.Add(new Achievement(
                gameGuid,
                MakeUnique(usedKeys, identity),
                name ?? identity,
                JsonFields.String(item, "Description"),
                JsonFields.String(item, "UrlUnlocked"),
                JsonFields.String(item, "UrlLocked"),
                isUnlocked,
                hasRealDate ? JsonFields.ToIso(date!.Value) : null,
                JsonFields.Boolean(item, "IsHidden"),
                JsonFields.Double(item, "Percent")));
        }
    }

    private void ReadHltb(string gameGuid, JsonObject data)
    {
        foreach (JsonObject item in JsonFields.Objects(data, "Items"))
        {
            if (JsonFields.Find(item, "GameHltbData") is not JsonObject times)
            {
                continue;
            }

            history.Hltb.Add(new HltbEntry(
                gameGuid,
                JsonFields.String(item, "Id"),
                JsonFields.String(item, "Url"),
                ReadHltbSeconds(times, "MainStory"),
                ReadHltbSeconds(times, "MainExtra"),
                ReadHltbSeconds(times, "Completionist")));
            return;
        }
    }

    /// <summary>Durations are whole seconds. Newer versions add a "Classic" variant; zero means no data.</summary>
    private static long? ReadHltbSeconds(JsonObject times, string field)
    {
        long? seconds = JsonFields.Int64(times, field) ?? JsonFields.Int64(times, field + "Classic");
        return seconds > 0 ? seconds : null;
    }

    private void ReadPlaylist()
    {
        if (FindFile(PlaylistId, "playlist.txt") is not { } file)
        {
            return;
        }

        var games = new List<string>();
        foreach (string line in File.ReadLines(file).Where(line => !string.IsNullOrWhiteSpace(line)))
        {
            Match match = GuidPattern().Match(line);
            if (match.Success)
            {
                games.Add(match.Value.ToLowerInvariant());
            }
            else
            {
                history.Warnings.Add($"playlist.txt has a line without a game GUID: {line}");
            }
        }

        AddList(new GameList("playlist", "playnite-playlist", "Playlist", games));
    }

    private void ReadListicles()
    {
        if (FindFile(ListiclesId, "listicles.xml") is not { } file)
        {
            return;
        }

        XElement document;
        try
        {
            document = XDocument.Load(file).Root!;
        }
        catch (XmlException exception)
        {
            history.Warnings.Add($"listicles.xml could not be parsed: {exception.Message}");
            return;
        }

        var usedKeys = new Dictionary<string, int>();
        foreach (XElement list in FindListElements(document))
        {
            string? id = ReadXmlField(list, "Id");
            string name = ReadXmlField(list, "Name") ?? ReadXmlField(list, "Title") ?? "Listicle";
            List<string> games = FindGuids(list).Where(guid => guid != JsonFields.NormalizeGuid(id)).ToList();
            if (games.Count == 0)
            {
                history.Warnings.Add($"Listicle \"{name}\" has no recognizable game GUIDs; it was kept raw only.");
            }

            AddList(new GameList("listicle", MakeUnique(usedKeys, id ?? name), name, games));
        }
    }

    private static IEnumerable<XElement> FindListElements(XElement document)
    {
        List<XElement> named = document.Descendants()
            .Where(element => element.Name.LocalName.Equals("Listicle", StringComparison.OrdinalIgnoreCase))
            .ToList();
        return named.Count > 0 ? named : document.Elements();
    }

    private static string? ReadXmlField(XElement element, string name)
    {
        IEnumerable<string> attributes = element.Attributes()
            .Where(attribute => attribute.Name.LocalName.Equals(name, StringComparison.OrdinalIgnoreCase))
            .Select(attribute => attribute.Value);
        IEnumerable<string> children = element.Elements()
            .Where(child => child.Name.LocalName.Equals(name, StringComparison.OrdinalIgnoreCase))
            .Select(child => child.Value);
        return attributes.Concat(children).FirstOrDefault(value => !string.IsNullOrWhiteSpace(value));
    }

    private static IEnumerable<string> FindGuids(XElement list)
    {
        foreach (XElement element in list.DescendantsAndSelf())
        {
            string text = element.HasElements ? "" : element.Value;
            string values = string.Join(' ', element.Attributes().Select(attribute => attribute.Value).Append(text));
            foreach (Match match in GuidPattern().Matches(values))
            {
                yield return match.Value.ToLowerInvariant();
            }
        }
    }

    private void AddList(GameList list)
    {
        history.Lists.Add(list);
        history.Orphans.AddRange(
            list.GameGuids.Where(guid => !knownGames.Contains(guid)).Select(guid => $"{list.Kind}/{guid}"));
    }

    private string? FindExtension(string idPrefix)
    {
        return Directory.EnumerateDirectories(root).FirstOrDefault(
            folder => Path.GetFileName(folder).StartsWith(idPrefix, StringComparison.OrdinalIgnoreCase));
    }

    private string? FindFile(string extensionId, string fileName)
    {
        if (FindExtension(extensionId) is not { } extension)
        {
            return null;
        }

        string? file = Directory.EnumerateFiles(extension, fileName, SearchOption.AllDirectories).FirstOrDefault();
        if (file is null)
        {
            history.Warnings.Add($"{Path.GetFileName(extension)} has no {fileName}; it was kept raw only.");
        }

        return file;
    }

    /// <summary>Repeated keys get a stable "#2", "#3" suffix so reruns address the same rows.</summary>
    private static string MakeUnique(Dictionary<string, int> usedKeys, string key)
    {
        int count = usedKeys.GetValueOrDefault(key) + 1;
        usedKeys[key] = count;
        return count == 1 ? key : $"{key}#{count}";
    }

    [GeneratedRegex("[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")]
    private static partial Regex GuidPattern();
}
