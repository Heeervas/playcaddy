using System.Text;

namespace PlayCaddy.FlowPlugin.Tests;

public class ProjectionStoreTests
{
    [Fact]
    public void Reads_every_field_that_core_writes()
    {
        var game = Fixtures.Parse(Fixtures.Document(Fixtures.Row())).Find(7);
        Assert.Equal(new GameEntry
        {
            Id = 7, LegacyGuid = "guid-7", Name = "Portal", SortingName = "", PrimarySource = "Steam", IsInstalled = true,
            IsFavorite = true, EffectivePlaytimeS = 5400, LastActivity = "", CoverPath = @"a\cover.jpg", HltbMainS = 7200,
        }, game);
    }

    [Fact]
    public void Accepts_the_exporter_timestamp_and_unknown_fields_like_core()
    {
        var snapshot = Fixtures.Parse($$"""{"version":1,"generated_at":"2026-12-27T16:00:00Z","new":[1],"games":[{{Fixtures.Row()}}]}""");
        Assert.Equal("2026-12-27T16:00:00Z", snapshot.GeneratedAt);
        Assert.Single(snapshot.Games);
        Assert.Null(Fixtures.Parse(Fixtures.Document()).GeneratedAt);
    }

    public static TheoryData<string> Rejected => new()
    {
        "", "{", "null", "[]", """{"version":1}""", """{"version":1,"games":null}""", """{"games":[]}""",
        """{"version":2,"games":[]}""",
        Fixtures.Document("null"),
        Fixtures.Document(Fixtures.Row(), Fixtures.Row()),
        Fixtures.Document(Fixtures.Row(id: 0)),
        Fixtures.Document(Fixtures.Row(name: " ")),
        Fixtures.Document(Fixtures.Row(extra: "-1")),
        Fixtures.Document(Fixtures.Row(extra: "1.5")),
        Fixtures.Document(Fixtures.Row().Replace("5400", "-1")),
        Fixtures.Document(Fixtures.Row().Replace("\"Steam\"", "null")),
        Fixtures.Document(Fixtures.Row().Replace("\"is_favorite\":true,", "")),
    };

    [Theory]
    [MemberData(nameof(Rejected))]
    public void Rejects_what_core_rejects(string json) => Assert.Throws<InvalidDataException>(() => Fixtures.Parse(json));

    [Fact]
    public void Reparses_only_when_the_file_changes()
    {
        using var temp = new TempFolder();
        var store = new ProjectionStore(temp.Write("flow.json", Fixtures.Document(Fixtures.Row())));
        var first = store.Load();
        Assert.Same(first, store.Load());
        // PlayCaddy's way of publishing: a complete sibling renamed over the old file.
        File.Move(temp.Write("next", Fixtures.Document(Fixtures.Row(), Fixtures.Row(8, "Portal 2"))), store.FilePath, overwrite: true);
        Assert.Equal(2, store.Load().Games.Count);
    }

    [Fact]
    public void Keeps_the_last_good_snapshot_while_the_file_is_broken_or_missing()
    {
        using var temp = new TempFolder();
        var store = new ProjectionStore(temp.File("flow.json"));
        Assert.Empty(store.Load().Games);
        temp.Write("flow.json", Fixtures.Document(Fixtures.Row()));
        var good = store.Load();
        Assert.Single(good.Games);
        temp.Write("flow.json", """{"version":1,"games":[""");
        Assert.Same(good, store.Load());
        File.Delete(store.FilePath);
        Assert.Same(good, store.Load());
        temp.Write("flow.json", Fixtures.Document());
        Assert.Empty(store.Load().Games);
    }

    [Fact]
    public void Refuses_oversized_files_without_reading_them()
    {
        using var temp = new TempFolder();
        using (var file = File.Create(temp.File("flow.json"))) file.SetLength(ProjectionStore.MaxBytes + 1L);
        Assert.Empty(new ProjectionStore(temp.File("flow.json")).Load().Games);
    }

    [Fact]
    public async Task Readers_and_an_atomic_publisher_do_not_disturb_each_other()
    {
        using var temp = new TempFolder();
        string[] versions =
        [
            Fixtures.Document(Fixtures.Row()),
            Fixtures.Document(Enumerable.Range(1, 200).Select(id => Fixtures.Row(id)).ToArray()),
        ];
        var path = temp.Write("flow.json", versions[0]);
        using var stop = new CancellationTokenSource();
        var readers = Enumerable.Range(0, 3).Select(_ => Task.Run(() =>
        {
            var reads = 0;
            while (!stop.IsCancellationRequested || reads == 0)
            {
                // A new store each time, so every read goes to the disk.
                Assert.Contains(new ProjectionStore(path).Load().Games.Count, new[] { 0, 1, 200 });
                reads++;
            }
        })).ToArray();
        for (var i = 0; i < 100; i++)
        {
            var next = temp.Write("next", versions[i % 2]);
            for (var attempt = 0; ; attempt++)
            {
                try
                {
                    File.Move(next, path, overwrite: true);
                    break;
                }
                // Windows can refuse a rename for an instant while the target is being opened.
                catch (Exception e) when (e is IOException or UnauthorizedAccessException && attempt < 200)
                {
                    await Task.Delay(1);
                }
            }
        }
        stop.Cancel();
        await Task.WhenAll(readers);
        Assert.Equal(200, new ProjectionStore(path).Load().Games.Count);
    }

    [Fact]
    public void Only_a_local_path_can_replace_the_default()
    {
        using var temp = new TempFolder();
        Assert.EndsWith(Path.Combine("PlayCaddy", "flow.json"), ProjectionStore.DefaultPath);
        Assert.Equal(temp.File("flow.json"), new PluginSettings { ProjectionPath = temp.File("flow.json") }.ResolveProjectionPath());
        foreach (var path in new[] { "", "flow.json", @"\\server\share\flow.json", "//server/share/flow.json" })
        {
            Assert.Equal(ProjectionStore.DefaultPath, new PluginSettings { ProjectionPath = path }.ResolveProjectionPath());
        }
    }
}
