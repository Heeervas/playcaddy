using System.Diagnostics;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace PlayCaddy.Mcp.Tests;

public sealed class LibraryTests : IDisposable
{
    private readonly string root = Directory.CreateTempSubdirectory().FullName;
    private string Database => Path.Combine(root, "playcaddy.db");

    private const string Seed = """
        PRAGMA user_version=1;
        INSERT INTO games(id,name,is_installed,is_favorite,is_hidden,imported_playtime_s,install_size,critic_score,community_score,user_score)
        VALUES (1,'Orbit',1,1,0,5000,1024,92,85,76),(2,'Moon',1,0,0,50,256,80,90,NULL),
               (3,'Hidden',0,1,1,6000,0,100,100,100),(4,'Other',0,0,0,1800,0,50,80,NULL);
        WITH RECURSIVE batch(i) AS (VALUES(10) UNION ALL SELECT i+1 FROM batch WHERE i<119)
        INSERT INTO games(id,name) SELECT i,'Extra '||i FROM batch;
        UPDATE games SET sorting_name='Astral',description='file:///PRIVATE',notes='PRIVATE',roms_json='PRIVATE',install_directory='PRIVATE',
            links_json='[{"Url":"https://example.org/game?token=PRIVATE"},{"url":"file:///PRIVATE"},{"url":"https://PRIVATE@example.org/"}]' WHERE id=1;
        INSERT INTO game_fts(rowid,title,sort_title) SELECT id,name,sorting_name FROM games;
        INSERT INTO game_sources VALUES(1,'steam-library','PRIVATE','import'),(1,'z','2','import');
        INSERT INTO terms(id,kind,name) VALUES (1,'genre','Puzzle'),(2,'tag','Space'),(3,'completion_status','Completed'),
            (4,'platform','Console'),(5,'series','Saga'),(6,'company','Studio'),(7,'company','Press'),(8,'category','Best');
        INSERT INTO game_terms SELECT 1,id,CASE id WHEN 6 THEN 'developer' WHEN 7 THEN 'publisher' ELSE kind END,id,'import' FROM terms;
        INSERT INTO game_terms VALUES(2,1,'genre',1,'import'),(2,2,'tag',2,'import');
        INSERT INTO sessions(game_id,started_at,duration_s,origin) VALUES
            (1,'2024-01-02',4000,'history'),(1,'2025-01-01',120,'playcaddy'),(1,'2025-01-02',80,'playcaddy'),(2,'2025-02-01',20,'history');
        INSERT INTO playtime_adjustments(game_id,delta_s,created_at) VALUES (1,-200,'2025'),(1,100,'2025'),(2,-100,'2025');
        INSERT INTO hltb(game_id,main_story_s,main_extra_s,completionist_s) VALUES(1,500,700,900),(2,7200,9000,12000);
        INSERT INTO achievements(game_id,provider,achievement_key,name,description,is_unlocked,unlocked_at,rarity_percent,locked_icon)
            VALUES(1,'p','a','Landed','First step',1,'2025-02-01',12.5,'PRIVATE'),(1,'p','b','Locked','Later',0,NULL,5,'PRIVATE');
        WITH RECURSIVE batch(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM batch WHERE i<32)
        INSERT INTO achievements(game_id,provider,achievement_key,name,is_unlocked,unlocked_at)
            SELECT 2,'p',i,'Moon '||i,1,'2024-05-01' FROM batch;
        INSERT INTO media(game_id,owner_guid,role,storage,location,origin) VALUES(1,'x','cover','file','PRIVATE','import');
        INSERT INTO duplicate_groups VALUES(1,'group','2025');
        INSERT INTO duplicate_members VALUES(1,1,1),(1,3,0);
        INSERT INTO collections(id,kind,name,rules_json,origin) VALUES(1,'playlist','Planned','PRIVATE','import'),
            (2,'filter_preset','Preset','PRIVATE','import'),(3,'listicle','List','PRIVATE','import');
        INSERT INTO collection_items(collection_id,ordinal,game_id) VALUES(1,7,1),(1,2,2);
        INSERT INTO plugin_kv VALUES('private','auth_handle','"PRIVATE"','2025');
        INSERT INTO settings VALUES('dpapi','"PRIVATE"');
        """;

    public LibraryTests()
    {
        using var db = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = Database, Pooling = false }.ToString());
        db.Open();
        using var ddl = new StreamReader(typeof(LibraryTests).Assembly.GetManifestResourceStream("schema_v1.sql")!);
        using var command = db.CreateCommand();
        command.CommandText = ddl.ReadToEnd() + "\n" + Seed;
        command.ExecuteNonQuery();
    }

    public void Dispose() => Directory.Delete(root, true);

    private const string Handshake = """
        {"jsonrpc":"2.0","id":"start","method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}
        {"jsonrpc":"2.0","method":"notifications/initialized"}
        """;

    private static string Request(string name, object args) => JsonSerializer.Serialize(new
    {
        jsonrpc = "2.0", id = 42, method = "tools/call", @params = new { name = "playcaddy_" + name, arguments = args }
    });

    private static JsonElement[] Responses(string output)
    {
        Assert.DoesNotContain("PRIVATE", output);
        Assert.DoesNotContain("plugin_kv", output);
        Assert.DoesNotContain("auth_handle", output);
        return output.Split('\n', StringSplitOptions.RemoveEmptyEntries).Select(line => JsonSerializer.Deserialize<JsonElement>(line)).ToArray();
    }

    private JsonElement[] Exchange(params string[] lines)
    {
        using var input = new StringReader(Handshake + "\n" + string.Join("\n", lines) + "\n");
        using var output = new StringWriter();
        new Server(root).Run(input, output);
        var replies = Responses(output.ToString());
        Assert.Equal(lines.Length + 1, replies.Length);
        Assert.Equal("start", replies[0].GetProperty("id").GetString());
        return replies[1..];
    }

    private JsonElement Call(string tool, object args)
    {
        var reply = Exchange(Request(tool, args)).Single();
        Assert.Equal(42, reply.GetProperty("id").GetInt32());
        var result = reply.GetProperty("result");
        Assert.False(result.GetProperty("isError").GetBoolean(), result.ToString());
        var data = result.GetProperty("structuredContent");
        Assert.Equal(data.GetRawText(), result.GetProperty("content")[0].GetProperty("text").GetString());
        return data;
    }

    [Fact]
    public async Task Stdio_negotiates_discovers_queries_and_exits_on_eof()
    {
        File.Move(Database, Path.Combine(root, "playcaddy.sqlite"));
        var start = new ProcessStartInfo("dotnet")
        {
            UseShellExecute = false, RedirectStandardInput = true, RedirectStandardOutput = true,
            ArgumentList = { typeof(Server).Assembly.Location, "--data-dir", root }
        };
        start.Environment["PLAYCADDY_DATA_DIR"] = Path.Combine(root, "missing");
        using var process = Process.Start(start)!;
        try
        {
            var output = process.StandardOutput.ReadToEndAsync();
            await process.StandardInput.WriteLineAsync(Handshake);
            await process.StandardInput.WriteLineAsync("""{"jsonrpc":"2.0","method":"ping","id":0}""");
            await process.StandardInput.WriteLineAsync("""{"jsonrpc":"2.0","method":"tools/list","id":1}""");
            await process.StandardInput.WriteLineAsync(Request("search_games", new { limit = 1 }));
            process.StandardInput.Close();
            await process.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(15));
            Assert.Equal(0, process.ExitCode);
            var replies = Responses(await output);
            Assert.Equal(4, replies.Length);
            var init = replies[0].GetProperty("result");
            Assert.Equal("2025-11-25", init.GetProperty("protocolVersion").GetString());
            Assert.True(init.GetProperty("capabilities").TryGetProperty("tools", out _));
            Assert.Equal("{}", replies[1].GetProperty("result").GetRawText());
            var tools = replies[2].GetProperty("result").GetProperty("tools");
            Assert.Equal(7, tools.GetArrayLength());
            foreach (var tool in tools.EnumerateArray())
            {
                Assert.True(tool.GetProperty("annotations").GetProperty("readOnlyHint").GetBoolean());
                Assert.False(tool.GetProperty("inputSchema").GetProperty("additionalProperties").GetBoolean());
            }
            Assert.Single(replies[3].GetProperty("result").GetProperty("structuredContent").GetProperty("games").EnumerateArray());
        }
        finally
        {
            if (!process.HasExited)
            {
                process.Kill();
                await process.WaitForExitAsync();
            }
        }
    }

    [Fact]
    public void Search_composes_filters_projects_all_scores_and_clamps()
    {
        var result = Call("search_games", new { query = "ASTR", installed_only = true, favorite_only = true,
            store = "Steam", genre = "Puzzle", tag = "Space", completion_status = "Completed", sort_by = "playtime" });
        var game = Assert.Single(result.GetProperty("games").EnumerateArray());
        Assert.Equal("Orbit", game.GetProperty("name").GetString());
        Assert.Equal("steam-library", game.GetProperty("store").GetString());
        Assert.True(game.GetProperty("is_installed").GetBoolean());
        Assert.True(game.GetProperty("is_favorite").GetBoolean());
        Assert.Equal(5100, game.GetProperty("playtime_s").GetInt32());
        Assert.Equal(92, game.GetProperty("critic_score").GetInt32());
        Assert.Equal(85, game.GetProperty("community_score").GetInt32());
        Assert.Equal(76, game.GetProperty("user_score").GetInt32());
        Assert.Equal(500, game.GetProperty("hltb_main_s").GetInt32());
        Assert.Equal(700, game.GetProperty("hltb_extra_s").GetInt32());
        Assert.Equal(100, Call("search_games", new { limit = 101 }).GetProperty("games").GetArrayLength());
        Assert.Empty(Call("search_games", new { query = "Hidden" }).GetProperty("games").EnumerateArray());
        Assert.Single(Call("search_games", new { query = "Hidden", include_hidden = true }).GetProperty("games").EnumerateArray());
    }

    [Fact]
    public void Details_use_roles_not_paths_and_separate_counts_from_bounded_lists()
    {
        var game = Call("get_game", new { game_id = 1 });
        Assert.Equal("Studio", game.GetProperty("developers")[0].GetString());
        Assert.Equal("Completed", game.GetProperty("completion_status").GetString());
        Assert.Equal("cover", game.GetProperty("media_roles")[0].GetString());
        Assert.Equal("https://example.org/game", Assert.Single(game.GetProperty("links").EnumerateArray()).GetString());
        Assert.Equal(1, game.GetProperty("duplicate_copies").GetInt32());
        Assert.Equal(80, game.GetProperty("recent_sessions")[0].GetProperty("duration_s").GetInt32());
        Assert.False(game.GetProperty("achievements").GetProperty("items")[1].GetProperty("is_unlocked").GetBoolean());
        var summary = Call("get_game", new { game_id = 2 }).GetProperty("achievements");
        Assert.Equal(32, summary.GetProperty("unlocked").GetInt32());
        Assert.Equal(25, summary.GetProperty("items").GetArrayLength());
    }

    [Fact]
    public void Stats_and_wrapped_keep_history_out_of_lifetime_totals()
    {
        var stats = Call("library_stats", new { month_prefix = "2025-01" });
        Assert.Equal(113, stats.GetProperty("total_games").GetInt32());
        Assert.Equal(6900, stats.GetProperty("total_playtime_s").GetInt32());
        Assert.Equal(1280, stats.GetProperty("total_install_size_bytes").GetInt32());
        Assert.Equal(200, stats.GetProperty("monthly_playtime_s").GetInt32());
        Assert.Equal(33, stats.GetProperty("total_unlocked_achievements").GetInt32());
        Assert.Equal("Space", stats.GetProperty("top_tag").GetString());
        Assert.Equal("Orbit", stats.GetProperty("top_played")[0].GetProperty("name").GetString());
        Assert.Equal(1, Call("library_stats", new { include_hidden = true }).GetProperty("hidden_count").GetInt32());
        var wrapped = Call("wrapped_year", new { year = 2025 });
        Assert.Equal(2024, wrapped.GetProperty("available_years")[1].GetInt32());
        Assert.Equal(220, wrapped.GetProperty("total_playtime_s").GetInt32());
        Assert.Equal(3, wrapped.GetProperty("total_sessions").GetInt32());
        Assert.Equal(2, wrapped.GetProperty("games_played_count").GetInt32());
        Assert.Equal(200, wrapped.GetProperty("top_games")[0].GetProperty("playtime_s").GetInt32());
    }

    [Fact]
    public void Collections_keep_ordinal_and_include_empty_presets()
    {
        Assert.Equal(3, Call("list_collections", new { }).GetProperty("collections").GetArrayLength());
        var result = Call("list_collections", new { kind = "playlist", collection_name = "planned" });
        var list = Assert.Single(result.GetProperty("collections").EnumerateArray());
        Assert.Equal("Moon", list.GetProperty("games")[0].GetProperty("name").GetString());
    }

    [Fact]
    public void Recommendations_and_recent_unlocks_are_ranked_and_bounded()
    {
        var games = Call("play_next", new { limit = 500 }).GetProperty("games");
        Assert.Equal(25, games.GetArrayLength());
        Assert.Equal("Moon", games[0].GetProperty("name").GetString());
        Assert.Equal(2, games[0].GetProperty("affinity").GetInt32());
        Assert.Equal(134, games[0].GetProperty("score").GetDouble());
        Assert.Single(Call("play_next", new { installed_only = true }).GetProperty("games").EnumerateArray());
        var unlocks = Call("achievements_recent", new { limit = 99 }).GetProperty("achievements");
        Assert.Equal(30, unlocks.GetArrayLength());
        Assert.Equal("Landed", unlocks[0].GetProperty("name").GetString());
        Assert.Equal(12.5, unlocks[0].GetProperty("rarity_percent").GetDouble());
    }

    [Fact]
    public void Production_connection_refuses_writes_even_without_query_only()
    {
        using var db = Library.Open(root);
        var options = new SqliteConnectionStringBuilder(db.ConnectionString);
        Assert.Equal(SqliteOpenMode.ReadOnly, options.Mode);
        Assert.Equal(SqliteCacheMode.Shared, options.Cache);
        using var command = db.CreateCommand();
        command.CommandText = "PRAGMA query_only=OFF; DELETE FROM games WHERE id=1;";
        var error = Assert.Throws<SqliteException>(() => command.ExecuteNonQuery());
        Assert.Equal(8, error.SqliteErrorCode);
    }

    [Fact]
    public void Missing_database_returns_recovery_guidance_without_creating_a_file()
    {
        File.Delete(Database);
        var result = Exchange(Request("library_stats", new { })).Single().GetProperty("result");
        Assert.True(result.GetProperty("isError").GetBoolean());
        Assert.Contains("PLAYCADDY_DATA_DIR", result.ToString());
        Assert.DoesNotContain(root, result.ToString());
        Assert.Empty(Directory.GetFiles(root));
    }

    [Fact]
    public void Rejects_unknown_tools_and_unsafe_arguments_without_echoing_or_desynchronizing()
    {
        var replies = Exchange("{", new string('x', 65537), Request("plugin_kv", new { }),
            Request("search_games", new { sort_by = "name; SELECT * FROM plugin_kv" }),
            Request("get_game", new { game_id = 1, path = "PRIVATE" }), Request("library_stats", new { month_prefix = "2025-13" }),
            Request("search_games", new { query = "' OR 1=1 --" }));
        Assert.Equal(-32700, replies[0].GetProperty("error").GetProperty("code").GetInt32());
        Assert.Equal(-32600, replies[1].GetProperty("error").GetProperty("code").GetInt32());
        Assert.Equal(-32602, replies[2].GetProperty("error").GetProperty("code").GetInt32());
        Assert.All(replies[3..6], r => Assert.True(r.GetProperty("result").GetProperty("isError").GetBoolean()));
        Assert.Empty(replies[6].GetProperty("result").GetProperty("structuredContent").GetProperty("games").EnumerateArray());
    }

    [Fact]
    public void Accepts_schema_v2_and_v3_libraries_with_version_gated_tombstones_and_rejects_future_versions()
    {
        using (var rw = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = Database, Pooling = false }.ToString()))
        {
            rw.Open();
            using var cmd = rw.CreateCommand();
            cmd.CommandText = """
                ALTER TABLE sessions ADD COLUMN sync_id TEXT;
                ALTER TABLE sessions ADD COLUMN updated_at TEXT;
                ALTER TABLE sessions ADD COLUMN deleted_at TEXT;
                INSERT INTO sessions(game_id,started_at,duration_s,origin,deleted_at) VALUES (1,'2025-01-03',999,'playcaddy','2025-01-04');
                PRAGMA user_version = 2;
                """;
            cmd.ExecuteNonQuery();
        }
        var statsV2 = Call("library_stats", new { month_prefix = "2025-01" });
        Assert.True(statsV2.GetProperty("total_games").GetInt32() >= 4);
        // Soft-deleted v2 session (999s) must be excluded from lifetime and monthly playtime.
        Assert.Equal(6900, statsV2.GetProperty("total_playtime_s").GetInt32());
        Assert.Equal(200, statsV2.GetProperty("monthly_playtime_s").GetInt32());

        using (var rw = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = Database, Pooling = false }.ToString()))
        {
            rw.Open();
            using var cmd = rw.CreateCommand();
            cmd.CommandText = """
                ALTER TABLE playtime_adjustments ADD COLUMN sync_id TEXT;
                ALTER TABLE playtime_adjustments ADD COLUMN updated_at TEXT;
                ALTER TABLE playtime_adjustments ADD COLUMN deleted_at TEXT;
                INSERT INTO playtime_adjustments(game_id,delta_s,created_at,deleted_at) VALUES (1,5000,'2025','2025-01-05');
                PRAGMA user_version = 3;
                """;
            cmd.ExecuteNonQuery();
        }
        var statsV3 = Call("library_stats", new { month_prefix = "2025-01" });
        // Soft-deleted v3 playtime adjustment (+5000s) must be excluded from lifetime playtime.
        Assert.Equal(6900, statsV3.GetProperty("total_playtime_s").GetInt32());

        using (var rw = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = Database, Pooling = false }.ToString()))
        {
            rw.Open();
            using var cmd = rw.CreateCommand();
            cmd.CommandText = "PRAGMA user_version = 4;";
            cmd.ExecuteNonQuery();
        }
        var rejected = Exchange(Request("library_stats", new { })).Single().GetProperty("result");
        Assert.True(rejected.GetProperty("isError").GetBoolean());
    }
}
