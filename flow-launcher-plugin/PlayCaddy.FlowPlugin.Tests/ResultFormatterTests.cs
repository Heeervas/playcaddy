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
        Assert.Equal("★ Steam · Instalado · 42 h 30 min · HLTB 12 h / 24 h", row.Subtitle);
        var plain = Portal with { IsFavorite = false, IsInstalled = false, PrimarySource = " ", EffectivePlaytimeS = 2100 };
        Assert.Equal("No instalado · 35 min", Spanish.Format(plain with { HltbMainS = null, HltbExtraS = null }).Subtitle);
        Assert.Equal("No instalado · Sin jugar", Spanish.Format(plain with { EffectivePlaytimeS = 0, HltbMainS = 0, HltbExtraS = null }).Subtitle);
        Assert.EndsWith("HLTB — / 24 h", Spanish.Format(plain with { HltbMainS = null }).Subtitle);
        Assert.StartsWith("Not installed", new ResultFormatter(Texts.English, "").Format(plain).Subtitle);
    }

    [Theory]
    [InlineData(0, "0 min")]
    [InlineData(59, "0 min")]
    [InlineData(2100, "35 min")]
    [InlineData(3599, "59 min")]
    [InlineData(3600, "1 h")]
    [InlineData(153_000, "42 h 30 min")]
    [InlineData(43_199, "11 h 59 min")]
    [InlineData(4_500_000, "1250 h")]
    [InlineData(long.MaxValue, "2562047788015215 h 30 min")]
    public void Durations_are_whole_minutes_and_do_not_depend_on_the_culture(long seconds, string expected)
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
        var symlinkCover = temp.File("link.jpg");
        File.CreateSymbolicLink(symlinkCover, cover);
        Assert.Equal(cover, Spanish.Format(Portal with { CoverPath = cover }).IconPath);
        foreach (var path in new[]
        {
            "", @"a\cover.jpg", temp.File("missing.jpg"), symlinkCover,
            @"\\server\share\cover.jpg", @"\/server/share/cover.jpg", @"/\server\share\cover.jpg",
            @"\\.\NUL", "https://example.org/a.jpg",
        })
        {
            Assert.Equal("default.svg", Spanish.Format(Portal with { CoverPath = path }).IconPath);
        }
    }

    [Fact]
    public void Live_item_fields_and_favorite_state_are_never_overridden_by_stale_projection()
    {
        using var temp = new TempFolder();
        var oldCover = temp.Write("old.jpg", "");
        var newCover = temp.Write("new.jpg", "");
        var staleUnfav = Portal with { Name = "Portal Old", IsFavorite = false, CoverPath = oldCover };

        // Live item newly favorited with full Core subtitle (including HLTB) and updated cover:
        var liveFav = new LiveItem(7, "Portal", "★ Steam · Instalado · 2 h · HLTB 12 h / 24 h", newCover);
        var favRow = Spanish.Format(liveFav, staleUnfav);
        Assert.Equal("Portal", favRow.Title);
        Assert.Equal(liveFav.Subtitle, favRow.Subtitle);
        Assert.Equal(newCover, favRow.IconPath);
        Assert.Equal("Quitar de favoritos", favRow.Actions[3].Title);

        // Live item newly unfavorited without HLTB or icon: enriches HLTB & icon without inverting favorite!
        var staleFav = Portal with { IsFavorite = true, CoverPath = oldCover };
        var liveUnfav = new LiveItem(7, "Portal", "Steam · Instalado · Sin jugar", "");
        var unfavRow = Spanish.Format(liveUnfav, staleFav);
        Assert.Equal("Steam · Instalado · Sin jugar · HLTB 12 h / 24 h", unfavRow.Subtitle);
        Assert.Equal(oldCover, unfavRow.IconPath);
        Assert.Equal("Añadir a favoritos", unfavRow.Actions[3].Title);

        // Live item with unsafe UNC icon falls back to default icon (does not expose stale cover):
        var liveUnsafe = new LiveItem(7, "Portal", "★ Steam", @"\/server/share/evil.jpg");
        Assert.Equal("default.svg", Spanish.Format(liveUnsafe, staleFav).IconPath);
    }

    [Theory]
    [InlineData("", "es-ES", "Instalado")]
    [InlineData("", "de-DE", "Installed")]
    [InlineData("en", "es-ES", "Installed")]
    [InlineData("es", "en-US", "Instalado")]
    public void Language_follows_the_interface_unless_set(string setting, string culture, string expected) =>
        Assert.Equal(expected, Texts.For(setting, CultureInfo.GetCultureInfo(culture)).Installed);
}
