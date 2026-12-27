using System.ComponentModel;

namespace PlayCaddy.FlowPlugin.Tests;

public class DeepLinkLauncherTests
{
    private sealed class Recorder(Exception? failure = null) : IUriOpener
    {
        public List<string> Opened { get; } = [];

        public void Open(string uri)
        {
            if (failure is not null) throw failure;
            Opened.Add(uri);
        }
    }

    [Theory]
    [InlineData(GameAction.Launch, "playcaddy://launch/42")]
    [InlineData(GameAction.OpenDetails, "playcaddy://details/42")]
    [InlineData(GameAction.OpenFullscreen, "playcaddy://fullscreen/42")]
    [InlineData(GameAction.ToggleFavorite, "playcaddy://favorite/42")]
    public void Builds_and_opens_the_four_typed_links(GameAction action, string expected)
    {
        var opener = new Recorder();
        Assert.Equal(expected, DeepLinkLauncher.Build(action, 42));
        Assert.True(new DeepLinkLauncher(opener).TryOpen(expected));
        Assert.Equal([expected], opener.Opened);
    }

    public static TheoryData<string> UnsafeReferences => new()
    {
        "", "../42", "42/other", "42?arg", "42#x", "%2e%2e", "42\r\n", "42\0", @"C:\games", "4 2", "42\"", "-42", "_1", "４２", "é",
        new string('1', 129),
    };

    [Theory]
    [MemberData(nameof(UnsafeReferences))]
    public void Unsafe_references_are_neither_built_nor_opened(string reference)
    {
        var opener = new Recorder();
        Assert.Throws<ArgumentException>(() => DeepLinkLauncher.Build(GameAction.Launch, reference));
        Assert.False(new DeepLinkLauncher(opener).TryOpen("playcaddy://launch/" + reference));
        Assert.Empty(opener.Opened);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("calc.exe")]
    [InlineData("https://launch/1")]
    [InlineData("file:///C:/Windows/notepad.exe")]
    [InlineData("PLAYCADDY://launch/1")]
    [InlineData(" playcaddy://launch/1")]
    [InlineData("playcaddy://launch")]
    [InlineData("playcaddy:///1")]
    [InlineData("playcaddy://run/1")]
    [InlineData("playcaddy://auth/steam?code=1")]
    public void Only_game_links_of_this_scheme_are_allowed(string? uri) => Assert.False(DeepLinkLauncher.IsAllowed(uri));

    [Fact]
    public void Accepts_core_guids_and_its_alias_for_favorite()
    {
        Assert.Equal("playcaddy://details/a-B_12", DeepLinkLauncher.Build(GameAction.OpenDetails, "a-B_12"));
        Assert.True(DeepLinkLauncher.IsAllowed("playcaddy://toggle_favorite/17"));
        Assert.Throws<ArgumentException>(() => DeepLinkLauncher.Build(GameAction.Launch, 0));
    }

    [Fact]
    public void A_missing_handler_is_reported_not_thrown() =>
        Assert.False(new DeepLinkLauncher(new Recorder(new Win32Exception(1155))).TryOpen("playcaddy://launch/1"));
}
