using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace PlayCaddy.Import;

/// <summary>
/// Snapshot, read, stage files and SQLite, reconcile, publish. Playnite's folder is only ever read, and
/// published PlayCaddy data only changes after a reconciliation without errors.
/// </summary>
public static class ImportPipeline
{
    public const string DatabaseFile = "playcaddy.sqlite";
    public const string MediaFolder = "media";
    public const string RawExtensionsFolder = "migrated-extensions-raw";
    public const string ReportFile = "reconciliation.json";
    public const string FailedReportFile = "reconciliation.failed.json";

    /// <summary>Inside the destination, so that publishing is a rename on the same volume.</summary>
    public const string StagingFolder = "import.staging";
    public const string PublishBackupFolder = "publish-backup";
    private const string SnapshotFolder = "snapshot";

    /// <summary>Everything the importer writes to or replaces in the destination.</summary>
    private static readonly string[] OwnedPaths =
    [
        DatabaseFile, DatabaseFile + "-wal", DatabaseFile + "-shm", MediaFolder, RawExtensionsFolder,
        ReportFile, FailedReportFile, StagingFolder, SnapshotFolder,
        PlayCaddyWriter.MigrationBackup, PlayCaddyWriter.MigrationBackupV2,
    ];

    /// <summary>Returns null for a snapshot-only run, which has nothing to reconcile.</summary>
    public static ReconciliationReport? Run(ImportOptions requested, Action<string>? log = null)
    {
        return RunCore(requested, log, onAfterMediaPublish: null);
    }

    internal static ReconciliationReport? RunCore(
        ImportOptions requested,
        Action<string>? log,
        Action? onAfterMediaPublish)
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

        string staging = Path.Combine(options.DestinationDirectory, StagingFolder);
        string backupRoot = Path.Combine(staging, PublishBackupFolder);
        if (Directory.Exists(backupRoot) && Directory.EnumerateFileSystemEntries(backupRoot).Any())
        {
            throw new ImportException(
                $"Previous interrupted rollback left recovery backups in '{backupRoot}'. "
                + "Restore or remove those backups before running another import.");
        }

        string snapshot = Path.Combine(options.DestinationDirectory, SnapshotFolder, "library");
        TakeSnapshot(options, snapshot, log);
        if (options.SnapshotOnly)
        {
            return null;
        }

        DeleteFolder(staging);
        bool preserveStaging = false;
        try
        {
            return StageAndPublish(options, snapshot, staging, log, onAfterMediaPublish, out preserveStaging);
        }
        finally
        {
            if (!preserveStaging)
            {
                DeleteFolder(staging);
            }
        }
    }

    public static string ToJson(ReconciliationReport report)
    {
        return JsonSerializer.Serialize(report, JsonFields.Indented);
    }

    /// <summary>Works in a temporary folder, so neither the source nor the destination is written to.</summary>
    private static ReconciliationReport DryRun(ImportOptions options, Action<string> log)
    {
        DirectoryInfo temporary = Directory.CreateTempSubdirectory("playcaddy-import-");
        try
        {
            log("Copying databases to a temporary snapshot");
            string snapshot = Path.Combine(temporary.FullName, SnapshotFolder);
            PlayniteSnapshot.Create(FindLibrary(options), snapshot);
            ImportData data = ReadAndStage(options, snapshot, Path.Combine(temporary.FullName, StagingFolder), log);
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

    private static ReconciliationReport StageAndPublish(
        ImportOptions options,
        string snapshot,
        string staging,
        Action<string> log,
        Action? onAfterMediaPublish,
        out bool preserveStaging)
    {
        preserveStaging = false;
        string database = Path.Combine(options.DestinationDirectory, DatabaseFile);
        string stagedDatabase = Path.Combine(staging, DatabaseFile);
        Directory.CreateDirectory(staging);

        ImportData data = ReadAndStage(options, snapshot, staging, log);

        log("Writing the staged PlayCaddy database");
        if (File.Exists(database))
        {
            // Starting from the published database keeps its history and everything added in PlayCaddy.
            PlayCaddyWriter.CopyDatabase(database, stagedDatabase);
        }

        string? copiedVersion = DescribeVersion(database);
        ReconciliationReport report;
        using (SqliteConnection connection = PlayCaddyWriter.Open(stagedDatabase, options.DestinationDirectory))
        {
            long runId = PlayCaddyWriter.Write(connection, data, options);
            log("Reconciling");
            report = Reconciler.Run(data, options, connection, Path.Combine(staging, MediaFolder));
            if (report.Ok)
            {
                PlayCaddyWriter.FinishRun(connection, runId);
            }
        }

        SqliteConnection.ClearAllPools();
        string failedReport = Path.Combine(options.DestinationDirectory, FailedReportFile);
        if (!report.Ok)
        {
            AtomicFile.ReplaceText(failedReport, ToJson(report));
            return report;
        }

        // A WAL file means that another process has the database open.
        if (File.Exists(database + "-wal") || DescribeVersion(database) != copiedVersion)
        {
            throw new ImportException(
                "The PlayCaddy database was used during the import, so nothing was published. "
                + "Close PlayCaddy and run the import again.");
        }

        log("Publishing");
        string backupRoot = Path.Combine(staging, PublishBackupFolder);
        List<PublishedBackup> journal = [];
        try
        {
            foreach (TransferReport transfer in data.Transfers.Values)
            {
                MediaLinker.Publish(transfer, backupRoot, journal);
            }

            onAfterMediaPublish?.Invoke();

            if (File.Exists(database + "-wal") || DescribeVersion(database) != copiedVersion)
            {
                throw new ImportException(
                    "The PlayCaddy database was modified during publish; rolled back staged files.");
            }

            File.Move(stagedDatabase, database, overwrite: true);
        }
        catch (Exception publishError)
        {
            List<string> rollbackErrors = MediaLinker.Rollback(journal);
            if (rollbackErrors.Count > 0)
            {
                preserveStaging = true;
                throw new ImportException(
                    $"Publish failed ({publishError.Message}) and rollback could not restore "
                    + $"{rollbackErrors.Count} file(s); backups were preserved in '{backupRoot}': "
                    + string.Join("; ", rollbackErrors),
                    publishError);
            }

            throw;
        }

        AtomicFile.ReplaceText(Path.Combine(options.DestinationDirectory, ReportFile), ToJson(report));
        File.Delete(failedReport);
        return report;
    }

    private static ImportData ReadAndStage(
        ImportOptions options,
        string snapshot,
        string staging,
        Action<string> log)
    {
        log("Reading Playnite databases");
        PlayniteLibrary library = PlayniteReader.Read(snapshot);

        string media = Path.Combine(options.DestinationDirectory, MediaFolder);
        string stagedMedia = Path.Combine(staging, MediaFolder);
        string stagedExtensions = Path.Combine(staging, RawExtensionsFolder);
        var linker = new MediaLinker(options.Mode, options.DryRun);
        // Extensions rewrite their data in place, so it is never hardlinked. A dry run copies it too,
        // into its temporary folder, because only the copy is parsed.
        var copier = new MediaLinker(TransferMode.Copy);

        log("Transferring library media");
        TransferReport libraryFiles = linker.TransferTree(
            Path.Combine(FindLibrary(options), "files"),
            Path.Combine(media, MediaCatalogBuilder.LibraryFolder),
            Path.Combine(stagedMedia, MediaCatalogBuilder.LibraryFolder));

        log("Transferring extra metadata");
        TransferReport extraFiles = linker.TransferTree(
            Path.Combine(options.SourceDirectory, "ExtraMetadata"),
            Path.Combine(media, MediaCatalogBuilder.ExtraFolder),
            Path.Combine(stagedMedia, MediaCatalogBuilder.ExtraFolder));

        log("Copying extension data");
        TransferReport rawExtensions = copier.TransferTree(
            Path.Combine(options.SourceDirectory, "ExtensionsData"),
            Path.Combine(options.DestinationDirectory, RawExtensionsFolder),
            stagedExtensions,
            stageAll: true);

        log("Reading the copied extension data");
        HashSet<string> knownGames = library.Games.Select(game => game.LegacyGuid).ToHashSet();
        return new ImportData(
            library,
            ExtensionDataReader.Read(stagedExtensions, knownGames),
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

    /// <summary>Null when the file does not exist.</summary>
    private static string? DescribeVersion(string path)
    {
        var file = new FileInfo(path);
        return file.Exists ? $"{file.Length} {file.LastWriteTimeUtc:O}" : null;
    }

    private static void DeleteFolder(string path)
    {
        if (Directory.Exists(path))
        {
            Directory.Delete(path, recursive: true);
        }
    }

    private static void CheckDirectories(ImportOptions options)
    {
        if (!File.Exists(Path.Combine(FindLibrary(options), "games.db")))
        {
            throw new ImportException($"{options.SourceDirectory} has no library/games.db; is it a Playnite folder?");
        }

        if (SafePath.Overlap(options.SourceDirectory, options.DestinationDirectory))
        {
            throw new ImportException("The source and destination folders must not contain each other.");
        }

        SafePath.RejectLink(options.SourceDirectory);
        SafePath.RejectLink(options.DestinationDirectory);
        foreach (string owned in OwnedPaths)
        {
            SafePath.RejectLinks(Path.Combine(options.DestinationDirectory, owned));
        }
    }
}
