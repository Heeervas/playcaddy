using System.Text;

namespace PlayCaddy.FlowPlugin.Tests;

internal static class Fixtures
{
    public static GameEntry Game(long id, string name) => new()
    {
        Id = id, LegacyGuid = $"guid-{id}", Name = name, SortingName = "", PrimarySource = "Steam", IsInstalled = true,
        IsFavorite = false, EffectivePlaytimeS = 0, LastActivity = "", CoverPath = "",
    };

    public static ProjectionSnapshot Parse(string json) => ProjectionStore.Parse(Encoding.UTF8.GetBytes(json));

    /// <summary>A row exactly as encode_projection in core/ipc/projection.blood writes it.</summary>
    public static string Row(long id = 7, string name = "Portal", string extra = "null") =>
        $$"""{"id":{{id}},"legacy_guid":"guid-{{id}}","name":"{{name}}","sorting_name":"","primary_source":"Steam","is_installed":true,"is_favorite":true,"effective_playtime_s":5400,"last_activity":"","cover_path":"a\\cover.jpg","hltb_main_s":7200,"hltb_extra_s":{{extra}},"hltb_completionist_s":null}""";

    public static string Document(params string[] rows) => $$"""{"version":1,"games":[{{string.Join(',', rows)}}]}""";
}

internal sealed class TempFolder : IDisposable
{
    private readonly DirectoryInfo _folder = Directory.CreateTempSubdirectory("playcaddy-flow-");

    public string File(string name) => Path.Combine(_folder.FullName, name);

    public string Write(string name, string text)
    {
        System.IO.File.WriteAllText(File(name), text);
        return File(name);
    }

    public void Dispose() => _folder.Delete(recursive: true);
}
