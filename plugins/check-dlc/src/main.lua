-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local null, array = {}, {}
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
    local function value(depth, keep_nulls)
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
                        -- Steam data with an explicit null field is not an empty catalog.
                        local v = value(depth + 1, key == 'data')
                        if keep_nulls or v ~= null then result[key] = v end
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
    return string.format('check-dlc:%s:%d:%08x%08x', op, #payload, a, b)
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
    if type(result) == 'table' and (result.error or result.ok == false) then
        -- Some transports mark non-2xx as failed but still include the status.
        local status = result.status_code or result.status
        if method ~= 'http.request' or not status or status == 200 then return nil end
    end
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

function library_sync() return 'null' end

local stores = {steam = true, gog = true, epic = true}
-- The RPC envelope's plugin_id names us, not the game's provider.
local dispatch_sources = {'primary_source', 'store', 'source'}
local game_sources = {'primary_source', 'store', 'source', 'plugin_id'}
local product_fields = {steam_app_id = 'steam', steam_appid = 'steam', appid = 'steam',
    gog_product_id = 'gog', gog_id = 'gog', epic_id = 'epic', store_game_id = true, external_id = true}

local function product_id(store, value)
    if valid_id(value) then return encode(value) end
    if type(value) ~= 'string' or #value > 128 then return nil end
    if store == 'epic' then return value:match('^[%w_%-]+$') end
    if #value <= 16 then return value:match('^[1-9]%d*$') end
end

-- All supplied source claims must agree. Neither a numeric ID nor an appid
-- field by itself establishes provenance. Never use a library ID as a store ID.
local function identify(p)
    if p.game ~= nil and (type(p.game) ~= 'table' or is_list(p.game)) then return nil end
    if p.game_id ~= nil and not valid_id(p.game_id) then return nil end
    local game = p.game or {}
    local id = p.game_id or game.id
    if not valid_id(id) or (game.id ~= nil and game.id ~= id) then return nil end
    local records = {p, game}
    for _, owner in ipairs({p, game}) do
        if owner.sources ~= nil then
            if not is_list(owner.sources) then return nil end
            for _, source in ipairs(owner.sources) do
                if type(source) ~= 'table' or source == null or is_list(source) then return nil end
                if source.game_id ~= nil and source.game_id ~= id then return nil end
                records[#records + 1] = source
            end
        end
    end
    local store, product
    for _, record in ipairs(records) do
        for _, key in ipairs(record == p and dispatch_sources or game_sources) do
            if record[key] ~= nil then
                if type(record[key]) ~= 'string' then return nil end
                local name = record[key]:lower():gsub('%-library$', '')
                if not stores[name] or (store and store ~= name) then return nil end
                store = name
            end
        end
    end
    if not store then return nil end
    for _, record in ipairs(records) do
        for key, value in pairs(record) do
            local provider = product_fields[key]
            if provider then
                if provider ~= true and provider ~= store then return nil end
                local current = product_id(store, value)
                if not current or (product and current ~= product) then return nil end
                product = current
            end
        end
    end
    if not product then return nil end
    return {game_id = id, store = store, product = product,
        key = store .. ':' .. product .. ':' .. encode(id), game = p.game or p}
end

local function resolve(p)
    -- An ID-only dispatch needs a broker record. Never fill in missing or
    -- contradictory supplied provenance by silently switching stores.
    if p.game ~= nil or p.sources ~= nil or not valid_id(p.game_id) then return identify(p) end
    for _, key in ipairs(dispatch_sources) do
        if p[key] ~= nil then return identify(p) end
    end
    for key in pairs(product_fields) do
        if p[key] ~= nil then return identify(p) end
    end
    local result = rpc('games.query', {game_id = p.game_id, include_hidden = true, hide_secondary_duplicates = false})
    if type(result) ~= 'table' or not is_list(result.games) or result.has_more or result.truncated then return nil end
    local found
    for _, game in ipairs(result.games) do
        if type(game) == 'table' and game.id == p.game_id then
            if found then return nil end
            found = game
        end
    end
    if found then return identify({game = found}) end
end

local function response_body(body)
    if is_list(body) then
        local chars = {}
        for i, b in ipairs(body) do
            if type(b) ~= 'number' or b % 1 ~= 0 or b < 0 or b > 255 then return nil end
            chars[i] = string.char(b)
        end
        body = table.concat(chars)
    end
    if type(body) == 'string' then
        local ok, parsed = pcall(decode, body)
        if not ok then return nil end
        body = parsed
    end
    if type(body) == 'table' and body ~= null then return body end
end

local function catalog(ref)
    if ref.store == 'epic' then return ref.game.available_dlc, 'missing_local_catalog' end
    local url = 'https://store.steampowered.com/api/appdetails?appids=' .. ref.product .. '&filters=dlc'
    if ref.store == 'gog' then
        url = 'https://api.gog.com/products/' .. ref.product .. '?expand=downloads,related_products'
    end
    local response = rpc('http.request', {url = url})
    if type(response) ~= 'table' then return nil, 'request_failed' end
    local status = response.status_code or response.status
    if status == 429 then return nil, 'rate_limited' end
    if status ~= 200 then return nil, 'http_error' end
    local body = response_body(response.body)
    if not body then return nil, 'invalid_response' end
    if ref.store == 'steam' then
        local entry = body[ref.product]
        if type(entry) ~= 'table' or entry.success ~= true or type(entry.data) ~= 'table' then
            return nil, 'invalid_response'
        end
        local app = entry.data.steam_appid
        if app ~= nil and product_id('steam', app) ~= ref.product then return nil, 'wrong_product' end
        if next(entry.data) == nil then return setmetatable({}, array) end
        return entry.data.dlc, 'missing_catalog'
    end
    if product_id('gog', body.id) ~= ref.product then return nil, 'wrong_product' end
    if body.expanded_dlcs then return body.expanded_dlcs end
    if body.dlcs then return body.dlcs end
    local related = body.related_products
    if is_list(related) then
        -- A related game or bundle is not necessarily a DLC. Require an
        -- explicit classification instead of silently reporting a false zero.
        local dlcs = setmetatable({}, array)
        for _, item in ipairs(related) do
            if type(item) ~= 'table' or (item.is_dlc == nil and type(item.type) ~= 'string') then
                return nil, 'invalid_catalog'
            end
            if item.is_dlc == true or item.type == 'dlc' then dlcs[#dlcs + 1] = item end
        end
        return dlcs
    end
    if type(related) == 'table' then return related.dlcs or related.dlc, 'missing_catalog' end
    return nil, 'missing_catalog'
end

local function collect(set, items, store)
    if not is_list(items) then return false end
    for _, item in ipairs(items) do
        local value = item
        if type(item) == 'table' then
            if item.store ~= nil and item.store ~= store then return false end
            value = item.id or item.appid
        end
        local id = product_id(store, value)
        if not id then return false end
        set[id] = true
    end
    return true
end

local function check(p)
    local ref = resolve(p)
    if not ref then return failure('invalid_provenance') end
    local items, reason = catalog(ref)
    if not items then return failure(reason) end
    local available, owned = {}, {}
    if not collect(available, items, ref.store) then return failure('invalid_catalog') end
    local result = rpc('kv.get', {key = 'ownership:' .. ref.key})
    if type(result) ~= 'table' then return failure('ownership_unavailable') end
    local saved = result.value
    if saved == nil then saved = {} end
    if type(saved) ~= 'table' or is_list(saved) then return failure('invalid_ownership') end
    for _, source in ipairs({ref.game, saved}) do
        for _, key in ipairs({'owned_dlc', 'installed_dlc', 'owned_dlc_ids', 'installed_dlc_ids'}) do
            if source[key] ~= nil and not collect(owned, source[key], ref.store) then
                return failure('invalid_ownership')
            end
        end
    end
    local total, count = 0, 0
    for id in pairs(available) do
        if id ~= ref.product then
            total = total + 1
            if owned[id] then count = count + 1 end
        end
    end
    local status = {game_id = ref.game_id, store = ref.store, product = ref.product,
        total = total, owned = count, unowned = total - count}
    if not save('status:' .. ref.key, status) then return failure('cache_failed') end
    status.ok = true
    return encode(status)
end

function metadata_resolve(raw) return check(decode(raw)) end
function job_run(raw) return check(decode(raw)) end
function action_invoke(raw)
    local p = decode(raw)
    if (p.action or p.action_id or p.id) ~= 'check-dlc.check' then return failure('unknown_action') end
    return check(p)
end

local function count(n) return n == 0 or valid_id(n) end

function ui_resolve(raw)
    local p = decode(raw)
    if p.slot == 'settings.check-dlc' then
        return ui(p.slot, 'metadata-rows', {rows = {{label = 'Steam / GOG', value = 'Check on demand'},
            {label = 'Epic', value = 'Local DLC metadata only'}}})
    end
    if p.slot ~= 'game.context_actions' and p.slot ~= 'details.check-dlc' and p.slot ~= 'game.badges' then
        return 'null'
    end
    local ref = resolve(p)
    if not ref then return 'null' end
    if p.slot == 'game.context_actions' then
        return ui(p.slot, 'actions', {actions = {{id = 'check-dlc.check', label = 'Check DLCs'}}})
    end
    local result = rpc('kv.get', {key = 'status:' .. ref.key})
    local v = type(result) == 'table' and result.value
    if type(v) ~= 'table' or v.store ~= ref.store or v.product ~= ref.product or v.game_id ~= ref.game_id
        or not count(v.total) or not count(v.owned) or not count(v.unowned) or v.owned + v.unowned ~= v.total then
        return 'null'
    end
    local ratio = encode(v.owned) .. '/' .. encode(v.total)
    if p.slot == 'game.badges' then
        return ui(p.slot, 'badges', {badges = {{label = 'DLC ' .. ratio}}})
    end
    return ui(p.slot, 'metadata-rows', {title = 'DLC Status', rows = {
        {label = 'Owned', value = ratio}, {label = 'Unowned', value = encode(v.unowned)}}})
end
