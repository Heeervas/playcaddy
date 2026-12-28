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
    if once then args.idempotency_key = 'play-next:' .. once end
    local ok, raw = pcall(host_call, method, encode(args))
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if parsed and object(result) and result.ok ~= false then return result end
end

-- What he reads when something fails. `code` is for the tests and whoever looks at the job.
local said = {
    library_unavailable = 'No se pudo leer tu biblioteca',
    not_read = 'No se pudo leer por dónde iban las sugerencias',
    not_saved = 'No se pudieron guardar las sugerencias',
    not_queued = 'Las sugerencias se quedaron a medias, vuelve a intentarlo',
    unknown_action = 'Play Next no conoce esa acción',
}
local function failure(code) return encode({ok = false, code = code, error = said[code]}) end
local function integer(n, low, high)
    return type(n) == 'number' and n >= low and n <= high and n % 1 == 0
end
local function valid_id(id) return integer(id, 1, 9007199254740991) end
local function text(s, limit) return type(s) == 'string' and #s <= limit and s:find('%S') ~= nil end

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

-- Sanitize display copies only, never KV identities. Remove controls before
-- matching schemes so a split prefix cannot reappear after filtering.
local function sanitize(s)
    s = s:gsub('[%z\1-\31\127]', '')
    s = s:gsub('<', '('):gsub('>', ')')
    if s:find(':', 1, true) then
        s = s:gsub('[jJ][aA][vV][aA][sS][cC][rR][iI][pP][tT]:', 'javascript_')
        s = s:gsub('[vV][bB][sS][cC][rR][iI][pP][tT]:', 'vbscript_')
        s = s:gsub('[dD][aA][tT][aA]:[tT][eE][xX][tT]/[hH][tT][mM][lL]', 'data_text_html')
    end
    return s
end

local function ui(slot, component, payload)
    return encode({slot = slot, component = component, payload = payload})
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end
function library_sync() return 'null' end
function metadata_resolve() return 'null' end

-- The output bound is constant, independent of library size.
local function rank(top, item, limit)
    local at = #top + 1
    while at > 1 do
        local prev = top[at - 1]
        if prev.score > item.score or (prev.score == item.score and prev.game_id < item.game_id) then break end
        if at <= limit then top[at] = prev end
        at = at - 1
    end
    if at <= limit then top[at] = item end
end

local facets = {'genres', 'developers', 'tags'}
local function seconds(game)
    return integer(game.effective_playtime_s, 0, 9007199254740991) and game.effective_playtime_s or 0
end

-- The labels of one facet, once each and without case.
local function terms(game, field)
    local out, used = {}, {}
    for _, label in ipairs(list(game[field]) and game[field] or {}) do
        local term = text(label, 128) and label:lower()
        if term and not used[term] then
            used[term] = true
            out[#out + 1] = term
        end
    end
    return out
end

-- Each term receives the playtime of its games. A score divides it by the strongest term of the same
-- facet, so metadata-rich games cannot win just by having more tags.
local function add_weights(taste, game)
    if seconds(game) == 0 then return end
    for _, field in ipairs(facets) do
        for _, term in ipairs(terms(game, field)) do
            local value = (taste.weights[field][term] or 0) + seconds(game)
            taste.weights[field][term] = value
            taste.peaks[field] = math.max(value, taste.peaks[field])
        end
    end
end

local function rating(value) return integer(value, 0, 100) and value or 0 end
local function score(game, taste)
    local points = (rating(game.critic_score) + rating(game.community_score)) / 5
    for _, field in ipairs(facets) do
        if taste.peaks[field] > 0 then
            local best = 0
            for _, term in ipairs(terms(game, field)) do best = math.max(best, taste.weights[field][term] or 0) end
            points = points + 20 * best / taste.peaks[field]
        end
    end
    if seconds(game) == 0 then points = points + 5 end
    return math.floor(points * 10 + 0.5)
end

local TOP = 10
local function eligible(game)
    return game.completed ~= true and seconds(game) < 7200 and text(game.name, 256)
end

local function consider(picks, game, taste)
    if not eligible(game) then return end
    rank(picks, {game_id = game.id, score = score(game, taste)}, TOP)
end

-- The library is read twice, a page for each job: first what he plays most, then which games are like it.
local PAGE = 600 -- a page of richly tagged games takes about half of the steps of one call
local FIELDS = {
    taste = {'effective_playtime_s', 'genres', 'developers', 'tags'},
    picks = {'name', 'effective_playtime_s', 'genres', 'developers', 'tags', 'critic_score', 'community_score', 'completed'},
}

local function read_page(work)
    local page = rpc('games.query', {after_id = work.after, limit = PAGE, fields = FIELDS[work.stage],
        include_hidden = false, hide_secondary_duplicates = true})
    if not page or not list(page.games) or (page.has_more and #page.games == 0) then return nil, 'library_unavailable' end
    for _, game in ipairs(page.games) do
        if not object(game) or not valid_id(game.id) or game.id <= work.after then return nil, 'library_unavailable' end
        work.after = game.id
        if work.stage == 'taste' then
            add_weights(work.taste, game)
        else
            consider(work.picks, game, work.taste)
        end
    end
    work.games = work.games + #page.games
    if page.has_more then return chain.next(work) end
    if work.stage == 'taste' then
        work.stage, work.after, work.games = 'picks', 0, 0
        return chain.next(work)
    end
    return chain.publish({picks = work.picks, games = work.games, at = work.at})
end

local function start(p)
    local taste = {weights = {}, peaks = {}}
    for _, field in ipairs(facets) do
        taste.weights[field], taste.peaks[field] = {}, 0
    end
    return answer(chain.start(p, {at = p.generated_at or '', stage = 'taste', after = 0, games = 0, taste = taste,
        picks = setmetatable({}, array)}))
end

function job_run(raw) return answer(chain.run(decode(raw), read_page)) end

function action_invoke(raw)
    local p = decode(raw)
    if p.action_id ~= 'play-next.refresh' then return failure('unknown_action') end
    return start(p)
end

local function day(at)
    local year, month, date = tostring(at):match('^(%d+)%-(%d+)%-(%d+)')
    return year and date .. '/' .. month .. '/' .. year or 'Nunca'
end

-- The suggestions as the games are now: one he has hidden, removed, finished or played since is left out.
local function current(picks)
    local ids, games, out = setmetatable({}, array), {}, {}
    for i, pick in ipairs(picks) do ids[i] = pick.game_id end
    if #ids == 0 then return out end
    local reply = rpc('games.query', {game_ids = ids, fields = {'name', 'effective_playtime_s', 'completed'},
        include_hidden = false, hide_secondary_duplicates = true})
    for _, game in ipairs(reply and reply.games or {}) do games[game.id] = game end
    for _, id in ipairs(ids) do
        if games[id] and eligible(games[id]) then out[#out + 1] = games[id] end
    end
    return out
end

function ui_resolve(raw)
    local slot = decode(raw).slot
    if slot == 'game.context_actions' then
        return ui(slot, 'actions', {actions = {{id = 'play-next.refresh', label = 'Actualizar las sugerencias de Play Next'}}})
    end
    if slot ~= 'fullscreen.home' and slot ~= 'settings.play-next' then return 'null' end
    local last = chain.live()
    local cards, rows = {}, {{label = 'Últimas sugerencias', value = day(last and last.at)}}
    for i, game in ipairs(current(last and last.picks or {})) do
        local title, subtitle = sanitize(game.name), seconds(game) > 0 and 'Empezado' or 'Sin empezar'
        cards[i] = {game_id = game.id, title = title, subtitle = subtitle, badge = '#' .. encode(i)}
        rows[i + 1] = {label = encode(i), value = title .. ' · ' .. subtitle}
    end
    if slot == 'settings.play-next' then return ui(slot, 'metadata-rows', {rows = rows}) end
    if #cards == 0 then return 'null' end
    return ui(slot, 'cards', {cards = cards})
end
