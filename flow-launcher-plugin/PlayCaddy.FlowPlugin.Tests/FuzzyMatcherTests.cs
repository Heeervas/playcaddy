using System.Diagnostics;

namespace PlayCaddy.FlowPlugin.Tests;

public class FuzzyMatcherTests
{
    private static IReadOnlyList<long> Search(string search, params GameEntry[] games) =>
        FuzzyMatcher.Search(games.Select(game => new IndexedGame(game)).ToArray(), QueryParser.Parse(search), 10)
            .Select(game => game.Id).ToList();

    [Fact]
    public void Kinds_of_match_rank_exact_prefix_word_inside_then_scattered()
    {
        string[] titles = ["Portal", "Portal 2", "The Portal", "Teleportal", "Pyramid of Tall Lions"];
        var scores = titles.Select(title => FuzzyMatcher.Score("portal", title)).ToArray();
        Assert.DoesNotContain(null, scores[..4]);
        Assert.Equal(scores[..4].OrderDescending(), scores[..4]);
        Assert.Null(FuzzyMatcher.Score("portal", "Sims"));
        Assert.InRange(FuzzyMatcher.Score("prtl", "Pyramid of Tall Lions") ?? 9999, int.MinValue, scores[3]!.Value);
        Assert.True(FuzzyMatcher.Score("prtl", "Portal") > FuzzyMatcher.Score("prtl", "Pyramid of Tall Lions"));
    }

    [Theory]
    [InlineData("pokemon", "Pokémon")]
    [InlineData("SEÑOR", "señor")]
    [InlineData("東京", "東京")]
    public void Case_and_accents_do_not_matter(string term, string title) =>
        Assert.Equal(FuzzyMatcher.Score(title, title), FuzzyMatcher.Score(term, title));

    [Fact]
    public void Every_term_must_match_the_title_or_the_sorting_title()
    {
        var witcher = Fixtures.Game(1, "The Witcher 3") with { SortingName = "Witcher 03" };
        Assert.Equal([1], Search("3 wit", witcher));
        Assert.Equal([1], Search("03", witcher));
        Assert.Empty(Search("witcher doom", witcher));
    }

    [Fact]
    public void Words_in_order_beat_the_same_words_scattered() =>
        Assert.Equal([2, 1], Search("dark souls", Fixtures.Game(1, "Souls of the Dark"), Fixtures.Game(2, "Dark Souls III")));

    [Fact]
    public void Ties_put_installed_then_favorite_then_recent_games_first()
    {
        var game = Fixtures.Game(1, "Doom") with { IsInstalled = false };
        Assert.Equal([4, 3, 5, 2, 1], Search("doom", game, game with { Id = 2, IsFavorite = true },
            game with { Id = 3, IsInstalled = true, LastActivity = "2026-02-01" },
            game with { Id = 4, IsInstalled = true, IsFavorite = true },
            game with { Id = 5, IsInstalled = true, LastActivity = "2026-01-01" }));
        // The boost only breaks ties: a better match still wins.
        Assert.Equal([1, 6], Search("doom", game, Fixtures.Game(6, "Doom Eternal") with { IsFavorite = true }));
    }

    [Fact]
    public void Filters_apply_with_and_without_text()
    {
        var installed = Fixtures.Game(1, "Portal");
        var favorite = Fixtures.Game(2, "Portal 2") with { IsInstalled = false, IsFavorite = true };
        var both = Fixtures.Game(3, "Portal 3") with { IsFavorite = true };
        Assert.Equal([3, 2], Search("!fav", installed, favorite, both));
        Assert.Equal([1, 3], Search("!installed portal", installed, favorite, both));
        Assert.Equal([3], Search("!fav !installed portal", installed, favorite, both));
    }

    [Fact]
    public void A_whole_library_answers_a_keystroke_quickly()
    {
        var games = Enumerable.Range(1, 5000).Select(id => new IndexedGame(Fixtures.Game(id, $"Some Long Game Title {id}"))).ToArray();
        FuzzyMatcher.Search(games, QueryParser.Parse("warm up"), 20);
        var watch = Stopwatch.StartNew();
        Assert.Equal(20, FuzzyMatcher.Search(games, QueryParser.Parse("long title 4"), 20).Count);
        Assert.InRange(watch.ElapsedMilliseconds, 0, 250);
    }
}
