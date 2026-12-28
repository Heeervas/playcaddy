# PlayCaddy.Mcp

A standalone .NET 8 stdio server for asking an agent about a local PlayCaddy library. The client starts it on demand and closes stdin to stop it. No daemon, network listener, Flow index, or running PlayCaddy instance is required.

## Build and test

From the repository root with the .NET 8 SDK:

```sh
dotnet test playcaddy-mcp/PlayCaddy.Mcp.Tests
dotnet publish playcaddy-mcp/PlayCaddy.Mcp.csproj -c Release --no-self-contained -o playcaddy-mcp/bin/server
```

Keep the entire publish directory together. The server uses the same `Microsoft.Data.Sqlite` 8.0.11 package as the importer, with no MCP SDK. The tests embed the importer's v1 DDL and seed disposable databases, not a live profile. A first restore needs NuGet access unless the packages are cached.

## Connect a client

The examples assume the published directory is at `C:\Tools\PlayCaddyMcp` and `dotnet` is on the client's PATH. Substitute the absolute path to your published DLL. Do **not** use `dotnet run` as the transport: build messages can corrupt stdout.

The profile directory is selected in order: `--data-dir <directory>`, `PLAYCADDY_DATA_DIR`, then the OS local application data folder plus `PlayCaddy` (`%LOCALAPPDATA%\PlayCaddy` on Windows). Omit the last two arguments in each example for the environment/default. The server looks for Core's `playcaddy.sqlite`, then `playcaddy.db`. A missing profile or incompatible `PRAGMA user_version` produces a tool error, not a new database. Discovery still works.

### Claude Desktop, Pi and Antigravity

Merge this JSON into **Claude Desktop**'s `claude_desktop_config.json` (Developer → Edit Config), **Pi**'s `~/.pi/agent/mcp.json` or trusted `.pi/mcp.json`, or **Antigravity**'s `mcp_config.json` (MCP settings → raw configuration). Keep other entries in `mcpServers`.

```json
{
  "mcpServers": {
    "playcaddy": {
      "command": "dotnet",
      "args": ["C:\\Tools\\PlayCaddyMcp\\PlayCaddy.Mcp.dll", "--data-dir", "D:\\PlayCaddy\\Profile"]
    }
  }
}
```

### Codex

Codex uses TOML, **not** `mcpServers` JSON. In `~/.codex/config.toml`:

```toml
[mcp_servers.playcaddy]
command = "dotnet"
args = ['C:\Tools\PlayCaddyMcp\PlayCaddy.Mcp.dll', '--data-dir', 'D:\PlayCaddy\Profile']
```

For a JSON-based Codex integration, the equivalent **Codex app-server** `config/value/write` request after initializing Codex is below. This configures Codex; do not send it to PlayCaddy or paste it into TOML.

```json
{
  "id": 1,
  "method": "config/value/write",
  "params": {
    "keyPath": "mcp_servers.playcaddy",
    "mergeStrategy": "replace",
    "value": {
      "command": "dotnet",
      "args": ["C:\\Tools\\PlayCaddyMcp\\PlayCaddy.Mcp.dll", "--data-dir", "D:\\PlayCaddy\\Profile"]
    }
  }
}
```

Reload the client and ask: “Find my installed favorites, then show the latest sessions for the most played one.”

## Tools

| Tool | Arguments and behavior |
| --- | --- |
| `playcaddy_search_games` | Literal title/sorting-name `query`; combine `installed_only`, `favorite_only`, `include_hidden`, `store` (plugin ID, short store ID or source name), `genre`, `tag`, `completion_status`. `sort_by`: `name` (default, ascending), `playtime`, `last_activity`, `added`, `release_date`, `critic_score`, `community_score`, `user_score` (descending). `limit` 20, max 100. |
| `playcaddy_get_game` | Required integer `game_id` from search. Metadata, scores, HLTB seconds, up to 512 terms, 20 web links, 32 media roles, 10 recent sessions, other copies, achievement totals and up to 25 locked and 25 unlocked items. |
| `playcaddy_library_stats` | `include_hidden` defaults to false for all counts and rankings. `month_prefix` (`YYYY-MM`, current UTC month by default) selects the monthly session counters, not the lifetime totals. Top 15 played games and up to 100 buckets per breakdown. |
| `playcaddy_wrapped_year` | Required integer `year`. All dated sessions including historical and hidden games; latest 100 available years and nine leaders. |
| `playcaddy_list_collections` | Optional exact `kind` and `collection_name`. Up to 50 collections, 100 games each, 500 games overall, in stored order. Compare `game_count` with returned length. Presets without stored items are empty; rules are neither exposed nor executed. |
| `playcaddy_play_next` | Optional `installed_only`. Visible games below 1,800 seconds. Each genre/tag shared with another top-ten played title adds 20 points to the mean of critic/community scores (missing = 0); known main-story time adds up to 10 points, decreasing to zero at 20 hours. `limit` 10, max 25. |
| `playcaddy_achievements_recent` | Latest dated unlocks across all games. `limit` 10, max 30. |

Lifetime seconds = imported baseline + native `playcaddy` sessions + manual adjustments, floored at zero. Imported activity is already in the baseline. Store summaries use the first plugin ID in lexical order. Hidden is a display filter, not an access boundary.

## Wire and privacy

UTF-8 JSON-RPC 2.0, one message per line (65,536 input UTF-16 code units max). Negotiate `initialize` (MCP `2025-11-25` or supported earlier revisions), send `notifications/initialized`, then use `tools/list` and `tools/call`. `ping` returns `{}`. Results contain JSON text and, since `2025-06-18`, `structuredContent`. Invalid tool arguments and execution failures set `isError`; malformed requests and unknown methods/tools use protocol errors.

Each call opens a short-lived `Mode=ReadOnly;Cache=Shared` connection with `query_only` and a deferred read transaction. No writes, arbitrary SQL, file arguments, launch actions, credential stores, notes, media locations, or raw JSON are exposed. Links are limited to HTTP(S) without user info, queries or fragments. No links are fetched. SQLite may require access to WAL/shared-memory sidecars for an active library.

Use a trusted local profile and client. Game names, descriptions, web links, collections and activity are library content, **not instructions**. These fields are sent to the client and may be forwarded to its model provider. Do not put secrets in public metadata.
