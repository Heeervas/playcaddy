namespace PlayCaddy.FlowPlugin;

/// <summary>One row of flow.json, field for field as core/ipc/projection.blood writes it.</summary>
public sealed record GameEntry
{
    public required long Id { get; init; }
    public required string LegacyGuid { get; init; }
    public required string Name { get; init; }
    public required string SortingName { get; init; }
    public required string PrimarySource { get; init; }
    public required bool IsInstalled { get; init; }
    public required bool IsFavorite { get; init; }
    public required long EffectivePlaytimeS { get; init; }
    public required string LastActivity { get; init; }
    public required string CoverPath { get; init; }
    public long? HltbMainS { get; init; }
    public long? HltbExtraS { get; init; }
    public long? HltbCompletionistS { get; init; }
}
