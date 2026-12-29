using System.Text.Json.Nodes;
using Microsoft.Data.Sqlite;

namespace PlayCaddy.Import;

/// <summary>Creates the PlayCaddy database when needed and upserts one import in a single transaction.</summary>
public sealed class PlayCaddyWriter
{
    public const string Origin = "playnite";
    private const long SchemaVersion = 3;
    internal const string MigrationBackup = "playcaddy.v1.bak.sqlite";
    internal const string MigrationBackupV2 = "playcaddy.v2.bak.sqlite";

    /// <summary>The number for a new game: one that no game ever had, not even a removed one (`new_game_id` in core/db/games.blood).</summary>
    private const string NewGameId =
        "(SELECT max(coalesce((SELECT max(id) FROM games), 0), "
        + "coalesce((SELECT CAST(value_json AS INTEGER) FROM settings WHERE key = 'games/last_removed_id'), 0)) + 1)";

    private readonly SqliteConnection connection;
    private readonly SqliteTransaction transaction;
    private readonly ImportData data;
    private readonly long runId;

    private PlayCaddyWriter(
        SqliteConnection connection,
        SqliteTransaction transaction,
        ImportData data,
        ImportOptions options)
    {
        this.connection = connection;
        this.transaction = transaction;
        this.data = data;

        using Statement insertRun = Prepare(
            "INSERT INTO import_runs (started_at, source_path, mode, status) "
            + "VALUES ($1, $2, $3, 'written') RETURNING id");
        runId = insertRun.RunForId(
            JsonFields.ToIso(DateTime.UtcNow),
            options.SourceDirectory,
            options.Mode.ToString().ToLowerInvariant());
    }

    /// <summary>Copies a database through SQLite, which includes changes that are still in its WAL file.</summary>
    public static void CopyDatabase(string sourcePath, string destinationPath)
    {
        using SqliteConnection source = Connect(sourcePath);
        using SqliteConnection destination = Connect(destinationPath);
        source.Open();
        destination.Open();
        source.BackupDatabase(destination);
    }

    public static SqliteConnection Open(string databasePath)
    {
        return Open(databasePath, Path.GetDirectoryName(Path.GetFullPath(databasePath))!);
    }

    // The pipeline upgrades a staging copy. Keep its recovery file in the actual profile.
    internal static SqliteConnection Open(string databasePath, string backupDirectory)
    {
        SqliteConnection connection = Connect(databasePath);

        try
        {
            connection.Open();
            EnsureSchema(connection, backupDirectory);
            Execute(connection, "PRAGMA journal_mode = WAL");
            return connection;
        }
        catch
        {
            connection.Dispose();
            throw;
        }
    }

    /// <summary>Returns the id of the new import run.</summary>
    public static long Write(SqliteConnection connection, ImportData data, ImportOptions options)
    {
        using SqliteTransaction transaction = connection.BeginTransaction();
        var writer = new PlayCaddyWriter(connection, transaction, data, options);
        writer.WriteAll();
        transaction.Commit();
        return writer.runId;
    }

    /// <summary>Marks a reconciled run and leaves all data in the main file, ready to be moved on its own.</summary>
    public static void FinishRun(SqliteConnection connection, long runId)
    {
        using var finish = new Statement(
            connection,
            null,
            "UPDATE import_runs SET finished_at = $1, status = 'reconciled' WHERE id = $2");
        finish.Run(JsonFields.ToIso(DateTime.UtcNow), runId);
        Execute(connection, "PRAGMA wal_checkpoint(TRUNCATE)");
    }

    public static string SettingsPrefix(string database)
    {
        return $"{Origin}/{database}/items/";
    }

    /// <summary>Not pooled: a pooled connection would keep the file open and block renaming it.</summary>
    private static SqliteConnection Connect(string databasePath)
    {
        var settings = new SqliteConnectionStringBuilder
        {
            DataSource = databasePath,
            ForeignKeys = true,
            Pooling = false,
        };
        return new SqliteConnection(settings.ToString());
    }

    private static void EnsureSchema(SqliteConnection connection, string backupDirectory)
    {
        long version = (long)Execute(connection, "PRAGMA user_version")!;
        if (version is < 0 or > SchemaVersion)
        {
            throw new ImportException(
                $"The destination database uses schema version {version}; this importer supports {SchemaVersion}.");
        }

        if (version == SchemaVersion)
        {
            Execute(connection, "CREATE VIRTUAL TABLE IF NOT EXISTS game_fts USING fts5(title, sort_title)");
            return;
        }
        if (version == 1)
        {
            BackupBeforeUpgrade(connection, Path.Combine(backupDirectory, MigrationBackup), expectedVersion: 1L);
        }
        else if (version == 2)
        {
            BackupBeforeUpgrade(connection, Path.Combine(backupDirectory, MigrationBackupV2), expectedVersion: 2L);
        }

        using SqliteTransaction migration = connection.BeginTransaction();
        if (version == 0)
        {
            using Stream resource = typeof(PlayCaddyWriter).Assembly.GetManifestResourceStream("schema_v1.sql")!;
            using var reader = new StreamReader(resource);
            Execute(connection, reader.ReadToEnd(), migration);
        }
        if (version is 0 or 1)
        {
            Execute(connection, """
                CREATE TABLE IF NOT EXISTS import_exclusions (
                    plugin_id TEXT NOT NULL, store_game_id TEXT NOT NULL,
                    game_name TEXT NOT NULL, excluded_at TEXT NOT NULL,
                    PRIMARY KEY (plugin_id, store_game_id));
                CREATE TABLE IF NOT EXISTS volume_mounts (
                    volume_guid TEXT PRIMARY KEY, mount_point TEXT NOT NULL, label TEXT, last_seen_at TEXT NOT NULL);
                """, migration);
            AddColumns("games", ["volume_guid"]);
            AddColumns("sessions", ["sync_id", "updated_at", "deleted_at"]);
            if (version == 1)
            {
                SeedExclusions(connection, migration);
            }
        }
        Execute(connection, """
            CREATE TABLE IF NOT EXISTS journal_entries (
                entry_id TEXT PRIMARY KEY,
                game_id INTEGER REFERENCES games(id) ON DELETE SET NULL,
                game_sync_key TEXT NOT NULL,
                body_md TEXT NOT NULL,
                revision INTEGER NOT NULL,
                updated_at TEXT NOT NULL,
                deleted_at TEXT);
            CREATE INDEX IF NOT EXISTS idx_journal_entries_game ON journal_entries(game_id, updated_at);
            CREATE INDEX IF NOT EXISTS idx_journal_entries_sync_key ON journal_entries(game_sync_key, updated_at);
            CREATE TABLE IF NOT EXISTS sync_state (
                key TEXT PRIMARY KEY,
                value_json TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS sync_outbox (
                mutation_id TEXT PRIMARY KEY,
                entity_kind TEXT NOT NULL,
                entity_key TEXT NOT NULL,
                base_rev INTEGER NOT NULL,
                payload_json TEXT NOT NULL,
                created_at TEXT NOT NULL,
                flushed_at TEXT);
            CREATE TABLE IF NOT EXISTS sync_applied_ops (
                mutation_id TEXT PRIMARY KEY,
                source_device_id TEXT NOT NULL,
                applied_at TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS sync_tombstones (
                entity_kind TEXT NOT NULL,
                entity_key TEXT NOT NULL,
                sync_id TEXT NOT NULL,
                deleted_at TEXT NOT NULL,
                device_id TEXT NOT NULL,
                seq INTEGER NOT NULL,
                PRIMARY KEY (entity_kind, entity_key));
            CREATE TABLE IF NOT EXISTS sync_conflicts (
                conflict_id TEXT PRIMARY KEY,
                entity_kind TEXT NOT NULL,
                entity_key TEXT NOT NULL,
                local_json TEXT NOT NULL,
                remote_json TEXT NOT NULL,
                detected_at TEXT NOT NULL,
                resolved_at TEXT);
            CREATE UNIQUE INDEX IF NOT EXISTS idx_sessions_sync_id ON sessions(sync_id) WHERE sync_id IS NOT NULL;
            """, migration);
        AddColumns("playtime_adjustments", ["sync_id", "updated_at", "deleted_at"]);
        Execute(
            connection,
            "CREATE UNIQUE INDEX IF NOT EXISTS idx_playtime_adjustments_sync_id ON playtime_adjustments(sync_id) WHERE sync_id IS NOT NULL",
            migration);
        Execute(connection, $"PRAGMA user_version = {SchemaVersion}", migration);
        migration.Commit();

        void AddColumns(string table, string[] columns)
        {
            foreach (string column in columns)
            {
                string exists = $"SELECT 1 FROM pragma_table_info('{table}') WHERE name = '{column}' COLLATE NOCASE";
                if (Execute(connection, exists, migration) is null)
                {
                    Execute(connection, $"ALTER TABLE {table} ADD COLUMN {column} TEXT", migration);
                }
            }
        }
    }

    private static void BackupBeforeUpgrade(SqliteConnection source, string path, long expectedVersion)
    {
        if (string.Equals(source.DataSource, path, StringComparison.OrdinalIgnoreCase))
        {
            throw new ImportException("Open the migration backup read-only.");
        }
        if (File.Exists(path))
        {
            if (new FileInfo(path).Length == 0)
            {
                throw new ImportException("Empty migration backup; refusing to overwrite it.");
            }
            return;
        }
        if (Execute(source, "PRAGMA wal_checkpoint(TRUNCATE)") is not 0L)
        {
            throw new ImportException($"The database is busy; cannot back up schema v{expectedVersion}.");
        }

        string temporary = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (SqliteConnection backup = Connect(temporary))
            {
                backup.Open();
                source.BackupDatabase(backup);
                if (Execute(backup, "PRAGMA user_version") is not long backedUp || backedUp != expectedVersion
                    || Execute(backup, "PRAGMA quick_check") is not "ok"
                    || Execute(backup, "PRAGMA wal_checkpoint(TRUNCATE)") is not 0L)
                {
                    throw new ImportException($"Cannot verify the schema v{expectedVersion} backup.");
                }
            }
            File.Move(temporary, path);
        }
        finally
        {
            File.Delete(temporary);
        }
    }

    // Same store names and ASCII case folding as core/db/plugin_writes.blood. Prefer a named
    // Playnite item over a bare removal marker, without replacing an existing exclusion.
    private static void SeedExclusions(SqliteConnection connection, SqliteTransaction transaction)
    {
        Execute(connection, """
            WITH removed AS (
                SELECT substr(key, length('library/removed/') + 1) AS tail
                FROM settings WHERE key GLOB 'library/removed/*/*'
            ), imported AS (
                SELECT CASE WHEN json_valid(value_json) THEN value_json ELSE '{}' END AS item
                FROM settings WHERE key GLOB 'playnite/importexclusions/items/*'
            ), raw(plugin, game, name) AS (
                SELECT lower(coalesce(nullif(trim(item ->> 'LibraryId'), ''), nullif(trim(item ->> 'PluginId'), ''))),
                       lower(nullif(trim(item ->> 'GameId'), '')),
                       coalesce(nullif(trim(item ->> 'GameName'), ''), nullif(trim(item ->> 'Name'), ''), '')
                FROM imported
                UNION ALL
                SELECT lower(substr(tail, 1, instr(tail, '/') - 1)), lower(substr(tail, instr(tail, '/') + 1)), ''
                FROM removed
            )
            INSERT OR IGNORE INTO import_exclusions(plugin_id, store_game_id, game_name, excluded_at)
            SELECT CASE plugin
                    WHEN 'cb91dfc9-b977-43bf-8e70-55f46e410fab' THEN 'steam-library'
                    WHEN '00000002-dbd1-46c6-b5d0-b1ba559d10e4' THEN 'epic-library'
                    WHEN 'aebe8b7c-6dc3-4a66-af31-e7375c6b5e9e' THEN 'gog-library'
                    WHEN '85dd7072-2f20-4e76-a007-41035e390724' THEN 'ea-library'
                    WHEN '7e4fbb5e-2ae3-48d4-8ba0-6b30e7a4e287' THEN 'xbox-library'
                    WHEN 'e3c26a3d-d695-4cb7-a769-5ff7612c7edd' THEN 'battlenet-library'
                    WHEN 'e4ac81cb-1b1a-4ec9-8639-9a9633989a71' THEN 'playstation-library'
                    WHEN 'c2f038e5-8b92-4877-91f1-da9094155fc5' THEN 'ubisoft-library'
                    WHEN '5befaf7a-a0af-4ce2-992c-bc048d94e71b' THEN 'xbox-cloud'
                    WHEN '402674cd-4af6-4886-b6ec-0e695bfa0688' THEN 'amazon'
                    WHEN '77346dd6-b0cc-4f7d-80f0-c1d138ccae58' THEN 'oculus'
                    ELSE plugin END,
                game, name, strftime('%Y-%m-%dT%H:%M:%SZ','now')
            FROM raw WHERE plugin <> '' AND game <> '' ORDER BY name <> '' DESC;
            """, transaction);
    }

    private static object? Execute(SqliteConnection connection, string sql, SqliteTransaction? transaction = null)
    {
        using SqliteCommand command = connection.CreateCommand();
        command.Transaction = transaction;
        command.CommandText = sql;
        return command.ExecuteScalar();
    }

    private void WriteAll()
    {
        WriteSourceItems();
        SeedExclusions(connection, transaction);
        Dictionary<(string Database, string Guid), long> termIds = WriteTerms();
        Dictionary<string, long> gameIds = WriteGames(termIds);
        WriteCollections(gameIds);
        WriteHistory(gameIds);
        WriteMedia(gameIds);
        RebuildSearch();
    }

    private void RebuildSearch()
    {
        // Recreate FTS5 table using implicit rowid = games.id (compatible with both SQLite 3 and Blood bsqlite).
        using Statement drop = Prepare("DROP TABLE IF EXISTS game_fts");
        drop.Run();
        using Statement create = Prepare(
            "CREATE VIRTUAL TABLE game_fts USING fts5(title, sort_title)");
        create.Run();
        using Statement fill = Prepare(
            "INSERT INTO game_fts (rowid, title, sort_title) SELECT id, name, sorting_name FROM games");
        fill.Run();
    }

    private void WriteSourceItems()
    {
        using Statement upsertItem = PrepareUpsert(
            "import_items", ["source_db", "legacy_id"], ["name", "raw_json", "last_run_id"]);
        using Statement upsertSetting = PrepareUpsert("settings", ["key"], ["value_json"]);

        foreach ((string database, SourceDatabase content) in data.Library.Databases)
        {
            foreach (SourceItem item in content.Items)
            {
                string json = ToJson(item.Raw);
                upsertItem.Run(database, item.Id, item.Name, json, runId);
                if (PlayniteDatabases.KeptAsSettings.Contains(database))
                {
                    upsertSetting.Run(SettingsPrefix(database) + item.Id, json);
                }
            }

            foreach (SourceItem setting in content.Settings)
            {
                string key = $"{Origin}/{database}/settings/{setting.Collection}/{setting.Id}";
                upsertSetting.Run(key, ToJson(setting.Raw));
            }
        }
    }

    private Dictionary<(string Database, string Guid), long> WriteTerms()
    {
        var ids = new Dictionary<(string, string), long>();
        using Statement upsert = PrepareUpsert(
            "terms", ["kind", "legacy_guid"], ["name", "raw_json"], returnId: true);

        foreach ((string database, string kind) in PlayniteDatabases.TermKinds)
        {
            foreach (SourceItem item in data.Library.Databases[database].Items)
            {
                ids[(database, item.Id)] = upsert.RunForId(kind, item.Id, item.Name, ToJson(item.Raw));
            }
        }

        return ids;
    }

    private Dictionary<string, long> WriteGames(Dictionary<(string Database, string Guid), long> termIds)
    {
        var ids = new Dictionary<string, long>();
        using Statement upsert = PrepareUpsert(
            "games",
            ["legacy_guid"],
            [
                "name", "sorting_name", "description", "notes", "install_directory",
                "is_installed", "is_hidden", "is_favorite", "imported_playtime_s", "imported_play_count",
                "last_activity", "added", "modified", "release_date",
                "user_score", "critic_score", "community_score", "install_size", "roms_json", "links_json",
            ],
            returnId: true,
            newId: NewGameId);

        foreach (PlayniteGame game in data.Library.Games)
        {
            ids[game.LegacyGuid] = upsert.RunForId(
                game.LegacyGuid,
                game.Name, game.SortingName, game.Description, game.Notes, game.InstallDirectory,
                game.IsInstalled, game.IsHidden, game.IsFavorite, game.PlaytimeSeconds, game.PlayCount,
                game.LastActivity, game.Added, game.Modified, game.ReleaseDate,
                game.UserScore, game.CriticScore, game.CommunityScore, game.InstallSize, game.RomsJson, game.LinksJson);
        }

        WriteGameSources(ids);
        WriteGameActions(ids);
        WriteGameTerms(ids, termIds);
        return ids;
    }

    private void WriteGameSources(Dictionary<string, long> gameIds)
    {
        using Statement clear = Prepare("DELETE FROM game_sources WHERE game_id = $1 AND origin = $2");
        using Statement insert = Prepare(
            "INSERT INTO game_sources (game_id, plugin_id, store_game_id, origin) VALUES ($1, $2, $3, $4) "
            + "ON CONFLICT DO NOTHING");

        foreach (PlayniteGame game in data.Library.Games)
        {
            long gameId = gameIds[game.LegacyGuid];
            clear.Run(gameId, Origin);
            insert.Run(gameId, game.PluginId, game.GameId, Origin);
        }
    }

    private void WriteGameActions(Dictionary<string, long> gameIds)
    {
        using Statement clear = Prepare("DELETE FROM game_actions WHERE game_id = $1 AND origin = $2");
        using Statement insert = Prepare(
            "INSERT INTO game_actions (game_id, origin, ordinal, name, type, path, arguments, working_dir, "
            + "is_play_action, raw_json) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)");

        foreach (PlayniteGame game in data.Library.Games)
        {
            long gameId = gameIds[game.LegacyGuid];
            clear.Run(gameId, Origin);
            for (int ordinal = 0; ordinal < game.Actions.Count; ordinal++)
            {
                JsonObject action = game.Actions[ordinal];
                insert.Run(
                    gameId,
                    Origin,
                    ordinal,
                    JsonFields.String(action, "Name"),
                    JsonFields.String(action, "Type"),
                    JsonFields.String(action, "Path"),
                    JsonFields.String(action, "Arguments"),
                    JsonFields.String(action, "WorkingDir"),
                    JsonFields.Boolean(action, "IsPlayAction"),
                    ToJson(action));
            }
        }
    }

    private void WriteGameTerms(
        Dictionary<string, long> gameIds,
        Dictionary<(string Database, string Guid), long> termIds)
    {
        using Statement clear = Prepare("DELETE FROM game_terms WHERE game_id = $1 AND origin = $2");
        using Statement insert = Prepare(
            "INSERT INTO game_terms (game_id, term_id, role, ordinal, origin) VALUES ($1, $2, $3, $4, $5) "
            + "ON CONFLICT DO NOTHING");

        foreach (PlayniteGame game in data.Library.Games)
        {
            long gameId = gameIds[game.LegacyGuid];
            clear.Run(gameId, Origin);
            for (int ordinal = 0; ordinal < game.Terms.Count; ordinal++)
            {
                TermReference term = game.Terms[ordinal];
                // References to deleted terms are listed by the reconciler.
                if (termIds.TryGetValue((term.Database, term.TermGuid), out long termId))
                {
                    insert.Run(gameId, termId, term.Role, ordinal, Origin);
                }
            }
        }
    }

    private void WriteCollections(Dictionary<string, long> gameIds)
    {
        using Statement upsert = PrepareUpsert(
            "collections", ["kind", "external_key"], ["name", "rules_json", "origin"], returnId: true);
        using Statement clear = Prepare("DELETE FROM collection_items WHERE collection_id = $1");
        using Statement insert = Prepare(
            "INSERT INTO collection_items (collection_id, ordinal, game_id, legacy_guid) VALUES ($1, $2, $3, $4)");

        foreach (SourceItem preset in data.Library.Databases[PlayniteDatabases.FilterPresets].Items)
        {
            upsert.RunForId("filter_preset", preset.Id, preset.Name, ToJson(preset.Raw), Origin);
        }

        foreach (GameList list in data.History.Lists)
        {
            long collectionId = upsert.RunForId(list.Kind, list.Key, list.Name, null, Origin);
            clear.Run(collectionId);
            for (int ordinal = 0; ordinal < list.GameGuids.Count; ordinal++)
            {
                string guid = list.GameGuids[ordinal];
                insert.Run(collectionId, ordinal, FindGame(gameIds, guid), guid);
            }
        }
    }

    private void WriteHistory(Dictionary<string, long> gameIds)
    {
        using Statement upsertSession = PrepareUpsert(
            "sessions", ["external_key"], ["game_id", "started_at", "duration_s", "origin"]);
        foreach (PlaySession session in data.History.Sessions)
        {
            upsertSession.Run(
                session.Key, gameIds[session.GameGuid], session.StartedAt, session.DurationSeconds, "gameactivity");
        }

        using Statement upsertAchievement = PrepareUpsert(
            "achievements",
            ["game_id", "provider", "achievement_key"],
            [
                "name", "description", "unlocked_icon", "locked_icon",
                "is_unlocked", "unlocked_at", "is_hidden", "rarity_percent",
            ]);
        foreach (Achievement item in data.History.Achievements)
        {
            upsertAchievement.Run(
                gameIds[item.GameGuid], "successstory", item.Key,
                item.Name, item.Description, item.UnlockedIcon, item.LockedIcon,
                item.IsUnlocked, item.UnlockedAt, item.IsHidden, item.RarityPercent);
        }

        using Statement upsertHltb = PrepareUpsert(
            "hltb", ["game_id"], ["hltb_id", "url", "main_story_s", "main_extra_s", "completionist_s"]);
        foreach (HltbEntry item in data.History.Hltb)
        {
            upsertHltb.Run(
                gameIds[item.GameGuid], item.HltbId, item.Url,
                item.MainStorySeconds, item.MainExtraSeconds, item.CompletionistSeconds);
        }
    }

    private void WriteMedia(Dictionary<string, long> gameIds)
    {
        using Statement clear = Prepare("DELETE FROM media WHERE owner_guid = $1 AND origin = $2");
        using Statement insert = Prepare(
            "INSERT INTO media (game_id, owner_guid, role, storage, location, byte_size, origin) "
            + "VALUES ($1, $2, $3, $4, $5, $6, $7) ON CONFLICT DO NOTHING");

        // Clearing each owner first keeps a changed cover from leaving its predecessor behind.
        foreach (string owner in data.Media.Records.Select(record => record.OwnerGuid).Union(gameIds.Keys))
        {
            clear.Run(owner, Origin);
        }

        foreach (MediaRecord record in data.Media.Records)
        {
            insert.Run(
                FindGame(gameIds, record.OwnerGuid), record.OwnerGuid, record.Role,
                record.Storage, record.Location, record.ByteSize, Origin);
        }
    }

    private static object? FindGame(Dictionary<string, long> gameIds, string guid)
    {
        return gameIds.TryGetValue(guid, out long id) ? id : null;
    }

    private static string ToJson(JsonNode node)
    {
        return node.ToJsonString(JsonFields.Compact);
    }

    private Statement Prepare(string sql)
    {
        return new Statement(connection, transaction, sql);
    }

    private Statement PrepareUpsert(string table, string[] keys, string[] columns, bool returnId = false, string? newId = null)
    {
        string[] all = [.. keys, .. columns];
        string parameters = string.Join(", ", Enumerable.Range(1, all.Length).Select(index => "$" + index));
        string updates = string.Join(", ", columns.Select(column => $"{column} = excluded.{column}"));
        string idColumn = newId is null ? "" : "id, ";
        string idValue = newId is null ? "" : newId + ", ";
        string sql = $"INSERT INTO {table} ({idColumn}{string.Join(", ", all)}) VALUES ({idValue}{parameters}) "
            + $"ON CONFLICT ({string.Join(", ", keys)}) DO UPDATE SET {updates}";
        return Prepare(returnId ? sql + " RETURNING id" : sql);
    }

    /// <summary>A reusable command whose parameters are $1, $2, … in call order.</summary>
    private sealed class Statement : IDisposable
    {
        private readonly SqliteCommand command;

        public Statement(SqliteConnection connection, SqliteTransaction? transaction, string sql)
        {
            command = connection.CreateCommand();
            command.Transaction = transaction;
            command.CommandText = sql;
        }

        public void Run(params object?[] values)
        {
            Bind(values);
            command.ExecuteNonQuery();
        }

        public long RunForId(params object?[] values)
        {
            Bind(values);
            return (long)command.ExecuteScalar()!;
        }

        public void Dispose()
        {
            command.Dispose();
        }

        private void Bind(object?[] values)
        {
            command.Parameters.Clear();
            for (int index = 0; index < values.Length; index++)
            {
                command.Parameters.AddWithValue("$" + (index + 1), values[index] ?? DBNull.Value);
            }
        }
    }
}
