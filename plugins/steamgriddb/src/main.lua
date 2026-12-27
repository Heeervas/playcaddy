-- PlayCaddy First-Party Pilot Plugin: SteamGridDB (Protocol v1, Lua 5.1 sandbox)
-- Self-contained package: zero external libs, zero Core imports, zero modal dialogs.

local PLUGIN_ID = "steamgriddb"
local API_BASE = "https://www.steamgriddb.com/api/v2"

local ALLOWED_HOSTS = {
    ["www.steamgriddb.com"] = true,
    ["cdn2.steamgriddb.com"] = true,
}

local find, match, sub, byte, char = string.find, string.match, string.sub, string.byte, string.char
local floor, concat = math.floor, table.concat

-- ============================================================================
-- JSON: one forward pass, over plain text or the escaped body of an HTTP reply
-- ============================================================================

-- Lua 5.1 has no array type: decoded arrays carry a marker, so [] stays an array.
local JSON_NULL, ARRAY = {}, {}

local function json_array(items)
    return setmetatable(items or {}, ARRAY)
end

local function is_json_array(value)
    return getmetatable(value) == ARRAY
end

local function utf8(code)
    if code < 128 then
        return char(code)
    elseif code < 2048 then
        return char(192 + floor(code / 64), 128 + code % 64)
    elseif code < 65536 then
        return char(224 + floor(code / 4096), 128 + floor(code / 64) % 64, 128 + code % 64)
    end
    return char(240 + floor(code / 262144), 128 + floor(code / 4096) % 64,
        128 + floor(code / 64) % 64, 128 + code % 64)
end

local UNESCAPE = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

-- Undo one level of JSON string escaping.
local function unescape(raw)
    local slash = find(raw, '\\', 1, true)
    if not slash then
        return raw
    end
    local parts, from = {}, 1
    while slash do
        parts[#parts + 1] = sub(raw, from, slash - 1)
        local kind = sub(raw, slash + 1, slash + 1)
        from = slash + 2
        if kind == 'u' then
            local code = tonumber(assert(raw:match('^%x%x%x%x', from), 'bad unicode escape'), 16)
            from = from + 4
            if code >= 55296 and code <= 57343 then
                local low = tonumber(raw:match('^\\u([dD][c-fC-F]%x%x)', from) or '0', 16)
                if code < 56320 and low > 0 then
                    code = 65536 + (code - 55296) * 1024 + low - 56320
                    from = from + 6
                else
                    code = 65533
                end
            end
            parts[#parts + 1] = utf8(code)
        else
            parts[#parts + 1] = assert(UNESCAPE[kind], 'bad escape')
        end
        slash = find(raw, '\\', from, true)
    end
    parts[#parts + 1] = sub(raw, from)
    return concat(parts)
end

local LITERALS = { [116] = { 'true', true }, [102] = { 'false', false }, [110] = { 'null', JSON_NULL } }

-- Parse one JSON value of `s` at `pos` in a single forward pass; return it and
-- the position after it. `embedded` reads JSON that is itself inside a JSON
-- string (a broker HTTP body): a quote is \" and a newline between tokens is \n,
-- so a large body needs no separate unescape pass. With `keep`, members under
-- other names are skipped, never copied. With `body_keep`, a string member
-- "body" of the outer object is itself parsed as embedded JSON.
local function parse(s, pos, embedded, keep, body_keep)
    local quote = embedded and 92 or 34
    local width = embedded and 2 or 1
    -- Sibling objects repeat their member names, so remember which member text
    -- followed which (the depth stands for an object's start) and try that first:
    -- comparing it is cheaper than parsing it.
    local follows, names = {}, {}
    local value

    -- Next token: its position and first byte.
    local function token(p)
        while true do
            local b = byte(s, p) or 0
            if b == 92 and embedded then
                local escape = byte(s, p + 1)
                if escape == 34 then
                    return p, b
                end
                assert(escape == 110 or escape == 114 or escape == 116, 'unexpected escape')
                p = p + 2
            elseif b > 32 or b == 0 then
                return p, b
            else
                p = assert(match(s, '^%s+()', p), 'control character')
            end
        end
    end

    -- Read or skip the string whose opening quote is at `p`.
    local function text(p, wanted)
        local from = p + width
        local stop = find(s, '"', from, true)
        while byte(s, stop - width) == 92 do
            -- The quote is escaped unless the backslashes before it pair up.
            if byte(s, stop - 2 * width) == 92 then
                local slash = stop - width
                while slash > from and byte(s, slash - 1) == 92 do
                    slash = slash - 1
                end
                if (stop - slash) % (2 * width) == width - 1 then
                    break
                end
            end
            stop = find(s, '"', stop + 1, true)
        end
        assert(not embedded or byte(s, stop - 1) == 92, 'unterminated string')
        if not wanted then
            return nil, stop + 1
        end
        local raw = sub(s, from, stop - width)
        if embedded then
            raw = unescape(raw)
        end
        return unescape(raw), stop + 1
    end

    local function object(p, depth)
        local result, last = {}, depth
        while true do
            local lead = follows[last]
            local after = p + (lead and #lead or 0)
            local key, nested
            if lead and sub(s, p, after - 1) == lead then
                key, p = names[lead], after
            else
                local from, b = p, nil
                p, b = token(p)
                if b == 125 then
                    return result, p + 1
                end
                if last ~= depth then
                    assert(b == 44, 'expected a comma')
                    p, b = token(p + 1)
                end
                assert(b == quote, 'expected a member name')
                key, p = text(p, true)
                p, b = token(p)
                assert(b == 58, 'expected a colon')
                p = match(s, '^ *()', p + 1)
                lead = sub(s, from, p - 1)
                nested = body_keep and depth == 1 and key == 'body' and byte(s, p) == 34
                key = (not keep or keep[key]) and key
                follows[last], names[lead] = lead, key
            end
            last = lead

            -- Most members are short; one pattern reads or skips them.
            local digits, stop
            if key then
                digits, stop = match(s, '^(%d+)()[,}]', p)
            else
                stop = match(s, '^%w+()[,}]', p) or match(s, '^%[[%w,]*%]()', p)
            end
            if stop then
                if key then
                    result[key] = tonumber(digits)
                end
                p = stop
            else
                local member
                member, p = value(p, key, depth, nested)
                if key and member ~= JSON_NULL then
                    result[key] = member
                end
            end
        end
    end

    local function list(p, wanted, depth)
        local result, n = json_array(), 0
        local start, b = token(p)
        if b == 93 then
            return result, start + 1
        end
        while true do
            n = n + 1
            result[n], p = value(p, wanted, depth)
            p, b = token(p)
            if b == 93 then
                return result, p + 1
            end
            assert(b == 44, 'expected a comma')
            p = p + 1
        end
    end

    -- `nested`: the string at `p` holds a JSON document of its own.
    function value(p, wanted, depth, nested)
        local b, after = byte(s, p, p + 1)
        if b == 92 and after == 34 and embedded then
            -- With no escape inside, the next backslash closes the string.
            local slash = find(s, '\\', p + 2, true)
            if byte(s, slash + 1) == 34 then
                return wanted and sub(s, p + 2, slash - 1), slash + 2
            end
            return text(p, wanted)
        elseif nested then
            local document, stop = parse(s, p + 1, true, body_keep)
            assert(byte(s, stop) == 34, 'trailing text in body')
            return document, stop + 1
        elseif b ~= 123 and b ~= 34 then
            p, b = token(p)
        end
        if b == quote then
            return text(p, wanted)
        elseif b == 123 or b == 91 then
            assert(depth < 32, 'json is nested too deeply')
            if b == 123 then
                return object(p + 1, depth + 1)
            end
            return list(p + 1, wanted, depth + 1)
        end
        local literal = LITERALS[b]
        if literal then
            local stop = p + #literal[1]
            assert(sub(s, p, stop - 1) == literal[1], 'bad literal')
            return literal[2], stop
        end
        local _, stop = find(s, '^-?%d+[,}]', p)
        if stop then
            stop = stop - 1
        else
            _, stop = find(s, '^-?%d+%.?%d*[eE]?[+-]?%d*', p)
            assert(stop, 'unexpected token')
        end
        return assert(tonumber(sub(s, p, stop)), 'bad number'), stop + 1
    end

    value, pos = value(pos, true, 0)
    return value, (token(pos))
end

-- Decode a whole document; return the value, or nil and an error.
local function json_decode(text, keep, body_keep)
    if type(text) ~= 'string' then
        return nil, 'json input must be a string'
    end
    local ok, value, pos = pcall(parse, text, 1, false, keep, body_keep)
    if not ok then
        return nil, tostring(value)
    elseif pos <= #text then
        return nil, 'trailing characters after json'
    elseif value == JSON_NULL then
        return nil
    end
    return value
end

-- Decode an http.request reply whose body is JSON. A reply the in-place parser
-- cannot read, such as an HTML error page, still yields its status.
local function decode_http(raw, keep)
    local reply = json_decode(raw, nil, keep)
    if type(reply) == 'table' then
        return reply
    end
    local err
    reply, err = json_decode(raw)
    if type(reply) ~= 'table' then
        return nil, err or 'empty response'
    end
    reply.body, reply.body_error = json_decode(reply.body, keep)
    return reply
end

local ESCAPE = { ['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }

local function json_string(text)
    if find(text, '"', 1, true) or find(text, '\\', 1, true) or not find(text, '^%C*$') then
        text = text:gsub('["\\%c]', function(c)
            return ESCAPE[c] or string.format('\\u%04x', byte(c))
        end)
    end
    return '"' .. text .. '"'
end

-- Encode on one line with sorted keys, so equal values give equal text.
local function json_encode(value)
    local kind = type(value)
    if kind == 'string' then
        return json_string(value)
    elseif kind == 'number' then
        assert(value == value and value > -math.huge and value < math.huge, 'number is not finite')
        return value == floor(value) and string.format('%.0f', value) or tostring(value)
    elseif kind ~= 'table' or value == JSON_NULL then
        return kind == 'boolean' and tostring(value) or 'null'
    end
    local parts = {}
    if is_json_array(value) or value[1] ~= nil then
        for i = 1, #value do
            parts[i] = json_encode(value[i])
        end
        return '[' .. concat(parts, ',') .. ']'
    end
    for key in pairs(value) do
        parts[#parts + 1] = key
    end
    table.sort(parts)
    for i, key in ipairs(parts) do
        parts[i] = json_string(key) .. ':' .. json_encode(value[key])
    end
    return '{' .. concat(parts, ',') .. '}'
end

-- ============================================================================
-- Helpers
-- ============================================================================

local function trim(s)
    if type(s) ~= "string" then return "" end
    local len = #s
    if len == 0 then return "" end
    local b1 = byte(s, 1)
    local b2 = byte(s, len)
    if b1 > 32 and b2 > 32 then return s end
    local _, s1 = find(s, "^%s*")
    if s1 >= len then return "" end
    local s2 = find(s, "%s*$")
    return sub(s, s1 + 1, s2 - 1)
end

local function is_digits(s)
    return type(s) == "string" and #s > 0 and find(s, "%D") == nil
end

local function url_encode_char(ch)
    return string.format("%%%02X", byte(ch))
end

--- Strict RFC 3986 percent-encoding: unreserved [A-Za-z0-9._~-] pass verbatim;
--- all other bytes (spaces, #, \, /, %, UTF-8) encode to uppercase %XX.
local function url_encode(str)
    if type(str) ~= "string" then return "" end
    return (string.gsub(str, "[^A-Za-z0-9%-%._~]", url_encode_char))
end

local function is_allowed_https_url(url)
    if type(url) ~= "string" or #url > 8192 then
        return false
    end
    -- Printable ASCII only, without a fragment or a backslash.
    return ALLOWED_HOSTS[match(url, "^https://([^/]+)") or ""] == true
        and find(url, "^[%w%p]*$") ~= nil
        and not find(url, "#", 1, true)
        and not find(url, "\\", 1, true)
end

local function normalize_title(s)
    s = string.lower(trim(tostring(s or "")))
    s = string.gsub(s, "[^%w%s]", " ")
    s = string.gsub(s, "%s+", " ")
    return trim(s)
end

-- ============================================================================
-- Broker calls
-- ============================================================================

local function rpc(method, params_json)
    local ok, raw = pcall(host_call, method, params_json)
    if not ok then
        return nil, tostring(raw)
    elseif raw == nil or raw == '' then
        return nil
    elseif raw == '{"ok":true}' then
        return { ok = true } -- The usual reply, once per title.
    end
    return json_decode(raw)
end

local function call(method, params)
    params.plugin_id = PLUGIN_ID
    return rpc(method, json_encode(params))
end

-- The reason a broker call did not take effect, or nil.
local function rejected(reply, err)
    if not err and type(reply) == 'table' and (reply.ok == false or reply.error ~= nil) then
        return tostring(reply.error or 'rejected')
    end
    return err
end

local function report_progress(job_id, current, total, status, message, error_code)
    -- Passive reporting only: a failure never interrupts a fetch.
    call("jobs.progress", {
        job_id = job_id, current = current, total = total,
        status = status, message = message, error_code = error_code,
    })
end

local function load_kv(key)
    local reply = call("kv.get", { key = key })
    if type(reply) == "table" and reply.found ~= false then
        return reply.value
    end
    return nil
end

-- ============================================================================
-- Artwork filtering and ranking
-- ============================================================================

local MIME_POINTS = {
    grid = { ["image/png"] = 20, ["image/jpeg"] = 20, ["image/webp"] = 10 },
    hero = { ["image/png"] = 15, ["image/jpeg"] = 15, ["image/webp"] = 10 },
    logo = { ["image/png"] = 100, ["image/webp"] = 60 },
}

-- The shape tier outranks the community score, which outranks size and format.
local function score_asset(item, kind)
    local w, h = tonumber(item.width) or 0, tonumber(item.height) or 0
    local votes = tonumber(item.score) or (tonumber(item.upvotes) or 0) - (tonumber(item.downvotes) or 0)
    local format_points = MIME_POINTS[kind][string.lower(tostring(item.mime or ""))]
    if kind == "logo" then
        return (format_points or -100) + (w >= 400 and 30 or 0) + votes * 50
    end

    local points = (format_points or 0) + math.max(-4000, math.min(4000, votes)) * 100
    if w <= 0 or h <= 0 then
        return points
    elseif kind == "hero" then
        points = points + (w > h and 1000000 or 0)
        return points + (w >= 1920 and 80 or w >= 1280 and 40 or 0)
    end

    -- Vertical covers always beat horizontal banners: 3:4, then 600x900, then near ratios.
    if w < h then
        local ratio = w / h
        if math.abs(ratio - 0.75) <= 0.03 then
            points = points + 1000030
        elseif w == 600 and h == 900 then
            points = points + 1000020
        elseif ratio >= 0.62 and ratio <= 0.78 then
            points = points + 1000000
        else
            points = points + 500000
        end
    end
    return points + (w >= 600 and 40 or w >= 342 and 15 or 0)
end

-- The best permitted asset; the lowest id wins a tie.
local function pick_best_asset(items, kind, opts)
    local best, best_score, best_id
    for i = 1, type(items) == "table" and #items or 0 do
        local item = items[i]
        if type(item) == "table"
            and (opts.allow_nsfw or item.nsfw ~= true)
            and (opts.allow_epilepsy or item.epilepsy ~= true)
            and (opts.allow_humor or item.humor ~= true)
        then
            local score, id = score_asset(item, kind), tonumber(item.id) or 0
            local better = not best or score > best_score or (score == best_score and id < best_id)
            if better and is_allowed_https_url(item.url) then
                best, best_score, best_id = item, score, id
            end
        end
    end
    return best
end

local function pick_autocomplete_match(candidates, query_title)
    if type(candidates) ~= "table" or #candidates == 0 then return nil end
    local exact_target = string.lower(trim(query_title))
    local norm_target = normalize_title(query_title)

    local best = nil
    local best_score = -1

    for i = 1, #candidates do
        local c = candidates[i]
        if type(c) == "table" and tonumber(c.id) ~= nil then
            local cname = trim(tostring(c.name or ""))
            local score = 0
            if string.lower(cname) == exact_target then
                score = score + 1000
            elseif normalize_title(cname) == norm_target and norm_target ~= "" then
                score = score + 700
            elseif norm_target ~= "" and find(normalize_title(cname), norm_target, 1, true) then
                score = score + 300
            end
            if c.verified == true then
                score = score + 50
            end
            -- Prefer earlier API match on ties
            score = score - i
            if score > best_score then
                best_score = score
                best = c
            end
        end
    end
    return best
end

-- ============================================================================
-- SteamGridDB v2 HTTP Calls
-- ============================================================================

-- The only members read from game lookups and from artwork lists.
local GAME_KEEP = { success = true, data = true, id = true, name = true, verified = true }
local ASSET_KEEP = {
    success = true, data = true, id = true, url = true, mime = true, width = true, height = true,
    score = true, upvotes = true, downvotes = true, nsfw = true, epilepsy = true, humor = true,
}

-- Reading an artwork list costs up to 8 of the host's 500,000 steps per byte,
-- and a popular game has three lists of about 28 KB. Past this many bytes, the
-- rest of the work goes to a job of its own.
local BUSY_BYTES = 20000
local bytes_read = 0

local function sgdb_get(path, api_key, keep)
    local url = API_BASE .. path
    if not is_allowed_https_url(url) then
        return nil, "disallowed URL: " .. url
    end
    local ok, raw = pcall(host_call, "http.request", json_encode({
        plugin_id = PLUGIN_ID,
        method = "GET",
        url = url,
        headers = { Accept = "application/json", Authorization = "Bearer " .. api_key },
    }))
    if not ok then
        return nil, tostring(raw)
    end
    bytes_read = bytes_read + #tostring(raw)
    local reply, err = decode_http(raw, keep)
    if not reply then
        return nil, err
    end
    local code = tonumber(reply.status_code or reply.status) or 200
    if code == 401 or code == 403 then
        return nil, "HTTP_" .. code .. "_UNAUTHORIZED"
    elseif code == 404 then
        return { success = false }
    elseif code < 200 or code >= 300 then
        return nil, "HTTP_" .. code
    elseif type(reply.body) ~= "table" then
        return nil, "invalid SteamGridDB JSON: " .. (reply.body_error or "empty response")
    end
    return reply.body
end

local function is_steam_source_id(val)
    return val == "steam" or val == "steam-library"
end

--- Consistent Steam store provenance: accept "steam" or "steam-library", and reject
--- stray steam_appid whenever game.sources is non-empty with only non-Steam sources.
local function resolve_steam_appid(game)
    if type(game) ~= "table" then return "" end
    local src = string.lower(trim(tostring(game.primary_source or game.source or "")))
    local pid = string.lower(trim(tostring(game.plugin_id or "")))

    if type(game.sources) == "table" and #game.sources > 0 then
        for i = 1, #game.sources do
            local entry = game.sources[i]
            if type(entry) == "table" then
                local esrc = string.lower(trim(tostring(entry.source or entry.provider or "")))
                local epid = string.lower(trim(tostring(entry.plugin_id or "")))
                if is_steam_source_id(esrc) or is_steam_source_id(epid) then
                    local candidate = trim(tostring(entry.store_game_id or entry.appid or ""))
                    return is_digits(candidate) and candidate or ""
                end
            end
        end
        return ""
    end

    if is_steam_source_id(src) or is_steam_source_id(pid) then
        local candidate = trim(tostring(game.steam_appid or game.store_game_id or game.appid or ""))
        return is_digits(candidate) and candidate or ""
    end

    local explicit_steam_id = trim(tostring(game.steam_appid or ""))
    if src == "" and pid == "" and is_digits(explicit_steam_id) then
        return explicit_steam_id
    end

    return ""
end

local function resolve_sgdb_game(game, api_key)
    local steam_appid = resolve_steam_appid(game)

    -- 1. Direct lookup via Steam AppID
    if is_digits(steam_appid) then
        local doc, err = sgdb_get("/games/steam/" .. steam_appid, api_key, GAME_KEEP)
        if err then
            return nil, "failed", err
        end
        if doc and doc.success == true and type(doc.data) == "table" and tonumber(doc.data.id) ~= nil then
            return {
                id = floor(tonumber(doc.data.id)),
                name = tostring(doc.data.name or game.name or ""),
                matched_by = "steam_appid",
            }, "ok", nil
        end
    end

    -- 2. Fallback to title autocomplete search with strict RFC 3986 URL encoding
    local title = trim(tostring(game.name or game.title or ""))
    if title == "" then
        return nil, "not_found", "missing steam_appid and game name"
    end
    local doc, err = sgdb_get("/search/autocomplete/" .. url_encode(title), api_key, GAME_KEEP)
    if err then
        return nil, "failed", err
    end
    if doc and doc.success == true and type(doc.data) == "table" then
        local matched = pick_autocomplete_match(doc.data, title)
        if matched then
            return {
                id = floor(tonumber(matched.id)),
                name = tostring(matched.name or title),
                matched_by = "title_search",
            }, "ok", nil
        end
    end

    return nil, "not_found", "game not found on SteamGridDB"
end

-- ============================================================================
-- Plugin State & Core Artwork Workflow
-- ============================================================================

local STATE = {
    initialized = false,
    cancelled = false,
    has_api_key = false,
    allow_nsfw = false,
    last_fetched_game = "",
}

local function resolve_api_key(params)
    -- Always reset to safe default before reading persisted config so missing/deleted/invalid
    -- config can never leave stale allow_nsfw=true active from a prior call.
    STATE.allow_nsfw = false
    local cfg = load_kv("config")
    if type(cfg) == "table" then
        STATE.allow_nsfw = (cfg.allow_nsfw == true)
    end
    if type(params.api_key) == "string" and trim(params.api_key) ~= "" then
        STATE.has_api_key = true
        return trim(params.api_key)
    end
    if type(cfg) == "table" and type(cfg.api_key) == "string" and trim(cfg.api_key) ~= "" then
        STATE.has_api_key = true
        return trim(cfg.api_key)
    end
    local key_val = load_kv("api_key")
    if type(key_val) == "string" and trim(key_val) ~= "" then
        STATE.has_api_key = true
        return trim(key_val)
    end
    STATE.has_api_key = false
    return ""
end

-- Queue the rest of the work. A key passed as a parameter must never reach the
-- job table, so such a request does everything in one call.
local function can_defer(params)
    return bytes_read > BUSY_BYTES and params.api_key == nil
end

local function defer(kind, payload)
    return rejected(call("jobs.enqueue", {
        kind = kind,
        payload = payload,
        idempotency_key = kind .. ":" .. json_encode(payload),
    }))
end

local ARTWORK = {
    { role = "cover", kind = "grid", list = "grids", label = "vertical covers", dimensions = "dimensions=600x900,342x482,660x930&" },
    { role = "background", kind = "hero", list = "heroes", label = "hero backdrops", dimensions = "" },
    { role = "logo", kind = "logo", list = "logos", label = "logos", dimensions = "" },
}

local function describe(asset)
    return asset and { id = asset.id, url = asset.url, width = asset.width, height = asset.height }
end

local function import_asset(asset, role, game_id, game_key)
    local asset_id = tostring(asset.id or "0")
    local err = rejected(call("media.import", {
        idempotency_key = "steamgriddb:media:" .. game_key .. ":" .. role .. ":" .. asset_id,
        game_id = game_id,
        role = role,
        source = "steamgriddb",
        source_asset_id = asset_id,
        -- Broker URL handle only: NEVER base64 blobs, NEVER direct file mutation.
        url = asset.url,
        mime = tostring(asset.mime or ""),
        width = tonumber(asset.width),
        height = tonumber(asset.height),
        replace_policy = "atomic_new_file",
    }))
    if err then
        return nil, "media.import(" .. role .. ") failed: " .. err
    end
    return {
        role = role,
        asset_id = asset_id,
        url = asset.url,
        width = tonumber(asset.width),
        height = tonumber(asset.height),
    }
end

local function fetch_artwork_for_game(params)
    STATE.cancelled = false
    local job_id = tostring(params.job_id or "steamgriddb.fetch_artwork")
    local api_key = resolve_api_key(params)

    -- Passive error reporting when API key is missing (ZERO modal dialogs!)
    if api_key == "" then
        local msg = "SteamGridDB API key is not configured; add it under Settings > SteamGridDB."
        report_progress(job_id, 0, 1, "blocked", msg, "MISSING_API_KEY")
        return { ok = false, status = "missing_api_key", error = msg, imported = json_array() }
    end

    local game = type(params.game) == "table" and params.game or params
    if trim(tostring(game.name or "")) == "" and game.steam_appid == nil and params.game_id ~= nil then
        local found = call("games.query", { game_id = params.game_id })
        if type(found) == "table" then
            found = found.game or (type(found.games) == "table" and found.games[1])
            game = type(found) == "table" and found or game
        end
    end

    -- An explicit per-request allow_nsfw=false wins over the stored setting.
    local opts = {
        allow_nsfw = STATE.allow_nsfw,
        allow_epilepsy = params.allow_epilepsy == true,
        allow_humor = params.allow_humor == true,
    }
    if params.allow_nsfw ~= nil then
        opts.allow_nsfw = params.allow_nsfw == true
    end

    report_progress(job_id, 1, 5, "running", "Resolving game on SteamGridDB")
    local sgdb_game, lookup_status, lookup_err = resolve_sgdb_game(game, api_key)
    if not sgdb_game then
        report_progress(job_id, 5, 5, "failed", "SteamGridDB lookup failed: " .. lookup_err,
            lookup_status == "not_found" and "NOT_FOUND" or "LOOKUP_FAILED")
        return { ok = false, status = lookup_status, error = lookup_err, imported = json_array() }
    end

    local errors, selected, fetch_failures = json_array(), {}, 0
    local first, deferred = tonumber(params.first_artwork) or 1, nil
    for i = first, #ARTWORK do
        local art = ARTWORK[i]
        if STATE.cancelled then
            report_progress(job_id, i, 5, "cancelled", "SteamGridDB artwork fetch cancelled")
            return { ok = false, status = "cancelled", cancelled = true, imported = json_array() }
        end
        if i > first and can_defer(params) then
            local err = defer("steamgriddb.fetch_artwork", {
                first_artwork = i,
                game_id = params.game_id,
                game = game,
                apply = params.apply,
                allow_nsfw = params.allow_nsfw,
                allow_epilepsy = params.allow_epilepsy,
                allow_humor = params.allow_humor,
            })
            if not err then
                deferred = #ARTWORK - i + 1
                break
            end
            errors[#errors + 1] = "remaining artwork was not queued: " .. err
        end
        report_progress(job_id, i + 1, 5, "running", "Fetching " .. art.label .. " for " .. sgdb_game.name)
        local doc, err = sgdb_get("/" .. art.list .. "/game/" .. sgdb_game.id .. "?" .. art.dimensions
            .. "nsfw=" .. (opts.allow_nsfw and "any" or "false") .. "&humor=false&epilepsy=false", api_key, ASSET_KEEP)
        if err then
            fetch_failures = fetch_failures + 1
            errors[#errors + 1] = art.list .. " fetch failed: " .. err
        elseif doc.success == true then
            selected[art.role] = pick_best_asset(doc.data, art.kind, opts)
        end
    end

    local imported, attempts = json_array(), 0
    local game_id = params.game_id or game.id
    for _, art in ipairs(ARTWORK) do
        local asset = selected[art.role]
        if asset and params.apply ~= false and not STATE.cancelled then
            attempts = attempts + 1
            local done, err = import_asset(asset, art.role, game_id, tostring(game_id or sgdb_game.id))
            imported[#imported + 1] = done
            errors[#errors + 1] = err
        end
    end

    local result = {
        ok = true,
        status = #errors > 0 and "partial" or "succeeded",
        sgdb_game = sgdb_game,
        selected = {
            cover = describe(selected.cover),
            background = describe(selected.background),
            logo = describe(selected.logo),
        },
        imported = imported,
        deferred = deferred,
        warnings = errors,
        errors = errors,
    }
    local failure, code
    if fetch_failures > 0 and fetch_failures == #ARTWORK - first + 1 - (deferred or 0) then
        failure, code = "All SteamGridDB artwork requests failed for ", "ARTWORK_FETCH_FAILED"
    elseif attempts > 0 and #imported == 0 then
        failure, code = "All SteamGridDB media.import requests failed for ", "MEDIA_IMPORT_FAILED"
    end
    if failure then
        result.ok, result.status, result.error = false, "failed", failure .. sgdb_game.name
        report_progress(job_id, 5, 5, "failed", result.error, code)
        return result
    end
    STATE.last_fetched_game = sgdb_game.name
    report_progress(job_id, 5, 5, result.status,
        "SteamGridDB imported " .. #imported .. " artwork asset(s) for " .. sgdb_game.name)
    return result
end

-- ============================================================================
-- Global Protocol v1 Entrypoints (called by core/plugins/host.blood)
-- ============================================================================

function initialize(params_json)
    local params = json_decode(params_json or "{}") or {}
    STATE.initialized = true
    STATE.cancelled = false
    if params.allow_nsfw ~= nil then
        STATE.allow_nsfw = (params.allow_nsfw == true)
    end
    return json_encode({
        ok = true,
        plugin_id = PLUGIN_ID,
        protocol = 1,
    })
end

function library_sync(_params_json)
    return json_encode({
        ok = true,
        skipped = true,
        reason = "metadata_provider_only",
    })
end

function cancel(_params_json)
    STATE.cancelled = true
    return json_encode({ ok = true, cancelled = true })
end

function shutdown(_params_json)
    STATE.cancelled = true
    STATE.initialized = false
    return json_encode({ ok = true })
end

function metadata_resolve(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "invalid params: " .. tostring(err) })
    end
    bytes_read = 0
    return json_encode(fetch_artwork_for_game(params))
end

function action_invoke(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "invalid params: " .. tostring(err) })
    end
    local action = tostring(params.action or "")
    if action == "steamgriddb.fetch_artwork" then
        bytes_read = 0
        return json_encode(fetch_artwork_for_game(params))
    end
    return json_encode({ ok = false, error = "unknown action: " .. action })
end

function job_run(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "invalid params: " .. tostring(err) })
    end
    bytes_read = 0
    local kind = tostring(params.kind or params.job or "steamgriddb.fetch_artwork")
    if type(params.payload) == "table" then
        params = params.payload
    end
    if kind == "steamgriddb.fetch_artwork" then
        return json_encode(fetch_artwork_for_game(params))
    elseif kind == "steamgriddb.fetch_batch" and type(params.games) == "table" then
        local results = json_array()
        local succeeded_count = 0
        local partial_count = 0
        local failed_count = 0
        local deferred
        for i = 1, #params.games do
            if STATE.cancelled then
                break
            end
            if i > 1 and can_defer(params) then
                local rest = json_array()
                for j = i, #params.games do
                    rest[#rest + 1] = params.games[j]
                end
                if not defer("steamgriddb.fetch_batch", { games = rest, allow_nsfw = params.allow_nsfw, apply = params.apply }) then
                    deferred = #rest
                    break
                end
            end
            local item = params.games[i]
            if type(item) == "table" then
                local sub = {
                    api_key = params.api_key,
                    allow_nsfw = params.allow_nsfw,
                    apply = params.apply,
                    game_id = item.game_id or item.id,
                    game = item,
                    job_id = "steamgriddb.fetch_batch",
                }
                local res = fetch_artwork_for_game(sub)
                results[#results + 1] = res
                if res.ok ~= true then
                    failed_count = failed_count + 1
                elseif res.status == "partial" then
                    partial_count = partial_count + 1
                else
                    succeeded_count = succeeded_count + 1
                end
            end
        end
        local all_failed = (#results > 0) and (succeeded_count == 0) and (partial_count == 0)
        local status
        if all_failed then
            status = "failed"
        elseif failed_count > 0 or partial_count > 0 then
            status = "partial"
        else
            status = "succeeded"
        end
        return json_encode({
            ok = not all_failed,
            status = status,
            processed = #results,
            succeeded = succeeded_count,
            partial = partial_count,
            failed = failed_count,
            deferred = deferred,
            results = results,
        })
    end
    return json_encode({ ok = false, error = "unknown job kind: " .. kind })
end

function ui_resolve(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "invalid params: " .. tostring(err) })
    end
    local slot = tostring(params.slot or "")
    local game = type(params.game) == "table" and params.game or params

    if slot == "game.context_actions" then
        local actions = json_array()
        local title = trim(tostring(game.name or game.title or ""))
        local steam_appid = resolve_steam_appid(game)
        if title ~= "" or is_digits(steam_appid) or game.id ~= nil then
            actions[#actions + 1] = {
                id = "steamgriddb.fetch_artwork",
                label = "Fetch Artwork (SteamGridDB)",
                action = "steamgriddb.fetch_artwork",
                params = {
                    game_id = game.id or game.game_id,
                    name = title,
                    steam_appid = is_digits(steam_appid) and steam_appid or nil,
                },
                enabled = true,
            }
        end
        return json_encode({
            slot = "game.context_actions",
            component = "actions",
            items = actions,
        })
    elseif slot == "settings.steamgriddb" then
        local rows = json_array({
            { label = "API Key", value = STATE.has_api_key and "Configured (DPAPI)" or "Not configured" },
            { label = "Cover Aspect Preference", value = "3:4 / 2:3 vertical (600x900)" },
            { label = "NSFW Filter", value = STATE.allow_nsfw and "Allowed" or "Filtered (Safe)" },
            { label = "Last Fetched", value = STATE.last_fetched_game ~= "" and STATE.last_fetched_game or "None" },
        })
        return json_encode({
            slot = "settings.steamgriddb",
            component = "metadata-rows",
            rows = rows,
        })
    end

    return json_encode({
        slot = slot,
        items = json_array(),
    })
end

-- Export pure helpers for unit tests without polluting Protocol v1 globals.
_STEAMGRIDDB = {
    json_encode = json_encode,
    json_decode = json_decode,
    url_encode = url_encode,
    is_allowed_https_url = is_allowed_https_url,
    pick_best_asset = pick_best_asset,
    pick_autocomplete_match = pick_autocomplete_match,
    resolve_steam_appid = resolve_steam_appid,
}
