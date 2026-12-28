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

-- `once` names a write, so that the same one repeated by a job changes nothing.
local function rpc(method, args, once)
    if once then args.idempotency_key = 'ea-library:' .. once end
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

local store, plugin, label = 'ea', 'ea-library', 'EA'
-- What he reads when something fails. `code` is for the tests and whoever looks at the job.
local said = {
    no_account = 'Conecta primero tu cuenta de EA para traer tus juegos',
    auth_failed = 'PlayCaddy no pudo abrir el inicio de sesión de EA',
    web_failed = 'EA no dio la lista de tus juegos, inténtalo más tarde',
    unreadable = 'No se entendieron los archivos de EA App en este PC',
    not_launched = 'No se pudo abrir EA App',
    not_installed = 'Este juego no está instalado en este PC',
    not_saved = 'No se pudieron guardar tus juegos de EA',
    not_here = 'Este juego no es de EA',
    unknown_action = 'EA no conoce esa acción',
}
local function failure(code)
    return encode({ok = false, code = code, error = said[code]})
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

local patterns = {'installerdata.xml', 'install.json'}
local endpoint = 'https://api1.origin.com/ecommerce2/user/me/entitlements'

local function store_id(v)
    if type(v) == 'string' and #v <= 128 and v:match('^[a-zA-Z0-9][a-zA-Z0-9_.:%-]*$') then return v end
end

local function play_uri(id) return 'origin2://game/launch/?offerIds=' .. id end

local function filename(path)
    return (path:match('^.*[/\\](.*)$') or path):lower()
end

local function parent(path)
    return text(path:match('^(.*)[/\\]'))
end

local fields = {offerid = 'offerId', displayname = 'displayName', gametitle = 'gameTitle',
    installlocation = 'installLocation', installdir = 'installDir', executable = 'executable'}

local function xml_text(value)
    local start = value:find('%S')
    if not start then return nil end
    local last = #value - value:reverse():find('%S') + 1
    value = value:sub(start, last)
    if value:find('&', 1, true) then
        value = value:gsub('&lt;', '<'):gsub('&gt;', '>'):gsub('&quot;', '"')
        value = value:gsub('&apos;', "'"):gsub('&amp;', '&')
    end
    return text(value)
end

-- Restricted installer XML: consume each tag once. No DTD, external entities,
-- or searches for a closing tag across an unbounded suffix.
local function installer(xml)
    if #xml > 65536 then return nil end
    local pos = xml:sub(1, 3) == '\239\187\191' and 4 or 1
    local stack, data, root, declared = {}, {}, false, false
    while true do
        local open = xml:find('<', pos, true)
        if not open then break end
        if #stack == 0 and xml:sub(pos, open - 1):find('%S') then return nil end
        local close = xml:find('>', open + 1, true)
        if not close then return nil end
        local tag = xml:sub(open + 1, close - 1)
        local top = stack[#stack]
        if top and top.key and tag:sub(1, 1) ~= '/' then return nil end
        if tag:sub(1, 3) == '!--' then
            local stop = xml:find('-->', open + 4, true)
            if not stop then return nil end
            close = stop + 2
        elseif tag:find('<', 1, true) then
            return nil
        elseif tag:sub(1, 1) == '?' then
            if declared or root or #stack ~= 0 or not tag:match('^%?xml%s+version%s*=')
                or tag:sub(-1) ~= '?' then return nil end
            declared = true
        elseif tag:sub(1, 1) == '/' then
            local name = tag:sub(2)
            if not top or name ~= top.name then return nil end
            stack[#stack] = nil
            local key = top.key
            if key then
                local val = xml_text(xml:sub(pos, open - 1))
                if val then
                    if key == 'offerId' and data[key] then return nil end
                    data[key] = val
                elseif key == 'offerId' and not data[key] then
                    return nil
                end
            end
        else
            local stop = tag:find('[%s/]') or #tag + 1
            local name = tag:sub(1, stop - 1)
            if name == '' or name:find('[^%w_.:%-]') or #stack >= 32 or (#stack == 0 and root) then return nil end
            root = true
            if tag:sub(-1) ~= '/' then
                stack[#stack + 1] = {name = name, key = fields[name:lower()]}
            end
        end
        pos = close + 1
    end
    if root and #stack == 0 and not xml:find('%S', pos) then return data end
end

local function scan_file(file, rows)
    local name, info = filename(file.path), nil
    if name == 'installerdata.xml' and type(file.content) == 'string' then
        info = installer(file.content)
    elseif name == 'install.json' then
        info = document(file.content)
    end
    local id = record(info) and (store_id(info.offerId) or store_id(info.offerID))
    if not id then return false end
    local directory = safe_dir(info.installLocation) or safe_dir(info.installDir) or safe_dir(parent(file.path))
    rows[id] = installed(game(id, text(info.displayName) or text(info.gameTitle)), directory, info.installSize)
    return true
end

local function web_games(page)
    local items = record(page) and (page.entitlements or page.entitlement) or page
    if not is_list(items) then return nil end
    local rows = {}
    for _, item in ipairs(items) do
        if record(item) and (not item.status or item.status == 'ACTIVE') then
            local id = store_id(item.offerId) or store_id(item.offerID)
            if id then rows[id] = game(id, text(item.displayName) or text(item.title) or text(item.name)) end
        end
    end
    return rows
end

local PLAY = 'Jugar en EA App'

-- The app keeps his session and adds it to the request; here it is only a word that names it.
local function account()
    local reply = rpc('auth.request', {provider = plugin, interactive = false})
    return reply and text(reply.handle)
end

local function fetch(url, handle)
    local reply = rpc('http.request', {url = url, auth_handle = handle, timeout_ms = 10000, max_response_bytes = 900000})
    if reply and reply.status_code == 200 then return document(reply.body) end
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
    local online = handle and web_games(fetch(endpoint, handle))
    for id, row in pairs(online or {}) do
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
    if handle and not online then return failure('web_failed') end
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
    if not p.game.is_installed then return failure('not_installed') end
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
    elseif p.slot == 'game.context_actions' and owned(p) and play_uri(owned(p)) and p.game.is_installed then
        component, payload = 'actions', {actions = {{id = store .. '.play', label = PLAY}}}
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
