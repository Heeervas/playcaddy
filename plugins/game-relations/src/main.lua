-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local null, array = {}, {}
local function list() return setmetatable({}, array) end
local function is_list(v) return getmetatable(v) == array end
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
    local pos, sub, find = 1, string.sub, string.find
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
            local stop = assert(find(s, '["\\%c]', pos))
            local text, c = sub(s, pos, stop - 1), sub(s, stop, stop)
            pos = stop + 1
            if not parts and c == '"' then return text end
            parts = parts or {}
            parts[#parts + 1] = text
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
            if c == '[' then setmetatable(result, array) end
            return result
        end
        local token = assert(s:match('^[%w%.%+%-]+', pos))
        pos = pos + #token
        if token == 'null' then return null end
        if token == 'true' then return true end
        if token == 'false' then return false end
        if #token <= 16 and token:match('^[1-9]%d*$') then return tonumber(token) end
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

local ESC_MAP = {['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
    ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t', [string.char(127)] = '\\u007f'}
for i = 0, 31 do
    local c = string.char(i)
    ESC_MAP[c] = ESC_MAP[c] or string.format('\\u%04x', i)
end

-- Only encode locally built objects, lists, strings, booleans and integers.
local encoded_fields = {}
local function encode(v)
    if v == null or v == nil then return 'null' end
    if type(v) == 'number' then return string.format('%.0f', v) end
    if type(v) == 'boolean' then return tostring(v) end
    if type(v) == 'string' then
        return '"' .. v:gsub('["\\%c]', ESC_MAP) .. '"'
    end
    local out = {}
    if #v > 0 or is_list(v) then
        for i, item in ipairs(v) do out[i] = encode(item) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    for k, item in pairs(v) do
        -- Object keys are the plugin's fixed vocabulary, not user data.
        encoded_fields[k] = encoded_fields[k] or encode(k) .. ':'
        out[#out + 1] = encoded_fields[k] .. encode(item)
    end
    table.sort(out) -- Stable field order for write identities (fixed-size objects).
    return '{' .. table.concat(out, ',') .. '}'
end

-- Retry fingerprint, not authentication. Both products stay exact in Lua doubles.
local function write_key(op, payload)
    local a, b, byte_at = 0, 0, string.byte
    for i = 1, #payload, 2 do
        local hi, lo = byte_at(payload, i, i + 1)
        local word = hi * 256 + (lo or 0)
        a = (a * 65537 + word) % 4294967291
        b = (b * 65539 + word) % 4294967279
    end
    return string.format('game-relations:%s:%d:%08x%08x', op, #payload, a, b)
end

local function rpc(method, args, op)
    local payload = encode(args)
    if op then
        -- Writes always have nonempty named params. Reuse the exact bytes hashed.
        payload = '{"idempotency_key":"' .. write_key(op, payload) .. '",' .. payload:sub(2)
    end
    local ok, raw = pcall(host_call, method, payload)
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if not parsed or result == false or result == null then return nil end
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

local function save(key, value)
    return rpc('kv.set', {key = key, value = value}, 'kv')
end

local function ui(slot, component, payload)
    return encode({slot = slot, component = component, payload = payload})
end

function metadata_resolve() return 'null' end

local function snapshot(p)
    if p.has_more or p.truncated then return nil, 'partial_snapshot' end
    local result = p
    if p.games == nil then
        result = rpc('games.query', {include_hidden = true, hide_secondary_duplicates = false})
    end
    if type(result) ~= 'table' or not is_list(result.games) then return nil, 'invalid_snapshot' end
    if result.has_more or result.truncated then return nil, 'partial_snapshot' end
    local seen = {}
    for _, game in ipairs(result.games) do
        if type(game) ~= 'table' or not valid_id(game.id) or seen[game.id] then
            return nil, 'invalid_game'
        end
        seen[game.id] = true
    end
    return result.games
end

-- Keep term spaces separate except series/franchise. One vote per term per game.
local weights = {series = 16, developers = 8, publishers = 4, genres = 2, tags = 1}
local function index_games(games)
    local index, profiles, titles = {}, {}, {}
    for i, game in ipairs(games) do
        local profile, seen = {}, {}
        profiles[i] = profile
        local name = game.name or game.title
        if type(name) == 'string' and #name <= 256 and name:find('%S') then titles[game.id] = name end
        for field, values in pairs(game) do
            local kind = field == 'franchise' and 'series' or field
            if weights[kind] then
                if type(values) == 'string' then values = {values}
                elseif not is_list(values) then return nil end
                for _, value in ipairs(values) do
                    if type(value) ~= 'string' then return nil end
                    local term = value:lower():gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
                    local key = kind .. ':' .. term
                    if term ~= '' and not seen[key] then
                        seen[key] = true
                        local posting = index[key] or {weight = weights[kind]}
                        index[key] = posting
                        posting[#posting + 1] = game.id
                        profile[#profile + 1] = posting
                    end
                end
            end
        end
    end
    return profiles, titles
end

local function related(profile, self, limit)
    local scores = {}
    for _, posting in ipairs(profile) do
        for _, id in ipairs(posting) do
            if id ~= self then scores[id] = (scores[id] or 0) + posting.weight end
        end
    end
    -- Bounded insertion, not a sort of all neighbours. Smaller IDs win ties.
    local ids = list()
    for id, score in pairs(scores) do
        local pos = #ids + 1
        while pos > 1 do
            local prev = ids[pos - 1]
            if scores[prev] > score or (scores[prev] == score and prev < id) then break end
            if pos <= limit then ids[pos] = prev end
            pos = pos - 1
        end
        if pos <= limit then ids[pos] = id end
    end
    return ids
end

local function rebuild(p)
    local limit, offset = p.top_n, p.offset
    if limit == nil then limit = 5 end
    if offset == nil then offset = 0 end
    if not valid_id(limit) or limit > 10 then return failure('invalid_top_n') end
    local games, err = snapshot(p)
    if not games then return failure(err) end
    if offset ~= 0 and (not valid_id(offset) or offset >= #games) then return failure('invalid_offset') end
    local profiles, titles = index_games(games)
    if not profiles then return failure('invalid_taxonomy') end
    -- A popular genre can induce a clique. Page *targets*, never candidates:
    -- charge even unmatched games for ranking and KV writes. Always advance.
    local budget, saved = 1152, 0
    for i = offset + 1, #games do
        local game = games[i]
        local cost = 64
        for _, posting in ipairs(profiles[i]) do cost = cost + #posting end
        if saved > 0 and cost > budget then
            return encode({ok = true, saved = saved, next_offset = i - 1})
        end
        budget = budget - cost
        local ids = related(profiles[i], game.id, limit)
        local labels = list()
        for j, id in ipairs(ids) do labels[j] = titles[id] or ('#' .. encode(id)) end
        local record = {game_id = game.id, related_ids = ids, labels = labels}
        if not save('related:' .. encode(game.id), record) then
            return encode({ok = false, error = 'cache_failed', saved = saved, next_offset = i - 1})
        end
        saved = saved + 1
    end
    return encode({ok = true, saved = saved})
end

function library_sync(raw) return rebuild(decode(raw)) end
function job_run(raw) return rebuild(decode(raw)) end
function action_invoke(raw)
    local p = decode(raw)
    if (p.action or p.action_id or p.id) ~= 'game-relations.rebuild' then return failure('unknown_action') end
    return rebuild(p)
end

function ui_resolve(raw)
    local p = decode(raw)
    if p.slot == 'game.context_actions' then
        return ui(p.slot, 'actions', {actions = {{id = 'game-relations.rebuild', label = 'Rebuild relations'}}})
    elseif p.slot == 'settings.game-relations' then
        return ui(p.slot, 'metadata-rows', {rows = {{label = 'Related Games', value = 'Top 5 by default (1–10)'},
            {label = 'Weights', value = 'Series 16 · Developer 8 · Publisher 4 · Genre 2 · Tag 1'}}})
    end
    if p.slot ~= 'details.game-relations' then return 'null' end
    local id = p.game_id or (type(p.game) == 'table' and p.game.id)
    if not valid_id(id) then return 'null' end
    local result = rpc('kv.get', {key = 'related:' .. encode(id)})
    local value = type(result) == 'table' and result.value
    if type(value) ~= 'table' or value.game_id ~= id or not is_list(value.related_ids) then return 'null' end
    local rows = {}
    for i, target in ipairs(value.related_ids) do
        if valid_id(target) and target ~= id then
            local label = is_list(value.labels) and value.labels[i]
            rows[#rows + 1] = {game_id = target, label = 'Related game',
                value = type(label) == 'string' and label or ('#' .. encode(target))}
        end
    end
    if #rows == 0 then return 'null' end
    return ui(p.slot, 'metadata-rows', {title = 'Related Games', rows = rows})
end
