using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;

namespace PlayCaddy.FlowPlugin;

public enum GameAction { Launch, OpenDetails, OpenFullscreen, ToggleFavorite }

/// <summary>Hands a URI to the operating system. Replaced in tests.</summary>
public interface IUriOpener
{
    void Open(string uri);
}

public sealed class ShellUriOpener : IUriOpener
{
    /// <summary>The URI is the whole document name: there is no command line, argument or verb.</summary>
    public void Open(string uri) => Process.Start(new ProcessStartInfo(uri) { UseShellExecute = true })?.Dispose();
}

/// <summary>
/// Builds and opens the only four links this plugin may use, with the reference rules of valid_id in
/// core/app/links.blood. Anything else is refused before it reaches the shell.
/// </summary>
public sealed class DeepLinkLauncher(IUriOpener opener)
{
    private const string Scheme = "playcaddy://";
    private const int MaxReference = 128;

    public static string Build(GameAction action, long gameId) =>
        gameId > 0
            ? Build(action, gameId.ToString(CultureInfo.InvariantCulture))
            : throw new ArgumentException("A game id is positive", nameof(gameId));

    public static string Build(GameAction action, string reference) =>
        IsReference(reference)
            ? $"{Scheme}{Verb(action)}/{reference}"
            : throw new ArgumentException("Not a game reference", nameof(reference));

    public static bool IsAllowed(string? uri)
    {
        if (uri is null || !uri.StartsWith(Scheme, StringComparison.Ordinal)) return false;
        var target = uri.AsSpan(Scheme.Length);
        var slash = target.IndexOf('/');
        return slash > 0
            && target[..slash] is "launch" or "details" or "fullscreen" or "favorite" or "toggle_favorite"
            && IsReference(target[(slash + 1)..]);
    }

    /// <returns>False if the link was refused or Windows has no handler for it.</returns>
    public bool TryOpen(string uri)
    {
        if (!IsAllowed(uri)) return false;
        try
        {
            opener.Open(uri);
            return true;
        }
        catch (Exception e) when (e is Win32Exception or InvalidOperationException or FileNotFoundException)
        {
            return false;
        }
    }

    private static string Verb(GameAction action) => action switch
    {
        GameAction.Launch => "launch",
        GameAction.OpenDetails => "details",
        GameAction.OpenFullscreen => "fullscreen",
        GameAction.ToggleFavorite => "favorite",
        _ => throw new ArgumentOutOfRangeException(nameof(action)),
    };

    private static bool IsReference(ReadOnlySpan<char> reference)
    {
        if (reference.IsEmpty || reference.Length > MaxReference || !char.IsAsciiLetterOrDigit(reference[0])) return false;
        foreach (var c in reference)
        {
            if (!char.IsAsciiLetterOrDigit(c) && c is not ('-' or '_')) return false;
        }
        return true;
    }
}
