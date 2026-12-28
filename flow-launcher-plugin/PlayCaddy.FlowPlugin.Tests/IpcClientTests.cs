using System.IO.Pipes;
using System.Text;
using System.Text.Json;

namespace PlayCaddy.FlowPlugin.Tests;

public class IpcClientTests
{
    private const string PortalRow = """{"game_id":7,"title":"Portal","subtitle":"★ Steam · Installed","icon":"","actions":[{"name":"launch","uri":"playcaddy://launch/7"}]}""";
    private static readonly FlowQuery Portal = QueryParser.Parse("!fav portal");

    /// <summary>A PlayCaddy that answers each request line with a scripted reply.</summary>
    private sealed class FakeCore(Func<JsonElement, string?> reply) : IIpcTransport
    {
        public List<JsonElement> Requests { get; } = [];
        public int Connections { get; private set; }

        public Task<Stream> ConnectAsync(CancellationToken cancellation)
        {
            Connections++;
            return Task.FromResult<Stream>(new Conversation(this));
        }

        private sealed class Conversation(FakeCore core) : MemoryStream
        {
            private MemoryStream? _reply;

            public override async ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellation = default)
            {
                Assert.Equal((byte)'\n', buffer.Span[^1]);
                var request = JsonDocument.Parse(buffer).RootElement;
                core.Requests.Add(request);
                var text = core.Reply(request);
                if (text is not null) _reply = new MemoryStream(Encoding.UTF8.GetBytes(text));
                await Task.CompletedTask;
            }

            public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellation = default)
            {
                if (_reply is null) await Task.Delay(Timeout.Infinite, cancellation);
                // Small reads prove that a reply may arrive in pieces.
                return await _reply!.ReadAsync(buffer[..Math.Min(buffer.Length, 7)], cancellation);
            }
        }

        private string? Reply(JsonElement request) => reply(request);
    }

    private sealed class NoCore : IIpcTransport
    {
        public int Attempts { get; private set; }

        public Task<Stream> ConnectAsync(CancellationToken cancellation)
        {
            Attempts++;
            throw new TimeoutException();
        }
    }

    private sealed class ManualClock : TimeProvider
    {
        private long _now = TimeSpan.TicksPerDay;
        public override long TimestampFrequency => TimeSpan.TicksPerSecond;
        public override long GetTimestamp() => _now;
        public void Advance(TimeSpan time) => _now += time.Ticks;
    }

    private static string Result(JsonElement request, string rows) =>
        $$"""{"jsonrpc":"2.0","id":{{request.GetProperty("id")}},"result":[{{rows}}]}""" + "\n";

    [Fact]
    public async Task Sends_the_request_core_routes_and_reads_its_rows()
    {
        var core = new FakeCore(request => Result(request, PortalRow));
        var items = await new IpcClient(core).SearchAsync(Portal, 20, default);
        Assert.Equal([new LiveItem(7, "Portal", "★ Steam · Installed", "")], items);
        var request = Assert.Single(core.Requests);
        Assert.Equal("2.0", request.GetProperty("jsonrpc").GetString());
        Assert.Equal("flow.search", request.GetProperty("method").GetString());
        Assert.Equal("""{"query":"pc !fav portal","limit":20}""", request.GetProperty("params").GetRawText());
    }

    public static TheoryData<string> BadReplies => new()
    {
        "", "not json\n", "[]\n", "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":[]}",
        "{\"id\":1,\"result\":[]}\n",
        "{\"jsonrpc\":\"1.0\",\"id\":1,\"result\":[]}\n",
        "{\"jsonrpc\":\"2.0\",\"id\":99,\"result\":[]}\n",
        "{\"jsonrpc\":\"2.0\",\"id\":1}\n",
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32601,\"message\":\"no\"}}\n",
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-1,\"message\":\"bad\"},\"result\":[]}\n",
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":[{\"game_id\":0,\"title\":\"\",\"subtitle\":\"\",\"icon\":\"\"}]}\n",
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":[{\"game_id\":1,\"title\":null,\"subtitle\":\"\",\"icon\":\"\"}]}\n",
        new string(' ', 1_048_600),
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":[{\"game_id\":1,\"title\":\"" + new string('a', 1_048_576) + "\",\"subtitle\":\"\",\"icon\":\"\"}]}\n",
    };

    [Theory]
    [MemberData(nameof(BadReplies))]
    public async Task An_unusable_reply_means_no_answer(string reply) =>
        Assert.Null(await new IpcClient(new FakeCore(_ => reply), TimeSpan.FromSeconds(10)).SearchAsync(Portal, 20, default));

    private sealed class FullChunkCore(byte[] replyBytes) : IIpcTransport
    {
        public int TotalBytesRead { get; private set; }
        public int MaxBufferRequested { get; private set; }

        public Task<Stream> ConnectAsync(CancellationToken cancellation) =>
            Task.FromResult<Stream>(new FullChunkStream(this, replyBytes));

        private sealed class FullChunkStream(FullChunkCore core, byte[] data) : MemoryStream
        {
            private int _offset;

            public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellation = default) =>
                ValueTask.CompletedTask;

            public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellation = default)
            {
                core.MaxBufferRequested = Math.Max(core.MaxBufferRequested, buffer.Length);
                var n = Math.Min(buffer.Length, data.Length - _offset);
                data.AsSpan(_offset, n).CopyTo(buffer.Span);
                _offset += n;
                core.TotalBytesRead += n;
                return ValueTask.FromResult(n);
            }
        }
    }

    [Fact]
    public async Task Rejects_oversized_newline_terminated_reply_without_reading_past_cap()
    {
        var payload = Encoding.UTF8.GetBytes(
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":[{\"game_id\":1,\"title\":\""
            + new string('x', IpcClient.MaxReplyBytes + 128)
            + "\",\"subtitle\":\"\",\"icon\":\"\"}]}\n");
        var core = new FullChunkCore(payload);
        Assert.Null(await new IpcClient(core, TimeSpan.FromSeconds(10)).SearchAsync(Portal, 20, default));
        Assert.Equal(IpcClient.MaxReplyBytes, core.TotalBytesRead);
    }

    [Fact]
    public async Task Rejects_reply_exceeding_requested_limit_and_falls_back_to_projection()
    {
        using var temp = new TempFolder();
        var path = temp.Write("flow.json", Fixtures.Document(Fixtures.Row(7, "Portal"), Fixtures.Row(8, "Portal 2")));
        var threeRows = string.Join(",", Enumerable.Range(1, 3)
            .Select(id => $$"""{"game_id":{{id}},"title":"G{{id}}","subtitle":"Steam","icon":""}"""));
        var client = new IpcClient(new FakeCore(request => Result(request, threeRows)), TimeSpan.FromSeconds(10));
        Assert.Null(await client.SearchAsync(Portal, 2, default));

        var service = new SearchService(
            new IpcClient(new FakeCore(request => Result(request, threeRows)), TimeSpan.FromSeconds(10)),
            new ProjectionStore(path),
            new ResultFormatter(Texts.English, "icon"),
            maxResults: 2);
        var fallback = await service.SearchAsync("portal", default);
        Assert.Equal(["Portal", "Portal 2"], fallback.Select(row => row.Title));
    }

    [Fact]
    public async Task A_silent_core_is_abandoned_at_the_deadline()
    {
        var search = new IpcClient(new FakeCore(_ => null), TimeSpan.FromMilliseconds(30)).SearchAsync(Portal, 20, default);
        Assert.Null(await search.WaitAsync(TimeSpan.FromSeconds(10)));
    }

    [Fact]
    public async Task A_closed_core_is_not_asked_again_on_every_key()
    {
        var (core, clock) = (new NoCore(), new ManualClock());
        var client = new IpcClient(core, clock: clock);
        for (var i = 0; i < 5; i++) Assert.Null(await client.SearchAsync(Portal, 20, default));
        Assert.Equal(1, core.Attempts);
        clock.Advance(IpcClient.RetryDelay);
        Assert.Null(await client.SearchAsync(Portal, 20, default));
        Assert.Equal(2, core.Attempts);
    }

    [Fact]
    public async Task A_superseded_query_is_cancelled_and_does_not_count_as_a_failure()
    {
        var answers = false;
        var core = new FakeCore(request => answers ? Result(request, PortalRow) : null);
        var client = new IpcClient(core, TimeSpan.FromSeconds(10));
        using var typing = new CancellationTokenSource();
        var search = client.SearchAsync(Portal, 20, typing.Token);
        typing.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => search);
        answers = true;
        Assert.Single((await client.SearchAsync(Portal, 20, default))!);
    }

    [Fact]
    public async Task A_query_core_would_refuse_is_not_sent()
    {
        var core = new FakeCore(request => Result(request, ""));
        Assert.Null(await new IpcClient(core).SearchAsync(QueryParser.Parse(new string('é', 260)), 20, default));
        Assert.Equal(0, core.Connections);
    }

    [Fact]
    public async Task Works_over_a_real_named_pipe_and_reports_a_missing_one()
    {
        var name = $"PlayCaddy.Flow.Test.{Guid.NewGuid():N}";
        Assert.Null(await new IpcClient(new NamedPipeTransport(name)).SearchAsync(Portal, 20, default));
        await using var server = new NamedPipeServerStream(name, PipeDirection.InOut, 1, PipeTransmissionMode.Byte,
            PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
        var serving = Task.Run(async () =>
        {
            await server.WaitForConnectionAsync();
            using var reader = new StreamReader(server, leaveOpen: true);
            var request = JsonDocument.Parse((await reader.ReadLineAsync())!).RootElement;
            await server.WriteAsync(Encoding.UTF8.GetBytes(Result(request, PortalRow)));
        });
        IReadOnlyList<LiveItem>? items = null;
        // Connecting has its own short limit, which a busy test machine can miss.
        for (var attempt = 0; items is null && attempt < 20; attempt++)
        {
            items = await new IpcClient(new NamedPipeTransport(name), TimeSpan.FromSeconds(10)).SearchAsync(Portal, 20, default);
        }
        Assert.NotNull(items);
        await serving.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.Equal(7, Assert.Single(items).GameId);
    }

    private static SearchService Service(IIpcTransport core, string path) =>
        new(new IpcClient(core, TimeSpan.FromSeconds(10)), new ProjectionStore(path), new ResultFormatter(Texts.English, "icon"), 20);

    [Fact]
    public async Task Falls_back_to_the_projection_while_core_is_closed()
    {
        using var temp = new TempFolder();
        var path = temp.Write("flow.json", Fixtures.Document(Fixtures.Row(), Fixtures.Row(8, "Doom")));
        var rows = await Service(new NoCore(), path).SearchAsync("!fav portal", default);
        Assert.Equal("★ Steam · Installed · 1 h 30 min · HLTB 2 h / —", Assert.Single(rows).Subtitle);
        Assert.Single(await new SearchService(null, new ProjectionStore(path), new ResultFormatter(Texts.English, "icon"), 1)
            .SearchAsync("", default));
    }

    [Fact]
    public async Task Live_results_decide_and_the_projection_adds_details()
    {
        using var temp = new TempFolder();
        var path = temp.Write("flow.json", Fixtures.Document(Fixtures.Row(), Fixtures.Row(8, "Doom")));
        const string imported = """{"game_id":9,"title":"Just imported","subtitle":"Epic · Not installed","icon":"","actions":[]}""";
        var rows = await Service(new FakeCore(request => Result(request, imported + "," + PortalRow)), path).SearchAsync("x", default);
        Assert.Equal(["Just imported", "Portal"], rows.Select(row => row.Title));
        Assert.Equal("Epic · Not installed", rows[0].Subtitle);
        Assert.Contains("HLTB 2h / —", rows[1].Subtitle);
        Assert.Empty(await Service(new FakeCore(request => Result(request, "")), path).SearchAsync("portal", default));
    }

    [Fact]
    public async Task Stale_projection_does_not_clobber_live_favorite_state_or_title()
    {
        using var temp = new TempFolder();
        var staleUnfav = Fixtures.Row(7, "Portal Old").Replace("\"is_favorite\":true", "\"is_favorite\":false");
        var path = temp.Write("flow.json", Fixtures.Document(staleUnfav));
        var rows = await Service(new FakeCore(request => Result(request, PortalRow)), path).SearchAsync("!fav portal", default);
        var row = Assert.Single(rows);
        Assert.Equal("Portal", row.Title);
        Assert.StartsWith("★ ", row.Subtitle);
        Assert.Contains("HLTB 2h / —", row.Subtitle);
        Assert.Equal("Remove from favorites", row.Actions[3].Title);
    }
}
