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
    not_read = 'No se pudo leer por dónde iba la búsqueda',
    not_saved = 'No se pudo guardar el resultado de la búsqueda',
    not_queued = 'La búsqueda se quedó a medias, vuelve a intentarlo',
    unknown_action = 'Duplicate Finder no conoce esa acción',
}
local function failure(code)
    return encode({ok = false, code = code, error = said[code]})
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end

-- What a piece of the work gives, for the app.
local function answer(result, code)
    if result then return encode(result) end
    return failure(code)
end

-- ---- chain ----
-- Work too long for one job, as a chain of jobs. The same block in every plugin that has such work; it needs only
-- `rpc`, `encode` and `null`. It keeps where the work goes, so a job cut at any point is done again or passed on,
-- and it builds the new result beside the one he sees, which changes all at once at the end.
--
--   chain.start(p, state)      queues a new run that starts from `state`. It writes nothing: the job of a button may be
--                              at work at the same time as a piece, while the pieces always follow each other.
--   chain.run(p, step)         does the piece that the job `p` is for: `step(state)`, which ends in `chain.next` or
--                              `chain.publish`.
--   chain.put(values, result)  keeps values by name for the later pieces, or as part of the result.
--   chain.get(name)            one of them, or nil and why. One that is not there is an error too.
--   chain.key(name)            the key where it is stored, for a plugin that reads it by itself.
--   chain.next(state)          remembers `state` and queues the next piece.
--   chain.publish(summary)     shows the result of this run in place of the last one, which goes away.
--   chain.live()               the summary on show and the function that gets its values by name, or nil.
--
-- What fails gives nil and `not_read`, `not_saved` or `not_queued`. `start`, `run`, `next` and `publish` give
-- the answer for the app. A newer run takes the place of one that is half done and cleans what that one left.
local chain = {}
do
    local run, number, work, names, live, stamp, writes -- of the job being done

    local function read(key)
        local reply = rpc('kv.get', {key = key})
        if not reply then return nil, 'not_read' end
        return reply.value
    end

    -- Writing a value again does no harm and a repeated job must be able to change it, so each has its own name.
    local function write(key, value)
        writes = writes + 1
        return rpc('kv.set', {key = key, value = value}, key .. ':' .. stamp .. ':' .. encode(writes)) ~= nil
    end

    local function drop(owner, list)
        for name in list:gmatch('[^|]+') do
            if not write(owner .. '/' .. name, null) then return false end
        end
        return true
    end

    -- Everything of this run that is not the result on show, and with `all`, when it takes the place of another, also
    -- what that one left. A late retry of a finished run must not touch the newer one that is at work by then. The
    -- names go last, so that a cut here can be taken up again.
    local function clean(all)
        local mine = names and (all or names.run == run)
        if mine and not drop(names.run, names.work) then return false end
        if mine and not (live and live.run == names.run) and not drop(names.run, names.result) then return false end
        if live and live.before then
            if not drop(live.before.run, live.before.result) then return false end
            live.before = nil
            if not write('live', live) then return false end
        end
        if mine and not write('names', null) then return false end
        return not (work and (all or work.run == run)) or write('work', null)
    end

    -- The app names a job by the start of its kind: this one is "Actualizar la biblioteca". It queues a key only once.
    local function queue(state)
        local payload = {run = run, number = number, state = state}
        if not rpc('jobs.enqueue', {kind = 'library.step', payload = payload}, 'chain:' .. run .. ':' .. encode(number)) then
            return nil, 'not_queued'
        end
        return {ok = true, pending = true}
    end

    function chain.start(p, state)
        run, number = encode(p.job_id or 0) .. '-' .. encode(p.now_s or 0), 0
        return queue(state)
    end

    function chain.run(p, step)
        local asked, problem = p.payload, nil
        run, stamp, writes = asked.run, encode(p.now_s or 0), 0
        work, problem = read('work')
        if not problem then names, problem = read('names') end
        if not problem then live, problem = read('live') end
        if problem then return nil, problem end
        if live and live.run == run then
            clean()
            return {ok = true}
        end
        if work and work.run == run then
            number = work.number
            if number > asked.number then return queue() end -- It was cut between remembering the next piece and queueing it.
            return step(work.state)
        end
        if not asked.state then return {ok = true, superseded = true} end
        if (names or work or live and live.before) and not clean(true) then return nil, 'not_saved' end
        number, names = 0, {run = run, work = '|', result = '|'}
        if not write('names', names) then return nil, 'not_saved' end
        return step(asked.state)
    end

    function chain.key(name) return run .. '/' .. name end

    -- The names are written before the values: whatever is stored can always be found and cleaned.
    function chain.put(values, result)
        local list, known = result and 'result' or 'work', #names.work + #names.result
        for name in pairs(values) do
            if not names[list]:find('|' .. name .. '|', 1, true) then names[list] = names[list] .. name .. '|' end
        end
        if #names.work + #names.result > known and not write('names', names) then return nil, 'not_saved' end
        for name, value in pairs(values) do
            if not write(chain.key(name), value) then return nil, 'not_saved' end
        end
        return true
    end

    function chain.get(name)
        local value, problem = read(chain.key(name))
        if value == nil then return nil, problem or 'not_read' end
        return value
    end

    function chain.next(state)
        number = number + 1
        if not write('work', {run = run, number = number, state = state}) then return nil, 'not_saved' end
        return queue()
    end

    function chain.publish(summary)
        local before = live and {run = live.run, result = live.result} or nil
        local now = {run = run, result = names.result, summary = summary, before = before}
        if not write('live', now) then return nil, 'not_saved' end
        live = now
        clean() -- What is left if this is cut goes with the next run.
        return {ok = true}
    end

    function chain.live()
        local shown = read('live')
        if not shown then return nil end
        return shown.summary, function(name) return (read(shown.run .. '/' .. name)) end
    end
end
-- ---- end of chain ----

local function ui(slot, component, payload)
    return encode({slot = slot, component = component, payload = payload})
end

function metadata_resolve() return 'null' end

-- Do not fold a leading pronoun (I Am Alive) or X (Mega Man X).
local romans = {i = '1', ii = '2', iii = '3', iv = '4', v = '5', vi = '6', vii = '7',
    viii = '8', ix = '9', xi = '11', xii = '12', xiii = '13', xiv = '14', xv = '15', xvi = '16'}
local editions = {'game of the year edition', 'game of the year', 'goty edition', 'goty',
    'definitive edition', 'definitive', 'remastered edition', 'remastered', 'directors cut'}

local function numbered(name)
    local words = {}
    for word in name:gmatch('%S+') do
        words[#words + 1] = (#words > 0 and romans[word]) or word
    end
    return table.concat(words, ' ')
end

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
    return numbered(base), name, base, edition
end

-- The year of a release, or nothing: his library has placeholders such as 9998.
local function year_of(game)
    local year = tonumber(tostring(game.release_date):match('^%d%d%d%d'))
    if year and year >= 1950 and year <= 2100 then return year end
end

-- One group for each normalized title: `ids` in library order, `names`, its spellings in the order found, and for
-- each id its year and the place of its name.
local function add_game(groups, game)
    local key, name, base, edition = title_keys(game.name)
    if not key then return end
    local group = groups[key]
    if not group then
        group = {ids = {}, names = {}, years = {}, named = {}}
        groups[key] = group
        groups[#groups + 1] = key
    end
    local place
    for i, seen in ipairs(group.names) do
        if seen == name then
            group.exact, place = true, i
            break
        end
    end
    if not place then
        if group.names[1] then
            local _, _, first_base, first_edition = title_keys(group.names[1])
            group.edition = group.edition or first_edition ~= edition
            group.numeral = group.numeral or first_base ~= base
        end
        place = #group.names + 1
        group.names[place] = name
    end
    local at = #group.ids + 1
    group.ids[at], group.years[at], group.named[at] = game.id, year_of(game) or 0, place
end

-- The groups so far as text, much cheaper to read back than nested JSON. Normalized titles have no ASCII
-- punctuation, so none of it needs escaping. Most groups have one spelling, equal to the key.
local function pack(groups)
    local out = {}
    for i, key in ipairs(groups) do
        local group, copies = groups[key], {}
        for n, id in ipairs(group.ids) do copies[n] = encode(id) .. ':' .. encode(group.years[n]) .. ':' .. encode(group.named[n]) end
        local names = table.concat(group.names, ';')
        out[i] = key .. '|' .. (group.exact and 'x' or '') .. (group.edition and 'e' or '') .. (group.numeral and 'n' or '')
            .. '|' .. table.concat(copies, ',') .. '|' .. (names ~= key and names or '')
    end
    return table.concat(out, '/')
end

local function unpack_groups(text)
    local groups = {}
    for key, marks, copies, names in text:gmatch('([^|/]+)|(%a*)|([%d:,]+)|([^/]*)') do
        local group = {ids = {}, names = {}, years = {}, named = {}}
        for id, year, place in copies:gmatch('(%d+):(%d+):(%d+)') do
            local at = #group.ids + 1
            group.ids[at], group.years[at], group.named[at] = tonumber(id), tonumber(year), tonumber(place)
        end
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

-- Copies with exactly one title and years two or more apart may be another game with the same name: Duplicate
-- Hider does not put those together by itself. Gives the first and the last year.
local function years_apart(group)
    local first, last = {}, {}
    for i, year in ipairs(group.years) do
        local title = numbered(group.names[group.named[i]])
        if year > 0 then
            first[title] = math.min(first[title] or year, year)
            last[title] = math.max(last[title] or year, year)
        end
    end
    for title, year in pairs(first) do
        if last[title] - year >= 2 then return year, last[title] end
    end
end

-- The report has every group; `undecided` are the games of those that may be more than one game.
local function finish(groups, work)
    local clusters, undecided = list(), list()
    for _, key in ipairs(groups) do
        local group = groups[key]
        if #group.ids > 1 then
            local apart = years_apart(group) ~= nil
            clusters[#clusters + 1] = {title = key, game_ids = group.ids, exact = group.exact or nil,
                edition = group.edition or nil, numeral = group.numeral or nil, apart = apart or nil}
            if apart then undecided[#undecided + 1] = {game_ids = group.ids} end
        end
    end
    local saved, problem = chain.put({clusters = clusters, undecided = undecided}, true)
    if not saved then return nil, problem end
    return chain.publish({scanned = work.scanned, at = work.at, clusters = #clusters})
end

-- A page of titles fits in the steps of one call whatever their length.
local PAGE = 1000
local function scan_page(work)
    local page = rpc('games.query', {after_id = work.after, limit = PAGE, fields = {'name', 'release_date'}, include_hidden = true,
        hide_secondary_duplicates = false})
    if not page or not is_list(page.games) or (page.has_more and #page.games == 0) then
        return nil, 'library_unavailable'
    end
    local groups = unpack_groups(work.groups)
    for _, game in ipairs(page.games) do
        if not valid_id(game.id) or game.id <= work.after then return nil, 'library_unavailable' end
        work.after = game.id
        add_game(groups, game)
    end
    work.scanned = work.scanned + #page.games
    if not page.has_more then return finish(groups, work) end
    work.groups = pack(groups)
    return chain.next(work)
end

local function scan(p) return answer(chain.start(p, {after = 0, scanned = 0, at = p.generated_at or '', groups = ''})) end

function library_sync(raw) return scan(decode(raw)) end
function job_run(raw) return answer(chain.run(decode(raw), scan_page)) end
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
    if cluster.apart then out[#out + 1] = 'años distintos' end
    return table.concat(out, ', ')
end

-- The report keeps ids; the games are read now, with the names he gives them today. With `each`, only so many of a
-- cluster; without it, those he sees: neither hidden by him nor put behind another copy.
local SHOWN = 100
local MOST = 1000 -- games the app gives by their ids
local function read_games(clusters, each)
    local ids, games = list(), {}
    for _, cluster in ipairs(clusters) do
        if #ids + #cluster.game_ids > MOST then break end
        for i = 1, each or #cluster.game_ids do ids[#ids + 1] = cluster.game_ids[i] end
    end
    if #ids == 0 then return games end
    local reply = rpc('games.query', {game_ids = ids, fields = {'name', 'release_date'}, include_hidden = each ~= nil,
        hide_secondary_duplicates = each == nil})
    for _, game in ipairs(reply and reply.games or {}) do games[game.id] = game end
    return games
end

-- Those he still sees apart: he may have hidden one or said that they are the same game.
local function still_undecided(clusters)
    local games, out = read_games(clusters), {}
    for _, cluster in ipairs(clusters) do
        local now = {}
        for _, id in ipairs(cluster.game_ids) do
            if games[id] then add_game(now, games[id]) end
        end
        for _, key in ipairs(now) do
            local from, to = years_apart(now[key])
            if from then out[#out + 1] = {name = games[now[key].ids[1]].name, from = from, to = to} end
        end
    end
    return out
end

local function plain(name) return (name:gsub('<', '('):gsub('>', ')')) end

local function more(rows, hidden)
    if hidden > 0 then rows[#rows + 1] = {label = 'Y más', value = encode(hidden) .. ' juegos que no caben aquí'} end
end

function ui_resolve(raw)
    local slot = decode(raw).slot
    if slot == 'game.context_actions' then
        return ui(slot, 'actions', {actions = {{id = 'duplicate-finder.scan', label = 'Buscar copias parecidas en la biblioteca'}}})
    end
    if slot ~= 'settings.duplicate-finder' then return 'null' end
    local summary, get = chain.live()
    if not summary then return ui(slot, 'metadata-rows', {rows = {{label = 'Última búsqueda', value = 'Nunca'}}}) end
    local clusters, undecided = get('clusters') or {}, still_undecided(get('undecided') or {})
    local rows = {{label = 'Última búsqueda', value = day(summary.at)},
        {label = 'Juegos revisados', value = encode(summary.scanned)},
        {label = 'Mismo título con años distintos, no se juntan solos', value = encode(#undecided)}}
    for i = 1, math.min(SHOWN, #undecided) do
        local two = undecided[i]
        rows[#rows + 1] = {label = plain(two.name),
            value = 'Uno es de ' .. encode(two.from) .. ' y otro de ' .. encode(two.to) .. ', puede que no sean el mismo juego'}
    end
    more(rows, #undecided - SHOWN)
    rows[#rows + 1] = {label = 'Juegos con copias parecidas', value = encode(#clusters)}
    local shown = {}
    for i = 1, math.min(SHOWN, #clusters) do shown[i] = clusters[i] end
    local games = read_games(shown, 1)
    for _, cluster in ipairs(shown) do
        local first = games[cluster.game_ids[1]]
        rows[#rows + 1] = {label = plain(first and first.name or cluster.title),
            value = encode(#cluster.game_ids) .. ' copias: ' .. reasons(cluster)}
    end
    more(rows, #clusters - SHOWN)
    return ui(slot, 'metadata-rows', {rows = rows})
end
