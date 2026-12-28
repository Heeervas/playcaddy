-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local MAX_JSON = 1048576 -- one message of the host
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
    assert(type(s) == 'string' and #s <= MAX_JSON)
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
    -- Plain searches cost no steps for each byte, and an answer of a store is one long string full of escapes.
    local slash = 0
    local function quoted()
        local parts
        pos = pos + 1
        while true do
            if slash < pos then slash = find(s, '\\', pos, true) or #s + 1 end
            local stop = find(s, '"', pos, true)
            if stop and stop < slash then
                local text = sub(s, pos, stop - 1)
                pos = stop + 1
                if not parts then return text end
                parts[#parts + 1] = text
                return table.concat(parts)
            end
            assert(slash < #s)
            parts = parts or {}
            parts[#parts + 1] = sub(s, pos, slash - 1)
            local esc = sub(s, slash + 1, slash + 1)
            pos = slash + 2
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

-- `once` names a write, so that the same one repeated by a job changes nothing.
local function rpc(method, args, once)
    if once then args.idempotency_key = 'playstation-library:' .. once end
    local ok, raw = pcall(host_call, method, encode(args))
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if not parsed or type(result) ~= 'table' or result == null or result.ok == false then return nil end
    return result
end

local function valid_id(id)
    return type(id) == 'number' and id > 0 and id <= 9007199254740991 and id % 1 == 0
end

local function record(v)
    return type(v) == 'table' and v ~= null and not is_list(v)
end

local function text(v)
    if type(v) == 'string' and #v <= 1024 and v:find('%S') and not v:find('%c') then return v end
end

local store, plugin, label = 'playstation', 'playstation-library', 'PlayStation'
-- What he reads when something fails. `code` is for the tests and whoever looks at the job.
local said = {
    no_account = 'Conecta primero tu cuenta de PlayStation para traer tus juegos',
    auth_failed = 'PlayCaddy no pudo abrir el inicio de sesión de PlayStation',
    web_failed = 'PlayStation no dio la lista de tus juegos, inténtalo más tarde',
    not_found = 'Tu cuenta de PlayStation no tiene datos de este juego',
    not_saved = 'No se pudieron guardar tus juegos de PlayStation',
    no_trophies = 'Tus juegos de PlayStation ya están, pero faltan las listas de trofeos',
    no_cover = 'Las horas ya están, pero no se pudo traer la carátula',
    not_here = 'Este juego no es de PlayStation',
    unknown_action = 'PlayStation no conoce esa acción',
}
local function failure(code)
    return encode({ok = false, code = code, error = said[code]})
end
-- The list ended before its end: he reads how far it got.
local function partial(found, what)
    local got = encode(#found.items) .. ' de tus ' .. (found.total and found.total > #found.items and encode(found.total) .. ' ' or '') .. what
    return encode({ok = false, code = 'partial', error = 'Se trajeron ' .. got .. ' de ' .. label .. ', el resto sigue como estaba'})
end

local function document(v)
    if type(v) ~= 'string' then return nil end
    local ok, parsed = pcall(decode, (v:gsub('^\239\187\191', '')))
    if ok then return parsed end
end

local PLAYED = 'https://m.np.playstation.com/api/gamelist/v2/users/me/titles'
local TROPHIES = 'https://m.np.playstation.com/api/trophy/v1/users/me/trophyTitles'

local function store_id(v)
    if type(v) == 'string' and #v <= 64 and v:match('^[A-Za-z0-9][A-Za-z0-9_%-]*$') then return v:upper() end
end

local function game(id, name)
    return {store_game_id = id, name = text(name)}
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

-- The app keeps his session and adds it to the request; here it is only a word that names it.
local function account()
    local reply = rpc('auth.request', {provider = plugin, interactive = false})
    return reply and text(reply.handle)
end

-- An answer of the app, whose body is text inside text, without the objects of these names. They are most of it, and
-- reading them would take the steps that the games need.
local UNREAD = {'\\"concept\\"', '\\"media\\"', '\\"definedTrophies\\"', '\\"earnedTrophies\\"'}
local function trimmed(body)
    for _, name in ipairs(UNREAD) do
        local out, at = {}, 1
        while true do
            local _, colon = body:find(name, at, true)
            local open, close
            if colon then open, close = body:find('^%s*:%s*%b{}', colon + 1) end
            if not open then break end
            out[#out + 1] = body:sub(at, colon) .. ':null'
            at = close + 1
        end
        out[#out + 1] = body:sub(at)
        body = table.concat(out)
    end
    return body
end

-- `room` is how many bytes there are still steps for in this call.
local READABLE = 230000
local function fetch(url, handle, room)
    local ask = {url = url, auth_handle = handle, timeout_ms = 10000, max_response_bytes = 900000}
    local ok, answer = pcall(host_call, 'http.request', encode(ask))
    answer = ok and trimmed(answer) or ''
    if #answer > room then return nil, room end
    local reply = document(answer)
    return record(reply) and reply.status_code == 200 and document(reply.body), room - #answer
end

local function save(key, value, step)
    return rpc('kv.set', {key = key, value = value}, key .. ':' .. step)
end

local function load(key)
    local reply = rpc('kv.get', {key = key})
    return reply and record(reply.value) and reply.value or nil
end

-- The games of `rows` in batches, in the order of their ids. The store does not always give a name: such a
-- row can only be about a game that is already here, and is sent alone because the app refuses it otherwise.
local BATCH = 50
local function propose(rows, step)
    local ids, batch, sent, failed = {}, list(), 0, false
    for id in pairs(rows) do ids[#ids + 1] = id end
    table.sort(ids)
    local function send()
        if #batch == 0 then return end
        if not rpc('games.propose', {games = batch}, 'games:' .. step .. ':' .. batch[1].store_game_id) then failed = true end
        sent, batch = sent + #batch, list()
    end
    for _, id in ipairs(ids) do
        local row = rows[id]
        if row.name then
            batch[#batch + 1] = row
            if #batch == BATCH then send() end
        elseif rpc('games.propose', row, 'game:' .. step .. ':' .. id) then
            sent = sent + 1
        end
    end
    send()
    return not failed, sent
end

-- One of the two lists, `whole` only when it has as many different games as PlayStation announced. `key` is the field
-- of their id. A page without a new one, or another total than before, ends it: pages that move while they are read
-- leave games out.
local PAGE = 100
local function all_pages(url, field, key, handle, room)
    local found, offset, first, seen, unreadable = {items = {}}, 0, nil, {}, 0
    while true do
        local page
        page, room = fetch(url .. '?limit=' .. encode(PAGE) .. '&offset=' .. encode(offset), handle, room)
        found.room = room
        if not record(page) then return found end
        local items, total = page[field], valid_id(page.totalItemCount) and page.totalItemCount or 0
        local moved, before = first and total ~= first, #found.items
        first, found.total = first or total, math.max(total, found.total or 0)
        if not is_list(items) then
            found.whole = page.totalItemCount == 0 and not moved
            return found
        end
        for _, item in ipairs(items) do
            local id = record(item) and store_id(item[key])
            if not id then
                unreadable = unreadable + 1
            elseif not seen[id] then
                seen[id] = true
                found.items[#found.items + 1] = item
            end
        end
        offset = offset + #items
        if moved then return found end
        if offset >= total and (total > 0 or #items < PAGE) then
            found.whole = #found.items + unreadable >= total
            return found
        end
        if #found.items == before then return found end
    end
end

local function played_rows(played)
    local rows, by_trophies = {}, {}
    for _, item in ipairs(played) do
        local id = record(item) and store_id(item.titleId)
        if id then
            local row = game(id, text(item.name) or text(item.titleName))
            row.platforms = platforms(item.platform) or platforms(item.category)
            row.last_activity = played_at(item.lastPlayedDateTime)
            row.playtime_baseline_s = duration(item.playDuration)
            row.cover_url = cover(item.imageUrl)
            rows[id] = row
            local np = store_id(item.npCommunicationId)
            if np then by_trophies[np] = row end
        end
    end
    return rows, by_trophies
end

-- The trophies of a PS4 or PS5 game do not say which game of the first list they are, so those only complete
-- what that list has. Older consoles are only in this one. Titles are never compared: two versions share it.
local function add_trophies(rows, by_trophies, trophies)
    for _, item in ipairs(trophies) do
        local np = record(item) and store_id(item.npCommunicationId)
        if np then
            local row, on = by_trophies[np], platforms(item.trophyTitlePlatform) or {}
            if not row and on[1] and not table.concat(on, ' '):find('PS[45]') then
                row = game(np)
                rows[np] = row
            end
            if row then
                row.name = row.name or text(item.trophyTitleName)
                row.platforms = row.platforms or (on[1] and on) or nil
                row.cover_url = row.cover_url or cover(item.trophyTitleIconUrl)
            end
        end
    end
end

local function add_cover(id, url, step)
    return rpc('media.import', {game_id = id, role = 'cover', url = url}, 'cover:' .. encode(id) .. ':' .. step)
end

-- All his games, or only the one with the id `target`, with its cover.
local function sync(p, pressed, target)
    local handle, step = account(), encode(p.job_id or 0)
    if not handle then
        local last = load('last')
        if last and last.account then save('last', {at = last.at, account = false}, step) end
        return pressed and failure('no_account') or '{"ok":true,"proposed":0}'
    end
    rpc('jobs.progress', {job_id = p.job_id, status = 'Buscando tus juegos de ' .. label})
    local played = all_pages(PLAYED, 'titles', 'titleId', handle, READABLE)
    local trophies = all_pages(TROPHIES, 'trophyTitles', 'npCommunicationId', handle, played.room)
    local rows, by_trophies = played_rows(played.items)
    add_trophies(rows, by_trophies, trophies.items)
    if target then
        if not rows[target] then return failure(played.whole and trophies.whole and 'not_found' or 'web_failed') end
        rows = {[target] = rows[target]}
    end
    local covers = {}
    for id, row in pairs(rows) do
        covers[id], row.cover_url = row.cover_url, nil
    end
    local saved, sent = propose(rows, step)
    if not saved then return failure('not_saved') end
    if target then
        if covers[target] and not add_cover(p.game_id, covers[target], step) then return failure('no_cover') end
    elseif not played.whole and #played.items > 0 then
        return partial(played, 'juegos')
    elseif not trophies.whole and #trophies.items > 0 then
        return partial(trophies, 'listas de trofeos')
    elseif not trophies.whole or not played.whole then
        return failure(played.whole and #played.items > 0 and 'no_trophies' or 'web_failed')
    end
    save('last', {at = p.generated_at, account = true}, step)
    return encode({ok = true, proposed = sent})
end

function library_sync(raw) return sync(decode(raw)) end
function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end
function metadata_resolve() return 'null' end
function job_run() return failure('unknown_action') end

-- The id this store gave to the game, from the row the app sends.
local function owned(p)
    for _, source in ipairs(record(p.game) and is_list(p.game.sources) and p.game.sources or {}) do
        if source.plugin_id == plugin then return store_id(source.store_game_id) end
    end
end

local function sign_in()
    if not rpc('auth.request', {provider = plugin, flow = 'system_browser'}) then return failure('auth_failed') end
    return '{"ok":true}'
end

local function refresh(p)
    local id = owned(p)
    if not id then return failure('not_here') end
    return sync(p, true, id)
end

function action_invoke(raw)
    local p = decode(raw)
    if p.action_id == store .. '.sync' then return sync(p, true) end
    if p.action_id == store .. '.auth' then return sign_in() end
    if p.action_id == store .. '.refresh' then return refresh(p) end
    return failure('unknown_action')
end

local function day(at)
    local year, month, date = tostring(at):match('^(%d+)%-(%d+)%-(%d+)')
    return year and date .. '/' .. month .. '/' .. year or 'Nunca'
end

local function settings()
    local last, after, games = load('last') or {}, 0, 0
    while true do
        local page = rpc('games.query', {after_id = after, limit = 1500, fields = {'store'}, include_hidden = true})
        if not page or not is_list(page.games) or #page.games == 0 then break end
        for _, row in ipairs(page.games) do
            if row.store == store then
                games = games + 1
            end
        end
        if not page.has_more then break end
        after = page.games[#page.games].id
    end
    return {rows = {{label = 'Cuenta de ' .. label, value = last.account and 'Conectada' or 'Sin conectar'},
        {label = 'Última sincronización', value = day(last.at)},
        {label = 'Juegos en tu biblioteca, con los ocultos', value = encode(games)}}}
end

function ui_resolve(raw)
    local p = decode(raw)
    local component, payload
    if p.slot == 'settings.' .. plugin then
        component, payload = 'metadata-rows', settings()
    elseif p.slot == 'game.badges' and owned(p) then
        component, payload = 'badges', {badges = {{label = label, tone = 'muted'}}}
    elseif p.slot == 'game.context_actions' and owned(p) and (load('last') or {}).account then
        component, payload = 'actions', {actions = {{id = store .. '.refresh', label = 'Traer de PlayStation las horas y la carátula'}}}
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
