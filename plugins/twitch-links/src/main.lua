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
    local reply = rpc('games.query', {game_id = id, include_hidden = true, hide_secondary_duplicates = false})
    if reply and is_list(reply.games) then
        for _, game in ipairs(reply.games) do
            if type(game) == 'table' and game.id == id then return game end
        end
    end
end

local ACTION = 'twitch-links.add'

local DIRECTORY = 'https://www.twitch.tv/directory/category/'

local function valid_slug(s)
    return type(s) == 'string' and #s > 0 and #s <= 128 and not s:find('[^a-z0-9%-]')
        and not s:find('%-%-') and not s:match('^%-') and not s:match('%-$')
end

local function valid_title(title)
    return type(title) == 'string' and #title <= 256 and not title:find('%c') and title:find('%S')
end

local function slugify(title)
    if not valid_title(title) then return nil end
    local slug = title:lower():gsub("'", ''):gsub('’', ''):gsub('[^a-z0-9]+', '-')
    slug = slug:gsub('^%-', ''):gsub('%-$', '')
    if valid_slug(slug) then return slug end
end

local function categories(body)
    if is_list(body) then
        if #body > 1024 then return nil end
        local chars = {}
        for i, n in ipairs(body) do
            if type(n) ~= 'number' or n < 0 or n > 255 or n % 1 ~= 0 then return nil end
            chars[i] = string.char(n)
        end
        body = table.concat(chars)
    end
    if type(body) == 'string' then
        local ok, parsed = pcall(decode, body)
        if not ok then return nil end
        body = parsed
    end
    if type(body) == 'table' and is_list(body.data) then return body.data end
end

local PERCENT_MAP = {}
for i = 0, 255 do PERCENT_MAP[string.char(i)] = string.format('%%%02X', i) end

local function helix(title)
    local auth = rpc('auth.request', {provider = 'twitch', interactive = false})
    if not auth or auth.authenticated ~= true or type(auth.handle) ~= 'string' or #auth.handle > 256
        or not auth.handle:find('%S') then return nil, 'not_authenticated' end
    local query = title:gsub('[^a-zA-Z0-9_.~%-]', PERCENT_MAP)
    local reply = rpc('http.request', {url = 'https://api.twitch.tv/helix/games?name=' .. query,
        auth_handle = auth.handle, method = 'GET'})
    local status = reply and (reply.status_code or reply.status)
    if status == 401 then return nil, 'not_authenticated' end
    if status == 429 then return nil, 'rate_limited' end
    if type(status) == 'number' and status >= 500 then return nil, 'provider_error' end
    if status ~= 200 then return nil, 'lookup_failed' end
    local data = categories(reply.body)
    if not data or #data ~= 1 or type(data[1]) ~= 'table' or type(data[1].name) ~= 'string'
        or data[1].name:lower() ~= title:lower() then return nil, 'no_match' end
    -- Get Games normally supplies a name, not a directory slug.
    local slug = data[1].slug or slugify(data[1].name)
    if not valid_slug(slug) then return nil, 'invalid_slug' end
    return slug
end

local function run(p)
    local id = game_id(p)
    if not id then return failure('invalid_game') end
    if p.verify ~= nil and type(p.verify) ~= 'boolean' then return failure('invalid_verification') end
    local slug = p.slug
    if p.url ~= nil then
        if type(p.url) ~= 'string' or p.url:sub(1, #DIRECTORY) ~= DIRECTORY then return failure('invalid_url') end
        local candidate = p.url:sub(#DIRECTORY + 1)
        if not valid_slug(candidate) or (slug and candidate ~= slug) then return failure('invalid_url') end
        slug = candidate
    end
    if slug ~= nil and not valid_slug(slug) then return failure('invalid_slug') end
    local title = p.title
    if title == nil then title = p.name or (p.game and p.game.name) end
    if title == nil and (not slug or p.verify == true) then
        local game = lookup(id)
        title = game and game.name
    end
    if p.verify == true then
        if not valid_title(title) then return failure('invalid_title') end
        local verified, reason = helix(title)
        if not verified then return failure(reason) end
        if slug and verified ~= slug then return failure('category_mismatch') end
        slug = verified
    end
    slug = slug or slugify(title)
    if not valid_slug(slug) then return failure('invalid_title') end
    local url = DIRECTORY .. slug
    if not rpc('games.propose', {game_id = id, mode = 'merge', links = {{name = 'Twitch', url = url}}}, true) then
        return failure('proposal_failed')
    end
    return encode({ok = true, url = url, category_verified = p.verify == true})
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
        payload = {actions = {{id = ACTION, label = 'Add Twitch directory link'}}}
    elseif p.slot == 'settings.twitch-links' then
        component = 'metadata-rows'
        payload = {rows = {{label = 'Twitch Links', value = 'Offline by default · optional Helix verification'}}}
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
