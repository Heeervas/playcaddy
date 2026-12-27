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
    return string.format('duplicate-finder:%s:%d:%08x%08x', op, #payload, a, b)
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

-- Do not fold a leading pronoun (I Am Alive) or X (Mega Man X).
local romans = {i = '1', ii = '2', iii = '3', iv = '4', v = '5', vi = '6', vii = '7',
    viii = '8', ix = '9', xi = '11', xii = '12', xiii = '13', xiv = '14', xv = '15', xvi = '16'}
local editions = {'game of the year edition', 'game of the year', 'goty edition', 'goty',
    'definitive edition', 'definitive', 'remastered edition', 'remastered', 'directors cut'}

local function title_keys(title)
    if type(title) ~= 'string' or #title > 256 then return end
    local name = title:lower()
    if name:find('[\128-\255]') then
        name = name:gsub('™', ''):gsub('®', ''):gsub('’', ''):gsub('–', ' '):gsub('—', ' ')
    end
    name = name:gsub("'", ''):gsub('[%p%s]+', ' '):gsub('^ ', ''):gsub(' $', '')
    if name == '' then return end
    local base, edition = name, ''
    for _, suffix in ipairs(editions) do
        if name:sub(-#suffix - 1) == ' ' .. suffix then
            base, edition = name:sub(1, -#suffix - 2), suffix
            break
        end
    end
    local words = {}
    for word in base:gmatch('%S+') do
        words[#words + 1] = (#words > 0 and romans[word]) or word
    end
    return table.concat(words, ' '), name, base, edition
end

local function match_title(buckets, title)
    local key, name, base, edition = title_keys(title)
    if not key then return nil end
    local group = buckets[key]
    if not group then
        group = {base = base, edition = edition, names = {}, report = {title = key, game_ids = {}}}
        buckets[key] = group
    end
    local report = group.report
    if group.names[name] then report.exact = true end
    if group.edition ~= edition then report.edition = true end
    if group.base ~= base then report.numeral = true end
    group.names[name] = true
    return report
end

local function scan(p)
    local games, err = snapshot(p)
    if not games then return failure(err) end
    local buckets, by_title, clusters, selected = {}, {}, list(), nil
    for _, game in ipairs(games) do
        -- Identical titles share a report; normalize each spelling only once.
        local title = game.name or game.title
        local report = by_title[title]
        if report then
            report.exact = true
        else
            report = match_title(buckets, title)
            if report then by_title[title] = report end
        end
        if report then
            report.game_ids[#report.game_ids + 1] = game.id
            if #report.game_ids == 2 then clusters[#clusters + 1] = report end
            if game.id == p.game_id then selected = report end
        end
    end
    if p.game_id ~= nil and not selected then return failure('missing_title_or_game') end
    if not save('report', {scanned = #games, clusters = clusters}) then return failure('cache_failed') end
    local similar = list()
    if selected then
        for _, id in ipairs(selected.game_ids) do
            if id ~= p.game_id then similar[#similar + 1] = id end
        end
    end
    return encode({ok = true, scanned = #games, clusters = #clusters, similar = similar})
end

function library_sync(raw) return scan(decode(raw)) end
function job_run(raw) return scan(decode(raw)) end
function action_invoke(raw)
    local p = decode(raw)
    if (p.action or p.action_id or p.id) ~= 'duplicate-finder.scan' then return failure('unknown_action') end
    return scan(p)
end

function ui_resolve(raw)
    local slot = decode(raw).slot
    if slot == 'game.context_actions' then
        return ui(slot, 'actions', {actions = {{id = 'duplicate-finder.scan', label = 'Find similar copies'}}})
    end
    if slot ~= 'settings.duplicate-finder' then return 'null' end
    local result = rpc('kv.get', {key = 'report'})
    local report = type(result) == 'table' and result.value
    local rows = {{label = 'Candidate clusters', value = 'Not scanned'}}
    if type(report) == 'table' and is_list(report.clusters) then
        rows[1].value = encode(#report.clusters)
        for _, cluster in ipairs(report.clusters) do
            local reasons = {}
            for _, reason in ipairs({'exact', 'edition', 'numeral'}) do
                if cluster[reason] then reasons[#reasons + 1] = reason end
            end
            rows[#rows + 1] = {label = cluster.title,
                value = table.concat(reasons, ', ') .. ' ' .. encode(cluster.game_ids)}
        end
    end
    return ui(slot, 'metadata-rows', {rows = rows})
end
