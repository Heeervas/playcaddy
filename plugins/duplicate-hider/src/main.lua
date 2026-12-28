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
    if once then args.idempotency_key = 'duplicate-hider:' .. once end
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
    not_saved = 'No se pudo guardar qué copias van juntas',
    not_queued = 'Las copias se quedaron a medio agrupar, vuelve a intentarlo',
    no_copy = 'Esa copia ya no está entre las de este juego',
    hidden_copy = 'Esa copia la ocultaste tú, muéstrala antes de ponerla delante',
    not_installed = 'Esa copia no está instalada en este PC',
    not_launched = 'No se pudo abrir esa copia',
    unknown_action = 'Duplicate Hider no conoce esa acción',
}
local function failure(code)
    return encode({ok = false, code = code, error = said[code]})
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end
function metadata_resolve() return 'null' end

local function save(key, value, step)
    return rpc('kv.set', {key = key, value = value}, key .. ':' .. step)
end

local function load(key)
    local reply = rpc('kv.get', {key = key})
    return reply and reply.value
end

local romans = {i = '1', ii = '2', iii = '3', iv = '4', v = '5', vi = '6', vii = '7',
    viii = '8', ix = '9', xi = '11', xii = '12', xiii = '13', xiv = '14', xv = '15', xvi = '16'}

local function normalize(title)
    if type(title) ~= 'string' or #title > 256 then return '' end
    local name = title:lower()
    if name:find('[\128-\255]') then
        name = name:gsub('™', ''):gsub('®', ''):gsub('’', ''):gsub('–', ' '):gsub('—', ' ')
    end
    name = name:gsub("'", ''):gsub('[%p%s]+', ' ')
    local words = {}
    for word in name:gmatch('%S+') do
        -- Keep a leading I ("I Am Alive") or standalone X as a word.
        words[#words + 1] = (#words > 0 and romans[word]) or word
    end
    return table.concat(words, ' ')
end

-- From the store he would rather play on to the last one.
local stores = {'steam', 'gog', 'epic', 'ea', 'ubisoft', 'battlenet', 'xbox', 'playstation', 'xbox-cloud', 'amazon', 'oculus', 'other'}
local labels = {steam = 'Steam', gog = 'GOG', epic = 'Epic', ea = 'EA', ubisoft = 'Ubisoft', battlenet = 'Battle.net',
    xbox = 'Xbox', playstation = 'PlayStation', ['xbox-cloud'] = 'Xbox Cloud', amazon = 'Amazon', oculus = 'Oculus', other = 'Sin tienda'}
local ranks = {}
for rank, store in ipairs(stores) do ranks[store] = rank end

local FIELDS = {'name', 'store', 'is_installed', 'is_hidden', 'is_favorite', 'effective_playtime_s'}
local function copy(game)
    return {id = game.id, rank = ranks[game.store] or ranks.other, installed = game.is_installed == true,
        hidden = game.is_hidden == true, favorite = game.is_favorite == true, seconds = game.effective_playtime_s or 0}
end

-- A copy he hid himself never goes first: the game would disappear from the library.
local function preferred(a, b)
    if a.hidden ~= b.hidden then return b.hidden end
    if (a.chosen or false) ~= (b.chosen or false) then return a.chosen or false end
    if a.installed ~= b.installed then return a.installed end
    if a.rank ~= b.rank then return a.rank < b.rank end
    if a.seconds ~= b.seconds then return a.seconds > b.seconds end
    if a.favorite ~= b.favorite then return a.favorite end
    return a.id < b.id
end

local function propose(key, members, primary, step)
    local ids = list()
    for i, member in ipairs(members) do ids[i] = member.id end
    return rpc('duplicates.propose', {group_key = key, primary_game_id = primary, member_game_ids = ids},
        'copies:' .. key .. ':' .. encode(primary) .. ':' .. step)
end

-- The whole library is read by a chain of jobs, each page left in `page:<n>`, and the last job groups it.
-- `run` tells a chain that a newer one has taken its place. Normalized titles have no ASCII punctuation, so
-- the pages are plain text, much cheaper to read back than JSON.
local PAGE = 1000
local MOST = 256 -- copies of one game that the app accepts
local KIND = 'duplicate-hider.page'

local function pack(games)
    local out = {}
    for _, game in ipairs(games) do
        local key = normalize(game.name)
        if key ~= '' then
            local item = copy(game)
            local marks = (item.installed and 'i' or '') .. (item.hidden and 'h' or '') .. (item.favorite and 'f' or '')
            out[#out + 1] = key .. '|' .. marks .. '|' .. encode(item.id) .. ',' .. encode(item.rank) .. ',' .. encode(item.seconds)
        end
    end
    return table.concat(out, '/')
end

local function add_page(groups, text)
    for key, marks, id, rank, seconds in text:gmatch('([^|/]+)|(%a*)|(%d+),(%d+),(%d+)') do
        local members = groups[key]
        if not members then
            members = {}
            groups[key] = members
            groups[#groups + 1] = key
        end
        members[#members + 1] = {id = tonumber(id), rank = tonumber(rank), seconds = tonumber(seconds),
            installed = marks:find('i', 1, true) ~= nil, hidden = marks:find('h', 1, true) ~= nil,
            favorite = marks:find('f', 1, true) ~= nil}
    end
end

local function group_all(work)
    local step, groups, chosen, grouped = encode(work.run), {}, {}, 0
    for n = 1, work.pages do
        local page = load('page:' .. encode(n))
        if type(page) ~= 'table' or page.run ~= work.run then return failure('library_unavailable') end
        add_page(groups, page.text)
    end
    local choices = rpc('kv.get', {key = 'choices'})
    if not choices then return failure('library_unavailable') end
    for _, id in ipairs(is_list(choices.value) and choices.value or {}) do chosen[id] = true end
    for _, key in ipairs(groups) do
        local members = groups[key]
        if #members > 1 and #members <= MOST then
            local first = members[1]
            for _, member in ipairs(members) do
                member.chosen = chosen[member.id]
                if preferred(member, first) then first = member end
            end
            if not propose(key, members, first.id, step) then return failure('not_saved') end
            grouped = grouped + 1
        end
    end
    for n = 1, work.pages do save('page:' .. encode(n), null, 'done:' .. step) end
    save('work', null, 'done:' .. step)
    return encode({ok = true, games = work.games, grouped = grouped})
end

local function read_page(work)
    local page = rpc('games.query', {after_id = work.after, limit = PAGE, fields = FIELDS, include_hidden = true,
        hide_secondary_duplicates = false})
    if not page or not is_list(page.games) or (page.has_more and #page.games == 0) then return failure('library_unavailable') end
    for _, game in ipairs(page.games) do
        if not valid_id(game.id) or game.id <= work.after then return failure('library_unavailable') end
        work.after = game.id
    end
    work.games, work.pages, work.read = work.games + #page.games, work.pages + 1, not page.has_more
    local step = encode(work.run) .. ':' .. encode(work.pages)
    if not save('page:' .. encode(work.pages), {run = work.run, text = pack(page.games)}, step) or not save('work', work, step) then
        return failure('not_saved')
    end
    if not rpc('jobs.enqueue', {kind = KIND, payload = {run = work.run, pages = work.pages}}, step) then return failure('not_queued') end
    return encode({ok = true, pending = true, games = work.games})
end

local function regroup(p) return read_page({run = p.job_id or 0, after = 0, games = 0, pages = 0}) end

function library_sync(raw) return regroup(decode(raw)) end
function job_run(raw)
    local p = decode(raw)
    local asked, work = p.payload or {}, load('work')
    if p.kind ~= KIND or type(work) ~= 'table' or work.run ~= asked.run or work.pages ~= asked.pages then
        return '{"ok":true,"superseded":true}'
    end
    if work.read then return group_all(work) end
    return read_page(work)
end

-- The copies of one game as they are now, by id, and which of them the library shows, if they are grouped.
local function copies(id)
    if not valid_id(id) then return nil end
    local reply = rpc('games.query', {game_id = id, include_duplicates = true, include_hidden = true,
        hide_secondary_duplicates = false, fields = FIELDS})
    if not reply or not is_list(reply.games) then return nil end
    local key
    for _, game in ipairs(reply.games) do
        if game.id == id then key = normalize(game.name) end
    end
    if not key or key == '' then return nil end
    local members, shown, seen = {}, nil, {}
    for _, game in ipairs(reply.games) do
        if normalize(game.name) == key then
            local item = copy(game)
            local store = labels[stores[item.rank]]
            seen[store] = (seen[store] or 0) + 1
            item.label = seen[store] > 1 and store .. ' (' .. encode(seen[store]) .. ')' or store
            members[#members + 1] = item
            if item.id == reply.primary_game_id then shown = item.id end
        end
    end
    if #members < 2 then return nil end
    return members, shown, key
end

local function show(p, place)
    local members, _, key = copies(p.game_id)
    local target = members and members[place]
    if not target then return failure('no_copy') end
    if target.hidden then return failure('hidden_copy') end
    local step, others = encode(p.job_id or 0), {}
    for _, member in ipairs(members) do others[member.id] = true end
    -- His choice is kept, so that grouping everything again does not undo it.
    local reply = rpc('kv.get', {key = 'choices'})
    if not reply then return failure('not_saved') end
    local choices = list()
    for _, id in ipairs(is_list(reply.value) and reply.value or {}) do
        if not others[id] then choices[#choices + 1] = id end
    end
    choices[#choices + 1] = target.id
    if not propose(key, members, target.id, step) or not save('choices', choices, step) then return failure('not_saved') end
    return encode({ok = true, game_id = target.id})
end

local function play(p, place)
    local members = copies(p.game_id)
    local target = members and members[place]
    if not target then return failure('no_copy') end
    if not target.installed then return failure('not_installed') end
    local step = 'launch:' .. encode(target.id) .. ':' .. (p.request_id or encode(p.job_id or 0))
    if not rpc('launch.request', {game_id = target.id}, step) then return failure('not_launched') end
    return encode({ok = true, game_id = target.id})
end

function action_invoke(raw)
    local p = decode(raw)
    if p.action_id == 'duplicates.recompute' then return regroup(p) end
    local verb, place = tostring(p.action_id):match('^duplicates%.(%a+)%.(%d)$')
    if verb == 'show' then return show(p, tonumber(place)) end
    if verb == 'play' then return play(p, tonumber(place)) end
    return failure('unknown_action')
end

-- A click only brings back an id that is in the manifest, so the ids name a copy by its place.
local PLACES = 8
local function buttons(id, members, shown)
    local out = {}
    for place = 1, math.min(PLACES, #members) do
        local item = members[place]
        if item.installed and item.id ~= id then
            out[#out + 1] = {id = 'duplicates.play.' .. encode(place), label = 'Jugar la copia: ' .. item.label}
        end
    end
    for place = 1, math.min(PLACES, #members) do
        local item = members[place]
        if not item.hidden and item.id ~= shown then
            out[#out + 1] = {id = 'duplicates.show.' .. encode(place), label = 'Mostrar en la biblioteca la copia: ' .. item.label}
        end
    end
    return out
end

-- Each store once, the one of the copy on show in colour. Having no store is not worth a badge.
local function store_badges(members, shown)
    local out, by_rank = {}, {}
    for _, item in ipairs(members) do
        if item.rank ~= ranks.other and not by_rank[item.rank] then
            by_rank[item.rank] = {label = labels[stores[item.rank]], tone = 'body'}
            out[#out + 1] = by_rank[item.rank]
        end
        if item.id == shown and by_rank[item.rank] then by_rank[item.rank].tone = 'accent' end
    end
    return out
end

local function status(item, shown)
    local out = {item.installed and 'Instalada' or 'Sin instalar'}
    if item.hidden then out[2] = 'la ocultaste' end
    if item.id == shown then out[#out + 1] = 'es la que se muestra' end
    return table.concat(out, ', ')
end

function ui_resolve(raw)
    local p = decode(raw)
    local component, field, items
    local members, shown = copies(p.game_id)
    if p.slot == 'game.context_actions' then
        component, field, items = 'actions', 'actions', members and buttons(p.game_id, members, shown) or {}
        if not shown then items[#items + 1] = {id = 'duplicates.recompute', label = 'Agrupar las copias de toda la biblioteca'} end
    elseif members and p.slot == 'game.badges' then
        component, field, items = 'badges', 'badges', store_badges(members, shown)
    elseif members and p.slot == 'details.game-relations' then
        component, field, items = 'metadata-rows', 'rows', {}
        for i, item in ipairs(members) do items[i] = {label = item.label, value = status(item, shown)} end
    end
    if not items or #items == 0 then return 'null' end
    return encode({slot = p.slot, component = component, payload = {[field] = items}})
end
