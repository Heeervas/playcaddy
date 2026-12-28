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

local function load(key)
    local reply = rpc('kv.get', {key = key})
    return reply and reply.value
end

local function save(key, value, step)
    return rpc('kv.set', {key = key, value = value}, key .. ':' .. step)
end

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
local function consider(picks, game, taste)
    if game.completed == true or seconds(game) >= 7200 or not text(game.name, 256) then return end
    rank(picks, {game_id = game.id, title = game.name, score = score(game, taste), started = seconds(game) > 0}, TOP)
end

-- The library is read twice, a page for each job: first what he plays most, then which games are like it.
-- What is known so far waits in `work`, and `run` tells a chain that a newer one has taken its place.
local PAGE = 600 -- a page of richly tagged games takes about half of the steps of one call
local KIND = 'play-next.page'
local FIELDS = {
    taste = {'effective_playtime_s', 'genres', 'developers', 'tags'},
    picks = {'name', 'effective_playtime_s', 'genres', 'developers', 'tags', 'critic_score', 'community_score', 'completed'},
}

local function next_job(work)
    local step = encode(work.run) .. ':' .. work.stage .. ':' .. encode(work.after)
    if not save('work', work, step) then return failure('not_saved') end
    local payload = {run = work.run, stage = work.stage, after = work.after}
    if not rpc('jobs.enqueue', {kind = KIND, payload = payload}, step) then return failure('not_queued') end
    return encode({ok = true, pending = true, stage = work.stage})
end

local function read_page(work)
    local page = rpc('games.query', {after_id = work.after, limit = PAGE, fields = FIELDS[work.stage],
        include_hidden = false, hide_secondary_duplicates = true})
    if not page or not list(page.games) or (page.has_more and #page.games == 0) then return failure('library_unavailable') end
    for _, game in ipairs(page.games) do
        if not object(game) or not valid_id(game.id) or game.id <= work.after then return failure('library_unavailable') end
        work.after = game.id
        if work.stage == 'taste' then
            add_weights(work.taste, game)
        else
            consider(work.picks, game, work.taste)
        end
    end
    work.games = work.games + #page.games
    if page.has_more then return next_job(work) end
    if work.stage == 'taste' then
        work.stage, work.after, work.games = 'picks', 0, 0
        return next_job(work)
    end
    if not save('picks', {picks = work.picks, games = work.games, at = work.at}, encode(work.run)) then return failure('not_saved') end
    save('work', null, 'done:' .. encode(work.run))
    return encode({ok = true, games = work.games, picks = #work.picks})
end

local function start(p)
    local taste = {weights = {}, peaks = {}}
    for _, field in ipairs(facets) do
        taste.weights[field], taste.peaks[field] = {}, 0
    end
    return read_page({run = p.job_id or 0, at = p.generated_at or '', stage = 'taste', after = 0, games = 0, taste = taste,
        picks = setmetatable({}, array)})
end

function job_run(raw)
    local p = decode(raw)
    local asked, work = p.payload or {}, load('work')
    if p.kind ~= KIND or not object(work) or work.run ~= asked.run or work.stage ~= asked.stage or work.after ~= asked.after then
        return '{"ok":true,"superseded":true}'
    end
    return read_page(work)
end

function action_invoke(raw)
    local p = decode(raw)
    if p.action_id ~= 'play-next.refresh' then return failure('unknown_action') end
    return start(p)
end

local function day(at)
    local year, month, date = tostring(at):match('^(%d+)%-(%d+)%-(%d+)')
    return year and date .. '/' .. month .. '/' .. year or 'Nunca'
end

function ui_resolve(raw)
    local slot = decode(raw).slot
    if slot == 'game.context_actions' then
        return ui(slot, 'actions', {actions = {{id = 'play-next.refresh', label = 'Actualizar las sugerencias de Play Next'}}})
    end
    if slot ~= 'fullscreen.home' and slot ~= 'settings.play-next' then return 'null' end
    local data = load('picks')
    local known = object(data) and list(data.picks) and data.picks or {}
    local cards, rows = {}, {{label = 'Últimas sugerencias', value = day(object(data) and data.at)}}
    for i, pick in ipairs(known) do
        local title, subtitle = sanitize(pick.title), pick.started and 'Empezado' or 'Sin empezar'
        cards[i] = {game_id = pick.game_id, title = title, subtitle = subtitle, badge = '#' .. encode(i)}
        rows[i + 1] = {label = encode(i), value = title .. ' · ' .. subtitle}
    end
    if slot == 'settings.play-next' then return ui(slot, 'metadata-rows', {rows = rows}) end
    if #cards == 0 then return 'null' end
    return ui(slot, 'cards', {cards = cards})
end
