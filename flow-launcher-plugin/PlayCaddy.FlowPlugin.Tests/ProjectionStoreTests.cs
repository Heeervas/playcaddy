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
    public void Only_a_local_json_path_can_replace_the_default()
    {
        using var temp = new TempFolder();
        Assert.EndsWith(Path.Combine("PlayCaddy", "flow.json"), ProjectionStore.DefaultPath);
        Assert.Equal(temp.File("flow.json"), new PluginSettings { ProjectionPath = temp.File("flow.json") }.ResolveProjectionPath());
        foreach (var path in new[]
        {
            "", "flow.json", temp.File("library.sqlite"), temp.File("flow.txt"), temp.File("flow.json:stream"),
            @"\\server\share\flow.json", "//server/share/flow.json", @"\/server/share/flow.json", @"/\server\share\flow.json",
            @"\\.\pipe\PlayCaddy", @"\\?\C:\PlayCaddy\flow.json",
        })
        {
            Assert.Equal(ProjectionStore.DefaultPath, new PluginSettings { ProjectionPath = path }.ResolveProjectionPath());
        }
    }

    [Theory]
    [InlineData(@"C:\Users\me\PlayCaddy\flow.json", true)]
    [InlineData(@"D:/Games/PlayCaddy/flow.JSON", true)]
    [InlineData(@"C:\PlayCaddy\console.json", true)]
    [InlineData(@"C:\PlayCaddy\COM10.json", true)]
    [InlineData(@"\/server/share/flow.json", false)]
    [InlineData(@"/\server\share\flow.json", false)]
    [InlineData(@"\\server\share\flow.json", false)]
    [InlineData(@"//server/share/flow.json", false)]
    [InlineData(@"\\.\PhysicalDrive0", false)]
    [InlineData(@"\\?\C:\PlayCaddy\flow.json", false)]
    [InlineData(@"//./NUL", false)]
    [InlineData(@"C:relative\flow.json", false)]
    [InlineData(@"\rooted\flow.json", false)]
    [InlineData(@"C:\PlayCaddy\library.sqlite", false)]
    [InlineData(@"C:\PlayCaddy\flow.json:ads", false)]
    [InlineData(@"C:\PlayCaddy:ads\flow.json", false)]
    [InlineData(@"C:\PlayCaddy\CON.json", false)]
    [InlineData(@"C:\PlayCaddy\CONIN$.json", false)]
    [InlineData(@"C:\PlayCaddy\CONOUT$.json", false)]
    [InlineData(@"C:\CONOUT$\flow.json", false)]
    [InlineData(@"C:\PlayCaddy\NUL.json", false)]
    [InlineData(@"C:\PlayCaddy\PRN.json", false)]
    [InlineData(@"C:\PlayCaddy\AUX.json", false)]
    [InlineData(@"C:\PlayCaddy\COM1.json", false)]
    [InlineData(@"C:\PlayCaddy\COM9.json", false)]
    [InlineData(@"C:\PlayCaddy\LPT1.json", false)]
    [InlineData(@"C:\PlayCaddy\LPT9.json", false)]
    [InlineData("C:\\PlayCaddy\\COM\u00B9.json", false)]
    [InlineData("C:\\PlayCaddy\\COM\u00B2.json", false)]
    [InlineData("C:\\PlayCaddy\\LPT\u00B3.json", false)]
    [InlineData(@"C:\PlayCaddy\nul .json", false)]
    [InlineData(@"C:\CON\flow.json", false)]
    [InlineData(@"C:\PlayCaddy\..\flow.json", false)]
    [InlineData(@"C:\PlayCaddy\flow.json.", false)]
    [InlineData(@"C:\PlayCaddy\flow.json ", false)]
    public void Windows_projection_path_rules_reject_unc_devices_ads_and_non_json(string path, bool expected) =>
        Assert.Equal(expected, LocalPath.IsLocalProjection(path, windowsRules: true));

    [Theory]
    [InlineData(@"C:\PlayCaddy\CONOUT$", false)]
    [InlineData(@"C:\PlayCaddy\CONIN$", false)]
    [InlineData(@"C:\PlayCaddy\cover.jpg", true)]
    public void Windows_local_path_rules_reject_seven_char_conout_device(string path, bool expected) =>
        Assert.Equal(expected, LocalPath.IsLocal(path, windowsRules: true));

    [Theory]
    [InlineData(@"\\?\C:\Users\me\PlayCaddy\flow.json", ProjectionStore.DriveFixed, true)]
    [InlineData(@"\\?\D:\PlayCaddy\flow.json", ProjectionStore.DriveRemovable, true)]
    [InlineData(@"\\?\R:\PlayCaddy\flow.json", ProjectionStore.DriveRamdisk, true)]
    [InlineData(@"\\?\Z:\PlayCaddy\flow.json", ProjectionStore.DriveRemote, false)]
    [InlineData(@"\\?\Z:\PlayCaddy\flow.json", ProjectionStore.DriveUnknown, false)]
    [InlineData(@"\\?\Z:\PlayCaddy\flow.json", ProjectionStore.DriveNoRootDir, false)]
    [InlineData(@"\\?\UNC\server\share\flow.json", ProjectionStore.DriveFixed, false)]
    [InlineData(@"\\?\Volume{12345678-1234-1234-1234-1234567890ab}\flow.json", ProjectionStore.DriveFixed, false)]
    [InlineData(@"\\?\C:\PlayCaddy\library.sqlite", ProjectionStore.DriveFixed, false)]
    [InlineData("", ProjectionStore.DriveFixed, false)]
    public void Resolved_windows_final_path_requires_local_drive_json_file(string finalPath, uint driveType, bool expected) =>
        Assert.Equal(expected, ProjectionStore.IsAllowedWindowsFinalPath(finalPath, _ => driveType));

    [Fact]
    public void Refuses_to_load_symlinks_intermediate_directory_junctions_remote_drives_and_non_json_paths()
    {
        using var temp = new TempFolder();
        var realDir = Directory.CreateDirectory(temp.File("realdir")).FullName;
        var real = Path.Combine(realDir, "real.json");
        File.WriteAllText(real, Fixtures.Document(Fixtures.Row()));

        var link = temp.File("flow.json");
        File.CreateSymbolicLink(link, real);
        Assert.Empty(new ProjectionStore(link).Load().Games);

        // Intermediate directory symlink/junction must be rejected even if the leaf file is regular.
        var linkedDir = temp.File("linkeddir");
        Directory.CreateSymbolicLink(linkedDir, realDir);
        Assert.Empty(new ProjectionStore(Path.Combine(linkedDir, "real.json")).Load().Games);

        // Simulated intermediate directory junction check (platform-native separators on Linux & Windows).
        var junctionDir = Path.GetFullPath(Path.Combine(temp.File("a"), "junction"));
        var nestedPath = Path.Combine(junctionDir, "sub", "flow.json");
        Assert.Throws<InvalidDataException>(() => ProjectionStore.ValidateParentDirectories(
            nestedPath,
            dir => string.Equals(dir, junctionDir, StringComparison.OrdinalIgnoreCase)
                ? FileAttributes.Directory | FileAttributes.ReparsePoint
                : FileAttributes.Directory));

        // Simulated mapped network drive rejection on opened handle keeps snapshot empty.
        var remoteStore = new ProjectionStore(real, _ =>
        {
            if (!ProjectionStore.IsAllowedWindowsFinalPath(@"\\?\Z:\PlayCaddy\flow.json", _ => ProjectionStore.DriveRemote))
                throw new InvalidDataException("remote drive");
        });
        Assert.Empty(remoteStore.Load().Games);

        var sqlite = temp.Write("library.sqlite", Fixtures.Document(Fixtures.Row()));
        Assert.Empty(new ProjectionStore(sqlite).Load().Games);
    }
}
