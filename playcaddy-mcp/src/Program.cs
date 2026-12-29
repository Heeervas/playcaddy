using System.Text;
using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace PlayCaddy.Mcp;

internal static class Program
{
    public static int Main(string[] args)
    {
        if (args.Length != 0 && args is not ["--data-dir", { Length: > 0 }])
        {
            Console.Error.WriteLine("Usage: PlayCaddy.Mcp [--data-dir <profile directory>]");
            return 2;
        }

        string? directory = args.Length == 2 ? args[1] : Environment.GetEnvironmentVariable("PLAYCADDY_DATA_DIR");
        if (string.IsNullOrEmpty(directory))
        {
            string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            directory = local.Length == 0 ? null : Path.Combine(local, "PlayCaddy");
        }

        Console.InputEncoding = Console.OutputEncoding = new UTF8Encoding(false);
        new Server(directory).Run(Console.In, Console.Out);
        return 0;
    }
}

internal sealed class Server(string? directory)
{
    private const int MaxLine = 65536;
    private enum Phase { New, Initializing, Ready }
    private Phase phase;
    private string? protocol;

    public void Run(TextReader input, TextWriter output)
    {
        // Drain oversized frames up to the delimiter without retaining them or losing sync.
        var line = new StringBuilder();
        while (true)
        {
            int ch = input.Read();
            if (ch == -1 && line.Length == 0)
            {
                return;
            }
            if (ch != -1 && ch != '\n')
            {
                if (line.Length <= MaxLine)
                {
                    line.Append((char)ch);
                }
                continue;
            }
            object? reply = line.Length > MaxLine
                ? Error(null, -32600, "Request exceeds 65536 characters.")
                : Handle(line.ToString());
            line.Clear();
            if (reply != null)
            {
                output.WriteLine(JsonSerializer.Serialize(reply));
                output.Flush();
            }
        }
    }

    private static object Error(object? id, int code, string message) =>
        new { jsonrpc = "2.0", id, error = new { code, message } };

    private static object Result(object id, object result) => new { jsonrpc = "2.0", id, result };

    private static object ToolError(object id, string text) =>
        Result(id, new { isError = true, content = new[] { new { type = "text", text } } });

    private object? Handle(string line)
    {
        try
        {
            using var doc = JsonDocument.Parse(line);
            var request = doc.RootElement;
            if (request.ValueKind != JsonValueKind.Object || request.Text("jsonrpc") != "2.0" ||
                request.Text("method") is not string method)
            {
                return Error(null, -32600, "Invalid request.");
            }
            if (!request.TryGetProperty("id", out var id))
            {
                if (method == "notifications/initialized" && phase == Phase.Initializing)
                {
                    phase = Phase.Ready;
                }
                return null;
            }
            if (id.ValueKind != JsonValueKind.String && !(id.ValueKind == JsonValueKind.Number && id.TryGetInt64(out _)))
            {
                return Error(null, -32600, "Invalid request id.");
            }
            request.TryGetProperty("params", out var parameters);
            // Decode escaped string IDs before leaving the parse boundary.
            if (id.ValueKind == JsonValueKind.String)
            {
                _ = id.GetString();
            }
            return Dispatch(id.Clone(), method, parameters);
        }
        catch (Exception ex) when (ex is JsonException or InvalidOperationException)
        {
            return Error(null, -32700, "Parse error.");
        }
    }

    private object Dispatch(JsonElement id, string method, JsonElement parameters)
    {
        if (parameters.ValueKind is not (JsonValueKind.Undefined or JsonValueKind.Object))
        {
            return Error(id, -32602, "Expected a params object.");
        }
        if (method == "ping")
        {
            return Result(id, new { });
        }
        if (method == "initialize" && phase == Phase.New)
        {
            string? requested = parameters.Text("protocolVersion");
            if (string.IsNullOrEmpty(requested))
            {
                return Error(id, -32602, "Expected protocolVersion.");
            }
            protocol = requested is "2024-11-05" or "2025-03-26" or "2025-06-18" ? requested : "2025-11-25";
            phase = Phase.Initializing;
            return Result(id, new
            {
                protocolVersion = protocol,
                capabilities = new { tools = new { listChanged = false } },
                serverInfo = new { name = "PlayCaddy.Mcp", version = "1.0.0" }
            });
        }
        if (phase != Phase.Ready)
        {
            return Error(id, -32002, "Complete MCP initialization first.");
        }
        return method switch
        {
            "tools/list" => Result(id, new { tools = Tools.List() }),
            "tools/call" => Call(id, parameters),
            _ => Error(id, -32601, "Method not found.")
        };
    }

    private object Call(JsonElement id, JsonElement parameters)
    {
        if (parameters.Text("name") is not string name || !Tools.All.TryGetValue(name, out var tool))
        {
            return Error(id, -32602, "Unknown tool. See tools/list.");
        }
        if (!parameters.TryGetProperty("arguments", out var args))
        {
            args = JsonSerializer.SerializeToElement(new { });
        }
        try
        {
            tool.Validate(args);
            using var connection = Library.Open(directory);
            using var snapshot = connection.BeginTransaction(deferred: true);
            var data = tool.Execute(new Library(connection, snapshot), args);
            string text = JsonSerializer.Serialize(data);
            var content = new[] { new { type = "text", text } };
            if (protocol is "2024-11-05" or "2025-03-26")
            {
                return Result(id, new { isError = false, content });
            }
            return Result(id, new { isError = false, content, structuredContent = data });
        }
        catch (ToolException ex)
        {
            return ToolError(id, ex.Message);
        }
        catch (SqliteException)
        {
            return ToolError(id, "Cannot read the library. Check access and schema v1/v2/v3, then retry.");
        }
        catch (Exception)
        {
            // Never send provider diagnostics, SQL, paths or stack traces to the client.
            return Error(id, -32603, "Internal server error.");
        }
    }
}
