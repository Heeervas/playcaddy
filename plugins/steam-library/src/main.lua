-- PlayCaddy First-Party Pilot Plugin: Steam Library (Protocol v1, Lua 5.1 sandbox)
-- Self-contained package: zero external libs, zero Core imports, zero modal dialogs.

local PLUGIN_ID = "steam-library"
local MAX_VDF_DEPTH = 32
-- Reading a GetOwnedGames reply costs up to 5 of the host's 500,000 steps per
-- byte. A larger one (about 210 titles) would abort the call mid-sync, so it is
-- refused with an error the user can see.
local MAX_OWNED_BYTES = 84000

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

local function is_valid_api_key(s)
    return type(s) == "string" and #s >= 16 and #s <= 128 and match(s, "^[%x%w_%-]+$") ~= nil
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

-- GET a JSON document; `keep` names the members the caller reads.
local function http_get(url, keep, max_bytes)
    local ok, raw = pcall(host_call, 'http.request', json_encode({ plugin_id = PLUGIN_ID, method = 'GET', url = url }))
    if not ok or type(raw) ~= 'string' then
        return nil, tostring(raw or 'empty response')
    elseif max_bytes and #raw > max_bytes then
        return nil, 'the reply is too large to sync (' .. #raw .. ' bytes, limit ' .. max_bytes .. ')'
    end
    local reply, err = decode_http(raw, keep)
    if not reply then
        return nil, err
    end
    local status = tonumber(reply.status_code or reply.status) or 200
    if status < 200 or status >= 300 then
        return nil, 'HTTP ' .. status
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

    local folders = {}
    for i = 1, #keys do
        local idx = keys[i]
        local entry = section[idx]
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
    end
    return folders, nil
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
    local state_flags = tonumber(vdf_get(app, "StateFlags")) or 0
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
        name = name ~= "" and name or ("Steam App " .. appid),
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
    appid = true, name = true, playtime_forever = true, rtime_last_played = true,
}

local function valid_appid(item)
    local id = type(item) == 'table' and tonumber(item.appid)
    return id and id >= 0 and id == floor(id) and id or nil
end

-- The games of a decoded GetOwnedGames document in appid order, one per appid.
local function owned_games(doc)
    if type(doc) ~= 'table' or type(doc.response) ~= 'table' then
        return nil, 'invalid GetOwnedGames response envelope'
    end
    local list = doc.response.games
    if list == nil then
        return {}
    elseif not is_json_array(list) then
        return nil, 'response.games is not an array'
    end
    local last, clean = -1, true
    for i = 1, #list do
        local id = valid_appid(list[i])
        if not id or id <= last then
            clean = false
            break
        end
        list[i].appid, last = id, id
    end
    if clean then
        return list
    end
    local by_id, ids, games = {}, {}, {}
    for i = 1, #list do
        local id = valid_appid(list[i])
        if id and not by_id[id] then
            ids[#ids + 1] = id
            by_id[id] = list[i]
        end
    end
    table.sort(ids)
    for i = 1, #ids do
        games[i] = by_id[ids[i]]
        games[i].appid = ids[i]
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
        return nil, "missing appdetails entry for appid " .. key
    end
    local entry = doc[key]
    if entry.success ~= true or type(entry.data) ~= "table" then
        return nil, "storefront lookup unsuccessful for appid " .. key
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
    steam_id = "",
    has_api_key = false,
    last_sync_summary = nil,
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
    return call('kv.set', {
        key = key,
        value = value,
        idempotency_key = 'steam-library:kv:' .. key .. ':' .. revision,
    })
end

local function resolve_config(params)
    local stored = load_kv("config")
    if type(stored) ~= "table" then stored = {} end
    local steam_root = trim(tostring(params.steam_root or stored.steam_root or STATE.steam_root or ""))
    local steam_id = trim(tostring(params.steam_id or stored.steam_id or STATE.steam_id or ""))
    local api_key = trim(tostring(params.api_key or stored.api_key or ""))
    STATE.steam_root = steam_root
    STATE.steam_id = steam_id
    STATE.has_api_key = is_valid_api_key(api_key)
    return {
        steam_root = steam_root,
        steam_id = steam_id,
        api_key = api_key,
        scan_local = params.scan_local ~= false,
        sync_web_api = params.sync_web_api ~= false,
        force = params.force == true,
        include_free_games = params.include_free_games ~= false,
    }
end

local function collect_local_games(params, cfg, warnings)
    local by_appid = {}
    local folders = {}
    local had_local_source = false
    local had_local_error = false

    -- Allow direct VDF payload in params (useful for snapshots/tests) or read via fs.read:steam
    local vdf_text = params.libraryfolders_vdf
    if type(vdf_text) ~= "string" and cfg.steam_root ~= "" then
        local vdf_path = join_path(cfg.steam_root, "steamapps\\libraryfolders.vdf")
        local res, err = call("fs.read", {
            scope = "steam",
            op = "read_file",
            path = vdf_path,
        })
        if err or type(res) ~= "table" or res.ok == false or res.error ~= nil or type(res.content) ~= "string" then
            had_local_error = true
            warnings[#warnings + 1] = "libraryfolders.vdf read failed: " .. tostring(err or (type(res) == "table" and res.error) or "empty content")
        else
            vdf_text = res.content
        end
    end

    if type(vdf_text) == "string" and vdf_text ~= "" then
        local parsed_folders, perr = parse_libraryfolders_vdf(vdf_text)
        if perr then
            had_local_error = true
            warnings[#warnings + 1] = "libraryfolders.vdf parse failed: " .. perr
        else
            had_local_source = true
            folders = parsed_folders
        end
    elseif cfg.steam_root ~= "" and not had_local_error then
        folders = { { index = "0", path = cfg.steam_root, label = "Default", apps = {} } }
    end

    -- Inline appmanifests table (array of { library_path, content }) supported for deterministic sync
    if type(params.appmanifests) == "table" then
        had_local_source = true
        for i = 1, #params.appmanifests do
            local item = params.appmanifests[i]
            if type(item) == "table" and type(item.content) == "string" then
                local parsed, perr = parse_appmanifest_acf(item.content, item.library_path or cfg.steam_root)
                if perr then
                    had_local_error = true
                    warnings[#warnings + 1] = "appmanifest parse failed: " .. perr
                else
                    by_appid[parsed.appid] = parsed
                end
            end
        end
    end

    for i = 1, #folders do
        if STATE.cancelled then
            had_local_error = true
            break
        end
        local folder = folders[i]
        local steamapps_dir = join_path(folder.path, "steamapps")
        local appids_to_read = {}
        local seen = {}

        -- Prefer explicit app IDs listed in libraryfolders.vdf
        for appid, _ in pairs(folder.apps) do
            if not seen[appid] then
                seen[appid] = true
                appids_to_read[#appids_to_read + 1] = appid
            end
        end
        table.sort(appids_to_read, function(a, b) return tonumber(a) < tonumber(b) end)

        -- Also list steamapps directory if fs.read supports list_dir
        if #appids_to_read == 0 and type(params.appmanifests) ~= "table" then
            local dir_res, derr = call("fs.read", {
                scope = "steam",
                op = "list_dir",
                path = steamapps_dir,
            })
            local entries_valid = (not derr)
                and type(dir_res) == "table"
                and dir_res.ok ~= false
                and dir_res.error == nil
                and is_json_array(dir_res.entries)
            if entries_valid then
                local entries = dir_res.entries
                local count = 0
                for k, v in pairs(entries) do
                    if type(k) ~= "number" or k < 1 or floor(k) ~= k or type(v) ~= "string" or v == "" then
                        entries_valid = false
                        break
                    end
                    count = count + 1
                end
                if entries_valid and count ~= #entries then
                    entries_valid = false
                end
            end
            if not entries_valid then
                had_local_error = true
                warnings[#warnings + 1] = "steamapps list_dir failed: " .. tostring(derr or (type(dir_res) == "table" and dir_res.error) or "invalid entries")
            else
                had_local_source = true
                for j = 1, #dir_res.entries do
                    local fname = dir_res.entries[j]
                    local matched_id = match(fname, "^appmanifest_(%d+)%.acf$")
                    if matched_id and not seen[matched_id] then
                        seen[matched_id] = true
                        appids_to_read[#appids_to_read + 1] = matched_id
                    end
                end
                table.sort(appids_to_read, function(a, b) return tonumber(a) < tonumber(b) end)
            end
        end

        for j = 1, #appids_to_read do
            if STATE.cancelled then
                had_local_error = true
                break
            end
            local appid = appids_to_read[j]
            if by_appid[appid] == nil then
                local acf_path = join_path(steamapps_dir, "appmanifest_" .. appid .. ".acf")
                local res, rerr = call("fs.read", {
                        scope = "steam",
                    op = "read_file",
                    path = acf_path,
                })
                if rerr or type(res) ~= "table" or res.ok == false or res.error ~= nil or type(res.content) ~= "string" then
                    had_local_error = true
                    warnings[#warnings + 1] = "appmanifest_" .. appid .. ".acf read failed: " .. tostring(rerr or (type(res) == "table" and res.error) or "empty content")
                else
                    local parsed, perr = parse_appmanifest_acf(res.content, folder.path)
                    if perr then
                        had_local_error = true
                        warnings[#warnings + 1] = "appmanifest_" .. appid .. ".acf parse failed: " .. perr
                    else
                        by_appid[parsed.appid] = parsed
                    end
                end
            end
        end
    end

    local local_scan_clean = had_local_source and (not had_local_error) and (not STATE.cancelled)
    return by_appid, local_scan_clean
end

local function collect_web_games(params, cfg, warnings, errors)
    local doc, err
    if type(params.owned_games_json) == 'string' then
        doc, err = json_decode(params.owned_games_json, OWNED_KEEP)
    elseif is_valid_api_key(cfg.api_key) and is_digits(cfg.steam_id) then
        local reply
        reply, err = http_get('https://api.steampowered.com/IPlayerService/GetOwnedGames/v1/?key=' .. cfg.api_key
            .. '&steamid=' .. cfg.steam_id .. '&include_appinfo=1&include_played_free_games='
            .. (cfg.include_free_games and '1' or '0') .. '&format=json', OWNED_KEEP, MAX_OWNED_BYTES)
        if not reply then
            errors[#errors + 1] = 'Steam Web API request failed: ' .. err
            return {}
        end
        doc, err = reply.body, reply.body_error
    else
        if cfg.api_key ~= '' or cfg.steam_id ~= '' then
            warnings[#warnings + 1] = 'invalid steam_id or api_key format; skipping Web API sync'
        end
        return {}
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

-- Merge installed games into the sorted web list; one record per appid.
local function merge_games(web, by_appid)
    local ids = {}
    for appid in pairs(by_appid) do
        ids[#ids + 1] = tonumber(appid)
    end
    if #ids == 0 then
        return web
    end
    table.sort(ids)
    local games, at = {}, 1
    for i = 1, #web do
        local game = web[i]
        while ids[at] and ids[at] < game.appid do
            games[#games + 1] = { appid = ids[at], local_only = true }
            at = at + 1
        end
        if ids[at] == game.appid then
            at = at + 1
        end
        games[#games + 1] = game
    end
    for i = at, #ids do
        games[#games + 1] = { appid = ids[i], local_only = true }
    end
    return games
end

-- One games.propose request. Written out by hand because a page of 60 through
-- json_encode costs a quarter of the step budget.
local function proposal_json(appid, name, fields, preserve_local, fingerprint)
    local parts = {
        '{"plugin_id":"steam-library","source":"steam","store_game_id":"', appid,
        '","idempotency_key":"steam-library:game:', appid, ':', fingerprint,
        '","name":', json_string(name),
        ',"actions":[{"ordinal":0,"name":"Play on Steam","action_type":"url","path":"steam://run/', appid,
        '","arguments":"","working_dir":"","is_play_action":true}]',
        ',"links":[{"name":"Steam Store","url":"https://store.steampowered.com/app/', appid, '/"}]',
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

-- Propose one game unless its fingerprint is unchanged.
-- Returns the fingerprint, whether it was proposed, and an error.
local function sync_game(appid, game, loc, scan_clean, known, force)
    local name = loc and loc.name or trim(game.name)
    if name == '' then
        name = 'Steam App ' .. appid
    end
    -- Assert install fields only when a manifest or a clean full scan backs them.
    local preserve_local = loc == nil and not scan_clean
    local installed, directory, size, updated = '', '', '', ''
    if not preserve_local then
        installed = loc and loc.is_installed and 'true' or 'false'
        directory = json_string(loc and loc.install_directory or '')
        size = loc and loc.install_size and string.format('%.0f', loc.install_size) or ''
        updated = loc and loc.last_updated and string.format('%.0f', loc.last_updated) or ''
    end
    -- Playtime is a baseline: Core keeps the sessions PlayCaddy measured itself.
    local playtime, played = '', tonumber(game.rtime_last_played) or 0
    if not game.local_only then
        playtime = string.format('%.0f', floor(math.max(tonumber(game.playtime_forever) or 0, 0) * 60))
    end
    played = played > 0 and string.format('%.0f', floor(played)) or ''
    local fingerprint = stable_hash_hex(concat(
        { appid, name, installed, directory, size, playtime, updated, played }, '|'))
    if known == fingerprint and not force then
        return fingerprint, false
    end
    local err = rejected(rpc('games.propose', proposal_json(appid, name, {
        ',"is_installed":', installed,
        ',"install_directory":', directory,
        ',"install_size":', size,
        ',"last_updated":', updated,
        ',"playtime_baseline_s":', playtime,
        ',"last_activity_unix":', played,
    }, preserve_local, fingerprint)))
    if err then
        return nil, false, 'games.propose failed for appid ' .. appid .. ': ' .. err
    end
    return fingerprint, true
end

-- Core runs one page per job, so a page that leaves titles behind queues the
-- next. Only a stored key can be read again by that job: a key passed as a
-- parameter must never reach the job table.
local function enqueue_next_page(params, next_offset, page_size)
    if params.api_key ~= nil or params.owned_games_json ~= nil or params.appmanifests ~= nil then
        return nil
    end
    local payload = {
        offset = next_offset,
        max_proposals = page_size,
        steam_root = params.steam_root,
        steam_id = params.steam_id,
        scan_local = params.scan_local,
        sync_web_api = params.sync_web_api,
        include_free_games = params.include_free_games,
        force = params.force,
    }
    return rejected(call('jobs.enqueue', {
        kind = 'steam.sync',
        payload = payload,
        idempotency_key = 'steam-library:job:' .. stable_hash_hex(json_encode(payload)),
    }))
end

local function run_sync(params)
    STATE.cancelled = false
    local cfg = resolve_config(params)
    local warnings, errors = json_array(), json_array()
    report_progress(0, 100, 'running', 'Starting Steam library sync')

    local by_appid, scan_clean = {}, false
    if cfg.scan_local then
        by_appid, scan_clean = collect_local_games(params, cfg, warnings)
    end
    local web = {}
    if cfg.sync_web_api and not STATE.cancelled then
        report_progress(30, 100, 'running', 'Fetching Steam Web API owned games')
        web = collect_web_games(params, cfg, warnings, errors)
    end
    local games = merge_games(web, by_appid)

    -- Page large libraries so each call stays inside the host's 500k steps.
    local total = #games
    local page_size = floor(tonumber(params.max_proposals) or 0)
    if page_size < 1 then
        page_size = total > 100 and 40 or 60
    end
    local offset = math.max(floor(tonumber(params.offset) or 0), 0)
    local last = math.min(offset + page_size, total)

    -- Each page owns one fingerprint bucket, so a page never touches the rest.
    -- A library that fits one page keeps the entries of titles it did not see.
    local paged = offset > 0 or total > page_size
    local bucket = 'sync_fingerprints' .. (paged and '_p' .. string.format('%.0f', floor(offset / page_size)) or '')
    local known = load_kv(bucket)
    if type(known) ~= 'table' then
        known = {}
    end
    local fingerprints = paged and {} or known

    local summary = {
        cancelled = false,
        proposed = 0,
        skipped_unchanged = 0,
        local_installed = 0,
        web_owned = 0,
        local_scan_clean = scan_clean,
        total_discovered = total,
        has_more = last < total,
        next_offset = last < total and last or nil,
        deferred = math.max(total - last, 0),
        warnings = warnings,
        errors = errors,
    }
    for i = offset + 1, last do
        if STATE.cancelled then
            break
        end
        local game = games[i]
        local appid = string.format('%.0f', game.appid)
        local loc = by_appid[appid]
        if loc and loc.is_installed then
            summary.local_installed = summary.local_installed + 1
        end
        if not game.local_only then
            summary.web_owned = summary.web_owned + 1
        end
        local fingerprint, proposed, err = sync_game(appid, game, loc, scan_clean, known[appid], cfg.force)
        fingerprints[appid] = fingerprint
        if err then
            errors[#errors + 1] = err
        elseif proposed then
            summary.proposed = summary.proposed + 1
        else
            summary.skipped_unchanged = summary.skipped_unchanged + 1
        end
    end
    if summary.proposed > 0 then
        local all = {}
        for _, fingerprint in pairs(fingerprints) do
            all[#all + 1] = fingerprint
        end
        save_kv(bucket, fingerprints, stable_hash_hex(concat(all)))
    end
    if STATE.cancelled then
        summary.cancelled, summary.ok = true, false
        report_progress(offset, total, 'cancelled', 'Steam sync cancelled')
        return summary
    end

    if summary.has_more then
        local err = enqueue_next_page(params, last, page_size)
        if err then
            errors[#errors + 1] = 'next page was not queued: ' .. err
        end
    end
    summary.ok = #errors == 0
    STATE.last_sync_summary = summary
    report_progress(last, total, summary.ok and (summary.has_more and 'running' or 'succeeded') or 'failed',
        'Steam sync: ' .. summary.proposed .. ' updated, ' .. summary.skipped_unchanged .. ' unchanged, '
            .. summary.deferred .. ' deferred')
    return summary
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
    if type(params.steam_id) == "string" then
        STATE.steam_id = trim(params.steam_id)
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
        return json_encode({ ok = false, error = "invalid params: " .. tostring(err) })
    end
    return json_encode(run_sync(params))
end

function metadata_resolve(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "invalid params: " .. tostring(err) })
    end
    local appid = trim(tostring(params.store_game_id or params.appid or ""))
    if not is_digits(appid) then
        return json_encode({ ok = false, error = "missing or non-numeric Steam appid" })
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
            return json_encode({ ok = false, appid = appid, error = "storefront request failed: " .. herr })
        end
        doc, derr = reply.body, reply.body_error
    end
    local meta
    if not derr then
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
            local merr = rejected(call("media.import", {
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
    local sres, serr = save_kv("launch_seq", next_seq, next_seq)
    -- Require affirmative persistence acknowledgement; reject false, null, {}, nil, or any error.
    local ack_ok = (not serr)
        and (sres == true or (type(sres) == "table" and sres.ok == true and sres.error == nil))
    if not ack_ok then
        return nil, "launch_seq_persist_failed"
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
        return json_encode({ ok = false, error = "invalid params: " .. tostring(err) })
    end
    local action = tostring(params.action or "")
    if action == "steam.sync" then
        return json_encode(run_sync(params))
    elseif action == "steam.scan_local" then
        params.scan_local = true
        params.sync_web_api = false
        return json_encode(run_sync(params))
    elseif action == "steam.open_store" or action == "steam.verify_files" then
        local appid = trim(tostring(params.appid or params.store_game_id or ""))
        if not is_digits(appid) then
            return json_encode({ ok = false, action = action, error = "missing or invalid Steam appid" })
        end
        local uri = action == "steam.open_store"
            and ("steam://store/" .. appid)
            or ("steam://validate/" .. appid)
        local req_token, tok_err = next_persisted_launch_token(params)
        if tok_err or not req_token then
            return json_encode({ ok = false, action = action, appid = appid, error = tok_err or "launch_seq_persist_failed" })
        end
        local lerr = rejected(call("launch.request", {
            idempotency_key = "steam-library:action:" .. action .. ":" .. appid .. ":" .. stable_hash_hex(req_token),
            action_type = "url",
            path = uri,
        }))
        if lerr then
            return json_encode({ ok = false, action = action, appid = appid, error = lerr })
        end
        return json_encode({ ok = true, action = action, appid = appid, uri = uri })
    end
    return json_encode({ ok = false, error = "unknown action: " .. action })
end

function job_run(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "invalid params: " .. tostring(err) })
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
    return json_encode({ ok = false, error = "unknown job kind: " .. kind })
end

local function format_bytes_gb(bytes)
    if type(bytes) ~= "number" or bytes <= 0 then return nil end
    if bytes >= 1073741824 then
        return string.format("%.1f GB", bytes / 1073741824)
    elseif bytes >= 1048576 then
        return string.format("%.0f MB", bytes / 1048576)
    end
    return tostring(floor(bytes)) .. " B"
end

local function is_steam_source_id(val)
    return val == "steam" or val == PLUGIN_ID
end

--- Require explicit Steam store provenance ("steam" or "steam-library"); never treat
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

function ui_resolve(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "invalid params: " .. tostring(err) })
    end
    local slot = tostring(params.slot or "")
    local game = type(params.game) == "table" and params.game or params
    local is_steam, appid = resolve_steam_provenance(game)

    if slot == "game.badges" then
        local badges = json_array({})
        if is_steam then
            badges[#badges + 1] = { id = "steam-store", label = "Steam", tone = "brand-steam" }
            if game.is_installed == true then
                local size_label = format_bytes_gb(tonumber(game.install_size))
                badges[#badges + 1] = {
                    id = "steam-installed",
                    label = size_label and ("Installed (" .. size_label .. ")") or "Installed",
                    tone = "positive",
                }
            end
        end
        return json_encode({
            slot = "game.badges",
            component = "badges",
            items = badges,
        })
    elseif slot == "game.context_actions" then
        local actions = json_array({})
        if is_steam and is_digits(appid) then
            actions[#actions + 1] = {
                id = "steam.open_store",
                label = "Open Steam Store",
                action = "steam.open_store",
                params = { appid = appid },
                enabled = true,
            }
            actions[#actions + 1] = {
                id = "steam.verify_files",
                label = "Verify Files",
                action = "steam.verify_files",
                params = { appid = appid },
                enabled = game.is_installed == true,
            }
        end
        return json_encode({
            slot = "game.context_actions",
            component = "actions",
            items = actions,
        })
    elseif slot == "settings.steam-library" then
        local rows = json_array({
            { label = "Steam Root", value = STATE.steam_root ~= "" and STATE.steam_root or "Auto-detect" },
            { label = "SteamID64", value = STATE.steam_id ~= "" and STATE.steam_id or "Not configured" },
            { label = "Web API Key", value = STATE.has_api_key and "Configured (DPAPI)" or "Not configured" },
            {
                label = "Last Sync",
                value = STATE.last_sync_summary
                    and (tostring(STATE.last_sync_summary.total_discovered or 0) .. " games (" .. tostring(STATE.last_sync_summary.local_installed or 0) .. " installed)")
                    or "Never",
            },
        })
        return json_encode({
            slot = "settings.steam-library",
            component = "metadata-rows",
            rows = rows,
        })
    end

    return json_encode({
        slot = slot,
        items = json_array({}),
    })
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
