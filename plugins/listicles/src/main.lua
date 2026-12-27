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

local sub, find, byte, match = string.sub, string.find, string.byte, string.match
local function decode(s)
    assert(type(s) == 'string' and #s <= 65536)
    local pos = 1
    local function skip_space()
        pos = find(s, '[^ \r\n\t]', pos) or #s + 1
        return sub(s, pos, pos)
    end
    local function hex()
        local h = assert(match(s, '^%x%x%x%x', pos))
        pos = pos + 4
        return tonumber(h, 16)
    end
    local function quoted()
        local parts
        pos = pos + 1
        while true do
            local stop = assert(find(s, '["\\%z\1-\31]', pos))
            local part = sub(s, pos, stop - 1)
            pos = stop + 1
            local c = sub(s, stop, stop)
            if c == '"' and not parts then return part end
            parts = parts or {}
            parts[#parts + 1] = part
            if c == '"' then return table.concat(parts) end
            assert(c == '\\')
            local esc = sub(s, pos, pos)
            pos = pos + 1
            if esc == 'u' then
                local n = hex()
                if n >= 55296 and n <= 56319 then
                    assert(sub(s, pos, pos + 1) == '\\u')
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
        local c = sub(s, pos, pos)
        if c <= ' ' then c = skip_space() end
        if c == '"' then
            local plain, next_pos = match(s, '^"([^"\\%z\1-\31]*)"()', pos)
            if not next_pos then return quoted() end
            pos = next_pos
            return plain
        end
        if c == '{' or c == '[' then
            local result, close = {}, c == '{' and '}' or ']'
            local is_object, null_keys = c == '{', nil
            if not is_object then setmetatable(result, array) end
            pos = pos + 1
            local first = sub(s, pos, pos)
            if first <= ' ' then first = skip_space() end
            if first ~= close then
                while true do
                    if is_object then
                        -- Compact field names include the colon in one scan. Escaped
                        -- keys and spaced JSON still use the full string parser.
                        local key, digits, next_pos = match(s, '^"([%w_]+)":(%d*)()', pos)
                        if next_pos then
                            pos = next_pos
                        else
                            assert(skip_space() == '"')
                            key = quoted()
                            assert(skip_space() == ':')
                            pos = pos + 1
                        end
                        assert(result[key] == nil and depth < 16)
                        -- Compact counters and IDs dominate library snapshots.
                        local v
                        if next_pos and digits ~= '' then
                            local suffix = byte(s, pos)
                            if suffix == 44 or suffix == 125 then -- comma or closing brace
                                assert(#digits == 1 or byte(digits) ~= 48)
                                v = assert(tonumber(digits))
                                assert(v < math.huge)
                            else
                                -- A fraction or exponent needs the full number grammar.
                                pos = pos - #digits
                            end
                        end
                        if v == nil then v = value(depth + 1) end
                        result[key] = v
                        if v == null then
                            null_keys = null_keys or {}
                            null_keys[#null_keys + 1] = key
                        end
                    else
                        result[#result + 1] = value(depth + 1)
                    end
                    local sep = sub(s, pos, pos)
                    if sep <= ' ' then sep = skip_space() end
                    if sep == close then break end
                    assert(sep == ',')
                    pos = pos + 1
                end
            end
            pos = pos + 1
            -- Keep nulls until duplicate-key validation finishes.
            if null_keys then
                for _, key in ipairs(null_keys) do result[key] = nil end
            end
            return result
        end
        local token = assert(match(s, '^[%w%.%+%-]+', pos))
        pos = pos + #token
        if token == 'null' then return null end
        if token == 'true' then return true end
        if token == 'false' then return false end
        -- Lua's tonumber also accepts hex, leading plus and incomplete decimals.
        local mantissa = token:match('^([^eE]+)[eE][+-]?%d+$') or token
        assert(not mantissa:match('^%-?0%d'))
        assert(mantissa:match('^%-?%d+$') or mantissa:match('^%-?%d+%.%d+$'))
        local n = assert(tonumber(token))
        assert(math.abs(n) < math.huge)
        return n
    end
    local result = value(0)
    assert(skip_space() == '')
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
        local part = byte(raw, i)
        a = (a * 257 + part) % 2147483647
        b = (b * 263 + part) % 2147483629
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

-- Sanitize display copies only, never KV identities. Remove controls before
-- matching schemes so a split prefix cannot reappear after filtering.
local function sanitize(s, multiline)
    s = s:gsub(multiline and '[%z\1-\9\11-\31\127]' or '[%z\1-\31\127]', '')
    s = s:gsub('<', '('):gsub('>', ')')
    if s:find(':', 1, true) then
        s = s:gsub('[jJ][aA][vV][aA][sS][cC][rR][iI][pP][tT]:', 'javascript_')
        s = s:gsub('[vV][bB][sS][cC][rR][iI][pP][tT]:', 'vbscript_')
        s = s:gsub('[dD][aA][tT][aA]:[tT][eE][xX][tT]/[hH][tT][mM][lL]', 'data_text_html')
    end
    return s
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
        if not object(group) or not text(group.name, 80) or names[group.name]
            or not list(group.ids) or #group.ids == 0 then return nil end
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
    local names, ids = {}, setmetatable({}, array)
    for _, group in ipairs(lists) do
        for _, id in ipairs(group.ids) do
            if not names[id] then
                ids[#ids + 1] = id
                names[id] = 'Game ' .. encode(id)
            end
        end
    end
    if #ids == 0 then return names end
    local source = p
    if not p.games then
        source = rpc('games.query', encode({game_ids = ids, fields = {'id', 'name'}, include_hidden = true,
            hide_secondary_duplicates = false}))
    end
    if source and list(source.games) then
        for _, g in ipairs(source.games) do
            if object(g) and names[g.id] and text(g.name, 256) then names[g.id] = sanitize(g.name) end
        end
    end
    return names
end

function ui_resolve(raw)
    local p = decode(raw)
    if p.slot == 'game.context_actions' then return ui(p.slot, 'actions', {actions = actions}) end
    local settings = p.slot == 'settings.listicles'
    if not settings and p.slot ~= 'details.game-relations'
        and p.slot ~= 'game.badges' then return 'null' end
    local id = game_id(p)
    if not settings and not id then return 'null' end
    local lists = read_lists()
    if not lists or #lists == 0 then return 'null' end
    local names = settings and titles(p, lists)
    local items = {}
    for _, group in ipairs(lists) do
        local title = sanitize(group.name)
        for rank, member in ipairs(group.ids) do
            if settings or id == member then
                local position = '#' .. encode(rank)
                if p.slot == 'game.badges' then
                    items[#items + 1] = {label = title .. ' ' .. position}
                else
                    items[#items + 1] = {title = title, subtitle = settings and names[member] or position,
                        meta = settings and position or nil, game_id = member, rank = rank}
                end
            end
        end
    end
    if #items == 0 then return 'null' end
    if p.slot == 'game.badges' then return ui(p.slot, 'badges', {badges = items}) end
    return ui(p.slot, 'list', {items = items})
end
