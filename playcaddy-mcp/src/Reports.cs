using System.Globalization;
using System.Text.Json;

namespace PlayCaddy.Mcp;

internal sealed partial class Library
{
    internal object Stats(JsonElement args)
    {
        (string, object?) hidden = ("$hidden", args.Flagged("include_hidden"));
        string month = args.Text("month_prefix") ?? DateTime.UtcNow.ToString("yyyy-MM", CultureInfo.InvariantCulture);
        string scoped = LibraryCte + ", scope AS (SELECT * FROM library WHERE $hidden OR NOT is_hidden)";
        var stats = Rows($"""
            {scoped}
            SELECT COUNT(*) total_games, COUNT(*) FILTER(WHERE is_installed) installed_count,
                   COUNT(*) FILTER(WHERE is_hidden) hidden_count, COUNT(*) FILTER(WHERE is_favorite) favorite_count,
                   COALESCE(SUM(playtime_s),0) total_playtime_s, COALESCE(AVG(playtime_s),0) avg_playtime_s,
                   COALESCE(SUM(install_size),0) total_install_size_bytes FROM scope
            """, hidden).Single();
        stats["month_prefix"] = month;
        var activity = Rows($"""
            SELECT COALESCE(SUM(s.duration_s),0) monthly_playtime_s, COUNT(DISTINCT s.game_id) played_this_month_count
            FROM sessions s JOIN games g ON g.id=s.game_id WHERE ($hidden OR NOT g.is_hidden){SessionSActiveAnd} AND substr(s.started_at,1,7)=$month
            """, hidden, ("$month", month)).Single();
        var achievements = Rows("""
            SELECT COUNT(*) total_achievements, COUNT(*) FILTER(WHERE a.is_unlocked) total_unlocked_achievements
            FROM achievements a JOIN games g ON g.id=a.game_id WHERE $hidden OR NOT g.is_hidden
            """, hidden).Single();
        foreach (var pair in activity.Concat(achievements))
        {
            stats.Add(pair.Key, pair.Value);
        }
        stats["completion_breakdown"] = Rows($"""
            {scoped}
            SELECT COALESCE((SELECT substr(trim(t.name),1,256) FROM game_terms gt JOIN terms t ON t.id=gt.term_id
                             WHERE gt.game_id=s.game_id AND gt.role='completion_status'
                             ORDER BY gt.ordinal,gt.term_id LIMIT 1),'Unspecified') label,
                   COUNT(*) count, SUM(playtime_s) playtime_s
            FROM scope s GROUP BY label ORDER BY count DESC,label LIMIT 100
            """, hidden);
        stats["store_breakdown"] = Rows($"""
            {scoped}
            SELECT COALESCE(store,'Playnite') label,COUNT(*) count,SUM(playtime_s) playtime_s
            FROM scope GROUP BY label ORDER BY count DESC,label LIMIT 100
            """, hidden);
        stats["top_played"] = Rows($"""
            {scoped}
            SELECT game_id,name,playtime_s FROM scope WHERE playtime_s>0 ORDER BY playtime_s DESC,game_id LIMIT 15
            """, hidden);
        foreach (string role in new[] { "platform", "series", "tag" })
        {
            var top = Rows("""
                SELECT substr(t.name,1,256) name FROM game_terms gt JOIN games g ON g.id=gt.game_id
                JOIN terms t ON t.id=gt.term_id WHERE gt.role=$role AND ($hidden OR NOT g.is_hidden)
                GROUP BY t.name ORDER BY COUNT(DISTINCT g.id) DESC,t.name LIMIT 1
                """, hidden, ("$role", role));
            stats["top_" + role] = top.FirstOrDefault()?["name"];
        }
        return stats;
    }

    internal object Wrapped(int year)
    {
        (string, object?) selected = ("$year", year);
        var result = Rows($"""
            SELECT COALESCE(SUM(duration_s),0) total_playtime_s, COUNT(*) total_sessions,
                   COUNT(DISTINCT game_id) games_played_count FROM sessions WHERE {SessionActiveWhere}substr(started_at,1,5)=printf('%04d-',$year)
            """, selected).Single();
        result["year"] = year;
        result["available_years"] = Rows($"""
            SELECT DISTINCT CAST(substr(started_at,1,4) AS INTEGER) year FROM sessions
            WHERE {SessionActiveWhere}started_at GLOB '[0-9][0-9][0-9][0-9]-*' ORDER BY year DESC LIMIT 100
            """).Select(row => row["year"]);
        result["top_games"] = Rows($"""
            SELECT s.game_id,substr(g.name,1,256) name,SUM(s.duration_s) playtime_s,COUNT(*) sessions
            FROM sessions s JOIN games g ON s.game_id=g.id WHERE substr(s.started_at,1,5)=printf('%04d-',$year){SessionSActiveAnd}
            GROUP BY s.game_id ORDER BY playtime_s DESC,s.game_id LIMIT 9
            """, selected);
        return result;
    }

    internal object Collections(JsonElement args)
    {
        var collections = Rows("""
            SELECT c.id collection_id,substr(c.name,1,256) name,substr(c.kind,1,64) kind,
                   (SELECT COUNT(*) FROM collection_items WHERE collection_id=c.id AND game_id IS NOT NULL) game_count
            FROM collections c WHERE ($kind IS NULL OR c.kind=$kind COLLATE NOCASE)
              AND ($name IS NULL OR c.name=$name COLLATE NOCASE)
            ORDER BY c.name COLLATE NOCASE,c.id LIMIT 50
            """, ("$kind", args.Text("kind")), ("$name", args.Text("collection_name")));
        int remaining = 500;
        foreach (var collection in collections)
        {
            var games = Rows("""
                SELECT ci.ordinal,ci.game_id,substr(g.name,1,256) name FROM collection_items ci
                JOIN games g ON g.id=ci.game_id WHERE ci.collection_id=$id ORDER BY ci.ordinal LIMIT $limit
                """, ("$id", collection["collection_id"]), ("$limit", Math.Min(100, remaining)));
            collection["games"] = games;
            remaining -= games.Count;
        }
        return new { collections };
    }
}
