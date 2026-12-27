using System.Text.Json;
using Flow.Launcher.Plugin;
using PlayCaddy.FlowPlugin.Flow;

namespace PlayCaddy.FlowPlugin.Tests;

/// <summary>Uses the real Flow Launcher SDK types, so it runs on Windows only.</summary>
public class FlowAdapterTests
{
    private static readonly ResultRow[] Rows =
        [.. new[] { "First", "Second" }.Select((name, i) => new ResultFormatter(Texts.English, "icon").Format(Fixtures.Game(i + 1, name)))];

    [Fact]
    public void Results_keep_their_order_and_enter_launches()
    {
        var opened = new List<string>();
        var results = Main.ToResults(Rows, uri => { opened.Add(uri); return true; });
        Assert.Equal(["First", "Second"], results.OrderByDescending(result => result.Score).Select(result => result.Title));
        Assert.True(results[1].Action(new ActionContext()));
        Assert.Equal(["playcaddy://launch/2"], opened);
        Assert.Same(Rows[0], results[0].ContextData);
    }

    [Fact]
    public void The_context_menu_lists_details_fullscreen_and_favorite_in_that_order()
    {
        var opened = new List<string>();
        var menu = new Main().LoadContextMenus(new Result { ContextData = Rows[0] });
        Assert.Equal(["Open details in Desktop", "Open in Fullscreen", "Add to favorites"],
            menu.OrderByDescending(result => result.Score).Select(result => result.Title));
        foreach (var item in Main.ToContextMenu(Rows[0], uri => { opened.Add(uri); return false; }))
        {
            Assert.False(item.Action(new ActionContext()));
        }
        Assert.Equal(["playcaddy://details/1", "playcaddy://fullscreen/1", "playcaddy://favorite/1"], opened);
        Assert.Empty(new Main().LoadContextMenus(new Result()));
    }

    [Fact]
    public void The_manifest_names_this_assembly_and_its_icon()
    {
        var folder = Path.GetDirectoryName(typeof(Main).Assembly.Location)!;
        using var manifest = JsonDocument.Parse(File.ReadAllText(Path.Combine(folder, "plugin.json")));
        string Field(string name) => manifest.RootElement.GetProperty(name).GetString()!;
        Assert.Equal(("pc", "csharp", "PlayCaddy"), (Field("ActionKeyword"), Field("Language"), Field("Name")));
        Assert.True(AllowedLanguage.IsDotNet(Field("Language")));
        Assert.Equal(typeof(Main).Assembly.GetName().Name + ".dll", Field("ExecuteFileName"));
        Assert.True(File.Exists(Path.Combine(folder, Field("IcoPath").Replace('\\', Path.DirectorySeparatorChar))));
        Assert.Equal(32, Field("ID").Length);
    }
}
