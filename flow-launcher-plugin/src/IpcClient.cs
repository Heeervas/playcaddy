using System.Buffers;
using System.IO.Pipes;
using System.Text;
using System.Text.Json;

namespace PlayCaddy.FlowPlugin;

/// <summary>One row of a flow.search reply (WireItem in core/ipc/lib.blood).</summary>
public sealed record LiveItem(long GameId, string Title, string Subtitle, string Icon);

/// <summary>Asks a running PlayCaddy. Null means "no usable answer": search the projection instead.</summary>
public interface IIpcClient
{
    Task<IReadOnlyList<LiveItem>?> SearchAsync(FlowQuery query, int limit, CancellationToken cancellation);
}

/// <summary>Opens a byte stream to PlayCaddy, or fails with an IOException or TimeoutException.</summary>
public interface IIpcTransport
{
    Task<Stream> ConnectAsync(CancellationToken cancellation);
}

/// <summary>A named pipe that must belong to the current user, so another account cannot pose as PlayCaddy.</summary>
public sealed class NamedPipeTransport(string pipeName) : IIpcTransport
{
    /// <summary>Provisional: Core routes flow.search but does not serve a pipe yet.</summary>
    public const string DefaultPipeName = "PlayCaddy.Flow.v1";

    /// <summary>A local pipe either exists or not; the rest of the deadline is for the answer.</summary>
    private static readonly TimeSpan ConnectTimeout = TimeSpan.FromMilliseconds(50);

    public async Task<Stream> ConnectAsync(CancellationToken cancellation)
    {
        var pipe = new NamedPipeClientStream(".", pipeName, PipeDirection.InOut,
            PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
        try
        {
            await pipe.ConnectAsync(ConnectTimeout, cancellation).ConfigureAwait(false);
            return pipe;
        }
        catch
        {
            await pipe.DisposeAsync().ConfigureAwait(false);
            throw;
        }
    }
}

/// <summary>
/// JSON-RPC 2.0 over newline-delimited JSON. Read-only: actions always travel as deep links, which
/// PlayCaddy delivers exactly once whether it is running or not.
/// </summary>
public sealed class IpcClient(IIpcTransport transport, TimeSpan? timeout = null, TimeProvider? clock = null) : IIpcClient
{
    public static readonly TimeSpan DefaultTimeout = TimeSpan.FromMilliseconds(150);

    /// <summary>After a failure, typing stays instant instead of paying the timeout on every key.</summary>
    public static readonly TimeSpan RetryDelay = TimeSpan.FromSeconds(3);

    internal const int MaxReplyBytes = 1_048_576;
    private const int MaxQueryBytes = 512, MaxLimit = 100;

    private readonly TimeSpan _timeout = timeout ?? DefaultTimeout;
    private readonly TimeProvider _clock = clock ?? TimeProvider.System;
    private long _lastFailure;
    private long _id;

    public async Task<IReadOnlyList<LiveItem>?> SearchAsync(FlowQuery query, int limit, CancellationToken cancellation)
    {
        cancellation.ThrowIfCancellationRequested();
        var text = query.ToCoreQuery();
        // Core refuses these; do not count that as an unreachable PlayCaddy.
        if (Encoding.UTF8.GetByteCount(text) > MaxQueryBytes || limit is < 1 or > MaxLimit) return null;
        var failed = Volatile.Read(ref _lastFailure);
        if (failed != 0 && _clock.GetElapsedTime(failed) < RetryDelay) return null;

        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        deadline.CancelAfter(_timeout);
        try
        {
            // WaitAsync holds the deadline even if a transport is slow to notice cancellation.
            var items = await ExchangeAsync(text, limit, deadline.Token).WaitAsync(deadline.Token).ConfigureAwait(false);
            Volatile.Write(ref _lastFailure, 0);
            return items;
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            throw; // Flow Launcher moved on to a newer query; PlayCaddy did nothing wrong.
        }
        catch (Exception e) when (e is IOException or TimeoutException or OperationCanceledException
            or UnauthorizedAccessException or JsonException or InvalidDataException)
        {
            Volatile.Write(ref _lastFailure, _clock.GetTimestamp());
            return null;
        }
    }

    private async Task<IReadOnlyList<LiveItem>> ExchangeAsync(string query, int limit, CancellationToken cancellation)
    {
        var id = Interlocked.Increment(ref _id);
        var request = JsonSerializer.SerializeToUtf8Bytes(new
        {
            jsonrpc = "2.0",
            id,
            method = "flow.search",
            @params = new { query, limit },
        });
        await using var stream = await transport.ConnectAsync(cancellation).ConfigureAwait(false);
        await stream.WriteAsync((byte[])[.. request, (byte)'\n'], cancellation).ConfigureAwait(false);
        await stream.FlushAsync(cancellation).ConfigureAwait(false);
        return ParseReply(await ReadLineAsync(stream, cancellation).ConfigureAwait(false), id, limit);
    }

    private static async Task<ReadOnlyMemory<byte>> ReadLineAsync(Stream stream, CancellationToken cancellation)
    {
        var line = new ArrayBufferWriter<byte>();
        while (line.WrittenCount < MaxReplyBytes)
        {
            var remaining = MaxReplyBytes - line.WrittenCount;
            var chunkSize = Math.Min(4096, remaining);
            var buffer = line.GetMemory(chunkSize)[..chunkSize];
            var read = await stream.ReadAsync(buffer, cancellation).ConfigureAwait(false);
            if (read == 0) throw new InvalidDataException("PlayCaddy closed the connection");
            var start = line.WrittenCount;
            line.Advance(read);
            var end = line.WrittenSpan[start..].IndexOf((byte)'\n');
            if (end >= 0) return line.WrittenMemory[..(start + end)];
        }
        throw new InvalidDataException("PlayCaddy's reply is too large");
    }

    internal static IReadOnlyList<LiveItem> ParseReply(ReadOnlyMemory<byte> json, long id, int limit)
    {
        using var document = JsonDocument.Parse(json, new JsonDocumentOptions { MaxDepth = 16 });
        var root = document.RootElement;
        if (root.ValueKind != JsonValueKind.Object)
            throw new InvalidDataException("Not a JSON-RPC response object");

        bool hasVersion = false, hasId = false, hasResult = false, hasError = false;
        JsonElement rows = default;
        foreach (var prop in root.EnumerateObject())
        {
            switch (prop.Name)
            {
                case "jsonrpc":
                    if (hasVersion || prop.Value.ValueKind != JsonValueKind.String || prop.Value.GetString() != "2.0")
                        throw new InvalidDataException("Invalid jsonrpc version");
                    hasVersion = true;
                    break;
                case "id":
                    if (hasId || prop.Value.ValueKind != JsonValueKind.Number || !prop.Value.TryGetInt64(out var actual) || actual != id)
                        throw new InvalidDataException("Mismatched jsonrpc id");
                    hasId = true;
                    break;
                case "result":
                    if (hasResult || prop.Value.ValueKind != JsonValueKind.Array)
                        throw new InvalidDataException("Invalid flow.search result");
                    hasResult = true;
                    rows = prop.Value;
                    break;
                case "error":
                    hasError = true;
                    break;
            }
        }

        if (!hasVersion || !hasId || hasError || !hasResult)
            throw new InvalidDataException("Not a valid flow.search result");

        var count = rows.GetArrayLength();
        if (count > limit)
            throw new InvalidDataException("flow.search returned more rows than requested");

        var items = new List<LiveItem>(count);
        foreach (var row in rows.EnumerateArray())
        {
            if (row.ValueKind != JsonValueKind.Object || !row.TryGetProperty("game_id", out var game)
                || game.ValueKind != JsonValueKind.Number || !game.TryGetInt64(out var gameId) || gameId <= 0)
            {
                throw new InvalidDataException("Invalid flow.search row");
            }
            items.Add(new LiveItem(gameId, Text(row, "title"), Text(row, "subtitle"), Text(row, "icon")));
        }
        return items;
    }

    private static string Text(JsonElement row, string name) =>
        row.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
            ? value.GetString()!
            : throw new InvalidDataException($"flow.search row without {name}");
}
