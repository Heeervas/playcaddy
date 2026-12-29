using System.Text.Json;
using Microsoft.Data.Sqlite;
using Row = System.Collections.Generic.Dictionary<string, object?>;

namespace PlayCaddy.Mcp;

internal sealed partial class Library(SqliteConnection connection, SqliteTransaction snapshot)
{
    internal static SqliteConnection Open(string? directory)
    {
        if (string.IsNullOrWhiteSpace(directory) || !Directory.Exists(directory))
        {
            throw new ToolException("Profile missing. Set --data-dir or PLAYCADDY_DATA_DIR to the PlayCaddy profile directory.");
        }
        string root = Path.GetFullPath(directory);
        string file = Path.Combine(root, "playcaddy.sqlite");
        if (!File.Exists(file))
        {
            file = Path.Combine(root, "playcaddy.db");
        }
        if (!File.Exists(file))
        {
            throw new ToolException("Library missing. Select a profile containing playcaddy.sqlite or playcaddy.db with --data-dir or PLAYCADDY_DATA_DIR.");
        }
        var db = new SqliteConnection(new SqliteConnectionStringBuilder
        {
            DataSource = file,
            Mode = SqliteOpenMode.ReadOnly,
            Cache = SqliteCacheMode.Shared,
            Pooling = false,
            DefaultTimeout = 3
        }.ToString());
        try
        {
            db.Open();
            using var command = db.CreateCommand();
            command.CommandText = "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; PRAGMA user_version;";
            if (command.ExecuteScalar() is not (1L or 2L or 3L))
            {
                throw new ToolException("Expected PlayCaddy schema v1, v2 or v3. Open a compatible library with --data-dir.");
            }
            return db;
        }
        catch
        {
            db.Dispose();
            throw;
        }
    }

    // Only explicit projections reach the wire. All call arguments are bound values.
    private List<Row> Rows(string sql, params (string Name, object? Value)[] parameters)
    {
        using var command = connection.CreateCommand();
        command.Transaction = snapshot;
        command.CommandText = sql;
        foreach (var (name, value) in parameters)
        {
            command.Parameters.AddWithValue(name, value ?? DBNull.Value);
        }
        using var reader = command.ExecuteReader();
        var rows = new List<Row>();
        while (reader.Read())
        {
            var row = new Row();
            for (int i = 0; i < reader.FieldCount; i++)
            {
                string key = reader.GetName(i);
                row[key] = reader.GetValue(i) switch
                {
                    long n when key.StartsWith("is_", StringComparison.Ordinal) => n != 0,
                    long n => n,
                    double d when double.IsFinite(d) => d,
                    string text when key == "links_json" => text,
                    string text when !HasPrivateLocation(text) => text,
                    _ => null
                };
            }
            rows.Add(row);
        }
        return rows;
    }

    // Metadata can contain pasted file references even though no path column is selected.
    private static bool HasPrivateLocation(string text) =>
        text.Contains("file:/", StringComparison.OrdinalIgnoreCase) || text.Contains(@"\\") ||
        text.Contains(@":\") || text.StartsWith('/') || Path.IsPathFullyQualified(text);

    private readonly long schemaVersion = ReadSchemaVersion(connection, snapshot);

    private static long ReadSchemaVersion(SqliteConnection connection, SqliteTransaction snapshot)
    {
        using var command = connection.CreateCommand();
        command.Transaction = snapshot;
        command.CommandText = "PRAGMA user_version;";
        return command.ExecuteScalar() is long v ? v : 1L;
    }

    private string SessionActiveAnd => schemaVersion >= 2 ? " AND deleted_at IS NULL" : "";
    private string SessionSActiveAnd => schemaVersion >= 2 ? " AND s.deleted_at IS NULL" : "";
    private string SessionActiveWhere => schemaVersion >= 2 ? "deleted_at IS NULL AND " : "";
    private string AdjActiveWhere => schemaVersion >= 3 ? " WHERE deleted_at IS NULL" : "";

    // Imported history is already included in the baseline. Aggregate the two independent
    // children before joining so multiple adjustments never multiply native sessions.
    private string LibraryCte => $"""
        WITH library AS (
            SELECT g.id game_id, substr(g.name,1,256) name, g.is_installed, g.is_favorite, g.is_hidden,
                   g.critic_score, g.community_score, g.user_score, g.install_size,
                   substr(g.last_activity,1,64) last_activity, substr(g.release_date,1,64) release_date,
                   substr(g.added,1,64) added, h.main_story_s hltb_main_s, h.main_extra_s hltb_extra_s,
                   h.completionist_s hltb_completionist_s,
                   MAX(0,g.imported_playtime_s + COALESCE(s.seconds,0) + COALESCE(a.delta,0)) playtime_s,
                   (SELECT substr(MIN(plugin_id),1,128) FROM game_sources WHERE game_id=g.id) store
            FROM games g LEFT JOIN hltb h ON h.game_id=g.id
            LEFT JOIN (SELECT game_id,SUM(duration_s) seconds FROM sessions
                       WHERE origin='playcaddy'{SessionActiveAnd} GROUP BY game_id) s ON s.game_id=g.id
            LEFT JOIN (SELECT game_id,SUM(delta_s) delta FROM playtime_adjustments{AdjActiveWhere} GROUP BY game_id) a ON a.game_id=g.id
        )
        """;

    internal static readonly Dictionary<string, string> SortOrders = new()
    {
        ["name"] = "l.name COLLATE NOCASE", ["playtime"] = "l.playtime_s DESC",
        ["last_activity"] = "l.last_activity DESC", ["added"] = "l.added DESC",
        ["release_date"] = "l.release_date DESC", ["critic_score"] = "l.critic_score DESC",
        ["community_score"] = "l.community_score DESC", ["user_score"] = "l.user_score DESC"
    };

    internal object Search(JsonElement args)
    {
        string order = SortOrders[args.Text("sort_by") ?? "name"];
        var games = Rows($"""
            {LibraryCte}
            SELECT l.* FROM library l JOIN games g ON g.id=l.game_id
            WHERE ($hidden OR NOT l.is_hidden) AND (NOT $installed OR l.is_installed)
              AND (NOT $favorite OR l.is_favorite)
              AND ($query IS NULL OR instr(lower(g.name),lower($query)) OR instr(lower(g.sorting_name),lower($query)))
              AND ($store IS NULL OR EXISTS (SELECT 1 FROM game_sources WHERE game_id=g.id AND
                    plugin_id COLLATE NOCASE IN ($store,$store||'-library'))
                   OR EXISTS (SELECT 1 FROM game_terms gt JOIN terms t ON t.id=gt.term_id
                              WHERE gt.game_id=g.id AND gt.role='source' AND trim(t.name)=$store COLLATE NOCASE))
              AND ($genre IS NULL OR EXISTS (SELECT 1 FROM game_terms gt JOIN terms t ON t.id=gt.term_id
                    WHERE gt.game_id=g.id AND gt.role='genre' AND trim(t.name)=$genre COLLATE NOCASE))
              AND ($tag IS NULL OR EXISTS (SELECT 1 FROM game_terms gt JOIN terms t ON t.id=gt.term_id
                    WHERE gt.game_id=g.id AND gt.role='tag' AND trim(t.name)=$tag COLLATE NOCASE))
              AND ($status IS NULL OR EXISTS (SELECT 1 FROM game_terms gt JOIN terms t ON t.id=gt.term_id
                    WHERE gt.game_id=g.id AND gt.role='completion_status' AND trim(t.name)=$status COLLATE NOCASE))
            ORDER BY {order}, l.game_id LIMIT $limit
            """, ("$hidden", args.Flagged("include_hidden")), ("$installed", args.Flagged("installed_only")),
            ("$favorite", args.Flagged("favorite_only")), ("$query", args.Text("query")), ("$store", args.Text("store")),
            ("$genre", args.Text("genre")), ("$tag", args.Text("tag")), ("$status", args.Text("completion_status")),
            ("$limit", args.Limit(20, 100)));
        return new { games };
    }

    internal object PlayNext(JsonElement args)
    {
        var games = Rows($"""
            {LibraryCte}, leaders AS (
                SELECT game_id FROM library WHERE NOT is_hidden AND playtime_s>0
                ORDER BY playtime_s DESC,game_id LIMIT 10
            ), matches AS (
                SELECT candidate.game_id, COUNT(DISTINCT candidate.term_id) affinity
                FROM leaders JOIN game_terms liked ON liked.game_id=leaders.game_id
                JOIN game_terms candidate ON candidate.term_id=liked.term_id AND candidate.role=liked.role
                WHERE liked.role IN ('genre','tag') AND candidate.game_id<>liked.game_id GROUP BY candidate.game_id
            )
            SELECT l.*, COALESCE(m.affinity,0) affinity,
                   20*COALESCE(m.affinity,0) + (COALESCE(critic_score,0)+COALESCE(community_score,0))/2.0
                   + CASE WHEN hltb_main_s>0 THEN MAX(0,10-hltb_main_s/7200.0) ELSE 0 END score
            FROM library l LEFT JOIN matches m ON m.game_id=l.game_id
            WHERE NOT is_hidden AND playtime_s<1800 AND (NOT $installed OR is_installed)
            ORDER BY score DESC,l.game_id LIMIT $limit
            """, ("$installed", args.Flagged("installed_only")), ("$limit", args.Limit(10, 25)));
        return new { games };
    }
}
