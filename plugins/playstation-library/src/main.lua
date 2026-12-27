-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local null = {}
local escapes = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

-- Build the substitution table once, not once per escaped byte.
local ESC_MAP = {['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
    ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t', [string.char(127)] = '\\u007f'}
for i = 0, 31 do
    local c = string.char(i)
    ESC_MAP[c] = ESC_MAP[c] or string.format('\\u%04x', i)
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

-- Only encode locally built objects, nonempty lists, strings, booleans and integers.
local function encode(v)
    if v == null or v == nil then return 'null' end
    if type(v) == 'number' then return string.format('%.0f', v) end
    if type(v) == 'boolean' then return tostring(v) end
    if type(v) == 'string' then
        if not v:find('["\\%c]') then return '"' .. v .. '"' end
        return '"' .. v:gsub('["\\%c]', ESC_MAP) .. '"'
    end
    local out = {}
    if #v > 0 then
        for i, item in ipairs(v) do out[i] = encode(item) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    for k, item in pairs(v) do out[#out + 1] = encode(k) .. ':' .. encode(item) end
    return '{' .. table.concat(out, ',') .. '}'
end

local function rpc(method, args)
    local ok, raw = pcall(host_call, method, encode(args))
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if not parsed or result == null then return nil end
    if result ~= true and type(result) ~= 'table' then return nil end
    if type(result) == 'table' and (result.error or result.ok == false) then return nil end
    return result
end

local function valid_id(id)
    return type(id) == 'number' and id > 0 and id <= 9007199254740991 and id % 1 == 0
end

local function failure(reason)
    return encode({ok = false, error = reason})
end

local store, plugin, label = 'playstation', 'playstation-library', 'PlayStation'

local function record(v)
    return type(v) == 'table' and v ~= null
end

local function text(v)
    if type(v) == 'string' and #v <= 1024 and v:find('%S') and not v:find('%c') then return v end
end

local function document(v)
    if type(v) ~= 'string' then return v end
    local ok, parsed = pcall(decode, v)
    if ok then return parsed end
end

-- The broker binds an opaque account session to the provider, never to a URL parameter.
local function fetch(url)
    local reply = rpc('http.request', {url = url, method = 'GET', provider = plugin})
    if not record(reply) or (reply.status_code or reply.status) ~= 200 then return nil end
    local body = reply.body
    if record(body) and type(body[1]) == 'number' then
        local bytes = {}
        for i, b in ipairs(body) do
            if type(b) ~= 'number' or b < 0 or b > 255 or b % 1 ~= 0 then return nil end
            bytes[i] = string.char(b)
        end
        body = table.concat(bytes)
    end
    return document(body)
end

local function game(id)
    return {plugin_id = plugin, source = store, store_game_id = id}
end

-- Only an exact source on the game is evidence. A routing plugin_id on the
-- envelope is not. Fail closed if any supplied provenance contradicts it.
local function owned(p)
    if p.game ~= nil and not record(p.game) then return nil end
    local g = p.game or p
    local seen = p.game ~= nil and g.plugin_id == plugin
    for _, field in ipairs({'source', 'primary_source', 'source_plugin'}) do
        if p[field] ~= nil and p[field] ~= store and p[field] ~= plugin then return nil end
        if g[field] ~= nil then
            if g[field] ~= store and g[field] ~= plugin then return nil end
            seen = true
        end
    end
    if not seen or (p.plugin_id ~= nil and p.plugin_id ~= plugin) then return nil end
    if g.plugin_id ~= nil and g.plugin_id ~= plugin then return nil end
    if p.store_game_id ~= nil and p.store_game_id ~= g.store_game_id then return nil end
    return g
end

local function progress(p, percent, status)
    local job = valid_id(p.job_id) and p.job_id or text(p.job_id)
    rpc('jobs.progress', {job_id = job, percent = percent, status = status})
end

local played_url = 'https://m.np.playstation.com/api/gamelist/v2/users/me/titles'
local trophy_url = 'https://m.np.playstation.com/api/trophy/v1/users/me/trophyTitles'
local context_id, context_label = 'playstation.refresh', 'Refresh PlayStation data'

local function store_id(v)
    if type(v) == 'string' and #v <= 64 and v:match('^[A-Za-z0-9][A-Za-z0-9_%-]*$') then
        return v:upper()
    end
end

-- Accept complete, ordered time components only. A missing duration is not zero.
local function duration(s)
    if type(s) ~= 'string' or #s > 32 or s:sub(1, 1) ~= 'P' then return nil end
    local days = s:match('^P(%d+)D')
    local pos = days and #days + 3 or 2
    local total = (tonumber(days) or 0) * 86400.0
    if s:sub(pos, pos) == 'T' then
        if pos == #s then return nil end
        pos = pos + 1
        local time = 0.0
        for _, unit in ipairs({'H', 'M', 'S'}) do
            local digits = s:match('^(%d+)' .. unit, pos)
            if digits then pos = pos + #digits + 1 end
            time = time * 60 + (tonumber(digits) or 0)
        end
        total = total + time
    elseif not days then
        return nil
    end
    if pos == #s + 1 and total <= 9007199254740991 then return total end
end

local platform_names = {PS3 = 'PS3', PS4 = 'PS4', PS5 = 'PS5', PSVITA = 'Vita', VITA = 'Vita'}
local function platforms(value)
    if not text(value) then return nil end
    local result, seen = {}, {}
    for token in value:upper():gmatch('[^,]+') do
        local key = token:gsub('%s', ''):gsub('_GAME$', '')
        local platform = platform_names[key]
        if platform and not seen[platform] then
            result[#result + 1] = platform
            seen[platform] = true
        end
    end
    if #result > 0 then return result end
end

local function cover(url)
    if text(url) and url:match('^https://image%.api%.playstation%.com/[^%s\\#]+$')
        and not url:find('[^!-~]') then return url end
end

local function played_at(value)
    if not text(value) then return nil end
    local zone = value:match('^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d(.*)$')
    if not zone then return nil end
    zone = zone:gsub('^%.%d+', '')
    if zone == 'Z' or zone:match('^[+-]%d%d:%d%d$') then return value end
end

local function page(data, url, field, offset, online)
    local response
    if data ~= nil then
        response = document(data)
    elseif online then
        response = fetch(url .. '?limit=8&offset=' .. encode(offset))
    else
        return {}
    end
    if not record(response) then return nil end
    local list = response[field]
    if list == nil and response.totalItemCount == 0 then return {} end
    if list == nil and (#response > 0 or next(response) == nil) then list = response end
    if not record(list) or (#list == 0 and next(list)) then return nil end
    local more = response.nextOffset
    if not valid_id(more) or more <= offset then more = nil end
    if not more and #list > 0 and valid_id(response.totalItemCount) and offset + #list < response.totalItemCount then
        more = offset + #list
    end
    return list, more
end

local function played_rows(played)
    local rows, by_np = {}, {}
    for _, item in ipairs(played or {}) do
        if record(item) then
            local id = store_id(item.titleId or item.id)
            if id then
                local row = game(id)
                row.name = text(item.name) or text(item.titleName)
                row.platforms = platforms(item.platform) or platforms(item.category)
                row.last_activity = played_at(item.lastPlayedDateTime or item.lastPlayedAt)
                row.playtime_baseline_s = duration(item.playDuration)
                if row.playtime_baseline_s then row.playtime_merge_policy = 'baseline_only_preserve_native' end
                row.cover_url = cover(item.imageUrl) or cover(item.coverUrl)
                rows[id] = row
                local np = store_id(item.npCommunicationId)
                if np then
                    row.np_communication_id = np
                    by_np[np] = row
                end
            end
        end
    end
    return rows, by_np
end

-- Never match on title text: ports can share a name without sharing trophies.
local function add_trophies(rows, by_np, trophies)
    for _, item in ipairs(trophies or {}) do
        if record(item) then
            local np = store_id(item.npCommunicationId)
            local id = store_id(item.titleId) or (by_np[np] and by_np[np].store_game_id) or np
            if id then
                local row = rows[id] or game(id)
                row.name = row.name or text(item.trophyTitleName)
                row.platforms = row.platforms or platforms(item.trophyTitlePlatform)
                row.cover_url = row.cover_url or cover(item.trophyTitleIconUrl)
                row.np_communication_id = np or row.np_communication_id
                rows[id] = row
            end
        end
    end
end

local function collect(p)
    local offset = p.offset or 0
    if offset ~= 0 and not valid_id(offset) then return nil, 'invalid_offset' end
    local titles, awards = p.played_json, p.trophy_json
    if p.web_json ~= nil then
        local combined = document(p.web_json)
        if not record(combined) then return nil, 'invalid_page' end
        if combined.trophyTitles then awards = awards or combined end
        if combined.titles or not combined.trophyTitles then titles = titles or combined end
    end
    -- Supplied pages are always offline, including metadata lookups.
    local online = titles == nil and awards == nil and p.sync_web_api ~= false
    local played, next_played = page(titles, played_url, 'titles', offset, online)
    local trophies, next_trophy = page(awards, trophy_url, 'trophyTitles', offset, online)
    local rows, by_np = played_rows(played)
    add_trophies(rows, by_np, trophies)
    return rows, {played_failed = played == nil, trophy_failed = trophies == nil,
        next_played_offset = next_played, next_trophy_offset = next_trophy}
end

function metadata_resolve(raw)
    local p = decode(raw)
    local id = store_id(p.store_game_id)
    if not id or not (p.web_json or p.played_json or p.trophy_json) then return 'null' end
    local rows = collect(p)
    if rows and rows[id] then return encode(rows[id]) end
    return 'null'
end

-- Frame free text by byte length; IDs and platform tokens cannot contain ':'.
local function frame(value)
    local s = value or ''
    return #s .. ':' .. s
end

local function propose(row, result)
    row.idempotency_key = table.concat({plugin, 'game', 'v1', row.store_game_id, frame(row.name),
        row.platforms and table.concat(row.platforms, ',') or '', encode(row.playtime_baseline_s),
        frame(row.last_activity), frame(row.cover_url), row.np_communication_id or ''}, ':')
    local reply = rpc('games.propose', row)
    if not reply then
        result.rejected = result.rejected + 1
        return
    end
    result.proposed = result.proposed + 1
    if not row.cover_url or not record(reply) or not valid_id(reply.game_id) then return end
    local key = table.concat({plugin, 'cover', encode(reply.game_id), row.store_game_id, frame(row.cover_url)}, ':')
    if not rpc('media.import', {game_id = reply.game_id, role = 'cover', url = row.cover_url,
        replace_policy = 'atomic_new_file', idempotency_key = key}) then
        result.media_failed = result.media_failed + 1
    end
end

local function sync(p, target)
    progress(p, 0, 'scanning')
    local rows, result = collect(p)
    if not rows then
        progress(p, 100, result)
        return failure(result)
    end
    local count = 0
    for _ in pairs(rows) do count = count + 1 end
    if count > 16 then
        progress(p, 100, 'page_too_large')
        return failure('page_too_large')
    end
    result.proposed, result.rejected, result.media_failed = 0, 0, 0
    for id, row in pairs(rows) do
        if not target or target == id then propose(row, result) end
    end
    result.ok = not result.played_failed and not result.trophy_failed and result.rejected == 0
        and result.media_failed == 0 and (not target or result.proposed == 1)
    progress(p, 100, result.ok and 'succeeded' or 'failed')
    return encode(result)
end

local function invoke_context(p, id) return sync(p, id) end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end
function library_sync(raw) return sync(decode(raw)) end

function job_run(raw)
    local p = decode(raw)
    local kind = p.kind or p.job
    if kind and kind ~= store .. '.sync' then return failure('unknown_job') end
    return sync(p)
end

function action_invoke(raw)
    local p = decode(raw)
    local action = p.action or p.action_id
    if action == store .. '.sync' then return sync(p) end
    if action == store .. '.auth' then
        local reply = rpc('auth.request', {provider = plugin, flow = 'system_browser',
            redirect_uri = 'playcaddy://auth/' .. plugin})
        if not reply then return failure('auth_failed') end
        return '{"ok":true}'
    end
    if action ~= context_id then return failure('unknown_action') end
    local g = owned(p)
    local id = g and store_id(g.store_game_id)
    if not id then return failure('invalid_game') end
    return invoke_context(p, id)
end

function ui_resolve(raw)
    local p = decode(raw)
    local component, payload
    if p.slot == 'settings.' .. plugin then
        component = 'metadata-rows'
        payload = {rows = {{label = 'Provider', value = label},
            {label = 'Sign in', value = 'System browser'}}}
    else
        local g = owned(p)
        if not g then return 'null' end
        if p.slot == 'game.badges' then
            component = 'badges'
            payload = {badges = {{id = store .. '-store', label = label}}}
        elseif p.slot == 'game.context_actions' then
            local id = store_id(g.store_game_id)
            if not id then return 'null' end
            component = 'actions'
            payload = {actions = {{id = context_id, label = context_label,
                params = {source = store, store_game_id = id}}}}
        end
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
