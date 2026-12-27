using System.Globalization;

namespace PlayCaddy.FlowPlugin.Tests;

public class ResultFormatterTests
{
    private static readonly ResultFormatter Spanish = new(Texts.Spanish, "default.svg");

    private static readonly GameEntry Portal = Fixtures.Game(7, "Portal") with
    {
        IsFavorite = true, EffectivePlaytimeS = 153_000, HltbMainS = 43_200, HltbExtraS = 86_400,
    };

    [Fact]
    public void A_row_shows_star_store_status_playtime_and_hltb()
    {
        var row = Spanish.Format(Portal);
        Assert.Equal("Portal", row.Title);
        Assert.Equal("★ [Steam] · Instalado · 42.5h · HLTB 12h / 24h", row.Subtitle);
        var plain = Portal with { IsFavorite = false, IsInstalled = false, PrimarySource = " ", EffectivePlaytimeS = 2100 };
        Assert.Equal("No instalado · 35m", Spanish.Format(plain with { HltbMainS = null, HltbExtraS = null }).Subtitle);
        Assert.EndsWith("HLTB — / 24h", Spanish.Format(plain with { HltbMainS = null }).Subtitle);
        Assert.StartsWith("Not installed", new ResultFormatter(Texts.English, "").Format(plain).Subtitle);
    }

    [Theory]
    [InlineData(0, "0m")]
    [InlineData(59, "0m")]
    [InlineData(2100, "35m")]
    [InlineData(3599, "59m")]
    [InlineData(3600, "1h")]
    [InlineData(153_000, "42.5h")]
    [InlineData(43_199, "12h")]
    [InlineData(4_500_000, "1250h")]
    [InlineData(long.MaxValue, "2562047788015215.5h")]
    public void Durations_are_short_and_do_not_depend_on_the_culture(long seconds, string expected)
    {
        var previous = CultureInfo.CurrentCulture;
        try
        {
            CultureInfo.CurrentCulture = CultureInfo.GetCultureInfo("es-ES");
            Assert.Equal(expected, ResultFormatter.Duration(seconds));
        }
        finally
        {
            CultureInfo.CurrentCulture = previous;
        }
    }

    [Fact]
    public void Enter_launches_and_the_menu_has_the_other_three_actions()
    {
        Assert.Equal(
        [
            new RowAction(GameAction.Launch, "Jugar", "playcaddy://launch/7"),
            new RowAction(GameAction.OpenDetails, "Abrir detalles en Escritorio", "playcaddy://details/7"),
            new RowAction(GameAction.OpenFullscreen, "Abrir en pantalla completa", "playcaddy://fullscreen/7"),
            new RowAction(GameAction.ToggleFavorite, "Quitar de favoritos", "playcaddy://favorite/7"),
        ], Spanish.Format(Portal).Actions);
        Assert.Equal("Añadir a favoritos", Spanish.Format(Portal with { IsFavorite = false }).Actions[3].Title);
        Assert.Equal("Quitar de favoritos", Spanish.Format(new LiveItem(7, "Portal", "★ Steam", "")).Actions[3].Title);
    }

    [Fact]
    public void Only_an_existing_local_cover_replaces_the_default_icon()
    {
        using var temp = new TempFolder();
        var cover = temp.Write("cover.jpg", "");
        Assert.Equal(cover, Spanish.Format(Portal with { CoverPath = cover }).IconPath);
        foreach (var path in new[] { "", @"a\cover.jpg", temp.File("missing.jpg"), @"\\server\share\cover.jpg", "https://example.org/a.jpg" })
        {
            Assert.Equal("default.svg", Spanish.Format(Portal with { CoverPath = path }).IconPath);
        }
    }

    [Theory]
    [InlineData("", "es-ES", "Instalado")]
    [InlineData("", "de-DE", "Installed")]
    [InlineData("en", "es-ES", "Installed")]
    [InlineData("es", "en-US", "Instalado")]
    public void Language_follows_the_interface_unless_set(string setting, string culture, string expected) =>
        Assert.Equal(expected, Texts.For(setting, CultureInfo.GetCultureInfo(culture)).Installed);
}
