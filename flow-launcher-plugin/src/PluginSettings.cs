namespace PlayCaddy.FlowPlugin;

/// <summary>Stored by Flow Launcher as JSON. Empty values mean the default.</summary>
public sealed class PluginSettings
{
    /// <summary>A local flow.json; environment variables are expanded.</summary>
    public string ProjectionPath { get; set; } = "";

    public bool LiveSearch { get; set; } = true;
    public string PipeName { get; set; } = "";
    public int TimeoutMs { get; set; } = 150;
    public int MaxResults { get; set; } = 20;

    /// <summary>"es", "en" or "" to follow the interface language.</summary>
    public string Language { get; set; } = "";

    /// <summary>The same rule as PlayCaddy's own setting: a network path is refused.</summary>
    public string ResolveProjectionPath()
    {
        var path = Environment.ExpandEnvironmentVariables((ProjectionPath ?? "").Trim());
        return LocalPath.IsLocal(path) ? path : ProjectionStore.DefaultPath;
    }
}
