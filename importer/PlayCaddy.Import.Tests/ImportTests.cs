using LiteDB;
using Microsoft.Data.Sqlite;
using Xunit;

namespace PlayCaddy.Import.Tests;

public sealed class ImportTests : IDisposable
{
    private readonly SyntheticPlaynite playnite = new();

    public void Dispose()
    {
        playnite.Dispose();
    }

    [Fact]
    public void Import_reconciles_every_database_and_leaves_the_source_untouched()
    {
        Dictionary<string, string> before = playnite.DescribeSource();

        ReconciliationReport report = playnite.Import();

        Assert.Empty(report.Errors);
        Assert.Empty(report.Warnings);
        Assert.Equal(17, report.Databases.Count);
        Assert.All(report.Databases.Values, database =>
        {
            Assert.True(database.Source > 0);
            Assert.Equal(database.Source, database.Destination);
        });
        Assert.Equal(1.0, report.GuidMatchRate);
        Assert.Equal(new GameTotals(2, 1, 7260), report.DestinationTotals);
        Assert.True(File.Exists(Path.Combine(playnite.Destination, ImportPipeline.ReportFile)));
        Assert.Equal(before, playnite.DescribeSource());
    }

    [Fact]
    public void Import_seeds_v2_exclusions_and_preserves_a_v1_backup_outside_staging()
    {
        playnite.Upsert("importexclusions", "ImportExclusionItem", new BsonDocument
        {
            ["_id"] = Guid.NewGuid(), ["LibraryId"] = SyntheticPlaynite.SteamPlugin,
            ["GameId"] = "Excluded", ["GameName"] = "Skipped",
        });
        playnite.Import();
        Assert.Equal(3L, playnite.Query("PRAGMA user_version"));
        Assert.Equal(0L, playnite.Query("SELECT count(*) FROM journal_entries"));
        Assert.Equal(0L, playnite.Query("SELECT count(*) FROM sync_outbox"));
        const string imported = "SELECT game_name FROM import_exclusions "
            + "WHERE plugin_id = 'steam-library' AND store_game_id = 'excluded'";
        Assert.Equal("Skipped", playnite.Query(imported));

        using (SqliteConnection connection = PlayCaddyWriter.Open(playnite.DatabasePath))
        using (SqliteCommand downgrade = connection.CreateCommand())
        {
            downgrade.CommandText = """
                DROP TABLE journal_entries;
                DROP TABLE sync_state;
                DROP TABLE sync_outbox;
                DROP TABLE sync_applied_ops;
                DROP TABLE sync_tombstones;
                DROP TABLE sync_conflicts;
                DROP INDEX idx_sessions_sync_id;
                DROP INDEX idx_playtime_adjustments_sync_id;
                ALTER TABLE playtime_adjustments DROP COLUMN sync_id;
                ALTER TABLE playtime_adjustments DROP COLUMN updated_at;
                ALTER TABLE playtime_adjustments DROP COLUMN deleted_at;
                DROP TABLE import_exclusions;
                DROP TABLE volume_mounts;
                ALTER TABLE games DROP COLUMN volume_guid;
                ALTER TABLE sessions DROP COLUMN sync_id;
                ALTER TABLE sessions DROP COLUMN updated_at;
                ALTER TABLE sessions DROP COLUMN deleted_at;
                INSERT INTO settings VALUES ('library/removed/epic-library/pack/a', 'true');
                PRAGMA user_version = 1;
                """;
            downgrade.ExecuteNonQuery();
        }
        playnite.Import();
        Assert.Equal(3L, playnite.Query("PRAGMA user_version"));
        Assert.Equal("Skipped", playnite.Query(imported));
        Assert.Equal(1L, playnite.Query("SELECT count(*) FROM import_exclusions "
            + "WHERE plugin_id = 'epic-library' AND store_game_id = 'pack/a'"));
        Assert.Equal(3L, playnite.Query("SELECT count(*) FROM sessions "
            + "WHERE sync_id IS NULL AND updated_at IS NULL AND deleted_at IS NULL"));
        Assert.Equal(2L, playnite.Query("SELECT count(*) FROM games WHERE volume_guid IS NULL"));
        Assert.Equal(0L, playnite.Query("SELECT count(*) FROM volume_mounts"));
        Assert.Equal(0L, playnite.Query("SELECT count(*) FROM sync_tombstones"));

        using var backup = new SqliteConnection(new SqliteConnectionStringBuilder
        {
            DataSource = Path.Combine(playnite.Destination, "playcaddy.v1.bak.sqlite"),
            Mode = SqliteOpenMode.ReadOnly, Pooling = false,
        }.ToString());
        backup.Open();
        using SqliteCommand check = backup.CreateCommand();
        check.CommandText = "PRAGMA user_version";
        Assert.Equal(1L, check.ExecuteScalar());
        check.CommandText = "SELECT count(*) FROM game_fts WHERE game_fts MATCH 'Portal'";
        Assert.Equal(1L, check.ExecuteScalar());

        // Also verify v2 -> v3 upgrade creates playcaddy.v2.bak.sqlite outside staging.
        using (SqliteConnection connection = PlayCaddyWriter.Open(playnite.DatabasePath))
        using (SqliteCommand downgradeV2 = connection.CreateCommand())
        {
            downgradeV2.CommandText = """
                DROP TABLE journal_entries;
                DROP TABLE sync_state;
                DROP TABLE sync_outbox;
                DROP TABLE sync_applied_ops;
                DROP TABLE sync_tombstones;
                DROP TABLE sync_conflicts;
                DROP INDEX idx_sessions_sync_id;
                DROP INDEX idx_playtime_adjustments_sync_id;
                ALTER TABLE playtime_adjustments DROP COLUMN sync_id;
                ALTER TABLE playtime_adjustments DROP COLUMN updated_at;
                ALTER TABLE playtime_adjustments DROP COLUMN deleted_at;
                PRAGMA user_version = 2;
                """;
            downgradeV2.ExecuteNonQuery();
        }
        playnite.Import();
        Assert.Equal(3L, playnite.Query("PRAGMA user_version"));
        Assert.Equal(0L, playnite.Query("SELECT count(*) FROM journal_entries"));
        using var backupV2 = new SqliteConnection(new SqliteConnectionStringBuilder
        {
            DataSource = Path.Combine(playnite.Destination, "playcaddy.v2.bak.sqlite"),
            Mode = SqliteOpenMode.ReadOnly, Pooling = false,
        }.ToString());
        backupV2.Open();
        using SqliteCommand checkV2 = backupV2.CreateCommand();
        checkV2.CommandText = "PRAGMA user_version";
        Assert.Equal(2L, checkV2.ExecuteScalar());
    }

    [Fact]
    public void Import_maps_game_fields_and_relations()
    {
        playnite.Import();

        string portal = $"FROM games WHERE legacy_guid = '{SyntheticPlaynite.Portal}'";
        Assert.Equal("2007-10-09", playnite.Query($"SELECT release_date {portal}"));
        Assert.Equal("2020-01-02T03:04:05.0000000Z", playnite.Query($"SELECT added {portal}"));
        Assert.Equal(5_000_000_000L, playnite.Query($"SELECT install_size {portal}"));
        Assert.Equal("400", playnite.Query(
            $"SELECT store_game_id FROM game_sources WHERE plugin_id = '{SyntheticPlaynite.SteamPlugin}'"));
        Assert.Equal("steam://run/400", playnite.Query("SELECT path FROM game_actions WHERE is_play_action = 1"));
        Assert.Equal("developer,genre,publisher", playnite.Query(
            "SELECT group_concat(role) FROM (SELECT role FROM game_terms ORDER BY role)"));
        Assert.Equal("background,cover,logo,microtrailer", playnite.Query(
            "SELECT group_concat(role) FROM (SELECT role FROM media WHERE game_id IS NOT NULL ORDER BY role)"));
    }

    [Fact]
    public void Import_keeps_lifetime_playtime_separate_from_session_history()
    {
        playnite.Import();

        Assert.Equal(7200L, playnite.Query("SELECT max(imported_playtime_s) FROM games"));
        Assert.Equal(3L, playnite.Query("SELECT count(*) FROM sessions"));
        Assert.Equal(1530L, playnite.Query("SELECT sum(duration_s) FROM sessions"));
        Assert.Equal(0L, playnite.Query("SELECT count(*) FROM playtime_adjustments"));
    }

    [Fact]
    public void Import_reads_extension_formats_and_keeps_all_raw_files()
    {
        playnite.Import();

        Assert.Equal(2L, playnite.Query("SELECT count(*) FROM achievements WHERE is_unlocked = 1"));
        Assert.Null(playnite.Query("SELECT unlocked_at FROM achievements WHERE achievement_key = 'UNDATED'"));
        Assert.Equal(10800L, playnite.Query("SELECT main_story_s FROM hltb"));
        Assert.Null(playnite.Query("SELECT completionist_s FROM hltb"));
        Assert.Equal(2L, playnite.Query(
            "SELECT count(*) FROM collection_items i JOIN collections c ON c.id = i.collection_id "
            + "WHERE c.kind = 'playlist' AND i.game_id IS NOT NULL"));
        Assert.Equal("Best", playnite.Query("SELECT name FROM collections WHERE kind = 'listicle'"));

        string raw = Path.Combine(playnite.Destination, ImportPipeline.RawExtensionsFolder);
        Assert.Equal(6, Directory.EnumerateFiles(raw, "*", SearchOption.AllDirectories).Count());
    }

    [Fact]
    public void Importing_again_creates_no_duplicates()
    {
        playnite.Import();
        Dictionary<string, long> first = CountRows();

        ReconciliationReport report = playnite.Import();

        Assert.Empty(report.Errors);
        Assert.Empty(report.Warnings);
        Assert.Equal(first, CountRows());
        Assert.Equal(2L, playnite.Query("SELECT count(*) FROM import_runs WHERE status = 'reconciled'"));
        Assert.All(report.Media.Transfers.Values, transfer => Assert.Equal(transfer.SourceFiles, transfer.Unchanged));
    }

    [Fact]
    public void Importing_again_never_gives_a_game_the_number_of_a_removed_one()
    {
        playnite.Import();
        using (SqliteConnection connection = PlayCaddyWriter.Open(playnite.DatabasePath))
        using (SqliteCommand remove = connection.CreateCommand())
        {
            // What the app leaves when he removes a game.
            remove.CommandText =
                $"DELETE FROM games WHERE legacy_guid = '{SyntheticPlaynite.Portal}'; "
                + "INSERT INTO settings (key, value_json) VALUES ('games/last_removed_id', '40')";
            remove.ExecuteNonQuery();
        }

        playnite.Import();

        Assert.Equal(41L, playnite.Query($"SELECT id FROM games WHERE legacy_guid = '{SyntheticPlaynite.Portal}'"));
        Assert.Equal(2L, playnite.Query("SELECT count(*) FROM games"));
    }

    [Fact]
    public void Importing_again_follows_source_changes_without_leaving_old_rows()
    {
        playnite.Import();
        BsonDocument changed = SyntheticPlaynite.PortalDocument();
        changed["Name"] = "Portal (renamed)";
        changed["CoverImage"] = $@"{SyntheticPlaynite.Portal}\new.jpg";
        changed["GenreIds"] = new BsonArray();
        playnite.Upsert("games", "Game", changed);
        playnite.WriteSourceFile($"library/files/{SyntheticPlaynite.Portal}/new.jpg", "new cover");

        ReconciliationReport report = playnite.Import();

        Assert.Empty(report.Errors);
        Assert.Equal(2L, playnite.Query("SELECT count(*) FROM games"));
        Assert.Equal(1L, playnite.Query("SELECT count(*) FROM games WHERE name = 'Portal (renamed)'"));
        Assert.Equal(0L, playnite.Query("SELECT count(*) FROM game_terms WHERE role = 'genre'"));
        Assert.Equal(
            $"library/{SyntheticPlaynite.Portal}/new.jpg",
            playnite.Query("SELECT group_concat(location) FROM media WHERE role = 'cover'"));
    }

    [Theory]
    [InlineData(TransferMode.Hardlink)]
    [InlineData(TransferMode.Copy)]
    public void Media_survives_deleting_the_source(TransferMode mode)
    {
        ReconciliationReport report = playnite.Import(mode);
        TransferReport library = report.Media.Transfers["library_files"];
        Assert.Equal(mode == TransferMode.Hardlink ? 1 : 0, library.Hardlinked);
        Assert.Equal(library.SourceFiles, library.VerifiedFiles);
        Assert.Equal(library.SourceBytes, library.VerifiedBytes);

        Directory.Delete(playnite.Source, recursive: true);

        string cover = playnite.MediaPath("library", SyntheticPlaynite.CoverPath);
        Assert.Equal("cover bytes", File.ReadAllText(cover));
        string logo = playnite.MediaPath("extra", $"games/{SyntheticPlaynite.Portal}/Logo.png");
        Assert.Equal("logo bytes", File.ReadAllText(logo));
    }

    [Fact]
    public void Replacing_linked_media_does_not_change_the_source_and_survives_a_rerun()
    {
        playnite.Import();
        string source = Path.Combine(playnite.Source, "library", "files", SyntheticPlaynite.CoverPath);
        string cover = playnite.MediaPath("library", SyntheticPlaynite.CoverPath);

        AtomicFile.ReplaceText(cover, "chosen in PlayCaddy");
        File.SetLastWriteTimeUtc(cover, File.GetLastWriteTimeUtc(source).AddMinutes(1));
        ReconciliationReport report = playnite.Import();

        Assert.Empty(report.Errors);
        Assert.Equal("cover bytes", File.ReadAllText(source));
        Assert.Equal("chosen in PlayCaddy", File.ReadAllText(cover));
        Assert.Equal(1, report.Media.Transfers["library_files"].KeptNewer);
    }

    [Fact]
    public void Extension_data_is_never_hardlinked()
    {
        ReconciliationReport report = playnite.Import(TransferMode.Hardlink);

        TransferReport raw = report.Media.Transfers["extensions_raw"];
        Assert.Equal(0, raw.Hardlinked);
        Assert.Equal(raw.SourceFiles, raw.Copied);
    }

    [Fact]
    public void Gaps_in_the_source_are_reported_as_warnings()
    {
        BsonDocument portal = SyntheticPlaynite.PortalDocument();
        portal["Icon"] = $@"{SyntheticPlaynite.Portal}\absent.ico";
        portal["TagIds"] = new BsonArray { Guid.NewGuid() };
        portal["CriticScore"] = "not a number";
        portal["Links"] = 5;
        playnite.Upsert("games", "Game", portal);
        const string GameActivity = "ExtensionsData/afbb1a0d-04a1-4d0c-9afa-c6e42ca855b4/GameActivity";
        playnite.WriteSourceFile($"{GameActivity}/{SyntheticPlaynite.DeletedGame}.json", """{"Items":[]}""");
        playnite.WriteSourceFile($"{GameActivity}/{SyntheticPlaynite.Celeste}.json", "{ broken");
        File.Delete(Path.Combine(playnite.Source, "library", "tools.db"));

        ReconciliationReport report = playnite.Import();

        Assert.Empty(report.Errors);
        Assert.Single(report.Media.Missing);
        Assert.Single(report.DanglingTermReferences);
        Assert.Equal($"GameActivity/{SyntheticPlaynite.DeletedGame}", Assert.Single(report.ExtensionOrphans));
        Assert.Contains(report.Warnings, warning => warning.Contains("tools.db"));
        Assert.Contains(report.Warnings, warning => warning.Contains($"{SyntheticPlaynite.Celeste}.json"));
    }

    [Fact]
    public void Reconciliation_fails_when_the_destination_lost_a_game()
    {
        ImportOptions options = playnite.Options();
        playnite.Import();
        PlayniteLibrary library = PlayniteReader.Read(Path.Combine(playnite.Destination, "snapshot", "library"));
        var data = new ImportData(
            library,
            new ExtensionHistory(),
            MediaCatalogBuilder.Build(library, [], []),
            new Dictionary<string, TransferReport>());

        using SqliteConnection connection = PlayCaddyWriter.Open(playnite.DatabasePath);
        using SqliteCommand delete = connection.CreateCommand();
        delete.CommandText = $"DELETE FROM games WHERE legacy_guid = '{SyntheticPlaynite.Portal}'";
        delete.ExecuteNonQuery();
        ReconciliationReport report = Reconciler.Run(data, options, connection);

        Assert.False(report.Ok);
        Assert.Equal(SyntheticPlaynite.Portal.ToString(), Assert.Single(report.Databases["games"].Missing));
        Assert.Equal(0.5, report.GuidMatchRate);
        Assert.Equal(-7200, report.PlaytimeDeltaSeconds);
    }

    [Fact]
    public void Dry_run_reports_the_source_and_writes_nothing()
    {
        ReconciliationReport report = ImportPipeline.Run(playnite.Options() with { DryRun = true })!;

        Assert.True(report.Ok);
        Assert.Equal(2, report.SourceTotals.Games);
        Assert.Null(report.DestinationTotals);
        Assert.False(Directory.Exists(playnite.Destination));
    }

    [Fact]
    public void Snapshot_only_copies_the_databases_and_stops()
    {
        Assert.Null(ImportPipeline.Run(playnite.Options() with { SnapshotOnly = true }));

        string snapshot = Path.Combine(playnite.Destination, "snapshot", "library");
        Assert.Equal(17, Directory.EnumerateFiles(snapshot, "*.db").Count());
        Assert.False(File.Exists(playnite.DatabasePath));
    }

    [Fact]
    public void A_destination_inside_the_source_is_refused()
    {
        string inside = Path.Combine(playnite.Source, "PlayCaddy");

        Assert.Throws<ImportException>(() => ImportPipeline.Run(playnite.Options() with { DestinationDirectory = inside }));

        Assert.False(Directory.Exists(inside));
    }

    [Theory]
    [InlineData("Alias", "Playnite", "Alias", "contain each other")]
    [InlineData("Alias", "Playnite", "Alias/PlayCaddy", "contain each other")]
    [InlineData("Alias", "Elsewhere", "Alias", "link or junction")]
    [InlineData("PlayCaddy/media", "Playnite/library/files", "PlayCaddy", "link or junction")]
    [InlineData("Playnite/ExtraMetadata/linked", "Elsewhere", "PlayCaddy", "link or junction")]
    public void Links_and_aliased_roots_are_refused(string link, string target, string destination, string reason)
    {
        playnite.LinkFolder(link, target);
        Dictionary<string, string> before = playnite.DescribeSource();

        ImportException refusal = Assert.Throws<ImportException>(() => ImportPipeline.Run(
            playnite.Options() with { DestinationDirectory = playnite.PathOf(destination) }));

        Assert.Contains(reason, refusal.Message);
        Assert.Equal(before, playnite.DescribeSource());
    }

    [Fact]
    public void Failed_reconciliation_publishes_nothing()
    {
        playnite.Import(TransferMode.Copy);
        Dictionary<string, string> before = DescribePublished();
        playnite.WriteSourceFile($"library/files/{SyntheticPlaynite.CoverPath}", "changed cover bytes");
        playnite.WriteSourceFile("ExtensionsData/99999999-0000-4000-8000-000000000000/config.json", "{}");
        // A second record with the same id cannot be reconciled, although it can be written.
        playnite.Upsert("games", "Duplicate", SyntheticPlaynite.PortalDocument());

        ReconciliationReport report = playnite.Import(TransferMode.Copy);

        Assert.False(report.Ok);
        Assert.Equal(1, report.Media.Transfers["library_files"].Copied);
        Assert.Equal(before, DescribePublished());
        Assert.True(File.Exists(Path.Combine(playnite.Destination, ImportPipeline.FailedReportFile)));
        Assert.False(Directory.Exists(Path.Combine(playnite.Destination, ImportPipeline.StagingFolder)));
    }

    [Fact]
    public void Copy_mode_detaches_media_hardlinked_by_an_earlier_import()
    {
        playnite.Import(TransferMode.Hardlink);
        string source = Path.Combine(playnite.Source, "library", "files", SyntheticPlaynite.CoverPath);
        string cover = playnite.MediaPath("library", SyntheticPlaynite.CoverPath);
        Assert.True(HardLink.AreSamePhysicalFile(source, cover));

        ReconciliationReport report = playnite.Import(TransferMode.Copy);

        Assert.Empty(report.Errors);
        Assert.Equal(1, report.Media.Transfers["library_files"].Copied);
        Assert.False(HardLink.AreSamePhysicalFile(source, cover));
        File.WriteAllText(source, "edited in Playnite");
        Assert.Equal("cover bytes", File.ReadAllText(cover));
    }

    [Fact]
    public void Extension_data_is_parsed_from_the_copy_and_not_from_the_source()
    {
        string extensions = Path.Combine(playnite.Source, "ExtensionsData");

        ReconciliationReport report = ImportPipeline.Run(playnite.Options(), message =>
        {
            if (message == "Reading the copied extension data")
            {
                Directory.Delete(extensions, recursive: true);
            }
        })!;

        Assert.Empty(report.Errors);
        Assert.False(Directory.Exists(extensions));
        Assert.Equal(3L, playnite.Query("SELECT count(*) FROM sessions"));
    }

    [Fact]
    public void Title_search_is_rebuilt_and_added_to_databases_that_lack_it()
    {
        const string Search = "SELECT group_concat(g.name) FROM game_fts f JOIN games g ON g.id = f.rowid "
            + "WHERE game_fts MATCH 'portal'";
        playnite.Import();
        Assert.Equal("Portal", playnite.Query(Search));
        playnite.Query("DROP TABLE game_fts");

        playnite.Import();

        Assert.Equal("Portal", playnite.Query(Search));
    }

    [Fact]
    public void Same_size_and_timestamp_changed_extension_json_is_republished()
    {
        playnite.Import();

        string sourceJson = Path.Combine(
            playnite.Source,
            "ExtensionsData",
            "e08cd51f-9c9a-4ee3-a094-fde03b55492f",
            "HowLongToBeat",
            $"{SyntheticPlaynite.Portal}.json");
        string publishedJson = Path.Combine(
            playnite.Destination,
            ImportPipeline.RawExtensionsFolder,
            "e08cd51f-9c9a-4ee3-a094-fde03b55492f",
            "HowLongToBeat",
            $"{SyntheticPlaynite.Portal}.json");

        string original = File.ReadAllText(sourceJson);
        DateTime originalMtime = File.GetLastWriteTimeUtc(sourceJson);
        // Same byte length as the original, and explicitly reset to the exact same timestamp.
        string mutated = original.Replace("10800", "14400");
        Assert.Equal(original.Length, mutated.Length);
        File.WriteAllText(sourceJson, mutated);
        File.SetLastWriteTimeUtc(sourceJson, originalMtime);

        playnite.Import();

        Assert.Equal(mutated, File.ReadAllText(publishedJson));
        Assert.Equal(14400L, playnite.Query("SELECT main_story_s FROM hltb"));
    }

    [Fact]
    public void Failed_publish_rolls_back_media_and_preserves_previous_database()
    {
        playnite.Import(TransferMode.Copy);
        Dictionary<string, string> before = DescribePublished();

        // Update both library cover (published first) and extra logo (published second) with newer timestamps.
        string sourceCover = Path.Combine(
            playnite.Source, "library", "files", SyntheticPlaynite.Portal.ToString("D"), "cover.jpg");
        string sourceLogo = Path.Combine(
            playnite.Source, "ExtraMetadata", "games", SyntheticPlaynite.Portal.ToString("D"), "Logo.png");
        File.WriteAllText(sourceCover, "new-cover-generation-bytes");
        File.SetLastWriteTimeUtc(sourceCover, DateTime.UtcNow.AddMinutes(2));
        File.WriteAllText(sourceLogo, "new-logo-generation-bytes");
        File.SetLastWriteTimeUtc(sourceLogo, DateTime.UtcNow.AddMinutes(2));

        // Lock the second published file (Logo.png) without FileShare.Delete so cover.jpg is moved into place
        // first, then Logo.png fails inside Publish() and triggers MediaLinker.Rollback() before DB swap.
        string publishedLogo = Path.Combine(
            playnite.Destination,
            ImportPipeline.MediaFolder,
            MediaCatalogBuilder.ExtraFolder,
            "games",
            SyntheticPlaynite.Portal.ToString("D"),
            "Logo.png");
        using (var lockStream = new FileStream(publishedLogo, System.IO.FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            Assert.ThrowsAny<IOException>(() => playnite.Import(TransferMode.Copy));
        }

        Assert.Equal(before, DescribePublished());
    }

    [Fact]
    public void Failed_rollback_preserves_staging_backups_and_surfaces_error()
    {
        playnite.Import(TransferMode.Copy);

        string sourceCover = Path.Combine(
            playnite.Source, "library", "files", SyntheticPlaynite.Portal.ToString("D"), "cover.jpg");
        string publishedCover = Path.Combine(
            playnite.Destination,
            ImportPipeline.MediaFolder,
            MediaCatalogBuilder.LibraryFolder,
            SyntheticPlaynite.Portal.ToString("D"),
            "cover.jpg");
        string originalCoverBytes = File.ReadAllText(publishedCover);

        File.WriteAllText(sourceCover, "replacement-cover-bytes");
        File.SetLastWriteTimeUtc(sourceCover, DateTime.UtcNow.AddMinutes(2));

        // After media publish moves replacement cover into place, lock that cover without FileShare.Delete
        // and simulate a DB swap failure so rollback cannot restore the backup.
        FileStream? coverLock = null;
        try
        {
            var options = new ImportOptions(playnite.Source, playnite.Destination, TransferMode.Copy);
            ImportException error = Assert.Throws<ImportException>(() => ImportPipeline.RunCore(
                options,
                log: null,
                onAfterMediaPublish: () =>
                {
                    coverLock = new FileStream(
                        publishedCover, System.IO.FileMode.Open, FileAccess.Read, FileShare.Read);
                    throw new IOException("simulated database swap failure");
                }));

            Assert.Contains("backups were preserved", error.Message);
            Assert.Contains(publishedCover, error.Message);
            string backupRoot = Path.Combine(
                playnite.Destination, ImportPipeline.StagingFolder, ImportPipeline.PublishBackupFolder);
            Assert.True(Directory.Exists(backupRoot));
            string[] backups = Directory.GetFiles(backupRoot);
            Assert.Single(backups);
            Assert.Equal(originalCoverBytes, File.ReadAllText(backups[0]));

            // A subsequent run must refuse to silently delete preserved recovery backups.
            ImportException second = Assert.Throws<ImportException>(() => playnite.Import(TransferMode.Copy));
            Assert.Contains("recovery backups", second.Message);
        }
        finally
        {
            coverLock?.Dispose();
        }
    }

    [Fact]
    public void Arguments_are_parsed_and_mistakes_rejected()
    {
        ImportOptions options = Program.ParseArguments(["--source", "a", "--dest", "b", "--mode", "copy", "--dry-run"]);

        Assert.Equal(new ImportOptions("a", "b", TransferMode.Copy, DryRun: true), options);
        Assert.Throws<ImportException>(() => Program.ParseArguments(["--source", "a"]));
        Assert.Throws<ImportException>(() => Program.ParseArguments(["--source", "--dest", "b"]));
        Assert.Throws<ImportException>(() => Program.ParseArguments(["--source", "a", "--dest", "b", "--mode", "move"]));
        Assert.Throws<ImportException>(() => Program.ParseArguments(["--unknown"]));
    }

    /// <summary>Everything PlayCaddy reads. The snapshot and the failed report describe the latest attempt instead.</summary>
    private Dictionary<string, string> DescribePublished()
    {
        string snapshot = Path.Combine(playnite.Destination, "snapshot") + Path.DirectorySeparatorChar;
        return SyntheticPlaynite.Describe(playnite.Destination)
            .Where(file => !file.Key.StartsWith(snapshot, StringComparison.Ordinal)
                && Path.GetFileName(file.Key) != ImportPipeline.FailedReportFile)
            .ToDictionary(file => file.Key, file => file.Value);
    }

    private Dictionary<string, long> CountRows()
    {
        string[] tables =
        [
            "games", "game_fts","game_sources", "game_actions", "terms", "game_terms", "collections", "collection_items",
            "media", "sessions", "achievements", "hltb", "import_items", "settings",
        ];
        return tables.ToDictionary(table => table, table => (long)playnite.Query($"SELECT count(*) FROM {table}")!);
    }
}
