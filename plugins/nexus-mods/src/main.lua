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
                        -- Most request fields are compact strings. Consume each pair in one
                        -- match; escaped strings and whitespace use the general scanner.
                        local k, text, after = s:match('^"([%w_]+)":"([^"\\%c]*)"()', pos)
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
function library_sync() return 'null' end

-- Only an opaque credential reference crosses into Lua. The parent attaches the key.
local function credential()
    local result = rpc('auth.request', {provider = 'nexus-mods', kind = 'api_key', interactive = false})
    local handle = result and result.handle
    if type(handle) == 'string' and #handle <= 256 and handle:match('^[%w_%.:%-]+$') then return handle end
end

local function valid_domain(domain)
    return type(domain) == 'string' and #domain <= 64 and domain:match('^[a-z0-9][a-z0-9_%-]*$')
end

local function cached(id)
    local reply = rpc('kv.get', {key = 'mods:' .. encode(id)})
    if reply and object(reply.value) and reply.value.game_id == id then return reply.value end
end

local function domain_for(p, id)
    local domain = p.domain_name or p.nexus_domain or (p.game and p.game.nexus_domain)
    if domain == nil then
        local data = cached(id)
        if data then return data.domain_name end
        local game = lookup(id)
        domain = game and game.nexus_domain
    end
    return domain
end

local function limits(headers, quota)
    if not object(headers) then return end
    for k, v in pairs(headers) do
        local key = k:lower()
        local period, field = key:match('^x%-rl%-(%a+)%-(%a+)$')
        if key == 'retry-after' then
            if integer(tonumber(v)) then quota.retry_after = tonumber(v) end
        elseif period == 'daily' or period == 'hourly' then
            if field == 'remaining' and integer(tonumber(v)) then
                quota[period .. '_remaining'] = tonumber(v)
            elseif field == 'reset' and type(v) == 'string' and #v <= 40 and v:match('^[%dTtZz:+%. %-]+$') then
                quota[period .. '_reset'] = v
            end
        end
    end
end

local function fetch(handle, path, quota)
    if quota.daily_remaining == 0 or quota.hourly_remaining == 0 then
        return nil, failure('quota_exhausted', nil, quota)
    end
    -- Domain and handle are validated ASCII tokens; all other fields are fixed.
    local reply = rpc('http.request', string.format('{"url":"https://api.nexusmods.com/v1/%s.json",' ..
        '"auth_handle":"%s","timeout_ms":15000,"max_response_bytes":49152}', path, handle))
    if reply then limits(reply.headers, quota) end
    return response(reply, quota)
end

local function mod_id(row)
    return object(row) and integer(row.mod_id) and row.mod_id > 0
end

local function summarize(domain, tracked, latest, endorsements)
    if not list(tracked) or not list(latest) or not list(endorsements) then return nil end
    local watching, rated, updated = {}, {}, {}
    local data = {domain_name = domain, tracked = 0, updates = 0, endorsements = 0}
    for _, row in ipairs(tracked) do
        if not mod_id(row) or not valid_domain(row.domain_name) then return nil end
        if row.domain_name == domain and not watching[row.mod_id] then
            watching[row.mod_id] = true
            data.tracked = data.tracked + 1
        end
    end
    for _, row in ipairs(endorsements) do
        if not mod_id(row) or not valid_domain(row.domain_name) or type(row.status) ~= 'string' then return nil end
        if row.domain_name == domain and row.status == 'Endorsed' and not rated[row.mod_id] then
            rated[row.mod_id] = true
            data.endorsements = data.endorsements + 1
        end
    end
    -- These are recent provider updates, not a local file/version comparison.
    for _, row in ipairs(latest) do
        if not mod_id(row) or (row.domain_name and row.domain_name ~= domain) then return nil end
        if watching[row.mod_id] and not updated[row.mod_id] then
            updated[row.mod_id] = true
            data.updates = data.updates + 1
            if not data.latest_mod_id then data.latest_mod_id = row.mod_id end
        end
    end
    return data
end

local function refresh(p)
    local id = game_id(p)
    if not id then return failure('invalid_game') end
    local domain = domain_for(p, id)
    if not valid_domain(domain) then return failure('invalid_domain') end
    local handle = credential()
    if not handle then return failure('auth_required') end
    local quota = {}
    local path = 'games/' .. domain
    local game, err = fetch(handle, path, quota)
    if not game then return err end
    if game.domain_name ~= domain or not integer(game.mods) then return failure('invalid_game_response') end
    local tracked, track_error = fetch(handle, 'user/tracked_mods', quota)
    if not tracked then return track_error end
    local latest, update_error = fetch(handle, path .. '/mods/latest_updated', quota)
    if not latest then return update_error end
    local endorsements, rating_error = fetch(handle, 'user/endorsements', quota)
    if not endorsements then return rating_error end
    local data = summarize(domain, tracked, latest, endorsements)
    if not data then return failure('invalid_response') end
    data.game_id, data.mods = id, game.mods
    local key = 'mods:' .. encode(id)
    local token = digest(table.concat({key, domain, encode(game.mods), encode(data.tracked),
        encode(data.updates), encode(data.endorsements), encode(data.latest_mod_id)}, ':'))
    if not rpc('kv.set', {key = key, value = data, idempotency_key = token}) then return failure('cache_failed') end
    return encode({ok = true, summary = data, quota = quota})
end

function metadata_resolve(raw) return refresh(decode(raw)) end
function job_run(raw) return refresh(decode(raw)) end
function action_invoke(raw)
    local p = decode(raw)
    if (p.action or p.action_id or p.id) ~= 'nexus-mods.check' then return failure('unknown_action') end
    return refresh(p)
end

function ui_resolve(raw)
    local p = decode(raw)
    if p.slot == 'game.context_actions' then
        return ui(p.slot, 'actions', {actions = {{id = 'nexus-mods.check', label = 'Check Nexus Mods updates'}}})
    end
    if p.slot == 'settings.nexus-mods' then
        return ui(p.slot, 'metadata-rows', {rows = {{label = 'API key', value = 'Managed by PlayCaddy'},
            {label = 'Updates', value = 'Tracked mods in the latest Nexus updates'}}})
    end
    if p.slot ~= 'game.badges' and p.slot ~= 'details.nexus-mods' then return 'null' end
    local id = game_id(p)
    local data = id and cached(id)
    local requested = p.nexus_domain or p.domain_name or (id and p.game and p.game.nexus_domain)
    if not data or not valid_domain(data.domain_name) or (requested and data.domain_name ~= requested)
        or not integer(data.mods) or not integer(data.tracked) or not integer(data.updates)
        or not integer(data.endorsements) then return 'null' end
    if p.slot == 'game.badges' then
        local label = data.updates > 0 and 'Updates: ' .. encode(data.updates) or 'Mods: ' .. encode(data.mods)
        return ui(p.slot, 'badges', {badges = {{label = label}}})
    end
    local url = 'https://www.nexusmods.com/' .. data.domain_name
    local rows = {{label = 'Mods', value = encode(data.mods)}, {label = 'Tracked', value = encode(data.tracked)},
        {label = 'Recently updated tracked mods', value = encode(data.updates)},
        {label = 'Endorsed', value = encode(data.endorsements)}, {label = 'Nexus Mods', value = url}}
    if integer(data.latest_mod_id) and data.latest_mod_id > 0 then
        rows[#rows + 1] = {label = 'Latest tracked update', value = url .. '/mods/' .. encode(data.latest_mod_id)}
    end
    return ui(p.slot, 'metadata-rows', {rows = rows})
end
