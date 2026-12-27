using System.Globalization;
using System.IO;
using Flow.Launcher.Plugin;

namespace PlayCaddy.FlowPlugin.Flow;

/// <summary>The Flow Launcher entry point. It only translates; every decision is made in the core.</summary>
public sealed class Main : IAsyncPlugin, IContextMenu
{
    /// <summary>Wide enough that Flow Launcher's own usage bonus rarely reorders the ranking.</summary>
    private const int ScoreStep = 100;

    private readonly DeepLinkLauncher _links = new(new ShellUriOpener());
    private PluginInitContext? _context;
    private SearchService? _search;
    private Texts _texts = Texts.English;
    private string _icon = "";

    public Task InitAsync(PluginInitContext context)
    {
        _context = context;
        var settings = context.API.LoadSettingJsonStorage<PluginSettings>();
        _texts = Texts.For(settings.Language, CultureInfo.CurrentUICulture);
        _icon = Path.Combine(context.CurrentPluginMetadata.PluginDirectory, context.CurrentPluginMetadata.IcoPath);
        _search = SearchService.Create(settings, _texts, _icon);
        return Task.CompletedTask;
    }

    public async Task<List<Result>> QueryAsync(Query query, CancellationToken token)
    {
        if (_search is null) return [];
        var rows = await _search.SearchAsync(query.Search, token).ConfigureAwait(false);
        return rows.Count > 0 ? ToResults(rows, Open) : [NoResults(_texts, _icon)];
    }

    public List<Result> LoadContextMenus(Result selectedResult) =>
        selectedResult.ContextData is ResultRow row ? ToContextMenu(row, Open) : [];

    internal static List<Result> ToResults(IReadOnlyList<ResultRow> rows, Func<string, bool> open) =>
        rows.Select((row, index) => new Result
        {
            Title = row.Title,
            SubTitle = row.Subtitle,
            IcoPath = row.IconPath,
            Score = (rows.Count - index) * ScoreStep,
            ContextData = row,
            Action = _ => open(row.Actions[0].Uri),
        }).ToList();

    internal static List<Result> ToContextMenu(ResultRow row, Func<string, bool> open) =>
        row.Actions.Skip(1).Select((action, index) => new Result
        {
            Title = action.Title,
            SubTitle = row.Title,
            IcoPath = row.IconPath,
            Score = (row.Actions.Count - index) * ScoreStep,
            Action = _ => open(action.Uri),
        }).ToList();

    internal static Result NoResults(Texts texts, string icon) => new()
    {
        Title = texts.NoResults,
        SubTitle = texts.NoResultsHint,
        IcoPath = icon,
        Action = _ => false,
    };

    /// <returns>True hides Flow Launcher; on failure it stays open with a notification.</returns>
    private bool Open(string uri)
    {
        if (_links.TryOpen(uri)) return true;
        _context?.API.ShowMsg("PlayCaddy", _texts.OpenFailed, _icon);
        return false;
    }
}
