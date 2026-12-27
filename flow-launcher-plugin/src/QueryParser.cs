namespace PlayCaddy.FlowPlugin;

public sealed record FlowQuery(bool FavoritesOnly, bool InstalledOnly, string Text)
{
    public IReadOnlyList<string> Terms { get; } = Text.Split(' ', StringSplitOptions.RemoveEmptyEntries);

    /// <summary>
    /// The same query for PlayCaddy's flow.search. Core drops one leading "pc", so it is always
    /// sent: otherwise a title that starts with "PC" would lose its first word.
    /// </summary>
    public string ToCoreQuery()
    {
        var parts = new List<string> { "pc" };
        if (FavoritesOnly) parts.Add(QueryParser.FavoriteFlag);
        if (InstalledOnly) parts.Add(QueryParser.InstalledFlag);
        parts.AddRange(Terms);
        return string.Join(' ', parts);
    }
}

public static class QueryParser
{
    public const string FavoriteFlag = "!fav";
    public const string InstalledFlag = "!installed";

    /// <param name="search">The text after the action keyword; Flow Launcher has already removed that.</param>
    public static FlowQuery Parse(string? search)
    {
        bool favorites = false, installed = false;
        var words = new List<string>();
        foreach (var word in (search ?? "").Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries))
        {
            if (word.Equals(FavoriteFlag, StringComparison.OrdinalIgnoreCase)) favorites = true;
            else if (word.Equals(InstalledFlag, StringComparison.OrdinalIgnoreCase)) installed = true;
            else words.Add(word);
        }
        return new FlowQuery(favorites, installed, string.Join(' ', words));
    }
}
