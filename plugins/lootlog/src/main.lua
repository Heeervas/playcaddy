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

local symbols = {EUR = '€', USD = '$', GBP = '£'}
local tags = {purchase = true, free = true, bundle = true, subscription = true}
local function money(cents, currency)
    return (symbols[currency] or currency .. ' ') .. string.format('%d.%02d', math.floor(cents / 100), cents % 100)
end

local function rate(cents, currency, seconds)
    if integer(seconds, 1, 9007199254740991) then
        return money(math.floor(cents * 3600 / seconds + 0.5), currency) .. '/h'
    end
end

local function date(s)
    if type(s) ~= 'string' then return false end
    local y, m, d = s:match('^(%d%d%d%d)%-(%d%d)%-(%d%d)$')
    if not y then return false end
    y, m, d = tonumber(y), tonumber(m), tonumber(d)
    local leap = y % 4 == 0 and (y % 100 ~= 0 or y % 400 == 0)
    local days = {31, leap and 29 or 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31}
    return y > 0 and days[m] and d > 0 and d <= days[m]
end

-- A single compact ledger keeps currency totals and replacements atomic.
-- Each row is [game_id, cents, currency, store, purchase_date, tag].
local function valid(r)
    return valid_id(r[1]) and integer(r[2], 0, 100000000) and type(r[3]) == 'string'
        and r[3]:match('^[A-Z][A-Z][A-Z]$') and text(r[4], 64) and date(r[5])
        and tags[r[6]] and (r[6] ~= 'free' or r[2] == 0)
end

local function ledger()
    local reply = get('ledger')
    if not reply then return nil end
    if reply.value == nil then return setmetatable({}, array), {} end
    local rows = reply.value
    if not list(rows) then return nil end
    local index = {}
    for i, row in ipairs(rows) do
        if not list(row) or not valid(row) or index[row[1]] then return nil end
        index[row[1]] = i
    end
    return rows, index
end

function action_invoke(raw)
    local p = decode(raw)
    if (p.action or p.action_id or p.id) ~= 'lootlog.record' then return failure('unknown_action') end
    if p.price_cents ~= nil and p.price_paid ~= nil then return failure('ambiguous_price') end
    local cents = p.price_cents
    if cents == nil and type(p.price_paid) == 'number' then
        if p.price_paid < 0 or p.price_paid > 1000000 then return failure('invalid_price') end
        cents = math.floor(p.price_paid * 100 + 0.5)
        if math.abs(p.price_paid * 100 - cents) > 0.000001 then return failure('invalid_price') end
    end
    if p.tag == nil then p.tag = 'purchase' end
    local row = {game_id(p), cents, p.currency, p.store, p.purchase_date, p.tag}
    if not valid(row) then return failure('invalid_purchase') end
    local rows, index = ledger()
    if not rows then return failure('ledger_unavailable') end
    rows[index[row[1]] or #rows + 1] = row
    return save('ledger', rows)
end

local function playtimes(p, ids)
    local times = {}
    if #ids == 1 then
        local seconds = p.effective_playtime_s or (p.game and p.game.effective_playtime_s)
        if integer(seconds, 0, 9007199254740991) then return {[ids[1]] = seconds} end
    end
    local source = p
    if not source.games then
        source = rpc('games.query', encode({game_ids = ids, include_hidden = true,
            hide_secondary_duplicates = false, fields = {'id', 'effective_playtime_s'}}))
    end
    if source and list(source.games) then
        for _, g in ipairs(source.games) do
            if object(g) and valid_id(g.id) and integer(g.effective_playtime_s, 0, 9007199254740991) then
                times[g.id] = g.effective_playtime_s
            end
        end
    end
    return times
end

local function totals(p, ledger_rows)
    local ids, groups, rows = {}, {}, {}
    for i, r in ipairs(ledger_rows) do ids[i] = r[1] end
    local times = playtimes({games = p.games}, ids)
    for _, r in ipairs(ledger_rows) do
        local currency = r[3]
        local group = groups[currency]
        if not group then
            group = {cents = 0, seconds = 0, label = currency}
            groups[currency] = group
            rows[#rows + 1] = group
        end
        group.cents = group.cents + r[2]
        if times[r[1]] == nil then group.incomplete = true end
        group.seconds = group.seconds + (times[r[1]] or 0)
    end
    for i, group in ipairs(rows) do
        local hourly = not group.incomplete and rate(group.cents, group.label, group.seconds)
        rows[i] = {label = group.label,
            value = money(group.cents, group.label) .. ' spent · ' .. (hourly or 'Cost/hour unavailable')}
    end
    return ui(p.slot, 'metadata-rows', {rows = rows})
end

function ui_resolve(raw)
    local p = decode(raw)
    if p.slot == 'game.context_actions' then
        return ui(p.slot, 'actions', {actions = {{id = 'lootlog.record', label = 'Record purchase / cost'}}})
    end
    local settings = p.slot == 'settings.lootlog'
    if not settings and p.slot ~= 'game.badges' and p.slot ~= 'details.details' then return 'null' end
    local id = game_id(p)
    if not settings and not id then return 'null' end
    local rows, index = ledger()
    if not rows or #rows == 0 then return 'null' end
    if settings then return totals(p, rows) end
    local r = rows[index[id]]
    if not r then return 'null' end
    local cost = r[6] == 'free' and 'Free' or money(r[2], r[3])
    local hourly = r[6] ~= 'free' and rate(r[2], r[3], playtimes(p, {r[1]})[r[1]])
    if p.slot == 'game.badges' then return ui(p.slot, 'badges', {badges = {{label = hourly or cost}}}) end
    local details = {{label = 'Paid', value = cost}, {label = 'Store', value = sanitize(r[4])},
        {label = 'Acquired', value = r[5] .. ' · ' .. r[6]}}
    if hourly then details[4] = {label = 'Cost/hour', value = hourly} end
    return ui(p.slot, 'metadata-rows', {rows = details})
end
