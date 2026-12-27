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

    private Dictionary<string, long> CountRows()
    {
        string[] tables =
        [
            "games", "game_sources", "game_actions", "terms", "game_terms", "collections", "collection_items",
            "media", "sessions", "achievements", "hltb", "import_items", "settings",
        ];
        return tables.ToDictionary(table => table, table => (long)playnite.Query($"SELECT count(*) FROM {table}")!);
    }
}
