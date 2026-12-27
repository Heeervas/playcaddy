-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local null = {}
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
    local pos = 1
    local function peek()
        pos = s:find('[^ \r\n\t]', pos) or #s + 1
        return s:sub(pos, pos)
    end
    local function hex()
        local h = s:match('^%x%x%x%x', pos)
        pos = pos + 4
        return tonumber(assert(h), 16)
    end
    local function quoted()
        local parts = {}
        pos = pos + 1
        while true do
            local stop = assert(s:find('["\\%c]', pos))
            parts[#parts + 1] = s:sub(pos, stop - 1)
            pos = stop + 1
            local c = s:sub(stop, stop)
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
                    if peek() == close then break end
                    assert(peek() == ',')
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

local provider = 'screenscraper-metadata'
local display = 'ScreenScraper'
local settings = 'Broker credentials; ROM identity and system ID; Spanish then English'
local media_hosts = {['neoclone.screenscraper.fr'] = true, ['media.screenscraper.fr'] = true}

local ESC_MAP = {['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
    ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t', [string.char(127)] = '\\u007f'}
for i = 0, 31 do
    local c = string.char(i)
    ESC_MAP[c] = ESC_MAP[c] or string.format('\\u%04x', i)
end

-- Sorted object keys and round-trip numbers give writes stable payload bytes.
local function encode(v)
    if v == null or v == nil then return 'null' end
    if type(v) == 'number' then return string.format('%.17g', v) end
    if type(v) == 'boolean' then return tostring(v) end
    if type(v) == 'string' then
        return '"' .. v:gsub('["\\%c]', ESC_MAP) .. '"'
    end
    local out = {}
    if #v > 0 then
        for i, item in ipairs(v) do out[i] = encode(item) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    local keys = {}
    for key in pairs(v) do keys[#keys + 1] = key end
    table.sort(keys)
    for i, key in ipairs(keys) do out[i] = encode(key) .. ':' .. encode(v[key]) end
    return '{' .. table.concat(out, ',') .. '}'
end

local function object(v) return type(v) == 'table' and v ~= null end
local function text(v)
    if type(v) == 'string' and #v <= 8192 and v:find('%S') then return v end
end

local function positive(n)
    return type(n) == 'number' and n > 0 and n <= 9007199254740991 and n % 1 == 0
end

local function escape(s)
    return (s:gsub('[^%w_.~-]', function(c) return string.format('%%%02X', c:byte()) end))
end

local function failure(reason, status, wait)
    return encode({ok = false, error = reason, status_code = status, retry_after_ms = wait})
end

-- Fast path for Core's compact HttpsResponse. Parsing every byte as a JSON
-- number burns the VM budget before even a 2 KiB description reaches decode.
local byte_map = {}
for i = 0, 255 do byte_map[tostring(i) .. ','] = string.char(i) end

local function http_reply(raw)
    assert(type(raw) == 'string' and #raw <= 65536)
    local status, start = raw:match('^{"status_code":(%d%d%d),"body":%[()')
    if not start or raw:sub(-2) ~= ']}' then return decode(raw) end
    local bytes = raw:sub(start, -3)
    if bytes:find('[^%d,]') then return decode(raw) end
    if status ~= '200' then return {status_code = tonumber(status)} end
    if bytes == '' then return {status_code = 200, body = ''} end
    assert(bytes:sub(1, 1) ~= ',' and bytes:sub(-1) ~= ',' and not bytes:find(',,', 1, true))
    local body, count = (bytes .. ','):gsub('%d+,', byte_map)
    -- Unmapped tokens (including out-of-range bytes) survive gsub verbatim.
    assert(#body == count)
    return {status_code = 200, body = body}
end

local function rpc_encoded(method, payload)
    local ok, raw = pcall(host_call, method, payload)
    if not ok then return nil end
    local parsed, result = pcall(method == 'http.request' and http_reply or decode, raw)
    if not parsed or not object(result) then return nil end
    -- Preserve HTTP failures even when the adapter also sets ok=false.
    if result.error or result.ok == false then
        if method ~= 'http.request' or (result.status_code or result.status) == 200 then return nil end
    end
    return result
end

local function rpc(method, args)
    return rpc_encoded(method, encode(args))
end

-- Non-cryptographic retry identity. Read big-endian words to amortize VM
-- calls; the length disambiguates padding and both sums stay below 2^53.
local function write(method, args)
    local payload = encode(args)
    local padded = payload .. string.char(0, 0, 0)
    local h1, h2 = 0, 0
    for i = 1, #payload, 4 do
        local a, b, c, d = padded:byte(i, i + 3)
        local word = ((a * 256 + b) * 256 + c) * 256 + d
        h1 = (h1 * 65599 + word) % 4294967291
        h2 = (h2 * 1000003 + word) % 4294967279
    end
    local key = string.format('%s:%s:%d:%08x:%08x', provider, method, #payload, h1, h2)
    -- Writes are nonempty objects. Reuse the hashed bytes instead of escaping twice.
    local result = rpc_encoded(method, payload:sub(1, -2) .. ',"idempotency_key":' .. encode(key) .. '}')
    return result and result.ok == true
end

local function get(url, handle)
    local reply = rpc('http.request', {url = url, auth_handle = handle, timeout_ms = 10000,
        max_response_bytes = 49152})
    if not reply then return nil, 'request_failed' end
    local status = reply.status_code or reply.status
    if not positive(status) then return nil, 'invalid_response' end
    if status == 429 then return nil, 'rate_limited', status, reply.retry_after_ms end
    if status ~= 200 then return nil, 'http_error', status end
    local body = reply.body
    if object(body) and type(body[1]) == 'number' then
        local bytes = {}
        for i, byte in ipairs(body) do
            if type(byte) ~= 'number' or byte % 1 ~= 0 or byte < 0 or byte > 255 then
                return nil, 'invalid_response'
            end
            bytes[i] = string.char(byte)
        end
        body = table.concat(bytes)
    end
    if type(body) == 'string' then
        local ok, value = pcall(decode, body)
        if not ok then return nil, 'invalid_response' end
        body = value
    end
    if not object(body) or body.error then return nil, 'invalid_response' end
    return body
end

-- Only allow exact HTTPS media authorities, never redirects or provider API URLs.
local function add_media(media, kind, url)
    if not kind or not text(url) or #url > 2048 or url:find('[^!-~]') or url:find('[\\#]') then return end
    local host = url:match('^https://([^/]+)/.')
    if not media_hosts[host] or #media >= 12 then return end
    for _, item in ipairs(media) do
        if item.kind == kind and item.url == url then return end
    end
    media[#media + 1] = {kind = kind, url = url}
end

local function propose(id, external, fields, media)
    if not next(fields) and #media == 0 then return failure('no_metadata') end
    if next(fields) then
        local proposal = {game_id = id, provider = provider, external_id = external, fields = fields}
        if not write('games.propose', proposal) then return failure('proposal_failed') end
    end
    for _, item in ipairs(media) do
        item.game_id, item.provider, item.external_id = id, provider, external
        if not write('media.import', item) then return failure('media_failed') end
    end
    return encode({ok = true, external_id = external, media_count = #media})
end

local function rom_query(p)
    local rom = p.rom or (p.game and p.game.rom) or p
    if not object(rom) then return nil end
    local nested = p.game and p.game.platform_id
    local platform = p.platform_id or rom.platform_id or nested
    if not positive(platform) or (p.platform_id ~= nil and p.platform_id ~= platform) or
        (rom.platform_id ~= nil and rom.platform_id ~= platform) or
        (nested ~= nil and nested ~= platform) then return nil end
    local params = {'systemeid=' .. encode(platform), 'romtype=rom'}
    local crc, sha, filename = rom.crc32, rom.sha1, rom.filename
    if crc ~= nil then
        if not text(crc) or #crc ~= 8 or not crc:match('^%x+$') then return nil end
        params[#params + 1] = 'crc=' .. crc:upper()
    end
    if sha ~= nil then
        if not text(sha) or #sha ~= 40 or not sha:match('^%x+$') then return nil end
        params[#params + 1] = 'sha1=' .. sha:upper()
    end
    if filename ~= nil then
        if not text(filename) or #filename > 255 or filename:find('[/\\:%c]') then return nil end
        params[#params + 1] = 'romnom=' .. escape(filename)
    end
    if #params == 2 then return nil end
    if positive(rom.size_bytes) then params[#params + 1] = 'romtaille=' .. encode(rom.size_bytes) end
    return table.concat(params, '&'), platform
end

local function localized(rows)
    local english
    for _, row in ipairs(object(rows) and rows or {}) do
        if object(row) and text(row.text) then
            if row.langue == 'es' then return row.text end
            if row.langue == 'en' then english = row.text end
        end
    end
    return english
end

local function label(item)
    if object(item) then return text(item.text) end
    return text(item)
end

local function fields_for(game)
    local genres = {}
    for _, genre in ipairs(object(game.genres) and game.genres or {}) do
        if object(genre) then
            local name = localized(genre.noms)
            if name then genres[#genres + 1] = name end
        end
    end
    local date
    for _, row in ipairs(object(game.dates) and game.dates or {}) do
        if object(row) and text(row.text) and (not date or row.text < date) then date = row.text end
    end
    return {description = localized(game.synopsis), developer = label(game.developpeur),
        publisher = label(game.editeur), release_date = date, players = label(game.joueurs),
        genres = #genres > 0 and genres or nil}
end

local kinds = {['box-2D'] = 'cover', wheel = 'logo', ['wheel-hd'] = 'logo',
    ['mixrbv1'] = 'miximage', ['mixrbv2'] = 'miximage', miximage = 'miximage',
    fanart = 'background', video = 'video', ['video-normalized'] = 'video'}

local function refresh(p, id)
    local query, platform = rom_query(p)
    if not query then return failure('invalid_rom') end
    local auth = rpc('auth.request', {provider = provider, interactive = false})
    if not auth or not text(auth.handle) then return failure('auth_required') end
    local url = 'https://api.screenscraper.fr/api2/jeuInfos.php?output=json&softname=PlayCaddy&' .. query
    local body, err, status, wait = get(url, auth.handle)
    if not body then
        if status == 430 or status == 431 then err = 'quota_exceeded' end
        return failure(err, status, positive(wait) and wait or nil)
    end
    local game = object(body.response) and body.response.jeu
    if not object(game) then return failure('no_match') end
    local external = game.id
    if positive(external) then external = encode(external) end
    if not text(external) or not external:match('^[1-9]%d*$') then return failure('invalid_response') end
    if object(game.systeme) and game.systeme.id ~= nil and
        tonumber(game.systeme.id) ~= platform then return failure('system_mismatch') end
    local media = {}
    for _, item in ipairs(object(game.medias) and game.medias or {}) do
        -- Media links returned by the API can contain account credentials.
        if object(item) and text(item.url) and not item.url:find('?', 1, true) then
            add_media(media, kinds[item.type], item.url)
        end
    end
    return propose(id, external, fields_for(game), media)
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end
function library_sync() return '{"ok":true,"skipped":true}' end

local function resolve(raw, action)
    local ok, p = pcall(decode, raw)
    if not ok or not object(p) then return failure('invalid_params') end
    if action and (p.action or p.action_id or p.id) ~= provider .. '.refresh' then
        return failure('unknown_action')
    end
    if p.game ~= nil and not object(p.game) then return failure('invalid_game') end
    local nested = p.game and p.game.id
    local id = p.game_id or nested
    if not positive(id) or (nested ~= nil and id ~= nested) or (p.game_id ~= nil and id ~= p.game_id) then
        return failure('invalid_game')
    end
    return refresh(p, id)
end

function metadata_resolve(raw) return resolve(raw, false) end
function job_run(raw) return resolve(raw, false) end
function action_invoke(raw) return resolve(raw, true) end

function ui_resolve(raw)
    local ok, p = pcall(decode, raw)
    if not ok or not object(p) then return 'null' end
    local slot = p.slot
    if slot == 'game.context_actions' then
        return encode({slot = slot, component = 'actions', payload = {actions = {
            {id = provider .. '.refresh', label = 'Refresh ' .. display .. ' metadata'}}}})
    end
    if slot == 'settings.' .. provider then
        return encode({slot = slot, component = 'metadata-rows', payload = {rows = {
            {label = display, value = settings}}}})
    end
    return 'null'
end
