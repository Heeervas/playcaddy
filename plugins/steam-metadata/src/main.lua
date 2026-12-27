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
    local sub, find = string.sub, string.find
    local function peek()
        local c = sub(s, pos, pos)
        if c > ' ' then return c end
        pos = find(s, '[^ \r\n\t]', pos) or #s + 1
        return sub(s, pos, pos)
    end
    local function hex()
        local h = s:match('^%x%x%x%x', pos)
        pos = pos + 4
        return tonumber(assert(h), 16)
    end
    local function quoted()
        local parts
        pos = pos + 1
        while true do
            -- Consume an entire run per escape, including its delimiter.
            local _, last, part, c = find(s, '^([^"\\%c]*)(.)', pos)
            pos = last + 1
            if c == '"' and not parts then return part end
            parts = parts or {}
            parts[#parts + 1] = part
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
        assert(#token <= 64)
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

local ESC_MAP = {[string.char(127)] = '\\u007f'}
for byte = 0, 31 do
    ESC_MAP[string.char(byte)] = string.format('\\u%04x', byte)
end
for code, char in pairs(escapes) do
    if code ~= '/' then ESC_MAP[char] = '\\' .. code end
end

local function quote(v)
    if #v <= 256 then return '"' .. v:gsub('["\\%c]', ESC_MAP) .. '"' end
    -- In Blood, retrying a pattern at every byte costs more than skipping plain runs.
    local parts = {}
    for run, escaped in v:gmatch('([^"\\%c]*)(["\\%c]*)') do
        parts[#parts + 1] = run
        parts[#parts + 1] = escaped:gsub('["\\%c]', ESC_MAP)
    end
    return '"' .. table.concat(parts) .. '"'
end

-- Only encode locally built objects, nonempty lists, strings, booleans and finite numbers.
local function encode(v)
    if v == null or v == nil then return 'null' end
    if type(v) == 'number' then return string.format('%.17g', v) end
    if type(v) == 'boolean' then return tostring(v) end
    if type(v) == 'string' then return quote(v) end
    local out = {}
    if #v > 0 then
        for i, item in ipairs(v) do out[i] = encode(item) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    for k, item in pairs(v) do out[#out + 1] = encode(k) .. ':' .. encode(item) end
    table.sort(out)
    return '{' .. table.concat(out, ',') .. '}'
end

local plugin = 'steam-metadata'
local action = plugin .. '.refresh'

local function object(value)
    if type(value) == 'table' and value ~= null then return value end
end

local function text(value)
    if type(value) == 'string' and value:find('%S') then return value end
end

local function decimal(value)
    if type(value) == 'string' then
        if #value > 16 or not value:match('^[1-9]%d*$') then return nil end
        value = tonumber(value)
    end
    if type(value) == 'number' and value > 0 and value <= 9007199254740991 and value % 1 == 0 then
        return string.format('%.0f', value)
    end
end

local function normalize(value)
    if type(value) ~= 'string' or #value > 256 then return '' end
    local name = value:lower():gsub('™', ''):gsub('®', ''):gsub('’', ''):gsub("'", '')
    name = name:gsub('–', ' '):gsub('—', ' '):gsub('[%p%s%c]+', ' '):gsub('^ ', ''):gsub(' $', '')
    return name
end

local function escape(value)
    return (value:gsub('[^a-zA-Z0-9._~-]', function(c) return string.format('%%%02X', c:byte()) end))
end

local function exchange(method, params)
    local ok, raw = pcall(host_call, method, params)
    if not ok then return nil, 'request_failed' end
    local parsed, result = pcall(decode, raw)
    if not parsed then return nil, 'invalid_response' end
    if result == true and method ~= 'http.request' then return {} end
    if not object(result) then return nil, 'request_failed' end
    local status = result.status_code or result.status
    if status == 429 then return nil, 'rate_limited' end
    if type(status) == 'number' and status >= 500 then return nil, 'server_error' end
    if method == 'http.request' and status ~= 200 then return nil, 'http_error' end
    if type(status) == 'number' and status >= 400 then return nil, 'request_failed' end
    if result.error or result.ok == false then return nil, 'request_failed' end
    return result
end

local function rpc(method, args)
    return exchange(method, encode(args))
end

-- The broker may return JSON text, a decoded value or a byte vector.
local function http(args)
    args.timeout_ms, args.max_response_bytes = 15000, 65536
    local reply, reason = rpc('http.request', args)
    if not reply then return nil, reason end
    local body = reply.body
    if object(body) and type(body[1]) == 'number' then
        local chars = {}
        for i, byte in ipairs(body) do
            if type(byte) ~= 'number' or byte % 1 ~= 0 or byte < 0 or byte > 255 then
                return nil, 'invalid_response'
            end
            chars[i] = string.char(byte)
        end
        body = table.concat(chars)
    end
    if type(body) == 'string' then
        local ok, parsed = pcall(decode, body)
        if not ok then return nil, 'invalid_response' end
        body = parsed
    end
    if not object(body) or body.error then return nil, 'invalid_response' end
    return body
end

-- Two rolling checksums over 48-bit words. Distinct prime moduli, with
-- products below 2^53 for exact Lua numbers. Length disambiguates padding.
local function digest(body)
    -- Read two big-endian words per call to amortize string.byte in the VM.
    local padded = body .. string.rep('\0', 11)
    local byte = string.byte
    local x, y = 5381, 2166136261
    for pos = 1, #body, 12 do
        local a, b, c, d, e, f, g, h, i, j, k, l = byte(padded, pos, pos + 11)
        local first = ((((a * 256 + b) * 256 + c) * 256 + d) * 256 + e) * 256 + f
        local second = ((((g * 256 + h) * 256 + i) * 256 + j) * 256 + k) * 256 + l
        x = (x * 65599 + first) % 4294967291
        y = (y * 1000003 + first) % 4294967279
        x = (x * 65599 + second) % 4294967291
        y = (y * 1000003 + second) % 4294967279
    end
    return string.format('%08x%08x', x, y)
end

local function write(method, args)
    local body = encode(args)
    local key = plugin .. ':' .. method .. ':' .. #body .. ':' .. digest(body)
    return exchange(method, '{"idempotency_key":' .. encode(key) .. ',' .. body:sub(2))
end

local function local_id(p)
    if p.game ~= nil and not object(p.game) then return nil end
    local nested = p.game and p.game.id
    if nested ~= nil and p.game_id ~= nil and nested ~= p.game_id then return nil end
    local id = p.game_id
    if id == nil then id = nested end
    if type(id) == 'number' and decimal(id) then return id end
end

local function lookup_input(p, game_id)
    local game = p.game or {}
    local title = p.title or p.name or game.name or game.title
    local external
    for _, row in ipairs({p, game}) do
        for _, key in ipairs({'steam_appid', 'steam_id', 'appid', 'steam_app_id'}) do
            if row[key] ~= nil then
                local id = decimal(row[key])
                if not id or (external and external ~= id) then return nil, nil, 'invalid_id' end
                external = id
            end
        end
    end
    if not title and not external then
        local result = rpc('games.query', {game_id = game_id, include_hidden = true, hide_secondary_duplicates = false})
        for _, item in ipairs(result and object(result.games) or {}) do
            if object(item) and item.id == game_id then title = item.name end
        end
    end
    if not external and normalize(title) == '' then return nil, nil, 'missing_title' end
    return external, title
end

local function names(items, field)
    local list = {}
    for _, item in ipairs(object(items) or {}) do
        local name = object(item) and item[field or 'name'] or item
        if text(name) then list[#list + 1] = name end
    end
    if #list > 0 then return list end
end

local cdn = {
    ['cdn.akamai.steamstatic.com'] = true,
    ['shared.akamai.steamstatic.com'] = true,
    ['shared.fastly.steamstatic.com'] = true,
    ['steamcdn-a.akamaihd.net'] = true,
}

local function image(media, kind, url)
    if #media >= 6 or type(url) ~= 'string' or #url > 2048 then return end
    local host = url:match('^https://([a-z0-9.-]+)/.')
    if not cdn[host] or not url:match('^[!-~]+$') then return end
    if url:find('\\', 1, true) or url:find('#', 1, true) then return end
    for _, previous in ipairs(media) do
        if previous.kind == kind and previous.url == url then return end
    end
    media[#media + 1] = {kind = kind, url = url}
end

local store = 'https://store.steampowered.com/api/'

local function search(name)
    local data, reason = http({url = store .. 'storesearch/?l=english&cc=US&term=' .. escape(name)})
    if not data then return nil, reason end
    if not object(data.items) then return nil, 'invalid_response' end
    local match
    for _, item in ipairs(data.items) do
        if object(item) and (not item.type or item.type == 'app') and normalize(item.name) == name then
            local id = decimal(item.id)
            if not id or (match and match ~= id) then return nil, 'no_match' end
            match = id
        end
    end
    if not match then return nil, 'no_match' end
    return match
end

local function features(game, categories)
    local list, seen = {}, {}
    local function add(label)
        if label and not seen[label] then
            seen[label] = true
            list[#list + 1] = label
        end
    end
    for _, category in ipairs(categories or {}) do add(category) end
    if game.controller_support == 'full' then add('Full controller support') end
    if game.controller_support == 'partial' then add('Partial controller support') end
    local deck = game.steam_deck_compatibility or game.steam_deck_compatibility_category
    if object(deck) then deck = deck.category end
    if deck == 3 or deck == 'verified' then add('Steam Deck Verified') end
    if deck == 2 or deck == 'playable' then add('Steam Deck Playable') end
    if #list > 0 then return list end
end

local function images(game)
    local media = {}
    image(media, 'capsule', game.capsule_image or game.capsule_imagev5)
    image(media, 'header', game.header_image)
    image(media, 'background', game.background_raw or game.background)
    for _, shot in ipairs(object(game.screenshots) or {}) do
        if object(shot) then image(media, 'screenshot', shot.path_full or shot.path_thumbnail) end
    end
    return media
end

local function plain(html)
    if type(html) == 'string' then return text((html:gsub('<[^<>]*>', ''))) end
end

local function resolve(id, title)
    local reason
    if not id then
        id, reason = search(normalize(title))
        if not id then return nil, reason end
    end
    local body, err = http({url = store .. 'appdetails?appids=' .. id .. '&l=english'
        .. '&filters=basic,developers,publishers,genres,categories,release_date,metacritic,screenshots,background'})
    if not body then return nil, err end
    local entry = object(body[id])
    if entry and entry.success == false then return nil, 'no_match' end
    local game = entry and entry.success == true and object(entry.data)
    if not game or decimal(game.steam_appid) ~= id or not text(game.name) then return nil, 'invalid_response' end
    local score = object(game.metacritic) and game.metacritic.score
    if type(score) ~= 'number' or score < 0 or score > 100 or score % 1 ~= 0 then score = nil end
    local categories = names(game.categories, 'description')
    local short = plain(game.short_description)
    local description = plain(game.detailed_description) or plain(game.about_the_game) or short
    local metadata = {name = game.name, description = description,
        short_description = short, developers = names(game.developers),
        publishers = names(game.publishers), genres = names(game.genres, 'description'), categories = categories,
        features = features(game, categories), critic_score = score,
        release_date = object(game.release_date) and text(game.release_date.date)}
    return {id = id, metadata = metadata, media = images(game)}
end

local function refresh(p)
    local id = local_id(p)
    if not id then return {ok = false, error = 'invalid_game'} end
    local external, title, reason = lookup_input(p, id)
    if reason then return {ok = false, error = reason} end
    local function progress(percent, status)
        rpc('jobs.progress', {job_id = p.job_id, game_id = id, percent = percent, status = status})
    end
    progress(0, 'resolving')
    local result, error_code = resolve(external, title)
    if not result then
        progress(100, error_code)
        return {ok = false, error = error_code}
    end
    local proposal = {game_id = id, provider = plugin, external_id = result.id, metadata = result.metadata}
    if not write('games.propose', proposal) then
        progress(100, 'proposal_failed')
        return {ok = false, error = 'proposal_failed'}
    end
    for i, item in ipairs(result.media) do
        item.game_id, item.provider, item.external_id = id, plugin, result.id
        if not write('media.import', item) then
            progress(100, 'media_failed')
            return {ok = false, error = 'media_failed', proposed = true, imported = i - 1}
        end
    end
    local saved = write('kv.set', {key = plugin .. ':' .. decimal(id),
        value = {game_id = id, external_id = result.id, name = result.metadata.name}})
    progress(100, saved and 'updated' or 'cache_failed')
    return {ok = true, external_id = result.id, cached = saved ~= nil, imported = #result.media}
end

function initialize() return '{"protocol":1}' end
function library_sync() return '{"ok":true,"skipped":true}' end
function shutdown() return '{"ok":true}' end
function metadata_resolve(raw) return encode(refresh(decode(raw))) end
function job_run(raw) return metadata_resolve(raw) end
function action_invoke(raw)
    local p = decode(raw)
    if (p.action or p.action_id or p.id) ~= action then return '{"ok":false,"error":"unknown_action"}' end
    return encode(refresh(p))
end

function ui_resolve(raw)
    local p = decode(raw)
    local component, payload
    if p.slot == 'game.context_actions' then
        component = 'actions'
        payload = {actions = {{id = action, label = 'Refresh Steam Store metadata'}}}
    elseif p.slot == 'settings.' .. plugin then
        component = 'metadata-rows'
        payload = {rows = {{label = 'Provider', value = 'store.steampowered.com'},
            {label = 'Lookup', value = 'Steam AppID or store title'}}}
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
