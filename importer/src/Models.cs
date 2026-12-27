using System.Text.Json.Nodes;

namespace PlayCaddy.Import;

public enum TransferMode
{
    Hardlink,
    Copy,
}

public sealed record ImportOptions(
    string SourceDirectory,
    string DestinationDirectory,
    TransferMode Mode = TransferMode.Hardlink,
    bool DryRun = false,
    bool SnapshotOnly = false);

/// <summary>An expected failure whose message is meant for the person running the import.</summary>
public sealed class ImportException : Exception
{
    public ImportException(string message, Exception? innerException = null)
        : base(message, innerException)
    {
    }
}

/// <summary>One LiteDB document, converted to JSON without dropping any field.</summary>
public sealed record SourceItem(string Collection, string Id, string Name, JsonObject Raw);

/// <summary>
/// <paramref name="Items"/> holds library records; <paramref name="Settings"/> holds Playnite's
/// auxiliary "*Settings" collections, which are configuration and not counted as records.
/// </summary>
public sealed record SourceDatabase(
    bool IsPresent,
    IReadOnlyList<SourceItem> Items,
    IReadOnlyList<SourceItem> Settings);

public sealed record TermReference(string Role, string Database, string TermGuid);

public sealed record PlayniteGame
{
    public required string LegacyGuid { get; init; }
    public required string Name { get; init; }
    public required string PluginId { get; init; }
    public required string GameId { get; init; }
    public string? SortingName { get; init; }
    public string? Description { get; init; }
    public string? Notes { get; init; }
    public string? InstallDirectory { get; init; }
    public bool IsInstalled { get; init; }
    public bool IsHidden { get; init; }
    public bool IsFavorite { get; init; }
    public long PlaytimeSeconds { get; init; }
    public long PlayCount { get; init; }
    public string? LastActivity { get; init; }
    public string? Added { get; init; }
    public string? Modified { get; init; }
    public string? ReleaseDate { get; init; }
    public long? UserScore { get; init; }
    public long? CriticScore { get; init; }
    public long? CommunityScore { get; init; }
    public long? InstallSize { get; init; }
    public string? CoverImage { get; init; }
    public string? BackgroundImage { get; init; }
    public string? Icon { get; init; }
    public string? RomsJson { get; init; }
    public string? LinksJson { get; init; }
    public required IReadOnlyList<JsonObject> Actions { get; init; }
    public required IReadOnlyList<TermReference> Terms { get; init; }
}

public sealed record PlayniteLibrary(
    IReadOnlyDictionary<string, SourceDatabase> Databases,
    IReadOnlyList<PlayniteGame> Games);

public sealed record PlaySession(string GameGuid, string Key, string StartedAt, long DurationSeconds);

public sealed record Achievement(
    string GameGuid,
    string Key,
    string Name,
    string? Description,
    string? UnlockedIcon,
    string? LockedIcon,
    bool IsUnlocked,
    string? UnlockedAt,
    bool IsHidden,
    double? RarityPercent);

public sealed record HltbEntry(
    string GameGuid,
    string? HltbId,
    string? Url,
    long? MainStorySeconds,
    long? MainExtraSeconds,
    long? CompletionistSeconds);

public sealed record GameList(string Kind, string Key, string Name, IReadOnlyList<string> GameGuids);

public sealed class ExtensionHistory
{
    public List<PlaySession> Sessions { get; } = [];
    public List<Achievement> Achievements { get; } = [];
    public List<HltbEntry> Hltb { get; } = [];
    public List<GameList> Lists { get; } = [];

    /// <summary>Extension data about games that are no longer in the library; kept raw only.</summary>
    public List<string> Orphans { get; } = [];
    public List<string> Warnings { get; } = [];
}

/// <summary>A media row. <paramref name="Location"/> is relative to the media root, a URL or an external path.</summary>
public sealed record MediaRecord(string OwnerGuid, string Role, string Storage, string Location, long? ByteSize);

public sealed record MediaCatalog(
    IReadOnlyList<MediaRecord> Records,
    int References,
    int Resolved,
    int Remote,
    int External,
    IReadOnlyList<string> Missing,
    IReadOnlyList<string> OrphanFolders);

public sealed record ImportData(
    PlayniteLibrary Library,
    ExtensionHistory History,
    MediaCatalog Media,
    IReadOnlyDictionary<string, TransferReport> Transfers);
