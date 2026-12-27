using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace PlayCaddy.Import;

/// <summary>Snapshot, read, transfer files, write SQLite, reconcile. Playnite's folder is only ever read.</summary>
public static class ImportPipeline
{
    public const string DatabaseFile = "playcaddy.sqlite";
    public const string MediaFolder = "media";
    public const string RawExtensionsFolder = "migrated-extensions-raw";
    public const string ReportFile = "reconciliation.json";
    private const string SnapshotFolder = "snapshot";

    /// <summary>Returns null for a snapshot-only run, which has nothing to reconcile.</summary>
    public static ReconciliationReport? Run(ImportOptions requested, Action<string>? log = null)
    {
        log ??= _ => { };
        ImportOptions options = requested with
        {
            SourceDirectory = NormalizeDirectory(requested.SourceDirectory),
            DestinationDirectory = NormalizeDirectory(requested.DestinationDirectory),
        };
        CheckDirectories(options);

        if (options.DryRun)
        {
            return DryRun(options, log);
        }

        string snapshot = Path.Combine(options.DestinationDirectory, SnapshotFolder, "library");
        TakeSnapshot(options, snapshot, log);
        if (options.SnapshotOnly)
        {
            return null;
        }

        ImportData data = ReadAndTransfer(options, snapshot, log);

        log("Writing the PlayCaddy database");
        using SqliteConnection connection =
            PlayCaddyWriter.Open(Path.Combine(options.DestinationDirectory, DatabaseFile));
        long runId = PlayCaddyWriter.Write(connection, data, options);

        log("Reconciling");
        ReconciliationReport report = Reconciler.Run(data, options, connection);
        AtomicFile.ReplaceText(Path.Combine(options.DestinationDirectory, ReportFile), ToJson(report));
        PlayCaddyWriter.FinishRun(connection, runId, report.Ok);
        return report;
    }

    public static string ToJson(ReconciliationReport report)
    {
        return JsonSerializer.Serialize(report, JsonFields.Indented);
    }

    /// <summary>Uses a temporary snapshot, so neither the source nor the destination is written to.</summary>
    private static ReconciliationReport DryRun(ImportOptions options, Action<string> log)
    {
        DirectoryInfo temporary = Directory.CreateTempSubdirectory("playcaddy-import-");
        try
        {
            log("Copying databases to a temporary snapshot");
            PlayniteSnapshot.Create(FindLibrary(options), temporary.FullName);
            ImportData data = ReadAndTransfer(options, temporary.FullName, log);
            return Reconciler.Run(data, options, connection: null);
        }
        finally
        {
            temporary.Delete(recursive: true);
        }
    }

    private static void TakeSnapshot(ImportOptions options, string snapshot, Action<string> log)
    {
        log($"Copying databases to {snapshot}");
        IReadOnlyList<SnapshotFile> files = PlayniteSnapshot.Create(FindLibrary(options), snapshot);
        AtomicFile.ReplaceText(
            Path.Combine(options.DestinationDirectory, SnapshotFolder, "snapshot.json"),
            JsonSerializer.Serialize(files, JsonFields.Indented));
    }

    private static ImportData ReadAndTransfer(ImportOptions options, string snapshot, Action<string> log)
    {
        log("Reading Playnite databases");
        PlayniteLibrary library = PlayniteReader.Read(snapshot);

        string extensions = Path.Combine(options.SourceDirectory, "ExtensionsData");
        string media = Path.Combine(options.DestinationDirectory, MediaFolder);
        var linker = new MediaLinker(options.Mode, options.DryRun);
        // Extensions rewrite their data in place, so it is never hardlinked.
        var copier = new MediaLinker(TransferMode.Copy, options.DryRun);

        log("Transferring library media");
        TransferReport libraryFiles = linker.TransferTree(
            Path.Combine(FindLibrary(options), "files"),
            Path.Combine(media, MediaCatalogBuilder.LibraryFolder));

        log("Transferring extra metadata");
        TransferReport extraFiles = linker.TransferTree(
            Path.Combine(options.SourceDirectory, "ExtraMetadata"),
            Path.Combine(media, MediaCatalogBuilder.ExtraFolder));

        log("Copying extension data");
        TransferReport rawExtensions = copier.TransferTree(
            extensions,
            Path.Combine(options.DestinationDirectory, RawExtensionsFolder));

        HashSet<string> knownGames = library.Games.Select(game => game.LegacyGuid).ToHashSet();
        return new ImportData(
            library,
            ExtensionDataReader.Read(extensions, knownGames),
            MediaCatalogBuilder.Build(library, libraryFiles.Files, extraFiles.Files),
            new Dictionary<string, TransferReport>
            {
                ["library_files"] = libraryFiles,
                ["extra_metadata"] = extraFiles,
                ["extensions_raw"] = rawExtensions,
            });
    }

    private static string FindLibrary(ImportOptions options)
    {
        return Path.Combine(options.SourceDirectory, "library");
    }

    private static string NormalizeDirectory(string path)
    {
        return Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
    }

    private static void CheckDirectories(ImportOptions options)
    {
        if (!File.Exists(Path.Combine(FindLibrary(options), "games.db")))
        {
            throw new ImportException($"{options.SourceDirectory} has no library/games.db; is it a Playnite folder?");
        }

        bool overlaps = Contains(options.SourceDirectory, options.DestinationDirectory)
            || Contains(options.DestinationDirectory, options.SourceDirectory);
        if (overlaps)
        {
            throw new ImportException("The source and destination folders must not contain each other.");
        }
    }

    private static bool Contains(string parent, string child)
    {
        StringComparison comparison =
            OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;
        return (child + Path.DirectorySeparatorChar).StartsWith(parent + Path.DirectorySeparatorChar, comparison);
    }
}
