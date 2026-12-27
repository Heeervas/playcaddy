using System.Diagnostics;
using System.Security.Cryptography;
using LiteDB;
using Microsoft.Data.Sqlite;

namespace PlayCaddy.Import.Tests;

/// <summary>A temporary Playnite folder with real LiteDB v4 databases, media files and extension data.</summary>
public sealed class SyntheticPlaynite : IDisposable
{
    public static readonly Guid Portal = Guid.Parse("11111111-1111-4111-8111-111111111111");
    public static readonly Guid Celeste = Guid.Parse("22222222-2222-4222-8222-222222222222");
    public static readonly Guid DeletedGame = Guid.Parse("33333333-3333-4333-8333-333333333333");
    public static readonly Guid SteamPlugin = Guid.Parse("cb91dfc9-b977-43bf-8e70-55f46e410fab");
    public static readonly Guid Company = Guid.Parse("44444444-4444-4444-8444-444444444444");
    public static readonly Guid Genre = Guid.Parse("55555555-5555-4555-8555-555555555555");

    /// <summary>One lookup record is written to each database not covered by a named constant.</summary>
    private static readonly (string Database, string Collection)[] OtherDatabases =
    [
        ("platforms", "Platform"), ("tags", "Tag"), ("categories", "Category"), ("series", "Series"),
        ("sources", "GameSource"), ("features", "GameFeature"), ("regions", "Region"),
        ("ageratings", "AgeRating"), ("completionstatuses", "CompletionStatus"), ("emulators", "Emulator"),
        ("filterpresets", "FilterPreset"), ("importexclusions", "ImportExclusionItem"),
        ("scanners", "GameScannerConfig"), ("tools", "AppSoftware"),
    ];

    private readonly string root = Directory.CreateTempSubdirectory("playcaddy-tests-").FullName;

    public SyntheticPlaynite()
    {
        Directory.CreateDirectory(Path.Combine(Source, "library"));
        WriteDatabases();
        WriteMedia();
        WriteExtensionData();
    }

    public string Source => Path.Combine(root, "Playnite");
    public string Destination => Path.Combine(root, "PlayCaddy");
    public string DatabasePath => Path.Combine(Destination, ImportPipeline.DatabaseFile);

    public static string CoverPath => $"{Portal}/cover.jpg";

    public ImportOptions Options(TransferMode mode = TransferMode.Hardlink)
    {
        return new ImportOptions(Source, Destination, mode);
    }

    public ReconciliationReport Import(TransferMode mode = TransferMode.Hardlink)
    {
        return ImportPipeline.Run(Options(mode))!;
    }

    public void Upsert(string database, string collection, BsonDocument document)
    {
        var connection = new ConnectionString
        {
            Filename = Path.Combine(Source, "library", database + ".db"),
            Mode = LiteDB.FileMode.Exclusive,
        };
        using var file = new LiteDatabase(connection);
        file.GetCollection(collection).Upsert(document);
    }

    public string WriteSourceFile(string relativePath, string content)
    {
        string path = Path.Combine(Source, relativePath);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, content);
        return path;
    }

    public string MediaPath(string folder, string relativePath)
    {
        return Path.Combine(Destination, ImportPipeline.MediaFolder, folder, relativePath);
    }

    public string PathOf(string relativePath)
    {
        return Path.GetFullPath(Path.Combine(root, relativePath));
    }

    /// <summary>Links two folders below the test root. Junctions, unlike symlinks, need no privilege on Windows.</summary>
    public void LinkFolder(string link, string target)
    {
        string linkPath = PathOf(link);
        Directory.CreateDirectory(PathOf(target));
        Directory.CreateDirectory(Path.GetDirectoryName(linkPath)!);
        if (!OperatingSystem.IsWindows())
        {
            Directory.CreateSymbolicLink(linkPath, PathOf(target));
            return;
        }

        using Process process = Process.Start("cmd.exe", ["/c", "mklink", "/J", linkPath, PathOf(target)]);
        process.WaitForExit();
        if (process.ExitCode != 0)
        {
            throw new IOException($"mklink failed with exit code {process.ExitCode}.");
        }
    }

    public Dictionary<string, string> DescribeSource()
    {
        return Describe(Source);
    }

    /// <summary>Content hash and modification time of every file in a folder.</summary>
    public static Dictionary<string, string> Describe(string folder)
    {
        return Directory.EnumerateFiles(folder, "*", SearchOption.AllDirectories).ToDictionary(
            path => path,
            path => $"{Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(path)))} {File.GetLastWriteTimeUtc(path):O}");
    }

    public object? Query(string sql)
    {
        using SqliteConnection connection = PlayCaddyWriter.Open(DatabasePath);
        using SqliteCommand command = connection.CreateCommand();
        command.CommandText = sql;
        object? value = command.ExecuteScalar();
        return value is DBNull ? null : value;
    }

    public void Dispose()
    {
        if (!Directory.Exists(root))
        {
            return;
        }
        DeleteReparseDirectories(root);
        Directory.Delete(root, recursive: true);
    }

    private static void DeleteReparseDirectories(string dir)
    {
        foreach (string sub in Directory.EnumerateDirectories(dir))
        {
            FileAttributes attrs = File.GetAttributes(sub);
            if ((attrs & FileAttributes.ReparsePoint) != 0)
            {
                Directory.Delete(sub, recursive: false);
            }
            else
            {
                DeleteReparseDirectories(sub);
            }
        }
    }

    public static BsonDocument PortalDocument()
    {
        return new BsonDocument
        {
            ["_id"] = Portal,
            ["Name"] = "Portal",
            ["SortingName"] = "Portal 1",
            ["GameId"] = "400",
            ["PluginId"] = SteamPlugin,
            ["IsInstalled"] = true,
            ["Favorite"] = true,
            ["Playtime"] = 7200L,
            ["PlayCount"] = 3L,
            ["ReleaseDate"] = "2007-10-9",
            ["Added"] = new DateTime(2020, 1, 2, 3, 4, 5, DateTimeKind.Utc),
            ["CriticScore"] = 90,
            ["InstallSize"] = 5_000_000_000L,
            ["CoverImage"] = $@"{Portal}\cover.jpg",
            ["BackgroundImage"] = "https://example.com/background.jpg",
            ["DeveloperIds"] = new BsonArray { Company },
            ["PublisherIds"] = new BsonArray { Company },
            ["GenreIds"] = new BsonArray { Genre },
            ["GameActions"] = new BsonArray
            {
                new BsonDocument { ["Name"] = "Play", ["Type"] = "URL", ["Path"] = "steam://run/400", ["IsPlayAction"] = true },
            },
            ["Links"] = new BsonArray
            {
                new BsonDocument { ["Name"] = "Store", ["Url"] = "https://example.com/portal" },
            },
        };
    }

    private void WriteDatabases()
    {
        Upsert("games", "Game", PortalDocument());
        // Only the fields every record has: absent fields must not break the import.
        Upsert("games", "Game", new BsonDocument { ["_id"] = Celeste, ["Name"] = "Celeste", ["Playtime"] = 60 });
        Upsert("companies", "Company", new BsonDocument { ["_id"] = Company, ["Name"] = "Valve" });
        Upsert("genres", "Genre", new BsonDocument { ["_id"] = Genre, ["Name"] = "Puzzle" });

        foreach ((string database, string collection) in OtherDatabases)
        {
            Upsert(database, collection, new BsonDocument { ["_id"] = Guid.NewGuid(), ["Name"] = collection });
        }

        Upsert("completionstatuses", "CompletionStatusSettings", new BsonDocument { ["_id"] = 0 });
    }

    private void WriteMedia()
    {
        WriteSourceFile($"library/files/{CoverPath}", "cover bytes");
        WriteSourceFile($"ExtraMetadata/games/{Portal}/Logo.png", "logo bytes");
        WriteSourceFile($"ExtraMetadata/games/{Portal}/VideoMicrotrailer.mp4", "video bytes");
    }

    private void WriteExtensionData()
    {
        const string GameActivity = "ExtensionsData/afbb1a0d-04a1-4d0c-9afa-c6e42ca855b4/GameActivity";
        // The first two sessions start at the same instant and must both survive.
        WriteSourceFile($"{GameActivity}/{Portal}.json", """
            {"Items":[
              {"DateSession":"2024-01-01T10:00:00Z","ElapsedSeconds":600},
              {"DateSession":"2024-01-01T10:00:00Z","ElapsedSeconds":30},
              {"DateSession":"2024-02-01T10:00:00Z","ElapsedSeconds":900}]}
            """);

        WriteSourceFile($"ExtensionsData/cebe6d32-8c46-4459-b993-5a5189d60788/SuccessStory/{Portal}.json", """
            {"Items":[
              {"Name":"Cake","ApiName":"CAKE","DateUnlocked":"2024-01-01T10:05:00Z","Percent":12.5},
              {"Name":"Undated","ApiName":"UNDATED","DateUnlocked":"1982-12-15T00:00:00"},
              {"Name":"Locked","ApiName":"LOCKED","DateUnlocked":"0001-01-01T00:00:00"}]}
            """);

        WriteSourceFile($"ExtensionsData/e08cd51f-9c9a-4ee3-a094-fde03b55492f/HowLongToBeat/{Portal}.json", """
            {"Items":[{"Id":"7230","GameHltbData":{"MainStory":10800,"MainExtra":18000,"Completionist":0}}]}
            """);

        WriteSourceFile("ExtensionsData/b0313f81-0000-4000-8000-000000000000/playlist.txt", $"{Celeste}\n{Portal}\n");
        WriteSourceFile("ExtensionsData/f353f85c-0000-4000-8000-000000000000/listicles.xml", $"""
            <Listicles><Listicle><Name>Best</Name><Games><Id>{Portal}</Id></Games></Listicle></Listicles>
            """);
        WriteSourceFile("ExtensionsData/99999999-0000-4000-8000-000000000000/config.json", "{\"unknown\":true}");
    }
}
