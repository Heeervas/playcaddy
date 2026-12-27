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

-- Only encode locally built objects, nonempty lists, strings, booleans and integers.
local function encode(v)
    if v == null or v == nil then return 'null' end
    if type(v) == 'number' then return string.format('%.0f', v) end
    if type(v) == 'boolean' then return tostring(v) end
    if type(v) == 'string' then
        return '"' .. v:gsub('["\\%c]', function(c)
            return string.format('\\u%04x', c:byte())
        end) .. '"'
    end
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

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end
function library_sync() return 'null' end

local editions = {'game of the year edition', 'game of the year', 'goty edition', 'goty',
    'definitive edition', 'deluxe edition', 'ultimate edition', 'complete edition'}

local function normalize(title)
    if type(title) ~= 'string' or #title > 256 then return '' end
    local name = title:lower():gsub('™', ''):gsub('®', ''):gsub('’', ''):gsub("'", '')
    name = name:gsub('–', ' '):gsub('—', ' '):gsub('[%p%s]+', ' '):gsub('^ ', ''):gsub(' $', '')
    for _, suffix in ipairs(editions) do
        if name:sub(-#suffix - 1) == ' ' .. suffix then
            name = name:sub(1, -#suffix - 2)
        end
    end
    return name
end

-- Permit a single typo in a long ASCII word, never a changed numeral or subtitle.
local function typo(a, b)
    if #a < #b then a, b = b, a end
    if #b < 6 or #a - #b > 1 or a:find('[^a-z]') or b:find('[^a-z]') then return false end
    local i = 1
    while i <= #b and a:byte(i) == b:byte(i) do i = i + 1 end
    return a:sub(i + 1) == b:sub(i + (#a == #b and 1 or 0))
end

local function similarity(a, b)
    if a == b then return 1 end
    local words, changed = b:gmatch('%S+'), false
    for word in a:gmatch('%S+') do
        local next_word = words()
        if not next_word then return 0 end
        if word ~= next_word then
            if changed or not typo(word, next_word) then return 0 end
            changed = true
        end
    end
    if words() then return 0 end
    return 1 - 1 / math.max(#a, #b)
end

local function select_match(name, candidates)
    local best, score, tied = nil, 0, false
    for _, item in ipairs(candidates) do
        if type(item) == 'table' and valid_id(item.game_id) then
            local rating = similarity(name, normalize(item.game_name))
            if rating > score then
                best, score, tied = item, rating, false
            elseif best and rating == score and item.game_id ~= best.game_id then
                tied = true
            end
        end
    end
    if not tied then return best end
end

local function seconds(n)
    if type(n) == 'number' and n > 0 and n <= 2147483647 and n % 1 == 0 then return n end
    return null
end

local function summary(id, story, extra, complete)
    if type(id) == 'string' and id:match('^%d+$') then id = tonumber(id) end
    if not valid_id(id) then return nil end
    story, extra, complete = seconds(story), seconds(extra), seconds(complete)
    if story == null and extra == null and complete == null then return nil end
    local external = encode(id)
    return {hltb_id = external, url = 'https://howlongtobeat.com/game/' .. external,
        main_story_s = story, main_extra_s = extra, completionist_s = complete}
end

local function search_body(body)
    -- HttpsResponse.body is a byte vector. Some adapters supply text or decoded JSON.
    if type(body) == 'table' and #body > 0 then
        local chars = {}
        for i, byte in ipairs(body) do
            if type(byte) ~= 'number' or byte % 1 ~= 0 or byte < 0 or byte > 255 then return nil end
            chars[i] = string.char(byte)
        end
        body = table.concat(chars)
    end
    if type(body) == 'string' then
        local ok, parsed = pcall(decode, body)
        if not ok then return nil end
        body = parsed
    end
    if type(body) == 'table' and type(body.data) == 'table' and body.data ~= null then
        return body.data
    end
end

local function search(name)
    local query = name:gsub('[^a-z0-9]', function(c) return string.format('%%%02X', c:byte()) end)
    local response = rpc('http.request', {url = 'https://howlongtobeat.com/search?q=' .. query})
    if type(response) ~= 'table' then return nil, 'request_failed' end
    local status = response.status_code or response.status
    if status == 429 then return nil, 'rate_limited' end
    if status ~= 200 then return nil, 'http_error' end
    local candidates = search_body(response.body)
    if not candidates then return nil, 'invalid_response' end
    local match = select_match(name, candidates)
    if not match then return nil, 'no_match' end
    local data = summary(match.game_id, match.comp_main, match.comp_plus, match.comp_100)
    if not data then return nil, 'no_durations' end
    return data
end

local function game_id(p)
    if p.game and type(p.game) ~= 'table' then return nil end
    local nested = p.game and p.game.id
    if nested and p.game_id and nested ~= p.game_id then return nil end
    local id = p.game_id or nested
    if valid_id(id) then return id end
end

local function title_for(p, id)
    local title = p.title or p.name or (p.game and p.game.name)
    if title then return normalize(title) end
    local result = rpc('games.query', {game_id = id, include_hidden = true, hide_secondary_duplicates = false})
    if type(result) == 'table' and type(result.games) == 'table' then
        for _, game in ipairs(result.games) do
            if type(game) == 'table' and game.id == id then return normalize(game.name) end
        end
    end
    return ''
end

local function progress(job, id, percent, status)
    rpc('jobs.progress', {job_id = job, game_id = id, percent = percent, status = status})
end

local function refresh(p)
    local id = game_id(p)
    if not id then return failure('invalid_game') end
    local name = title_for(p, id)
    if name == '' then return failure('missing_title') end
    progress(p.job_id, id, 0, 'searching')
    local data, reason = search(name)
    if not data then
        progress(p.job_id, id, 100, reason)
        return failure(reason)
    end
    local key = 'hltb:' .. encode(id)
    local version = table.concat({key, data.hltb_id, encode(data.main_story_s),
        encode(data.main_extra_s), encode(data.completionist_s)}, ':')
    data.game_id = id
    data.idempotency_key = version
    if not rpc('hltb.upsert', data) then
        progress(p.job_id, id, 100, 'upsert_failed')
        return failure('upsert_failed')
    end
    data.idempotency_key = nil
    local saved = rpc('kv.set', {key = key, value = {title = name, summary = data},
        idempotency_key = 'cache:' .. version .. ':' .. name})
    progress(p.job_id, id, 100, saved and 'updated' or 'cache_failed')
    return encode({ok = true, cached = saved ~= nil, hltb_id = data.hltb_id})
end

function metadata_resolve(raw) return refresh(decode(raw)) end
function job_run(raw) return refresh(decode(raw)) end
function action_invoke(raw)
    local p = decode(raw)
    if (p.action or p.action_id or p.id) ~= 'hltb.refresh' then return failure('unknown_action') end
    return refresh(p)
end

local function details(p)
    local id = game_id(p)
    if (p.game_id or p.game) and not id then return nil end
    local source = p.hltb or (p.game and p.game.hltb)
    if not source and id then
        local result = rpc('kv.get', {key = 'hltb:' .. encode(id)})
        if type(result) == 'table' and type(result.value) == 'table' then source = result.value.summary end
    end
    if type(source) ~= 'table' or (id and source.game_id and source.game_id ~= id) then return nil end
    local data = summary(source.hltb_id, source.main_story_s, source.main_extra_s, source.completionist_s)
    if not data then return nil end
    data.entries = {}
    local function add(label, duration)
        if duration ~= null then data.entries[#data.entries + 1] = {label = label, seconds = duration} end
    end
    add('Main Story', data.main_story_s)
    add('Main + Extras', data.main_extra_s)
    add('Completionist', data.completionist_s)
    return data
end

function ui_resolve(raw)
    local p = decode(raw)
    local component, payload
    if p.slot == 'details.hltb' then
        component, payload = 'duration-summary', details(p)
    elseif p.slot == 'game.context_actions' then
        component = 'actions'
        payload = {actions = {{id = 'hltb.refresh', label = 'Refresh HowLongToBeat'}}}
    elseif p.slot == 'settings.hltb' then
        component = 'metadata-rows'
        payload = {rows = {{label = 'Provider', value = 'howlongtobeat.com'},
            {label = 'Lookup', value = 'Import, metadata changes and manual refresh'}}}
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
