using Microsoft.Data.Sqlite;

namespace PlayCaddy.Import;

/// <summary>
/// <paramref name="Missing"/> keys were in the source but not written; <paramref name="Stale"/> keys come
/// from an earlier import and are no longer in the source. Destination is null in a dry run.
/// </summary>
public sealed record SetComparison(
    int Source,
    int? Destination,
    IReadOnlyList<string> Missing,
    IReadOnlyList<string> Stale);

public sealed record GameTotals(int Games, int Installed, long PlaytimeSeconds);

public sealed record MediaSummary(
    int References,
    int Resolved,
    int Remote,
    int External,
    IReadOnlyList<string> Missing,
    IReadOnlyList<string> OrphanFolders,
    IReadOnlyDictionary<string, TransferReport> Transfers);

public sealed class ReconciliationReport
{
    public string Schema => "playcaddy.reconciliation/1";
    public required string GeneratedAt { get; init; }
    public required string SourceDirectory { get; init; }
    public required string DestinationDirectory { get; init; }
    public required string Mode { get; init; }
    public required bool DryRun { get; init; }
    public bool Ok => Errors.Count == 0;

    /// <summary>Data that should be in the destination and is not.</summary>
    public List<string> Errors { get; } = [];

    /// <summary>Gaps that already exist in the source, or data that was kept raw only.</summary>
    public List<string> Warnings { get; } = [];
    public Dictionary<string, SetComparison> Databases { get; } = new();
    public double? GuidMatchRate { get; set; }
    public required GameTotals SourceTotals { get; init; }
    public GameTotals? DestinationTotals { get; set; }
    public long? PlaytimeDeltaSeconds { get; set; }
    public required IReadOnlyList<string> DanglingTermReferences { get; init; }
    public Dictionary<string, SetComparison> Records { get; } = new();
    public required IReadOnlyList<string> ExtensionOrphans { get; init; }
    public required MediaSummary Media { get; init; }
}

/// <summary>Compares what was read from Playnite with what SQLite and the media folder now contain.</summary>
public sealed class Reconciler
{
    private readonly ImportData data;
    private readonly SqliteConnection? connection;
    private readonly HashSet<(string Database, string Id)> sourceIds;
    private readonly ReconciliationReport report;

    private Reconciler(ImportData data, ImportOptions options, SqliteConnection? connection)
    {
        this.data = data;
        this.connection = connection;
        sourceIds = data.Library.Databases
            .SelectMany(database => database.Value.Items.Select(item => (database.Key, item.Id)))
            .ToHashSet();
        IReadOnlyList<PlayniteGame> games = data.Library.Games;
        MediaCatalog media = data.Media;

        report = new ReconciliationReport
        {
            GeneratedAt = JsonFields.ToIso(DateTime.UtcNow),
            SourceDirectory = options.SourceDirectory,
            DestinationDirectory = options.DestinationDirectory,
            Mode = options.Mode.ToString().ToLowerInvariant(),
            DryRun = options.DryRun,
            SourceTotals = new GameTotals(
                games.Count,
                games.Count(game => game.IsInstalled),
                games.Sum(game => game.PlaytimeSeconds)),
            DanglingTermReferences = games
                .SelectMany(game => game.Terms.Where(term => !Exists(term)).Select(term => ToKey(game, term)))
                .ToList(),
            ExtensionOrphans = data.History.Orphans,
            Media = new MediaSummary(
                media.References,
                media.Resolved,
                media.Remote,
                media.External,
                media.Missing,
                media.OrphanFolders,
                data.Transfers),
        };
    }

    /// <summary>
    /// Pass no connection for a dry run: the report then describes the source only. Files found in
    /// <paramref name="stagedMedia"/> are checked instead of the published ones they will replace.
    /// </summary>
    public static ReconciliationReport Run(
        ImportData data,
        ImportOptions options,
        SqliteConnection? connection,
        string? stagedMedia = null)
    {
        var reconciler = new Reconciler(data, options, connection);
        reconciler.CompareDatabases();
        reconciler.CompareTotals();
        reconciler.CompareRecords();
        reconciler.CheckMedia(
            Path.Combine(options.DestinationDirectory, ImportPipeline.MediaFolder), stagedMedia);
        reconciler.CollectWarnings();
        return reconciler.report;
    }

    private void CompareDatabases()
    {
        foreach (string database in PlayniteDatabases.All)
        {
            SourceDatabase content = data.Library.Databases[database];
            if (!content.IsPresent)
            {
                report.Warnings.Add($"{database}.db does not exist in the source library.");
            }

            List<string> expected = content.Items.Select(item => item.Id).ToList();
            report.Databases[database] = Compare(database + ".db", expected, ReadDatabaseKeys(database));
        }
    }

    private HashSet<string>? ReadDatabaseKeys(string database)
    {
        if (database == PlayniteDatabases.Games)
        {
            return ReadKeys("SELECT legacy_guid FROM games WHERE legacy_guid IS NOT NULL");
        }

        if (database == PlayniteDatabases.FilterPresets)
        {
            return ReadKeys("SELECT external_key FROM collections WHERE kind = 'filter_preset'");
        }

        if (PlayniteDatabases.TermKinds.TryGetValue(database, out string? kind))
        {
            return ReadKeys("SELECT legacy_guid FROM terms WHERE kind = $1 AND legacy_guid IS NOT NULL", kind);
        }

        return ReadKeys(
            "SELECT substr(key, length($1) + 1) FROM settings WHERE substr(key, 1, length($1)) = $1",
            PlayCaddyWriter.SettingsPrefix(database));
    }

    private void CompareTotals()
    {
        if (connection is null)
        {
            return;
        }

        HashSet<string> sourceGames = data.Library.Games.Select(game => game.LegacyGuid).ToHashSet();
        int matched = 0;
        int installed = 0;
        long playtime = 0;

        using SqliteCommand command = connection.CreateCommand();
        command.CommandText =
            "SELECT legacy_guid, is_installed, imported_playtime_s FROM games WHERE legacy_guid IS NOT NULL";
        using SqliteDataReader reader = command.ExecuteReader();
        while (reader.Read())
        {
            if (sourceGames.Contains(reader.GetString(0)))
            {
                matched++;
                installed += reader.GetInt32(1);
                playtime += reader.GetInt64(2);
            }
        }

        GameTotals source = report.SourceTotals;
        report.DestinationTotals = new GameTotals(matched, installed, playtime);
        report.GuidMatchRate = source.Games == 0 ? 1.0 : (double)matched / source.Games;
        report.PlaytimeDeltaSeconds = playtime - source.PlaytimeSeconds;

        if (installed != source.Installed)
        {
            report.Errors.Add($"Installed games: expected {source.Installed}, found {installed}.");
        }

        if (playtime != source.PlaytimeSeconds)
        {
            report.Errors.Add($"Playtime: expected {source.PlaytimeSeconds} s, found {playtime} s.");
        }
    }

    private void CompareRecords()
    {
        ExtensionHistory history = data.History;

        CompareRecord(
            "game_terms",
            data.Library.Games.SelectMany(game => game.Terms.Where(Exists).Select(term => ToKey(game, term))),
            "SELECT g.legacy_guid || ' ' || l.role || ' ' || t.legacy_guid FROM game_terms l "
            + "JOIN games g ON g.id = l.game_id JOIN terms t ON t.id = l.term_id WHERE l.origin = 'playnite'");
        CompareRecord(
            "game_actions",
            data.Library.Games.SelectMany(
                game => Enumerable.Range(0, game.Actions.Count).Select(ordinal => $"{game.LegacyGuid} {ordinal}")),
            "SELECT g.legacy_guid || ' ' || a.ordinal FROM game_actions a "
            + "JOIN games g ON g.id = a.game_id WHERE a.origin = 'playnite'");
        CompareRecord(
            "sessions",
            history.Sessions.Select(session => session.Key),
            "SELECT external_key FROM sessions WHERE origin = 'gameactivity'");
        CompareRecord(
            "achievements",
            history.Achievements.Select(item => $"{item.GameGuid} {item.Key}"),
            "SELECT g.legacy_guid || ' ' || a.achievement_key FROM achievements a "
            + "JOIN games g ON g.id = a.game_id WHERE a.provider = 'successstory'");
        CompareRecord(
            "hltb",
            history.Hltb.Select(item => item.GameGuid),
            "SELECT g.legacy_guid FROM hltb h JOIN games g ON g.id = h.game_id");
        CompareRecord(
            "list_items",
            history.Lists.SelectMany(
                list => list.GameGuids.Select((guid, ordinal) => $"{list.Kind} {list.Key} {ordinal} {guid}")),
            "SELECT c.kind || ' ' || c.external_key || ' ' || i.ordinal || ' ' || i.legacy_guid "
            + "FROM collection_items i JOIN collections c ON c.id = i.collection_id WHERE c.origin = 'playnite'");
        CompareRecord(
            "media",
            data.Media.Records.Select(record => $"{record.OwnerGuid} {record.Role} {record.Location}"),
            "SELECT owner_guid || ' ' || role || ' ' || location FROM media WHERE origin = 'playnite'");
    }

    private void CompareRecord(string name, IEnumerable<string> expected, string sql)
    {
        report.Records[name] = Compare(name, expected.ToList(), ReadKeys(sql));
    }

    private SetComparison Compare(string name, List<string> expected, HashSet<string>? actual)
    {
        HashSet<string> distinct = expected.ToHashSet();
        if (distinct.Count != expected.Count)
        {
            report.Errors.Add($"{name}: {expected.Count - distinct.Count} source records share a key.");
        }

        if (actual is null)
        {
            return new SetComparison(expected.Count, null, [], []);
        }

        List<string> missing = distinct.Except(actual).Order(StringComparer.Ordinal).ToList();
        List<string> stale = actual.Except(distinct).Order(StringComparer.Ordinal).ToList();
        if (missing.Count > 0)
        {
            report.Errors.Add($"{name}: {missing.Count} of {expected.Count} source records are missing.");
        }

        if (stale.Count > 0)
        {
            report.Warnings.Add($"{name}: {stale.Count} records from an earlier import are no longer in the source.");
        }

        return new SetComparison(expected.Count, actual.Count, missing, stale);
    }

    private void CheckMedia(string publishedMedia, string? stagedMedia)
    {
        foreach ((string name, TransferReport transfer) in data.Transfers)
        {
            report.Errors.AddRange(transfer.Errors.Select(error => $"{name}: {error}"));
        }

        if (connection is null)
        {
            return;
        }

        IEnumerable<MediaRecord> files =
            data.Media.Records.Where(record => record.Storage == MediaCatalogBuilder.FileStorage);
        foreach (MediaRecord record in files)
        {
            var file = new FileInfo(Path.Combine(stagedMedia ?? publishedMedia, record.Location));
            if (!file.Exists)
            {
                file = new FileInfo(Path.Combine(publishedMedia, record.Location));
            }

            if (!file.Exists || file.Length != record.ByteSize)
            {
                report.Errors.Add($"Media file is absent or has the wrong size: {record.Location}");
            }
        }
    }

    private void CollectWarnings()
    {
        report.Warnings.AddRange(data.History.Warnings);
        AddCountWarning(data.Media.Missing.Count, "image references point to files that do not exist in the source");
        AddCountWarning(report.DanglingTermReferences.Count, "game references point to lookup entries that do not exist");
        AddCountWarning(data.History.Orphans.Count, "extension entries belong to games that are not in the library");
        AddCountWarning(data.Media.OrphanFolders.Count, "media folders belong to ids that are not in the library");
        AddCountWarning(
            data.Transfers.Values.Sum(transfer => transfer.KeptNewer),
            "destination files are newer than the source and were left alone");
    }

    private void AddCountWarning(int count, string description)
    {
        if (count > 0)
        {
            report.Warnings.Add($"{count} {description}.");
        }
    }

    private bool Exists(TermReference term)
    {
        return sourceIds.Contains((term.Database, term.TermGuid));
    }

    private static string ToKey(PlayniteGame game, TermReference term)
    {
        return $"{game.LegacyGuid} {term.Role} {term.TermGuid}";
    }

    private HashSet<string>? ReadKeys(string sql, string? parameter = null)
    {
        if (connection is null)
        {
            return null;
        }

        using SqliteCommand command = connection.CreateCommand();
        command.CommandText = sql;
        if (parameter is not null)
        {
            command.Parameters.AddWithValue("$1", parameter);
        }

        var keys = new HashSet<string>();
        using SqliteDataReader reader = command.ExecuteReader();
        while (reader.Read())
        {
            // Rows created inside PlayCaddy have no Playnite key.
            if (!reader.IsDBNull(0))
            {
                keys.Add(reader.GetString(0));
            }
        }

        return keys;
    }
}
