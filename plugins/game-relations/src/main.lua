-- Protocol v1 JSON strings. No module loader in the sandbox.
local null, array = {}, {}
local function list(t) return type(t) == 'table' and getmetatable(t) == array end
local function object(t) return type(t) == 'table' and t ~= null and not list(t) end
local escapes = {['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t'}
local ESC_MAP = {['"'] = '\\"', ['\\'] = '\\\\'}
for i = 0, 31 do ESC_MAP[string.char(i)] = string.format('\\u%04x', i) end

local function utf8(n)
    local function tail(x) return 128 + math.floor(x) % 64 end
    if n < 128 then return string.char(n) end
    if n < 2048 then return string.char(192 + math.floor(n / 64), tail(n)) end
    if n < 65536 then return string.char(224 + math.floor(n / 4096), tail(n / 64), tail(n)) end
    return string.char(240 + math.floor(n / 262144), tail(n / 4096), tail(n / 64), tail(n))
end

local sub, find, byte, match = string.sub, string.find, string.byte, string.match
local function decode(s)
    assert(type(s) == 'string' and #s <= 1048576)
    local pos = 1
    local function skip_space()
        pos = find(s, '[^ \r\n\t]', pos) or #s + 1
        return sub(s, pos, pos)
    end
    local function hex()
        local h = assert(match(s, '^%x%x%x%x', pos))
        pos = pos + 4
        return tonumber(h, 16)
    end
    local function quoted()
        local parts
        pos = pos + 1
        while true do
            local stop = assert(find(s, '["\\%z\1-\31]', pos))
            local part = sub(s, pos, stop - 1)
            pos = stop + 1
            local c = sub(s, stop, stop)
            if c == '"' and not parts then return part end
            parts = parts or {}
            parts[#parts + 1] = part
            if c == '"' then return table.concat(parts) end
            assert(c == '\\')
            local esc = sub(s, pos, pos)
            pos = pos + 1
            if esc == 'u' then
                local n = hex()
                if n >= 55296 and n <= 56319 then
                    assert(sub(s, pos, pos + 1) == '\\u')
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
        local c = sub(s, pos, pos)
        if c <= ' ' then c = skip_space() end
        if c == '"' then
            local plain, next_pos = match(s, '^"([^"\\%z\1-\31]*)"()', pos)
            if not next_pos then return quoted() end
            pos = next_pos
            return plain
        end
        if c == '{' or c == '[' then
            local result, close = {}, c == '{' and '}' or ']'
            local is_object, null_keys = c == '{', nil
            if not is_object then setmetatable(result, array) end
            pos = pos + 1
            local first = sub(s, pos, pos)
            if first <= ' ' then first = skip_space() end
            if first ~= close then
                while true do
                    if is_object then
                        -- Compact field names include the colon in one scan. Escaped
                        -- keys and spaced JSON still use the full string parser.
                        local key, digits, next_pos = match(s, '^"([%w_]+)":(%d*)()', pos)
                        if next_pos then
                            pos = next_pos
                        else
                            assert(skip_space() == '"')
                            key = quoted()
                            assert(skip_space() == ':')
                            pos = pos + 1
                        end
                        assert(result[key] == nil and depth < 16)
                        -- Compact counters and IDs dominate library snapshots.
                        local v
                        if next_pos and digits ~= '' then
                            local suffix = byte(s, pos)
                            if suffix == 44 or suffix == 125 then -- comma or closing brace
                                assert(#digits == 1 or byte(digits) ~= 48)
                                v = assert(tonumber(digits))
                                assert(v < math.huge)
                            else
                                -- A fraction or exponent needs the full number grammar.
                                pos = pos - #digits
                            end
                        end
                        if v == nil then v = value(depth + 1) end
                        result[key] = v
                        if v == null then
                            null_keys = null_keys or {}
                            null_keys[#null_keys + 1] = key
                        end
                    else
                        result[#result + 1] = value(depth + 1)
                    end
                    local sep = sub(s, pos, pos)
                    if sep <= ' ' then sep = skip_space() end
                    if sep == close then break end
                    assert(sep == ',')
                    pos = pos + 1
                end
            end
            pos = pos + 1
            -- Keep nulls until duplicate-key validation finishes.
            if null_keys then
                for _, key in ipairs(null_keys) do result[key] = nil end
            end
            return result
        end
        local token = assert(match(s, '^[%w%.%+%-]+', pos))
        pos = pos + #token
        if token == 'null' then return null end
        if token == 'true' then return true end
        if token == 'false' then return false end
        -- Lua's tonumber also accepts hex, leading plus and incomplete decimals.
        local mantissa = token:match('^([^eE]+)[eE][+-]?%d+$') or token
        assert(not mantissa:match('^%-?0%d'))
        assert(mantissa:match('^%-?%d+$') or mantissa:match('^%-?%d+%.%d+$'))
        local n = assert(tonumber(token))
        assert(math.abs(n) < math.huge)
        return n
    end
    local result = value(0)
    assert(skip_space() == '')
    return result
end

-- Only fixed-schema objects and ordered arrays are emitted. Keep field order
-- stable across worker restarts for the content fingerprint.
local function encode(v)
    if v == null or v == nil then return 'null' end
    if type(v) == 'number' then return string.format(v % 1 == 0 and '%.0f' or '%.15g', v) end
    if type(v) == 'boolean' then return tostring(v) end
    if type(v) == 'string' then return '"' .. v:gsub('["\\%z\1-\31]', ESC_MAP) .. '"' end
    local out = {}
    if #v > 0 or list(v) then
        for i, item in ipairs(v) do out[i] = encode(item) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    for k in pairs(v) do out[#out + 1] = k end
    table.sort(out)
    for i, k in ipairs(out) do out[i] = encode(k) .. ':' .. encode(v[k]) end
    return '{' .. table.concat(out, ',') .. '}'
end

-- `once` names a write, so that the same one repeated by a job changes nothing.
local function rpc(method, args, once)
    if once then args.idempotency_key = 'game-relations:' .. once end
    local ok, raw = pcall(host_call, method, encode(args))
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if parsed and object(result) and result.ok ~= false then return result end
end

-- What he reads when something fails. `code` is for the tests and whoever looks at the job.
local said = {
    library_unavailable = 'No se pudo leer tu biblioteca',
    not_saved = 'No se pudieron guardar las relaciones',
    too_many = 'Tu biblioteca tiene demasiados juegos para relacionarlos todos',
    not_queued = 'Las relaciones se quedaron a medias, vuelve a intentarlo',
    unknown_action = 'Game Relations no conoce esa acción',
}
local function failure(code) return encode({ok = false, code = code, error = said[code]}) end

local function valid_id(id)
    return type(id) == 'number' and id > 0 and id <= 9007199254740991 and id % 1 == 0
end

local function load(key)
    local reply = rpc('kv.get', {key = key})
    return reply and reply.value
end

local function save(key, value, step)
    return rpc('kv.set', {key = key, value = value}, key .. ':' .. step)
end

local function ui(slot, component, payload)
    return encode({slot = slot, component = component, payload = payload})
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end
function metadata_resolve() return 'null' end

-- What one term in common is worth. The first letter keeps the kinds apart in the index.
local kinds = {{field = 'series', mark = 's', weight = 16}, {field = 'developers', mark = 'd', weight = 8},
    {field = 'publishers', mark = 'p', weight = 4}, {field = 'genres', mark = 'g', weight = 2}, {field = 'tags', mark = 't', weight = 1}}
local weight_of = {}
for _, kind in ipairs(kinds) do weight_of[kind.mark] = kind.weight end

local PAGE = 600        -- games indexed by one job
local STEPS = 9200000   -- of the 10 million a call has, by the estimates below
local BLOCK = 16        -- neighbours are stored for this many ids at a time
local TOP = 5
local KIND = 'game-relations.step'

-- The whole work is a chain of jobs. `work` says where it goes and `run` tells a chain that a newer one has
-- taken its place. First each page of games becomes an `index:<n>` value, then every game is scored against
-- that index, which no longer changes whatever happens to the library meanwhile.
local function next_job(work)
    local step = encode(work.run) .. ':' .. work.stage .. ':' .. encode(work.after)
    if not save('work', work, step) then return failure('not_saved') end
    local payload = {run = work.run, stage = work.stage, after = work.after}
    if not rpc('jobs.enqueue', {kind = KIND, payload = payload}, step) then return failure('not_queued') end
    return encode({ok = true, pending = true, stage = work.stage, after = work.after})
end

-- Reading the index back is what every scoring job repeats, so it is written in the cheapest form there is:
-- each term is a number of three characters, and 0 ends the terms of a game.
local BASE, ZERO, MAX_TERMS = 44, 48, 44 * 44 * 44 - 1 -- '0' to '[', which JSON never escapes
local function packed(n)
    return string.char(ZERO + math.floor(n / (BASE * BASE)), ZERO + math.floor(n / BASE) % BASE, ZERO + n % BASE)
end

-- The terms known so far, numbered in the order they were found.
local function load_terms(work)
    local numbers, names = {}, {}
    if work.parts == 0 then return numbers, names end
    local known = load('terms')
    if type(known) ~= 'string' then return nil end
    for term in known:gmatch('[^|]+') do
        names[#names + 1] = term
        numbers[term] = #names
    end
    return numbers, names
end

-- The terms of a game, once each and without case.
local function pack_game(game, numbers, names)
    local used, out = {}, {}
    for _, kind in ipairs(kinds) do
        for _, label in ipairs(list(game[kind.field]) and game[kind.field] or {}) do
            local term = kind.mark .. label:lower():gsub('%s+', ' '):gsub('|', '¦')
            if not numbers[term] and #names < MAX_TERMS then
                names[#names + 1] = term
                numbers[term] = #names
            end
            if numbers[term] and not used[term] then
                used[term] = true
                out[#out + 1] = packed(numbers[term])
            end
        end
    end
    return table.concat(out) .. packed(0)
end

local function index_page(work)
    local page = rpc('games.query', {after_id = work.after, limit = PAGE, include_hidden = false, hide_secondary_duplicates = true,
        fields = {'series', 'developers', 'publishers', 'genres', 'tags'}})
    if not page or not list(page.games) or (page.has_more and #page.games == 0) then return failure('library_unavailable') end
    local numbers, names = load_terms(work)
    if not numbers then return '{"ok":true,"superseded":true}' end
    local ids, refs = {}, {}
    for i, game in ipairs(page.games) do
        if not object(game) or not valid_id(game.id) or game.id <= work.after then return failure('library_unavailable') end
        work.after = game.id
        ids[i], refs[i] = encode(game.id), pack_game(game, numbers, names)
    end
    work.games, work.parts = work.games + #ids, work.parts + 1
    local step, marks = encode(work.run) .. ':' .. encode(work.parts), {}
    for i, term in ipairs(names) do marks[i] = term:sub(1, 1) end
    if not save('terms', table.concat(names, '|'), step) or not save('marks', table.concat(marks), step)
        or not save('ids:' .. encode(work.parts), table.concat(ids, ','), step)
        or not save('refs:' .. encode(work.parts), table.concat(refs), step) then return failure('not_saved') end
    if not page.has_more then work.stage, work.after = 'score', 0 end
    return next_job(work)
end

-- A value written here in plain characters, without the cost of looking at each one for escapes.
local function load_plain(key)
    local ok, raw = pcall(host_call, 'kv.get', encode({key = key}))
    if ok and sub(raw, 1, 10) == '{"value":"' and sub(raw, -2) == '"}' then return sub(raw, 11, -3) end
end

-- Every term as the list of places of its games, and the set of terms of each game. The third result is
-- about what reading them cost.
local function load_index(work)
    local marks, ids, terms, has, spent = load_plain('marks'), {}, {}, {}, 0
    if not marks then return nil end
    for n = 1, #marks do terms[n] = {weight = weight_of[sub(marks, n, n)]} end
    for n = 1, work.parts do
        local some_ids, refs = load_plain('ids:' .. encode(n)), load_plain('refs:' .. encode(n))
        if not some_ids or not refs then return nil end
        local place = #ids + 1
        for id in some_ids:gmatch('%d+') do ids[#ids + 1] = tonumber(id) end
        local mine = {}
        for i = 1, #refs, 3 do
            local a, b, c = byte(refs, i, i + 2)
            local entry = terms[((a - ZERO) * BASE + b - ZERO) * BASE + c - ZERO]
            if entry then
                entry[#entry + 1] = place
                mine[entry] = true
            else
                has[place], mine, place = mine, {}, place + 1
            end
        end
        spent = spent + #refs * 25
    end
    return ids, has, spent + #marks * 30
end

-- Puts a game among the best found, higher score first and then smaller id. `best` never passes TOP.
local function keep(best, place, score)
    local at = #best + 1
    while at > 1 and (best[at - 1].score < score or (best[at - 1].score == score and best[at - 1].place > place)) do
        if at <= TOP then best[at] = best[at - 1] end
        at = at - 1
    end
    if at <= TOP then best[at] = {place = place, score = score} end
end

local function shorter(a, b) return #a < #b end

-- Whether TOP of the games seen have more than `left`. The best ones were seen first.
local function decided(seen, scores, left)
    local above = 0
    for i = 1, #seen do
        if scores[seen[i]] > left then
            above = above + 1
            if above == TOP then return true end
        end
    end
    return false
end

-- The best neighbours of the game in one place, exactly, without adding up the whole library. Its terms go
-- from the rarest to the most common. As soon as TOP games have more than all the terms left could give,
-- only the games seen so far can still win, and each of those is dropped when it no longer can.
local function related(self, ids, has)
    local entries, left = {}, 0
    for entry in pairs(has[self]) do
        entries[#entries + 1] = entry
        left = left + entry.weight
    end
    table.sort(entries, shorter)
    local scores, seen, spent, used = {[self] = 0}, {}, 10000, 0
    for i, entry in ipairs(entries) do
        if #entry > 60 and #seen >= TOP then
            spent = spent + #seen * 10
            if decided(seen, scores, left) then break end
        end
        local weight = entry.weight
        for j = 1, #entry do
            local place = entry[j]
            local score = scores[place]
            if score then
                scores[place] = score + weight
            else
                scores[place] = weight
                seen[#seen + 1] = place
            end
        end
        spent, left, used = spent + #entry * 24, left - weight, i
    end
    local best, floor = {}, 0
    for i = 1, #seen do
        local place = seen[i]
        local most = scores[place] + left
        if most >= floor then
            local terms = has[place]
            for n = used + 1, #entries do
                if not terms[entries[n]] then most = most - entries[n].weight end
                if most < floor then break end
            end
            if most >= floor then
                keep(best, place, most)
                floor = best[TOP] and best[TOP].score or 0
            end
        end
    end
    spent = spent + #seen * 30
    for i, found in ipairs(best) do best[i] = encode(ids[found.place]) end
    return table.concat(best, ','), spent
end

-- Nothing but the neighbours stays.
local function clean(work)
    local step = 'done:' .. encode(work.run)
    for n = 1, work.parts do
        save('ids:' .. encode(n), null, step)
        save('refs:' .. encode(n), null, step)
    end
    for _, key in ipairs({'terms', 'marks', 'work'}) do save(key, null, step) end
end

-- `work.found` holds the neighbours of the ids of a block that a job left half done.
local function score_games(work)
    local ids, has, spent = load_index(work)
    if not ids then return '{"ok":true,"superseded":true}' end
    if spent > STEPS * 0.75 then
        clean(work)
        return failure('too_many')
    end
    local first = work.after + 1
    for place = first, #ids do
        if spent > STEPS and place > first then
            work.after = place - 1
            return next_job(work)
        end
        local block, neighbours, price = math.floor(ids[place] / BLOCK), related(place, ids, has)
        spent, work.found = spent + price, work.found or {}
        work.found[encode(ids[place])] = neighbours
        if not ids[place + 1] or math.floor(ids[place + 1] / BLOCK) ~= block then
            if not save('related:' .. encode(block), work.found, encode(work.run)) then return failure('not_saved') end
            work.found = {}
        end
    end
    if not save('summary', {games = work.games, at = work.at}, encode(work.run)) then return failure('not_saved') end
    clean(work)
    return encode({ok = true, games = work.games})
end

local function start(p)
    return index_page({run = p.job_id or 0, at = p.generated_at or '', stage = 'index', after = 0, games = 0, parts = 0})
end

function library_sync(raw) return start(decode(raw)) end
function job_run(raw)
    local p = decode(raw)
    local asked, work = p.payload or {}, load('work')
    if p.kind ~= KIND or not object(work) or work.run ~= asked.run or work.stage ~= asked.stage or work.after ~= asked.after then
        return '{"ok":true,"superseded":true}'
    end
    if work.stage == 'index' then return index_page(work) end
    return score_games(work)
end
function action_invoke(raw)
    local p = decode(raw)
    if p.action_id ~= 'game-relations.rebuild' then return failure('unknown_action') end
    return start(p)
end

local function day(at)
    local year, month, date = tostring(at):match('^(%d+)%-(%d+)%-(%d+)')
    return year and date .. '/' .. month .. '/' .. year or 'Nunca'
end

-- Neighbours are stored as ids; the names are read now, and a game he has hidden or removed since is left out.
local function neighbours(id)
    local block = load('related:' .. encode(math.floor(id / BLOCK)))
    local ids, items, names = setmetatable({}, array), {}, {}
    local stored = object(block) and block[encode(id)] or ''
    for other in stored:gmatch('%d+') do ids[#ids + 1] = tonumber(other) end
    if #ids == 0 then return nil end
    local reply = rpc('games.query', {game_ids = ids, fields = {'name'}, include_hidden = false})
    for _, game in ipairs(reply and reply.games or {}) do names[game.id] = game.name end
    for _, other in ipairs(ids) do
        if names[other] then
            items[#items + 1] = {game_id = other, title = (names[other]:gsub('<', '('):gsub('>', ')'))}
        end
    end
    if #items > 0 then return {title = 'Juegos relacionados', items = items} end
end

function ui_resolve(raw)
    local p = decode(raw)
    if p.slot == 'game.context_actions' then
        return ui(p.slot, 'actions', {actions = {{id = 'game-relations.rebuild', label = 'Volver a relacionar los juegos de la biblioteca'}}})
    elseif p.slot == 'settings.game-relations' then
        local summary = load('summary')
        local rows = {{label = 'Últimas relaciones', value = day(object(summary) and summary.at)}}
        if object(summary) then rows[2] = {label = 'Juegos relacionados entre sí', value = encode(summary.games)} end
        return ui(p.slot, 'metadata-rows', {rows = rows})
    elseif p.slot == 'details.game-relations' and valid_id(p.game_id) then
        local payload = neighbours(p.game_id)
        if payload then return ui(p.slot, 'list', payload) end
    end
    return 'null'
end
