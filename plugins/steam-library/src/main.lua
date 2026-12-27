-- PlayCaddy First-Party Pilot Plugin: Steam Library (Protocol v1, Lua 5.1 sandbox)
-- Self-contained package: zero external libs, zero Core imports, zero modal dialogs.

local PLUGIN_ID = "steam-library"
local MAX_JSON_DEPTH = 32
local MAX_VDF_DEPTH = 32

local ALLOWED_MEDIA_HOSTS = {
    ["store.steampowered.com"] = true,
    ["shared.fastly.steamstatic.com"] = true,
    ["cdn.akamai.steamstatic.com"] = true,
    ["shared.akamai.steamstatic.com"] = true,
}

local ltype = type
local lpairs = pairs
local ltostring = tostring
local ltonumber = tonumber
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

local lgetmetatable = getmetatable
local lsetmetatable = setmetatable

-- Explicit array marker for deterministic JSON encoding AND strict array validation on decode.
local ARRAY_MT = { __is_json_array = true }
local JSON_NULL = {}

local function json_array(t)
    t = t or {}
    return lsetmetatable(t, ARRAY_MT)
end

local function is_decoded_json_array(t)
    return ltype(t) == "table" and lgetmetatable(t) == ARRAY_MT
end

local function is_json_array(t)
    if ltype(t) ~= "table" then return false end
    if lgetmetatable(t) == ARRAY_MT then return true end
    if t[1] == nil then return false end
    local count = 0
    local max_i = 0
    for k, _ in lpairs(t) do
        if ltype(k) ~= "number" or k < 1 or mfloor(k) ~= k then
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
        return "\239\191\189" -- U+FFFD
    elseif cp <= 0x7F then
        return string.char(cp)
    elseif cp <= 0x7FF then
        local b1 = 0xC0 + math.floor(cp / 64)
        local b2 = 0x80 + (cp % 64)
        return string.char(b1, b2)
    elseif cp <= 0xFFFF then
        local b1 = 0xE0 + math.floor(cp / 4096)
        local b2 = 0x80 + (math.floor(cp / 64) % 64)
        local b3 = 0x80 + (cp % 64)
        return string.char(b1, b2, b3)
    else
        local b1 = 0xF0 + math.floor(cp / 262144)
        local b2 = 0x80 + (math.floor(cp / 4096) % 64)
        local b3 = 0x80 + (math.floor(cp / 64) % 64)
        local b4 = 0x80 + (cp % 64)
        return string.char(b1, b2, b3, b4)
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

local function has_ctrl_byte(s)
    local len = #s
    local i = 1
    while i <= len do
        local j = i + 15
        if j > len then j = len end
        local b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15, b16 = sbyte(s, i, j)
        if b1 < 32 or (b2 and b2 < 32) or (b3 and b3 < 32) or (b4 and b4 < 32)
            or (b5 and b5 < 32) or (b6 and b6 < 32) or (b7 and b7 < 32) or (b8 and b8 < 32)
            or (b9 and b9 < 32) or (b10 and b10 < 32) or (b11 and b11 < 32) or (b12 and b12 < 32)
            or (b13 and b13 < 32) or (b14 and b14 < 32) or (b15 and b15 < 32) or (b16 and b16 < 32)
        then
            return true
        end
        i = j + 1
    end
    return false
end

local function json_escape_str(s)
    if not sfind(s, '"', 1, true) and not sfind(s, "\\", 1, true) and not has_ctrl_byte(s) then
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
    -- pos points at opening '"'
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
    if b == 93 then -- ']'
        return arr, pos + 1, nil
    end
    local n = 0
    while true do
        local val, next_pos, err
        if b == 123 then -- '{' fast-path for object arrays (e.g. GetOwnedGames)
            val, next_pos, err = json_parse_object(s, pos, depth + 1)
        elseif b == 34 then -- '"' fast-path for string arrays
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
        if b == 93 then -- ']'
            return arr, pos + 1, nil
        elseif b == 44 then -- ','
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
    if b == 125 then -- '}'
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
        -- Inlined fast-path for ordinary JSON keys (avoids per-key call frame)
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
            if b ~= 58 then -- ':'
                return nil, pos, "expected ':' after key"
            end
            pos = pos + 1
            b = sbyte(s, pos)
            if b and b <= 32 then
                pos = json_skip_ws(s, pos)
                b = sbyte(s, pos)
            end
        end
        -- Inlined fast-paths for common scalar values (string, integer, bool)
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
            if b == 125 then -- '}'
                return obj, pos + 1, nil
            elseif b == 44 then -- ','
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
    if b == 123 then -- '{'
        return json_parse_object(s, pos, depth)
    elseif b == 91 then -- '['
        return json_parse_array(s, pos, depth)
    elseif b == 34 then -- '"'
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
-- Helpers & Broker Wrapper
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

local function is_valid_api_key(s)
    return type(s) == "string" and #s >= 16 and #s <= 128 and string.match(s, "^[%x%w_%-]+$") ~= nil
end

--- Deterministic dual 32-bit digest (16 lowercase hex chars) for collision-free idempotency keys.
--- Packs 4 bytes per exact IEEE-754 integer round (65599 * 2^32 and 1315423 * 2^32 < 2^53).
local function stable_hash_hex(s)
    s = ltostring(s or "")
    local h1 = 5381
    local h2 = 2166136261
    local len = #s
    local i = 1
    while i <= len do
        local j = i + 7
        if j > len then j = len end
        local b1, b2, b3, b4, b5, b6, b7, b8 = sbyte(s, i, j)
        local w1 = b1 + (b2 or 0) * 256 + (b3 or 0) * 65536 + (b4 or 0) * 16777216
        h1 = (h1 * 65599 + w1) % 4294967296
        h2 = (h2 * 1315423 + w1 + i) % 4294967296
        if b5 then
            local w2 = b5 + (b6 or 0) * 256 + (b7 or 0) * 65536 + (b8 or 0) * 16777216
            h1 = (h1 * 65599 + w2) % 4294967296
            h2 = (h2 * 1315423 + w2 + i + 4) % 4294967296
        end
        i = j + 1
    end
    h1 = (h1 * 65599 + len) % 4294967296
    h2 = (h2 * 1315423 + len) % 4294967296
    return sformat("%08x%08x", h1, h2)
end

local function is_allowed_media_https_url(url)
    if type(url) ~= "string" or #url > 8192 then return false end
    if string.sub(url, 1, 8) ~= "https://" then return false end
    local slash = string.find(url, "/", 9, true)
    local host = slash and string.sub(url, 9, slash - 1) or string.sub(url, 9)
    if ALLOWED_MEDIA_HOSTS[host] ~= true then return false end
    if string.find(url, "#", 9, true) ~= nil or string.find(url, "\\", 9, true) ~= nil then return false end
    if string.find(url, "[^%w%p]", 9) ~= nil then return false end
    return true
end

local function bit_has_flag(flags, mask)
    if type(flags) ~= "number" or flags < 0 then return false end
    local f = math.floor(flags)
    return math.floor(f / mask) % 2 == 1
end

local function normalize_path(p)
    if type(p) ~= "string" then return "" end
    local s = trim(p)
    -- Strip trailing slashes except drive root like "C:\" or "/"
    while #s > 1 do
        local last = string.sub(s, -1)
        if (last == "\\" or last == "/") and not (#s == 3 and string.sub(s, 2, 2) == ":") then
            s = string.sub(s, 1, -2)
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
    if string.find(base, "/", 1, true) and not string.find(base, "\\", 1, true) then
        sep = "/"
    end
    local clean_rel = string.gsub(rel, "[/\\]+", sep)
    clean_rel = string.gsub(clean_rel, "^" .. (sep == "\\" and "\\" or "/") .. "+", "")
    if string.sub(base, -1) == sep then
        return base .. clean_rel
    end
    return base .. sep .. clean_rel
end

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

--- Extract outer HTTP envelope metadata and raw (still JSON-escaped) body slice in O(1) steps.
--- Validates all non-body envelope fields with full `json_decode` on the tiny shell.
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

    -- Check tail (last 1024 bytes) for trailing fields after "body" (`",` with unescaped quote)
    -- before accepting Case 1 (body as the last key ending with `"}`).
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

    -- Validate all envelope fields except body string via full json_decode on the tiny shell
    local shell = ssub(raw, first, body_start - 1) .. ssub(raw, body_end_q, last)
    local env, serr = json_decode(shell)
    if serr or ltype(env) ~= "table" then
        return nil, nil
    end

    return env, ssub(raw, body_start, body_end_q - 1)
end

--- Fast-path decoder for large broker `http.request` JSON envelopes (`{"status":200,"body":"..."}`).
--- Uses a single native table-driven `gsub` to unescape `"body"` and validates the outer shell via
--- `json_decode`, falling back to full `json_decode` on any edge case (e.g. `\uXXXX`, non-string body).
local function decode_http_envelope(raw)
    local env, body_raw = split_http_envelope_raw(raw)
    if not env then return nil end
    local body = sgsub(body_raw, "\\(.)", HTTP_UNESC_MAP)
    if sfind(body, "\\", 1, true) == nil then
        -- Proves body_raw had zero \uXXXX, zero invalid escapes, and zero literal backslashes.
        env.body = body
        env._body_no_bs = true
        return env
    end
    -- Rare path: body contains a backslash (literal \\, \uXXXX, or invalid escape).
    -- Fall back to full json_decode if \uXXXX or any non-standard escape is present.
    if sfind(body_raw, "\\u", 1, true) or sfind(body_raw, '\\[^"\\/bfnrt]') then
        return nil
    end
    env.body = body
    env._body_no_bs = false
    return env
end

local function broker_http_get_raw_envelope(url)
    if ltype(host_call) ~= "function" then
        return nil, "HOST_CALL_UNAVAILABLE"
    end
    local encoded = '{"method":"GET","plugin_id":"steam-library","url":' .. json_escape_str(url) .. "}"
    local ok, raw = pcall(host_call, "http.request", encoded)
    if not ok then
        return nil, ltostring(raw)
    end
    if raw == nil or raw == "" or raw == "null" or raw == "{}" then
        return { ok = true }, nil
    end
    -- Zero-unescape fast split for large HTTP envelopes (lets streaming parsers skip 300k-step gsub)
    if #raw >= 4096 then
        local env, body_raw = split_http_envelope_raw(raw)
        if env and body_raw then
            -- Clear placeholder empty body from shell decode so fallbacks ALWAYS trigger cleanly.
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

local function broker_call_raw(method, encoded_json)
    if ltype(host_call) ~= "function" then
        return nil, "HOST_CALL_UNAVAILABLE"
    end
    local ok, raw = pcall(host_call, method, encoded_json)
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

local function broker_call(method, params_tbl)
    return broker_call_raw(method, json_encode(params_tbl or {}))
end

local function report_progress(job_id, current, total, status, message)
    local payload = {
        plugin_id = PLUGIN_ID,
        job_id = job_id or "steam.sync",
        current = current or 0,
        total = total or 0,
        status = status or "running",
        message = message or "",
    }
    -- Passive progress reporting only; failures never interrupt sync.
    pcall(broker_call, "jobs.progress", payload)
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
        local b0 = string.byte(text, pos)
        if b0 == 32 or b0 == 9 or b0 == 10 or b0 == 13 then
            local _, ws_end = string.find(text, "^[ \t\r\n]+", pos)
            if ws_end then
                pos = ws_end + 1
            end
        end
        if pos <= len and string.byte(text, pos) == 47 and string.byte(text, pos + 1) == 47 then
            local nl = string.find(text, "\n", pos + 2, true)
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

    local b = string.byte(text, pos)
    if b == 123 then -- '{'
        return "lbrace", "{", pos + 1, nil
    elseif b == 125 then -- '}'
        return "rbrace", "}", pos + 1, nil
    elseif b == 34 then -- '"'
        pos = pos + 1
        -- Fast path: ordinary quoted VDF tokens without backslash escapes slice in one jump
        local q = string.find(text, '"', pos, true)
        if not q then
            return nil, nil, len + 1, "unterminated vdf string"
        end
        local raw = string.sub(text, pos, q - 1)
        if not string.find(raw, "\\", 1, true) then
            return "string", raw, q + 1, nil
        end

        local out = {}
        while pos <= len do
            local sp = string.find(text, '["\\]', pos)
            if not sp then
                return nil, nil, len + 1, "unterminated vdf string"
            end
            if sp > pos then
                out[#out + 1] = string.sub(text, pos, sp - 1)
            end
            pos = sp
            local cb = string.byte(text, pos)
            if cb == 34 then
                return "string", table.concat(out), pos + 1, nil
            else -- '\'
                pos = pos + 1
                if pos > len then
                    return nil, nil, pos, "unterminated vdf escape"
                end
                local esc = string.sub(text, pos, pos)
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
        local stop = string.find(text, '[ \t\r\n{}"]', pos)
        local end_pos = stop or (len + 1)
        local tok = string.sub(text, pos, end_pos - 1)
        local cmt = string.find(tok, "//", 1, true)
        if cmt then
            end_pos = pos + cmt - 1
            tok = string.sub(tok, 1, cmt - 1)
        end
        return "string", tok, end_pos, nil
    end
end

local function parse_vdf(text)
    if type(text) ~= "string" then
        return nil, "vdf input must be string"
    end
    -- Strip optional UTF-8 BOM
    if string.sub(text, 1, 3) == "\239\187\191" then
        text = string.sub(text, 4)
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
-- Steam Manifest & API Normalizers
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
        appid = appid,
        name = name ~= "" and name or ("Steam App " .. appid),
        installdir = installdir,
        install_directory = install_directory,
        install_size = size_on_disk and math.floor(size_on_disk) or nil,
        state_flags = math.floor(state_flags),
        is_installed = is_installed,
        last_updated = last_updated and math.floor(last_updated) or nil,
    }, nil
end

local OWNED_KEEP = {
    appid = 1,
    name = 2,
    playtime_forever = 3,
    rtime_last_played = 4,
    img_icon_url = 5,
}

--- True single-pass monotone cursor parser for large compact GetOwnedGames JSON payloads (>= 4 KiB).
--- Touches every byte at most once and skips unused fields without allocating strings or tables.
--- Falls back to full json_decode on any escaping, whitespace, or structural anomaly.
local function try_fast_parse_owned_games(raw_json, body_no_bs)
    local len = #raw_json
    if len < 4096 then return nil end
    if not body_no_bs and sfind(raw_json, "\\", 1, true) then return nil end

    local gs, ge = sfind(raw_json, '"games":[', 1, true)
    if not gs then return nil end
    local pos = ge + 1
    local b = sbyte(raw_json, pos)
    if b == 93 then return {} end
    if b ~= 123 then return nil end

    local out = {}
    local n = 0
    while true do
        if sbyte(raw_json, pos) ~= 123 then return nil end
        pos = pos + 1
        b = sbyte(raw_json, pos)
        local appid_num, name, mins, last_played, icon = nil, nil, 0, nil, nil

        if b == 125 then
            pos = pos + 1
        else
            while true do
                if b ~= 34 then return nil end
                local kq = sfind(raw_json, '"', pos + 1, true)
                if not kq or sbyte(raw_json, kq + 1) ~= 58 then return nil end
                local key = ssub(raw_json, pos + 1, kq - 1)
                pos = kq + 2
                b = sbyte(raw_json, pos)
                local kind = OWNED_KEEP[key]

                if kind == 2 or kind == 5 then -- name / img_icon_url
                    if b == 34 then
                        local vq = sfind(raw_json, '"', pos + 1, true)
                        if not vq then return nil end
                        local sval = ssub(raw_json, pos + 1, vq - 1)
                        if kind == 2 then name = sval else icon = sval end
                        pos = vq + 1
                    elseif b == 110 and ssub(raw_json, pos, pos + 3) == "null" then
                        pos = pos + 4
                    else
                        return nil
                    end
                elseif kind then -- appid / playtime_forever / rtime_last_played
                    if b and b >= 48 and b <= 57 then
                        local num = b - 48
                        pos = pos + 1
                        b = sbyte(raw_json, pos)
                        while b and b >= 48 and b <= 57 do
                            num = num * 10 + (b - 48)
                            pos = pos + 1
                            b = sbyte(raw_json, pos)
                        end
                        if b == 46 or b == 69 or b == 101 then return nil end
                        if kind == 1 then
                            appid_num = num
                        elseif kind == 3 then
                            mins = num
                        else
                            if num > 0 then last_played = num end
                        end
                    elseif b == 110 and ssub(raw_json, pos, pos + 3) == "null" then
                        pos = pos + 4
                    else
                        return nil
                    end
                else
                    -- Skip unused field without slicing or allocating
                    if b == 34 then
                        local vq = sfind(raw_json, '"', pos + 1, true)
                        if not vq then return nil end
                        pos = vq + 1
                    elseif b == 91 then
                        local ae = sfind(raw_json, "]", pos + 1, true)
                        if not ae then return nil end
                        local nested_arr = sfind(raw_json, "[", pos + 1, true)
                        if nested_arr and nested_arr < ae then return nil end
                        pos = ae + 1
                    elseif b == 123 then
                        return nil
                    elseif b == 116 then -- true
                        pos = pos + 4
                    elseif b == 102 then -- false
                        pos = pos + 5
                    elseif b == 110 then -- null
                        pos = pos + 4
                    else
                        -- Number scalar
                        pos = pos + 1
                        b = sbyte(raw_json, pos)
                        while b and b ~= 44 and b ~= 125 do
                            pos = pos + 1
                            b = sbyte(raw_json, pos)
                        end
                    end
                end

                b = sbyte(raw_json, pos)
                if b == 44 then
                    pos = pos + 1
                    b = sbyte(raw_json, pos)
                elseif b == 125 then
                    pos = pos + 1
                    break
                else
                    return nil
                end
            end
        end

        if appid_num ~= nil then
            local appid = ltostring(appid_num)
            local clean_name = name and trim(name) or ""
            n = n + 1
            out[n] = {
                appid = appid,
                name = clean_name ~= "" and clean_name or ("Steam App " .. appid),
                playtime_baseline_s = mfloor(mins * 60),
                last_activity_unix = last_played,
                img_icon_url = icon,
            }
        end

        b = sbyte(raw_json, pos)
        if b == 44 then
            pos = pos + 1
        elseif b == 93 then
            local tail = trim(ssub(raw_json, pos + 1, len))
            if tail == "}}" or tail == "} }" then
                return out
            end
            return nil
        else
            return nil
        end
    end
end

--- Scan & decode a double-escaped inner JSON string inside broker `body_raw` starting right after `\"`.
--- Handles plain strings in 1 `string.find` and decodes inner `\\\"`, `\\\\`, `\\/`, `\\n`, `\\r`, `\\t`, `\\b`, `\\f`.
--- Returns (decoded_str, next_pos) or (nil, nil) to fall back on `\uXXXX` or unknown escapes.
local function read_escaped_json_str(s, start)
    local bs = sfind(s, "\\", start, true)
    if not bs then return nil, nil end
    local nb = sbyte(s, bs + 1)
    if nb == 34 then -- Fast path: zero internal escapes
        return ssub(s, start, bs - 1), bs + 2
    end
    local parts = {}
    local pn = 0
    local chunk_start = start
    while bs do
        nb = sbyte(s, bs + 1)
        if nb == 34 then -- Closing `\"`
            if bs > chunk_start then
                pn = pn + 1; parts[pn] = ssub(s, chunk_start, bs - 1)
            end
            return tconcat(parts), bs + 2
        elseif nb == 92 then -- Outer `\\` -> inner escape prefix `\`
            local c1, c2 = sbyte(s, bs + 2, bs + 3)
            if bs > chunk_start then
                pn = pn + 1; parts[pn] = ssub(s, chunk_start, bs - 1)
            end
            if c1 == 92 and c2 == 34 then -- `\\\"` -> literal `"`
                pn = pn + 1; parts[pn] = '"'
                chunk_start = bs + 4
            elseif c1 == 92 and c2 == 92 then -- `\\\\` -> literal `\`
                pn = pn + 1; parts[pn] = "\\"
                chunk_start = bs + 4
            elseif c1 == 47 then -- `\\/` -> `/`
                pn = pn + 1; parts[pn] = "/"
                chunk_start = bs + 3
            elseif c1 == 110 then -- `\\n` -> `\n`
                pn = pn + 1; parts[pn] = "\n"
                chunk_start = bs + 3
            elseif c1 == 114 then -- `\\r` -> `\r`
                pn = pn + 1; parts[pn] = "\r"
                chunk_start = bs + 3
            elseif c1 == 116 then -- `\\t` -> `\t`
                pn = pn + 1; parts[pn] = "\t"
                chunk_start = bs + 3
            elseif c1 == 98 then -- `\\b` -> `\b`
                pn = pn + 1; parts[pn] = "\b"
                chunk_start = bs + 3
            elseif c1 == 102 then -- `\\f` -> `\f`
                pn = pn + 1; parts[pn] = "\f"
                chunk_start = bs + 3
            else
                return nil, nil
            end
            bs = sfind(s, "\\", chunk_start, true)
        elseif nb == 47 then -- Outer `\/` -> `/`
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

--- Fast property-string skipper inside a bounded single-object slice `obj` (len `obj_len`, ending at `}`).
--- Scans at most 1x over long ignored strings (`description`, `notes`), jumping over arbitrarily many
--- internal `\\\"` escaped quotes in O(1) `string.find` calls.
local function skip_esc_prop_str(obj, start, obj_len)
    -- Common fast path: last string property of `obj` (ends with `\"}` and has no subsequent `\":` key)
    if obj_len >= start + 2 and sbyte(obj, obj_len - 1) == 34 and sbyte(obj, obj_len - 2) == 92 then
        if sfind(obj, '\\":', start, true) == nil then
            local bs_count = 0
            local k = obj_len - 3
            while k >= start and sbyte(obj, k) == 92 do
                bs_count = bs_count + 1
                k = k - 1
            end
            if bs_count % 4 == 0 then
                return obj_len
            end
        end
    end
    local q = sfind(obj, '\\",', start, true)
    while q do
        if sbyte(obj, q - 1) ~= 92 then
            return q + 2
        end
        local bs_count = 0
        local k = q - 1
        while k >= start and sbyte(obj, k) == 92 do
            bs_count = bs_count + 1
            k = k - 1
        end
        if bs_count % 4 == 0 then
            return q + 2
        elseif bs_count % 2 ~= 0 then
            return nil
        end
        q = sfind(obj, '\\",', q + 3, true)
    end
    return skip_esc_str(obj, start)
end

--- Skip any ignored JSON value inside `body_raw` or a single-object slice `obj` starting at `p`.
local function skip_esc_value(s, p, obj_len)
    local b = sbyte(s, p)
    if b == 92 and sbyte(s, p + 1) == 34 then
        if obj_len then
            return skip_esc_prop_str(s, p + 2, obj_len)
        end
        return skip_esc_str(s, p + 2)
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

--- Parse a non-negative integer (or `null` -> `false` sentinel) at `p` inside `body_raw`.
--- Returns (nil, nil) on unsupported representations (floats, strings, negatives) so caller falls back.
local function parse_esc_uint(s, p)
    local d1, d2, d3, d4 = sbyte(s, p, p + 3)
    if d1 == 110 and ssub(s, p, p + 3) == "null" then
        local tb = sbyte(s, p + 4)
        if not tb or tb == 44 or tb == 125 or tb == 93 or tb == 32 or tb == 9 or tb == 10 or tb == 13 or tb == 92 then
            return false, p + 4
        end
        return nil, nil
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
    return num, end_p
end

--- Materialize name/playtime/last_activity lazily for a single escaped GetOwnedGames slice
--- using ONE single forward key-value pass (zero rescanning for absent optional fields,
--- full JSON whitespace tolerance, and per-object fallback on unsupported value representations).
local function materialize_escaped_owned_game(rec)
    if not rec or not rec._src then return rec end
    local obj = ssub(rec._src, rec._s, rec._e)
    local obj_len = #obj
    rec._src = nil
    rec._s = nil
    rec._e = nil

    local ok = true
    local name = nil
    local mins = 0
    local last_played = nil

    local p = 2 -- right after `{`
    local b = sbyte(obj, p)
    if b <= 32 or (b == 92 and sbyte(obj, p + 1) ~= 34) then
        p, b = skip_esc_ws(obj, p)
    end

    if b ~= 125 then
        while true do
            if b ~= 92 or sbyte(obj, p + 1) ~= 34 then ok = false; break end
            local ke = sfind(obj, "\\", p + 2, true)
            if not ke or sbyte(obj, ke + 1) ~= 34 then ok = false; break end
            local key = ssub(obj, p + 2, ke - 1)
            p = ke + 2
            b = sbyte(obj, p)
            if b ~= 58 then
                p, b = skip_esc_ws(obj, p)
                if b ~= 58 then ok = false; break end
            end
            p = p + 1
            b = sbyte(obj, p)
            if b <= 32 or (b == 92 and sbyte(obj, p + 1) ~= 34) then
                p, b = skip_esc_ws(obj, p)
            end

            if key == "name" then
                if b == 92 and sbyte(obj, p + 1) == 34 then
                    local bs = sfind(obj, "\\", p + 2, true)
                    if bs and sbyte(obj, bs + 1) == 34 then
                        name = ssub(obj, p + 2, bs - 1)
                        p = bs + 2
                    else
                        local sval, np = read_escaped_json_str(obj, p + 2)
                        if not np then ok = false; break end
                        name = sval
                        p = np
                    end
                elseif b == 110 and ssub(obj, p, p + 3) == "null" then
                    name = nil
                    p = p + 4
                else
                    ok = false; break
                end
            elseif key == "playtime_forever" then
                if b and b >= 48 and b <= 57 then
                    local d2, d3, d4 = sbyte(obj, p + 1, p + 3)
                    local num = b - 48
                    local ep = p + 1
                    local tb = d2
                    if d2 and d2 >= 48 and d2 <= 57 then
                        num = num * 10 + (d2 - 48); ep = p + 2; tb = d3
                        if d3 and d3 >= 48 and d3 <= 57 then
                            num = num * 10 + (d3 - 48); ep = p + 3; tb = d4
                            if d4 and d4 >= 48 and d4 <= 57 then
                                num = num * 10 + (d4 - 48); ep = p + 4
                                tb = sbyte(obj, ep)
                                while tb and tb >= 48 and tb <= 57 do
                                    num = num * 10 + (tb - 48)
                                    ep = ep + 1
                                    tb = sbyte(obj, ep)
                                end
                            end
                        end
                    end
                    if tb and tb ~= 44 and tb ~= 125 and tb ~= 32 and tb ~= 9 and tb ~= 10 and tb ~= 13 and tb ~= 92 then
                        ok = false; break
                    end
                    mins = num
                    p = ep
                else
                    local val, np = parse_esc_uint(obj, p)
                    if not np then ok = false; break end
                    mins = (val == false) and 0 or val
                    p = np
                end
            elseif key == "rtime_last_played" then
                local val, np = parse_esc_uint(obj, p)
                if not np then ok = false; break end
                last_played = (val and val > 0) and val or nil
                p = np
            elseif b == 92 and sbyte(obj, p + 1) == 34 then
                local np = skip_esc_prop_str(obj, p + 2, obj_len)
                if not np then ok = false; break end
                p = np
            elseif b and ((b >= 48 and b <= 57) or b == 45) then
                local cur = p + 1
                local nb = sbyte(obj, cur)
                while nb and ((nb >= 48 and nb <= 57) or nb == 46 or nb == 43 or nb == 45 or nb == 69 or nb == 101) do
                    cur = cur + 1
                    nb = sbyte(obj, cur)
                end
                p = cur
            elseif b == 116 and ssub(obj, p, p + 3) == "true" then
                p = p + 4
            elseif b == 102 and ssub(obj, p, p + 4) == "false" then
                p = p + 5
            elseif b == 110 and ssub(obj, p, p + 3) == "null" then
                p = p + 4
            else
                local np = skip_esc_value(obj, p, obj_len)
                if not np then ok = false; break end
                p = np
            end

            b = sbyte(obj, p)
            if b ~= 44 and b ~= 125 then
                p, b = skip_esc_ws(obj, p)
            end
            if b == 44 then
                p = p + 1
                b = sbyte(obj, p)
                if b <= 32 or (b == 92 and sbyte(obj, p + 1) ~= 34) then
                    p, b = skip_esc_ws(obj, p)
                end
            elseif b == 125 then
                break
            else
                ok = false; break
            end
        end
    end

    if ok then
        local clean_name = name and trim(name) or ""
        rec.name = clean_name ~= "" and clean_name or ("Steam App " .. rec.appid)
        rec.playtime_baseline_s = mfloor(mins * 60)
        rec.last_activity_unix = last_played
        return rec
    end

    -- Per-object fallback (e.g. \uXXXX or float playtime inside one game): decode ONLY this object
    local unesc = json_decode('"' .. obj .. '"')
    if ltype(unesc) == "string" then
        local g = json_decode(unesc)
        if ltype(g) == "table" then
            local raw_name = ltype(g.name) == "string" and trim(g.name) or ""
            local fmins = ltonumber(g.playtime_forever) or 0
            if fmins < 0 then fmins = 0 end
            local lp = ltonumber(g.rtime_last_played)
            if lp and lp <= 0 then lp = nil end
            rec.name = raw_name ~= "" and raw_name or ("Steam App " .. rec.appid)
            rec.playtime_baseline_s = mfloor(fmins * 60)
            rec.last_activity_unix = lp and mfloor(lp) or nil
            return rec
        end
    end
    rec.name = "Steam App " .. rec.appid
    rec.playtime_baseline_s = 0
    return rec
end

--- Direct lazy object-index scanner over a JSON-escaped GetOwnedGames `body_raw` slice.
--- Extracts ONLY `appid` and `(pos, obj_e)` byte offsets during the initial scan so even 200+
--- compact titles in 75 KiB stay far under Blood's 500k step limit; full fields are materialized
--- lazily only for the active page in `run_sync`.
local function try_fast_parse_owned_games_escaped(body_raw)
    local len = #body_raw
    if len < 4096 then return nil end

    local gs, ge = sfind(body_raw, '\\"games\\"', 1, true)
    if not gs then return nil end
    local pos, b = skip_esc_ws(body_raw, ge + 1)
    if b ~= 58 then return nil end
    pos, b = skip_esc_ws(body_raw, pos + 1)
    if b ~= 91 then return nil end
    pos, b = skip_esc_ws(body_raw, pos + 1)
    if b == 93 then return {} end
    if b ~= 123 then return nil end

    local out = {}
    local n = 0
    local is_sorted_unique = true
    local prev_appid = -1
    while true do
        if sbyte(body_raw, pos) ~= 123 then return nil end
        local obj_e = sfind(body_raw, "}", pos + 1, true)
        if not obj_e then return nil end
        -- Fast path for compact `,{` or `]` boundary (zero skip_esc_ws calls on 200+ objects)
        local nb1, nb2 = sbyte(body_raw, obj_e + 1, obj_e + 2)
        local after_p = obj_e + 1
        if nb1 == 44 and nb2 == 123 then
            after_p = obj_e + 2
        elseif nb1 ~= 93 then
            after_p, nb1 = skip_esc_ws(body_raw, obj_e + 1)
            local hops = 0
            while true do
                if nb1 == 93 then
                    break
                elseif nb1 == 44 then
                    local next_p, next_b = skip_esc_ws(body_raw, after_p + 1)
                    if next_b == 123 then
                        after_p = next_p
                        break
                    end
                end
                hops = hops + 1
                if hops > 4 then return nil end
                obj_e = sfind(body_raw, "}", obj_e + 1, true)
                if not obj_e then return nil end
                after_p, nb1 = skip_esc_ws(body_raw, obj_e + 1)
            end
        end

        -- Extract appid directly from body_raw at pos (zero-alloc byte check for compact `{\"appid\":123`)
        local p = nil
        local k1, k2, k3, k4, k5, k6, k7, k8, k9, k10 = sbyte(body_raw, pos + 1, pos + 10)
        if k1 == 92 and k2 == 34 and k3 == 97 and k4 == 112 and k5 == 112 and k6 == 105 and k7 == 100 and k8 == 92 and k9 == 34 and k10 == 58 then
            p = pos + 11
        else
            local as, ae = sfind(body_raw, '\\"appid\\"', pos + 1, true)
            if as and as < obj_e then
                p = ae + 1
                local ab = sbyte(body_raw, p)
                if ab ~= 58 then p, ab = skip_esc_ws(body_raw, p) end
                if ab ~= 58 then return nil end
                p = p + 1
                ab = sbyte(body_raw, p)
                if ab <= 32 or ab == 92 then
                    p, ab = skip_esc_ws(body_raw, p)
                end
            end
        end
        if p then
            local d1, d2, d3, d4 = sbyte(body_raw, p, p + 3)
            if not d1 or d1 < 48 or d1 > 57 then return nil end
            local appid_num = d1 - 48
            local end_p = p + 1
            local tb = d2
            if d2 and d2 >= 48 and d2 <= 57 then
                appid_num = appid_num * 10 + (d2 - 48); end_p = p + 2; tb = d3
                if d3 and d3 >= 48 and d3 <= 57 then
                    appid_num = appid_num * 10 + (d3 - 48); end_p = p + 3; tb = d4
                    if d4 and d4 >= 48 and d4 <= 57 then
                        appid_num = appid_num * 10 + (d4 - 48); end_p = p + 4
                        tb = sbyte(body_raw, end_p)
                        while tb and tb >= 48 and tb <= 57 do
                            appid_num = appid_num * 10 + (tb - 48)
                            end_p = end_p + 1
                            tb = sbyte(body_raw, end_p)
                        end
                    end
                end
            end
            if tb and tb ~= 44 and tb ~= 125 and tb ~= 93 and tb ~= 32 and tb ~= 9 and tb ~= 10 and tb ~= 13 and tb ~= 92 then
                return nil
            end
            if appid_num <= prev_appid then is_sorted_unique = false end
            prev_appid = appid_num
            n = n + 1
            out[n] = {
                appid_num = appid_num,
                _src = body_raw,
                _s = pos,
                _e = obj_e,
            }
        end

        if nb1 == 44 then
            pos = after_p
        else -- 93 ']'
            local tail_p, tb1 = skip_esc_ws(body_raw, after_p + 1)
            if tb1 ~= 125 then return nil end
            local tail_p2, tb2 = skip_esc_ws(body_raw, tail_p + 1)
            if tb2 ~= 125 then return nil end
            local _, end_b = skip_esc_ws(body_raw, tail_p2 + 1)
            if end_b == nil then
                return out, is_sorted_unique
            end
            return nil
        end
    end
end

local function parse_owned_games_json(raw_json, body_no_bs)
    if ltype(raw_json) == "string" then
        local fast = try_fast_parse_owned_games(raw_json, body_no_bs)
        if fast ~= nil then
            return fast, nil
        end
    end
    local doc, err = json_decode(raw_json)
    if err then return nil, err end
    if type(doc) ~= "table" or type(doc.response) ~= "table" then
        return nil, "invalid GetOwnedGames response envelope"
    end
    local list = doc.response.games
    if list == nil then
        return {}, nil
    end
    if type(list) ~= "table" then
        return nil, "response.games is not an array"
    end

    local out = {}
    local mfloor = math.floor
    for i = 1, #list do
        local g = list[i]
        if type(g) == "table" and g.appid ~= nil then
            local raw_id = g.appid
            local appid
            if type(raw_id) == "number" and raw_id >= 0 and mfloor(raw_id) == raw_id then
                appid = raw_id < 1000000000000 and tostring(raw_id) or sformat("%.0f", raw_id)
            else
                local n = tonumber(raw_id)
                appid = n and n >= 0 and sformat("%.0f", mfloor(n)) or ""
            end
            if appid ~= "" and (type(raw_id) == "number" or is_digits(appid)) then
                local mins = type(g.playtime_forever) == "number" and g.playtime_forever or (tonumber(g.playtime_forever) or 0)
                if mins < 0 then mins = 0 end
                local last_played = type(g.rtime_last_played) == "number" and g.rtime_last_played or tonumber(g.rtime_last_played)
                if last_played and last_played <= 0 then last_played = nil end
                local raw_name = type(g.name) == "string" and g.name or ""
                local name = trim(raw_name)
                out[#out + 1] = {
                    appid = appid,
                    name = name ~= "" and name or ("Steam App " .. appid),
                    playtime_baseline_s = mfloor(mins * 60),
                    last_activity_unix = last_played and mfloor(last_played) or nil,
                    img_icon_url = type(g.img_icon_url) == "string" and g.img_icon_url or nil,
                }
            end
        end
    end
    return out, nil
end

local function parse_store_appdetails_json(raw_json, appid)
    local doc, err = json_decode(raw_json)
    if err then return nil, err end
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
    local developers = json_array({})
    if type(d.developers) == "table" then
        for i = 1, #d.developers do
            if type(d.developers[i]) == "string" and d.developers[i] ~= "" then
                developers[#developers + 1] = d.developers[i]
            end
        end
    end
    local publishers = json_array({})
    if type(d.publishers) == "table" then
        for i = 1, #d.publishers do
            if type(d.publishers[i]) == "string" and d.publishers[i] ~= "" then
                publishers[#publishers + 1] = d.publishers[i]
            end
        end
    end
    local release_date = nil
    if type(d.release_date) == "table" and type(d.release_date.date) == "string" and d.release_date.date ~= "" then
        release_date = d.release_date.date
    end
    local critic_score = nil
    if type(d.metacritic) == "table" and type(d.metacritic.score) == "number" then
        critic_score = math.floor(d.metacritic.score)
    end

    return {
        appid = key,
        name = trim(tostring(d.name or "")),
        short_description = type(d.short_description) == "string" and d.short_description or "",
        developers = developers,
        publishers = publishers,
        genres = genres,
        release_date = release_date,
        critic_score = critic_score,
        header_image = type(d.header_image) == "string" and d.header_image or nil,
        background = type(d.background) == "string" and d.background or nil,
    }, nil
end

local function compute_fingerprint(item)
    local inst_tag = "preserve"
    if item.preserve_local_install_state ~= true then
        inst_tag = item.is_installed and "1" or "0"
    end
    return table.concat({
        item.appid or "",
        item.name or "",
        inst_tag,
        item.install_directory or "",
        tostring(item.install_size or ""),
        tostring(item.playtime_baseline_s or ""),
        tostring(item.last_updated or ""),
        tostring(item.last_activity_unix or ""),
    }, "|")
end

local function build_game_proposal(merged)
    local appid = merged.appid
    local fp_raw = compute_fingerprint(merged)
    local fp = stable_hash_hex(fp_raw)
    local preserve_local = merged.preserve_local_install_state == true
    local proposal = {
        idempotency_key = "steam-library:game:" .. appid .. ":" .. fp,
        plugin_id = PLUGIN_ID,
        source = "steam",
        store_game_id = appid,
        name = merged.name or ("Steam App " .. appid),
        preserve_local_install_state = preserve_local,
        -- Baseline playtime only: Core must keep native PlayCaddy sessions untouched.
        playtime_baseline_s = merged.playtime_baseline_s,
        playtime_merge_policy = "baseline_only_preserve_native",
        last_activity_unix = merged.last_activity_unix,
        actions = json_array({
            {
                ordinal = 0,
                name = "Play on Steam",
                action_type = "url",
                path = "steam://run/" .. appid,
                arguments = "",
                working_dir = "",
                is_play_action = true,
            },
        }),
        links = json_array({
            {
                name = "Steam Store",
                url = "https://store.steampowered.com/app/" .. appid .. "/",
            },
        }),
    }
    -- Only assert local install fields when backed by a clean local scan or manifest.
    if not preserve_local then
        proposal.is_installed = merged.is_installed == true
        proposal.install_directory = merged.install_directory or ""
        proposal.install_size = merged.install_size
        proposal.last_updated = merged.last_updated
    end
    return proposal, fp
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

local function load_kv_json(key)
    local res, err = broker_call("kv.get", { plugin_id = PLUGIN_ID, key = key })
    if err or type(res) ~= "table" then return nil end
    if res.found == false then return nil end
    if type(res.value) == "table" or type(res.value) == "string" or type(res.value) == "boolean" or type(res.value) == "number" then
        return res.value
    end
    if type(res.value_json) == "string" then
        local decoded = json_decode(res.value_json)
        return decoded
    end
    return nil
end

local function save_kv_json(key, value, idem_suffix)
    return broker_call("kv.set", {
        idempotency_key = "steam-library:kv:" .. key .. ":" .. tostring(idem_suffix or "v1"),
        plugin_id = PLUGIN_ID,
        key = key,
        value = value,
    })
end

local function resolve_config(params)
    local stored = load_kv_json("config")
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
        local res, err = broker_call("fs.read", {
            plugin_id = PLUGIN_ID,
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
            local dir_res, derr = broker_call("fs.read", {
                plugin_id = PLUGIN_ID,
                scope = "steam",
                op = "list_dir",
                path = steamapps_dir,
            })
            local entries_valid = (not derr)
                and ltype(dir_res) == "table"
                and dir_res.ok ~= false
                and dir_res.error == nil
                and is_decoded_json_array(dir_res.entries)
            if entries_valid then
                local entries = dir_res.entries
                local count = 0
                for k, v in lpairs(entries) do
                    if ltype(k) ~= "number" or k < 1 or mfloor(k) ~= k or ltype(v) ~= "string" or v == "" then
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
                warnings[#warnings + 1] = "steamapps list_dir failed: " .. ltostring(derr or (ltype(dir_res) == "table" and dir_res.error) or "invalid entries")
            else
                had_local_source = true
                for j = 1, #dir_res.entries do
                    local fname = dir_res.entries[j]
                    local matched_id = smatch(fname, "^appmanifest_(%d+)%.acf$")
                    if matched_id and not seen[matched_id] then
                        seen[matched_id] = true
                        appids_to_read[#appids_to_read + 1] = matched_id
                    end
                end
                tsort(appids_to_read, function(a, b) return ltonumber(a) < ltonumber(b) end)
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
                local res, rerr = broker_call("fs.read", {
                    plugin_id = PLUGIN_ID,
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

local function collect_web_games(params, cfg, warnings, allow_ordered_array)
    local by_appid = {}
    local raw_body = params.owned_games_json
    local body_no_bs = false

    if type(raw_body) ~= "string" then
        if not is_valid_api_key(cfg.api_key) or not is_digits(cfg.steam_id) then
            if cfg.sync_web_api and (cfg.api_key ~= "" or cfg.steam_id ~= "") then
                warnings[#warnings + 1] = "invalid steam_id or api_key format; skipping Web API sync"
            end
            return by_appid, nil
        end
        local free_flag = cfg.include_free_games and "1" or "0"
        local url = "https://api.steampowered.com/IPlayerService/GetOwnedGames/v1/?"
            .. "key=" .. cfg.api_key
            .. "&steamid=" .. cfg.steam_id
            .. "&include_appinfo=1"
            .. "&include_played_free_games=" .. free_flag
            .. "&format=json"
        local res, err = broker_http_get_raw_envelope(url)
        if err or ltype(res) ~= "table" then
            warnings[#warnings + 1] = "Steam Web API request failed: " .. ltostring(err or "empty response")
            return by_appid, nil
        end
        local status_code = ltonumber(res.status_code or res.status) or 200
        if status_code < 200 or status_code >= 300 then
            warnings[#warnings + 1] = "Steam Web API returned HTTP " .. ltostring(status_code)
            return by_appid, nil
        end
        -- Fast path: parse directly from JSON-escaped body_raw without 300k-step gsub unescape!
        if ltype(res._body_raw) == "string" then
            local fast_games, is_sorted_unique = try_fast_parse_owned_games_escaped(res._body_raw)
            if fast_games ~= nil then
                if allow_ordered_array and is_sorted_unique then
                    return by_appid, fast_games
                end
                for i = 1, #fast_games do
                    local fg = fast_games[i]
                    local aid = fg.appid or ltostring(fg.appid_num)
                    fg.appid = aid
                    by_appid[aid] = fg
                end
                return by_appid, nil
            end
            -- Fallback: unescape outer envelope and parse normally
            local full_env = decode_http_envelope(res._raw_envelope)
            if full_env == nil then
                local dec, derr = json_decode(res._raw_envelope)
                if derr or ltype(dec) ~= "table" then
                    warnings[#warnings + 1] = "Steam Web API invalid envelope: " .. ltostring(derr)
                    return by_appid, nil
                end
                full_env = dec
            end
            raw_body = full_env.body
            body_no_bs = full_env._body_no_bs == true
        else
            raw_body = res.body
            body_no_bs = res._body_no_bs == true
        end
    end

    if type(raw_body) == "string" and raw_body ~= "" then
        local games, perr = parse_owned_games_json(raw_body, body_no_bs)
        if perr then
            warnings[#warnings + 1] = "GetOwnedGames parse failed: " .. perr
        else
            for i = 1, #games do
                by_appid[games[i].appid] = games[i]
            end
        end
    end

    return by_appid
end

local function fmt_int_str(n)
    if n >= -1000000000000 and n <= 1000000000000 then
        return ltostring(n)
    end
    return sformat("%.0f", n)
end

local function encode_game_proposal_json(merged, fp)
    local appid = merged.appid
    local preserve_local = merged.preserve_local_install_state == true
    local parts = {
        '{"actions":[{"action_type":"url","arguments":"","is_play_action":true,"name":"Play on Steam","ordinal":0,"path":"steam://run/',
        appid,
        '","working_dir":""}],"idempotency_key":"steam-library:game:',
        appid,
        ":",
        fp,
    }
    local n = 6
    if not preserve_local then
        n = n + 1; parts[n] = '","install_directory":'
        n = n + 1; parts[n] = json_escape_str(merged.install_directory or "")
        if merged.install_size ~= nil then
            n = n + 1; parts[n] = ',"install_size":'
            n = n + 1; parts[n] = fmt_int_str(merged.install_size)
        end
        n = n + 1; parts[n] = ',"is_installed":'
        n = n + 1; parts[n] = merged.is_installed and "true" or "false"
        if merged.last_updated ~= nil then
            n = n + 1; parts[n] = ',"last_updated":'
            n = n + 1; parts[n] = fmt_int_str(merged.last_updated)
        end
    else
        n = n + 1; parts[n] = '"'
    end
    if merged.last_activity_unix ~= nil then
        n = n + 1; parts[n] = ',"last_activity_unix":'
        n = n + 1; parts[n] = fmt_int_str(merged.last_activity_unix)
    end
    n = n + 1; parts[n] = ',"links":[{"name":"Steam Store","url":"https://store.steampowered.com/app/'
    n = n + 1; parts[n] = appid
    n = n + 1; parts[n] = '/"}],"name":'
    n = n + 1; parts[n] = json_escape_str(merged.name or ("Steam App " .. appid))
    if merged.playtime_baseline_s ~= nil then
        n = n + 1; parts[n] = ',"playtime_baseline_s":'
        n = n + 1; parts[n] = fmt_int_str(merged.playtime_baseline_s)
    end
    n = n + 1; parts[n] = ',"playtime_merge_policy":"baseline_only_preserve_native","plugin_id":"steam-library","preserve_local_install_state":'
    n = n + 1; parts[n] = preserve_local and "true" or "false"
    n = n + 1; parts[n] = ',"source":"steam","store_game_id":"'
    n = n + 1; parts[n] = appid
    n = n + 1; parts[n] = '"}'
    return tconcat(parts)
end

--- Fast flat string->string KV loader for persisted fingerprint buckets (`{"found":true,"value":{"appid":"hex",...}}`).
--- Falls back to full `load_kv_json` on any escape, non-string value, or unexpected shape.
local function load_kv_fingerprints(key)
    if ltype(host_call) ~= "function" then return {} end
    local ok, raw = pcall(host_call, "kv.get", '{"key":' .. json_escape_str(key) .. ',"plugin_id":"steam-library"}')
    if not ok or ltype(raw) ~= "string" or raw == "" or raw == '{"found":false}' then
        return {}
    end
    if not sfind(raw, "\\", 1, true) then
        local vs, ve = sfind(raw, '"value":{', 1, true)
        if vs and sfind(raw, '"found":true', 1, true) then
            local p = ve + 1
            local map = {}
            local b = sbyte(raw, p)
            if b == 125 then return map end
            local parsed_ok = true
            while true do
                if b ~= 34 then parsed_ok = false; break end
                local ke = sfind(raw, '"', p + 1, true)
                if not ke or sbyte(raw, ke + 1) ~= 58 or sbyte(raw, ke + 2) ~= 34 then
                    parsed_ok = false; break
                end
                local ve2 = sfind(raw, '"', ke + 3, true)
                if not ve2 then parsed_ok = false; break end
                map[ssub(raw, p + 1, ke - 1)] = ssub(raw, ke + 3, ve2 - 1)
                p = ve2 + 1
                b = sbyte(raw, p)
                if b == 44 then
                    p = p + 1
                    b = sbyte(raw, p)
                elseif b == 125 then
                    break
                else
                    parsed_ok = false; break
                end
            end
            if parsed_ok then return map end
        end
    end
    local decoded = json_decode(raw)
    if ltype(decoded) == "table" and decoded.found ~= false and ltype(decoded.value) == "table" then
        return decoded.value
    end
    return {}
end

local function encode_kv_fingerprints_json(fp_map, digest, kv_key)
    local key_name = kv_key or "sync_fingerprints"
    local keys = {}
    local kn = 0
    for k, _ in lpairs(fp_map) do
        kn = kn + 1
        keys[kn] = ltostring(k)
    end
    if kn > 1 then tsort(keys) end
    local val_parts = {}
    local vn = 0
    for i = 1, kn do
        local k = keys[i]
        local v = ltostring(fp_map[k])
        if i > 1 then vn = vn + 1; val_parts[vn] = "," end
        vn = vn + 1; val_parts[vn] = json_escape_str(k)
        vn = vn + 1; val_parts[vn] = ":"
        vn = vn + 1; val_parts[vn] = json_escape_str(v)
    end
    local val_body = tconcat(val_parts)
    local final_digest = digest or stable_hash_hex(val_body)
    return '{"idempotency_key":"steam-library:kv:' .. key_name .. ':' .. final_digest
        .. '","key":"' .. key_name .. '","plugin_id":"steam-library","value":{' .. val_body .. "}}"
end

local function hash_fingerprint_map(fp_map)
    local keys = {}
    for k, _ in pairs(fp_map) do
        keys[#keys + 1] = tostring(k)
    end
    table.sort(keys)
    local parts = {}
    for i = 1, #keys do
        local k = keys[i]
        parts[i] = k .. "=" .. tostring(fp_map[k])
    end
    return stable_hash_hex(table.concat(parts, ";"))
end

local function run_sync(params)
    STATE.cancelled = false
    local cfg = resolve_config(params)
    local warnings = json_array({})
    local errors = json_array({})

    report_progress("steam.sync", 0, 100, "running", "Starting Steam library sync")

    local local_games = {}
    local local_scan_clean = false
    if cfg.scan_local then
        local_games, local_scan_clean = collect_local_games(params, cfg, warnings)
    end

    local web_games = {}
    local ordered_web = nil
    local has_local = (next(local_games) ~= nil)
    if cfg.sync_web_api and not STATE.cancelled then
        report_progress("steam.sync", 30, 100, "running", "Fetching Steam Web API owned games")
        web_games, ordered_web = collect_web_games(params, cfg, warnings, not has_local)
    end

    -- Merge local + web records by numeric appid; when local_games is empty and web_games arrived
    -- as an already sorted unique array, skip double-hashing/sorting deferred pages entirely!
    local all_id_nums = nil
    local num_to_id = nil
    local total = 0
    if ordered_web ~= nil then
        total = #ordered_web
    else
        all_id_nums = {}
        num_to_id = {}
        local is_sorted = true
        local prev_id = -1
        for appid, _ in lpairs(local_games) do
            local id_num = ltonumber(appid)
            if id_num and not num_to_id[id_num] then
                num_to_id[id_num] = appid
                total = total + 1
                all_id_nums[total] = id_num
                if id_num < prev_id then is_sorted = false end
                prev_id = id_num
            end
        end
        for appid, rec in lpairs(web_games) do
            local id_num = rec.appid_num or ltonumber(appid)
            if id_num and not num_to_id[id_num] then
                num_to_id[id_num] = appid
                total = total + 1
                all_id_nums[total] = id_num
                if id_num < prev_id then is_sorted = false end
                prev_id = id_num
            end
        end
        if total > 1 and not is_sorted then tsort(all_id_nums) end
    end

    local proposed = 0
    local skipped_unchanged = 0
    local local_installed = 0
    local web_owned = 0

    -- Bounded proposal pagination so large high-density libraries (e.g. 200+ compact titles)
    -- stay well inside Blood's 500k per-RPC step limit and can resume cleanly via next_offset.
    local max_proposals = ltonumber(params.max_proposals)
    if not max_proposals or max_proposals < 1 then
        max_proposals = (total > 100) and 40 or 60
    else
        max_proposals = mfloor(max_proposals)
    end
    local start_offset = ltonumber(params.offset)
    if not start_offset or start_offset < 0 then
        start_offset = 0
    else
        start_offset = mfloor(start_offset)
    end
    local start_idx = start_offset + 1
    local has_more = false
    local next_offset = nil
    local deferred = 0

    -- O(1) bucketed fingerprints across paginated syncs so later pages (offset=120, 160, ...)
    -- never re-decode/re-hash/re-encode all earlier pages' fingerprints. Single-page syncs
    -- keep the canonical "sync_fingerprints" key for backward compatibility.
    local is_paginated = (start_offset > 0) or (total > max_proposals)
    local fp_kv_key = is_paginated
        and ("sync_fingerprints_p" .. ltostring(mfloor(start_offset / max_proposals)))
        or "sync_fingerprints"
    local prev_fp = load_kv_fingerprints(fp_kv_key)
    if ltype(prev_fp) ~= "table" then prev_fp = {} end
    local next_fp = {}
    if not is_paginated then
        for k, v in lpairs(prev_fp) do
            next_fp[k] = v
        end
    end

    for i = start_idx, total do
        if STATE.cancelled then
            report_progress("steam.sync", i - 1, total, "cancelled", "Steam sync cancelled")
            return {
                ok = false,
                cancelled = true,
                proposed = proposed,
                skipped_unchanged = skipped_unchanged,
                local_installed = local_installed,
                web_owned = web_owned,
                local_scan_clean = local_scan_clean,
                warnings = warnings,
                errors = errors,
            }
        end

        if (i - start_idx) >= max_proposals then
            has_more = true
            next_offset = i - 1
            deferred = total - (i - 1)
            break
        end

        local appid, loc, web
        if ordered_web ~= nil then
            web = ordered_web[i]
            appid = web.appid or ltostring(web.appid_num)
            web.appid = appid
            loc = nil
        else
            appid = num_to_id[all_id_nums[i]]
            loc = local_games[appid]
            web = web_games[appid]
        end
        if web and web._src then
            materialize_escaped_owned_game(web)
        end
        if loc and loc.is_installed then local_installed = local_installed + 1 end
        if web then web_owned = web_owned + 1 end

        -- Never clobber local installed state unless backed by a manifest or a clean full local scan.
        local preserve_local = (loc == nil) and (not local_scan_clean)
        local gname = (loc and loc.name) or (web and web.name) or ("Steam App " .. appid)
        local is_inst = (not preserve_local) and ((loc and loc.is_installed) == true) or nil
        local inst_dir = (not preserve_local) and ((loc and loc.install_directory) or "") or nil
        local inst_size = loc and loc.install_size or nil
        local last_upd = loc and loc.last_updated or nil
        local playtime = web and web.playtime_baseline_s or nil
        local last_act = web and web.last_activity_unix or nil
        local inst_tag = preserve_local and "preserve" or (is_inst and "1" or "0")

        local fp_raw = appid .. "|" .. gname .. "|" .. inst_tag .. "|" .. (inst_dir or "")
            .. "|" .. (inst_size and ltostring(inst_size) or "")
            .. "|" .. (playtime and ltostring(playtime) or "")
            .. "|" .. (last_upd and ltostring(last_upd) or "")
            .. "|" .. (last_act and ltostring(last_act) or "")
        local fp = stable_hash_hex(fp_raw)
        if not cfg.force and prev_fp[appid] == fp then
            skipped_unchanged = skipped_unchanged + 1
            if is_paginated then next_fp[appid] = fp end
        else
            local merged = {
                appid = appid,
                name = gname,
                preserve_local_install_state = preserve_local,
                is_installed = is_inst,
                install_directory = inst_dir,
                install_size = inst_size,
                last_updated = last_upd,
                playtime_baseline_s = playtime,
                last_activity_unix = last_act,
            }
            local pres, perr = broker_call_raw("games.propose", encode_game_proposal_json(merged, fp))
            local struct_err = (not perr and ltype(pres) == "table" and (pres.ok == false or pres.error ~= nil))
                and ltostring(pres.error or "games.propose rejected") or nil
            if perr or struct_err then
                errors[#errors + 1] = "games.propose failed for appid " .. appid .. ": " .. (perr or struct_err)
            else
                proposed = proposed + 1
                next_fp[appid] = fp
            end
        end

        if i == total or i % 50 == 0 then
            report_progress("steam.sync", i, total, "running", "Synced " .. ltostring(i) .. "/" .. ltostring(total) .. " Steam titles")
        end
    end

    if proposed > 0 then
        broker_call_raw("kv.set", encode_kv_fingerprints_json(next_fp, nil, fp_kv_key))
    end

    local summary = {
        ok = #errors == 0,
        cancelled = false,
        proposed = proposed,
        skipped_unchanged = skipped_unchanged,
        local_installed = local_installed,
        web_owned = web_owned,
        local_scan_clean = local_scan_clean,
        total_discovered = total,
        has_more = has_more,
        next_offset = next_offset,
        deferred = deferred,
        warnings = warnings,
        errors = errors,
    }
    STATE.last_sync_summary = summary
    report_progress("steam.sync", total - deferred, total, summary.ok and (has_more and "running" or "succeeded") or "failed",
        "Steam sync complete: " .. tostring(proposed) .. " updated, " .. tostring(skipped_unchanged) .. " unchanged"
            .. (has_more and (", " .. tostring(deferred) .. " deferred") or ""))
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

    local raw_body = params.appdetails_json
    if type(raw_body) ~= "string" then
        local url = "https://store.steampowered.com/api/appdetails?appids=" .. appid .. "&l=english"
        local res, herr = broker_call("http.request", {
            plugin_id = PLUGIN_ID,
            method = "GET",
            url = url,
        })
        if herr or ltype(res) ~= "table" then
            return json_encode({ ok = false, appid = appid, error = "storefront request failed: " .. ltostring(herr or "empty response") })
        end
        local code = ltonumber(res.status_code or res.status) or 200
        if code < 200 or code >= 300 then
            return json_encode({ ok = false, appid = appid, error = "storefront HTTP " .. ltostring(code) })
        end
        raw_body = res.body
    end

    local meta, perr = parse_store_appdetails_json(raw_body, appid)
    if perr then
        return json_encode({ ok = false, appid = appid, error = perr })
    end

    local imported_media = json_array({})
    local warnings = json_array({})
    local target_game = trim(tostring(params.game_id or params.external_id or ""))
    if params.import_media == true and target_game ~= "" then
        local candidates = {
            { role = "background", url = meta.background },
        }
        for i = 1, #candidates do
            local c = candidates[i]
            if type(c.url) == "string" and c.url ~= "" then
                if not is_allowed_media_https_url(c.url) then
                    warnings[#warnings + 1] = "rejected undeclared media URL for " .. c.role
                else
                    local mres, merr = broker_call("media.import", {
                        idempotency_key = "steam-library:media:" .. target_game .. ":" .. appid .. ":" .. c.role .. ":" .. stable_hash_hex(c.url),
                        plugin_id = PLUGIN_ID,
                        game_id = params.game_id,
                        external_id = params.external_id,
                        role = c.role,
                        source = "steam",
                        url = c.url,
                        replace_policy = "atomic_new_file",
                    })
                    local struct_err = (not merr and type(mres) == "table" and (mres.ok == false or mres.error ~= nil))
                        and tostring(mres.error or "media.import rejected") or nil
                    if merr or struct_err then
                        warnings[#warnings + 1] = "media.import(" .. c.role .. ") failed: " .. (merr or struct_err)
                    else
                        imported_media[#imported_media + 1] = c.role
                    end
                end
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
    local req_id = trim(ltostring(params.request_id or params.correlation_id or ""))
    if req_id ~= "" then
        return req_id, nil
    end
    local persisted = ltonumber(load_kv_json("launch_seq")) or 0
    local cur = STATE.launch_seq
    if persisted > cur then cur = persisted end
    local next_seq = mfloor(cur) + 1
    local sres, serr = save_kv_json("launch_seq", next_seq, "seq-" .. ltostring(next_seq))
    -- Require affirmative persistence acknowledgement; reject false, null, {}, nil, or any error.
    local ack_ok = (not serr)
        and (sres == true or (ltype(sres) == "table" and sres.ok == true and sres.error == nil))
    if not ack_ok then
        return nil, "launch_seq_persist_failed"
    end
    STATE.launch_seq = next_seq
    local ts = trim(ltostring(params.timestamp or params.nonce or ""))
    if ts ~= "" then
        return "seq-" .. ltostring(next_seq) .. ":" .. ts, nil
    end
    return "seq-" .. ltostring(next_seq), nil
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
        local lres, lerr = broker_call("launch.request", {
            idempotency_key = "steam-library:action:" .. action .. ":" .. appid .. ":" .. stable_hash_hex(req_token),
            plugin_id = PLUGIN_ID,
            action_type = "url",
            path = uri,
        })
        local struct_err = (not lerr and ltype(lres) == "table" and (lres.ok == false or lres.error ~= nil))
            and ltostring(lres.error or "launch.request rejected") or nil
        if lerr or struct_err then
            return json_encode({ ok = false, action = action, appid = appid, error = lerr or struct_err })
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
    if kind == "steam.sync" then
        return json_encode(run_sync(params))
    elseif kind == "steam.scan_local" then
        params.scan_local = true
        params.sync_web_api = false
        return json_encode(run_sync(params))
    elseif kind == "steam.metadata_refresh" then
        return metadata_resolve(params_json)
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
    return tostring(math.floor(bytes)) .. " B"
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
    decode_http_envelope = decode_http_envelope,
    parse_vdf = parse_vdf,
    parse_libraryfolders_vdf = parse_libraryfolders_vdf,
    parse_appmanifest_acf = parse_appmanifest_acf,
    parse_owned_games_json = parse_owned_games_json,
    parse_store_appdetails_json = parse_store_appdetails_json,
    build_game_proposal = build_game_proposal,
    is_allowed_media_https_url = is_allowed_media_https_url,
    stable_hash_hex = stable_hash_hex,
    resolve_steam_provenance = resolve_steam_provenance,
}
