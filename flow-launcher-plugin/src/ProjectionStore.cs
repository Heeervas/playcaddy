using System.Text.Json;

namespace PlayCaddy.FlowPlugin;

/// <summary>An immutable view of one flow.json.</summary>
public sealed class ProjectionSnapshot
{
    public static readonly ProjectionSnapshot Empty = new([], null);

    private readonly Dictionary<long, GameEntry> _byId;

    public ProjectionSnapshot(IReadOnlyList<GameEntry> games, string? generatedAt)
    {
        Games = games.Select(game => new IndexedGame(game)).ToArray();
        GeneratedAt = generatedAt;
        _byId = games.ToDictionary(game => game.Id);
    }

    public IReadOnlyList<IndexedGame> Games { get; }
    public string? GeneratedAt { get; }

    public GameEntry? Find(long id) => _byId.GetValueOrDefault(id);
}

/// <summary>
/// Reads the projection PlayCaddy publishes, never its database. The parsed file is reused until its
/// time or length changes, and an unreadable file leaves the last good snapshot in place.
/// </summary>
public sealed class ProjectionStore(string path)
{
    /// <summary>MAX_BYTES in core/ipc/projection.blood.</summary>
    public const int MaxBytes = 33_554_432;

    private static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower,
        MaxDepth = 16,
    };

    private readonly object _gate = new();
    private (DateTime Written, long Length)? _seen;
    private ProjectionSnapshot _snapshot = ProjectionSnapshot.Empty;

    public static string DefaultPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PlayCaddy", "flow.json");

    public string FilePath { get; } = path;

    public ProjectionSnapshot Load()
    {
        lock (_gate)
        {
            try
            {
                var file = new FileInfo(FilePath);
                if (!file.Exists || _seen == (file.LastWriteTimeUtc, file.Length)) return _snapshot;
                // Core opens this file without following links; do the same.
                if (file.Attributes.HasFlag(FileAttributes.ReparsePoint)) return _snapshot;
                Refresh();
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidDataException)
            {
                // Locked, vanished or malformed: keep answering from the last good snapshot.
            }
            return _snapshot;
        }
    }

    private void Refresh()
    {
        // FileShare.Delete lets PlayCaddy rename a new file over this one while it is being read.
        using var stream = new FileStream(FilePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        var length = stream.Length;
        // Stamp the opened file, not the path, which may already name a newer one. Recording it before
        // parsing means a malformed file is rejected once, not on every keystroke.
        var stamp = (File.GetLastWriteTimeUtc(stream.SafeFileHandle), length);
        if (length > MaxBytes)
        {
            _seen = stamp;
            throw new InvalidDataException("flow.json is too large");
        }
        var bytes = new byte[length];
        stream.ReadExactly(bytes);
        _seen = stamp;
        _snapshot = Parse(bytes);
    }

    /// <summary>Accepts what decode_projection accepts: version 1 and every row valid.</summary>
    /// <exception cref="InvalidDataException">The document is not a valid projection.</exception>
    public static ProjectionSnapshot Parse(ReadOnlySpan<byte> json)
    {
        if (json.Length > MaxBytes) throw new InvalidDataException("flow.json is too large");
        Document? document;
        try
        {
            document = JsonSerializer.Deserialize<Document>(json, Options);
        }
        catch (JsonException e)
        {
            throw new InvalidDataException("flow.json is malformed", e);
        }
        if (document?.Games is null) throw new InvalidDataException("flow.json has no games");
        if (document.Version != 1) throw new InvalidDataException($"Unsupported flow.json version {document.Version}");
        var ids = new HashSet<long>();
        foreach (var game in document.Games)
        {
            if (!IsValid(game) || !ids.Add(game!.Id)) throw new InvalidDataException("flow.json has an invalid game");
        }
        return new ProjectionSnapshot(document.Games!, document.GeneratedAt);
    }

    private static bool IsValid(GameEntry? game) =>
        game is { Id: > 0, EffectivePlaytimeS: >= 0, LegacyGuid: not null, SortingName: not null,
            PrimarySource: not null, LastActivity: not null, CoverPath: not null }
        && !string.IsNullOrWhiteSpace(game.Name)
        && game.HltbMainS is not < 0 && game.HltbExtraS is not < 0 && game.HltbCompletionistS is not < 0;

    private sealed record Document
    {
        public required long Version { get; init; }
        public required List<GameEntry>? Games { get; init; }

        /// <summary>Written by flow-exporter but not by Core itself.</summary>
        public string? GeneratedAt { get; init; }
    }
}
