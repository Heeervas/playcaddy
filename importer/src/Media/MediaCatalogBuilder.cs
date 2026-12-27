namespace PlayCaddy.Import;

/// <summary>Turns transferred files and the games' image fields into rows for the <c>media</c> table.</summary>
public static class MediaCatalogBuilder
{
    public const string LibraryFolder = "library";
    public const string ExtraFolder = "extra";
    public const string FileStorage = "file";
    public const string RemoteStorage = "remote";
    public const string ExternalStorage = "external";

    public static MediaCatalog Build(
        PlayniteLibrary library,
        IReadOnlyList<TransferredFile> libraryFiles,
        IReadOnlyList<TransferredFile> extraFiles)
    {
        var records = new List<MediaRecord>();
        var missing = new List<string>();
        var referenced = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var available = new Dictionary<string, TransferredFile>(StringComparer.OrdinalIgnoreCase);
        foreach (TransferredFile file in libraryFiles)
        {
            available[file.RelativePath] = file;
        }

        foreach ((string gameGuid, string role, string value) in library.Games.SelectMany(FindReferences))
        {
            string path = value.Replace('\\', '/');
            if (IsRemote(value))
            {
                records.Add(new MediaRecord(gameGuid, role, RemoteStorage, value, null));
            }
            else if (IsAbsolute(path))
            {
                records.Add(new MediaRecord(gameGuid, role, ExternalStorage, value, null));
            }
            else if (available.TryGetValue(path, out TransferredFile? file))
            {
                referenced.Add(path);
                records.Add(ToRecord(gameGuid, role, LibraryFolder, file));
            }
            else
            {
                missing.Add($"{gameGuid} {role}: {value}");
            }
        }

        int remote = records.Count(record => record.Storage == RemoteStorage);
        int external = records.Count(record => record.Storage == ExternalStorage);
        int resolved = records.Count - remote - external;

        foreach (TransferredFile file in libraryFiles.Where(file => !referenced.Contains(file.RelativePath)))
        {
            records.Add(ToRecord(FindOwner(file.RelativePath), "other", LibraryFolder, file));
        }

        foreach (TransferredFile file in extraFiles)
        {
            records.Add(ToRecord(FindOwner(file.RelativePath), FindExtraRole(file.RelativePath), ExtraFolder, file));
        }

        return new MediaCatalog(
            records,
            records.Count(record => record.Role is "cover" or "background" or "icon") + missing.Count,
            resolved,
            remote,
            external,
            missing,
            FindOrphanFolders(library, records));
    }

    private static IEnumerable<(string GameGuid, string Role, string Value)> FindReferences(PlayniteGame game)
    {
        (string Role, string? Value)[] fields =
            [("cover", game.CoverImage), ("background", game.BackgroundImage), ("icon", game.Icon)];
        foreach ((string role, string? value) in fields)
        {
            if (value is not null)
            {
                yield return (game.LegacyGuid, role, value);
            }
        }
    }

    private static bool IsRemote(string value)
    {
        return value.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
            || value.StartsWith("https://", StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>Recognizes Windows paths on any host, unlike Path.IsPathRooted.</summary>
    private static bool IsAbsolute(string path)
    {
        return path.StartsWith('/') || (path.Length > 1 && path[1] == ':');
    }

    private static MediaRecord ToRecord(string ownerGuid, string role, string folder, TransferredFile file)
    {
        return new MediaRecord(ownerGuid, role, FileStorage, $"{folder}/{file.RelativePath}", file.ByteSize);
    }

    private static string FindOwner(string relativePath)
    {
        return relativePath.Split('/').Select(JsonFields.NormalizeGuid).FirstOrDefault(guid => guid is not null) ?? "";
    }

    private static string FindExtraRole(string relativePath)
    {
        return Path.GetFileNameWithoutExtension(relativePath).ToLowerInvariant() switch
        {
            "logo" => "logo",
            "videotrailer" => "trailer",
            "videomicrotrailer" => "microtrailer",
            _ => "extra",
        };
    }

    /// <summary>Media folders named after an id that no longer exists in any Playnite database.</summary>
    private static List<string> FindOrphanFolders(PlayniteLibrary library, List<MediaRecord> records)
    {
        HashSet<string> knownIds = library.Databases.Values
            .SelectMany(database => database.Items)
            .Select(item => item.Id)
            .ToHashSet();
        return records.Select(record => record.OwnerGuid)
            .Where(guid => guid.Length > 0 && !knownIds.Contains(guid))
            .Distinct()
            .Order(StringComparer.Ordinal)
            .ToList();
    }
}
