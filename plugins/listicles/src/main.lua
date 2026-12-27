-- Protocol v1 JSON strings. No module loader in the sandbox.
local null, array = {}, {}
local function list(t) return type(t) == 'table' and getmetatable(t) == array end
local function object(t) return type(t) == 'table' and t ~= null and not list(t) end
local escapes = {['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t'}
local ESC_MAP = {['"'] = '\\"', ['\\'] = '\\\\'}
for i = 0, 31 do ESC_MAP[string.char(i)] = string.format('\\u%04x', i) end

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
        local c = s:sub(pos, pos)
        if c == ' ' or c == '\n' or c == '\t' or c == '\r' then
            pos = s:find('[^ \r\n\t]', pos) or #s + 1
            return s:sub(pos, pos)
        end
        return c
    end
    local function hex()
        local h = assert(s:match('^%x%x%x%x', pos))
        pos = pos + 4
        return tonumber(h, 16)
    end
    local function quoted()
        local parts
        pos = pos + 1
        while true do
            local stop = assert(s:find('["\\%z\1-\31]', pos))
            local part = s:sub(pos, stop - 1)
            pos = stop + 1
            local c = s:sub(stop, stop)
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
            local seen = c == '{' and {}
            if not seen then setmetatable(result, array) end
            pos = pos + 1
            if peek() ~= close then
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
                        result[#result + 1] = value(depth + 1)
                    end
                    local sep = peek()
                    if sep == close then break end
                    assert(sep == ',')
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
        local n = assert(tonumber(token))
        assert(math.abs(n) < math.huge)
        return n
    end
    local result = value(0)
    assert(peek() == '')
    return result
end

-- Only fixed-schema objects and ordered arrays are emitted. Keep field order
-- stable across worker restarts for the content fingerprint.
local function encode(v)
    if v == null or v == nil then return 'null' end
    if type(v) == 'number' then return string.format(v % 1 == 0 and '%.0f' or '%.15g', v) end
    if type(v) == 'boolean' then return tostring(v) end
    if type(v) == 'string' then return '"' .. v:gsub('["\\%z\1-\31]', ESC_MAP) .. '"' end
    local out = {}
    if #v > 0 or list(v) then
        for i, item in ipairs(v) do out[i] = encode(item) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    for k in pairs(v) do out[#out + 1] = k end
    table.sort(out)
    for i, k in ipairs(out) do out[i] = encode(k) .. ':' .. encode(v[k]) end
    return '{' .. table.concat(out, ',') .. '}'
end

local function rpc(method, args)
    local ok, raw = pcall(host_call, method, args)
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if parsed and object(result) and not result.error and result.ok ~= false then return result end
end

local function failure(reason) return encode({ok = false, error = reason}) end
local function integer(n, low, high)
    return type(n) == 'number' and n >= low and n <= high and n % 1 == 0
end
local function valid_id(id) return integer(id, 1, 9007199254740991) end
local function text(s, limit) return type(s) == 'string' and #s <= limit and s:find('%S') ~= nil end

-- Two rolling checksums, with all products exact in a binary64 Lua number.
local function digest(raw)
    local a, b = 17, 31
    for i = 1, #raw do
        local byte = raw:byte(i)
        a = (a * 257 + byte) % 2147483647
        b = (b * 263 + byte) % 2147483629
    end
    return string.format('%08x%08x', a, b)
end

local function get(key) return rpc('kv.get', encode({key = key})) end
local function save(key, value)
    local raw = encode(value)
    if #raw > 6000 then return failure('record_too_large') end
    local token = digest(key .. ':' .. raw)
    local args = '{"key":' .. encode(key) .. ',"value":' .. raw .. ',"idempotency_key":"' .. token .. '"}'
    local ack = rpc('kv.set', args)
    if not ack or ack.ok ~= true then return failure('write_failed') end
    return '{"ok":true}'
end

local function ui(slot, component, payload)
    return encode({slot = slot, component = component, payload = payload})
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end
function library_sync() return 'null' end
function metadata_resolve() return 'null' end
function job_run() return 'null' end

local function game_id(p)
    if p.game ~= nil and not object(p.game) then return nil end
    local nested = p.game and p.game.id
    if nested ~= nil and p.game_id ~= nil and nested ~= p.game_id then return nil end
    local id = p.game_id
    if id == nil then id = nested end
    if valid_id(id) then return id end
end

local actions = {{id = 'listicles.add', label = 'Add to list'},
    {id = 'listicles.remove', label = 'Remove from list'}, {id = 'listicles.reorder', label = 'Move to rank'}}

-- Ordered IDs are the sole rank authority. Validate the entire document before
-- replacing it; a failed read must never become an empty-list write.
local function read_lists()
    local reply = get('lists')
    if not reply then return nil end
    if reply.value == nil then return setmetatable({}, array) end
    local lists, names = reply.value, {}
    if not list(lists) then return nil end
    for _, group in ipairs(lists) do
        if not object(group) or not text(group.name, 80) or names[group.name] or not list(group.ids) then return nil end
        names[group.name] = true
        local seen = {}
        for _, id in ipairs(group.ids) do
            if not valid_id(id) or seen[id] then return nil end
            seen[id] = true
        end
    end
    return lists
end

function action_invoke(raw)
    local p = decode(raw)
    local action = p.action or p.action_id or p.id
    if action ~= 'listicles.add' and action ~= 'listicles.remove' and action ~= 'listicles.reorder' then
        return failure('unknown_action')
    end
    local id = game_id(p)
    if not id or not text(p.list, 80) then return failure('invalid_membership') end
    local lists = read_lists()
    if not lists then return failure('lists_unavailable') end
    local index, ids, current
    for i, group in ipairs(lists) do
        if group.name == p.list then
            index, ids = i, group.ids
            for rank, member in ipairs(ids) do
                if member == id then current = rank end
            end
            break
        end
    end
    if action == 'listicles.add' then
        if current then return '{"ok":true}' end
        if not ids then
            ids = {}
            lists[#lists + 1] = {name = p.list, ids = ids}
        end
        local rank = p.rank
        if rank == nil then rank = #ids + 1 end
        if not integer(rank, 1, #ids + 1) then return failure('invalid_rank') end
        table.insert(ids, rank, id)
    elseif action == 'listicles.remove' then
        if not current then return '{"ok":true}' end
        table.remove(ids, current)
        if #ids == 0 then table.remove(lists, index) end
    else
        if not current then return failure('not_a_member') end
        if not integer(p.rank, 1, #ids) then return failure('invalid_rank') end
        table.remove(ids, current)
        table.insert(ids, p.rank, id)
    end
    return save('lists', lists)
end

-- Resolve the entire settings page in one batch, never per membership.
local function titles(p, lists)
    local names, ids = {}, {}
    for _, group in ipairs(lists) do
        for _, id in ipairs(group.ids) do
            if not names[id] then
                ids[#ids + 1] = id
                names[id] = 'Game ' .. encode(id)
            end
        end
    end
    local source = p
    if not p.games then
        source = rpc('games.query', encode({game_ids = ids, fields = {'id', 'name'}, include_hidden = true,
            hide_secondary_duplicates = false}))
    end
    if source and list(source.games) then
        for _, g in ipairs(source.games) do
            if object(g) and names[g.id] and text(g.name, 256) then names[g.id] = g.name end
        end
    end
    return names
end

function ui_resolve(raw)
    local p = decode(raw)
    if p.slot == 'game.context_actions' then return ui(p.slot, 'actions', {actions = actions}) end
    local settings = p.slot == 'settings.listicles'
    if not settings and p.slot ~= 'details.listicles' and p.slot ~= 'details.game-relations'
        and p.slot ~= 'game.badges' then return 'null' end
    local id = game_id(p)
    if not settings and not id then return 'null' end
    local lists = read_lists()
    if not lists or #lists == 0 then return 'null' end
    local names = settings and titles(p, lists)
    local items = {}
    for _, group in ipairs(lists) do
        for rank, member in ipairs(group.ids) do
            if settings or id == member then
                local position = '#' .. encode(rank)
                if p.slot == 'game.badges' then
                    items[#items + 1] = {label = group.name .. ' ' .. position}
                else
                    items[#items + 1] = {title = group.name, subtitle = settings and names[member] or position,
                        meta = settings and position or nil, game_id = member, rank = rank}
                end
            end
        end
    end
    if #items == 0 then return 'null' end
    if p.slot == 'game.badges' then return ui(p.slot, 'badges', {badges = items}) end
    return ui(p.slot, 'list', {items = items})
end
