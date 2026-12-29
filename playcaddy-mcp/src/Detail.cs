using System.Text.Json;

namespace PlayCaddy.Mcp;

internal sealed partial class Library
{
    internal object Detail(long gameId)
    {
        (string, object?) id = ("$id", gameId);
        var game = Rows($"""
            {LibraryCte}
            SELECT l.*, substr(g.sorting_name,1,256) sorting_name, substr(g.description,1,8192) description,
                   substr(g.modified,1,64) modified, g.imported_play_count, substr(g.links_json,1,65536) links_json,
                   (SELECT COUNT(DISTINCT game_id) FROM duplicate_members WHERE game_id<>$id AND group_id IN
                        (SELECT group_id FROM duplicate_members WHERE game_id=$id)) duplicate_copies
            FROM library l JOIN games g ON g.id=l.game_id WHERE g.id=$id
            """, id).SingleOrDefault() ?? throw new ToolException("Game not found. Use playcaddy_search_games for an ID.");
        game.Remove("links_json", out var rawLinks);
        game["links"] = WebLinks(rawLinks as string);

        var terms = Rows("""
            SELECT gt.role,substr(trim(t.name),1,256) name FROM game_terms gt JOIN terms t ON t.id=gt.term_id
            WHERE gt.game_id=$id ORDER BY gt.ordinal,gt.term_id LIMIT 512
            """, id).ToLookup(row => row["role"] as string, row => row["name"]);
        game["genres"] = terms["genre"];
        game["platforms"] = terms["platform"];
        game["developers"] = terms["developer"];
        game["publishers"] = terms["publisher"];
        game["tags"] = terms["tag"];
        game["categories"] = terms["category"];
        game["series"] = terms["series"];
        game["features"] = terms["feature"];
        game["regions"] = terms["region"];
        game["sources"] = terms["source"];
        game["completion_status"] = terms["completion_status"].FirstOrDefault();
        game["media_roles"] = Rows("""
            SELECT DISTINCT substr(role,1,64) role FROM media WHERE game_id=$id AND location<>'' ORDER BY role LIMIT 32
            """, id).Select(row => row["role"]);
        game["recent_sessions"] = Rows($"""
            SELECT substr(started_at,1,64) started_at,duration_s FROM sessions WHERE game_id=$id{SessionActiveAnd} ORDER BY started_at DESC,id DESC LIMIT 10
            """, id);
        var achievements = Rows("""
            SELECT COUNT(*) total, COUNT(*) FILTER(WHERE is_unlocked) unlocked,
                   COUNT(*) FILTER(WHERE NOT is_unlocked) locked FROM achievements WHERE game_id=$id
            """, id).Single();
        achievements["items"] = Rows("""
            SELECT substr(name,1,256) name,substr(description,1,1024) description,is_unlocked,substr(unlocked_at,1,64) unlocked_at,rarity_percent
            FROM (SELECT name,description,is_unlocked,unlocked_at,rarity_percent,
                         ROW_NUMBER() OVER (PARTITION BY is_unlocked ORDER BY unlocked_at DESC,provider,achievement_key) rank
                  FROM achievements WHERE game_id=$id)
            WHERE rank<=25 ORDER BY is_unlocked DESC,rank LIMIT 50
            """, id);
        game["achievements"] = achievements;
        return game;
    }

    private static List<string> WebLinks(string? raw)
    {
        var links = new List<string>();
        if (string.IsNullOrEmpty(raw))
        {
            return links;
        }
        try
        {
            using var doc = JsonDocument.Parse(raw);
            if (doc.RootElement.ValueKind != JsonValueKind.Array)
            {
                return links;
            }
            foreach (var item in doc.RootElement.EnumerateArray())
            {
                string? address = item.Text("Url") ?? item.Text("url");
                if (address is { Length: <= 2048 } && Uri.TryCreate(address, UriKind.Absolute, out var uri)
                    && uri.Scheme is "https" or "http" && uri.UserInfo.Length == 0 && !uri.IsLoopback)
                {
                    // Discard query strings and fragments: imported URLs can include access tokens.
                    links.Add(uri.GetLeftPart(UriPartial.Path));
                    if (links.Count == 20)
                    {
                        break;
                    }
                }
            }
        }
        catch (JsonException)
        {
            // Legacy or truncated link metadata is optional. Never return the raw source.
        }
        return links;
    }

    internal object Recent(JsonElement args)
    {
        var achievements = Rows("""
            SELECT g.id game_id,substr(g.name,1,256) game_name,substr(a.name,1,256) name,
                   substr(a.description,1,1024) description,substr(a.unlocked_at,1,64) unlocked_at,a.rarity_percent
            FROM achievements a JOIN games g ON g.id=a.game_id
            WHERE a.is_unlocked=1 AND a.unlocked_at<>''
            ORDER BY a.unlocked_at DESC,g.id,a.provider,a.achievement_key LIMIT $limit
            """, ("$limit", args.Limit(10, 30)));
        return new { achievements };
    }
}
