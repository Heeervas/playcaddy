-- PlayCaddy First-Party Pilot Plugin: SteamGridDB (Protocol v1, Lua 5.1 sandbox)
-- Self-contained package: zero external libs, zero Core imports, zero modal dialogs.

local PLUGIN_ID = "steamgriddb"
local API_BASE = "https://www.steamgriddb.com/api/v2"
local MAX_JSON_DEPTH = 32

local ALLOWED_HOSTS = {
    ["www.steamgriddb.com"] = true,
    ["cdn2.steamgriddb.com"] = true,
}

local ltype = type
local lpairs = pairs
local ltostring = tostring
local ltonumber = tonumber
local mabs = math.abs
local mfloor = math.floor
local mhuge = math.huge
local sbyte = string.byte
local schar = string.char
local sfind = string.find
local sformat = string.format
local sgsub = string.gsub
local smatch = string.match
local ssub = string.sub
local tconcat = table.concat
local tsort = table.sort

local ARRAY_MT = { __is_json_array = true }
local JSON_NULL = {}

local function json_array(t)
    t = t or {}
    return setmetatable(t, ARRAY_MT)
end

local function is_json_array(t)
    if type(t) ~= "table" then return false end
    if getmetatable(t) == ARRAY_MT then return true end
    if t[1] == nil then return false end
    local count = 0
    local max_i = 0
    for k, _ in pairs(t) do
        if type(k) ~= "number" or k < 1 or math.floor(k) ~= k then
            return false
        end
        count = count + 1
        if k > max_i then max_i = k end
    end
    return count > 0 and max_i == count
end

-- ============================================================================
-- Pure Lua 5.1 UTF-8 & JSON Codec (single-line output, bounded recursion)
-- ============================================================================

local function codepoint_to_utf8(cp)
    if cp < 0 or cp > 0x10FFFF then
        return "\239\191\189"
    elseif cp <= 0x7F then
        return string.char(cp)
    elseif cp <= 0x7FF then
        return string.char(0xC0 + math.floor(cp / 64), 0x80 + (cp % 64))
    elseif cp <= 0xFFFF then
        return string.char(
            0xE0 + math.floor(cp / 4096),
            0x80 + (math.floor(cp / 64) % 64),
            0x80 + (cp % 64)
        )
    else
        return string.char(
            0xF0 + math.floor(cp / 262144),
            0x80 + (math.floor(cp / 4096) % 64),
            0x80 + (math.floor(cp / 64) % 64),
            0x80 + (cp % 64)
        )
    end
end

local ESCAPE_MAP = {
    ['"'] = '\\"',
    ['\\'] = '\\\\',
    ['\b'] = '\\b',
    ['\f'] = '\\f',
    ['\n'] = '\\n',
    ['\r'] = '\\r',
    ['\t'] = '\\t',
}
for b = 0, 31 do
    local ch = string.char(b)
    if not ESCAPE_MAP[ch] then
        ESCAPE_MAP[ch] = string.format("\\u%04x", b)
    end
end

local function json_escape_str(s)
    if not sfind(s, '"', 1, true) and not sfind(s, "\\", 1, true) and not sfind(s, "%c") then
        return '"' .. s .. '"'
    end
    return '"' .. sgsub(s, '["\\%c]', ESCAPE_MAP) .. '"'
end

local function json_encode_val(v, depth)
    if depth > MAX_JSON_DEPTH then
        error("json encode depth exceeded")
    end
    if v == nil or v == JSON_NULL then
        return "null"
    end
    local tv = ltype(v)
    if tv == "boolean" then
        return v and "true" or "false"
    elseif tv == "number" then
        if v ~= v or v == mhuge or v == -mhuge then
            return "null"
        end
        if mfloor(v) == v then
            if v >= -1000000000000 and v <= 1000000000000 then
                return ltostring(v)
            elseif v >= -9007199254740992 and v <= 9007199254740992 then
                return sformat("%.0f", v)
            end
        end
        return ltostring(v)
    elseif tv == "string" then
        return json_escape_str(v)
    elseif tv == "table" then
        if is_json_array(v) then
            local parts = {}
            for i = 1, #v do
                parts[i] = json_encode_val(v[i], depth + 1)
            end
            return "[" .. tconcat(parts, ",") .. "]"
        else
            local keys = {}
            local kn = 0
            for k, _ in lpairs(v) do
                if ltype(k) == "string" then
                    kn = kn + 1
                    keys[kn] = k
                end
            end
            if kn > 1 then tsort(keys) end
            local parts = {}
            local pn = 0
            for i = 1, kn do
                local k = keys[i]
                local val = v[k]
                if val ~= nil then
                    pn = pn + 1
                    parts[pn] = json_escape_str(k) .. ":" .. json_encode_val(val, depth + 1)
                end
            end
            return "{" .. tconcat(parts, ",") .. "}"
        end
    end
    return "null"
end

local function json_encode(v)
    return json_encode_val(v, 0)
end

local function json_skip_ws(s, pos)
    local b = sbyte(s, pos)
    if not b or b > 32 then
        return pos
    end
    if b ~= 32 and b ~= 9 and b ~= 10 and b ~= 13 then
        return pos
    end
    local _, e = sfind(s, "^[ \t\r\n]+", pos)
    if e then return e + 1 end
    return pos
end

-- Per-decode cursor state for O(n) single-pass backslash scanning (plain KMP, 1 step/byte).
local JSON_LEN = 0
local JSON_NEXT_BS = 1

local function json_parse_string(s, pos)
    local len = JSON_LEN
    pos = pos + 1
    local q = sfind(s, '"', pos, true)
    if not q then
        return nil, len + 1, "unterminated string"
    end
    local bs = JSON_NEXT_BS
    if bs < pos then
        bs = sfind(s, "\\", pos, true) or (len + 1)
        JSON_NEXT_BS = bs
    end
    -- Fast path: zero backslash escapes between pos and q -> single bulk slice.
    if q < bs then
        return ssub(s, pos, q - 1), q + 1, nil
    end

    -- Single-pass plain-KMP chunked unescape loop (ZERO Lua patterns, ZERO pre-scans).
    -- For \", \\, \/, next chunk starts at pos=bs+1 so the unescaped char is included with 1 write.
    local out = {}
    local n = 0
    if bs > len then bs = nil end
    while bs and bs < q do
        n = n + 1
        out[n] = ssub(s, pos, bs - 1)
        pos = bs + 1
        local eb = sbyte(s, pos)
        if eb == 34 then -- '"' (dominant escape in broker-wrapped HTTP JSON)
            if q == pos then
                q = sfind(s, '"', pos + 1, true)
                if not q then return nil, len + 1, "unterminated string" end
            end
            bs = sfind(s, "\\", pos + 1, true)
        elseif eb == 92 or eb == 47 then -- '\\' or '\/'
            bs = sfind(s, "\\", pos + 1, true)
        elseif eb == 110 then -- 'n'
            n = n + 1; out[n] = "\n"; pos = pos + 1
            bs = sfind(s, "\\", pos, true)
        elseif eb == 114 then -- 'r'
            n = n + 1; out[n] = "\r"; pos = pos + 1
            bs = sfind(s, "\\", pos, true)
        elseif eb == 116 then -- 't'
            n = n + 1; out[n] = "\t"; pos = pos + 1
            bs = sfind(s, "\\", pos, true)
        elseif eb == 98 then -- 'b'
            n = n + 1; out[n] = "\b"; pos = pos + 1
            bs = sfind(s, "\\", pos, true)
        elseif eb == 102 then -- 'f'
            n = n + 1; out[n] = "\f"; pos = pos + 1
            bs = sfind(s, "\\", pos, true)
        elseif eb == 117 then -- 'u'
            local hex = ssub(s, pos + 1, pos + 4)
            if #hex < 4 or not smatch(hex, "^%x%x%x%x$") then
                return nil, pos, "invalid unicode escape"
            end
            local cp = ltonumber(hex, 16)
            pos = pos + 5
            if cp >= 0xD800 and cp <= 0xDBFF and ssub(s, pos, pos + 1) == "\\u" then
                local hex2 = ssub(s, pos + 2, pos + 5)
                if #hex2 == 4 and smatch(hex2, "^%x%x%x%x$") then
                    local low = ltonumber(hex2, 16)
                    if low >= 0xDC00 and low <= 0xDFFF then
                        cp = 0x10000 + (cp - 0xD800) * 1024 + (low - 0xDC00)
                        pos = pos + 6
                    end
                end
            end
            n = n + 1; out[n] = codepoint_to_utf8(cp)
            bs = sfind(s, "\\", pos, true)
        elseif not eb then
            return nil, pos, "unterminated escape"
        else
            return nil, pos, "invalid escape char"
        end
    end
    if q > pos then
        n = n + 1
        out[n] = ssub(s, pos, q - 1)
    end
    JSON_NEXT_BS = bs or (len + 1)
    return tconcat(out), q + 1, nil
end

local json_parse_value
local json_parse_object

local function json_parse_array(s, pos, depth)
    if depth > MAX_JSON_DEPTH then
        return nil, pos, "json nesting too deep"
    end
    local arr = json_array({})
    pos = pos + 1
    local b = sbyte(s, pos)
    if b and b <= 32 then
        pos = json_skip_ws(s, pos)
        b = sbyte(s, pos)
    end
    if b == 93 then
        return arr, pos + 1, nil
    end
    local n = 0
    while true do
        local val, next_pos, err
        if b == 123 then -- '{' fast-path for object arrays (e.g. SteamGridDB assets)
            val, next_pos, err = json_parse_object(s, pos, depth + 1)
        elseif b == 34 then
            local vstart = pos + 1
            local vq = sfind(s, '"', vstart, true)
            if vq and vq < JSON_NEXT_BS then
                val = ssub(s, vstart, vq - 1)
                next_pos = vq + 1
            else
                val, next_pos, err = json_parse_string(s, pos)
            end
        else
            val, next_pos, err = json_parse_value(s, pos, depth + 1)
        end
        if err then return nil, next_pos, err end
        n = n + 1
        arr[n] = val
        pos = next_pos
        b = sbyte(s, pos)
        if b and b <= 32 then
            pos = json_skip_ws(s, pos)
            b = sbyte(s, pos)
        end
        if b == 93 then
            return arr, pos + 1, nil
        elseif b == 44 then
            pos = pos + 1
            b = sbyte(s, pos)
            if b and b <= 32 then
                pos = json_skip_ws(s, pos)
                b = sbyte(s, pos)
            end
        else
            return nil, pos, "expected ',' or ']' in array"
        end
    end
end

json_parse_object = function(s, pos, depth)
    if depth > MAX_JSON_DEPTH then
        return nil, pos, "json nesting too deep"
    end
    local obj = {}
    pos = pos + 1
    local b = sbyte(s, pos)
    if b and b <= 32 then
        pos = json_skip_ws(s, pos)
        b = sbyte(s, pos)
    end
    if b == 125 then
        return obj, pos + 1, nil
    end
    while true do
        if b and b <= 32 then
            pos = json_skip_ws(s, pos)
            b = sbyte(s, pos)
        end
        if b ~= 34 then
            return nil, pos, "expected string key in object"
        end
        -- Inlined fast-path for ordinary JSON keys
        local key
        local kstart = pos + 1
        local kq = sfind(s, '"', kstart, true)
        if kq and kq < JSON_NEXT_BS then
            key = ssub(s, kstart, kq - 1)
            pos = kq + 1
        else
            local next_pos, err
            key, next_pos, err = json_parse_string(s, pos)
            if err then return nil, next_pos, err end
            pos = next_pos
        end
        -- Compact-JSON fast path: ':' followed immediately by non-whitespace value byte
        local col, vb = sbyte(s, pos, pos + 1)
        if col == 58 and vb and vb > 32 then
            pos = pos + 1
            b = vb
        else
            b = col
            if b and b <= 32 then
                pos = json_skip_ws(s, pos)
                b = sbyte(s, pos)
            end
            if b ~= 58 then
                return nil, pos, "expected ':' after key"
            end
            pos = pos + 1
            b = sbyte(s, pos)
            if b and b <= 32 then
                pos = json_skip_ws(s, pos)
                b = sbyte(s, pos)
            end
        end
        -- Inlined fast-paths for common scalar values
        local val
        if b == 34 then
            local vstart = pos + 1
            local vq = sfind(s, '"', vstart, true)
            if vq and vq < JSON_NEXT_BS then
                val = ssub(s, vstart, vq - 1)
                pos = vq + 1
            else
                local vpos, verr
                val, vpos, verr = json_parse_string(s, pos)
                if verr then return nil, vpos, verr end
                pos = vpos
            end
        elseif b and b >= 48 and b <= 57 then
            local _, d_end = sfind(s, "^%d+", pos)
            local nb = sbyte(s, d_end + 1)
            if nb ~= 46 and nb ~= 69 and nb ~= 101 then
                val = ltonumber(ssub(s, pos, d_end))
                pos = d_end + 1
            else
                local vpos, verr
                val, vpos, verr = json_parse_value(s, pos, depth + 1)
                if verr then return nil, vpos, verr end
                pos = vpos
            end
        elseif b == 116 and ssub(s, pos, pos + 3) == "true" then
            val = true
            pos = pos + 4
        elseif b == 102 and ssub(s, pos, pos + 4) == "false" then
            val = false
            pos = pos + 5
        elseif b == 110 and ssub(s, pos, pos + 3) == "null" then
            val = JSON_NULL
            pos = pos + 4
        else
            local vpos, verr
            val, vpos, verr = json_parse_value(s, pos, depth + 1)
            if verr then return nil, vpos, verr end
            pos = vpos
        end
        if val ~= JSON_NULL then
            obj[key] = val
        end
        -- Compact-JSON fast path: ',' followed by '"' or immediate '}'
        local sep, nb = sbyte(s, pos, pos + 1)
        if sep == 44 and nb == 34 then
            pos = pos + 1
            b = 34
        elseif sep == 125 then
            return obj, pos + 1, nil
        else
            b = sep
            if b and b <= 32 then
                pos = json_skip_ws(s, pos)
                b = sbyte(s, pos)
            end
            if b == 125 then
                return obj, pos + 1, nil
            elseif b == 44 then
                pos = pos + 1
                b = sbyte(s, pos)
            else
                return nil, pos, "expected ',' or '}' in object"
            end
        end
    end
end

json_parse_value = function(s, pos, depth)
    if depth > MAX_JSON_DEPTH then
        return nil, pos, "json nesting too deep"
    end
    local b = sbyte(s, pos)
    if b and b <= 32 then
        pos = json_skip_ws(s, pos)
        b = sbyte(s, pos)
    end
    if not b then
        return nil, pos, "unexpected end of json"
    end
    if b == 123 then
        return json_parse_object(s, pos, depth)
    elseif b == 91 then
        return json_parse_array(s, pos, depth)
    elseif b == 34 then
        return json_parse_string(s, pos)
    elseif b == 116 and ssub(s, pos, pos + 3) == "true" then
        return true, pos + 4, nil
    elseif b == 102 and ssub(s, pos, pos + 4) == "false" then
        return false, pos + 5, nil
    elseif b == 110 and ssub(s, pos, pos + 3) == "null" then
        return JSON_NULL, pos + 4, nil
    elseif b == 45 or (b >= 48 and b <= 57) then
        local start_pos = pos
        if b == 45 then pos = pos + 1 end
        local _, d_end = sfind(s, "^%d+", pos)
        if not d_end then return nil, start_pos, "invalid number" end
        pos = d_end + 1
        local nb = sbyte(s, pos)
        if nb == 46 then -- '.'
            local _, f_end = sfind(s, "^%d+", pos + 1)
            if not f_end then return nil, start_pos, "invalid fraction" end
            pos = f_end + 1
            nb = sbyte(s, pos)
        end
        if nb == 69 or nb == 101 then -- 'E' or 'e'
            pos = pos + 1
            local sb = sbyte(s, pos)
            if sb == 43 or sb == 45 then pos = pos + 1 end
            local _, e_end = sfind(s, "^%d+", pos)
            if not e_end then return nil, start_pos, "invalid exponent" end
            pos = e_end + 1
        end
        local num_str = ssub(s, start_pos, pos - 1)
        local n = tonumber(num_str)
        if not n then return nil, start_pos, "invalid number value" end
        return n, pos, nil
    end
    return nil, pos, "unexpected json token"
end

local function json_decode(s)
    if type(s) ~= "string" then
        return nil, "json input must be string"
    end
    local len = #s
    JSON_LEN = len
    JSON_NEXT_BS = sfind(s, "\\", 1, true) or (len + 1)
    local val, pos, err = json_parse_value(s, 1, 0)
    if err then return nil, err end
    pos = json_skip_ws(s, pos)
    if pos <= len then
        return nil, "trailing characters after json"
    end
    if val == JSON_NULL then return nil, nil end
    return val, nil
end

-- ============================================================================
-- String, Strict RFC 3986 URL Encoding & Allowlist Validation
-- ============================================================================

local function trim(s)
    if type(s) ~= "string" then return "" end
    local len = #s
    if len == 0 then return "" end
    local b1 = string.byte(s, 1)
    local b2 = string.byte(s, len)
    if b1 > 32 and b2 > 32 then return s end
    local _, s1 = string.find(s, "^%s*")
    if s1 >= len then return "" end
    local s2 = string.find(s, "%s*$")
    return string.sub(s, s1 + 1, s2 - 1)
end

local function is_digits(s)
    return type(s) == "string" and #s > 0 and string.find(s, "%D") == nil
end

local function url_encode_char(ch)
    return string.format("%%%02X", string.byte(ch))
end

--- Strict RFC 3986 percent-encoding: unreserved [A-Za-z0-9._~-] pass verbatim;
--- all other bytes (spaces, #, \, /, %, UTF-8) encode to uppercase %XX.
local function url_encode(str)
    if type(str) ~= "string" then return "" end
    return (string.gsub(str, "[^A-Za-z0-9%-%._~]", url_encode_char))
end

local function is_allowed_https_url(url)
    if ltype(url) ~= "string" then return false end
    local len = #url
    if len > 8192 then return false end
    local check_start
    if ssub(url, 1, 29) == "https://cdn2.steamgriddb.com/" then
        check_start = 30
    else
        if ssub(url, 1, 8) ~= "https://" then return false end
        local slash = sfind(url, "/", 9, true)
        local host = slash and ssub(url, 9, slash - 1) or ssub(url, 9)
        if ALLOWED_HOSTS[host] ~= true then return false end
        check_start = slash and (slash + 1) or (len + 1)
    end
    -- ASCII %w%p check (printable non-space 33..126, excluding `#` (35) and `\` (92)) in 16-byte batches
    local i = check_start
    while i <= len do
        local j = i + 15
        if j > len then j = len end
        local b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15, b16 = sbyte(url, i, j)
        if b1 < 33 or b1 > 126 or b1 == 35 or b1 == 92
            or (b2 and (b2 < 33 or b2 > 126 or b2 == 35 or b2 == 92))
            or (b3 and (b3 < 33 or b3 > 126 or b3 == 35 or b3 == 92))
            or (b4 and (b4 < 33 or b4 > 126 or b4 == 35 or b4 == 92))
            or (b5 and (b5 < 33 or b5 > 126 or b5 == 35 or b5 == 92))
            or (b6 and (b6 < 33 or b6 > 126 or b6 == 35 or b6 == 92))
            or (b7 and (b7 < 33 or b7 > 126 or b7 == 35 or b7 == 92))
            or (b8 and (b8 < 33 or b8 > 126 or b8 == 35 or b8 == 92))
            or (b9 and (b9 < 33 or b9 > 126 or b9 == 35 or b9 == 92))
            or (b10 and (b10 < 33 or b10 > 126 or b10 == 35 or b10 == 92))
            or (b11 and (b11 < 33 or b11 > 126 or b11 == 35 or b11 == 92))
            or (b12 and (b12 < 33 or b12 > 126 or b12 == 35 or b12 == 92))
            or (b13 and (b13 < 33 or b13 > 126 or b13 == 35 or b13 == 92))
            or (b14 and (b14 < 33 or b14 > 126 or b14 == 35 or b14 == 92))
            or (b15 and (b15 < 33 or b15 > 126 or b15 == 35 or b15 == 92))
            or (b16 and (b16 < 33 or b16 > 126 or b16 == 35 or b16 == 92))
        then
            return false
        end
        i = j + 1
    end
    return true
end

local function normalize_title(s)
    s = string.lower(trim(tostring(s or "")))
    s = string.gsub(s, "[^%w%s]", " ")
    s = string.gsub(s, "%s+", " ")
    return trim(s)
end

-- ============================================================================
-- Broker Helpers & Passive Progress
-- ============================================================================

local HTTP_UNESC_MAP = {
    ['"'] = '"',
    ['\\'] = '\\',
    ['/'] = '/',
    b = '\b',
    f = '\f',
    n = '\n',
    r = '\r',
    t = '\t',
}

local function split_http_envelope_raw(raw)
    if ltype(raw) ~= "string" then return nil, nil end
    local len = #raw
    if len < 128 then return nil, nil end

    local first = json_skip_ws(raw, 1)
    if sbyte(raw, first) ~= 123 then return nil, nil end
    local last = len
    while last > first do
        local lb = sbyte(raw, last)
        if lb == 32 or lb == 9 or lb == 10 or lb == 13 then
            last = last - 1
        else
            break
        end
    end
    if sbyte(raw, last) ~= 125 then return nil, nil end

    local b_key_s, b_key_e = sfind(raw, '"body"', first + 1, true)
    if not b_key_s then return nil, nil end
    local prev_i = b_key_s - 1
    while prev_i > first do
        local pb = sbyte(raw, prev_i)
        if pb == 32 or pb == 9 or pb == 10 or pb == 13 then
            prev_i = prev_i - 1
        else
            break
        end
    end
    local prev_b = sbyte(raw, prev_i)
    if prev_b ~= 123 and prev_b ~= 44 then return nil, nil end

    local p = json_skip_ws(raw, b_key_e + 1)
    if sbyte(raw, p) ~= 58 then return nil, nil end
    p = json_skip_ws(raw, p + 1)
    if sbyte(raw, p) ~= 34 then return nil, nil end
    local body_start = p + 1

    local body_end_q = nil
    local scan_from = last - 1024
    if scan_from < body_start then scan_from = body_start end
    local comma_q = sfind(raw, '",', scan_from, true)
    while comma_q do
        local bsc = 0
        local bi = comma_q - 1
        while bi >= body_start and sbyte(raw, bi) == 92 do
            bsc = bsc + 1
            bi = bi - 1
        end
        if bsc % 2 == 0 then
            body_end_q = comma_q
            break
        end
        comma_q = sfind(raw, '",', comma_q + 2, true)
    end

    if not body_end_q then
        local q_cand = last - 1
        while q_cand >= body_start do
            local qb = sbyte(raw, q_cand)
            if qb == 32 or qb == 9 or qb == 10 or qb == 13 then
                q_cand = q_cand - 1
            else
                break
            end
        end
        if sbyte(raw, q_cand) == 34 then
            local bsc = 0
            local bi = q_cand - 1
            while bi >= body_start and sbyte(raw, bi) == 92 do
                bsc = bsc + 1
                bi = bi - 1
            end
            if bsc % 2 == 0 then
                body_end_q = q_cand
            end
        end
    end

    if not body_end_q then return nil, nil end

    local shell = ssub(raw, first, body_start - 1) .. ssub(raw, body_end_q, last)
    local env, serr = json_decode(shell)
    if serr or ltype(env) ~= "table" then
        return nil, nil
    end

    return env, ssub(raw, body_start, body_end_q - 1)
end

--- Fast-path decoder for large broker `http.request` JSON envelopes (`{"status":200,"body":"..."}`).
local function decode_http_envelope(raw)
    local env, body_raw = split_http_envelope_raw(raw)
    if not env then return nil end
    local body = sgsub(body_raw, "\\(.)", HTTP_UNESC_MAP)
    if sfind(body, "\\", 1, true) == nil then
        env.body = body
        env._body_no_bs = true
        return env
    end
    if sfind(body_raw, "\\u", 1, true) or sfind(body_raw, '\\[^"\\/bfnrt]') then
        return nil
    end
    env.body = body
    env._body_no_bs = false
    return env
end

local function broker_http_get_raw_envelope(url, api_key)
    if ltype(host_call) ~= "function" then
        return nil, "HOST_CALL_UNAVAILABLE"
    end
    local encoded = '{"headers":{"Accept":"application/json","Authorization":'
        .. json_escape_str("Bearer " .. api_key)
        .. '},"method":"GET","plugin_id":"steamgriddb","url":'
        .. json_escape_str(url) .. "}"
    local ok, raw = pcall(host_call, "http.request", encoded)
    if not ok then
        return nil, ltostring(raw)
    end
    if raw == nil or raw == "" or raw == "null" or raw == "{}" then
        return { ok = true }, nil
    end
    if #raw >= 4096 then
        local env, body_raw = split_http_envelope_raw(raw)
        if env and body_raw then
            -- Clear placeholder empty body from shell decode so fallback to decode_http_envelope ALWAYS runs.
            env.body = nil
            env._body_raw = body_raw
            env._raw_envelope = raw
            return env, nil
        end
    end
    local fast = decode_http_envelope(raw)
    if fast ~= nil then
        return fast, nil
    end
    local decoded, err = json_decode(raw)
    if err then
        return nil, "invalid broker response: " .. err
    end
    return decoded, nil
end

local function broker_call(method, params_tbl)
    if ltype(host_call) ~= "function" then
        return nil, "HOST_CALL_UNAVAILABLE"
    end
    local encoded = json_encode(params_tbl or {})
    local ok, raw = pcall(host_call, method, encoded)
    if not ok then
        return nil, ltostring(raw)
    end
    if raw == '{"ok":true}' then
        return { ok = true }, nil
    end
    if raw == nil or raw == "" or raw == "null" then
        return nil, nil
    end
    if raw == "{}" then
        return {}, nil
    end
    if method == "http.request" then
        local fast = decode_http_envelope(raw)
        if fast ~= nil then
            return fast, nil
        end
    end
    local decoded, err = json_decode(raw)
    if err then
        return nil, "invalid broker response: " .. err
    end
    return decoded, nil
end

local function report_progress(job_id, current, total, status, message, error_code)
    local payload = {
        plugin_id = PLUGIN_ID,
        job_id = job_id or "steamgriddb.fetch_artwork",
        current = current or 0,
        total = total or 0,
        status = status or "running",
        message = message or "",
    }
    if error_code then
        payload.error_code = error_code
    end
    pcall(broker_call, "jobs.progress", payload)
end

local function load_kv(key)
    local res, err = broker_call("kv.get", { plugin_id = PLUGIN_ID, key = key })
    if err or type(res) ~= "table" or res.found == false then return nil end
    if res.value ~= nil then return res.value end
    if type(res.value_json) == "string" then
        return json_decode(res.value_json)
    end
    return nil
end

-- ============================================================================
-- SteamGridDB v2 Artwork Filtering & Ranking
-- ============================================================================

local function item_score_value(item)
    if type(item.score) == "number" then
        return item.score
    end
    local up = tonumber(item.upvotes) or 0
    local down = tonumber(item.downvotes) or 0
    return up - down
end

local function asset_allowed(item, opts)
    if type(item) ~= "table" then return false end
    if not is_allowed_https_url(item.url) then return false end
    local allow_nsfw = opts and opts.allow_nsfw == true
    local allow_epilepsy = opts and opts.allow_epilepsy == true
    local allow_humor = opts and opts.allow_humor == true
    if item.nsfw == true and not allow_nsfw then return false end
    if item.epilepsy == true and not allow_epilepsy then return false end
    if item.humor == true and not allow_humor then return false end
    return true
end

local function score_grid(item)
    local w = ltonumber(item.width) or 0
    local h = ltonumber(item.height) or 0
    local points = 0

    -- Strict aspect tiering so vertical covers ALWAYS outrank horizontal banners.
    if w > 0 and h > 0 then
        local ratio = w / h
        if w < h and mabs(ratio - 0.75) <= 0.03 then
            -- Exact 3:4 vertical cover (e.g., 600x800, 900x1200)
            points = points + 1000030
        elseif w == 600 and h == 900 then
            -- Canonical 2:3 vertical cover (universal SteamGridDB standard)
            points = points + 1000020
        elseif w < h and ratio >= 0.62 and ratio <= 0.78 then
            -- Vertical cover in 2:3..3:4 range (e.g., 660x930, 342x482)
            points = points + 1000000
        elseif w < h then
            points = points + 500000
        end

        if w >= 600 then
            points = points + 40
        elseif w >= 342 then
            points = points + 15
        end
    end

    local mime = item.mime
    if mime == "image/png" or mime == "image/jpeg" then
        points = points + 20
    elseif mime == "image/webp" then
        points = points + 10
    elseif ltype(mime) == "string" then
        local lm = string.lower(mime)
        if lm == "image/png" or lm == "image/jpeg" then
            points = points + 20
        elseif lm == "image/webp" then
            points = points + 10
        end
    end

    -- Community score dominates within the same aspect tier (clamped to prevent tier inversion)
    local sc = ltype(item.score) == "number" and item.score or ((ltonumber(item.upvotes) or 0) - (ltonumber(item.downvotes) or 0))
    if sc > 4000 then sc = 4000 elseif sc < -4000 then sc = -4000 end
    points = points + (sc * 100)
    return points
end

local function score_hero(item)
    local w = tonumber(item.width) or 0
    local h = tonumber(item.height) or 0
    local points = 0

    if w > 0 and h > 0 then
        if w > h then
            points = points + 1000000
        end
        if w >= 1920 then
            points = points + 80
        elseif w >= 1280 then
            points = points + 40
        end
    end

    local mime = string.lower(tostring(item.mime or ""))
    if mime == "image/png" or mime == "image/jpeg" then
        points = points + 15
    elseif mime == "image/webp" then
        points = points + 10
    end

    local sc = item_score_value(item)
    if sc > 4000 then sc = 4000 elseif sc < -4000 then sc = -4000 end
    points = points + (sc * 100)
    return points
end

local function score_logo(item)
    local w = tonumber(item.width) or 0
    local h = tonumber(item.height) or 0
    local points = 0

    local mime = string.lower(tostring(item.mime or ""))
    if mime == "image/png" then
        points = points + 100
    elseif mime == "image/webp" then
        points = points + 60
    else
        points = points - 100
    end

    if w >= 400 then
        points = points + 30
    end

    points = points + (item_score_value(item) * 50)
    return points
end

local function pick_best_asset(items, kind, opts)
    if ltype(items) ~= "table" then return nil end
    local scorer = score_grid
    if kind == "hero" then
        scorer = score_hero
    elseif kind == "logo" then
        scorer = score_logo
    end

    local allow_nsfw = opts and opts.allow_nsfw == true
    local allow_epilepsy = opts and opts.allow_epilepsy == true
    local allow_humor = opts and opts.allow_humor == true

    local best_item = nil
    local best_score = nil
    local best_id = nil
    for i = 1, #items do
        local item = items[i]
        if ltype(item) == "table"
            and (not (item.nsfw == true and not allow_nsfw))
            and (not (item.epilepsy == true and not allow_epilepsy))
            and (not (item.humor == true and not allow_humor))
        then
            local sc = scorer(item)
            local id = ltonumber(item.id) or 0
            if best_item == nil or sc > best_score or (sc == best_score and id < best_id) then
                -- Defer URL allowlist validation to items that can actually beat the current best
                if is_allowed_https_url(item.url) then
                    best_item = item
                    best_score = sc
                    best_id = id
                end
            end
        end
    end
    return best_item
end

local function rank_assets(items, kind, opts)
    if ltype(items) ~= "table" then return {} end
    local scorer = score_grid
    if kind == "hero" then
        scorer = score_hero
    elseif kind == "logo" then
        scorer = score_logo
    end

    local allow_nsfw = opts and opts.allow_nsfw == true
    local allow_epilepsy = opts and opts.allow_epilepsy == true
    local allow_humor = opts and opts.allow_humor == true

    local ranked = {}
    local rn = 0
    local url_cache = {}
    for i = 1, #items do
        local item = items[i]
        if ltype(item) == "table"
            and (not (item.nsfw == true and not allow_nsfw))
            and (not (item.epilepsy == true and not allow_epilepsy))
            and (not (item.humor == true and not allow_humor))
        then
            local u = item.url
            local uok = url_cache[u]
            if uok == nil then
                uok = is_allowed_https_url(u)
                if ltype(u) == "string" then url_cache[u] = uok end
            end
            if uok then
                rn = rn + 1
                ranked[rn] = {
                    item = item,
                    rank_score = scorer(item),
                    id = ltonumber(item.id) or 0,
                }
            end
        end
    end

    tsort(ranked, function(a, b)
        if a.rank_score ~= b.rank_score then
            return a.rank_score > b.rank_score
        end
        return a.id < b.id
    end)

    local out = {}
    for i = 1, rn do
        out[i] = ranked[i].item
    end
    return out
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
            elseif norm_target ~= "" and string.find(normalize_title(cname), norm_target, 1, true) then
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

local SGDB_KEEP = {
    id = 1,
    url = 2,
    width = 3,
    height = 4,
    score = 5,
    upvotes = 6,
    downvotes = 7,
    mime = 8,
    nsfw = 9,
    epilepsy = 10,
    humor = 11,
}

--- True single-pass monotone cursor parser for large compact SteamGridDB asset array responses (>= 4 KiB).
--- Touches every byte at most once and skips unused fields (notes, thumb, author, etc.) without allocations.
local function try_fast_parse_sgdb_assets(body, body_no_bs)
    local len = #body
    if len < 4096 then return nil end
    if not body_no_bs and sfind(body, "\\", 1, true) then return nil end
    if not sfind(body, '"success":true', 1, true) then return nil end

    local ds, de = sfind(body, '"data":[', 1, true)
    if not ds then return nil end
    local pos = de + 1
    local b = sbyte(body, pos)
    if b == 93 then return { success = true, data = {} } end
    if b ~= 123 then return nil end

    local items = {}
    local n = 0
    while true do
        if sbyte(body, pos) ~= 123 then return nil end
        pos = pos + 1
        b = sbyte(body, pos)
        local id, url, width, height, score, upvotes, downvotes, mime = nil, nil, nil, nil, nil, nil, nil, nil
        local nsfw, epilepsy, humor = false, false, false

        if b == 125 then
            pos = pos + 1
        else
            while true do
                if b ~= 34 then return nil end
                local kq = sfind(body, '"', pos + 1, true)
                if not kq or sbyte(body, kq + 1) ~= 58 then return nil end
                local key = ssub(body, pos + 1, kq - 1)
                pos = kq + 2
                b = sbyte(body, pos)
                local kind = SGDB_KEEP[key]

                if kind == 2 or kind == 8 then -- url / mime
                    if b == 34 then
                        local vq = sfind(body, '"', pos + 1, true)
                        if not vq then return nil end
                        local sval = ssub(body, pos + 1, vq - 1)
                        if kind == 2 then url = sval else mime = sval end
                        pos = vq + 1
                    elseif b == 110 and ssub(body, pos, pos + 3) == "null" then
                        pos = pos + 4
                    else
                        return nil
                    end
                elseif kind == 9 or kind == 10 or kind == 11 then -- nsfw / epilepsy / humor
                    local bval
                    if b == 116 then
                        bval = true; pos = pos + 4
                    elseif b == 102 then
                        bval = false; pos = pos + 5
                    elseif b == 110 then
                        bval = false; pos = pos + 4
                    else
                        return nil
                    end
                    if kind == 9 then nsfw = bval elseif kind == 10 then epilepsy = bval else humor = bval end
                elseif kind then -- integer: id / width / height / score / upvotes / downvotes
                    local neg = false
                    if b == 45 then
                        neg = true
                        pos = pos + 1
                        b = sbyte(body, pos)
                    end
                    if b and b >= 48 and b <= 57 then
                        local num = b - 48
                        pos = pos + 1
                        b = sbyte(body, pos)
                        while b and b >= 48 and b <= 57 do
                            num = num * 10 + (b - 48)
                            pos = pos + 1
                            b = sbyte(body, pos)
                        end
                        if b == 46 or b == 69 or b == 101 then return nil end
                        if neg then num = -num end
                        if kind == 1 then id = num
                        elseif kind == 3 then width = num
                        elseif kind == 4 then height = num
                        elseif kind == 5 then score = num
                        elseif kind == 6 then upvotes = num
                        else downvotes = num end
                    elseif not neg and b == 110 and ssub(body, pos, pos + 3) == "null" then
                        pos = pos + 4
                    else
                        return nil
                    end
                else
                    -- Skip unused field without slicing or allocating
                    if b == 34 then
                        local vq = sfind(body, '"', pos + 1, true)
                        if not vq then return nil end
                        pos = vq + 1
                    elseif b == 123 then
                        local oe = sfind(body, "}", pos + 1, true)
                        if not oe then return nil end
                        local nested_obj = sfind(body, "{", pos + 1, true)
                        if nested_obj and nested_obj < oe then return nil end
                        pos = oe + 1
                    elseif b == 91 then
                        local ae = sfind(body, "]", pos + 1, true)
                        if not ae then return nil end
                        local nested_arr = sfind(body, "[", pos + 1, true)
                        if nested_arr and nested_arr < ae then return nil end
                        pos = ae + 1
                    elseif b == 116 then
                        pos = pos + 4
                    elseif b == 102 then
                        pos = pos + 5
                    elseif b == 110 then
                        pos = pos + 4
                    else
                        pos = pos + 1
                        b = sbyte(body, pos)
                        while b and b ~= 44 and b ~= 125 do
                            pos = pos + 1
                            b = sbyte(body, pos)
                        end
                    end
                end

                b = sbyte(body, pos)
                if b == 44 then
                    pos = pos + 1
                    b = sbyte(body, pos)
                elseif b == 125 then
                    pos = pos + 1
                    break
                else
                    return nil
                end
            end
        end

        n = n + 1
        items[n] = {
            id = id,
            url = url,
            width = width,
            height = height,
            score = score,
            upvotes = upvotes,
            downvotes = downvotes,
            mime = mime,
            nsfw = nsfw,
            epilepsy = epilepsy,
            humor = humor,
        }

        b = sbyte(body, pos)
        if b == 44 then
            pos = pos + 1
        elseif b == 93 then
            local tail = trim(ssub(body, pos + 1, len))
            if tail == "}" then
                return { success = true, data = items }
            end
            return nil
        else
            return nil
        end
    end
end

--- Decode a double-escaped inner JSON string inside `body_raw` starting right after `\"`.
local function read_escaped_json_str(s, start)
    local bs = sfind(s, "\\", start, true)
    if not bs then return nil, nil end
    local nb = sbyte(s, bs + 1)
    if nb == 34 then
        return ssub(s, start, bs - 1), bs + 2
    end
    local parts = {}
    local pn = 0
    local chunk_start = start
    while bs do
        nb = sbyte(s, bs + 1)
        if nb == 34 then
            if bs > chunk_start then
                pn = pn + 1; parts[pn] = ssub(s, chunk_start, bs - 1)
            end
            return tconcat(parts), bs + 2
        elseif nb == 92 then
            local c1, c2 = sbyte(s, bs + 2, bs + 3)
            if bs > chunk_start then
                pn = pn + 1; parts[pn] = ssub(s, chunk_start, bs - 1)
            end
            if c1 == 92 and c2 == 34 then
                pn = pn + 1; parts[pn] = '"'; chunk_start = bs + 4
            elseif c1 == 92 and c2 == 92 then
                pn = pn + 1; parts[pn] = "\\"; chunk_start = bs + 4
            elseif c1 == 47 then
                pn = pn + 1; parts[pn] = "/"; chunk_start = bs + 3
            elseif c1 == 110 then
                pn = pn + 1; parts[pn] = "\n"; chunk_start = bs + 3
            elseif c1 == 114 then
                pn = pn + 1; parts[pn] = "\r"; chunk_start = bs + 3
            elseif c1 == 116 then
                pn = pn + 1; parts[pn] = "\t"; chunk_start = bs + 3
            elseif c1 == 98 then
                pn = pn + 1; parts[pn] = "\b"; chunk_start = bs + 3
            elseif c1 == 102 then
                pn = pn + 1; parts[pn] = "\f"; chunk_start = bs + 3
            else
                return nil, nil
            end
            bs = sfind(s, "\\", chunk_start, true)
        elseif nb == 47 then
            if bs > chunk_start then
                pn = pn + 1; parts[pn] = ssub(s, chunk_start, bs - 1)
            end
            pn = pn + 1; parts[pn] = "/"
            chunk_start = bs + 2
            bs = sfind(s, "\\", chunk_start, true)
        else
            return nil, nil
        end
    end
    return nil, nil
end

--- Skip ASCII and JSON-escaped whitespace (` `, `\t`, `\n`, `\r`, `\n`, `\r`, `\t`) in `body_raw`.
local function skip_esc_ws(s, p)
    local b = sbyte(s, p)
    while b == 32 or b == 9 or b == 10 or b == 13
        or (b == 92 and (sbyte(s, p + 1) == 110 or sbyte(s, p + 1) == 114 or sbyte(s, p + 1) == 116))
    do
        p = p + (b == 92 and 2 or 1)
        b = sbyte(s, p)
    end
    return p, b
end

--- Skip an ignored double-escaped JSON string starting right after opening `\"`.
--- Returns next_pos right after closing `\"`, or nil if malformed.
local function skip_esc_str(s, start)
    local q = sfind(s, '\\"', start, true)
    while q do
        if sbyte(s, q - 1) ~= 92 then
            return q + 2
        end
        local bs_count = 0
        local k = q - 1
        while k >= start and sbyte(s, k) == 92 do
            bs_count = bs_count + 1
            k = k - 1
        end
        if bs_count % 4 == 0 then
            return q + 2
        elseif bs_count % 2 ~= 0 then
            return nil
        end
        q = sfind(s, '\\"', q + 2, true)
    end
    return nil
end

--- Skip backwards over ASCII and escaped whitespace in `body_raw`.
local function rskip_esc_ws(s, p, min_p)
    while p >= min_p do
        local b = sbyte(s, p)
        if b == 32 or b == 9 or b == 10 or b == 13 then
            p = p - 1
        elseif p > min_p and sbyte(s, p - 1) == 92 and (b == 110 or b == 114 or b == 116) then
            p = p - 2
        else
            return p, b
        end
    end
    return min_p - 1, nil
end

--- True single-pass ignored property-string skipper directly on `body_raw` (no Pass-1 `}` scan!).
--- Searches `":` (not `\\":`) to avoid KMP backtracking on thousands of `\\` backslashes inside paths,
--- with a zero-call compact byte check for `\"},{\"key\":` and `\",\"key\":` before whitespace fallback.
local function skip_esc_prop_str_stream(s, start)
    local nc = sfind(s, '":', start, true)
    if nc and nc > start and sbyte(s, nc - 1) == 92 then
        -- Walk backwards from `nc - 2` (at most 40 bytes) to locate opening `\"` of the next key
        local k = nc - 2
        local kmin = nc - 40
        if kmin < start then kmin = start end
        local kstart = nil
        while k >= kmin do
            if sbyte(s, k) == 34 and k > kmin and sbyte(s, k - 1) == 92 then
                kstart = k - 1
                break
            end
            k = k - 1
        end
        if kstart then
            -- Zero-call compact fast path: `[^\]\"},{\"key\":` or `[^\]\",\"key\":`
            local c1, c2, c3, c4, c5, c6 = sbyte(s, kstart - 6, kstart - 1)
            if c6 == 123 and c5 == 44 and c4 == 125 and c3 == 34 and c2 == 92 and c1 ~= 92 then
                return kstart - 3
            elseif c6 == 44 and c5 == 34 and c4 == 92 and c3 ~= 92 then
                return kstart - 1
            end
            local dp, db = rskip_esc_ws(s, kstart - 1, start)
            local end_tok_pos = nil
            if db == 44 then
                end_tok_pos = dp
            elseif db == 123 then
                local cp, cb = rskip_esc_ws(s, dp - 1, start)
                if cb == 44 then
                    local bp, bb = rskip_esc_ws(s, cp - 1, start)
                    if bb == 125 then
                        end_tok_pos = bp
                    end
                end
            end
            if end_tok_pos then
                local qp, qb = rskip_esc_ws(s, end_tok_pos - 1, start)
                if qb == 34 and qp >= start + 1 and sbyte(s, qp - 1) == 92 then
                    local bs_count = 0
                    local bk = qp - 2
                    while bk >= start and sbyte(s, bk) == 92 do
                        bs_count = bs_count + 1
                        bk = bk - 1
                    end
                    if bs_count % 4 == 0 then
                        return end_tok_pos
                    end
                end
            end
        end
    elseif not nc then
        local bp = sfind(s, "}", start, true)
        if bp then
            local c1, c2, c3 = sbyte(s, bp - 3, bp - 1)
            if c3 == 34 and c2 == 92 and c1 ~= 92 then
                return bp
            end
            local qp, qb = rskip_esc_ws(s, bp - 1, start)
            if qb == 34 and qp >= start + 1 and sbyte(s, qp - 1) == 92 then
                local bs_count = 0
                local bk = qp - 2
                while bk >= start and sbyte(s, bk) == 92 do
                    bs_count = bs_count + 1
                    bk = bk - 1
                end
                if bs_count % 4 == 0 then
                    return bp
                end
            end
        end
    end
    return skip_esc_str(s, start)
end

--- Skip any ignored JSON value inside `body_raw` or a single-object slice `obj` starting at `p`.
local function skip_esc_value(s, p)
    local b = sbyte(s, p)
    if b == 92 and sbyte(s, p + 1) == 34 then
        return skip_esc_prop_str_stream(s, p + 2)
    elseif b == 123 or b == 91 then
        local depth = 1
        local cur = p + 1
        local slen = #s
        while cur <= slen and depth > 0 do
            local cb = sbyte(s, cur)
            if cb == 92 and sbyte(s, cur + 1) == 34 then
                cur = skip_esc_str(s, cur + 2)
                if not cur then return nil end
            elseif cb == 123 or cb == 91 then
                depth = depth + 1
                if depth > 16 then return nil end
                cur = cur + 1
            elseif cb == 125 or cb == 93 then
                depth = depth - 1
                cur = cur + 1
            else
                cur = cur + 1
            end
        end
        return depth == 0 and cur or nil
    elseif b == 116 then
        return ssub(s, p, p + 3) == "true" and (p + 4) or nil
    elseif b == 102 then
        return ssub(s, p, p + 4) == "false" and (p + 5) or nil
    elseif b == 110 then
        return ssub(s, p, p + 3) == "null" and (p + 4) or nil
    elseif b and ((b >= 48 and b <= 57) or b == 45) then
        local cur = p + 1
        local nb = sbyte(s, cur)
        while nb and ((nb >= 48 and nb <= 57) or nb == 46 or nb == 43 or nb == 45 or nb == 69 or nb == 101) do
            cur = cur + 1
            nb = sbyte(s, cur)
        end
        return cur
    end
    return nil
end

--- Parse a signed integer (or `null` -> `false` sentinel) at `p` inside `body_raw`.
--- Returns (nil, nil) on unsupported representations so caller falls back to full json_decode.
local function parse_esc_int(s, p)
    local d1, d2, d3, d4 = sbyte(s, p, p + 3)
    if d1 == 110 and ssub(s, p, p + 3) == "null" then
        local tb = sbyte(s, p + 4)
        if not tb or tb == 44 or tb == 125 or tb == 93 or tb == 32 or tb == 9 or tb == 10 or tb == 13 or tb == 92 then
            return false, p + 4
        end
        return nil, nil
    end
    local neg = false
    if d1 == 45 then
        neg = true
        p = p + 1
        d1, d2, d3, d4 = d2, d3, d4, sbyte(s, p + 3)
    end
    if not d1 or d1 < 48 or d1 > 57 then return nil, nil end
    local num = d1 - 48
    local end_p = p + 1
    local tb = d2
    if d2 and d2 >= 48 and d2 <= 57 then
        num = num * 10 + (d2 - 48); end_p = p + 2; tb = d3
        if d3 and d3 >= 48 and d3 <= 57 then
            num = num * 10 + (d3 - 48); end_p = p + 3; tb = d4
            if d4 and d4 >= 48 and d4 <= 57 then
                num = num * 10 + (d4 - 48); end_p = p + 4
                tb = sbyte(s, end_p)
                while tb and tb >= 48 and tb <= 57 do
                    num = num * 10 + (tb - 48)
                    end_p = end_p + 1
                    tb = sbyte(s, end_p)
                end
            end
        end
    end
    if tb and tb ~= 44 and tb ~= 125 and tb ~= 93 and tb ~= 32 and tb ~= 9 and tb ~= 10 and tb ~= 13 and tb ~= 92 then
        return nil, nil
    end
    return neg and -num or num, end_p
end

--- Parse a JSON boolean (or `null` -> `false`) at `p` inside `body_raw`.
--- Returns (nil, nil) on unsupported representations so caller falls back to full json_decode.
local function parse_esc_bool(s, p)
    local b = sbyte(s, p)
    if b == 116 and ssub(s, p, p + 3) == "true" then
        local tb = sbyte(s, p + 4)
        if not tb or tb == 44 or tb == 125 or tb == 93 or tb == 32 or tb == 9 or tb == 10 or tb == 13 or tb == 92 then
            return true, p + 4
        end
    elseif b == 102 and ssub(s, p, p + 4) == "false" then
        local tb = sbyte(s, p + 5)
        if not tb or tb == 44 or tb == 125 or tb == 93 or tb == 32 or tb == 9 or tb == 10 or tb == 13 or tb == 92 then
            return false, p + 5
        end
    elseif b == 110 and ssub(s, p, p + 3) == "null" then
        local tb = sbyte(s, p + 4)
        if not tb or tb == 44 or tb == 125 or tb == 93 or tb == 32 or tb == 9 or tb == 10 or tb == 13 or tb == 92 then
            return false, p + 4
        end
    end
    return nil, nil
end

--- Single-pass forward key-value scanner + inline best-asset selector over JSON-escaped `body_raw`.
--- Zero rescanning for absent optional fields (`humor`, `upvotes`, `downvotes`), full JSON whitespace
--- tolerance (`"nsfw": true`, `"epilepsy": true`, `"humor": true`), and quote-aware O(1) skipping of
--- arbitrarily long escaped `notes` / nested `author` / `tags`.
local function try_fast_parse_sgdb_assets_escaped(body_raw, asset_kind, opts)
    local len = #body_raw
    if len < 4096 then return nil end

    local ss, se = sfind(body_raw, '\\"success\\"', 1, true)
    if not ss then return nil end
    local sp, sb = skip_esc_ws(body_raw, se + 1)
    if sb ~= 58 then return nil end
    sp, sb = skip_esc_ws(body_raw, sp + 1)
    local ok_flag, sp2 = parse_esc_bool(body_raw, sp)
    if ok_flag ~= true or not sp2 then return nil end

    local ds, de = sfind(body_raw, '\\"data\\"', sp2, true)
    if not ds then ds, de = sfind(body_raw, '\\"data\\"', 1, true) end
    if not ds then return nil end
    local pos, b = skip_esc_ws(body_raw, de + 1)
    if b ~= 58 then return nil end
    pos, b = skip_esc_ws(body_raw, pos + 1)
    if b ~= 91 then return nil end
    pos, b = skip_esc_ws(body_raw, pos + 1)
    if b == 93 then return { success = true, data = {} } end
    if b ~= 123 then return nil end

    local is_cover = (asset_kind == "cover" or asset_kind == nil)
    local scorer = score_grid
    if asset_kind == "hero" then scorer = score_hero
    elseif asset_kind == "logo" then scorer = score_logo end
    local allow_nsfw = opts and opts.allow_nsfw == true
    local allow_epilepsy = opts and opts.allow_epilepsy == true
    local allow_humor = opts and opts.allow_humor == true

    local has_best = false
    local best_score, best_id = 0, 0
    local best_url, best_w, best_h, best_sc_raw, best_up, best_dn, best_mime = nil, nil, nil, nil, nil, nil, nil
    local best_nsfw, best_epi, best_hum = false, false, false
    local scratch = {}

    while true do
        if b ~= 123 then return nil end
        pos = pos + 1
        local ob = sbyte(body_raw, pos)
        if ob <= 32 or (ob == 92 and sbyte(body_raw, pos + 1) ~= 34) then
            pos, ob = skip_esc_ws(body_raw, pos)
        end

        local id, url, width, height, score, upvotes, downvotes, mime = nil, nil, nil, nil, nil, nil, nil, nil
        local nsfw, epilepsy, humor = false, false, false

        if ob == 125 then
            pos = pos + 1
        else
            while true do
                if ob ~= 92 or sbyte(body_raw, pos + 1) ~= 34 then return nil end
                local ke = sfind(body_raw, "\\", pos + 2, true)
                if not ke or sbyte(body_raw, ke + 1) ~= 34 then return nil end
                local key = ssub(body_raw, pos + 2, ke - 1)
                pos = ke + 2
                ob = sbyte(body_raw, pos)
                if ob ~= 58 then
                    pos, ob = skip_esc_ws(body_raw, pos)
                    if ob ~= 58 then return nil end
                end
                pos = pos + 1
                ob = sbyte(body_raw, pos)
                if ob <= 32 or (ob == 92 and sbyte(body_raw, pos + 1) ~= 34) then
                    pos, ob = skip_esc_ws(body_raw, pos)
                end

                local kind = SGDB_KEEP[key]
                if kind == 2 or kind == 8 then -- url / mime
                    if ob == 92 and sbyte(body_raw, pos + 1) == 34 then
                        local bs = sfind(body_raw, "\\", pos + 2, true)
                        if bs and sbyte(body_raw, bs + 1) == 34 then
                            local sval = ssub(body_raw, pos + 2, bs - 1)
                            if kind == 2 then url = sval else mime = sval end
                            pos = bs + 2
                        else
                            local sval, np = read_escaped_json_str(body_raw, pos + 2)
                            if not np then return nil end
                            if kind == 2 then url = sval else mime = sval end
                            pos = np
                        end
                    elseif ob == 110 and ssub(body_raw, pos, pos + 3) == "null" then
                        pos = pos + 4
                    else
                        return nil
                    end
                elseif kind == 9 or kind == 10 or kind == 11 then -- nsfw / epilepsy / humor (zero-alloc byte check)
                    local bval
                    if ob == 102 then
                        local f2, f3, f4, f5 = sbyte(body_raw, pos + 1, pos + 4)
                        if f2 == 97 and f3 == 108 and f4 == 115 and f5 == 101 then
                            bval = false; pos = pos + 5
                        else return nil end
                    elseif ob == 116 then
                        local t2, t3, t4 = sbyte(body_raw, pos + 1, pos + 3)
                        if t2 == 114 and t3 == 117 and t4 == 101 then
                            bval = true; pos = pos + 4
                        else return nil end
                    elseif ob == 110 then
                        local n2, n3, n4 = sbyte(body_raw, pos + 1, pos + 3)
                        if n2 == 117 and n3 == 108 and n4 == 108 then
                            bval = false; pos = pos + 4
                        else return nil end
                    else
                        return nil
                    end
                    if kind == 9 then nsfw = bval elseif kind == 10 then epilepsy = bval else humor = bval end
                elseif kind then -- integer: id / width / height / score / upvotes / downvotes
                    local ival
                    if ob and ob >= 48 and ob <= 57 then
                        local d2, d3, d4 = sbyte(body_raw, pos + 1, pos + 3)
                        ival = ob - 48
                        local ep = pos + 1
                        local tb = d2
                        if d2 and d2 >= 48 and d2 <= 57 then
                            ival = ival * 10 + (d2 - 48); ep = pos + 2; tb = d3
                            if d3 and d3 >= 48 and d3 <= 57 then
                                ival = ival * 10 + (d3 - 48); ep = pos + 3; tb = d4
                                if d4 and d4 >= 48 and d4 <= 57 then
                                    ival = ival * 10 + (d4 - 48); ep = pos + 4
                                    tb = sbyte(body_raw, ep)
                                    while tb and tb >= 48 and tb <= 57 do
                                        ival = ival * 10 + (tb - 48)
                                        ep = ep + 1
                                        tb = sbyte(body_raw, ep)
                                    end
                                end
                            end
                        end
                        if tb and tb ~= 44 and tb ~= 125 and tb ~= 32 and tb ~= 9 and tb ~= 10 and tb ~= 13 and tb ~= 92 then
                            return nil
                        end
                        pos = ep
                    else
                        local np
                        ival, np = parse_esc_int(body_raw, pos)
                        if not np then return nil end
                        if ival == false then ival = nil end
                        pos = np
                    end
                    if ival ~= nil then
                        if kind == 1 then id = ival
                        elseif kind == 3 then width = ival
                        elseif kind == 4 then height = ival
                        elseif kind == 5 then score = ival
                        elseif kind == 6 then upvotes = ival
                        else downvotes = ival end
                    end
                elseif ob == 92 and sbyte(body_raw, pos + 1) == 34 then
                    local np = skip_esc_prop_str_stream(body_raw, pos + 2)
                    if not np then return nil end
                    pos = np
                else
                    local np = skip_esc_value(body_raw, pos)
                    if not np then return nil end
                    pos = np
                end

                ob = sbyte(body_raw, pos)
                if ob ~= 44 and ob ~= 125 then
                    pos, ob = skip_esc_ws(body_raw, pos)
                end
                if ob == 44 then
                    pos = pos + 1
                    ob = sbyte(body_raw, pos)
                    if ob <= 32 or (ob == 92 and sbyte(body_raw, pos + 1) ~= 34) then
                        pos, ob = skip_esc_ws(body_raw, pos)
                    end
                elseif ob == 125 then
                    pos = pos + 1
                    break
                else
                    return nil
                end
            end
        end

        if (not (nsfw and not allow_nsfw))
            and (not (epilepsy and not allow_epilepsy))
            and (not (humor and not allow_humor))
        then
            local sc
            if is_cover then
                local w = width or 0
                local h = height or 0
                local pts = 0
                if w > 0 and h > 0 then
                    if w == 600 and h == 900 then
                        pts = 1000060
                    else
                        local ratio = w / h
                        if w < h and mabs(ratio - 0.75) <= 0.03 then pts = 1000030
                        elseif w < h and ratio >= 0.62 and ratio <= 0.78 then pts = 1000000
                        elseif w < h then pts = 500000 end
                        if w >= 600 then pts = pts + 40 elseif w >= 342 then pts = pts + 15 end
                    end
                end
                if mime == "image/png" or mime == "image/jpeg" then pts = pts + 20
                elseif mime == "image/webp" then pts = pts + 10
                elseif ltype(mime) == "string" then
                    local lm = string.lower(mime)
                    if lm == "image/png" or lm == "image/jpeg" then pts = pts + 20
                    elseif lm == "image/webp" then pts = pts + 10 end
                end
                local raw_sc = score ~= nil and score or ((upvotes or 0) - (downvotes or 0))
                if raw_sc > 4000 then raw_sc = 4000 elseif raw_sc < -4000 then raw_sc = -4000 end
                sc = pts + raw_sc * 100
            else
                scratch.id = id; scratch.url = url; scratch.width = width; scratch.height = height
                scratch.score = score; scratch.upvotes = upvotes; scratch.downvotes = downvotes; scratch.mime = mime
                sc = scorer(scratch)
            end
            local nid = id or 0
            if (not has_best) or sc > best_score or (sc == best_score and nid < best_id) then
                if is_allowed_https_url(url) then
                    has_best = true
                    best_score = sc; best_id = nid
                    best_url = url; best_w = width; best_h = height
                    best_sc_raw = score; best_up = upvotes; best_dn = downvotes; best_mime = mime
                    best_nsfw = nsfw; best_epi = epilepsy; best_hum = humor
                end
            end
        end

        b = sbyte(body_raw, pos)
        if b == 44 and sbyte(body_raw, pos + 1) == 123 then
            pos = pos + 1
            b = 123
        else
            if b ~= 44 and b ~= 93 then
                pos, b = skip_esc_ws(body_raw, pos)
            end
            if b == 44 then
                pos, b = skip_esc_ws(body_raw, pos + 1)
            elseif b == 93 then
                local tp, tb = skip_esc_ws(body_raw, pos + 1)
                if tb ~= 125 then return nil end
                local _, end_b = skip_esc_ws(body_raw, tp + 1)
                if end_b == nil then
                    local best_item = has_best and {
                        id = best_id,
                        url = best_url,
                        width = best_w,
                        height = best_h,
                        score = best_sc_raw,
                        upvotes = best_up,
                        downvotes = best_dn,
                        mime = best_mime,
                        nsfw = best_nsfw,
                        epilepsy = best_epi,
                        humor = best_hum,
                    } or nil
                    return { success = true, data = best_item and { best_item } or {} }
                end
                return nil
            else
                return nil
            end
        end
    end
end

local function sgdb_get(path, api_key, asset_kind, opts)
    local url = API_BASE .. path
    if not is_allowed_https_url(url) then
        return nil, "disallowed URL: " .. url
    end
    local res, err = broker_http_get_raw_envelope(url, api_key)
    if err or ltype(res) ~= "table" then
        return nil, ltostring(err or "empty SteamGridDB broker response")
    end
    local code = ltonumber(res.status_code or res.status) or 200
    if code == 401 or code == 403 then
        return nil, "HTTP_" .. ltostring(code) .. "_UNAUTHORIZED"
    end
    if code == 404 then
        return { success = false, status_code = 404, data = nil }, nil
    end
    if code < 200 or code >= 300 then
        return nil, "HTTP_" .. ltostring(code)
    end
    -- Fast path: parse directly from JSON-escaped body_raw without 300k-step gsub unescape!
    if asset_kind ~= nil and ltype(res._body_raw) == "string" then
        local fast_esc = try_fast_parse_sgdb_assets_escaped(res._body_raw, asset_kind, opts)
        if fast_esc ~= nil then
            return fast_esc, nil
        end
    end
    local body = res.body
    local body_no_bs = res._body_no_bs == true
    if body == nil and ltype(res._raw_envelope) == "string" then
        local full_env = decode_http_envelope(res._raw_envelope)
        if full_env == nil then
            local dec, derr = json_decode(res._raw_envelope)
            if derr or ltype(dec) ~= "table" then
                return nil, "invalid SteamGridDB envelope: " .. ltostring(derr)
            end
            full_env = dec
        end
        body = full_env.body
        body_no_bs = full_env._body_no_bs == true
    end
    if ltype(body) ~= "string" or body == "" then
        return nil, "empty SteamGridDB response"
    end
    if asset_kind ~= nil then
        local fast = try_fast_parse_sgdb_assets(body, body_no_bs)
        if fast ~= nil then
            return fast, nil
        end
    end
    local doc, derr = json_decode(body)
    if derr or ltype(doc) ~= "table" then
        return nil, "invalid SteamGridDB JSON: " .. ltostring(derr)
    end
    return doc, nil
end

local function is_steam_source_id(val)
    return val == "steam" or val == "steam-library"
end

--- Consistent Steam store provenance: accept "steam" or "steam-library", and reject
--- stray steam_appid whenever game.sources is non-empty with only non-Steam sources.
local function resolve_steam_appid(game)
    if ltype(game) ~= "table" then return "" end
    local src = string.lower(trim(ltostring(game.primary_source or game.source or "")))
    local pid = string.lower(trim(ltostring(game.plugin_id or "")))

    if ltype(game.sources) == "table" and #game.sources > 0 then
        for i = 1, #game.sources do
            local entry = game.sources[i]
            if ltype(entry) == "table" then
                local esrc = string.lower(trim(ltostring(entry.source or entry.provider or "")))
                local epid = string.lower(trim(ltostring(entry.plugin_id or "")))
                if is_steam_source_id(esrc) or is_steam_source_id(epid) then
                    local candidate = trim(ltostring(entry.store_game_id or entry.appid or ""))
                    return is_digits(candidate) and candidate or ""
                end
            end
        end
        return ""
    end

    if is_steam_source_id(src) or is_steam_source_id(pid) then
        local candidate = trim(ltostring(game.steam_appid or game.store_game_id or game.appid or ""))
        return is_digits(candidate) and candidate or ""
    end

    local explicit_steam_id = trim(ltostring(game.steam_appid or ""))
    if src == "" and pid == "" and is_digits(explicit_steam_id) then
        return explicit_steam_id
    end

    return ""
end

local function resolve_sgdb_game(game, api_key)
    local steam_appid = resolve_steam_appid(game)

    -- 1. Direct lookup via Steam AppID
    if is_digits(steam_appid) then
        local doc, err = sgdb_get("/games/steam/" .. steam_appid, api_key)
        if err then
            return nil, "failed", err
        end
        if doc and doc.success == true and type(doc.data) == "table" and tonumber(doc.data.id) ~= nil then
            return {
                id = math.floor(tonumber(doc.data.id)),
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
    local encoded_query = url_encode(title)
    local doc, err = sgdb_get("/search/autocomplete/" .. encoded_query, api_key)
    if err then
        return nil, "failed", err
    end
    if doc and doc.success == true and type(doc.data) == "table" then
        local matched = pick_autocomplete_match(doc.data, title)
        if matched then
            return {
                id = math.floor(tonumber(matched.id)),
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
    if ltype(cfg) == "table" then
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

local function fetch_artwork_for_game(params)
    STATE.cancelled = false
    local job_id = tostring(params.job_id or "steamgriddb.fetch_artwork")
    local api_key = resolve_api_key(params)

    -- Passive error reporting when API key is missing (ZERO modal dialogs!)
    if api_key == "" then
        local msg = "SteamGridDB API key is not configured; add it under Settings > SteamGridDB."
        report_progress(job_id, 0, 1, "blocked", msg, "MISSING_API_KEY")
        return {
            ok = false,
            status = "missing_api_key",
            error = msg,
            imported = json_array({}),
        }
    end

    local game = type(params.game) == "table" and params.game or params
    if (game.name == nil or trim(tostring(game.name)) == "") and game.steam_appid == nil and params.game_id ~= nil then
        local qres, qerr = broker_call("games.query", {
            plugin_id = PLUGIN_ID,
            game_id = params.game_id,
        })
        if not qerr and type(qres) == "table" then
            if type(qres.game) == "table" then
                game = qres.game
            elseif type(qres.games) == "table" and type(qres.games[1]) == "table" then
                game = qres.games[1]
            end
        end
    end

    -- Respect explicit per-request allow_nsfw=false even when STATE.allow_nsfw is true.
    local allow_nsfw
    if params.allow_nsfw ~= nil then
        allow_nsfw = (params.allow_nsfw == true)
    else
        allow_nsfw = (STATE.allow_nsfw == true)
    end
    local opts = {
        allow_nsfw = allow_nsfw,
        allow_epilepsy = params.allow_epilepsy == true,
        allow_humor = params.allow_humor == true,
    }
    local nsfw_q = opts.allow_nsfw and "any" or "false"
    local apply = params.apply ~= false

    report_progress(job_id, 1, 5, "running", "Resolving game on SteamGridDB")
    local sgdb_game, lookup_status, rerr = resolve_sgdb_game(game, api_key)
    if not sgdb_game then
        local out_status = (lookup_status == "not_found") and "not_found" or "failed"
        local err_code = (lookup_status == "not_found") and "NOT_FOUND" or "LOOKUP_FAILED"
        report_progress(job_id, 5, 5, "failed", "SteamGridDB lookup failed: " .. tostring(rerr), err_code)
        return {
            ok = false,
            status = out_status,
            error = tostring(rerr),
            imported = json_array({}),
        }
    end

    if STATE.cancelled then
        report_progress(job_id, 1, 5, "cancelled", "SteamGridDB artwork fetch cancelled")
        return { ok = false, status = "cancelled", cancelled = true, imported = json_array({}) }
    end

    local sgdb_id = tostring(sgdb_game.id)
    local warnings = json_array({})
    local errors = json_array({})
    local fetch_attempts = 3
    local fetch_failures = 0

    -- Step 2: Vertical 3:4 / 2:3 cover grids (canonical 600x900, 342x482, 660x930)
    report_progress(job_id, 2, 5, "running", "Fetching vertical covers for " .. sgdb_game.name)
    local grids_doc, gerr = sgdb_get(
        "/grids/game/" .. sgdb_id .. "?dimensions=600x900,342x482,660x930&nsfw=" .. nsfw_q .. "&humor=false&epilepsy=false",
        api_key,
        "grid",
        opts
    )
    local best_cover = nil
    if gerr then
        fetch_failures = fetch_failures + 1
        errors[#errors + 1] = "grids fetch failed: " .. gerr
        warnings[#warnings + 1] = "grids fetch failed: " .. gerr
    elseif grids_doc and grids_doc.success == true then
        best_cover = pick_best_asset(grids_doc.data, "grid", opts)
    end

    -- Step 3: Hero backdrops
    report_progress(job_id, 3, 5, "running", "Fetching hero backdrops for " .. sgdb_game.name)
    local heroes_doc, herr = sgdb_get(
        "/heroes/game/" .. sgdb_id .. "?nsfw=" .. nsfw_q .. "&humor=false&epilepsy=false",
        api_key,
        "hero",
        opts
    )
    local best_hero = nil
    if herr then
        fetch_failures = fetch_failures + 1
        errors[#errors + 1] = "heroes fetch failed: " .. herr
        warnings[#warnings + 1] = "heroes fetch failed: " .. herr
    elseif heroes_doc and heroes_doc.success == true then
        best_hero = pick_best_asset(heroes_doc.data, "hero", opts)
    end

    -- Step 4: Transparent logos
    report_progress(job_id, 4, 5, "running", "Fetching logos for " .. sgdb_game.name)
    local logos_doc, lerr = sgdb_get(
        "/logos/game/" .. sgdb_id .. "?nsfw=" .. nsfw_q .. "&humor=false&epilepsy=false",
        api_key,
        "logo",
        opts
    )
    local best_logo = nil
    if lerr then
        fetch_failures = fetch_failures + 1
        errors[#errors + 1] = "logos fetch failed: " .. lerr
        warnings[#warnings + 1] = "logos fetch failed: " .. lerr
    elseif logos_doc and logos_doc.success == true then
        best_logo = pick_best_asset(logos_doc.data, "logo", opts)
    end

    if fetch_failures == fetch_attempts then
        local msg = "All SteamGridDB artwork requests failed for " .. sgdb_game.name
        report_progress(job_id, 5, 5, "failed", msg, "ARTWORK_FETCH_FAILED")
        return {
            ok = false,
            status = "failed",
            error = msg,
            sgdb_game = sgdb_game,
            selected = {},
            imported = json_array({}),
            warnings = warnings,
            errors = errors,
        }
    end

    local selected = {
        cover = best_cover,
        background = best_hero,
        logo = best_logo,
    }

    local imported = json_array({})
    local import_attempts = 0
    local import_failures = 0
    local game_key = tostring(params.game_id or game.id or sgdb_id)
    local roles = { "cover", "background", "logo" }

    if apply then
        for i = 1, #roles do
            if STATE.cancelled then break end
            local role = roles[i]
            local asset = selected[role]
            if asset and is_allowed_https_url(asset.url) then
                import_attempts = import_attempts + 1
                local asset_id = tostring(asset.id or "0")
                local mres, merr = broker_call("media.import", {
                    idempotency_key = "steamgriddb:media:" .. game_key .. ":" .. role .. ":" .. asset_id,
                    plugin_id = PLUGIN_ID,
                    game_id = params.game_id or game.id,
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
                local struct_err = (not merr and type(mres) == "table" and (mres.ok == false or mres.error ~= nil))
                    and tostring(mres.error or "media.import rejected") or nil
                if merr or struct_err then
                    import_failures = import_failures + 1
                    local reason = merr or struct_err
                    errors[#errors + 1] = "media.import(" .. role .. ") failed: " .. reason
                    warnings[#warnings + 1] = "media.import(" .. role .. ") failed: " .. reason
                else
                    imported[#imported + 1] = {
                        role = role,
                        asset_id = asset_id,
                        url = asset.url,
                        width = tonumber(asset.width),
                        height = tonumber(asset.height),
                    }
                end
            end
        end
    end

    if apply and import_attempts > 0 and import_failures == import_attempts then
        local msg = "All SteamGridDB media.import requests failed for " .. sgdb_game.name
        report_progress(job_id, 5, 5, "failed", msg, "MEDIA_IMPORT_FAILED")
        return {
            ok = false,
            status = "failed",
            error = msg,
            sgdb_game = sgdb_game,
            selected = {
                cover = best_cover and { id = best_cover.id, url = best_cover.url, width = best_cover.width, height = best_cover.height } or nil,
                background = best_hero and { id = best_hero.id, url = best_hero.url, width = best_hero.width, height = best_hero.height } or nil,
                logo = best_logo and { id = best_logo.id, url = best_logo.url, width = best_logo.width, height = best_logo.height } or nil,
            },
            imported = imported,
            warnings = warnings,
            errors = errors,
        }
    end

    STATE.last_fetched_game = sgdb_game.name
    local final_status = (#errors > 0) and "partial" or "succeeded"
    report_progress(job_id, 5, 5, final_status,
        "SteamGridDB imported " .. tostring(#imported) .. " artwork asset(s) for " .. sgdb_game.name)

    return {
        ok = true,
        status = final_status,
        sgdb_game = sgdb_game,
        selected = {
            cover = best_cover and { id = best_cover.id, url = best_cover.url, width = best_cover.width, height = best_cover.height } or nil,
            background = best_hero and { id = best_hero.id, url = best_hero.url, width = best_hero.width, height = best_hero.height } or nil,
            logo = best_logo and { id = best_logo.id, url = best_logo.url, width = best_logo.width, height = best_logo.height } or nil,
        },
        imported = imported,
        warnings = warnings,
        errors = errors,
    }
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
    return json_encode(fetch_artwork_for_game(params))
end

function action_invoke(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "invalid params: " .. tostring(err) })
    end
    local action = tostring(params.action or "")
    if action == "steamgriddb.fetch_artwork" then
        return json_encode(fetch_artwork_for_game(params))
    end
    return json_encode({ ok = false, error = "unknown action: " .. action })
end

function job_run(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "invalid params: " .. tostring(err) })
    end
    local kind = tostring(params.kind or params.job or "steamgriddb.fetch_artwork")
    if kind == "steamgriddb.fetch_artwork" then
        return json_encode(fetch_artwork_for_game(params))
    elseif kind == "steamgriddb.fetch_batch" and type(params.games) == "table" then
        local results = json_array({})
        local succeeded_count = 0
        local partial_count = 0
        local failed_count = 0
        for i = 1, #params.games do
            if STATE.cancelled then break end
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
        local actions = json_array({})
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
        items = json_array({}),
    })
end

-- Export pure helpers for unit tests without polluting Protocol v1 globals.
_STEAMGRIDDB = {
    json_encode = json_encode,
    json_decode = json_decode,
    decode_http_envelope = decode_http_envelope,
    url_encode = url_encode,
    is_allowed_https_url = is_allowed_https_url,
    rank_assets = rank_assets,
    pick_best_asset = pick_best_asset,
    pick_autocomplete_match = pick_autocomplete_match,
    resolve_steam_appid = resolve_steam_appid,
}
