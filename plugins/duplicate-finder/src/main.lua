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
    if once then args.idempotency_key = 'duplicate-finder:' .. once end
    local ok, raw = pcall(host_call, method, encode(args))
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if not parsed or type(result) ~= 'table' or result == null or result.ok == false then return nil end
    return result
end

local function valid_id(id)
    return type(id) == 'number' and id > 0 and id <= 9007199254740991 and id % 1 == 0
end

-- What he reads when something fails. `code` is for the tests and whoever looks at the job.
local said = {
    library_unavailable = 'No se pudo leer tu biblioteca',
    not_saved = 'No se pudo guardar el resultado de la búsqueda',
    not_queued = 'La búsqueda se quedó a medias, vuelve a intentarlo',
    unknown_action = 'Duplicate Finder no conoce esa acción',
}
local function failure(code)
    return encode({ok = false, code = code, error = said[code]})
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end

local function save(key, value, step)
    return rpc('kv.set', {key = key, value = value}, key .. ':' .. step)
end

local function load(key)
    local reply = rpc('kv.get', {key = key})
    return reply and reply.value
end

local function ui(slot, component, payload)
    return encode({slot = slot, component = component, payload = payload})
end

function metadata_resolve() return 'null' end

-- Do not fold a leading pronoun (I Am Alive) or X (Mega Man X).
local romans = {i = '1', ii = '2', iii = '3', iv = '4', v = '5', vi = '6', vii = '7',
    viii = '8', ix = '9', xi = '11', xii = '12', xiii = '13', xiv = '14', xv = '15', xvi = '16'}
local editions = {'game of the year edition', 'game of the year', 'goty edition', 'goty',
    'definitive edition', 'definitive', 'remastered edition', 'remastered', 'directors cut'}

local function title_keys(title)
    if type(title) ~= 'string' or #title > 256 then return end
    local name = title:lower()
    if name:find('[\128-\255]') then
        name = name:gsub('™', ''):gsub('®', ''):gsub('’', ''):gsub('–', ' '):gsub('—', ' ')
    end
    name = name:gsub("'", ''):gsub('[%p%s]+', ' '):gsub('^ ', ''):gsub(' $', '')
    if name == '' then return end
    local base, edition = name, ''
    for _, suffix in ipairs(editions) do
        if name:sub(-#suffix - 1) == ' ' .. suffix then
            base, edition = name:sub(1, -#suffix - 2), suffix
            break
        end
    end
    local words = {}
    for word in base:gmatch('%S+') do
        words[#words + 1] = (#words > 0 and romans[word]) or word
    end
    return table.concat(words, ' '), name, base, edition
end

-- One group for each normalized title: `ids` in library order and `names`, its spellings in the order found.
local function add_game(groups, game)
    local key, name, base, edition = title_keys(game.name)
    if not key then return end
    local group = groups[key]
    if not group then
        groups[key] = {ids = {game.id}, names = {name}}
        groups[#groups + 1] = key
        return
    end
    group.ids[#group.ids + 1] = game.id
    for _, seen in ipairs(group.names) do
        if seen == name then
            group.exact = true
            return
        end
    end
    local _, _, first_base, first_edition = title_keys(group.names[1])
    group.edition = group.edition or first_edition ~= edition
    group.numeral = group.numeral or first_base ~= base
    group.names[#group.names + 1] = name
end

-- The groups so far as text, much cheaper to read back than nested JSON. Normalized titles have no ASCII
-- punctuation, so none of it needs escaping. Most groups have one spelling, equal to the key.
local function pack(groups)
    local out = {}
    for i, key in ipairs(groups) do
        local group = groups[key]
        local names = table.concat(group.names, ';')
        out[i] = key .. '|' .. (group.exact and 'x' or '') .. (group.edition and 'e' or '') .. (group.numeral and 'n' or '')
            .. '|' .. table.concat(group.ids, ',') .. '|' .. (names ~= key and names or '')
    end
    return table.concat(out, '/')
end

local function unpack_groups(text)
    local groups = {}
    for key, marks, ids, names in text:gmatch('([^|/]+)|(%a*)|([%d,]+)|([^/]*)') do
        local group = {ids = {}, names = {}}
        for id in ids:gmatch('%d+') do group.ids[#group.ids + 1] = tonumber(id) end
        if names == '' then names = key end
        for name in names:gmatch('[^;]+') do group.names[#group.names + 1] = name end
        if marks ~= '' then
            group.exact = marks:find('x', 1, true) ~= nil
            group.edition = marks:find('e', 1, true) ~= nil
            group.numeral = marks:find('n', 1, true) ~= nil
        end
        groups[key] = group
        groups[#groups + 1] = key
    end
    return groups
end

local function finish(groups, scanned, at)
    local clusters = list()
    for _, key in ipairs(groups) do
        local group = groups[key]
        if #group.ids > 1 then
            clusters[#clusters + 1] = {title = key, game_ids = group.ids, exact = group.exact or nil,
                edition = group.edition or nil, numeral = group.numeral or nil}
        end
    end
    if not save('report', {scanned = scanned, clusters = clusters, at = at}, at) then return failure('not_saved') end
    save('scan', null, 'done')
    return encode({ok = true, scanned = scanned, clusters = #clusters})
end

-- A page of titles fits in the steps of one call whatever their length. The groups wait in `scan` between
-- jobs, and `run` tells a chain that a newer search has taken its place.
local PAGE = 1000
local KIND = 'duplicate-finder.page'
local function scan_page(run, after, groups, scanned, at)
    local page = rpc('games.query', {after_id = after, limit = PAGE, fields = {'name'}, include_hidden = true,
        hide_secondary_duplicates = false})
    if not page or not is_list(page.games) or (page.has_more and #page.games == 0) then
        return failure('library_unavailable')
    end
    for _, game in ipairs(page.games) do
        if not valid_id(game.id) or game.id <= after then return failure('library_unavailable') end
        after = game.id
        add_game(groups, game)
    end
    scanned = scanned + #page.games
    if not page.has_more then return finish(groups, scanned, at) end
    local state = {run = run, after = after, scanned = scanned, at = at, groups = pack(groups)}
    if not save('scan', state, encode(after)) then return failure('not_saved') end
    if not rpc('jobs.enqueue', {kind = KIND, payload = {run = run, after = after}}, 'page:' .. encode(run) .. ':' .. encode(after)) then
        return failure('not_queued')
    end
    return encode({ok = true, pending = true, scanned = scanned})
end

local function scan(p) return scan_page(p.job_id or 0, 0, {}, 0, p.generated_at or '') end

function library_sync(raw) return scan(decode(raw)) end
function job_run(raw)
    local p = decode(raw)
    local next_page, state = p.payload or {}, load('scan')
    if p.kind ~= KIND or type(state) ~= 'table' or state.run ~= next_page.run or state.after ~= next_page.after then
        return '{"ok":true,"superseded":true}'
    end
    return scan_page(state.run, state.after, unpack_groups(state.groups), state.scanned, state.at)
end
function action_invoke(raw)
    local p = decode(raw)
    if p.action_id ~= 'duplicate-finder.scan' then return failure('unknown_action') end
    return scan(p)
end

local function day(at)
    local year, month, date = tostring(at):match('^(%d+)%-(%d+)%-(%d+)')
    return year and date .. '/' .. month .. '/' .. year or 'Nunca'
end

local function reasons(cluster)
    local out = {}
    if cluster.exact then out[#out + 1] = 'mismo título' end
    if cluster.edition then out[#out + 1] = 'otra edición' end
    if cluster.numeral then out[#out + 1] = 'otra forma de escribir el número' end
    return table.concat(out, ', ')
end

-- The report keeps ids; the names are read now, as he writes them today.
local SHOWN = 100
local function shown_names(clusters)
    local ids, names = list(), {}
    for i = 1, math.min(SHOWN, #clusters) do ids[i] = clusters[i].game_ids[1] end
    if #ids == 0 then return names end
    local reply = rpc('games.query', {game_ids = ids, fields = {'name'}, include_hidden = true})
    for _, game in ipairs(reply and reply.games or {}) do names[game.id] = game.name end
    return names
end

function ui_resolve(raw)
    local slot = decode(raw).slot
    if slot == 'game.context_actions' then
        return ui(slot, 'actions', {actions = {{id = 'duplicate-finder.scan', label = 'Buscar copias parecidas en la biblioteca'}}})
    end
    if slot ~= 'settings.duplicate-finder' then return 'null' end
    local report = load('report')
    if type(report) ~= 'table' or not is_list(report.clusters) then
        return ui(slot, 'metadata-rows', {rows = {{label = 'Última búsqueda', value = 'Nunca'}}})
    end
    local clusters = report.clusters
    local names, rows = shown_names(clusters), {{label = 'Última búsqueda', value = day(report.at)},
        {label = 'Juegos revisados', value = encode(report.scanned)},
        {label = 'Juegos con copias parecidas', value = encode(#clusters)}}
    for i = 1, math.min(SHOWN, #clusters) do
        local cluster = clusters[i]
        local name = names[cluster.game_ids[1]] or cluster.title
        rows[#rows + 1] = {label = (name:gsub('<', '('):gsub('>', ')')),
            value = encode(#cluster.game_ids) .. ' copias: ' .. reasons(cluster)}
    end
    if #clusters > SHOWN then
        rows[#rows + 1] = {label = 'Y más', value = encode(#clusters - SHOWN) .. ' juegos que no caben aquí'}
    end
    return ui(slot, 'metadata-rows', {rows = rows})
end
