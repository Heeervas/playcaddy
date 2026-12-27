namespace PlayCaddy.FlowPlugin;

/// <summary>Live results while PlayCaddy runs, otherwise the last projection.</summary>
public sealed class SearchService(IIpcClient? live, ProjectionStore projection, ResultFormatter formatter, int maxResults)
{
    private readonly int _limit = Math.Clamp(maxResults, 1, 100);

    public static SearchService Create(PluginSettings settings, Texts texts, string defaultIcon)
    {
        var pipe = string.IsNullOrWhiteSpace(settings.PipeName) ? NamedPipeTransport.DefaultPipeName : settings.PipeName.Trim();
        var timeout = TimeSpan.FromMilliseconds(Math.Clamp(settings.TimeoutMs, 10, 1000));
        return new SearchService(
            settings.LiveSearch ? new IpcClient(new NamedPipeTransport(pipe), timeout) : null,
            new ProjectionStore(settings.ResolveProjectionPath()),
            new ResultFormatter(texts, defaultIcon),
            settings.MaxResults);
    }

    public async Task<IReadOnlyList<ResultRow>> SearchAsync(string? search, CancellationToken cancellation)
    {
        var query = QueryParser.Parse(search);
        var items = live is null ? null : await live.SearchAsync(query, _limit, cancellation).ConfigureAwait(false);
        cancellation.ThrowIfCancellationRequested();
        var snapshot = projection.Load();
        if (items is null) return FuzzyMatcher.Search(snapshot.Games, query, _limit).Select(formatter.Format).ToList();
        // PlayCaddy decides which games match and in what order. Its reply has no separate playtime,
        // store or HLTB fields, so those come from the projection it publishes with every change.
        return items.Select(item => snapshot.Find(item.GameId) is { } game ? formatter.Format(game) : formatter.Format(item)).ToList();
    }
}
