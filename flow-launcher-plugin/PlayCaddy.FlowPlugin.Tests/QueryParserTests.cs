namespace PlayCaddy.FlowPlugin.Tests;

public class QueryParserTests
{
    [Theory]
    [InlineData("!fav !installed portal", true, true, "portal")]
    [InlineData("!fav", true, false, "")]
    [InlineData("witcher", false, false, "witcher")]
    [InlineData(" Portal\t!FAV  two !Installed ", true, true, "Portal two")]
    [InlineData("!favorite", false, false, "!favorite")]
    [InlineData("", false, false, "")]
    [InlineData(null, false, false, "")]
    public void Flags_combine_with_text_in_any_position(string? search, bool favorites, bool installed, string text)
    {
        var query = QueryParser.Parse(search);
        Assert.Equal((favorites, installed, text), (query.FavoritesOnly, query.InstalledOnly, query.Text));
    }

    [Theory]
    [InlineData("pc building simulator", "pc pc building simulator")]
    [InlineData("PC", "pc PC")]
    [InlineData("!installed two !fav words", "pc !fav !installed two words")]
    [InlineData("", "pc")]
    public void A_title_that_starts_with_pc_keeps_it_here_and_in_core(string search, string core)
    {
        Assert.Equal(core, QueryParser.Parse(search).ToCoreQuery());
        Assert.Equal(search.Replace("!fav ", "").Replace("!installed ", ""), QueryParser.Parse(search).Text);
    }
}
