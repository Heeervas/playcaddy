-- PlayCaddy First-Party Pilot Plugin: SteamGridDB (Protocol v1, Lua 5.1 sandbox)
-- Self-contained package: zero external libs, zero Core imports, zero modal dialogs.

caddy.service("SteamGridDB")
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
setmetatable(UNESCAPE, { __index = function() error('bad escape') end })

-- Undo one level of JSON string escaping.
local function unescape(raw)
    local slash = find(raw, '\\', 1, true)
    if not slash then
        return raw
    end
    if not find(raw, '\\u', slash, true) then
        return (raw:gsub('\\(.)', UNESCAPE))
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
            parts[#parts + 1] = UNESCAPE[kind]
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
setmetatable(ESCAPE, { __index = function(_, c) return string.format('\\u%04x', byte(c)) end })

local function json_string(text)
    if not find(text, '^[^"\\%c]*$') then
        text = text:gsub('["\\%c]', ESCAPE)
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
        return true -- The usual reply to a write, once per title.
    end
    return json_decode(raw)
end

local function call(method, params)
    params.plugin_id = PLUGIN_ID
    return rpc(method, json_encode(params))
end

-- What confirms each write besides `true`, `ok` or `success`: a flag or a record's id.
local CONFIRMED_BY = {
    ['games.propose'] = { accepted = 'flag', game_id = 'id', id = 'id' },
    ['media.import'] = { accepted = 'flag', imported = 'flag', media_id = 'id', id = 'id', handle = 'id' },
    ['kv.set'] = { stored = 'flag', saved = 'flag' },
    ['launch.request'] = { accepted = 'flag' },
}
local FLAGS = { 'ok', 'success', 'accepted', 'imported', 'stored', 'saved', 'queued' }

local function is_record_id(value)
    return type(value) == 'number' and value > 0 or type(value) == 'string' and value ~= ''
end

-- The reason a write did not take effect, or nil once the host has confirmed it.
local function refused(method, reply, err)
    if err then
        return err
    elseif reply == true then
        return nil
    elseif type(reply) ~= 'table' then
        return 'PlayCaddy no lo ha guardado'
    elseif reply.error ~= nil then
        return tostring(reply.error)
    end
    for _, flag in ipairs(FLAGS) do
        if reply[flag] == false and not (flag == 'imported' and reply.kept == true) then
            return 'PlayCaddy no lo ha aceptado'
        end
    end
    local status = tonumber(reply.status_code or reply.status)
    if status and (status < 200 or status >= 300) then
        return 'respuesta ' .. status
    end
    if status or reply.ok == true or reply.success == true then
        return nil
    end
    for field, kind in pairs(CONFIRMED_BY[method] or {}) do
        if reply[field] == true and kind == 'flag' or kind == 'id' and is_record_id(reply[field]) then
            return nil
        end
    end
    return 'PlayCaddy no lo ha guardado'
end

-- The library's record of a game, which names the stores it came from.
local function library_game(id)
    if type(id) ~= 'number' then
        return nil
    end
    local reply = call('games.query', { game_id = id, include_hidden = true, hide_secondary_duplicates = false })
    for _, game in ipairs(type(reply) == 'table' and type(reply.games) == 'table' and reply.games or {}) do
        if type(game) == 'table' and game.id == id then
            return game
        end
    end
    return nil
end

local function report_progress(job_id, current, total, status, message, error_code)
    -- Passive reporting only: a failure never interrupts a fetch.
    call("jobs.progress", {
        job_id = job_id, current = current, total = total,
        status = status, message = message, error_code = error_code,
    })
end

-- ============================================================================
-- Artwork filtering and ranking
-- ============================================================================

local STYLE = { alternate = 2, white_logo = 2, white = 2, official = 2 }
local VETO = {
    placeholder = true, adult = true, meme = true, material = true, blurred = true, no_logo = true,
    humor = true, nsfw = true, epilepsy = true, animated = true,
}
local FLAGS_TO_AVOID = { "nsfw", "epilepsy", "humor", "animated" }

local function excluded(item, kind, style)
    if VETO[style] or kind == "logo" and style == "black" or tostring(item.type):lower() == "animated" then return true end
    for _, key in ipairs(FLAGS_TO_AVOID) do
        local flag = item[key]
        if flag and flag ~= 0 and flag ~= "0" and flag ~= "false" then return true end
    end
    for _, tag in ipairs(type(item.tags) == "table" and item.tags or {}) do
        if type(tag) == "string" and VETO[tag:lower()] then return true end
    end
    return false
end

-- A banner is never a cover, even if it's the only result. Prefer exact PlayCaddy slot ratios:
-- 600x900 vertical covers, 16:9..2.5:1 widescreen heroes, and landscape transparent PNG logos.
local function shape_rank(kind, w, h)
    if kind == "icon" then
        if w == h and w >= 64 and w <= 65535 and w == floor(w) then return math.min(w, 256) end
    elseif kind == "logo" then
        if w > 0 and h > 0 then
            local r = w / h
            if r >= 1.4 and r <= 4.5 then
                return 3
            end
            return w > h and 2 or 1
        end
        return 1
    elseif kind == "hero" then
        if w >= 1000 and h >= 500 and w > h then
            local r = w / h
            return (r >= 1.55 and r <= 2.5) and 2 or 1
        end
    elseif w >= 400 and h >= 600 and w < h then
        if w == 600 and h == 900 then
            return 3
        end
        return w * 3 == h * 2 and 2 or 1
    end
end

local LANGUAGE_TIERS = {
    [""] = 3, en = 3, ["en-us"] = 3, ["en-gb"] = 3, es = 3, ["es-es"] = 3, ["es-mx"] = 3,
    english = 3, spanish = 3,
    ru = 1, ja = 1, jp = 1, zh = 1, ["zh-cn"] = 1, ["zh-tw"] = 1, ko = 1, kr = 1,
    uk = 1, el = 1, th = 1, ar = 1, he = 1, vi = 1, russian = 1, japanese = 1, chinese = 1, korean = 1,
}

local function language_tier(item, kind)
    if kind ~= "logo" and kind ~= "grid" then return 0 end
    return LANGUAGE_TIERS[trim(item.language):lower()] or 2
end

local function votes_of(item)
    local up = tonumber(item.upvotes)
    if up then return up - (tonumber(item.downvotes) or 0) end
    return tonumber(item.score) or 0
end

-- Compare tiers, not weighted sums: even thousands of votes cannot buy a better format or shape.
local function score_asset(item, kind)
    local w, h = tonumber(item.width) or 0, tonumber(item.height) or 0
    local style = string.lower(tostring(item.style or ""))
    if excluded(item, kind, style) then return nil end
    if kind == "logo" and (item.width ~= nil and w < 300 or item.height ~= nil and h < 80) then return nil end
    local shape = shape_rank(kind, w, h)
    if not shape then
        return nil
    end
    local mime = string.lower(tostring(item.mime or ""))
    local url = item.url:lower()
    local ext = match(match(url, "^[^?]+"), "%.(%w+)$")
    if kind == "icon" then
        -- Prefer PNG: the host may reject ICO bytes and try the next candidate.
        local png = ext == "png" and (mime == "" or mime == "image/png")
        local ico = ext == "ico" and (mime == "" or mime == "image/x-icon" or mime == "image/vnd.microsoft.icon" or mime == "image/ico")
        if not png and not ico then return nil end
        return { png and 1 or 0, shape, STYLE[style] or 1, votes_of(item), -(tonumber(item.id) or 0) }
    end
    if ext == "gif" or ext == "webm" or ext == "apng" or ext == "mp4" then return nil end
    if mime ~= "" and mime ~= "image/png" and mime ~= "image/jpeg" and mime ~= "image/jpg" and mime ~= "image/webp" then return nil end
    if kind == "logo" and (mime == "image/jpeg" or mime == "image/jpg" or ext == "jpg" or ext == "jpeg") then return nil end
    local preferred = mime == "image/png" or mime == "image/jpeg"
    return { preferred and 1 or 0, shape, language_tier(item, kind), STYLE[style] or 1,
        votes_of(item), w * h, -(tonumber(item.id) or 0) }
end

-- Discovery targets the actual picker slots, not the legacy download defaults.
-- The static, moderated endpoint filters are also checked against every row.
local function fits(w, h, x, y)
    local a, b = w * y, h * x
    return math.min(a, b) >= math.max(a, b) * 0.98
end

local STILL = { png = "image/png", jpg = "image/jpeg", jpeg = "image/jpeg", webp = "image/webp" }

-- A preview gets the same URL and still-format checks as the original.
local function still_image(url, mime)
    if not is_allowed_https_url(url) or not match(url, "^https://cdn2%.steamgriddb%.com/[^/]") then return end
    local path = match(url, "^[^?]+")
    local ext = match(path:lower(), "%.(%w+)$")
    if ext and not STILL[ext] then return end
    if mime == nil or mime == "" then return STILL[ext] end
    if type(mime) ~= "string" then return end
    mime = mime:lower()
    if mime == "image/jpg" then mime = "image/jpeg" end
    if mime ~= "image/png" and mime ~= "image/jpeg" and mime ~= "image/webp" then return end
    if not ext or STILL[ext] == mime then return mime end
end

local function search_score(item, kind)
    local id = tonumber(item.id)
    local w, h = tonumber(item.width), tonumber(item.height)
    if not id or id < 1 or id > 9007199254740991 or id % 1 ~= 0 then return end
    if math.abs(votes_of(item)) > 9007199254740991 then return end
    if not w or not h or w <= 0 or h <= 0 or w > 65535 or h > 65535 or w % 1 ~= 0 or h % 1 ~= 0 then return end
    local style = string.lower(tostring(item.style or ""))
    if excluded(item, kind, style) or item.type and item.type ~= "static" then return end
    if item.style ~= nil and (type(item.style) ~= "string" or #item.style > 64 or find(item.style, "%c")) then return end
    local mime = still_image(item.url, item.mime)
    if not mime then return end
    local png = mime == "image/png"
    local shape, pixels = 1, w * h
    if kind == "grid" then
        if w < 600 then return end
        if h >= 800 and fits(w, h, 3, 4) then
            shape = 2
        elseif h < 900 or not fits(w, h, 2, 3) then
            return
        end
        pixels = math.min(pixels, 1200 * 1800)
    elseif kind == "hero" then
        if w < 1280 or h < 720 or not fits(w, h, 16, 9) then return end
        pixels = math.min(pixels, 1920 * 1080)
    elseif kind == "logo" then
        if not png or w < 400 or h < 100 or w / h < 1.4 or w / h > 4.5 then return end
        pixels = math.min(w, 640)
    elseif kind == "icon" then
        if w ~= h or w < 128 then return end
        shape = png and 2 or 1
        pixels = math.min(w, 512)
    end
    return { shape, language_tier(item, kind), STYLE[style] or 1, pixels, votes_of(item), -id }
end

local function better(score, best)
    if not best then
        return true
    end
    for i, value in ipairs(score) do
        if value ~= best[i] then
            return value > best[i]
        end
    end
    return false
end

-- Keep distinct originals in order without sorting the whole response. Legacy imports try three.
local function pick_top_assets(items, kind, limit, rank)
    limit, rank = limit or 3, rank or score_asset
    local top, scores = {}, {}
    for _, item in ipairs(type(items) == "table" and items or {}) do
        if type(item) == "table" and is_allowed_https_url(item.url) then
            local score = rank(item, kind)
            if score and better(score, scores[limit]) then
                local pos = 1
                for i, other in ipairs(top) do
                    if item.url == other.url or item.id and item.id == other.id then
                        pos = nil
                        break
                    end
                    if not better(score, scores[i]) then pos = i + 1 end
                end
                if pos then
                    table.insert(top, pos, item)
                    table.insert(scores, pos, score)
                    top[limit + 1], scores[limit + 1] = nil, nil
                end
            end
        end
    end
    return top
end

-- `game` adds what tells two games of one name apart: its date and its machines.
local function pick_autocomplete_match(candidates, query_title, game)
    game = game or {}
    local rows = {}
    for _, candidate in ipairs(type(candidates) == "table" and candidates or {}) do
        local id = type(candidate) == "table" and tonumber(candidate.id)
        if id and id > 0 and id == floor(id) and type(candidate.name) == "string" then
            local released = tonumber(candidate.release_date)
            rows[#rows + 1] = { id = id, name = candidate.name, link = "https://www.steamgriddb.com/game/" .. string.format("%d", id),
                dates = released and released > 0 and { caddy.day(released):match("(%d+)$") } or nil }
        end
    end
    return caddy.metadata.choose({ name = query_title, release_date = game.release_date, platforms = game.platforms }, rows, true)
end

-- ============================================================================
-- SteamGridDB v2 HTTP Calls
-- ============================================================================

-- The only members read from game lookups and from artwork lists.
local GAME_KEEP = { success = true, data = true, id = true, name = true, release_date = true }
local ASSET_KEEP = {
    success = true, data = true, id = true, url = true, mime = true, width = true, height = true,
    thumb = true, style = true, language = true, animated = true, type = true, tags = true,
    score = true, upvotes = true, downvotes = true, nsfw = true, epilepsy = true, humor = true,
}

local STOP = { cancelled = true, rate_limited = true, permission_denied = true, offline = true }

-- What an HTTP answer of SteamGridDB means for him.
local function http_reason(status)
    if status == 401 or status == 403 then
        return 'SteamGridDB no acepta tu clave'
    elseif status == 429 then
        return 'SteamGridDB pide esperar un rato'
    end
    return 'SteamGridDB no responde bien (respuesta ' .. status .. ')'
end

-- `handle` stands for his key, which only the app knows and adds.
local function sgdb_get(path, handle, keep)
    local url = API_BASE .. path
    if not is_allowed_https_url(url) then
        return nil, "esa dirección no es de SteamGridDB"
    end
    local ok, raw = pcall(host_call, "http.request", json_encode({
        plugin_id = PLUGIN_ID,
        method = "GET",
        url = url,
        headers = { Accept = "application/json" },
        auth_handle = handle,
    }))
    if not ok then
        return nil, "no se pudo hablar con SteamGridDB", STOP[raw] and raw or nil
    end
    local reply, err = decode_http(raw, keep)
    if not reply then
        return nil, err
    end
    local code = tonumber(reply.status_code or reply.status) or 200
    if code == 429 then
        return nil, http_reason(code), "rate_limited"
    elseif code == 401 or code == 403 then
        return nil, http_reason(code), "permission_denied"
    elseif code == 404 then
        return { success = false }
    elseif code < 200 or code >= 300 then
        return nil, http_reason(code)
    elseif type(reply.body) ~= "table" or reply.body.success ~= true or type(reply.body.data) ~= "table" then
        return nil, "la respuesta de SteamGridDB no se entiende"
    end
    return reply.body
end

-- Every id a Steam game can carry: the store, this plugin, and Playnite's Steam
-- library, which the importer copies for each migrated game.
local STEAM_SOURCES = {
    ['steam'] = true,
    ['steam-library'] = true,
    ['cb91dfc9-b977-43bf-8e70-55f46e410fab'] = true,
}

local function is_steam_source_id(val)
    return STEAM_SOURCES[val] == true
end

--- Consistent Steam store provenance: accept every Steam id, and reject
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

local function resolve_sgdb_game(game, handle, get)
    get = get or sgdb_get
    local link = caddy.linked(game, "^https?://www%.steamgriddb%.com/game/(%d+)")
    if link and #link <= 10 and tonumber(link) > 0 then
        return { id = tonumber(link), name = tostring(game.name or ""), matched_by = "link" }, "ok", nil
    end
    local steam_appid = resolve_steam_appid(game)

    -- 1. Direct lookup via Steam AppID
    if is_digits(steam_appid) and #steam_appid <= 10 and tonumber(steam_appid) > 0 and tonumber(steam_appid) <= 4294967295 then
        local doc, err, reason = get("/games/steam/" .. steam_appid, handle, GAME_KEEP)
        if err then
            return nil, "failed", err, reason
        end
        if doc.success then
            local id = tonumber(doc.data.id)
            if not id or id <= 0 or id ~= floor(id) then
                return nil, "failed", "la respuesta de SteamGridDB no se entiende"
            end
            return {
                id = floor(id),
                name = tostring(doc.data.name or game.name or ""),
                matched_by = "steam_appid",
            }, "ok", nil
        end
    end

    -- 2. Fallback to title autocomplete search with strict RFC 3986 URL encoding
    local title = trim(tostring(game.name or game.title or ""))
    if title == "" then
        return nil, "not_found", "el juego no tiene nombre"
    end
    local unclear
    for _, query in ipairs(caddy.metadata.search_names({ name = title })) do
        local doc, err, reason = get("/search/autocomplete/" .. url_encode(query), handle, GAME_KEEP)
        if err then
            return nil, "failed", err, reason
        end
        if doc.success and not (is_json_array(doc.data) or caddy.is_list(doc.data)) then
            return nil, "failed", "la respuesta de SteamGridDB no se entiende"
        end
        local matched, why, message
        if doc.success == true then matched, why, message = pick_autocomplete_match(doc.data, title, game) end
        if matched then
            return {
                id = tonumber(matched.id),
                name = matched.name,
                matched_by = "title_search",
            }, "ok", nil
        elseif why == "ambiguous" then
            unclear = message
            break
        end
    end

    return nil, "not_found", unclear or "no está en SteamGridDB", unclear and "ambiguous" or "no_match"
end

-- ============================================================================
-- Plugin State & Core Artwork Workflow
-- ============================================================================

-- Bound the three artwork lists per game to fit the host call budget.
local MAX_BATCH = 12

local STATE = {
    initialized = false,
    cancelled = false,
}

-- The word that stands for his key in this job, or nothing when he has not filled it in.
local function key_handle()
    local reply = call("auth.request", { provider = "steamgriddb", interactive = false })
    if type(reply) == "table" and reply.ok == true and type(reply.handle) == "string" then
        return reply.handle
    end
    return nil
end

local ARTWORK = {
    { role = "cover", kind = "grid", list = "grids", label = "portadas", dimensions = "dimensions=600x900&" },
    { role = "background", kind = "hero", list = "heroes", label = "fondos", dimensions = "" },
    { role = "logo", kind = "logo", list = "logos", label = "logotipos", dimensions = "" },
    { role = "icon", kind = "icon", list = "icons", label = "iconos", dimensions = "" },
}

-- Core separates media roles from fact fields. Unscoped actions keep the original three lists.
local function requested_artwork(params)
    local filter = params.roles or params.fields
    local wanted = {}
    if filter == nil then
        wanted = { cover = true, background = true, logo = true }
    elseif is_json_array(filter) then
        for _, role in ipairs(filter) do wanted[role] = true end
    end
    local artwork = {}
    for _, art in ipairs(ARTWORK) do
        if wanted[art.role] then artwork[#artwork + 1] = art end
    end
    return artwork
end

-- Use the kit's paced HTTP path for searches, including Retry-After and key errors.
local function search_get(path, handle, keep)
    local body = caddy.fetch({ url = API_BASE .. path, auth_handle = handle }, keep)
    if not body then return { success = false } end
    if body.success ~= true or type(body.data) ~= "table" then
        caddy.stop("la respuesta de SteamGridDB no se entiende")
    end
    return body
end

local SAFE_FILTER = "types=static&nsfw=false&humor=false&epilepsy=false"

function media_search(raw)
    return caddy.media_search(raw, function(p, wanted, emit)
        local handle = caddy.key(PLUGIN_ID)
        local game, status, message, reason = resolve_sgdb_game(caddy.game(p), handle, search_get)
        if status == "not_found" then caddy.skip(reason, message) end
        if not game then caddy.stop(message) end
        for _, art in ipairs(ARTWORK) do
            if wanted[art.role] then
                local path = "/" .. art.list .. "/game/" .. game.id .. "?" .. SAFE_FILTER
                local doc = search_get(path, handle, ASSET_KEEP)
                if doc.success and not caddy.is_list(doc.data) then
                    caddy.stop("la respuesta de SteamGridDB no se entiende")
                end
                for _, item in ipairs(pick_top_assets(doc.data, art.kind, p.limit_per_role, search_score)) do
                    emit({ role = art.role, asset_id = tostring(item.id), source = PLUGIN_ID, url = item.url,
                        thumb_url = still_image(item.thumb) and item.thumb or nil,
                        width = tonumber(item.width), height = tonumber(item.height), mime = item.mime,
                        style = item.style, score = votes_of(item), nsfw = false, humor = false,
                        epilepsy = false, animated = false })
                end
            end
        end
    end)
end

local function describe(asset)
    return asset and { id = asset.id, url = asset.url, width = asset.width, height = asset.height }
end

local function import_asset(asset, role, game_id, game_key)
    local asset_id = tostring(asset.id or "0")
    local reply, why = call("media.import", {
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
    })
    if type(reply) == "table" and tonumber(reply.status_code or reply.status) == 429 then return nil, "rate_limited" end
    local kept = type(reply) == "table" and reply.kept == true
    local err = refused("media.import", reply, why)
    if err then return nil, err end
    return kept and "kept" or "imported"
end

local UNUSABLE = { not_found = true, bad_media = true, too_large = true }

local function save_role(assets, role, game_id, game_key)
    local last
    for _, asset in ipairs(assets) do
        if STATE.cancelled then return nil, "cancelled" end
        local outcome, reason = import_asset(asset, role, game_id, game_key)
        if outcome then return asset, outcome end
        if not UNUSABLE[reason] then return nil, reason end
        last = reason
    end
    return nil, last
end

local function receipt(asset, role)
    return {
        role = role,
        asset_id = tostring(asset.id or "0"),
        url = asset.url,
        width = tonumber(asset.width),
        height = tonumber(asset.height),
    }
end

local function fetch_artwork_for_game(params)
    STATE.cancelled = false
    local artwork = requested_artwork(params)
    if #artwork == 0 then
        return { ok = true, status = "skipped", reason = "not_applicable", imported = json_array() }
    end
    local total = #artwork + 2 -- Game lookup, requested lists, then import.
    local job_id = tostring(params.job_id or "steamgriddb.fetch_artwork")
    local handle = key_handle()

    -- Passive error reporting when API key is missing (ZERO modal dialogs!)
    if not handle then
        local msg = "Falta tu clave de SteamGridDB. Escríbela en Ajustes, en la ficha de SteamGridDB."
        report_progress(job_id, 0, 1, "blocked", msg, "MISSING_API_KEY")
        return { ok = false, status = "missing_api_key", error = msg, imported = json_array() }
    end

    local game = type(params.game) == "table" and params.game or params
    if trim(tostring(game.name or game.title or "")) == "" and resolve_steam_appid(game) == "" then
        game = library_game(params.game_id)
        if not game then
            return { ok = false, status = "failed", error = "No se pudo leer el juego de la biblioteca", imported = json_array() }
        end
    end

    report_progress(job_id, 1, total, "running", "Buscando el juego en SteamGridDB")
    local sgdb_game, lookup_status, lookup_err, lookup_reason = resolve_sgdb_game(game, handle)
    if not sgdb_game then
        if lookup_status == "not_found" then
            local message = "No se encontraron imágenes: " .. lookup_err
            report_progress(job_id, total, total, "skipped", message)
            return { ok = true, status = "skipped", reason = lookup_reason, message = message, imported = json_array() }
        end
        report_progress(job_id, total, total, "failed", lookup_err, "LOOKUP_FAILED")
        return { ok = false, status = lookup_status, error = lookup_err, reason = lookup_reason, imported = json_array() }
    end

    local errors, candidates, selected = json_array(), {}, {}
    local stopped
    for i, art in ipairs(artwork) do
        if STATE.cancelled then
            report_progress(job_id, i, total, "cancelled", "Cancelado")
            return { ok = false, status = "cancelled", cancelled = true, imported = json_array() }
        end
        report_progress(job_id, i + 1, total, "running", "Buscando " .. art.label .. " de " .. sgdb_game.name)
        local doc, err, reason = sgdb_get("/" .. art.list .. "/game/" .. sgdb_game.id .. "?" .. art.dimensions
            .. SAFE_FILTER, handle, ASSET_KEEP)
        if err then
            errors[#errors + 1] = "no se pudieron pedir " .. art.label .. ": " .. err
            if STOP[reason] then
                stopped = reason
                break
            end
        elseif doc.success == true then
            candidates[art.role] = pick_top_assets(doc.data, art.kind)
        end
    end

    local imported, kept = json_array(), json_array()
    local game_id = params.game_id or game.id
    for _, art in ipairs(artwork) do
        if stopped then break end
        local role = art.role
        local assets = candidates[role]
        if assets and assets[1] then
            selected[role] = assets[1]
            if params.apply ~= false then
                local asset, outcome = save_role(assets, role, game_id, tostring(game_id or sgdb_game.id))
                if asset then
                    selected[role] = asset
                    local list = outcome == "kept" and kept or imported
                    list[#list + 1] = receipt(asset, role)
                elseif outcome == "not_found" then
                    selected[role] = nil
                else
                    errors[#errors + 1] = "no se pudo guardar una imagen: " .. outcome
                    if STOP[outcome] then stopped = outcome end
                end
            end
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
            icon = describe(selected.icon),
        },
        imported = imported,
        kept = kept,
        reason = stopped,
        warnings = errors,
        errors = errors,
    }
    local failure, code
    if stopped == "cancelled" then
        result.ok, result.status, result.cancelled, result.error = false, "cancelled", true, "Cancelado"
        return result
    elseif stopped then
        result.ok, result.status, result.error = false, "failed", errors[#errors]
        report_progress(job_id, total, total, "failed", result.error)
        return result
    elseif not next(selected) and #errors == 0 then
        result.status, result.reason = "skipped", "no_asset"
        result.message = "SteamGridDB no tiene imágenes para " .. sgdb_game.name
        report_progress(job_id, total, total, result.status, result.message)
        return result
    elseif not next(selected) then
        failure, code = "SteamGridDB no dio imágenes de ", "ARTWORK_FETCH_FAILED"
    elseif params.apply ~= false and #errors > 0 and #imported == 0 then
        failure, code = "No se pudo guardar ninguna imagen de ", "MEDIA_IMPORT_FAILED"
    end
    if failure then
        result.ok, result.status, result.error = false, "failed", failure .. sgdb_game.name
        report_progress(job_id, total, total, "failed", result.error, code)
        return result
    end
    report_progress(job_id, total, total, result.status,
        #imported == 0 and "Sin imágenes nuevas de " .. sgdb_game.name
            or (#imported == 1 and "1 imagen" or #imported .. " imágenes") .. " de " .. sgdb_game.name)
    return result
end

-- ============================================================================
-- Global Protocol v1 Entrypoints (called by core/plugins/host.blood)
-- ============================================================================

function initialize(_params_json)
    STATE.initialized = true
    STATE.cancelled = false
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
        return json_encode({ ok = false, error = "no se entiende el encargo" })
    end
    return json_encode(fetch_artwork_for_game(params))
end

function action_invoke(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "no se entiende el encargo" })
    end
    local action = tostring(params.action or params.action_id or "")
    if action == "steamgriddb.fetch_artwork" then
        return json_encode(fetch_artwork_for_game(params))
    end
    return json_encode({ ok = false, error = "no conoce esa acción" })
end

function job_run(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "no se entiende el encargo" })
    end
    local kind = tostring(params.kind or params.job or "steamgriddb.fetch_artwork")
    if type(params.payload) == "table" then
        params = params.payload
    end
    if kind == "steamgriddb.fetch_artwork" then
        return json_encode(fetch_artwork_for_game(params))
    elseif kind == "steamgriddb.fetch_batch" and type(params.games) == "table" then
        if #params.games > MAX_BATCH then
            return json_encode({ ok = false, error = "son demasiados juegos de una vez (como mucho " .. MAX_BATCH .. ")" })
        end
        local results = json_array()
        local succeeded_count, skipped_count = 0, 0
        local partial_count = 0
        local failed_count = 0
        for i = 1, #params.games do
            if STATE.cancelled then
                break
            end
            local item = params.games[i]
            if type(item) == "table" then
                local sub = {
                    apply = params.apply,
                    game_id = item.game_id or item.id,
                    game = item,
                    job_id = "steamgriddb.fetch_batch",
                }
                local res = fetch_artwork_for_game(sub)
                results[#results + 1] = res
                if res.ok ~= true then
                    failed_count = failed_count + 1
                elseif res.status == "skipped" then
                    skipped_count = skipped_count + 1
                elseif res.status == "partial" then
                    partial_count = partial_count + 1
                else
                    succeeded_count = succeeded_count + 1
                end
                if STOP[res.reason] or res.cancelled then break end
            end
        end
        local all_failed = failed_count > 0 and failed_count == #results
        local status
        if all_failed then
            status = "failed"
        elseif skipped_count > 0 and skipped_count == #results then
            status = "skipped"
        elseif failed_count > 0 or partial_count > 0 then
            status = "partial"
        else
            status = "succeeded"
        end
        return json_encode({
            ok = not all_failed,
            status = status,
            message = status == "skipped" and "SteamGridDB no encontró imágenes para estos juegos" or nil,
            reason = status == "skipped" and "no_asset" or nil,
            processed = #results,
            succeeded = succeeded_count,
            skipped = skipped_count,
            partial = partial_count,
            failed = failed_count,
            results = results,
        })
    end
    return json_encode({ ok = false, error = "no conoce ese trabajo" })
end

local function ui(slot, component, payload)
    return json_encode({ slot = slot, component = component, payload = payload })
end

function ui_resolve(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "no se entiende el encargo" })
    end
    local slot = params.slot
    if slot == 'game.context_actions' then
        -- The app sends back only the game's id, so without one there is nothing to fetch.
        if type(params.game_id or type(params.game) == 'table' and params.game.id) ~= 'number' then
            return 'null'
        end
        return ui(slot, 'actions', { actions = json_array({
            { id = 'steamgriddb.fetch_artwork', label = 'Buscar imágenes en SteamGridDB' },
        }) })
    end
    return 'null'
end

-- Export pure helpers for unit tests without polluting Protocol v1 globals.
_STEAMGRIDDB = {
    json_encode = json_encode,
    json_decode = json_decode,
    url_encode = url_encode,
    is_allowed_https_url = is_allowed_https_url,
    pick_top_assets = pick_top_assets,
    pick_autocomplete_match = pick_autocomplete_match,
    resolve_steam_appid = resolve_steam_appid,
}
