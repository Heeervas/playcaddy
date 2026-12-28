using System.Globalization;

namespace PlayCaddy.FlowPlugin;

public sealed record RowAction(GameAction Action, string Title, string Uri);

/// <summary>What Flow Launcher shows for one game, without any Flow Launcher type.</summary>
/// <param name="Actions">Enter first, then the context menu in order.</param>
public sealed record ResultRow(string Title, string Subtitle, string IconPath, IReadOnlyList<RowAction> Actions);

public sealed class ResultFormatter(Texts texts, string defaultIcon)
{
    private const string Separator = " · ";

    public ResultRow Format(GameEntry game)
    {
        var details = new List<string>();
        if (game.PrimarySource.Trim() is { Length: > 0 } store) details.Add(store);
        details.Add(game.IsInstalled ? texts.Installed : texts.NotInstalled);
        details.Add(game.EffectivePlaytimeS > 0 ? Duration(game.EffectivePlaytimeS) : texts.NotPlayed);
        if (Hltb(game) is { } hltb) details.Add(hltb);
        var subtitle = (game.IsFavorite ? "★ " : "") + string.Join(Separator, details);
        return new ResultRow(game.Name, subtitle, Icon(game.CoverPath),
            Actions(game.Id, game.IsFavorite ? texts.RemoveFavorite : texts.AddFavorite));
    }

    /// <summary>
    /// Formats an authoritative live result from PlayCaddy. Optional missing metadata
    /// (such as HLTB or a missing icon) may be enriched from a matching projection row
    /// without clobbering live title, subtitle, icon or favorite state.
    /// </summary>
    public ResultRow Format(LiveItem item, GameEntry? projection = null)
    {
        var isFavorite = item.Subtitle.TrimStart().StartsWith('★');
        var subtitle = item.Subtitle;
        if (projection is not null && projection.Id == item.GameId
            && !subtitle.Contains("HLTB", StringComparison.OrdinalIgnoreCase)
            && Hltb(projection) is { } hltb)
        {
            subtitle = string.IsNullOrWhiteSpace(subtitle) ? hltb : $"{subtitle}{Separator}{hltb}";
        }

        var icon = !string.IsNullOrWhiteSpace(item.Icon)
            ? Icon(item.Icon)
            : projection is not null && projection.Id == item.GameId
                ? Icon(projection.CoverPath)
                : defaultIcon;

        return new(item.Title, subtitle, icon,
            Actions(item.GameId, isFavorite ? texts.RemoveFavorite : texts.AddFavorite));
    }

    /// <summary>As PlayCaddy writes it everywhere: "45 min", "12 h", "12 h 30 min".</summary>
    public static string Duration(long seconds)
    {
        var (hours, minutes) = (seconds / 3600, seconds % 3600 / 60);
        if (hours == 0) return string.Create(CultureInfo.InvariantCulture, $"{minutes} min");
        return minutes == 0
            ? string.Create(CultureInfo.InvariantCulture, $"{hours} h")
            : string.Create(CultureInfo.InvariantCulture, $"{hours} h {minutes} min");
    }

    private static string? Hltb(GameEntry game)
    {
        if (game.HltbMainS is not > 0 && game.HltbExtraS is not > 0) return null;
        return $"HLTB {Estimate(game.HltbMainS)} / {Estimate(game.HltbExtraS)}";
        static string Estimate(long? seconds) => seconds is > 0 and { } value ? Duration(value) : "—";
    }

    private RowAction[] Actions(long id, string favorite) =>
    [
        new(GameAction.Launch, texts.Launch, DeepLinkLauncher.Build(GameAction.Launch, id)),
        new(GameAction.OpenDetails, texts.OpenDetails, DeepLinkLauncher.Build(GameAction.OpenDetails, id)),
        new(GameAction.OpenFullscreen, texts.OpenFullscreen, DeepLinkLauncher.Build(GameAction.OpenFullscreen, id)),
        new(GameAction.ToggleFavorite, favorite, DeepLinkLauncher.Build(GameAction.ToggleFavorite, id)),
    ];

    /// <summary>Local regular covers only: a network path or link could stall keystrokes or leak credentials.</summary>
    private string Icon(string cover)
    {
        if (!LocalPath.IsLocal(cover)) return defaultIcon;
        try
        {
            var info = new FileInfo(cover);
            return info.Exists && (info.Attributes & (FileAttributes.ReparsePoint | FileAttributes.Directory | FileAttributes.Device)) == 0
                ? cover
                : defaultIcon;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return defaultIcon;
        }
    }
}
