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
    return string.format('metadata-utilities:%s:%d:%08x%08x', op, #payload, a, b)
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
        result = rpc('games.query', {game_id = p.game_id, include_hidden = true, hide_secondary_duplicates = false})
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

local fields = {'genres', 'tags', 'developers', 'publishers', 'series'}
local defaults = {
    genres = {aliases = {RPG = 'Role-Playing'}},
    tags = {blocklist = setmetatable({'Steam Trading Cards', 'Steam Cloud'}, array)}
}

local function clean(s)
    if type(s) ~= 'string' or #s > 256 then return nil end
    return (s:gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', ''))
end

local function compile(rule)
    if type(rule) ~= 'table' or is_list(rule) then return nil end
    for k in pairs(rule) do
        if k ~= 'aliases' and k ~= 'blocklist' then return nil end
    end
    local aliases, blocked = {}, {}
    if rule.aliases ~= nil and (type(rule.aliases) ~= 'table' or is_list(rule.aliases)) then return nil end
    for from, to in pairs(rule.aliases or {}) do
        local source, target = clean(from), clean(to)
        if not source or not target or source == '' or target == '' then return nil end
        -- Canonical spelling wins even if the destination precedes its aliases.
        for _, name in ipairs({source:lower(), target:lower()}) do
            if aliases[name] and aliases[name] ~= target then return nil end
            aliases[name] = target
        end
    end
    if rule.blocklist ~= nil and not is_list(rule.blocklist) then return nil end
    for _, value in ipairs(rule.blocklist or {}) do
        local name = clean(value)
        if not name or name == '' then return nil end
        blocked[name:lower()] = true
    end
    return {aliases = aliases, blocked = blocked}
end

local function rules_for(input)
    if input == nil then
        local saved = rpc('kv.get', {key = 'rules'})
        if type(saved) ~= 'table' then return nil, 'rules_unavailable' end
        input = saved.value
        if input == nil then input = defaults end
    end
    if type(input) ~= 'table' or is_list(input) then return nil, 'invalid_rules' end
    local rules = {}
    for _, field in ipairs(fields) do
        local rule = input[field]
        if rule == nil then rule = defaults[field] or {} end
        rules[field] = compile(rule)
        if not rules[field] then return nil, 'invalid_rules' end
    end
    for key in pairs(input) do
        if not rules[key] then return nil, 'invalid_rules' end
    end
    return rules
end

local function normalize(values, rule)
    if not is_list(values) then return nil end
    local out, seen = list(), {}
    for _, value in ipairs(values) do
        local name = clean(value)
        if not name then return nil end
        local key = name:lower()
        local canonical = rule.aliases[key] or name
        local folded = canonical:lower()
        if key ~= '' and not seen[folded] and not rule.blocked[key] and not rule.blocked[folded] then
            seen[folded] = true
            out[#out + 1] = canonical
        end
    end
    return out
end

local function changed(before, after)
    if #before ~= #after then return true end
    for i, value in ipairs(before) do
        if value ~= after[i] then return true end
    end
    return false
end

local function plan(games, rules, target)
    local patches, scanned, changes = {}, 0, 0
    for _, game in ipairs(games) do
        if not target or target == game.id then
            scanned = scanned + 1
            local patch = {}
            for _, field in ipairs(fields) do
                if game[field] ~= nil then
                    local out = normalize(game[field], rules[field])
                    if not out then return nil, 'invalid_taxonomy' end
                    if changed(game[field], out) then
                        patch[field] = out
                        changes = changes + 1
                    end
                end
            end
            if next(patch) then
                patch.id = game.id
                patches[#patches + 1] = patch
            end
        end
    end
    if target and scanned == 0 then return nil, 'missing_game' end
    return patches, {scanned = scanned, changed = #patches, fields = changes, game_id = target}
end

local function run(p, apply)
    if p.dry_run ~= nil and type(p.dry_run) ~= 'boolean' then return failure('invalid_dry_run') end
    if p.game_id ~= nil and not valid_id(p.game_id) then return failure('invalid_game') end
    local rules, err = rules_for(p.rules)
    if not rules then return failure(err) end
    local games, reason = snapshot(p)
    if not games then return failure(reason) end
    local patches, summary = plan(games, rules, p.game_id)
    if not patches then return failure(summary) end
    if not apply then
        if not save('preview', summary) then return failure('cache_failed') end
    else
        for first = 1, #patches, 8 do
            local batch = {}
            for i = first, math.min(first + 7, #patches) do batch[#batch + 1] = patches[i] end
            local result = rpc('games.propose', {games = batch}, 'propose')
            if not result then
                return encode({ok = false, error = 'proposal_failed', proposed = first - 1})
            end
        end
    end
    summary.ok, summary.dry_run, summary.proposed = true, not apply, apply and #patches or 0
    return encode(summary)
end

function library_sync(raw) return run(decode(raw), false) end
function job_run(raw)
    local p = decode(raw)
    return run(p, p.dry_run == false)
end
function action_invoke(raw)
    local p = decode(raw)
    local action = p.action or p.action_id or p.id
    if action == 'metadata-utilities.preview' then return run(p, false) end
    if action == 'metadata-utilities.apply' then return run(p, p.dry_run ~= true) end
    return failure('unknown_action')
end

function ui_resolve(raw)
    local slot = decode(raw).slot
    if slot == 'game.context_actions' then
        return ui(slot, 'actions', {actions = {
            {id = 'metadata-utilities.preview', label = 'Preview metadata cleanup'},
            {id = 'metadata-utilities.apply', label = 'Propose metadata cleanup'}}})
    end
    if slot ~= 'settings.metadata-utilities' then return 'null' end
    local result = rpc('kv.get', {key = 'preview'})
    local summary = type(result) == 'table' and result.value
    local rows = {{label = 'Rules', value = 'Aliases, merges and blocklists by field'}}
    if type(summary) == 'table' then
        rows[2] = {label = 'Preview · games changed / scanned',
            value = encode(summary.changed) .. ' / ' .. encode(summary.scanned)}
        rows[3] = {label = 'Fields changed', value = encode(summary.fields)}
    end
    return ui(slot, 'metadata-rows', {rows = rows})
end
