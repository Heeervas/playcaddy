using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.Win32.SafeHandles;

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

    private const uint GenericRead = 0x8000_0000;
    private const uint FileShareAll = 0x0000_0007; // Read | Write | Delete
    private const uint OpenExisting = 3;
    private const uint FileFlagOpenReparsePoint = 0x0020_0000;
    private const uint FileFlagSequentialScan = 0x0800_0000;
    private const uint FileTypeDisk = 1;
    private const int LinuxOCloexec = 0x80000;
    private const int LinuxONonblock = 0x800;
    private const int LinuxEloop = 40;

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
            if (!LocalPath.IsLocalProjection(FilePath)) return _snapshot;
            try
            {
                var file = new FileInfo(FilePath);
                if (!file.Exists) return _snapshot;
                if (file.Attributes.HasFlag(FileAttributes.ReparsePoint)) return _snapshot;
                if (_seen == (file.LastWriteTimeUtc, file.Length)) return _snapshot;
                Refresh();
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidDataException)
            {
                // Locked, vanished, linked or malformed: keep answering from the last good snapshot.
            }
            return _snapshot;
        }
    }

    private void Refresh()
    {
        // Open without following reparse points / symlinks and validate the opened handle itself
        // to eliminate TOCTOU races between attribute inspection and reading.
        using var handle = OpenNoFollow(FilePath);
        ValidateOpenedHandle(handle);
        using var stream = new FileStream(handle, FileAccess.Read);
        var length = stream.Length;
        // Stamp the opened handle, not the path, which may already name a newer file. Recording it
        // before parsing means a malformed file is rejected once, not on every keystroke.
        var stamp = (File.GetLastWriteTimeUtc(handle), length);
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

    private static SafeFileHandle OpenNoFollow(string path)
    {
        if (OperatingSystem.IsWindows())
        {
            // FileShareAll (Read|Write|Delete) lets PlayCaddy atomically rename a new file over this one
            // while it is being read. FILE_FLAG_OPEN_REPARSE_POINT opens a link itself rather than following it.
            var handle = CreateFileW(
                path,
                GenericRead,
                FileShareAll,
                0,
                OpenExisting,
                FileFlagOpenReparsePoint | FileFlagSequentialScan,
                0);
            if (handle.IsInvalid)
            {
                var error = Marshal.GetLastWin32Error();
                handle.Dispose();
                throw new IOException($"Could not open projection (Win32 error {error})");
            }
            return handle;
        }

        if (OperatingSystem.IsLinux())
        {
            var oNoFollow = RuntimeInformation.ProcessArchitecture == Architecture.Arm64 ? 0x10000 : 0x20000;
            var fd = LinuxOpen(path, oNoFollow | LinuxOCloexec | LinuxONonblock, 0);
            if (fd < 0)
            {
                var errno = Marshal.GetLastPInvokeError();
                throw errno == LinuxEloop
                    ? new InvalidDataException("Refusing to follow symlink for flow.json")
                    : new IOException($"Could not open projection (errno {errno})");
            }
            return new SafeFileHandle(fd, ownsHandle: true);
        }

        return File.OpenHandle(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
    }

    private static void ValidateOpenedHandle(SafeFileHandle handle)
    {
        if (OperatingSystem.IsWindows() && GetFileType(handle) != FileTypeDisk)
            throw new InvalidDataException("flow.json is not a regular disk file");

        var attrs = File.GetAttributes(handle);
        if ((attrs & (FileAttributes.ReparsePoint | FileAttributes.Directory | FileAttributes.Device)) != 0)
            throw new InvalidDataException("flow.json is a reparse point or non-regular file");
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(
        string lpFileName,
        uint dwDesiredAccess,
        uint dwShareMode,
        nint lpSecurityAttributes,
        uint dwCreationDisposition,
        uint dwFlagsAndAttributes,
        nint hTemplateFile);

    [DllImport("kernel32.dll")]
    private static extern uint GetFileType(SafeFileHandle hFile);

    [DllImport("libc", EntryPoint = "open", SetLastError = true)]
    private static extern int LinuxOpen([MarshalAs(UnmanagedType.LPUTF8Str)] string pathname, int flags, int mode);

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
