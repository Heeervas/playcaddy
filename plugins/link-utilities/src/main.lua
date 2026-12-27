-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local null = {}
local ARRAY = {}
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
        local b = s:byte(pos)
        if b and b > 32 then return s:sub(pos, pos) end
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
            local result = c == '[' and setmetatable({}, ARRAY) or {}
            local close = c == '{' and '}' or ']'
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
                    local delimiter = peek()
                    if delimiter == close then break end
                    assert(delimiter == ',')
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
        if token:match('^[1-9]%d*$') or token == '0' then
            local integer = assert(tonumber(token))
            assert(integer < math.huge)
            return integer
        end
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

local ESC_MAP = {['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t'}
for i = 0, 31 do
    local c = string.char(i)
    ESC_MAP[c] = ESC_MAP[c] or string.format('\\u%04x', i)
end
ESC_MAP[string.char(127)] = '\\u007f'

local function is_list(v)
    return type(v) == 'table' and (#v > 0 or getmetatable(v) == ARRAY)
end

-- Object keys are fixed schema fields. Stable order also makes retries deterministic.
local function encode(v)
    if v == null or v == nil then return 'null' end
    if type(v) == 'boolean' then return tostring(v) end
    if type(v) == 'number' then return string.format(v % 1 == 0 and '%.0f' or '%.15g', v) end
    if type(v) == 'string' then return '"' .. v:gsub('["\\%c]', ESC_MAP) .. '"' end
    local out = {}
    if is_list(v) then
        for i, item in ipairs(v) do out[i] = encode(item) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    local keys = {}
    for key in pairs(v) do keys[#keys + 1] = key end
    table.sort(keys)
    for i, key in ipairs(keys) do out[i] = encode(key) .. ':' .. encode(v[key]) end
    return '{' .. table.concat(out, ',') .. '}'
end

-- Two rolling checksums, with products below Lua's exact integer limit.
local function digest(s)
    local a, b = 5381, 17
    for i = 1, #s, 4 do
        local x, y, z, w = s:byte(i, i + 3)
        local word = ((x * 256 + (y or 0)) * 256 + (z or 0)) * 256 + (w or 0)
        a = (a * 65537 + word) % 4294967291
        b = (b * 65599 + word) % 4294967279
    end
    return string.format('%08x%08x', a, b)
end

local function rpc(method, args, write)
    local params = encode(args)
    if write then
        local key = digest(method .. ':' .. params)
        params = '{"idempotency_key":"' .. key .. '",' .. params:sub(2)
    end
    local ok, raw = pcall(host_call, method, params)
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if not parsed or type(result) ~= 'table' or result == null or result.error or result.ok == false then return nil end
    if write and result.ok ~= true then return nil end
    return result
end

local function valid_id(id)
    return type(id) == 'number' and id > 0 and id <= 9007199254740991 and id % 1 == 0
end

local function failure(reason)
    return encode({ok = false, error = reason})
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end

local function game_id(p)
    if p.game ~= nil and type(p.game) ~= 'table' then return nil end
    local nested = p.game and p.game.id
    if nested and p.game_id and nested ~= p.game_id then return nil end
    local id = p.game_id or nested
    if valid_id(id) then return id end
end

local function lookup(id)
    local reply = rpc('games.query', {game_id = id, include_hidden = true, include_links = true,
        hide_secondary_duplicates = false})
    if reply and is_list(reply.games) then
        for _, game in ipairs(reply.games) do
            if type(game) == 'table' and game.id == id then return game end
        end
    end
end

local ACTION = 'link-utilities.normalize'

local services = {
    ['store.steampowered.com'] = 'Steam', ['steamcommunity.com'] = 'Steam',
    ['gog.com'] = 'GOG', ['pcgamingwiki.com'] = 'PCGamingWiki',
    ['howlongtobeat.com'] = 'HLTB', ['igdb.com'] = 'IGDB',
    ['wikipedia.org'] = 'Wikipedia', ['twitch.tv'] = 'Twitch',
    ['youtube.com'] = 'YouTube', ['youtu.be'] = 'YouTube',
    ['protondb.com'] = 'ProtonDB', ['steamdb.info'] = 'SteamDB'
}
local canonical = {['gog.com'] = true, ['pcgamingwiki.com'] = true, ['igdb.com'] = true,
    ['twitch.tv'] = true, ['youtube.com'] = true, ['protondb.com'] = true}

local function provider(host)
    if #host > 253 or not host:match('%.%a%a+$') or host:sub(1, 1) == '.' or host:find('..', 1, true) then return nil end
    for label in host:gmatch('[^.]+') do
        if #label > 63 or label:find('[^a-z0-9%-]') or label:match('^%-') or label:match('%-$') then return nil end
    end
    local bare = host:gsub('^www%.', '')
    if services[bare] then return (canonical[bare] and 'www.' or '') .. bare, services[bare] end
    if host:match('^[a-z%-]+%.wikipedia%.org$') then return host, 'Wikipedia' end
    return host
end

-- Accept mixed-case hex escapes without a Lua callback per byte.
local PERCENT_MAP = {}
local HEX = '0123456789abcdefABCDEF'
for i = 1, #HEX do
    for j = 1, #HEX do
        local pair = HEX:sub(i, i) .. HEX:sub(j, j)
        PERCENT_MAP[pair] = string.char(tonumber(pair, 16))
    end
end

local function clean(url)
    if type(url) ~= 'string' or #url > 2048 or url:find('[%s%c\\<>"`]') then return nil end
    if url:sub(1, 8):lower() ~= 'https://' then return nil end
    local authority, tail = url:sub(9):match('^([^/?#]+)(.*)$')
    if not authority then return nil end
    local host, name = provider(authority:lower():gsub(':443$', ''))
    if not host then return nil end
    -- Keep path escapes, meaningful arguments and fragments byte-for-byte.
    if tail:gsub('%%(%x%x)', PERCENT_MAP):find('[%c\\]') then return nil end
    local path, fragment = tail:match('^([^#]*)(.*)$')
    local start = path:find('?', 1, true)
    local keep = {}
    if start then
        for pair in path:sub(start + 1):gmatch('[^&]+') do
            local key = pair:match('^[^=]*'):gsub('%%(%x%x)', PERCENT_MAP):lower()
            if key ~= 'fbclid' and key ~= 'gclid' and key:sub(1, 4) ~= 'utm_' then
                keep[#keep + 1] = pair
            end
        end
        path = path:sub(1, start - 1)
    end
    if path == '/' then path = '' end
    local query = #keep > 0 and '?' .. table.concat(keep, '&') or ''
    return 'https://' .. host .. path .. query .. fragment, name or host
end

local function run(p)
    local id = game_id(p)
    if not id then return failure('invalid_game') end
    local links = p.links
    if links == nil then
        local game = p.game
        if not game or (game.links == nil and game.links_json == nil) then game = lookup(id) end
        links = game and game.links
        if links == nil and game and type(game.links_json) == 'string' then
            local ok, parsed = pcall(decode, game.links_json)
            if ok then links = parsed end
        end
    end
    if not is_list(links) or #links > 64 then return failure('invalid_links') end
    local out, seen, bytes = {}, {}, 0
    for _, item in ipairs(links) do
        local url = type(item) == 'table' and (item.url or item.Url) or item
        if type(url) == 'string' then bytes = bytes + #url end
        if bytes > 4096 then return failure('links_too_large') end
        local normalized, name = clean(url)
        if normalized and not seen[normalized] then
            seen[normalized] = true
            out[#out + 1] = {name = name, url = normalized}
        end
    end
    if #out == 0 then return failure('no_safe_links') end
    table.sort(out, function(a, b)
        if a.name == b.name then return a.url < b.url end
        return a.name < b.name
    end)
    if not rpc('games.propose', {game_id = id, links = out, mode = 'replace'}, true) then
        return failure('proposal_failed')
    end
    return encode({ok = true, proposed = #out, removed = #links - #out})
end

function library_sync() return 'null' end
function metadata_resolve() return 'null' end
function job_run(raw) return run(decode(raw)) end

function action_invoke(raw)
    local p = decode(raw)
    if (p.action or p.action_id or p.id) ~= ACTION then return failure('unknown_action') end
    return run(p)
end

function ui_resolve(raw)
    local p = decode(raw)
    local component, payload
    if p.slot == 'game.context_actions' then
        component = 'actions'
        payload = {actions = {{id = ACTION, label = 'Normalize & deduplicate links'}}}
    elseif p.slot == 'settings.link-utilities' then
        component = 'metadata-rows'
        payload = {rows = {{label = 'Link Utilities', value = 'HTTPS only · remove tracking · propose changes'}}}
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
