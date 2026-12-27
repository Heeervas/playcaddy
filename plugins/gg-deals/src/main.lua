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
                        -- Most price fields are compact strings. Consume each pair in one
                        -- match; escaped strings and whitespace use the general scanner.
                        local k, text, after = s:match('^"(%w+)":"([^"\\%c]*)"()', pos)
                        if k then
                            assert(not seen[k])
                            seen[k], result[k], pos = true, text, after
                        else
                            assert(peek() == 34)
                            k = quoted()
                            assert(not seen[k] and peek() == 58)
                            seen[k] = true
                            pos = pos + 1
                            local v = value(depth + 1)
                            if v ~= null then result[k] = v end
                        end
                    else
                        result[#result + 1] = value(depth + 1)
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
local function digest(id, region, price)
    local s = price.url and price.url:sub(18) or ''
    local a = (tonumber(id) * 257 + region:byte(1)) % 2147483647
    local b = (tonumber(id) * 263 + region:byte(2)) % 2147483629
    for _, n in ipairs({price.official or -1, price.keyshop or -1, price.low or -1, #s}) do
        a = (a * 65537 + n + 1) % 2147483647
        b = (b * 65539 + n + 1) % 2147483629
    end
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
    if method == 'kv.set' and raw == '{"ok":true}' then return true end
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
function library_sync() return 'null' end

-- Only an opaque credential reference crosses into Lua. The parent attaches the key.
local function credential()
    local result = rpc('auth.request', {provider = 'gg-deals', kind = 'api_key', interactive = false})
    local handle = result and result.handle
    if type(handle) == 'string' and #handle <= 256 and handle:match('^[%w_%.:%-]+$') then return handle end
end

local currencies = {es = 'EUR', eu = 'EUR', us = 'USD'}

local function app_id(input)
    if type(input) == 'string' and #input <= 10 and input:match('^[1-9]%d*$') then input = tonumber(input) end
    if integer(input) and input > 0 and input <= 4294967295 then return encode(input) end
end

local function single(p)
    if p.game ~= nil and not object(p.game) then return nil end
    local id = p.steam_app_id or (p.game and p.game.steam_app_id)
    if not id and game_id(p) then
        local game = lookup(game_id(p))
        id = game and game.steam_app_id
    end
    return app_id(id)
end

local function requested_ids(p)
    local batch = p.steam_app_ids
    if batch == nil then
        local id = single(p)
        if id then return {id} end
        return nil
    end
    if p.steam_app_id or not list(batch) or #batch == 0 or #batch > 100 then return nil end
    local ids, seen = {}, {}
    for i, raw in ipairs(batch) do
        local id = app_id(raw)
        if not id or seen[id] then return nil end
        ids[i], seen[id] = id, true
    end
    return ids
end

local function link(url)
    if type(url) ~= 'string' or #url > 256 then return false end
    local kind = url:match('^https://gg%.deals/([a-z]+)/[%w_%-]+/?$')
        or url:match('^https://gg%.deals/[a-z][a-z]/([a-z]+)/[%w_%-]+/?$')
    return kind == 'game' or kind == 'dlc' or kind == 'pack'
end

-- Store integer cents. Zero is a price, not missing data.
local function cents(v)
    if v == nil then return nil end
    if type(v) == 'string' and #v <= 10 and (v:match('^%d+%.%d%d?$') or v:match('^%d+$')) then
        v = tonumber(v)
    end
    if type(v) ~= 'number' or v < 0 or v > 999999 then return false end
    local rounded = math.floor(v * 100 + 0.5)
    if math.abs(rounded - v * 100) > 0.00001 then return false end
    return rounded
end

local function lowest(a, b)
    if a and b then return math.min(a, b) end
    return a or b
end

local function summary(row, region)
    if not object(row) or not object(row.prices) then return nil end
    local prices = row.prices
    local currency = prices.currency or row.currency or currencies[region]
    if currency ~= currencies[region] then return nil end
    local retail, keys = cents(prices.currentRetail), cents(prices.currentKeyshops)
    local low, key_low = cents(prices.historicalRetail), cents(prices.historicalKeyshops)
    if retail == false or keys == false or low == false or key_low == false then return nil end
    if not retail and not keys and not low and not key_low then return nil end
    return {official = retail, keyshop = keys, low = lowest(low, key_low),
        currency = currency, url = link(row.url) and row.url or nil}
end

local function cache_key(region, id) return 'price:' .. region .. ':' .. id end

local function refresh(p)
    local region = p.region or 'es'
    if not currencies[region] then return failure('invalid_region') end
    local ids = requested_ids(p)
    if not ids then return failure('invalid_app_ids') end
    local handle = credential()
    if not handle then return failure('auth_required') end
    local url = 'https://api.gg.deals/v1/prices/by-steam-app-id/?ids=' .. table.concat(ids, ',') .. '&region=' .. region
    local data, err = response(rpc('http.request', {url = url, auth_handle = handle,
        timeout_ms = 15000, max_response_bytes = 49152}))
    if not data then return err end
    if data.success ~= true or not object(data.data) then return failure('invalid_response') end
    local count = 0
    for _, id in ipairs(ids) do
        local price = summary(data.data[id], region)
        if price then
            local key = cache_key(region, id)
            -- Already constrained alphabets: numeric cents, region, currency, game slug.
            local retail, keys, low = encode(price.official), encode(price.keyshop), encode(price.low)
            local token = digest(id, region, price)
            local write = string.format('{"key":"%s","idempotency_key":"%s","value":' ..
                '{"currency":"%s","official":%s,"keyshop":%s,"low":%s,"url":%s}}',
                key, token, price.currency, retail, keys, low, price.url and '"' .. price.url .. '"' or 'null')
            if not rpc('kv.set', write) then
                return encode({ok = false, error = 'cache_failed', cached = count})
            end
            count = count + 1
        end
    end
    if count == 0 then return failure('no_prices') end
    return encode({ok = true, cached = count, skipped = #ids - count})
end

function metadata_resolve(raw) return refresh(decode(raw)) end
function job_run(raw) return refresh(decode(raw)) end
function action_invoke(raw)
    local p = decode(raw)
    if (p.action or p.action_id or p.id) ~= 'gg-deals.refresh' then return failure('unknown_action') end
    return refresh(p)
end

function ui_resolve(raw)
    local p = decode(raw)
    if p.slot == 'game.context_actions' then
        return ui(p.slot, 'actions', {actions = {{id = 'gg-deals.refresh', label = 'Refresh GG.deals price'}}})
    end
    if p.slot == 'settings.gg-deals' then
        return ui(p.slot, 'metadata-rows', {rows = {{label = 'Regions', value = 'es (default), eu, us'},
            {label = 'API key', value = 'Managed by PlayCaddy'}}})
    end
    if p.slot ~= 'game.badges' and p.slot ~= 'details.details' then return 'null' end
    local region, id = p.region or 'es', single(p)
    if not id or not currencies[region] then return 'null' end
    local reply = rpc('kv.get', {key = cache_key(region, id)})
    local price = reply and reply.value
    if not object(price) or price.currency ~= currencies[region] then return 'null' end
    local function money(n)
        if integer(n) and n <= 99999900 then
            return string.format('%s%d.%02d', price.currency == 'EUR' and '€' or '$', math.floor(n / 100), n % 100)
        end
    end
    local retail, keys, low = money(price.official), money(price.keyshop), money(price.low)
    if not retail and not keys and not low then return 'null' end
    if p.slot == 'game.badges' then
        local label = retail or keys
        if low then label = (label and label .. ' · ' or '') .. 'Low ' .. low end
        return ui(p.slot, 'badges', {badges = {{label = label}}})
    end
    local rows = {}
    if retail then rows[#rows + 1] = {label = 'Official stores', value = retail} end
    if keys then rows[#rows + 1] = {label = 'Keyshops', value = keys} end
    if low then rows[#rows + 1] = {label = 'Historical low', value = low} end
    if link(price.url) then rows[#rows + 1] = {label = 'GG.deals', value = price.url} end
    return ui(p.slot, 'metadata-rows', {rows = rows})
end
