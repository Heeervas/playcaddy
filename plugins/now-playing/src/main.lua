-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local null = {}
local escapes = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

local function utf8(n)
    local function tail(x) return 128 + math.floor(x) % 64 end
    if n < 128 then return string.char(n) end
    if n < 2048 then return string.char(192 + math.floor(n / 64), tail(n)) end
    if n < 65536 then return string.char(224 + math.floor(n / 4096), tail(n / 64), tail(n)) end
    return string.char(240 + math.floor(n / 262144), tail(n / 4096), tail(n / 64), tail(n))
end

local function decode(s)
    assert(type(s) == 'string' and #s <= 65536)
    local pos = 1
    local function peek()
        pos = s:find('[^ \r\n\t]', pos) or #s + 1
        return s:sub(pos, pos)
    end
    local function hex()
        local h = s:match('^%x%x%x%x', pos)
        pos = pos + 4
        return tonumber(assert(h), 16)
    end
    local function quoted()
        local parts = {}
        pos = pos + 1
        while true do
            local stop = assert(s:find('["\\%c]', pos))
            parts[#parts + 1] = s:sub(pos, stop - 1)
            pos = stop + 1
            local c = s:sub(stop, stop)
            if c == '"' then return table.concat(parts) end
            assert(c == '\\')
            local esc = s:sub(pos, pos)
            pos = pos + 1
            if esc == 'u' then
                local n = hex()
                if n >= 55296 and n <= 56319 then
                    assert(s:sub(pos, pos + 1) == '\\u')
                    pos = pos + 2
                    local low = hex()
                    assert(low >= 56320 and low <= 57343)
                    n = 65536 + (n - 55296) * 1024 + low - 56320
                end
                assert(n < 55296 or n > 57343)
                parts[#parts + 1] = utf8(n)
            else
                parts[#parts + 1] = assert(escapes[esc])
            end
        end
    end
    local function value(depth)
        assert(depth <= 16)
        local c = peek()
        if c == '"' then return quoted() end
        if c == '{' or c == '[' then
            local result, close = {}, c == '{' and '}' or ']'
            pos = pos + 1
            if peek() ~= close then
                local seen = c == '{' and {}
                while true do
                    if seen then
                        assert(peek() == '"')
                        local key = quoted()
                        assert(not seen[key] and peek() == ':')
                        seen[key] = true
                        pos = pos + 1
                        local v = value(depth + 1)
                        if v ~= null then result[key] = v end
                    else
                        -- Keep null array slots so ipairs reaches later elements.
                        result[#result + 1] = value(depth + 1)
                    end
                    if peek() == close then break end
                    assert(peek() == ',')
                    pos = pos + 1
                end
            end
            pos = pos + 1
            return result
        end
        local token = assert(s:match('^[%w%.%+%-]+', pos))
        pos = pos + #token
        if token == 'null' then return null end
        if token == 'true' then return true end
        if token == 'false' then return false end
        local mantissa = token:gsub('[eE][+-]?%d+$', '')
        assert(not mantissa:match('^%-?0%d'))
        assert(mantissa:match('^%-?%d+$') or mantissa:match('^%-?%d+%.%d+$'))
        local number = assert(tonumber(token))
        assert(math.abs(number) < math.huge)
        return number
    end
    local result = value(0)
    assert(peek() == '')
    return result
end

local ESC_MAP = { ['"'] = '\\"', ['\\'] = '\\\\' }
for n = 0, 31 do ESC_MAP[string.char(n)] = string.format('\\u%04x', n) end
ESC_MAP[string.char(127)] = '\\u007f'
local empty_list = {}

local function encode(v)
    if v == null or v == nil then return 'null' end
    if type(v) == 'number' then return string.format('%.0f', v) end
    if type(v) == 'boolean' then return tostring(v) end
    if type(v) == 'string' then
        return '"' .. v:gsub('["\\%c]', ESC_MAP) .. '"'
    end
    if v == empty_list then return '[]' end
    local out = {}
    if #v > 0 then
        for i, item in ipairs(v) do out[i] = encode(item) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    for k, item in pairs(v) do out[#out + 1] = encode(k) .. ':' .. encode(item) end
    return '{' .. table.concat(out, ',') .. '}'
end

local function rpc(method, args)
    local ok, raw = pcall(host_call, method, encode(args))
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if not parsed or result == false then return nil end
    if type(result) == 'table' and (result.error or result.ok == false) then return nil end
    return result
end

local function valid_id(id)
    return type(id) == 'number' and id > 0 and id <= 9007199254740991 and id % 1 == 0
end

local function failure(reason)
    return encode({ok = false, error = reason})
end

local privacy = true
local LIMIT = 8

-- Two bounded rolling accumulators; keys never contain raw titles or session IDs.
local function digest(text)
    local a, b = 5381, 17
    for i = 1, #text do
        local c = text:byte(i)
        a = (a * 131 + c) % 2147483647
        b = (b * 257 + c) % 2147483629
    end
    return string.format('%08x%08x', a, b)
end

local function sensitive(row)
    for _, key in ipairs({'hidden', 'is_hidden', 'nsfw', 'is_nsfw'}) do
        if row[key] ~= nil and row[key] ~= false and row[key] ~= 0 then return true end
    end
    local tags = row.tags or {}
    if type(tags) ~= 'table' then return true end
    for _, tag in ipairs(tags) do
        if type(tag) == 'table' then tag = tag.name end
        if type(tag) == 'string' and tag:lower():find('nsfw', 1, true) then return true end
    end
    return false
end

local function title_for(name)
    if type(name) ~= 'string' or #name > 256 then return nil end
    local clean = name:gsub('<[^<>]*>', ''):gsub('[<>%c]', ' ')
    if clean:find(':', 1, true) then
        clean = clean:gsub('[Jj][Aa][Vv][Aa][Ss][Cc][Rr][Ii][Pp][Tt]:', ' ')
        clean = clean:gsub('[Vv][Bb][Ss][Cc][Rr][Ii][Pp][Tt]:', ' ')
        clean = clean:gsub('[Dd][Aa][Tt][Aa]:[Tt][Ee][Xx][Tt]/[Hh][Tt][Mm][Ll]', ' ')
    end
    clean = clean:gsub(' +', ' '):gsub('^ ', ''):gsub(' $', '')
    if clean ~= '' then return clean end
end

local function recent(previous, id, title, remove)
    local rows = {}
    if title then rows[1] = {game_id = id, title = title} end
    for _, item in ipairs(previous) do
        if #rows == LIMIT then break end
        if type(item) == 'table' and valid_id(item.game_id) and not sensitive(item)
            and not (remove and item.game_id == id) then
            local name = title_for(item.title)
            if name then rows[#rows + 1] = {game_id = item.game_id, title = name} end
        end
    end
    if #rows == 0 then return empty_list end
    return rows
end

local function publish(path, content, key)
    return rpc('fs.write', {scope = 'now-playing', path = path, content = content,
        atomic = true, idempotency_key = 'now-playing:' .. path .. ':' .. key})
end

local function update(raw)
    local p = decode(raw)
    local start = p.event == 'game.started'
    if not start and p.event ~= 'game.session_ended' then return 'null' end
    local game = p.game or {}
    if type(game) ~= 'table' then return failure('invalid_game') end
    local id = p.game_id or game.id
    if not valid_id(id) or (game.id ~= nil and game.id ~= id) then return failure('invalid_game') end
    local session = p.session_id
    if session ~= nil and not valid_id(session) and
        (type(session) ~= 'string' or #session > 128) then return failure('invalid_session') end
    local token = session and digest(encode(session))
    local private = sensitive(p) or sensitive(game)
    local title
    if start and not (privacy and private) then
        title = title_for(game.name or p.title or p.name)
        if not title then return failure('invalid_title') end
    end

    local reply = rpc('kv.get', {key = 'recent'})
    if type(reply) ~= 'table' then return failure('read_failed') end
    local before = reply.value or {}
    if type(before) ~= 'table' or type(before.recent or {}) ~= 'table' then return failure('invalid_cache') end
    local active_hash = digest(encode(id))
    if not start then
        -- Older public projections have only the raw active ID.
        if before.active and before.active ~= id then return 'null' end
        if before.active_hash and before.active_hash ~= active_hash then return 'null' end
        if before.session and token and before.session ~= token then return 'null' end
    end

    local rev = before.revision or 0
    if rev ~= 0 and not valid_id(rev) then return failure('invalid_cache') end
    local status = {playing = false}
    if title then status = {playing = true, game_id = id, title = title} end
    local state = {revision = rev + 1}
    if title then
        if not private then state.active = id end
        state.active_hash = active_hash
        state.session = token
    end
    state.recent = recent(before.recent or {}, id, not private and title, start or private)
    local key = digest(encode(rev) .. ':' .. p.event .. ':' .. encode(id) .. ':' .. (token or '') .. ':' .. (title or ''))
    local json_ok = publish('status.json', encode(status), key)
    local text_ok = publish('status.txt', title or '', key)
    if not json_ok or not text_ok then return failure('projection_failed') end
    if not rpc('kv.set', {key = 'recent', value = state, idempotency_key = 'now-playing:recent:' .. key}) then
        return failure('cache_failed')
    end
    return encode({ok = true, playing = status.playing})
end

function initialize(raw)
    local p = decode(raw or '{}')
    local settings = p.settings == nil and p or p.settings
    assert(type(settings) == 'table')
    privacy = settings.privacy_mode ~= false
    return '{"protocol":1}'
end
function shutdown() return '{"ok":true}' end
function metadata_resolve() return 'null' end
function action_invoke() return failure('unknown_action') end
function library_sync(raw) return update(raw) end
function job_run(raw) return update(raw) end
function ui_resolve(raw)
    if decode(raw).slot ~= 'settings.now-playing' then return 'null' end
    return encode({slot = 'settings.now-playing', component = 'metadata-rows', payload = {rows = {
        {label = 'Hide hidden and NSFW games', value = privacy and 'On' or 'Off'},
        {label = 'Local overlay', value = 'status.json + status.txt'}}}})
end
