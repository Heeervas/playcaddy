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
    if not ok then return nil, tostring(raw) end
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
    not_read = 'No se pudo leer qué copias van juntas',
    not_saved = 'No se pudo guardar qué copias van juntas',
    not_apart = 'Hay copias que no se pudieron separar, se intentará otra vez al agrupar',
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

-- What outlives a run: `choices`, the copies he put first; `said`, which games he said are the same or not; and
-- `made`, the groups of this plugin.
local function load(key)
    local reply = rpc('kv.get', {key = key})
    if not reply then return nil, 'not_read' end
    return reply.value
end

-- `step` is different each time that a job is done.
local function save(key, value, step)
    return rpc('kv.set', {key = key, value = value}, key .. ':' .. step)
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

-- The year of a release, or nothing: his library has placeholders such as 9998.
local function year_of(game)
    local year = tonumber(tostring(game.release_date):match('^%d%d%d%d'))
    if year and year >= 1950 and year <= 2100 then return year end
end

local FIELDS = {'name', 'store', 'release_date', 'is_installed', 'is_hidden', 'is_favorite', 'effective_playtime_s'}
local function copy(game)
    return {id = game.id, rank = ranks[game.store] or ranks.other, installed = game.is_installed == true,
        hidden = game.is_hidden == true, favorite = game.is_favorite == true, seconds = game.effective_playtime_s or 0, year = year_of(game)}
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

-- What he said about two games, as `|3:7|12:40|` for the same and for not the same.
local function pair(a, b) return a < b and encode(a) .. ':' .. encode(b) or encode(b) .. ':' .. encode(a) end

local function read_said()
    local value, problem = load('said')
    if problem then return nil, problem end
    local answers = {same = {}, other = {}}
    for kind, found in pairs(answers) do
        for two in (value and value[kind] or ''):gmatch('%d+:%d+') do found[two] = true end
    end
    return answers
end

local function said_text(answers)
    local out = {}
    for kind, found in pairs(answers) do
        local all = {}
        for two in pairs(found) do all[#all + 1] = two end
        table.sort(all)
        out[kind] = table.concat(all, '|')
    end
    return out
end

local function by_id(a, b) return a.id < b.id end

-- The copies with one title in sets of the same game. What he said goes first, and a no before a yes. Then sets go
-- together by themselves when they have copies of equal years or one apart, or when the year of one is not known and
-- there is no doubt about which game it is. Everything goes by id, so the order of `members` changes nothing.
local function split(members, answers)
    local sets = {}
    for i, member in ipairs(members) do sets[i] = {member, windows = {}} end
    table.sort(sets, function(a, b) return a[1].id < b[1].id end)

    local function allowed(set, other)
        for _, a in ipairs(set) do
            for _, b in ipairs(other) do
                if answers.other[pair(a.id, b.id)] then return false end
            end
        end
        return true
    end
    local function join_all(reason)
        local i = 1
        while i < #sets do
            local joined = false
            for j = i + 1, #sets do
                if reason(sets[i], sets[j]) and allowed(sets[i], sets[j]) then
                    local other = table.remove(sets, j)
                    for _, member in ipairs(other) do sets[i][#sets[i] + 1] = member end
                    for window in pairs(other.windows) do sets[i].windows[window] = true end
                    joined = true
                    break
                end
            end
            -- A set that has grown may now go with one it had nothing to do with.
            i = joined and 1 or i + 1
        end
    end
    local function same(set, other)
        for _, a in ipairs(set) do
            for _, b in ipairs(other) do
                if answers.same[pair(a.id, b.id)] then return true end
            end
        end
        return false
    end
    local function near(set, other)
        for window in pairs(set.windows) do
            if other.windows[window] then return true end
        end
        return false
    end

    -- A window is a year and the next one, from the first year there is: 2009 and 2010 go together, 2011 does not.
    local by_year, first = {}, nil
    for _, set in ipairs(sets) do
        if set[1].year then by_year[#by_year + 1] = set end
    end
    table.sort(by_year, function(a, b) return a[1].year < b[1].year end)
    for _, set in ipairs(by_year) do
        if not first or set[1].year - first > 1 then first = set[1].year end
        set.windows[first] = true
    end
    join_all(same)
    join_all(near)
    local dated = 0
    for _, set in ipairs(sets) do dated = dated + (next(set.windows) and 1 or 0) end
    for _, set in ipairs(sets) do
        if dated <= 1 or not next(set.windows) then set.windows.unknown = true end
    end
    join_all(near)
    for _, set in ipairs(sets) do table.sort(set, by_id) end
    table.sort(sets, function(a, b) return a[1].id < b[1].id end)
    return sets
end

local MOST = 256 -- copies of one game that the app accepts

-- The groups that the copies of one title make, added to `wanted`. One that he has hidden whole has nothing to show,
-- and the app does not keep it. A title has no '#'.
local function add_groups(wanted, title, sets, chosen)
    for _, set in ipairs(sets) do
        if #set > 1 and #set <= MOST then
            local first, ids = nil, list()
            for i, member in ipairs(set) do
                member.chosen, ids[i] = chosen[member.id], member.id
                if not first or preferred(member, first) then first = member end
            end
            if not first.hidden then
                wanted[#wanted + 1] = {group_key = title .. '#' .. encode(set[1].id), primary_game_id = first.id, member_game_ids = ids}
            end
        end
    end
end

local function propose(group, step)
    local done, why = rpc('duplicates.propose', group, 'copies:' .. group.group_key .. ':' .. step)
    -- A game he has removed since, or a group that the app has already undone: nothing is left to do.
    return done or tostring(why):find('not_found', 1, true) ~= nil
end

-- Makes `wanted` be all the groups of this plugin. `made` has every group there may be before the app is asked for
-- it, and loses it only once it is gone.
local function commit(wanted, step)
    local made, problem = load('made')
    if problem then return nil, problem end
    local now, all, kept, old = {}, {}, {}, {}
    for i, group in ipairs(wanted) do now[group.group_key], all[i], kept[i] = true, group.group_key, group.group_key end
    for name in tostring(made or ''):gmatch('[^|]+') do
        if not now[name] then all[#all + 1], old[#old + 1] = name, name end
    end
    if not save('made', table.concat(all, '|'), 'more:' .. step) then return nil, 'not_saved' end
    for _, group in ipairs(wanted) do
        if not propose(group, step) then return nil, 'not_saved' end
    end
    for _, name in ipairs(old) do
        if not propose({group_key = name, primary_game_id = 0, member_game_ids = list()}, step) then kept[#kept + 1] = name end
    end
    if not save('made', table.concat(kept, '|'), 'done:' .. step) then return nil, 'not_saved' end
    if #kept > #wanted then return nil, 'not_apart' end
    return true
end

local function read_choices()
    local value, problem = load('choices')
    if problem then return nil, problem end
    local chosen = {}
    for _, id in ipairs(is_list(value) and value or {}) do chosen[id] = true end
    return chosen
end

-- The whole library is read a page for each job, and the last job groups it. Normalized titles have no ASCII
-- punctuation, so the pages are plain text, much cheaper to read back than JSON.
local PAGE = 1000

local function pack(games)
    local out = {}
    for _, game in ipairs(games) do
        local key = normalize(game.name)
        if key ~= '' then
            local item = copy(game)
            local marks = (item.installed and 'i' or '') .. (item.hidden and 'h' or '') .. (item.favorite and 'f' or '')
            out[#out + 1] = key .. '|' .. marks .. '|' .. encode(item.id) .. ',' .. encode(item.rank) .. ',' .. encode(item.seconds)
                .. ',' .. encode(item.year or 0)
        end
    end
    return table.concat(out, '/')
end

local function add_page(titles, text)
    for key, marks, id, rank, seconds, year in text:gmatch('([^|/]+)|(%a*)|(%d+),(%d+),(%d+),(%d+)') do
        local members = titles[key]
        if not members then
            members = {}
            titles[key] = members
            titles[#titles + 1] = key
        end
        members[#members + 1] = {id = tonumber(id), rank = tonumber(rank), seconds = tonumber(seconds),
            installed = marks:find('i', 1, true) ~= nil, hidden = marks:find('h', 1, true) ~= nil,
            favorite = marks:find('f', 1, true) ~= nil, year = year ~= '0' and tonumber(year) or nil}
    end
end

local function group_all(work, step)
    local titles, wanted = {}, {}
    for n = 1, work.pages do
        local text, problem = chain.get('page:' .. encode(n))
        if not text then return nil, problem end
        add_page(titles, text)
    end
    local answers, problem = read_said()
    if not answers then return nil, problem end
    local chosen, unread = read_choices()
    if not chosen then return nil, unread end
    -- `apart` has the copies of each title that is more than one game, for `look`.
    local apart = {}
    for _, title in ipairs(titles) do
        local sets = #titles[title] > 1 and split(titles[title], answers) or {}
        add_groups(wanted, title, sets, chosen)
        if #sets > 1 then
            local ids = {}
            for i, member in ipairs(titles[title]) do ids[i] = encode(member.id) end
            apart[#apart + 1] = table.concat(ids, ',')
        end
    end
    local saved, unsaved = chain.put({apart = table.concat(apart, '|')}, true)
    if not saved then return nil, unsaved end
    local done, why = commit(wanted, step)
    if not done then return nil, why end
    return chain.publish({games = work.games, grouped = #wanted, at = work.at})
end

local function read_page(work)
    local page = rpc('games.query', {after_id = work.after, limit = PAGE, fields = FIELDS, include_hidden = true,
        hide_secondary_duplicates = false})
    if not page or not is_list(page.games) or (page.has_more and #page.games == 0) then return nil, 'library_unavailable' end
    for _, game in ipairs(page.games) do
        if not valid_id(game.id) or game.id <= work.after then return nil, 'library_unavailable' end
        work.after = game.id
    end
    work.games, work.pages, work.read = work.games + #page.games, work.pages + 1, not page.has_more
    local saved, problem = chain.put({['page:' .. encode(work.pages)] = pack(page.games)})
    if not saved then return nil, problem end
    return chain.next(work)
end

local function time_of(p) return encode(p.job_id or 0) .. ':' .. encode(p.now_s or 0) end

local function regroup(p) return answer(chain.start(p, {after = 0, games = 0, pages = 0, at = p.generated_at or ''})) end

function library_sync(raw) return regroup(decode(raw)) end
function job_run(raw)
    local p = decode(raw)
    return answer(chain.run(p, function(work)
        if work.read then return group_all(work, time_of(p)) end
        return read_page(work)
    end))
end

-- The app finds the copies of a game by its group and by the letters of its title, for which Quest II is not Quest 2.
-- The last round knows the rest of those that are not grouped.
local function add_apart(id, games)
    local _, get = chain.live()
    local ids, known = list(), {}
    for _, game in ipairs(games) do known[game.id] = true end
    for copies in tostring(get and get('apart') or ''):gmatch('[^|]+') do
        if (',' .. copies .. ','):find(',' .. encode(id) .. ',', 1, true) then
            for other in copies:gmatch('%d+') do
                if not known[tonumber(other)] then ids[#ids + 1] = tonumber(other) end
            end
        end
    end
    if #ids == 0 then return end
    local reply = rpc('games.query', {game_ids = ids, include_hidden = true, hide_secondary_duplicates = false, fields = FIELDS})
    for _, game in ipairs(reply and reply.games or {}) do games[#games + 1] = game end
end

-- The game with this id as it is now: `title`; `all`, the games with that title by id; `sets`, those that are the
-- same game; `mine`, the set it is in; and `shown`, which of that set the library shows, if they are grouped.
local function look(id)
    if not valid_id(id) then return nil, 'no_copy' end
    local reply = rpc('games.query', {game_id = id, include_duplicates = true, include_hidden = true,
        hide_secondary_duplicates = false, fields = FIELDS})
    if not reply or not is_list(reply.games) then return nil, 'library_unavailable' end
    add_apart(id, reply.games)
    local answers, problem = read_said()
    if not answers then return nil, problem end
    local it = {id = id, all = {}, answers = answers}
    for _, game in ipairs(reply.games) do
        if game.id == id then it.title = normalize(game.name) end
    end
    if not it.title or it.title == '' then return nil, 'no_copy' end
    for _, game in ipairs(reply.games) do
        if normalize(game.name) == it.title then it.all[#it.all + 1] = copy(game) end
    end
    table.sort(it.all, by_id)
    it.sets = split(it.all, answers)
    for _, set in ipairs(it.sets) do
        for _, item in ipairs(set) do
            if item.id == id then it.mine = set end
        end
    end
    local seen = {}
    for _, item in ipairs(it.mine) do
        local store = labels[stores[item.rank]]
        seen[store] = (seen[store] or 0) + 1
        item.label = seen[store] > 1 and store .. ' (' .. encode(seen[store]) .. ')' or store
        if item.id == reply.primary_game_id and #it.mine > 1 then it.shown = item.id end
    end
    return it
end

local function show(p, place)
    local it, problem = look(p.game_id)
    if not it then return failure(problem) end
    local target = #it.mine > 1 and it.mine[place]
    if not target then return failure('no_copy') end
    if target.hidden then return failure('hidden_copy') end
    -- His choice is kept, so that grouping everything again does not undo it.
    local chosen, why = read_choices()
    if not chosen then return failure(why) end
    for _, item in ipairs(it.mine) do chosen[item.id] = nil end
    chosen[target.id] = true
    local choices = list()
    for id in pairs(chosen) do choices[#choices + 1] = id end
    table.sort(choices)
    if not save('choices', choices, time_of(p)) then return failure('not_saved') end
    if it.shown then -- At once. Grouping again after that makes sure, also when a round is at work.
        local groups = {}
        add_groups(groups, it.title, {it.mine}, chosen)
        propose(groups[1], time_of(p))
    end
    return regroup(p)
end

-- Remembers whether each game of one list is the same as each of the other. His last word on two games wins.
local function remember(p, it, some, others, same)
    local yes, no = it.answers.same, it.answers.other
    if not same then yes, no = no, yes end
    for _, a in ipairs(some) do
        for _, b in ipairs(others) do
            if a.id ~= b.id then yes[pair(a.id, b.id)], no[pair(a.id, b.id)] = true, nil end
        end
    end
    if not save('said', said_text(it.answers), time_of(p)) then return failure('not_saved') end
    return regroup(p)
end

local function same_game(p, place)
    local it, problem = look(p.game_id)
    if not it then return failure(problem) end
    local target = it.all[place]
    if not target then return failure('no_copy') end
    for _, set in ipairs(it.sets) do
        for _, item in ipairs(set) do
            if item == target then return remember(p, it, it.mine, set, true) end
        end
    end
end

local function other_game(p)
    local it, problem = look(p.game_id)
    if not it then return failure(problem) end
    return remember(p, it, {{id = p.game_id}}, it.mine, false)
end

local function play(p, place)
    local it, problem = look(p.game_id)
    if not it then return failure(problem) end
    local target = #it.mine > 1 and it.mine[place]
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
    if verb == 'same' then return same_game(p, tonumber(place)) end
    if p.action_id == 'duplicates.split' then return other_game(p) end
    if verb == 'play' then return play(p, tonumber(place)) end
    return failure('unknown_action')
end

-- A click only brings back an id that is in the manifest, so the ids name a copy by its place.
local PLACES = 8
local function buttons(it)
    local out, members, seen = {}, it.mine, false
    for _, item in ipairs(members) do seen = seen or not item.hidden end
    for place = 1, #members > 1 and math.min(PLACES, #members) or 0 do
        local item = members[place]
        if item.installed and item.id ~= it.id then
            out[#out + 1] = {id = 'duplicates.play.' .. encode(place), label = 'Jugar la copia: ' .. item.label}
        end
    end
    for place = 1, #members > 1 and math.min(PLACES, #members) or 0 do
        local item = members[place]
        if not item.hidden and item.id ~= it.shown then
            out[#out + 1] = {id = 'duplicates.show.' .. encode(place), label = 'Mostrar en la biblioteca la copia: ' .. item.label}
        end
    end
    if it.shown then out[#out + 1] = {id = 'duplicates.split', label = 'No es el mismo juego'} end
    -- One for each of the other games with this title, named by its first copy.
    for place = 1, math.min(PLACES, #it.all) do
        local item = it.all[place]
        for _, set in ipairs(it.sets) do
            if set ~= it.mine and set[1] == item then
                local store = item.rank ~= ranks.other and ' (' .. labels[stores[item.rank]] .. ')' or ''
                out[#out + 1] = {id = 'duplicates.same.' .. encode(place), label = 'Es el mismo juego que '
                    .. (item.year and 'el de ' .. encode(item.year) or 'la copia sin año') .. store}
            end
        end
    end
    if not it.shown and #it.sets == 1 and seen then
        out[#out + 1] = {id = 'duplicates.recompute', label = 'Agrupar las copias de toda la biblioteca'}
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
    local it = look(p.game_id)
    local members = it and #it.mine > 1 and it.mine
    if p.slot == 'game.context_actions' and it then
        component, field, items = 'actions', 'actions', buttons(it)
    elseif members and p.slot == 'game.badges' then
        component, field, items = 'badges', 'badges', store_badges(members, it.shown)
    elseif members and p.slot == 'details.game-relations' then
        component, field, items = 'metadata-rows', 'rows', {}
        for i, item in ipairs(members) do items[i] = {label = item.label, value = status(item, it.shown)} end
    end
    if not items or #items == 0 then return 'null' end
    return encode({slot = p.slot, component = component, payload = {[field] = items}})
end
