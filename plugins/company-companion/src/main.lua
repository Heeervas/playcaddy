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
    local reply = rpc('games.query', {game_id = id, include_hidden = true, include_companies = true,
        hide_secondary_duplicates = false})
    if reply and is_list(reply.games) then
        for _, game in ipairs(reply.games) do
            if type(game) == 'table' and game.id == id then return game end
        end
    end
end

local ACTION = 'company-companion.refresh'

local PAGE = 6
local MAX_GAMES = 24
local SAMPLE = 5

local function companies(game)
    local result, seen = {}, {}
    for _, role in ipairs({'developer', 'publisher'}) do
        local names = game[role .. 's'] or game[role]
        if type(names) == 'string' then names = {names} end
        if names ~= nil and not is_list(names) then return nil end
        for _, name in ipairs(names or {}) do
            if type(name) == 'table' then name = name.name end
            if type(name) ~= 'string' or #name > 128 then return nil end
            name = name:gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
            local key = role .. ':' .. name:lower()
            if name ~= '' and not seen[key] then
                seen[key] = true
                result[#result + 1] = {key = key, role = role, name = name}
            end
        end
    end
    return result
end

local function add(d, game)
    local seconds = game.effective_playtime_s or game.playtime_s or 0
    if seconds ~= 0 and not valid_id(seconds) then return false end
    d.owned = d.owned + 1
    if game.is_installed == true or game.installed == true then d.installed = d.installed + 1 end
    d.seconds = d.seconds + seconds
    local rating = game.user_score or game.rating
    if type(rating) == 'number' and rating >= 0 and rating <= 100 then
        d.rated = d.rated + 1
        d.score = d.score + rating
    end
    local status = game.completion_status
    if game.completed == true or (type(status) == 'string' and status:lower() == 'completed') then
        d.completed = d.completed + 1
    end
    if #d.games < SAMPLE then d.games[#d.games + 1] = {id = game.id, name = game.name} end
    return true
end

-- Only reuse a complete, matching dossier from the broker, never unchecked KV fields.
local function valid_dossier(d, company, generation)
    if type(d) ~= 'table' or d.generation ~= generation or d.role ~= company.role
        or type(d.name) ~= 'string' or #d.name > 128 or d.name:lower() ~= company.name:lower()
        or not is_list(d.games) or #d.games > SAMPLE then return false end
    for _, key in ipairs({'last_offset', 'owned', 'installed', 'seconds', 'completed', 'rated'}) do
        if d[key] ~= 0 and not valid_id(d[key]) then return false end
    end
    if type(d.score) ~= 'number' or type(d.total_hours) ~= 'number'
        or (d.average_rating ~= nil and type(d.average_rating) ~= 'number') then return false end
    for _, game in ipairs(d.games) do
        if type(game) ~= 'table' or not valid_id(game.id) or type(game.name) ~= 'string'
            or #game.name > 256 then return false end
    end
    return true
end

-- Key by role as well as company: publishing a title is not a development credit.
local function dossier(company, generation, paged)
    if paged then
        local reply = rpc('kv.get', {key = company.key})
        if not reply then return nil end
        local old = reply.value
        if old ~= nil and (type(old) ~= 'table' or type(old.generation) ~= 'string') then return nil end
        if old and old.generation == generation then
            if not valid_dossier(old, company, generation) then return nil end
            return old
        end
    end
    return {name = company.name, role = company.role, generation = generation, last_offset = -1,
        owned = 0, installed = 0, seconds = 0, completed = 0, score = 0, rated = 0, games = {}}
end

local function aggregate(games, generation, offset, paged)
    local groups, seen, credits = {}, {}, 0
    for _, game in ipairs(games) do
        if type(game) ~= 'table' or not valid_id(game.id) or seen[game.id] or type(game.name) ~= 'string'
            or #game.name > 256 or not game.name:find('%S') then return nil end
        seen[game.id] = true
        local list = companies(game)
        if not list then return nil end
        for _, company in ipairs(list) do
            credits = credits + 1
            if credits > 24 then return nil end
            local d = groups[company.key] or dossier(company, generation, paged)
            if not d then return nil end
            -- Replaying an acknowledged page must not increment totals again.
            if d.last_offset < offset and not add(d, game) then return nil end
            groups[company.key] = d
        end
    end
    for _, d in pairs(groups) do
        d.last_offset = math.max(d.last_offset, offset)
        d.total_hours = d.seconds / 3600
        if d.rated > 0 then d.average_rating = d.score / d.rated end
    end
    return groups
end

local function refresh(p, offset)
    local page = p
    if p.games == nil then
        page = rpc('games.query', {include_hidden = true, hide_secondary_duplicates = false,
            include_companies = true, offset = offset, limit = PAGE, revision = p.revision})
    end
    if not page or not is_list(page.games) or page.truncated or #page.games > MAX_GAMES then
        return failure('invalid_page')
    end
    if p.revision ~= nil and page.revision ~= p.revision then return failure('revision_changed') end
    local count = offset + #page.games
    local more = page.has_more
    if more ~= nil and type(more) ~= 'boolean' then return failure('invalid_page') end
    if page.total ~= nil then
        if (page.total ~= 0 and not valid_id(page.total)) or count > page.total then return failure('invalid_total') end
        if more ~= nil and more ~= (count < page.total) then return failure('invalid_total') end
        more = count < page.total
    end
    if more == nil then more = p.games == nil and #page.games == PAGE end
    if more and (p.games ~= nil or #page.games == 0) then return failure('partial_snapshot') end
    local generation = p.generation
    if not generation then
        local revision = page.revision or p.request_id
        if more and not revision then return failure('missing_revision') end
        generation = digest(encode(revision or page.games))
    end
    local groups = aggregate(page.games, generation, offset, more or offset > 0)
    if not groups then return failure('invalid_snapshot') end
    for key, d in pairs(groups) do
        if not rpc('kv.set', {key = key, value = d}, true) then return failure('cache_failed') end
    end
    if more then
        local payload = {generation = generation, offset = count, revision = page.revision}
        if not rpc('jobs.enqueue', {kind = ACTION, payload = payload}, true) then return failure('enqueue_failed') end
    elseif not rpc('kv.set', {key = 'current', value = generation}, true) then
        return failure('cache_failed')
    end
    return encode({ok = true, pending = more, games = count})
end

local function run(p)
    p.generation = nil
    return refresh(p, 0)
end

function library_sync(raw) return run(decode(raw)) end
function metadata_resolve(raw) return run(decode(raw)) end
function job_run(raw)
    local p = decode(raw)
    if p.offset == nil then return run(p) end
    if not valid_id(p.offset) or type(p.generation) ~= 'string' or #p.generation ~= 16 or p.games ~= nil then
        return failure('invalid_continuation')
    end
    return refresh(p, p.offset)
end

local function label(text)
    text = text:gsub('[%c<>]', ' ')
    if text:find(':', 1, true) then
        text = text:gsub('[Jj][Aa][Vv][Aa][Ss][Cc][Rr][Ii][Pp][Tt]:', ' ')
            :gsub('[Vv][Bb][Ss][Cc][Rr][Ii][Pp][Tt]:', ' ')
            :gsub('[Dd][Aa][Tt][Aa]:[Tt][Ee][Xx][Tt]/[Hh][Tt][Mm][Ll]', ' ')
    end
    return (text:gsub(' +', ' '):gsub('^ ', ''):gsub(' $', ''))
end

local function details(p)
    local id = game_id(p)
    if not id then return nil end
    local game, groups, current = p.game
    if p.games ~= nil then
        if not is_list(p.games) or #p.games > MAX_GAMES then return nil end
        game = nil
        groups = aggregate(p.games, '', 0)
        if not groups then return nil end
        for _, item in ipairs(p.games) do
            if item.id == id then game = item end
        end
    else
        if not game or not (game.developer or game.publisher or game.developers or game.publishers) then
            game = lookup(id)
        end
        current = rpc('kv.get', {key = 'current'})
        if not current or type(current.value) ~= 'string' then return nil end
    end
    if not game then return nil end
    local items, seen = {}, {[id] = true}
    for _, company in ipairs(companies(game) or {}) do
        local d
        if groups then
            d = groups[company.key]
        else
            local reply = rpc('kv.get', {key = company.key})
            if reply and valid_dossier(reply.value, company, current.value) then d = reply.value end
        end
        if d then
            local subtitle = label(d.name) .. ' · ' .. d.role
            local meta = string.format('%d owned · %d installed · %.1f h · %d completed',
                d.owned, d.installed, d.total_hours, d.completed)
            if d.average_rating then meta = meta .. string.format(' · %.1f/100', d.average_rating) end
            for _, other in ipairs(d.games) do
                local title = not seen[other.id] and label(other.name)
                if title and title ~= '' then
                    seen[other.id] = true
                    items[#items + 1] = {game_id = other.id, title = title, subtitle = subtitle, meta = meta}
                end
            end
        end
    end
    if #items > 0 then return {title = 'More from this developer / publisher', items = items} end
end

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
        payload = {actions = {{id = ACTION, label = 'Refresh company dossiers'}}}
    elseif p.slot == 'settings.company-companion' then
        component = 'metadata-rows'
        payload = {rows = {{label = 'Company Companion', value = 'Developers and publishers · offline'}}}
    elseif p.slot == 'details.game-relations' then
        component, payload = 'list', details(p)
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
