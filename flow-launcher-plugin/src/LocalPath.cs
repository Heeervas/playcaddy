namespace PlayCaddy.FlowPlugin;

internal static class LocalPath
{
    public static bool IsLocal(string path) =>
        Path.IsPathFullyQualified(path) && !path.StartsWith(@"\\", StringComparison.Ordinal)
        && !path.StartsWith("//", StringComparison.Ordinal);
}
