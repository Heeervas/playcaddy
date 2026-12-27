-- Protocol v1 JSON strings. A forward cursor, bounded nesting and no module loader.
local null, array = {}, {}
local escapes = {['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t'}
local ESC_MAP = {[string.char(127)] = '\\u007f', ['"'] = '\\"', ['\\'] = '\\\\'}
for i = 0, 31 do ESC_MAP[string.char(i)] = string.format('\\u%04x', i) end

local function object(v)
    return type(v) == 'table' and v ~= null and not getmetatable(v)
end

local function list(v)
    return type(v) == 'table' and getmetatable(v) == array
end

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
        local c = s:byte(pos)
        if c and c <= 32 then
            pos = s:find('[^ \r\n\t]', pos) or #s + 1
            return s:byte(pos)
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
            local stop = assert(s:find('["\\%c]', pos))
            local text = s:sub(pos, stop - 1)
            pos = stop + 1
            if s:byte(stop) == 34 then
                if not parts then return text end
                parts[#parts + 1] = text
                return table.concat(parts)
            end
            assert(s:byte(stop) == 92)
            parts = parts or {}
            parts[#parts + 1] = text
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
        if c == 34 then return quoted() end
        if c == 123 or c == 91 then -- object or array
            local result, close = {}, c == 123 and 125 or 93
            local seen = c == 123 and {}
            if not seen then setmetatable(result, array) end
            pos = pos + 1
            if peek() ~= close then
                while true do
                    if seen then
                        assert(peek() == 34)
                        local k = quoted()
                        assert(not seen[k] and peek() == 58)
                        seen[k] = true
                        pos = pos + 1
                        local v = value(depth + 1)
                        if v ~= null then result[k] = v end
                    else
                        -- The PC SIGL has hundreds of these small, identical objects.
                        local id, after = s:match('^{"id":"([A-Z0-9]+)"}()', pos)
                        if id then
                            result[#result + 1] = {id = id}
                            pos = after
                        else
                            result[#result + 1] = value(depth + 1)
                        end
                    end
                    local sep = peek()
                    if sep == close then break end
                    assert(sep == 44)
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
        assert(#token <= 32 and not token:match('^%-?0%d'))
        local mantissa = token:gsub('[eE][+-]?%d+$', '')
        assert(mantissa:match('^%-?%d+$') or mantissa:match('^%-?%d+%.%d+$'))
        local n = assert(tonumber(token))
        assert(math.abs(n) < math.huge)
        return n
    end
    local result = value(0)
    assert(not peek())
    return result
end

local function encode(v)
    if v == nil or v == null then return 'null' end
    if type(v) == 'string' then return '"' .. v:gsub('["\\%c]', ESC_MAP) .. '"' end
    if type(v) == 'number' then return string.format('%.0f', v) end
    if type(v) == 'boolean' then return tostring(v) end
    local out = {}
    if #v > 0 or list(v) then
        for i, item in ipairs(v) do out[i] = encode(item) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    for k, item in pairs(v) do out[#out + 1] = encode(k) .. ':' .. encode(item) end
    return '{' .. table.concat(out, ',') .. '}'
end

-- Non-secret retry identity. Hash canonical fields, not unordered table iteration.
local function digest(s)
    local a, b = #s, 17
    local padded = s .. '\0\0\0'
    for i = 1, #s, 4 do
        local w, x, y, z = padded:byte(i, i + 3)
        local word = ((w * 256 + x) * 256 + y) * 256 + z
        a = (a * 65537 + word) % 2147483647
        b = (b * 65539 + word) % 2147483629
    end
    return string.format('%08x%08x', a, b)
end

local function rpc(method, args)
    local ok, raw = pcall(host_call, method, type(args) == 'string' and args or encode(args))
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if not parsed or not object(result) then return nil end
    if method ~= 'http.request' and (result.error or result.ok == false) then return nil end
    return result
end

local function failure(reason, status, quota)
    return encode({ok = false, error = reason, status_code = status, quota = quota})
end

local function integer(n)
    return type(n) == 'number' and n >= 0 and n <= 9007199254740991 and n % 1 == 0
end

local function game_id(p)
    if p.game ~= nil and not object(p.game) then return nil end
    local nested = p.game and p.game.id
    if nested and p.game_id and p.game_id ~= nested then return nil end
    local id = p.game_id or nested
    if integer(id) and id > 0 then return id end
end

local function lookup(id)
    local result = rpc('games.query', {game_id = id, include_hidden = true, hide_secondary_duplicates = false})
    if result and list(result.games) then
        for _, game in ipairs(result.games) do
            if object(game) and game.id == id then return game end
        end
    end
end

local function body_json(body)
    if list(body) and type(body[1]) == 'number' then
        local bytes = {}
        for i, n in ipairs(body) do
            if not integer(n) or n > 255 then return nil end
            bytes[i] = string.char(n)
        end
        body = table.concat(bytes)
    end
    if type(body) == 'string' then
        local ok, data = pcall(decode, body)
        if not ok then return nil end
        body = data
    end
    if object(body) or list(body) then return body end
end

local function response(reply, quota)
    if not reply then return nil, failure('request_failed') end
    local code = reply.status_code or reply.status
    if not integer(code) then return nil, failure('invalid_response') end
    if code == 429 then return nil, failure('rate_limited', code, quota) end
    if code >= 500 and code < 600 then return nil, failure('server_error', code, quota) end
    if code ~= 200 then return nil, failure('http_error', code, quota) end
    local data = body_json(reply.body)
    if not data or reply.error or reply.ok == false then return nil, failure('invalid_response') end
    return data
end

local function ui(slot, component, payload)
    return encode({slot = slot, component = component, payload = payload})
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end

-- Microsoft PC lists: membership is authoritative, the other two are overlays.
local PC = '609d944c-d395-4c0a-9ea4-e9f39b52c1ad'
local LEAVING = 'cc7fc951-d00f-410e-9e02-5e4628e04163'
local EA = '1d33fbb9-b895-4732-a8ca-a55c8b99fa2c'

local function valid_product(id)
    return type(id) == 'string' and #id == 12 and not id:find('[^A-Z0-9]')
end

local function product(p)
    local game = p.game
    if game ~= nil and not object(game) then return nil end
    local id = p.product_id or (game and game.product_id)
    if not id and game_id(p) then
        game = lookup(game_id(p))
        id = game and game.product_id
    end
    if valid_product(id) then return id end
end

local function get(url)
    return response(rpc('http.request', {url = url, timeout_ms = 15000, max_response_bytes = 49152}))
end

local function catalog(sigl, market)
    local rows, err = get('https://catalog.gamepass.com/sigls/v2?id=' .. sigl .. '&language=en-US&market=' .. market)
    if not rows then return nil, err end
    if not list(rows) then return nil, failure('invalid_catalog') end
    local ids = {}
    for i, row in ipairs(rows) do
        if not object(row) then return nil, failure('invalid_catalog') end
        if valid_product(row.id) then
            ids[#ids + 1] = row.id
        elseif i ~= 1 or row.siglId ~= sigl then
            return nil, failure('invalid_catalog')
        end
    end
    if sigl == PC and #ids == 0 then return nil, failure('empty_catalog') end
    return ids
end

local function contains(ids, id)
    return type(ids) == 'string' and ids:find(',' .. id .. ',', 1, true) ~= nil
end

local function status(snapshot, id)
    if not object(snapshot) or not contains(snapshot.included, id) then return nil end
    return {included = true, leaving_soon = contains(snapshot.leaving_soon, id),
        ea_play = contains(snapshot.ea_play, id)}
end

local function pack(ids) return ',' .. table.concat(ids, ',') .. ',' end

local function refresh(market)
    local pc, err = catalog(PC, market)
    if not pc then return nil, err end
    local leaving, reason = catalog(LEAVING, market)
    if not leaving then return nil, reason end
    local ea, problem = catalog(EA, market)
    if not ea then return nil, problem end
    -- One replacement removes stale membership without a write per title.
    local key = 'catalog:' .. market
    local snapshot = {included = pack(pc), leaving_soon = pack(leaving), ea_play = pack(ea)}
    local token = digest(key .. snapshot.included .. ':' .. snapshot.leaving_soon .. ':' .. snapshot.ea_play)
    -- Packed strings contain only validated ASCII product IDs and commas. Avoid
    -- escaping every byte of the entire catalog again in the metered VM.
    local write = string.format('{"key":"%s","idempotency_key":"%s","value":{"included":"%s","leaving_soon":"%s","ea_play":"%s"}}',
        key, token, snapshot.included, snapshot.leaving_soon, snapshot.ea_play)
    if not rpc('kv.set', write) then
        return nil, failure('cache_failed')
    end
    return snapshot, nil, pc
end

local function cached(market)
    local result = rpc('kv.get', {key = 'catalog:' .. market})
    return result and result.value
end

local function propose(id, market)
    -- An exact, unfiltered existence check plus insert-only semantics at the writer.
    local existing = rpc('games.query', {product_id = id, include_hidden = true, hide_secondary_duplicates = false})
    if not existing or not list(existing.games) or existing.has_more then return failure('query_failed') end
    if #existing.games ~= 0 then return '{"ok":true,"proposed":false,"reason":"already_in_library"}' end
    local data, err = get('https://displaycatalog.mp.microsoft.com/v7.0/products?bigIds=' .. id ..
        '&market=' .. market .. '&languages=en-US&fieldsTemplate=Browse')
    if not data then return err end
    local item = list(data.Products) and data.Products[1]
    local info = object(item) and item.ProductId == id and list(item.LocalizedProperties) and item.LocalizedProperties[1]
    local title = object(info) and info.ProductTitle
    if type(title) ~= 'string' or #title > 256 or not title:find('%S') or title:find('[%c<>]') then
        return failure('invalid_product')
    end
    local lower = title:lower()
    if lower:find('javascript:', 1, true) or lower:find('vbscript:', 1, true)
        or lower:find('data:text/html', 1, true) then
        return failure('invalid_product')
    end
    local game = {product_id = id, external_id = id, name = title, source = 'gamepass-catalog',
        tags = {'gamepass-catalog'}, is_installed = false}
    local saved = rpc('games.propose', {games = {game}, insert_only = true,
        idempotency_key = digest('propose:' .. id .. ':' .. title)})
    if not saved then return failure('proposal_failed') end
    return encode({ok = true, proposed = true, product_id = id})
end

local function market_for(p)
    local market = p.market or 'US'
    if type(market) == 'string' and market:match('^[A-Z][A-Z]$') then return market end
end

local function sync(p)
    local market = market_for(p)
    if not market then return failure('invalid_market') end
    local id = product(p)
    if p.propose == true then
        -- This is a separate bounded job; never mix a full SIGL scan and a product document.
        if p.is_installed == true or (object(p.game) and p.game.is_installed == true) then
            return '{"ok":true,"proposed":false,"reason":"already_in_library"}'
        end
        local snapshot = cached(market)
        if not snapshot then return failure('sync_required') end
        if not id or not status(snapshot, id) then return failure('not_in_catalog') end
        return propose(id, market)
    end
    local snapshot, err, ids = refresh(market)
    if not snapshot then return err end
    return string.format('{"ok":true,"count":%d,"product_ids":["%s"],"status":%s}',
        #ids, table.concat(ids, '","'), encode(id and status(snapshot, id)))
end

function library_sync(raw) return sync(decode(raw)) end
function job_run(raw) return sync(decode(raw)) end
function metadata_resolve(raw)
    local p = decode(raw)
    local id, market = product(p), market_for(p)
    if not id or not market then return 'null' end
    return encode(status(cached(market), id))
end
function action_invoke(raw)
    local p = decode(raw)
    if (p.action or p.action_id or p.id) ~= 'gamepass-catalog.refresh' then return failure('unknown_action') end
    p.propose = false
    return sync(p)
end

function ui_resolve(raw)
    local p = decode(raw)
    if p.slot == 'game.context_actions' then
        return ui(p.slot, 'actions', {actions = {{id = 'gamepass-catalog.refresh', label = 'Refresh PC Game Pass catalog'}}})
    end
    if p.slot == 'settings.gamepass-catalog' then
        return ui(p.slot, 'metadata-rows', {rows = {{label = 'Catalog', value = 'PC Game Pass · ' .. (market_for(p) or 'US')},
            {label = 'Library proposals', value = 'Opt in per product; never update installed games'}}})
    end
    if p.slot ~= 'game.badges' and p.slot ~= 'details.details' then return 'null' end
    local id, market = product(p), market_for(p)
    local data = market and id and status(cached(market), id)
    if not data then return 'null' end
    if p.slot == 'game.badges' then
        local badges = {{label = 'Game Pass'}}
        if data.leaving_soon then badges[2] = {label = 'Leaving Soon', tone = 'warning'} end
        return ui(p.slot, 'badges', {badges = badges})
    end
    return ui(p.slot, 'metadata-rows', {rows = {
        {label = 'PC Game Pass', value = data.leaving_soon and 'Leaving Soon' or 'Included'},
        {label = 'Membership', value = data.ea_play and 'EA Play via Game Pass' or 'Game Pass'}}})
end
