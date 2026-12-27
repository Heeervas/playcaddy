using System.Collections.Frozen;

namespace PlayCaddy.FlowPlugin;

internal static class LocalPath
{
    private static readonly FrozenSet<string> ReservedNames = FrozenSet.ToFrozenSet(
        ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"],
        StringComparer.OrdinalIgnoreCase);

    public static bool IsLocal(string? path) => IsLocal(path, OperatingSystem.IsWindows());

    public static bool IsLocalProjection(string? path) => IsLocalProjection(path, OperatingSystem.IsWindows());

    internal static bool IsLocalProjection(string? path, bool windowsRules)
    {
        if (!IsLocal(path, windowsRules)) return false;
        var normalized = path!.Replace('/', '\\');
        if (normalized[^1] is '.' or ' ') return false;
        return Path.GetExtension(normalized).Equals(".json", StringComparison.OrdinalIgnoreCase);
    }

    internal static bool IsLocal(string? path, bool windowsRules)
    {
        if (string.IsNullOrWhiteSpace(path)) return false;
        foreach (var ch in path)
        {
            if (ch < 0x20) return false;
        }

        // Normalize '/' and '\' before all checks so mixed-separator UNC/device paths
        // (such as \/server/share, /\server\share, //./, \/?\) always start with \\.
        var normalized = path.Replace('/', '\\');
        if (normalized.StartsWith(@"\\", StringComparison.Ordinal)) return false;
        if (normalized.EndsWith('\\')) return false;

        ReadOnlySpan<char> remainder;
        if (windowsRules)
        {
            // Enforce strict drive-rooted local path (e.g. C:\...) on Windows.
            if (normalized.Length < 4 || !char.IsAsciiLetter(normalized[0]) || normalized[1] != ':' || normalized[2] != '\\')
                return false;
            remainder = normalized.AsSpan(3);
            // Reject NTFS alternate data streams (any ':' after drive letter) and wildcards.
            if (remainder.IndexOfAny(":*?\"<>|") >= 0) return false;
        }
        else
        {
            if (!Path.IsPathFullyQualified(path) || !path.StartsWith('/')) return false;
            remainder = normalized.AsSpan(1);
            if (remainder.IndexOf(':') >= 0) return false;
        }

        while (!remainder.IsEmpty)
        {
            var sep = remainder.IndexOf('\\');
            var segment = sep >= 0 ? remainder[..sep] : remainder;
            remainder = sep >= 0 ? remainder[(sep + 1)..] : ReadOnlySpan<char>.Empty;

            if (segment.IsEmpty || segment is "." or "..") return false;
            if (windowsRules && (segment[^1] is '.' or ' ')) return false;
            if (IsReservedWindowsDevice(segment)) return false;
        }

        return true;
    }

    private static bool IsReservedWindowsDevice(ReadOnlySpan<char> segment)
    {
        var trimmed = segment.TrimEnd(" .");
        if (trimmed.IsEmpty) return false;
        var dot = trimmed.IndexOf('.');
        var stem = (dot >= 0 ? trimmed[..dot] : trimmed).TrimEnd(' ');
        if (stem.Length is < 3 or > 7) return false;

        if (stem.Length == 4)
        {
            var prefix = stem[..3];
            if (prefix.Equals("COM", StringComparison.OrdinalIgnoreCase)
                || prefix.Equals("LPT", StringComparison.OrdinalIgnoreCase))
            {
                var digit = stem[3];
                if (digit is (>= '1' and <= '9') or '\u00B9' or '\u00B2' or '\u00B3')
                    return true;
            }
        }

        return ReservedNames.Contains(stem.ToString());
    }
}
