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

local function valid_moods(moods)
    if not list(moods) or #moods > 8 then return false end
    for _, tag in ipairs(moods) do
        if not text(tag, 32) then return false end
    end
    return true
end

local function valid_entry(e)
    return object(e) and text(e.text, 1024) and text(e.id, 64) and (e.date == nil or text(e.date, 32))
end

local function read_notes(id)
    local reply = get('notes:' .. encode(id))
    if not reply then return nil end
    if reply.value == nil then return {journal = setmetatable({}, array)} end
    local n = reply.value
    if not object(n) or not list(n.journal) or (n.score ~= nil and not integer(n.score, 1, 10))
        or (n.note ~= nil and not text(n.note, 2048)) or (n.moods ~= nil and not valid_moods(n.moods)) then return nil end
    for _, entry in ipairs(n.journal) do
        if not valid_entry(entry) then return nil end
    end
    return n
end

function action_invoke(raw)
    local p = decode(raw)
    if (p.action or p.action_id or p.id) ~= 'mindgame.save' then return failure('unknown_action') end
    local id = game_id(p)
    if not id then return failure('invalid_game') end
    if p.note == nil and p.score == nil and p.moods == nil and p.entry == nil then return failure('missing_update') end
    if p.note ~= nil and p.note ~= '' and not text(p.note, 2048) then return failure('invalid_note') end
    if p.moods ~= nil and not valid_moods(p.moods) then return failure('invalid_moods') end
    if p.score ~= nil and not integer(p.score, 1, 10) then return failure('invalid_score') end
    local n = read_notes(id)
    if not n then return failure('notes_unavailable') end
    if p.entry ~= nil then
        if not valid_entry(p.entry) then return failure('invalid_entry') end
        for _, old in ipairs(n.journal) do
            if old.id == p.entry.id then
                if old.text ~= p.entry.text or old.date ~= p.entry.date then return failure('entry_conflict') end
                return '{"ok":true}' -- A retried append must not replay old edits.
            end
        end
        n.journal[#n.journal + 1] = {id = p.entry.id, text = p.entry.text, date = p.entry.date}
    end
    if p.note ~= nil then n.note = p.note ~= '' and p.note or nil end
    n.moods = p.moods or n.moods
    n.score = p.score or n.score
    return save('notes:' .. encode(id), n)
end

function ui_resolve(raw)
    local p = decode(raw)
    if p.slot == 'game.context_actions' or p.slot == 'settings.mindgame' then
        return ui(p.slot, 'actions', {actions = {{id = 'mindgame.save', label = 'Add personal note'}}})
    end
    if p.slot ~= 'details.mindgame' and p.slot ~= 'details.notes' then return 'null' end
    local id = game_id(p)
    local n = id and read_notes(id)
    if not n then return 'null' end
    local rows = {}
    if n.note then rows[#rows + 1] = {label = 'Note', value = n.note} end
    if n.score then rows[#rows + 1] = {label = 'My review', value = encode(n.score) .. '/10'} end
    if n.moods and #n.moods > 0 then rows[#rows + 1] = {label = 'Mood', value = table.concat(n.moods, ' · ')} end
    for i = #n.journal, 1, -1 do
        local e = n.journal[i]
        rows[#rows + 1] = {label = e.date or 'Journal', value = e.text}
    end
    if #rows == 0 then return 'null' end
    return ui(p.slot, 'metadata-rows', {rows = rows})
end
