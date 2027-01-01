-- PlayCaddy First-Party Pilot Plugin: Steam Library (Protocol v1, Lua 5.1 sandbox)
-- Self-contained package: zero external libs, zero Core imports, zero modal dialogs.

local PLUGIN_ID = "steam-library"
local MAX_VDF_DEPTH = 32
-- One sync is one call, and the host allows it 10 million Lua steps. A library that
-- needs more is refused with an error instead of aborting halfway. The rates are
-- measured (README, Limits) and cover everything done with a title.
local SYNC_STEPS = 9800000
local MANIFEST_STEPS, MANIFEST_BYTE_STEPS = 9500, 26
-- Per byte of the reply, and per title for replies that hold little about each.
local OWNED_BYTE_STEPS, OWNED_TITLE_STEPS = 14.5, 4300

local ALLOWED_MEDIA_HOSTS = {
    ["store.steampowered.com"] = true,
    ["shared.fastly.steamstatic.com"] = true,
    ["cdn.akamai.steamstatic.com"] = true,
    ["shared.akamai.steamstatic.com"] = true,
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

-- Two 32-bit digests in one pass, as 16 hex characters. Four bytes at a time
-- keeps every product below 2^53, where Lua's numbers are still exact.
local function stable_hash_hex(text)
    local x, y = #text, 2166136261
    text = text .. string.rep('\0', -#text % 16)
    for i = 1, #text, 16 do
        local a, b, c, d, e, f, g, h, k, l, m, n, o, p, q, r = byte(text, i, i + 15)
        x = (x * 65599 + y + a + b * 256 + c * 65536 + d * 16777216) % 4294967296
        y = (y * 1315423 + x + e + f * 256 + g * 65536 + h * 16777216) % 4294967296
        x = (x * 65599 + y + k + l * 256 + m * 65536 + n * 16777216) % 4294967296
        y = (y * 1315423 + x + o + p * 256 + q * 65536 + r * 16777216) % 4294967296
    end
    return string.format('%08x%08x', (x * 65599 + y) % 4294967296, y)
end

local function is_allowed_media_https_url(url)
    if type(url) ~= "string" or #url > 8192 then return false end
    if sub(url, 1, 8) ~= "https://" then return false end
    local slash = find(url, "/", 9, true)
    local host = slash and sub(url, 9, slash - 1) or sub(url, 9)
    if ALLOWED_MEDIA_HOSTS[host] ~= true then return false end
    if find(url, "#", 9, true) ~= nil or find(url, "\\", 9, true) ~= nil then return false end
    if find(url, "[^%w%p]", 9) ~= nil then return false end
    return true
end

local function bit_has_flag(flags, mask)
    if type(flags) ~= "number" or flags < 0 then return false end
    local f = floor(flags)
    return floor(f / mask) % 2 == 1
end

local function normalize_path(p)
    if type(p) ~= "string" then return "" end
    local s = trim(p)
    -- Strip trailing slashes except drive root like "C:\" or "/"
    while #s > 1 do
        local last = sub(s, -1)
        if (last == "\\" or last == "/") and not (#s == 3 and sub(s, 2, 2) == ":") then
            s = sub(s, 1, -2)
        else
            break
        end
    end
    return s
end

local function join_path(base, rel)
    base = normalize_path(base)
    if base == "" then return rel end
    local sep = "\\"
    if find(base, "/", 1, true) and not find(base, "\\", 1, true) then
        sep = "/"
    end
    local clean_rel = string.gsub(rel, "[/\\]+", sep)
    clean_rel = string.gsub(clean_rel, "^" .. (sep == "\\" and "\\" or "/") .. "+", "")
    if sub(base, -1) == sep then
        return base .. clean_rel
    end
    return base .. sep .. clean_rel
end

-- ============================================================================
-- Broker calls
-- ============================================================================

local function decode_reply(ok, raw)
    if not ok then
        return nil, tostring(raw)
    elseif raw == nil or raw == '' then
        return nil
    elseif raw == '{"ok":true}' then
        return true
    end
    return json_decode(raw)
end

local function rpc(method, params_json)
    return decode_reply(pcall(host_call, method, params_json))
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
        if reply[flag] == false then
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

-- What an HTTP answer of Steam means for him.
local function http_reason(status)
    if status == 401 or status == 403 then
        return 'Steam no acepta tu clave'
    elseif status == 429 then
        return 'Steam pide esperar un rato'
    end
    return 'Steam no responde bien (respuesta ' .. status .. ')'
end

local UNCLEAR = 'Steam ha contestado algo que no se entiende'

-- GET a JSON document; `keep` names the members the caller reads.
-- `handle` stands for his key and his Steam number, which the app adds.
local function http_get(url, keep, max_bytes, handle)
    local ok, raw = pcall(host_call, 'http.request', json_encode({
        plugin_id = PLUGIN_ID, method = 'GET', url = url, auth_handle = handle,
    }))
    if not ok or type(raw) ~= 'string' then
        return nil, 'no se pudo hablar con Steam'
    elseif max_bytes and #raw > max_bytes then
        return nil, 'tienes demasiados juegos para traerlos de una vez', true
    end
    local reply = decode_http(raw, keep)
    if not reply then
        return nil, UNCLEAR
    end
    local status = tonumber(reply.status_code or reply.status) or 200
    if status < 200 or status >= 300 then
        return nil, http_reason(status)
    end
    return reply
end

local function report_progress(current, total, status, message)
    -- Passive reporting only: a failure never interrupts a sync.
    call('jobs.progress', {
        job_id = 'steam.sync', current = current, total = total, status = status, message = message,
    })
end

-- ============================================================================
-- Valve KeyValues (VDF / ACF) Pure Lua 5.1 Parser
-- ============================================================================

local function vdf_get(tbl, wanted_key)
    if type(tbl) ~= "table" then return nil end
    local direct = tbl[wanted_key]
    if direct ~= nil then return direct end
    local lw = string.lower(wanted_key)
    for k, v in pairs(tbl) do
        if type(k) == "string" and string.lower(k) == lw then
            return v
        end
    end
    return nil
end

local function vdf_next_token(text, pos)
    local len = #text
    -- Skip whitespace and // comments in O(1) jumps
    while pos <= len do
        local b0 = byte(text, pos)
        if b0 == 32 or b0 == 9 or b0 == 10 or b0 == 13 then
            local _, ws_end = find(text, "^[ \t\r\n]+", pos)
            if ws_end then
                pos = ws_end + 1
            end
        end
        if pos <= len and byte(text, pos) == 47 and byte(text, pos + 1) == 47 then
            local nl = find(text, "\n", pos + 2, true)
            if not nl then
                pos = len + 1
            else
                pos = nl + 1
            end
        else
            break
        end
    end

    if pos > len then
        return nil, nil, pos, nil
    end

    local b = byte(text, pos)
    if b == 123 then -- '{'
        return "lbrace", "{", pos + 1, nil
    elseif b == 125 then -- '}'
        return "rbrace", "}", pos + 1, nil
    elseif b == 34 then -- '"'
        pos = pos + 1
        -- Fast path: ordinary quoted VDF tokens without backslash escapes slice in one jump
        local q = find(text, '"', pos, true)
        if not q then
            return nil, nil, len + 1, "unterminated vdf string"
        end
        local raw = sub(text, pos, q - 1)
        if not find(raw, "\\", 1, true) then
            return "string", raw, q + 1, nil
        end

        local out = {}
        while pos <= len do
            local sp = find(text, '["\\]', pos)
            if not sp then
                return nil, nil, len + 1, "unterminated vdf string"
            end
            if sp > pos then
                out[#out + 1] = sub(text, pos, sp - 1)
            end
            pos = sp
            local cb = byte(text, pos)
            if cb == 34 then
                return "string", concat(out), pos + 1, nil
            else -- '\'
                pos = pos + 1
                if pos > len then
                    return nil, nil, pos, "unterminated vdf escape"
                end
                local esc = sub(text, pos, pos)
                if esc == '"' or esc == "\\" then
                    out[#out + 1] = esc
                elseif esc == "n" then
                    out[#out + 1] = "\n"
                elseif esc == "r" then
                    out[#out + 1] = "\r"
                elseif esc == "t" then
                    out[#out + 1] = "\t"
                else
                    out[#out + 1] = esc
                end
                pos = pos + 1
            end
        end
        return nil, nil, pos, "unterminated vdf string"
    else
        -- Unquoted token (O(token_len): search for '//' ONLY inside the bounded token slice)
        local stop = find(text, '[ \t\r\n{}"]', pos)
        local end_pos = stop or (len + 1)
        local tok = sub(text, pos, end_pos - 1)
        local cmt = find(tok, "//", 1, true)
        if cmt then
            end_pos = pos + cmt - 1
            tok = sub(tok, 1, cmt - 1)
        end
        return "string", tok, end_pos, nil
    end
end

local function parse_vdf(text)
    if type(text) ~= "string" then
        return nil, "vdf input must be string"
    end
    -- Strip optional UTF-8 BOM
    if sub(text, 1, 3) == "\239\187\191" then
        text = sub(text, 4)
    end

    local root = {}
    local stack = { root }
    local pos = 1

    while true do
        -- Most of a manifest is plain pairs; one pattern reads each of them.
        local key, value, after = match(text, '^%s*"([^"\\]*)"%s*"([^"\\]*)"()', pos)
        while key do
            stack[#stack][key], pos = value, after
            key, value, after = match(text, '^%s*"([^"\\]*)"%s*"([^"\\]*)"()', pos)
        end
        local kind, val, next_pos, err = vdf_next_token(text, pos)
        if err then return nil, err end
        pos = next_pos

        if kind == nil then
            if #stack ~= 1 then
                return nil, "unclosed vdf block"
            end
            return root, nil
        elseif kind == "rbrace" then
            if #stack <= 1 then
                return nil, "unexpected closing brace in vdf"
            end
            stack[#stack] = nil
        elseif kind == "lbrace" then
            return nil, "unexpected opening brace without key in vdf"
        elseif kind == "string" then
            local key = val
            local vkind, vval, vpos, verr = vdf_next_token(text, pos)
            if verr then return nil, verr end
            if vkind == nil then
                return nil, "expected value or block for key '" .. key .. "'"
            end
            pos = vpos
            local current = stack[#stack]
            if vkind == "lbrace" then
                if #stack >= MAX_VDF_DEPTH then
                    return nil, "vdf nesting depth exceeded"
                end
                local child = {}
                current[key] = child
                stack[#stack + 1] = child
            elseif vkind == "string" then
                current[key] = vval
            else
                return nil, "unexpected token after key '" .. key .. "'"
            end
        end
    end
end

-- ============================================================================
-- Steam manifests
-- ============================================================================

local function parse_libraryfolders_vdf(vdf_text)
    local root, err = parse_vdf(vdf_text)
    if err then return nil, err end
    local section = vdf_get(root, "libraryfolders")
    if type(section) ~= "table" then
        return nil, "missing libraryfolders root block"
    end

    local keys = {}
    for k, _ in pairs(section) do
        if is_digits(tostring(k)) then
            keys[#keys + 1] = tostring(k)
        end
    end
    table.sort(keys, function(a, b) return tonumber(a) < tonumber(b) end)

    local folders, bad = {}, nil
    for i = 1, #keys do
        local idx = keys[i]
        local entry = section[idx]
        local known = #folders
        if type(entry) == "table" then
            local raw_path = vdf_get(entry, "path")
            if type(raw_path) == "string" and trim(raw_path) ~= "" then
                local apps_map = {}
                local raw_apps = vdf_get(entry, "apps")
                if type(raw_apps) == "table" then
                    for appid, sz in pairs(raw_apps) do
                        local sid = tostring(appid)
                        if is_digits(sid) then
                            apps_map[sid] = tonumber(sz) or 0
                        end
                    end
                end
                folders[#folders + 1] = {
                    index = idx,
                    path = normalize_path(raw_path),
                    label = trim(tostring(vdf_get(entry, "label") or "")),
                    apps = apps_map,
                }
            end
        elseif type(entry) == "string" and trim(entry) ~= "" then
            -- Legacy libraryfolders.vdf format: "1" "D:\\SteamLibrary"
            folders[#folders + 1] = {
                index = idx,
                path = normalize_path(entry),
                label = "",
                apps = {},
            }
        end
        if #folders == known then
            bad = "library " .. idx .. " has no path"
        end
    end
    return folders, #folders == 0 and "no libraries listed" or bad
end

local function parse_appmanifest_acf(acf_text, library_path)
    local root, err = parse_vdf(acf_text)
    if err then return nil, err end
    local app = vdf_get(root, "AppState")
    if type(app) ~= "table" then
        return nil, "missing AppState block"
    end

    local appid = trim(tostring(vdf_get(app, "appid") or ""))
    if not is_digits(appid) then
        return nil, "missing or invalid appid"
    end

    local name = trim(tostring(vdf_get(app, "name") or ""))
    local installdir = trim(tostring(vdf_get(app, "installdir") or ""))
    local size_on_disk = tonumber(vdf_get(app, "SizeOnDisk"))
    local state_flags = tonumber(vdf_get(app, "StateFlags"))
    if not state_flags then
        return nil, "missing or invalid StateFlags"
    end
    local last_updated = tonumber(vdf_get(app, "LastUpdated"))

    -- Steam StateFlags: bit 4 (StateFullyInstalled) marks a ready installation.
    local is_installed = bit_has_flag(state_flags, 4)

    local install_directory = ""
    if installdir ~= "" then
        if type(library_path) == "string" and trim(library_path) ~= "" then
            install_directory = join_path(join_path(library_path, "steamapps\\common"), installdir)
        else
            install_directory = installdir
        end
    end

    return {
        appid = string.format("%.0f", appid),
        name = name ~= "" and name or ("Juego de Steam " .. appid),
        installdir = installdir,
        install_directory = install_directory,
        install_size = size_on_disk and floor(size_on_disk) or nil,
        state_flags = floor(state_flags),
        is_installed = is_installed,
        last_updated = last_updated and floor(last_updated) or nil,
    }, nil
end

-- ============================================================================
-- Owned games and storefront replies
-- ============================================================================

-- The only members a sync reads from GetOwnedGames.
local OWNED_KEEP = {
    response = true, games = true,
    appid = true, name = true, playtime_forever = true, playtime_2weeks = true, rtime_last_played = true,
}

local function valid_appid(item)
    local id = type(item) == 'table' and tonumber(item.appid)
    return id and id >= 0 and id == floor(id) and id or nil
end

-- The games of a decoded GetOwnedGames document, one record per appid.
local function owned_games(doc)
    if type(doc) ~= 'table' or type(doc.response) ~= 'table' then
        return nil, 'invalid GetOwnedGames response envelope'
    end
    local list = doc.response.games
    if list ~= nil and not is_json_array(list) then
        return nil, 'response.games is not an array'
    end
    local games, seen = {}, {}
    for i = 1, list and #list or 0 do
        local id = valid_appid(list[i])
        if id and not seen[id] then
            seen[id] = true
            list[i].appid = id
            games[#games + 1] = list[i]
        end
    end
    return games
end

local function text_list(value)
    local list = json_array()
    for i = 1, type(value) == "table" and #value or 0 do
        if type(value[i]) == "string" and value[i] ~= "" then
            list[#list + 1] = value[i]
        end
    end
    return list
end

local function store_details(doc, appid)
    local key = tostring(appid)
    if type(doc) ~= "table" or type(doc[key]) ~= "table" then
        return nil, "Steam no conoce este juego"
    end
    local entry = doc[key]
    if entry.success ~= true or type(entry.data) ~= "table" then
        return nil, "Steam no da datos de este juego"
    end
    local d = entry.data
    local genres = json_array({})
    if type(d.genres) == "table" then
        for i = 1, #d.genres do
            local g = d.genres[i]
            if type(g) == "table" and type(g.description) == "string" and g.description ~= "" then
                genres[#genres + 1] = g.description
            end
        end
    end
    local release_date = nil
    if type(d.release_date) == "table" and type(d.release_date.date) == "string" and d.release_date.date ~= "" then
        release_date = d.release_date.date
    end
    local critic_score = nil
    if type(d.metacritic) == "table" and type(d.metacritic.score) == "number" then
        critic_score = floor(d.metacritic.score)
    end

    return {
        appid = key,
        name = trim(tostring(d.name or "")),
        short_description = type(d.short_description) == "string" and d.short_description or "",
        developers = text_list(d.developers),
        publishers = text_list(d.publishers),
        genres = genres,
        release_date = release_date,
        critic_score = critic_score,
        header_image = type(d.header_image) == "string" and d.header_image or nil,
        background = type(d.background) == "string" and d.background ~= "" and d.background or nil,
    }, nil
end

-- ============================================================================
-- Plugin State & Protocol v1 Handlers
-- ============================================================================

local STATE = {
    initialized = false,
    cancelled = false,
    steam_root = "",
    launch_seq = 0,
}

local function load_kv(key)
    local reply = call('kv.get', { key = key })
    if type(reply) == 'table' and reply.found ~= false then
        return reply.value
    end
    return nil
end

-- `revision` must differ whenever `value` does.
local function save_kv(key, value, revision)
    return refused('kv.set', call('kv.set', {
        key = key,
        value = value,
        idempotency_key = 'steam-library:kv:' .. key .. ':' .. revision,
    }))
end

local function resolve_config(params)
    local stored = load_kv("config")
    if type(stored) ~= "table" then stored = {} end
    local steam_root = trim(tostring(params.steam_root or stored.steam_root or STATE.steam_root or ""))
    STATE.steam_root = steam_root
    return {
        steam_root = steam_root,
        scan_local = params.scan_local ~= false,
        sync_web_api = params.sync_web_api ~= false,
        force = params.force == true,
        include_free_games = params.include_free_games ~= false,
    }
end

-- One member of an fs.read reply, or nil and the reason.
local function read_steam(op, path, member)
    local reply, err = call('fs.read', { scope = 'steam', op = op, path = path })
    if err then
        return nil, err
    elseif type(reply) ~= 'table' or reply.ok == false or reply.error ~= nil or reply[member] == nil then
        return nil, tostring(type(reply) == 'table' and reply.error or 'empty reply')
    end
    return reply[member], nil, reply.path
end

local function same_folder(a, b)
    return a:gsub('/', '\\'):lower() == b:gsub('/', '\\'):lower()
end

-- What Steam installs to run games and is not one: redistributables, SteamVR, the Linux runtimes and Proton.
local EXCLUDED_APPIDS = {
    ['228980'] = true, ['250820'] = true, ['1070560'] = true, ['1391110'] = true, ['1628350'] = true,
    ['1493710'] = true, ['1887720'] = true, ['2348590'] = true, ['2805730'] = true,
}

-- Read every manifest of every Steam library: the installed games by appid, and
-- whether the scan was complete. Only a complete scan may say that a game is not
-- installed, so whatever is missing, unreadable or odd makes it incomplete.
-- Without a folder the app looks in the one that Windows names for Steam, and its
-- answer says which.
local function scan_libraries(steam_root, warnings)
    local by_appid, complete, steps_left = {}, true, SYNC_STEPS
    local function incomplete(what, reason)
        complete = false
        warnings[#warnings + 1] = what .. ': ' .. tostring(reason)
    end

    local folders, err
    local text, unread, place = read_steam('read_file', join_path(steam_root, 'steamapps\\libraryfolders.vdf'), 'content')
    if steam_root == '' then
        steam_root = type(place) == 'string' and match(place, '^(.*)[/\\]steamapps[/\\][^/\\]+$') or ''
        if steam_root == '' then
            -- No Steam on this PC: nothing to look at, and nothing to say about what is installed.
            return {}, false, SYNC_STEPS
        end
    end
    if type(text) == 'string' then
        folders, err = parse_libraryfolders_vdf(text)
    else
        err = unread or 'invalid content'
    end
    if err then
        incomplete('libraryfolders.vdf', err)
        folders = folders or {}
    end
    -- Old Steam versions list only the libraries outside the Steam folder.
    local has_root = false
    for _, folder in ipairs(folders) do
        has_root = has_root or same_folder(folder.path, normalize_path(steam_root))
    end
    if not has_root then
        folders[#folders + 1] = { path = steam_root, apps = {} }
    end

    for _, folder in ipairs(folders) do
        local steamapps = join_path(folder.path, 'steamapps')
        local entries, unlisted = read_steam('list_dir', steamapps, 'entries')
        if not is_json_array(entries) then
            incomplete(steamapps, unlisted or 'invalid listing')
            entries = {}
        end
        local listed = {}
        for _, entry in ipairs(entries) do
            local name = type(entry) == 'table' and entry.name or entry
            if type(name) ~= 'string' then
                incomplete(steamapps, 'invalid listing')
                break
            end
            local appid = match(name, '^appmanifest_(%d+)%.acf$')
            if appid and not EXCLUDED_APPIDS[appid] then
                listed[appid] = true
            end
        end
        for appid in pairs(folder.apps) do
            if not listed[appid] and not EXCLUDED_APPIDS[appid] then
                incomplete(steamapps, 'no manifest for app ' .. appid)
                break
            end
        end
        for appid in pairs(listed) do
            if STATE.cancelled or steps_left < 0 then
                return by_appid, false, steps_left
            end
            -- A game moved between libraries can leave an old manifest behind.
            if not (by_appid[appid] and by_appid[appid].is_installed) then
                local file = 'appmanifest_' .. appid .. '.acf'
                local acf, reason = read_steam('read_file', join_path(steamapps, file), 'content')
                local game
                if type(acf) == 'string' then
                    steps_left = steps_left - MANIFEST_STEPS - #acf * MANIFEST_BYTE_STEPS
                    game, reason = parse_appmanifest_acf(acf, folder.path)
                end
                if game and game.appid ~= appid then
                    game, reason = nil, 'it describes app ' .. game.appid
                end
                if game then
                    by_appid[appid] = game
                else
                    incomplete(file, reason or 'invalid content')
                end
            end
        end
    end
    return by_appid, complete, steps_left
end

-- The word that stands for his key in this job, or nothing when he has not filled in both fields.
local function steam_handle()
    local reply = call('auth.request', { provider = 'steam', interactive = false })
    if type(reply) == 'table' and reply.ok == true and type(reply.handle) == 'string' then
        return reply.handle
    end
    return nil
end

-- The owned games, or none and the reason when the library is too large to sync.
local function collect_web_games(params, cfg, steps_left, warnings, errors)
    local doc, err
    local max_bytes = floor(steps_left / OWNED_BYTE_STEPS)
    if type(params.owned_games_json) == 'string' then
        if #params.owned_games_json > max_bytes then
            return {}, 'tienes demasiados juegos para traerlos de una vez'
        end
        doc, err = json_decode(params.owned_games_json, OWNED_KEEP)
    else
        local handle = steam_handle()
        STATE.no_keys = handle == nil
        if not handle then
            return {}
        end
        local reply, too_large
        reply, err, too_large = http_get('https://api.steampowered.com/IPlayerService/GetOwnedGames/v1/'
            .. '?include_appinfo=1&include_played_free_games=' .. (cfg.include_free_games and '1' or '0')
            .. '&format=json', OWNED_KEEP, max_bytes, handle)
        if too_large then
            return {}, err
        elseif not reply then
            errors[#errors + 1] = 'no se pudieron pedir tus juegos: ' .. err
            return {}
        end
        doc, err = reply.body, reply.body_error
    end
    local games
    if not err then
        games, err = owned_games(doc)
    end
    if err then
        warnings[#warnings + 1] = 'GetOwnedGames parse failed: ' .. err
    end
    return games or {}
end

-- Add the installed games the web list lacks; the result is in appid order.
local function merge_games(games, by_appid)
    local owned = {}
    for i = 1, #games do
        owned[games[i].appid] = true
    end
    for appid in pairs(by_appid) do
        local id = tonumber(appid)
        if not owned[id] then
            games[#games + 1] = { appid = id, local_only = true }
        end
    end
    table.sort(games, function(a, b) return a.appid < b.appid end)
    return games
end

-- One games.propose request. Written out by hand: a thousand of them through
-- json_encode would need 20 MB, and the host allows 16.
local function proposal_json(appid, name, fields, preserve_local, fingerprint)
    local parts = {
        '{"plugin_id":"steam-library","source":"steam","store_game_id":"', appid,
        '","idempotency_key":"steam-library:game:', appid, ':', fingerprint,
        '","name":', json_string(name),
        ',"actions":[{"ordinal":0,"name":"Jugar en Steam","action_type":"url","path":"steam://run/', appid,
        '","arguments":"","working_dir":"","is_play_action":true}]',
        ',"links":[{"name":"Steam","url":"https://store.steampowered.com/app/', appid, '/"}]',
        ',"playtime_merge_policy":"baseline_only_preserve_native","preserve_local_install_state":',
        tostring(preserve_local),
    }
    for i = 1, #fields, 2 do
        if fields[i + 1] ~= '' then
            parts[#parts + 1] = fields[i]
            parts[#parts + 1] = fields[i + 1]
        end
    end
    parts[#parts + 1] = '}'
    return concat(parts)
end

-- A game's fingerprint, and its games.propose request unless that is unchanged.
local function prepare_game(appid, game, loc, scan_clean, known, force)
    local name = loc and loc.name or trim(game.name)
    if name == '' then
        name = 'Juego de Steam ' .. appid
    end
    -- Only an installed manifest or a complete scan says where a game stands: a leftover
    -- manifest may belong to a game moved to a drive that is unplugged now.
    local preserve_local = not scan_clean and not (loc and loc.is_installed)
    local installed, directory, size, updated = '', '', '', ''
    if not preserve_local then
        installed = loc and loc.is_installed and 'true' or 'false'
        directory = json_string(loc and loc.install_directory or '')
        size = loc and loc.install_size and string.format('%.0f', loc.install_size) or ''
        updated = loc and loc.last_updated and string.format('%.0f', loc.last_updated) or ''
    end
    -- Playtime is a baseline: Core keeps the sessions PlayCaddy measured itself.
    local playtime, played = '', tonumber(game.rtime_last_played) or 0
    local minutes = tonumber(game.playtime_forever)
    if minutes and minutes * 60 >= 1 and minutes * 60 <= 3153600000 then
        playtime = string.format('%.0f', floor(minutes * 60))
    end
    played = played > 0 and string.format('%.0f', floor(played)) or ''
    local fingerprint = stable_hash_hex(concat(
        { appid, name, installed, directory, size, playtime, updated, played, game.playtime_2weeks or '' }, '|'))
    if known == fingerprint and not force then
        return fingerprint
    end
    return fingerprint, proposal_json(appid, name, {
        ',"is_installed":', installed,
        ',"install_directory":', directory,
        ',"install_size":', size,
        ',"last_updated":', updated,
        ',"playtime_baseline_s":', playtime,
        ',"last_activity_unix":', played,
    }, preserve_local, fingerprint)
end

-- Send one proposal; returns why the host did not take it, or nil. Decoding every
-- reply would cost a sixth of the sync, and the replies differ only in the new record's
-- id. So a reply equal to the last confirmed one except for its first number, when that
-- is positive and no status, is a confirmation too.
local function propose(request, confirmed)
    local ok, raw = pcall(host_call, 'games.propose', request)
    local head, number, tail = match(ok and type(raw) == 'string' and raw or '', '^(%D*)(%d+)(.*)$')
    if head and head == confirmed.head and tail == confirmed.tail and tonumber(number) > 0 then
        return nil
    end
    local err = refused('games.propose', decode_reply(ok, raw))
    if head and not err and not find(head, 'status', 1, true) then
        confirmed.head, confirmed.tail = head, tail
    end
    return err
end

local function count(number, one, many)
    return string.format('%.0f', number) .. ' ' .. (number == 1 and one or many)
end

local function run_sync(params)
    STATE.cancelled, STATE.no_keys = false, false
    local cfg = resolve_config(params)
    local warnings, errors = json_array(), json_array()
    report_progress(0, 100, 'running', 'Mirando tu biblioteca de Steam')

    local by_appid, scan_clean, steps_left = {}, false, SYNC_STEPS
    if cfg.scan_local then
        by_appid, scan_clean, steps_left = scan_libraries(cfg.steam_root, warnings)
    end
    local games, refusal = {}, nil
    if steps_left < 0 then
        refusal = 'hay demasiados juegos instalados para mirarlos de una vez'
    elseif cfg.sync_web_api and not STATE.cancelled then
        report_progress(30, 100, 'running', 'Pidiendo tus juegos a Steam')
        games, refusal = collect_web_games(params, cfg, steps_left, warnings, errors)
        if #games * OWNED_TITLE_STEPS > steps_left then
            refusal = 'tienes demasiados juegos (' .. #games .. ') para traerlos de una vez'
        end
    end
    if refusal then
        -- Half a library would look like a whole one: propose and store nothing.
        errors[#errors + 1] = refusal
        games, by_appid = {}, {}
    end
    games = merge_games(games, by_appid)

    -- One entry per title; titles this sync did not see keep theirs.
    local fingerprints = load_kv('sync_fingerprints')
    if type(fingerprints) ~= 'table' then
        fingerprints = {}
    end

    local summary = {
        cancelled = false,
        proposed = 0,
        skipped_unchanged = 0,
        local_installed = 0,
        web_owned = 0,
        local_scan_clean = scan_clean,
        total_discovered = #games,
        warnings = warnings,
        errors = errors,
    }
    -- Prepare every request before sending the first: preparing is nearly all of the
    -- cost, so a call the host stops for its steps has not proposed half a library.
    local pending, recent = {}, {}
    for i = 1, #games do
        local game = games[i]
        local appid = string.format('%.0f', game.appid)
        local loc = by_appid[appid]
        if loc and loc.is_installed then
            summary.local_installed = summary.local_installed + 1
        end
        if not game.local_only then
            summary.web_owned = summary.web_owned + 1
            local minutes = tonumber(game.playtime_2weeks)
            if minutes and minutes >= 0 and minutes <= 20160 then
                recent[appid] = minutes
            end
            game.playtime_2weeks = recent[appid]
        end
        local fingerprint, request = prepare_game(appid, game, loc, scan_clean, fingerprints[appid], cfg.force)
        if request then
            pending[#pending + 1] = { appid = appid, fingerprint = fingerprint, request = request }
        else
            summary.skipped_unchanged = summary.skipped_unchanged + 1
        end
    end
    local changed, confirmed = false, {}
    for i = 1, #pending do
        if STATE.cancelled then
            break
        end
        local title = pending[i]
        local err = propose(title.request, confirmed)
        if err then
            errors[#errors + 1] = 'No se pudo guardar uno de tus juegos de Steam: ' .. err
            title.fingerprint = nil
        else
            summary.proposed = summary.proposed + 1
        end
        changed = changed or fingerprints[title.appid] ~= title.fingerprint
        fingerprints[title.appid] = title.fingerprint
    end
    -- Protocol v1 has no recent-time column. Keep Steam's rolling snapshot in minutes, not in the baseline.
    if not STATE.cancelled and summary.web_owned > 0 and next(recent) then
        local err = save_kv('playtime_2weeks', recent, stable_hash_hex(json_encode(recent)))
        if err then warnings[#warnings + 1] = 'No se pudo guardar el tiempo reciente de Steam' end
    end
    if changed then
        local all = {}
        for _, fingerprint in pairs(fingerprints) do
            all[#all + 1] = fingerprint
        end
        local unsaved = save_kv('sync_fingerprints', fingerprints, stable_hash_hex(concat(all)))
        if unsaved then
            warnings[#warnings + 1] = 'la próxima vez se vuelven a mandar estos juegos: ' .. unsaved
        end
    end
    if STATE.cancelled then
        summary.cancelled, summary.ok = true, false
        report_progress(0, 100, 'cancelled', 'Cancelado')
        return summary
    end

    summary.ok = #errors == 0
    summary.error = errors[1]
    if summary.ok and type(params.now_s) == 'number' then
        -- Each job is a new process, so what his card says is kept by the app.
        local last = { at = floor(params.now_s), games = #games, no_keys = STATE.no_keys }
        save_kv('last_sync', last, last.at .. ':' .. last.games .. ':' .. tostring(last.no_keys))
    end
    report_progress(100, 100, summary.ok and 'succeeded' or 'failed',
        summary.ok and count(summary.proposed, 'juego puesto al día', 'juegos puestos al día') or errors[1])
    return summary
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

--- Require explicit Steam store provenance; never treat
--- arbitrary numeric store IDs from GOG/Epic/IGDB/etc. as Steam AppIDs, and reject
--- non-empty non-Steam sources[] even if a stray steam_appid field is present.
local function resolve_steam_provenance(game)
    if type(game) ~= "table" then return false, "" end
    local src = string.lower(trim(tostring(game.primary_source or game.source or "")))
    local pid = string.lower(trim(tostring(game.plugin_id or "")))

    -- If game.sources is non-empty, require an explicit Steam source entry inside it.
    if type(game.sources) == "table" and #game.sources > 0 then
        for i = 1, #game.sources do
            local entry = game.sources[i]
            if type(entry) == "table" then
                local esrc = string.lower(trim(tostring(entry.source or entry.provider or "")))
                local epid = string.lower(trim(tostring(entry.plugin_id or "")))
                if is_steam_source_id(esrc) or is_steam_source_id(epid) then
                    local candidate = trim(tostring(entry.store_game_id or entry.appid or ""))
                    return true, is_digits(candidate) and candidate or ""
                end
            end
        end
        return false, ""
    end

    if is_steam_source_id(src) or is_steam_source_id(pid) then
        local candidate = trim(tostring(game.steam_appid or game.store_game_id or game.appid or ""))
        return true, is_digits(candidate) and candidate or ""
    end

    -- Allow explicit steam_appid only when no conflicting non-Steam source is declared
    local explicit_steam_id = trim(tostring(game.steam_appid or ""))
    if src == "" and pid == "" and is_digits(explicit_steam_id) then
        return true, explicit_steam_id
    end

    return false, ""
end

-- The AppID of the game a call is about. The app sends only the game's own id.
local function steam_game(params)
    params.plugin_id = nil -- Names the plugin the call is for, not the game's store.
    local game = type(params.game) == 'table' and params.game or library_game(params.game_id) or params
    local is_steam, appid = resolve_steam_provenance(game)
    return game, is_steam, appid
end

local function requested_appid(params)
    if params.appid ~= nil then
        return trim(tostring(params.appid))
    end
    local _, _, appid = steam_game(params)
    return appid
end

-- ============================================================================
-- Global Protocol v1 Entrypoints (called by core/plugins/host.blood)
-- ============================================================================

function initialize(params_json)
    local params = json_decode(params_json or "{}") or {}
    STATE.initialized = true
    STATE.cancelled = false
    if type(params.steam_root) == "string" then
        STATE.steam_root = normalize_path(params.steam_root)
    end
    return json_encode({
        ok = true,
        plugin_id = PLUGIN_ID,
        protocol = 1,
    })
end

function cancel(_params_json)
    STATE.cancelled = true
    return json_encode({ ok = true, cancelled = true })
end

function shutdown(_params_json)
    STATE.cancelled = true
    STATE.initialized = false
    STATE.launch_seq = 0
    return json_encode({ ok = true })
end

function library_sync(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "no se entiende el encargo" })
    end
    return json_encode(run_sync(params))
end

function metadata_resolve(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "no se entiende el encargo" })
    end
    local appid = trim(tostring(params.store_game_id or requested_appid(params)))
    if not is_digits(appid) then
        return json_encode({ ok = false, error = "este juego no tiene número de Steam" })
    end

    local doc, derr
    if type(params.appdetails_json) == "string" then
        doc, derr = json_decode(params.appdetails_json)
    else
        local keep = {
            [appid] = true, success = true, data = true, name = true, short_description = true,
            developers = true, publishers = true, genres = true, description = true,
            release_date = true, date = true, metacritic = true, score = true,
            header_image = true, background = true,
        }
        local reply, herr = http_get("https://store.steampowered.com/api/appdetails?appids=" .. appid .. "&l=english", keep)
        if not reply then
            return json_encode({ ok = false, appid = appid, error = "no se pudo mirar la tienda: " .. herr })
        end
        doc, derr = reply.body, reply.body_error
    end
    local meta
    if derr then
        derr = UNCLEAR
    else
        meta, derr = store_details(doc, appid)
    end
    if derr then
        return json_encode({ ok = false, appid = appid, error = derr })
    end

    local imported_media = json_array()
    local warnings = json_array()
    local target_game = trim(tostring(params.game_id or params.external_id or ""))
    if params.import_media == true and target_game ~= "" and meta.background then
        if not is_allowed_media_https_url(meta.background) then
            warnings[1] = "rejected undeclared media URL for background"
        else
            local merr = refused("media.import", call("media.import", {
                idempotency_key = "steam-library:media:" .. target_game .. ":" .. appid .. ":background:" .. stable_hash_hex(meta.background),
                game_id = params.game_id,
                external_id = params.external_id,
                role = "background",
                source = "steam",
                url = meta.background,
                replace_policy = "atomic_new_file",
            }))
            if merr then
                warnings[1] = "media.import(background) failed: " .. merr
            else
                imported_media[1] = "background"
            end
        end
    end

    return json_encode({
        ok = true,
        appid = appid,
        metadata = meta,
        imported_media = imported_media,
        warnings = warnings,
    })
end

local function next_persisted_launch_token(params)
    local req_id = trim(tostring(params.request_id or params.correlation_id or ""))
    if req_id ~= "" then
        return req_id, nil
    end
    local persisted = tonumber(load_kv("launch_seq")) or 0
    local cur = STATE.launch_seq
    if persisted > cur then cur = persisted end
    local next_seq = floor(cur) + 1
    if save_kv("launch_seq", next_seq, next_seq) then
        return nil, "PlayCaddy no pudo guardar el paso anterior"
    end
    STATE.launch_seq = next_seq
    local ts = trim(tostring(params.timestamp or params.nonce or ""))
    if ts ~= "" then
        return "seq-" .. tostring(next_seq) .. ":" .. ts, nil
    end
    return "seq-" .. tostring(next_seq), nil
end

function action_invoke(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "no se entiende el encargo" })
    end
    local action = tostring(params.action or params.action_id or "")
    if action == "steam.sync" then
        return json_encode(run_sync(params))
    elseif action == "steam.scan_local" then
        params.scan_local = true
        params.sync_web_api = false
        return json_encode(run_sync(params))
    elseif action == "steam.open_store" or action == "steam.verify_files" then
        local appid = requested_appid(params)
        if not is_digits(appid) then
            return json_encode({ ok = false, action = action, error = "este juego no es de Steam" })
        end
        local uri = action == "steam.open_store"
            and ("steam://store/" .. appid)
            or ("steam://validate/" .. appid)
        local req_token, tok_err = next_persisted_launch_token(params)
        if tok_err or not req_token then
            return json_encode({ ok = false, action = action, appid = appid, error = tok_err or "PlayCaddy no pudo guardar el paso anterior" })
        end
        local lerr = refused("launch.request", call("launch.request", {
            idempotency_key = "steam-library:action:" .. action .. ":" .. appid .. ":" .. stable_hash_hex(req_token),
            action_type = "url",
            path = uri,
        }))
        if lerr then
            return json_encode({ ok = false, action = action, appid = appid, error = lerr })
        end
        return json_encode({ ok = true, action = action, appid = appid, uri = uri })
    end
    return json_encode({ ok = false, error = "no conoce esa acción" })
end

function job_run(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "no se entiende el encargo" })
    end
    local kind = tostring(params.kind or params.job or "steam.sync")
    if type(params.payload) == "table" then
        params = params.payload
    end
    if kind == "steam.sync" then
        return json_encode(run_sync(params))
    elseif kind == "steam.scan_local" then
        params.scan_local = true
        params.sync_web_api = false
        return json_encode(run_sync(params))
    elseif kind == "steam.metadata_refresh" then
        return metadata_resolve(json_encode(params))
    end
    return json_encode({ ok = false, error = "no conoce ese trabajo" })
end

-- How long ago something was. Lua has no clock: the app sends the time with every call.
local function ago(seconds)
    if seconds < 60 then
        return 'Hace un momento'
    elseif seconds < 3600 then
        return 'Hace ' .. count(floor(seconds / 60), 'minuto', 'minutos')
    elseif seconds < 86400 then
        return 'Hace ' .. count(floor(seconds / 3600), 'hora', 'horas')
    end
    return 'Hace ' .. count(floor(seconds / 86400), 'día', 'días')
end

-- What his card says: when it last looked, how many games, and what is missing if something is.
local function card_rows(params)
    local last, rows = load_kv('last_sync'), json_array()
    if type(last) == 'table' and type(last.at) == 'number' and type(last.games) == 'number' then
        rows[1] = { label = 'Última actualización', value = ago((tonumber(params.now_s) or last.at) - last.at) }
        rows[2] = { label = 'Juegos', value = string.format('%.0f', last.games) }
    else
        rows[1] = { label = 'Última actualización', value = 'Nunca' }
    end
    if type(last) == 'table' and last.no_keys == true then
        -- Right until the next update, so it names that step too.
        rows[#rows + 1] = { label = 'Falta', value = 'Tu clave y tu número de Steam. Escríbelos aquí y actualiza' }
    end
    return rows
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
    if slot == 'settings.steam-library' then
        return ui(slot, 'metadata-rows', { rows = card_rows(params) })
    elseif slot ~= 'game.context_actions' then
        return 'null'
    end

    local game, is_steam, appid = steam_game(params)
    if not is_steam then
        return 'null'
    elseif appid == '' then
        return 'null'
    end
    local actions = json_array({ { id = 'steam.open_store', label = 'Ver en la tienda de Steam' } })
    if game.is_installed == true then
        actions[2] = { id = 'steam.verify_files', label = 'Comprobar los archivos en Steam' }
    end
    return ui(slot, 'actions', { actions = actions })
end

-- Export pure helpers for unit tests without polluting Protocol v1 globals.
_STEAM_LIBRARY = {
    json_encode = json_encode,
    json_decode = json_decode,
    parse_vdf = parse_vdf,
    parse_libraryfolders_vdf = parse_libraryfolders_vdf,
    parse_appmanifest_acf = parse_appmanifest_acf,
    owned_games = owned_games,
    is_allowed_media_https_url = is_allowed_media_https_url,
    stable_hash_hex = stable_hash_hex,
    resolve_steam_provenance = resolve_steam_provenance,
}
