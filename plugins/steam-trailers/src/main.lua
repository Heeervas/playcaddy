local PLUGIN = 'steam-trailers'

-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local MAX_JSON = 65536
local null = {}
local escapes = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

local function utf8(n)
    local function tail(x) return 128 + math.floor(x) % 64 end
    if n < 128 then return string.char(n) end
    if n < 2048 then return string.char(192 + math.floor(n / 64), tail(n)) end
    if n < 65536 then return string.char(224 + math.floor(n / 4096), tail(n / 64), tail(n)) end
    return string.char(240 + math.floor(n / 262144), tail(n / 4096), tail(n / 64), tail(n))
end

local function simple_escape(c) return assert(escapes[c]) end

-- Decode one value starting at `pos`; return it with the position after it.
-- The VM charges about 9 steps per byte for a set like ["\\%c] but 1 for a plain
-- find. `mark` remembers the next backslash, so no byte is searched for it twice.
local function decode_at(s, pos, mark)
    local find, sub = string.find, string.sub
    mark = mark or {slash = 0}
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
    local function unicode()
        local n = hex()
        if n >= 55296 and n <= 56319 then
            assert(sub(s, pos, pos + 1) == '\\u')
            pos = pos + 2
            local low = hex()
            assert(low >= 56320 and low <= 57343)
            n = 65536 + (n - 55296) * 1024 + low - 56320
        end
        assert(n < 55296 or n > 57343)
        return utf8(n)
    end
    -- A quote ends the string unless an odd run of backslashes precedes it.
    local function closing_quote(from)
        local quote = from - 1
        while true do
            quote = assert(find(s, '"', quote + 1, true))
            local first = quote
            while first > from and sub(s, first - 1, first - 1) == '\\' do first = first - 1 end
            if (quote - first) % 2 == 0 then return quote end
        end
    end
    local function quoted()
        local start = pos + 1
        if mark.slash < start then mark.slash = find(s, '\\', start, true) or math.huge end
        local stop = find(s, '"', start, true)
        if stop and stop < mark.slash then
            pos = stop + 1
            return sub(s, start, stop - 1)
        end
        stop = closing_quote(start)
        local text = sub(s, start, stop - 1)
        if not find(text, '\\u', 1, true) then
            pos = stop + 1
            return (text:gsub('\\(.)', simple_escape))
        end
        local parts = {}
        pos = start
        while true do
            local slash = find(s, '\\', pos, true)
            if not slash or slash > stop then break end
            parts[#parts + 1] = sub(s, pos, slash - 1)
            local escape = sub(s, slash + 1, slash + 1)
            pos = slash + 2
            parts[#parts + 1] = escapes[escape] or (assert(escape == 'u') and unicode())
        end
        parts[#parts + 1] = sub(s, pos, stop - 1)
        pos = stop + 1
        return table.concat(parts)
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
        if #token < 16 and token:find('^[1-9]%d*$') then return tonumber(token) end
        local mantissa = token:gsub('[eE][+-]?%d+$', '')
        assert(not mantissa:match('^%-?0%d'))
        assert(mantissa:match('^%-?%d+$') or mantissa:match('^%-?%d+%.%d+$'))
        local number = assert(tonumber(token))
        assert(math.abs(number) < math.huge)
        return number
    end
    return value(0), pos
end

local function decode(s)
    assert(type(s) == 'string' and #s <= MAX_JSON)
    local result, pos = decode_at(s, 1)
    assert(not s:find('[^ \r\n\t]', pos))
    return result
end

-- Only encode locally built objects with literal keys, nonempty lists, strings,
-- booleans and integers.
local function encode(v)
    local kind = type(v)
    if kind == 'string' then
        -- Without control characters %q escapes exactly what JSON needs, almost for free.
        if not v:find('%c') then return string.format('%q', v) end
        return '"' .. v:gsub('["\\%c]', function(c)
            return string.format('\\u%04x', c:byte())
        end) .. '"'
    end
    if kind == 'number' then return string.format('%.0f', v) end
    if kind == 'boolean' then return tostring(v) end
    if v == null or v == nil then return 'null' end
    local out = {}
    if #v > 0 then
        for i, item in ipairs(v) do out[i] = encode(item) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    for k, item in pairs(v) do out[#out + 1] = '"' .. k .. '":' .. encode(item) end
    return '{' .. table.concat(out, ',') .. '}'
end

local function rpc(method, args)
    local ok, raw = pcall(host_call, method, encode(args))
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if not parsed or result == false then return nil end
    if type(result) == 'table' and (result.error or result.ok == false) then return nil end
    return result
end

local function valid_id(id)
    return type(id) == 'number' and id > 0 and id <= 9007199254740991 and id % 1 == 0
end

local function failure(reason)
    return encode({ok = false, error = reason})
end

-- Length prefixes keep ("a:b", "c") and ("a", "b:c") from sharing a key.
local function operation(...)
    local parts = {...}
    for i, part in ipairs(parts) do
        local text = type(part) == 'string' and part or encode(part)
        parts[i] = #text .. ':' .. text
    end
    return PLUGIN .. '/' .. table.concat(parts, '/')
end

-- Returns {} for an unset key and nil when the store cannot be read.
local function load(key)
    local reply = rpc('kv.get', {key = key})
    if type(reply) ~= 'table' then return nil end
    return type(reply.value) == 'table' and reply.value or {}
end

-- `previous` is the value just loaded. Its revision makes every write a new
-- operation, so changing a setting from A to B and back to A is never dropped.
local function save(key, value, previous)
    value.rev = (previous.rev or 0) + 1
    return rpc('kv.set', {key = key, value = value, idempotency_key = operation('kv', key, value.rev)})
end

local function game_id(p)
    if p.game and type(p.game) ~= 'table' then return nil end
    local nested = p.game and p.game.id
    if nested and p.game_id and nested ~= p.game_id then return nil end
    local id = p.game_id or nested
    if valid_id(id) then return id end
end

-- A queued job may arrive with its body nested under `payload`.
local function job_body(raw)
    local p = decode(raw)
    local body = p.payload or p
    assert(type(body) == 'table')
    return body, p.job_id, p.kind
end

local function progress(job, id, percent, status)
    if job == nil then return end
    rpc('jobs.progress', {job_id = job, game_id = id, percent = percent, current = percent, total = 100, status = status})
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end
function library_sync() return 'null' end

local STORE = 'https://store.steampowered.com/api/'
local CDN = 'https://video.akamai.steamstatic.com/store_trailers/'
local hosts = {['video.akamai.steamstatic.com'] = true, ['video.fastly.steamstatic.com'] = true,
    ['cdn.akamai.steamstatic.com'] = true, ['shared.akamai.steamstatic.com'] = true,
    ['shared.fastly.steamstatic.com'] = true, ['store.steampowered.com'] = true}
local formats = {mp4 = 'video/mp4', m3u8 = 'application/vnd.apple.mpegurl'}
local qualities = {['480p'] = {file = 'movie480.mp4', field = '480', height = 480},
    max = {file = 'movie_max.mp4', field = 'max'}, ['microtrailer-only'] = {}}

-- Exact host, no credentials, port, fragment, escapes or parent segments.
-- Returns the format, which decides whether Core downloads a file or a stream.
local function media_format(url)
    if type(url) ~= 'string' or #url > 2048 or url:find('[^%w%-%._~/%?=&:]') then return nil end
    local host, rest = url:match('^https://([%l%d%.%-]+)(/[^:]*)$')
    if not host or not hosts[host] or rest:find('..', 1, true) then return nil end
    local extension = rest:match('^[^%?]*'):match('%.(%w+)$')
    return formats[extension] and extension
end

local function app_id(value)
    local id = type(value) == 'number' and valid_id(value) and encode(value) or value
    if type(id) == 'string' and #id <= 10 and id:match('^[1-9]%d*$') then return id end
end

local function normalize(title)
    if type(title) ~= 'string' or #title > 256 then return '' end
    local name = title:lower():gsub('™', ''):gsub('®', ''):gsub('’', ''):gsub("'", '')
    name = name:gsub('–', ' '):gsub('—', ' '):gsub('[%p%s]+', ' '):gsub('^ ', ''):gsub(' $', '')
    return name
end

-- Steam limits the client, not one game, so every lookup shares this record.
-- The sandbox has no clock: only a host that sends now_s gets an enforced wait.
local function record_backoff(p, reason)
    local previous = load('backoff') or {}
    local attempts = math.min((previous.attempts or 0) + 1, 10)
    local wait = math.min(60 * 2 ^ (attempts - 1), 3600)
    save('backoff', {attempts = attempts, reason = reason, retry_after_s = wait,
        retry_at_s = valid_id(p.now_s) and p.now_s + wait or nil}, previous)
    return reason, wait
end

local function transient(status)
    if status == 429 then return 'rate_limited' end
    if type(status) == 'number' and status >= 500 then return 'server_error' end
end

-- HttpsResponse.body may arrive as a byte vector. Converting it eight at a time,
-- before the JSON decoder sees thousands of numbers, fits the step budget.
local EIGHT = '^' .. ('(%d+),'):rep(8) .. '()'
local function reply_parts(raw)
    local _, open = raw:find('"body":[', 1, true)
    local close = open and raw:find(']', open, true)
    if not close or not raw:find('^%d', open + 1) then return decode(raw) end
    local list, parts, pos = raw:sub(open + 1, close - 1) .. ',', {}, 1
    while true do
        local a, b, c, d, e, f, g, h, after = list:match(EIGHT, pos)
        if not a then break end
        parts[#parts + 1] = string.char(a, b, c, d, e, f, g, h)
        pos = after
    end
    for byte in list:sub(pos):gmatch('(%d+),') do parts[#parts + 1] = string.char(byte) end
    local reply = decode(raw:sub(1, open - 1) .. 'null' .. raw:sub(close + 1))
    reply.body = table.concat(parts)
    return reply
end

local function http_json(p, url)
    local ok, raw = pcall(host_call, 'http.request', encode({url = url}))
    if not ok then return nil, 'request_failed' end
    if type(raw) ~= 'string' or #raw > MAX_JSON then return nil, 'response_too_large' end
    local parsed, reply = pcall(reply_parts, raw)
    if not parsed or type(reply) ~= 'table' then return nil, 'invalid_response' end
    local status = reply.status_code or reply.status
    local reason = transient(status)
    if reason then return nil, record_backoff(p, reason) end
    if not status then return nil, 'request_failed' end
    if status ~= 200 then return nil, 'http_error' end
    local body = reply.body
    if type(body) == 'string' then
        parsed, body = pcall(decode, body)
        if not parsed then return nil, 'invalid_response' end
    end
    if type(body) ~= 'table' or body == null then return nil, 'invalid_response' end
    return body
end

local function linked_app(game)
    local id = app_id(game.steam_appid)
    if id then return id end
    local source = game.primary_source or game.source
    if source == 'steam' or source == 'steam-library' then return app_id(game.store_game_id) end
end

local function library_game(id)
    local reply = rpc('games.query', {game_id = id, include_hidden = true, hide_secondary_duplicates = false})
    if type(reply) ~= 'table' or type(reply.games) ~= 'table' then return nil end
    for _, game in ipairs(reply.games) do
        if type(game) == 'table' and game.id == id then return game end
    end
end

-- Only an unambiguous normalized title may stand in for a missing AppID.
local function search_app(p, title)
    local name = normalize(title)
    if name == '' then return nil, 'missing_title' end
    local term = title:gsub('[^%w]', function(c) return string.format('%%%02X', c:byte()) end)
    local reply, reason, wait = http_json(p, STORE .. 'storesearch/?term=' .. term .. '&l=english&cc=US')
    if not reply then return nil, reason, wait end
    if type(reply.items) ~= 'table' then return nil, 'invalid_response' end
    local match
    for _, item in ipairs(reply.items) do
        local id = type(item) == 'table' and item.type == 'app' and app_id(item.id)
        if id and normalize(item.name) == name then
            if match and match ~= id then return nil, 'ambiguous_match' end
            match = id
        end
    end
    if not match then return nil, 'no_match' end
    return match
end

local function resolve_app(p, id, cached)
    local app = linked_app(p.game or p)
    if app then return app end
    local game = library_game(id)
    app = game and linked_app(game)
    if app then return app end
    local title = game and game.name or p.title or p.name or (p.game and p.game.name)
    if title and cached.title == title and app_id(cached.app_id) then return cached.app_id, nil, nil, title end
    local reason, wait
    app, reason, wait = search_app(p, title)
    return app, reason, wait, title
end

local function find_movie(p, app)
    local reply, reason, wait = http_json(p, STORE .. 'appdetails?appids=' .. app .. '&filters=movies')
    if not reply then return nil, reason, wait end
    local entry = reply[app]
    if type(entry) ~= 'table' then return nil, 'invalid_response' end
    if entry.success ~= true then return nil, 'not_found' end
    local first
    for _, movie in ipairs(type(entry.data) == 'table' and entry.data.movies or {}) do
        if type(movie) == 'table' and valid_id(movie.id) then
            if movie.highlight == true then return movie end
            first = first or movie
        end
    end
    if not first then return nil, 'no_trailers' end
    return first
end

-- Try Steam's plain files first. Its newest movies have only an HLS stream, with the
-- microtrailer stored beside the manifest.
local function trailer_urls(movie, quality)
    local mp4 = type(movie.mp4) == 'table' and movie.mp4[quality.field]
    return {mp4 or false, CDN .. encode(movie.id) .. '/' .. quality.file, movie.hls_h264}
end

local function microtrailer_urls(movie)
    local folder = type(movie.hls_h264) == 'string' and movie.hls_h264:match('^([^?]*/)[^/?]+')
    return {folder and folder .. 'microtrailer.mp4' or false, CDN .. encode(movie.id) .. '/microtrailer.mp4'}
end

-- Core downloads in the background. A refused candidate falls through to the
-- next one, but a rate limit ends the attempt instead of hitting more URLs.
local function import(id, role, movie, urls, height)
    for _, url in ipairs(urls) do
        local format = media_format(url)
        if format then
            local ok, raw = pcall(host_call, 'media.import', encode({game_id = id, role = role, url = url,
                mime = formats[format], format = format == 'm3u8' and 'hls' or 'mp4', max_height = height,
                source = 'steam', source_asset_id = encode(movie.id), replace_policy = 'atomic_new_file',
                idempotency_key = operation('media', id, role, url, height or 'max')}))
            local parsed, reply = pcall(decode, ok and raw)
            if parsed and type(reply) == 'table' then
                local reason = transient(reply.status_code or reply.status)
                if reason then return nil, reason end
            end
            if parsed and reply and not (type(reply) == 'table' and (reply.error or reply.ok == false)) then
                return format == 'm3u8' and 'hls' or 'mp4'
            end
        end
    end
    return nil, 'import_failed'
end

local function transient_reason(reason)
    if reason == 'rate_limited' or reason == 'server_error' then return reason end
end

local final = {imported = true, no_trailers = true, not_found = true, no_match = true, ambiguous_match = true}

local function fetch(p, job)
    local id = game_id(p)
    if not id then return failure('invalid_game') end
    local function finish(reason, wait)
        progress(job, id, 100, reason)
        return encode({ok = false, error = reason, retryable = wait ~= nil or reason == 'request_failed', retry_after_s = wait})
    end
    local settings, backoff, key = load('settings'), load('backoff'), 'game:' .. encode(id)
    local cached = load(key)
    if not settings or not backoff or not cached then return finish('state_failed') end
    local name = qualities[settings.quality] and settings.quality or '480p'
    if p.force ~= true and final[cached.status] and cached.quality == name then
        progress(job, id, 100, 'up_to_date')
        return encode({ok = true, status = cached.status, cached = true})
    end
    if valid_id(p.now_s) and valid_id(backoff.retry_at_s) and p.now_s < backoff.retry_at_s then
        return finish('backing_off', backoff.retry_at_s - p.now_s)
    end
    progress(job, id, 0, 'searching')
    local app, reason, wait, title = resolve_app(p, id, cached)
    local movie
    if app then movie, reason, wait = find_movie(p, app) end
    if not movie then
        -- Remember definite answers only. A failed request says nothing about the game.
        if final[reason] then
            save(key, {status = reason, app_id = app, title = title, quality = name}, cached)
        end
        return finish(reason, wait)
    end
    if backoff.attempts then save('backoff', {}, backoff) end
    progress(job, id, 30, 'downloading')
    local quality = qualities[name]
    local trailer, micro, trailer_error, micro_error
    if quality.file then
        trailer, trailer_error = import(id, 'trailer', movie, trailer_urls(movie, quality), quality.height)
    end
    if not transient_reason(trailer_error) then
        progress(job, id, 80, 'downloading')
        micro, micro_error = import(id, 'microtrailer', movie, microtrailer_urls(movie))
    end
    reason = transient_reason(trailer_error) or transient_reason(micro_error)
    if reason then wait = select(2, record_backoff(p, reason)) end
    if not trailer and not micro then return finish(reason or 'import_failed', wait) end
    local status = micro and (trailer or not quality.file) and 'imported' or 'partial'
    local saved = save(key, {status = status, app_id = app, title = title, quality = name, movie_id = movie.id,
        trailer = trailer, microtrailer = micro}, cached)
    progress(job, id, 100, status)
    return encode({ok = true, status = status, trailer = trailer, microtrailer = micro, cached = saved ~= nil,
        warning = reason, retry_after_s = wait})
end

function job_run(raw)
    local p, job, kind = job_body(raw)
    if kind and kind ~= 'steam-trailers.fetch' then return failure('unknown_job') end
    return fetch(p, job)
end

-- Clicks and imports only queue background work. Core picks when it runs, so
-- nothing here can open a player, start a process or take focus.
local function schedule(p, force)
    local id = game_id(p)
    if not id then return failure('invalid_game') end
    local game = p.game or p
    local title = game.name or game.title
    local job = {game_id = id, force = force, steam_appid = linked_app(game),
        title = type(title) == 'string' and title or nil}
    local queued = rpc('jobs.enqueue', {kind = 'steam-trailers.fetch', priority = 'background', payload = job,
        idempotency_key = operation('fetch', id, force, job.steam_appid or '', job.title or '')})
    if not queued then return failure('enqueue_failed') end
    return encode({ok = true, queued = true})
end

function metadata_resolve(raw)
    local p = decode(raw)
    local settings = load('settings')
    if not settings then return failure('state_failed') end
    if settings.auto_fetch ~= true then return '{"ok":true,"skipped":"auto_fetch_off"}' end
    return schedule(p, false)
end

local function configure(p)
    local previous = load('settings')
    if not previous then return failure('state_failed') end
    local quality, auto = p.quality or previous.quality or '480p', p.auto_fetch
    if auto == nil then auto = previous.auto_fetch == true end
    if not qualities[quality] or type(auto) ~= 'boolean' then return failure('invalid_setting') end
    if not save('settings', {quality = quality, auto_fetch = auto}, previous) then return failure('state_failed') end
    return encode({ok = true, quality = quality, auto_fetch = auto})
end

function action_invoke(raw)
    local p = decode(raw)
    local action = p.action or p.action_id or p.id
    if action == 'steam-trailers.fetch' then return schedule(p, true) end
    if action == 'steam-trailers.configure' then return configure(p) end
    return failure('unknown_action')
end

function ui_resolve(raw)
    local p = decode(raw)
    local component, payload
    if p.slot == 'game.context_actions' then
        component = 'actions'
        payload = {actions = {{id = 'steam-trailers.fetch', label = 'Fetch Steam trailer & microtrailer'}}}
    elseif p.slot == 'settings.steam-trailers' then
        local settings, backoff = load('settings') or {}, load('backoff') or {}
        component = 'metadata-rows'
        payload = {rows = {{label = 'Quality', value = qualities[settings.quality] and settings.quality or '480p'},
            {label = 'Fetch for new games', value = settings.auto_fetch == true and 'On' or 'Off'},
            {label = 'Steam Store', value = backoff.attempts and 'Waiting after a failed request' or 'Ready'}}}
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
