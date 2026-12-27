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
        if (game.PrimarySource.Trim() is { Length: > 0 } store) details.Add($"[{store}]");
        details.Add(game.IsInstalled ? texts.Installed : texts.NotInstalled);
        details.Add(Duration(game.EffectivePlaytimeS));
        if (Hltb(game) is { } hltb) details.Add(hltb);
        var subtitle = (game.IsFavorite ? "★ " : "") + string.Join(Separator, details);
        return new ResultRow(game.Name, subtitle, Icon(game.CoverPath),
            Actions(game.Id, game.IsFavorite ? texts.RemoveFavorite : texts.AddFavorite));
    }

    /// <summary>A live result that is not in the projection yet, shown as PlayCaddy describes it.</summary>
    public ResultRow Format(LiveItem item) => new(item.Title, item.Subtitle, Icon(item.Icon),
        Actions(item.GameId, item.Subtitle.StartsWith('★') ? texts.RemoveFavorite : texts.AddFavorite));

    /// <summary>Minutes below an hour, otherwise hours with at most one decimal: 35m, 12h, 42.5h.</summary>
    public static string Duration(long seconds) => seconds < 3600
        ? $"{seconds / 60}m"
        : Math.Round(seconds / 3600m, 1, MidpointRounding.AwayFromZero).ToString("0.#", CultureInfo.InvariantCulture) + "h";

    private static string? Hltb(GameEntry game)
    {
        if (game.HltbMainS is null && game.HltbExtraS is null) return null;
        return $"HLTB {Estimate(game.HltbMainS)} / {Estimate(game.HltbExtraS)}";
        static string Estimate(long? seconds) => seconds is { } value ? Duration(value) : "—";
    }

    private RowAction[] Actions(long id, string favorite) =>
    [
        new(GameAction.Launch, texts.Launch, DeepLinkLauncher.Build(GameAction.Launch, id)),
        new(GameAction.OpenDetails, texts.OpenDetails, DeepLinkLauncher.Build(GameAction.OpenDetails, id)),
        new(GameAction.OpenFullscreen, texts.OpenFullscreen, DeepLinkLauncher.Build(GameAction.OpenFullscreen, id)),
        new(GameAction.ToggleFavorite, favorite, DeepLinkLauncher.Build(GameAction.ToggleFavorite, id)),
    ];

    /// <summary>Local covers only: a network path could stall every keystroke or leak credentials.</summary>
    private string Icon(string cover) =>
        LocalPath.IsLocal(cover) && File.Exists(cover) ? cover : defaultIcon;
}
