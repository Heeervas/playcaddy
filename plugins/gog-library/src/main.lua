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
    if once then args.idempotency_key = 'gog-library:' .. once end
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

local store, plugin, label = 'gog', 'gog-library', 'GOG'
-- What he reads when something fails. `code` is for the tests and whoever looks at the job.
local said = {
    no_account = 'Conecta primero tu cuenta de GOG para traer tus juegos',
    auth_failed = 'PlayCaddy no pudo abrir el inicio de sesión de GOG',
    web_failed = 'GOG no dio la lista de tus juegos, inténtalo más tarde',
    unreadable = 'No se entendieron los archivos de GOG Galaxy en este PC',
    not_launched = 'No se pudo abrir GOG Galaxy',
    not_saved = 'No se pudieron guardar tus juegos de GOG',
    not_here = 'Este juego no es de GOG',
    unknown_action = 'GOG no conoce esa acción',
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

-- Allow local install roots, but never UNC/device paths or parent segments.
local function safe_dir(v)
    if not text(v) or v:find('[|&;`$<>^"]') or v:find('^ ') or v:find('^[/\\][/\\]') then return nil end
    -- A colon is valid only in a rooted drive prefix.
    local start = v:match('^[a-zA-Z]:[/\\]') and 3 or 1
    if v:find(':', start, true) or ('/' .. v .. '/'):find('[/\\]%.%. *[/\\]') then return nil end
    return v
end

local function game(id, name)
    return {store_game_id = id, name = text(name)}
end

local function installed(row, directory, size)
    row.is_installed = true
    row.install_directory = directory
    if valid_id(size) then row.install_size = size end
    return row
end

local patterns = {'goggame-*.info'}
local endpoint = 'https://embed.gog.com/account/getFilteredProducts?mediaType=1&page='

local function store_id(v)
    if valid_id(v) then return encode(v) end
    if type(v) == 'string' and #v <= 20 and v:match('^[1-9]%d*$') then return v end
end

-- Galaxy has no address that starts a game, only the one of its page.
local function play_uri(id) return 'goggalaxy://openGameView/' .. id end

local function filename(path)
    return (path:match('^.*[/\\](.*)$') or path):lower()
end

local function parent(path)
    return text(path:match('^(.*)[/\\]'))
end

local function scan_file(file, rows)
    local id, info = filename(file.path):match('^goggame%-(%d+)%.info$'), document(file.content)
    if not id or not record(info) or store_id(info.gameId) ~= id then return false end
    -- An extra has its own file beside the one of its game.
    local root = store_id(info.rootGameId)
    if not root or root == id then rows[id] = installed(game(id, info.name), safe_dir(parent(file.path)), info.installSize) end
    return true
end

local PLAY = 'Abrir en GOG Galaxy'

-- The app keeps his session and adds it to the request; here it is only a word that names it.
local function account()
    local reply = rpc('auth.request', {provider = plugin, interactive = false})
    return reply and text(reply.handle)
end

-- Reading an answer costs steps for each byte, and one call has steps for about this many.
local READABLE = 230000
local function fetch(url, handle, room)
    local reply = rpc('http.request', {url = url, auth_handle = handle, timeout_ms = 10000, max_response_bytes = 900000})
    local body = reply and reply.status_code == 200 and reply.body
    if type(body) == 'string' and #body <= room then return document(body), room - #body end
end

-- The list of his games, `whole` only when every page came and has as many different games as GOG announced. A page
-- without a new game, or another total than before, ends it: pages that move while they are read leave games out.
local function web_games(handle)
    local found, room = {items = {}}, READABLE
    local number, pages, seen, unreadable = 0, nil, {}, 0
    while number < (pages or 1) do
        local page
        page, room = fetch(endpoint .. encode(number + 1), handle, room)
        if not record(page) or not is_list(page.products) then return found end
        number = number + 1
        local last, total = valid_id(page.totalPages) and page.totalPages or 1, valid_id(page.totalProducts) and page.totalProducts or 0
        local moved, before = pages and (last ~= pages or total ~= found.total), #found.items
        pages, found.total = pages or last, math.max(total, found.total or 0)
        for _, item in ipairs(page.products) do
            local id = record(item) and store_id(item.id)
            if not id then
                unreadable = unreadable + 1
            elseif not seen[id] then
                seen[id] = true
                found.items[#found.items + 1] = game(id, item.title)
            end
        end
        if moved or pages > 1 and #found.items == before then return found end
    end
    found.whole = #found.items + unreadable >= found.total
    return found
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

-- Everything only adds: what is missing, unreadable or refused never means that a game is not installed.
local function sync(p, pressed)
    local rows, broken, understood = {}, 0, 0
    rpc('jobs.progress', {job_id = p.job_id, status = 'Buscando tus juegos de ' .. label})
    local reply = rpc('fs.read', {scope = store, patterns = patterns})
    local files = reply and is_list(reply.files) and reply.files
    for _, file in ipairs(files or {}) do
        if record(file) and text(file.path) and scan_file(file, rows) then
            understood = understood + 1
        else
            broken = broken + 1
        end
    end
    local handle = account()
    local online = handle and web_games(handle)
    for _, row in ipairs(online and online.items or {}) do
        local id = row.store_game_id
        if rows[id] then
            rows[id].name = rows[id].name or row.name
        else
            rows[id] = row
        end
    end
    local step = encode(p.job_id or 0)
    for id, row in pairs(rows) do
        row.actions = play_uri(id) and {{ordinal = 0, name = PLAY, action_type = 'url', path = play_uri(id), is_play_action = true}} or nil
    end
    local saved, sent = propose(rows, step)
    if not saved then return failure('not_saved') end
    if online and not online.whole then
        return #online.items > 0 and partial(online, 'juegos') or failure('web_failed')
    end
    if broken > 0 and understood == 0 then return failure('unreadable') end
    if pressed and not handle and sent == 0 then return failure('no_account') end
    if handle or files then save('last', {at = p.generated_at, account = handle ~= nil}, step) end
    return encode({ok = true, proposed = sent, unreadable_files = broken})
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

local function play(p)
    local id = owned(p)
    local uri = id and play_uri(id)
    if not uri then return failure('not_here') end
    local request = {game_id = p.game_id, action_type = 'url', path = uri}
    if not rpc('launch.request', request, 'play:' .. (p.request_id or encode(p.job_id or 0))) then return failure('not_launched') end
    return '{"ok":true}'
end

function action_invoke(raw)
    local p = decode(raw)
    if p.action_id == store .. '.sync' then return sync(p, true) end
    if p.action_id == store .. '.auth' then return sign_in() end
    if p.action_id == store .. '.play' then return play(p) end
    return failure('unknown_action')
end

local function day(at)
    local year, month, date = tostring(at):match('^(%d+)%-(%d+)%-(%d+)')
    return year and date .. '/' .. month .. '/' .. year or 'Nunca'
end

local function settings()
    local last, after, games, ready = load('last') or {}, 0, 0, 0
    while true do
        local page = rpc('games.query', {after_id = after, limit = 1500, fields = {'store', 'is_installed'}, include_hidden = true})
        if not page or not is_list(page.games) or #page.games == 0 then break end
        for _, row in ipairs(page.games) do
            if row.store == store then
                games = games + 1
                if row.is_installed then ready = ready + 1 end
            end
        end
        if not page.has_more then break end
        after = page.games[#page.games].id
    end
    return {rows = {{label = 'Cuenta de ' .. label, value = last.account and 'Conectada' or 'Sin conectar'},
        {label = 'Última sincronización', value = day(last.at)},
        {label = 'Juegos en tu biblioteca, con los ocultos', value = encode(games)},
        {label = 'De ellos, instalados en este PC', value = encode(ready)}}}
end

function ui_resolve(raw)
    local p = decode(raw)
    local component, payload
    if p.slot == 'settings.' .. plugin then
        component, payload = 'metadata-rows', settings()
    elseif p.slot == 'game.badges' and owned(p) then
        component, payload = 'badges', {badges = {{label = label, tone = 'muted'}}}
    elseif p.slot == 'game.context_actions' and owned(p) and play_uri(owned(p)) then
        component, payload = 'actions', {actions = {{id = store .. '.play', label = PLAY}}}
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
