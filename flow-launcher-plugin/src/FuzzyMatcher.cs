using System.Globalization;
using System.Text;

namespace PlayCaddy.FlowPlugin;

/// <summary>A game with its titles already folded, so a keystroke only compares characters.</summary>
public sealed class IndexedGame(GameEntry game)
{
    public GameEntry Game { get; } = game;
    internal string FoldedName { get; } = FuzzyMatcher.Fold(game.Name);
    internal string FoldedSortingName { get; } = FuzzyMatcher.Fold(game.SortingName);
}

public static class FuzzyMatcher
{
    private const int Exact = 4000, Prefix = 3000, WordStart = 2000, Inside = 1000, Subsequence = 500;

    /// <summary>Lower case without accents, so "pokemon" finds "Pokémon".</summary>
    public static string Fold(string text)
    {
        if (Ascii.IsValid(text)) return text.ToLowerInvariant();
        var folded = new StringBuilder(text.Length);
        foreach (var c in text.Normalize(NormalizationForm.FormD))
        {
            if (CharUnicodeInfo.GetUnicodeCategory(c) != UnicodeCategory.NonSpacingMark) folded.Append(c);
        }
        return folded.ToString().Normalize(NormalizationForm.FormC).ToLowerInvariant();
    }

    /// <summary>
    /// Exact title, then prefix, start of a word, inside a word and scattered letters. Within a kind,
    /// matches near the start and shorter titles win. Null means no match.
    /// </summary>
    public static int? Score(string term, string candidate) => ScoreFolded(Fold(term), Fold(candidate));

    private static int? ScoreFolded(string term, string candidate)
    {
        if (term.Length == 0) return 0;
        if (term.Length > candidate.Length) return null;
        var slack = Math.Min(candidate.Length - term.Length, 99);
        if (candidate.StartsWith(term, StringComparison.Ordinal)) return slack == 0 ? Exact : Prefix - slack;

        var inside = -1;
        for (var at = candidate.IndexOf(term, StringComparison.Ordinal); at >= 0;
             at = candidate.IndexOf(term, at + 1, StringComparison.Ordinal))
        {
            if (!char.IsLetterOrDigit(candidate[at - 1])) return WordStart - Math.Min(at, 99) - slack;
            if (inside < 0) inside = at;
        }
        if (inside >= 0) return Inside - Math.Min(inside, 99) - slack;
        return ScoreSubsequence(term, candidate);
    }

    private static int? ScoreSubsequence(string term, string candidate)
    {
        int next = 0, first = -1, last = -1;
        for (var i = 0; i < candidate.Length && next < term.Length; i++)
        {
            if (candidate[i] != term[next]) continue;
            if (first < 0) first = i;
            last = i;
            next++;
        }
        if (next < term.Length) return null;
        var gaps = last - first + 1 - term.Length;
        return Subsequence - Math.Min(gaps * 4, 400) - Math.Min(first, 99);
    }

    /// <summary>
    /// Filters and ranks. Every term must match the title or the sorting title. Equal scores put
    /// installed games first, then favorites, then the most recently played.
    /// </summary>
    public static IReadOnlyList<GameEntry> Search(IReadOnlyList<IndexedGame> games, FlowQuery query, int limit)
    {
        var phrase = Fold(query.Text);
        var terms = query.Terms.Select(Fold).ToArray();
        var hits = new List<(int Score, GameEntry Game)>();
        foreach (var indexed in games)
        {
            var game = indexed.Game;
            if ((query.FavoritesOnly && !game.IsFavorite) || (query.InstalledOnly && !game.IsInstalled)) continue;
            if (ScoreGame(indexed, phrase, terms) is { } score) hits.Add((score, game));
        }
        return hits
            .OrderByDescending(hit => hit.Score)
            .ThenByDescending(hit => hit.Game.IsInstalled)
            .ThenByDescending(hit => hit.Game.IsFavorite)
            .ThenByDescending(hit => hit.Game.LastActivity, StringComparer.Ordinal)
            .ThenBy(hit => hit.Game.Name, StringComparer.OrdinalIgnoreCase)
            .ThenBy(hit => hit.Game.Id)
            .Take(limit)
            .Select(hit => hit.Game)
            .ToList();
    }

    private static int? ScoreGame(IndexedGame game, string phrase, string[] terms)
    {
        var total = 0;
        foreach (var term in terms)
        {
            if (Best(game, term) is not { } score) return null;
            total += score;
        }
        // Words typed in order beat the same words scattered over a title.
        if (terms.Length > 1 && Best(game, phrase) is { } whole and > Subsequence) total += whole;
        return total;
    }

    private static int? Best(IndexedGame game, string term)
    {
        var name = ScoreFolded(term, game.FoldedName);
        var alias = ScoreFolded(term, game.FoldedSortingName);
        return name is null || alias > name ? alias : name;
    }
}
