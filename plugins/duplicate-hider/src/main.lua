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
function metadata_resolve() return 'null' end

local romans = {i = '1', ii = '2', iii = '3', iv = '4', v = '5', vi = '6', vii = '7',
    viii = '8', ix = '9', xi = '11', xii = '12', xiii = '13', xiv = '14', xv = '15', xvi = '16'}

local function normalize(title)
    if type(title) ~= 'string' or #title > 256 then return '' end
    local name = title:lower():gsub('™', ''):gsub('®', ''):gsub('’', ''):gsub("'", '')
    name = name:gsub('–', ' '):gsub('—', ' '):gsub('[%p%s]+', ' ')
    local words = {}
    for word in name:gmatch('%S+') do
        -- Keep a leading I ("I Am Alive") or standalone X as a word.
        words[#words + 1] = (#words > 0 and romans[word]) or word
    end
    return table.concat(words, ' ')
end

local stores = {'steam', 'gog', 'epic', 'ea', 'ubisoft', 'battlenet', 'xbox', 'playstation', 'other'}
local labels = {steam = 'Steam', gog = 'GOG', epic = 'Epic', ea = 'EA', ubisoft = 'Ubisoft',
    battlenet = 'Battle.net', xbox = 'Xbox', playstation = 'PlayStation', other = 'Other'}

local function store_name(source)
    if type(source) ~= 'string' then return nil end
    local store = source:lower():gsub('%-library$', ''):gsub('[%p%s]', '')
    if labels[store] then return store end
end

local function priorities()
    local result = rpc('kv.get', {key = 'store_priority'})
    if type(result) ~= 'table' then return nil end
    local rank, index = {}, 0
    local function append(list)
        for _, name in ipairs(list) do
            local store = store_name(name)
            if store and not rank[store] then
                index = index + 1
                rank[store] = index
            end
        end
    end
    if type(result.value) == 'table' then
        append(result.value)
    else
        append(result)
    end
    append(stores)
    return rank
end

local function flag(value)
    return value == true or value == 1
end

local function copy(game, rank)
    local store = store_name(game.primary_source or game.store) or 'other'
    local time = game.effective_playtime_s or game.playtime_s or 0
    return {id = game.id, store = store, rank = rank[store],
        installed = flag(game.is_installed) or flag(game.installed),
        favorite = flag(game.is_favorite) or flag(game.favorite),
        seconds = type(time) == 'number' and time or 0}
end

local function preferred(a, b)
    if a.installed ~= b.installed then return a.installed end
    if a.rank ~= b.rank then return a.rank < b.rank end
    if a.seconds ~= b.seconds then return a.seconds > b.seconds end
    if a.favorite ~= b.favorite then return a.favorite end
    return a.id < b.id
end

local function groups(games, rank)
    local by_name, by_id, duplicates = {}, {}, {}
    for _, game in ipairs(games) do
        if type(game) ~= 'table' or not valid_id(game.id) or by_id[game.id] ~= nil then return nil end
        by_id[game.id] = false -- Present, but ungrouped unless the title has a usable key.
        local key = normalize(game.name or game.title)
        if key ~= '' then
            local group = by_name[key] or {key = key, members = {}}
            by_name[key], by_id[game.id] = group, group
            local item = copy(game, rank)
            group.members[#group.members + 1] = item
            if not group.primary or preferred(item, group.primary) then group.primary = item end
            if #group.members == 2 then duplicates[#duplicates + 1] = group end
        end
    end
    table.sort(duplicates, function(a, b) return a.key < b.key end)
    for _, group in ipairs(duplicates) do
        table.sort(group.members, function(a, b) return a.id < b.id end)
    end
    return duplicates, by_id
end

-- Use complete snapshots, including copies hidden by an earlier proposal. Never
-- submit a partial group from an explicitly truncated page.
local function snapshot(games, game_id)
    local primary
    if games == nil then
        local result = rpc('games.query', {include_hidden = true, hide_secondary_duplicates = false,
            game_id = game_id, include_duplicates = true})
        if type(result) ~= 'table' or result.has_more or result.truncated then return nil end
        games, primary = result.games, result.primary_game_id
    end
    if type(games) ~= 'table' or games == null then return nil end
    local rank = priorities()
    if not rank then return nil end
    local list, lookup = groups(games, rank)
    return list, lookup, primary
end

local function propose(group, primary)
    local ids = {}
    for i, member in ipairs(group.members) do ids[i] = member.id end
    local key = 'copies:' .. group.key .. ':' .. encode(primary) .. ':' .. encode(ids)
    return rpc('duplicates.propose', {group_key = group.key, primary_game_id = primary,
        member_game_ids = ids, idempotency_key = key})
end

local function recompute(p)
    if p.has_more or p.truncated then return failure('partial_snapshot') end
    if p.game_id ~= nil and not valid_id(p.game_id) then return failure('invalid_game') end
    local list, lookup = snapshot(p.games, p.game_id)
    if not list then return failure('invalid_snapshot') end
    if p.game_id then
        local group = lookup[p.game_id]
        if group == nil then return failure('missing_game') end
        list = group and #group.members > 1 and {group} or {}
    end
    for i, group in ipairs(list) do
        if not propose(group, group.primary.id) then
            return encode({ok = false, error = 'proposal_failed', proposed = i - 1})
        end
    end
    return encode({ok = true, proposed = #list})
end

function library_sync(raw) return recompute(decode(raw)) end
function job_run(raw) return recompute(decode(raw)) end

local function find_group(games, id, primary)
    if not valid_id(id) then return nil end
    local _, lookup, confirmed = snapshot(games, id)
    local group = lookup and lookup[id]
    if not group or #group.members < 2 then return nil end
    -- An accepted manual choice takes precedence over a fresh ranking for display.
    primary = confirmed or primary
    if valid_id(primary) and lookup[primary] == group then return group, primary end
    return group, group.primary.id
end

-- The renderer retains action IDs, not arbitrary fields. Bind the mode and
-- target in the ID, then recheck membership against the broker on every click.
local function switch(p, mode, target)
    local group = find_group(nil, p.game_id)
    if not group or not valid_id(target) then return failure('invalid_copy') end
    local member = false
    for _, item in ipairs(group.members) do
        if item.id == target then member = true end
    end
    if not member then return failure('invalid_copy') end
    if mode == 'promote' then
        if not propose(group, target) then return failure('proposal_failed') end
    elseif mode == 'launch' then
        local request = p.idempotency_key or p.request_id
        if type(request) ~= 'string' or not request:find('%S') then return failure('missing_request_id') end
        local key = 'launch:' .. encode(target) .. ':' .. request
        if not rpc('launch.request', {game_id = target, idempotency_key = key}) then
            return failure('launch_failed')
        end
    else
        return failure('invalid_mode')
    end
    return encode({ok = true, game_id = target})
end

function action_invoke(raw)
    local p = decode(raw)
    local action = p.action or p.action_id or p.id
    if action == 'duplicates.recompute' then return recompute({game_id = p.game_id}) end
    if action == 'duplicates.switch_copy' then return switch(p, p.mode or 'promote', p.target_game_id) end
    if type(action) == 'string' then
        local mode, id = action:match('^duplicates%.switch_copy%.(%a+)%.(%d+)$')
        if mode then return switch(p, mode, tonumber(id)) end
    end
    return failure('unknown_action')
end

local components = {['game.badges'] = 'badges', ['game.context_actions'] = 'actions',
    ['details.game-relations'] = 'metadata-rows'}

function ui_resolve(raw)
    local p = decode(raw)
    local component = components[p.slot]
    if not component then return 'null' end
    local group, primary_id = find_group(p.games, p.game_id, p.primary_game_id)
    if not group then return 'null' end
    local items = {}
    for _, item in ipairs(group.members) do
        local label = labels[item.store]
        local primary = item.id == primary_id
        if component == 'badges' then
            items[#items + 1] = {label = label, tone = primary and 'accent' or 'body'}
        elseif component == 'actions' then
            for _, mode in ipairs({'launch', 'promote'}) do
                local verb = mode == 'launch' and 'Launch ' or 'Make primary: '
                items[#items + 1] = {id = 'duplicates.switch_copy.' .. mode .. '.' .. encode(item.id),
                    label = verb .. label .. ' (#' .. encode(item.id) .. ')'}
            end
        else
            local status = item.installed and 'Installed' or 'Not installed'
            items[#items + 1] = {label = label, value = primary and status .. ' · Primary' or status}
        end
    end
    local field = component == 'metadata-rows' and 'rows' or component
    return encode({slot = p.slot, component = component, payload = {[field] = items}})
end
