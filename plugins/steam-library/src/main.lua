-- PlayCaddy First-Party Pilot Plugin: Steam Library (Protocol v1, Lua 5.1 sandbox)
-- Self-contained package: zero external libs, zero Core imports, zero modal dialogs.

local PLUGIN_ID = "steam-library"
local MAX_JSON_DEPTH = 32
local MAX_VDF_DEPTH = 32

-- Explicit array marker for deterministic JSON encoding of empty lists.
local ARRAY_MT = { __is_json_array = true }
local JSON_NULL = {}

local function json_array(t)
    t = t or {}
    return setmetatable(t, ARRAY_MT)
end

local function is_json_array(t)
    if type(t) ~= "table" then return false end
    local mt = getmetatable(t)
    if mt == ARRAY_MT then return true end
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

local function json_escape_str(s)
    return '"' .. string.gsub(s, '["\\%c]', ESCAPE_MAP) .. '"'
end

local function json_encode_val(v, depth)
    if depth > MAX_JSON_DEPTH then
        error("json encode depth exceeded")
    end
    if v == nil or v == JSON_NULL then
        return "null"
    end
    local tv = type(v)
    if tv == "boolean" then
        return v and "true" or "false"
    elseif tv == "number" then
        if v ~= v or v == math.huge or v == -math.huge then
            return "null"
        end
        if math.floor(v) == v and v >= -9007199254740992 and v <= 9007199254740992 then
            return string.format("%.0f", v)
        end
        return tostring(v)
    elseif tv == "string" then
        return json_escape_str(v)
    elseif tv == "table" then
        if is_json_array(v) then
            local parts = {}
            for i = 1, #v do
                parts[i] = json_encode_val(v[i], depth + 1)
            end
            return "[" .. table.concat(parts, ",") .. "]"
        else
            local keys = {}
            for k, _ in pairs(v) do
                if type(k) == "string" then
                    keys[#keys + 1] = k
                end
            end
            table.sort(keys)
            local parts = {}
            for i = 1, #keys do
                local k = keys[i]
                local val = v[k]
                if val ~= nil then
                    parts[#parts + 1] = json_escape_str(k) .. ":" .. json_encode_val(val, depth + 1)
                end
            end
            return "{" .. table.concat(parts, ",") .. "}"
        end
    end
    return "null"
end

local function json_encode(v)
    return json_encode_val(v, 0)
end

local function json_skip_ws(s, pos)
    local _, e = string.find(s, "^[ \t\r\n]+", pos)
    if e then return e + 1 end
    return pos
end

local function json_parse_string(s, pos)
    -- pos points at opening '"'
    local len = #s
    pos = pos + 1
    local out = {}
    while pos <= len do
        local sp = string.find(s, '["\\%c]', pos)
        if not sp then
            return nil, len + 1, "unterminated string"
        end
        if sp > pos then
            out[#out + 1] = string.sub(s, pos, sp - 1)
        end
        pos = sp
        local b = string.byte(s, pos)
        if b == 34 then -- '"'
            return table.concat(out), pos + 1, nil
        elseif b == 92 then -- '\'
            pos = pos + 1
            if pos > len then return nil, pos, "unterminated escape" end
            local esc = string.sub(s, pos, pos)
            if esc == '"' or esc == "\\" or esc == "/" then
                out[#out + 1] = esc
                pos = pos + 1
            elseif esc == "b" then
                out[#out + 1] = "\b"; pos = pos + 1
            elseif esc == "f" then
                out[#out + 1] = "\f"; pos = pos + 1
            elseif esc == "n" then
                out[#out + 1] = "\n"; pos = pos + 1
            elseif esc == "r" then
                out[#out + 1] = "\r"; pos = pos + 1
            elseif esc == "t" then
                out[#out + 1] = "\t"; pos = pos + 1
            elseif esc == "u" then
                local hex = string.sub(s, pos + 1, pos + 4)
                if #hex < 4 or not string.match(hex, "^%x%x%x%x$") then
                    return nil, pos, "invalid unicode escape"
                end
                local cp = tonumber(hex, 16)
                pos = pos + 5
                -- Handle UTF-16 surrogate pairs
                if cp >= 0xD800 and cp <= 0xDBFF and string.sub(s, pos, pos + 1) == "\\u" then
                    local hex2 = string.sub(s, pos + 2, pos + 5)
                    if #hex2 == 4 and string.match(hex2, "^%x%x%x%x$") then
                        local low = tonumber(hex2, 16)
                        if low >= 0xDC00 and low <= 0xDFFF then
                            cp = 0x10000 + (cp - 0xD800) * 1024 + (low - 0xDC00)
                            pos = pos + 6
                        end
                    end
                end
                out[#out + 1] = codepoint_to_utf8(cp)
            else
                return nil, pos, "invalid escape char"
            end
        elseif b < 32 then
            return nil, pos, "unescaped control char"
        else
            -- 0x7F (DEL) is permitted inside JSON strings
            out[#out + 1] = string.sub(s, pos, pos)
            pos = pos + 1
        end
    end
    return nil, pos, "unterminated string"
end

local json_parse_value

local function json_parse_array(s, pos, depth)
    local arr = json_array({})
    pos = json_skip_ws(s, pos + 1)
    if string.byte(s, pos) == 93 then -- ']'
        return arr, pos + 1, nil
    end
    while true do
        local val, next_pos, err = json_parse_value(s, pos, depth + 1)
        if err then return nil, next_pos, err end
        arr[#arr + 1] = val
        pos = json_skip_ws(s, next_pos)
        local b = string.byte(s, pos)
        if b == 93 then -- ']'
            return arr, pos + 1, nil
        elseif b == 44 then -- ','
            pos = json_skip_ws(s, pos + 1)
        else
            return nil, pos, "expected ',' or ']' in array"
        end
    end
end

local function json_parse_object(s, pos, depth)
    local obj = {}
    pos = json_skip_ws(s, pos + 1)
    if string.byte(s, pos) == 125 then -- '}'
        return obj, pos + 1, nil
    end
    while true do
        if string.byte(s, pos) ~= 34 then
            return nil, pos, "expected string key in object"
        end
        local key, next_pos, err = json_parse_string(s, pos)
        if err then return nil, next_pos, err end
        pos = json_skip_ws(s, next_pos)
        if string.byte(s, pos) ~= 58 then -- ':'
            return nil, pos, "expected ':' after key"
        end
        pos = json_skip_ws(s, pos + 1)
        local val, vpos, verr = json_parse_value(s, pos, depth + 1)
        if verr then return nil, vpos, verr end
        if val ~= JSON_NULL then
            obj[key] = val
        end
        pos = json_skip_ws(s, vpos)
        local b = string.byte(s, pos)
        if b == 125 then -- '}'
            return obj, pos + 1, nil
        elseif b == 44 then -- ','
            pos = json_skip_ws(s, pos + 1)
        else
            return nil, pos, "expected ',' or '}' in object"
        end
    end
end

json_parse_value = function(s, pos, depth)
    if depth > MAX_JSON_DEPTH then
        return nil, pos, "json nesting too deep"
    end
    pos = json_skip_ws(s, pos)
    if pos > #s then
        return nil, pos, "unexpected end of json"
    end
    local b = string.byte(s, pos)
    if b == 123 then -- '{'
        return json_parse_object(s, pos, depth)
    elseif b == 91 then -- '['
        return json_parse_array(s, pos, depth)
    elseif b == 34 then -- '"'
        return json_parse_string(s, pos)
    elseif b == 116 and string.sub(s, pos, pos + 3) == "true" then
        return true, pos + 4, nil
    elseif b == 102 and string.sub(s, pos, pos + 4) == "false" then
        return false, pos + 5, nil
    elseif b == 110 and string.sub(s, pos, pos + 3) == "null" then
        return JSON_NULL, pos + 4, nil
    elseif b == 45 or (b >= 48 and b <= 57) then
        local start_pos = pos
        if b == 45 then pos = pos + 1 end
        local _, d_end = string.find(s, "^%d+", pos)
        if not d_end then return nil, start_pos, "invalid number" end
        pos = d_end + 1
        if string.byte(s, pos) == 46 then -- '.'
            local _, f_end = string.find(s, "^%d+", pos + 1)
            if not f_end then return nil, start_pos, "invalid fraction" end
            pos = f_end + 1
        end
        local eb = string.byte(s, pos)
        if eb == 69 or eb == 101 then -- 'E' or 'e'
            pos = pos + 1
            local sb = string.byte(s, pos)
            if sb == 43 or sb == 45 then pos = pos + 1 end
            local _, e_end = string.find(s, "^%d+", pos)
            if not e_end then return nil, start_pos, "invalid exponent" end
            pos = e_end + 1
        end
        local num_str = string.sub(s, start_pos, pos - 1)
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
    local val, pos, err = json_parse_value(s, 1, 0)
    if err then return nil, err end
    pos = json_skip_ws(s, pos)
    if pos <= #s then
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
    local _, s1 = string.find(s, "^%s*")
    if s1 >= len then return "" end
    local s2 = string.find(s, "%s*$")
    return string.sub(s, s1 + 1, s2 - 1)
end

local function is_digits(s)
    return type(s) == "string" and #s > 0 and string.match(s, "^%d+$") ~= nil
end

local function is_valid_api_key(s)
    return type(s) == "string" and #s >= 16 and #s <= 128 and string.match(s, "^[%x%w_%-]+$") ~= nil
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

local function broker_call(method, params_tbl)
    if type(host_call) ~= "function" then
        return nil, "HOST_CALL_UNAVAILABLE"
    end
    local encoded = json_encode(params_tbl or {})
    local ok, raw = pcall(host_call, method, encoded)
    if not ok then
        return nil, tostring(raw)
    end
    if raw == nil or raw == "" or raw == "null" then
        return {}, nil
    end
    local decoded, err = json_decode(raw)
    if err then
        return nil, "invalid broker response: " .. err
    end
    return decoded or {}, nil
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
    -- Skip whitespace and // comments
    while pos <= len do
        local _, ws_end = string.find(text, "^[ \t\r\n]+", pos)
        if ws_end then
            pos = ws_end + 1
        end
        if pos <= len and string.sub(text, pos, pos + 1) == "//" then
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
        -- Unquoted token (terminated by whitespace, braces, quote, or //)
        local stop = string.find(text, '[ \t\r\n{}"]', pos)
        local cmt = string.find(text, "//", pos, true)
        local end_pos = len + 1
        if stop and stop < end_pos then end_pos = stop end
        if cmt and cmt < end_pos then end_pos = cmt end
        return "string", string.sub(text, pos, end_pos - 1), end_pos, nil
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

local function parse_owned_games_json(raw_json)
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
    for i = 1, #list do
        local g = list[i]
        if type(g) == "table" and g.appid ~= nil then
            local appid = tostring(math.floor(tonumber(g.appid) or -1))
            if is_digits(appid) then
                local mins = tonumber(g.playtime_forever) or 0
                if mins < 0 then mins = 0 end
                local last_played = tonumber(g.rtime_last_played)
                if last_played and last_played <= 0 then last_played = nil end
                local name = trim(tostring(g.name or ""))
                out[#out + 1] = {
                    appid = appid,
                    name = name ~= "" and name or ("Steam App " .. appid),
                    playtime_baseline_s = math.floor(mins * 60),
                    last_activity_unix = last_played and math.floor(last_played) or nil,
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
    return table.concat({
        item.appid or "",
        item.name or "",
        item.is_installed and "1" or "0",
        item.install_directory or "",
        tostring(item.install_size or ""),
        tostring(item.playtime_baseline_s or ""),
        tostring(item.last_updated or ""),
        tostring(item.last_activity_unix or ""),
    }, "|")
end

local function build_game_proposal(merged)
    local appid = merged.appid
    local fp = compute_fingerprint(merged)
    local proposal = {
        idempotency_key = "steam-library:game:" .. appid .. ":" .. fp,
        plugin_id = PLUGIN_ID,
        source = "steam",
        store_game_id = appid,
        name = merged.name or ("Steam App " .. appid),
        is_installed = merged.is_installed == true,
        install_directory = merged.install_directory or "",
        install_size = merged.install_size,
        last_updated = merged.last_updated,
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
        if err then
            warnings[#warnings + 1] = "libraryfolders.vdf read failed: " .. err
        elseif type(res) == "table" and type(res.content) == "string" then
            vdf_text = res.content
        end
    end

    if type(vdf_text) == "string" and vdf_text ~= "" then
        local parsed_folders, perr = parse_libraryfolders_vdf(vdf_text)
        if perr then
            warnings[#warnings + 1] = "libraryfolders.vdf parse failed: " .. perr
        else
            folders = parsed_folders
        end
    elseif cfg.steam_root ~= "" then
        folders = { { index = "0", path = cfg.steam_root, label = "Default", apps = {} } }
    end

    -- Inline appmanifests table (array of { library_path, content }) supported for deterministic sync
    if type(params.appmanifests) == "table" then
        for i = 1, #params.appmanifests do
            local item = params.appmanifests[i]
            if type(item) == "table" and type(item.content) == "string" then
                local parsed, perr = parse_appmanifest_acf(item.content, item.library_path or cfg.steam_root)
                if perr then
                    warnings[#warnings + 1] = "appmanifest parse failed: " .. perr
                else
                    by_appid[parsed.appid] = parsed
                end
            end
        end
    end

    for i = 1, #folders do
        if STATE.cancelled then break end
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
            if not derr and type(dir_res) == "table" and type(dir_res.entries) == "table" then
                for j = 1, #dir_res.entries do
                    local fname = tostring(dir_res.entries[j])
                    local matched_id = string.match(fname, "^appmanifest_(%d+)%.acf$")
                    if matched_id and not seen[matched_id] then
                        seen[matched_id] = true
                        appids_to_read[#appids_to_read + 1] = matched_id
                    end
                end
                table.sort(appids_to_read, function(a, b) return tonumber(a) < tonumber(b) end)
            end
        end

        for j = 1, #appids_to_read do
            if STATE.cancelled then break end
            local appid = appids_to_read[j]
            if by_appid[appid] == nil then
                local acf_path = join_path(steamapps_dir, "appmanifest_" .. appid .. ".acf")
                local res, rerr = broker_call("fs.read", {
                    plugin_id = PLUGIN_ID,
                    scope = "steam",
                    op = "read_file",
                    path = acf_path,
                })
                if rerr then
                    warnings[#warnings + 1] = "appmanifest_" .. appid .. ".acf read failed: " .. rerr
                elseif type(res) == "table" and type(res.content) == "string" then
                    local parsed, perr = parse_appmanifest_acf(res.content, folder.path)
                    if perr then
                        warnings[#warnings + 1] = "appmanifest_" .. appid .. ".acf parse failed: " .. perr
                    else
                        by_appid[parsed.appid] = parsed
                    end
                end
            end
        end
    end

    return by_appid
end

local function collect_web_games(params, cfg, warnings)
    local by_appid = {}
    local raw_body = params.owned_games_json

    if type(raw_body) ~= "string" then
        if not is_valid_api_key(cfg.api_key) or not is_digits(cfg.steam_id) then
            if cfg.sync_web_api and (cfg.api_key ~= "" or cfg.steam_id ~= "") then
                warnings[#warnings + 1] = "invalid steam_id or api_key format; skipping Web API sync"
            end
            return by_appid
        end
        local free_flag = cfg.include_free_games and "1" or "0"
        local url = "https://api.steampowered.com/IPlayerService/GetOwnedGames/v1/?"
            .. "key=" .. cfg.api_key
            .. "&steamid=" .. cfg.steam_id
            .. "&include_appinfo=1"
            .. "&include_played_free_games=" .. free_flag
            .. "&format=json"
        local res, err = broker_call("http.request", {
            plugin_id = PLUGIN_ID,
            method = "GET",
            url = url,
        })
        if err then
            warnings[#warnings + 1] = "Steam Web API request failed: " .. err
            return by_appid
        end
        local status_code = tonumber(res.status_code) or 200
        if status_code < 200 or status_code >= 300 then
            warnings[#warnings + 1] = "Steam Web API returned HTTP " .. tostring(status_code)
            return by_appid
        end
        raw_body = res.body
    end

    if type(raw_body) == "string" and raw_body ~= "" then
        local games, perr = parse_owned_games_json(raw_body)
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

local function run_sync(params)
    STATE.cancelled = false
    local cfg = resolve_config(params)
    local warnings = json_array({})
    local errors = json_array({})

    report_progress("steam.sync", 0, 100, "running", "Starting Steam library sync")

    local local_games = {}
    if cfg.scan_local then
        local_games = collect_local_games(params, cfg, warnings)
    end

    local web_games = {}
    if cfg.sync_web_api and not STATE.cancelled then
        report_progress("steam.sync", 30, 100, "running", "Fetching Steam Web API owned games")
        web_games = collect_web_games(params, cfg, warnings)
    end

    -- Merge local + web records by numeric appid
    local all_ids = {}
    local seen = {}
    for appid, _ in pairs(local_games) do
        seen[appid] = true
        all_ids[#all_ids + 1] = appid
    end
    for appid, _ in pairs(web_games) do
        if not seen[appid] then
            seen[appid] = true
            all_ids[#all_ids + 1] = appid
        end
    end
    table.sort(all_ids, function(a, b) return tonumber(a) < tonumber(b) end)

    local prev_fp = load_kv_json("sync_fingerprints")
    if type(prev_fp) ~= "table" then prev_fp = {} end
    local next_fp = {}
    for k, v in pairs(prev_fp) do
        next_fp[k] = v
    end

    local proposed = 0
    local skipped_unchanged = 0
    local local_installed = 0
    local web_owned = 0
    local total = #all_ids

    for i = 1, total do
        if STATE.cancelled then
            report_progress("steam.sync", i - 1, total, "cancelled", "Steam sync cancelled")
            return {
                ok = false,
                cancelled = true,
                proposed = proposed,
                skipped_unchanged = skipped_unchanged,
                local_installed = local_installed,
                web_owned = web_owned,
                warnings = warnings,
                errors = errors,
            }
        end

        local appid = all_ids[i]
        local loc = local_games[appid]
        local web = web_games[appid]
        if loc and loc.is_installed then local_installed = local_installed + 1 end
        if web then web_owned = web_owned + 1 end

        local merged = {
            appid = appid,
            name = (loc and loc.name) or (web and web.name) or ("Steam App " .. appid),
            is_installed = (loc and loc.is_installed) == true,
            install_directory = (loc and loc.install_directory) or "",
            install_size = loc and loc.install_size or nil,
            last_updated = loc and loc.last_updated or nil,
            playtime_baseline_s = web and web.playtime_baseline_s or nil,
            last_activity_unix = web and web.last_activity_unix or nil,
        }

        local proposal, fp = build_game_proposal(merged)
        if not cfg.force and prev_fp[appid] == fp then
            skipped_unchanged = skipped_unchanged + 1
        else
            local _, perr = broker_call("games.propose", proposal)
            if perr then
                errors[#errors + 1] = "games.propose failed for appid " .. appid .. ": " .. perr
            else
                proposed = proposed + 1
                next_fp[appid] = fp
            end
        end

        if i == total or i % 25 == 0 then
            report_progress("steam.sync", i, total, "running", "Synced " .. tostring(i) .. "/" .. tostring(total) .. " Steam titles")
        end
    end

    if proposed > 0 then
        save_kv_json("sync_fingerprints", next_fp, tostring(proposed) .. ":" .. tostring(total))
    end

    local summary = {
        ok = #errors == 0,
        cancelled = false,
        proposed = proposed,
        skipped_unchanged = skipped_unchanged,
        local_installed = local_installed,
        web_owned = web_owned,
        total_discovered = total,
        warnings = warnings,
        errors = errors,
    }
    STATE.last_sync_summary = summary
    report_progress("steam.sync", total, total, summary.ok and "succeeded" or "failed",
        "Steam sync complete: " .. tostring(proposed) .. " updated, " .. tostring(skipped_unchanged) .. " unchanged")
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
        if herr then
            return json_encode({ ok = false, appid = appid, error = "storefront request failed: " .. herr })
        end
        local code = tonumber(res.status_code) or 200
        if code < 200 or code >= 300 then
            return json_encode({ ok = false, appid = appid, error = "storefront HTTP " .. tostring(code) })
        end
        raw_body = res.body
    end

    local meta, perr = parse_store_appdetails_json(raw_body, appid)
    if perr then
        return json_encode({ ok = false, appid = appid, error = perr })
    end

    local imported_media = json_array({})
    if params.import_media == true and params.game_id ~= nil then
        local candidates = {
            { role = "background", url = meta.background },
        }
        for i = 1, #candidates do
            local c = candidates[i]
            if type(c.url) == "string" and string.sub(c.url, 1, 8) == "https://" then
                local _, merr = broker_call("media.import", {
                    idempotency_key = "steam-library:media:" .. appid .. ":" .. c.role,
                    plugin_id = PLUGIN_ID,
                    game_id = params.game_id,
                    role = c.role,
                    source = "steam",
                    url = c.url,
                    replace_policy = "atomic_new_file",
                })
                if not merr then
                    imported_media[#imported_media + 1] = c.role
                end
            end
        end
    end

    return json_encode({
        ok = true,
        appid = appid,
        metadata = meta,
        imported_media = imported_media,
    })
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
        local _, lerr = broker_call("launch.request", {
            idempotency_key = "steam-library:action:" .. action .. ":" .. appid,
            plugin_id = PLUGIN_ID,
            action_type = "url",
            path = uri,
        })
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

function ui_resolve(params_json)
    local params, err = json_decode(params_json or "{}")
    if err or type(params) ~= "table" then
        return json_encode({ ok = false, error = "invalid params: " .. tostring(err) })
    end
    local slot = tostring(params.slot or "")
    local game = type(params.game) == "table" and params.game or params
    local appid = trim(tostring(game.store_game_id or game.appid or ""))
    local is_steam = (tostring(game.primary_source or game.source or "") == "steam") or is_digits(appid)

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
    parse_owned_games_json = parse_owned_games_json,
    parse_store_appdetails_json = parse_store_appdetails_json,
    build_game_proposal = build_game_proposal,
}
