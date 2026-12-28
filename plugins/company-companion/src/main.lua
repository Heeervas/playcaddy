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
    if once then args.idempotency_key = 'company-companion:' .. once end
    local ok, raw = pcall(host_call, method, encode(args))
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if parsed and object(result) and result.ok ~= false then return result end
end

-- What he reads when something fails. `code` is for the tests and whoever looks at the job.
local said = {
    library_unavailable = 'No se pudo leer tu biblioteca',
    not_saved = 'No se pudieron guardar los estudios y editoras',
    not_queued = 'El repaso de estudios y editoras se quedó a medias, vuelve a intentarlo',
    unknown_action = 'Company Companion no conoce esa acción',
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

-- Each company of a game once per role: publishing a title is not a development credit.
local roles = {{field = 'developers', mark = 'd', name = 'estudio'}, {field = 'publishers', mark = 'p', name = 'editora'}}
local function companies(game)
    local out, seen = {}, {}
    for _, role in ipairs(roles) do
        for _, label in ipairs(list(game[role.field]) and game[role.field] or {}) do
            local name = label:gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
            local key = role.mark .. ':' .. name:lower()
            if name ~= '' and not seen[key] then
                seen[key] = true
                out[#out + 1] = {key = key, name = name, role = role.name}
            end
        end
    end
    return out
end

-- Companies are stored by bucket, so that a page of a game reads only a few small values.
local BUCKETS = 32
local function bucket(key)
    local sum = 0
    for i = 1, #key do sum = (sum * 31 + byte(key, i)) % 65521 end
    return sum % BUCKETS
end

local SAMPLE = 6 -- the game he looks at is one of them, so five others are left
local counts = {'owned', 'installed', 'seconds', 'completed', 'score', 'rated'}
local function add_game(buckets, game)
    for _, company in ipairs(companies(game)) do
        local place = bucket(company.key)
        buckets[place] = buckets[place] or {}
        local d = buckets[place][company.key]
        if not d then
            d = {name = company.name, owned = 0, installed = 0, seconds = 0, completed = 0, score = 0, rated = 0, games = {}}
            buckets[place][company.key] = d
        end
        d.owned = d.owned + 1
        d.seconds = d.seconds + (game.effective_playtime_s or 0)
        if game.is_installed == true then d.installed = d.installed + 1 end
        if game.completed == true then d.completed = d.completed + 1 end
        if game.user_score then d.score, d.rated = d.score + game.user_score, d.rated + 1 end
        if #d.games < SAMPLE then d.games[#d.games + 1] = game.id end
    end
end

-- The work is a chain of jobs. Each page of games leaves what it adds to every bucket in `part:<page>:<bucket>`;
-- then the parts of each bucket are put together. `run` tells a chain that a newer one has taken its place.
local PAGE = 500
local MERGED = 8 -- buckets put together by one job
local KIND = 'company-companion.step'

local function next_job(work)
    local step = encode(work.run) .. ':' .. work.stage .. ':' .. encode(work.after)
    if not save('work', work, step) then return failure('not_saved') end
    local payload = {run = work.run, stage = work.stage, after = work.after}
    if not rpc('jobs.enqueue', {kind = KIND, payload = payload}, step) then return failure('not_queued') end
    return encode({ok = true, pending = true, stage = work.stage, after = work.after})
end

local function read_page(work)
    local page = rpc('games.query', {after_id = work.after, limit = PAGE, include_hidden = false, hide_secondary_duplicates = true,
        fields = {'developers', 'publishers', 'is_installed', 'effective_playtime_s', 'completed', 'user_score'}})
    if not page or not list(page.games) or (page.has_more and #page.games == 0) then return failure('library_unavailable') end
    local buckets = {}
    for _, game in ipairs(page.games) do
        if not object(game) or not valid_id(game.id) or game.id <= work.after then return failure('library_unavailable') end
        work.after = game.id
        add_game(buckets, game)
    end
    work.games, work.parts = work.games + #page.games, work.parts + 1
    for place, found in pairs(buckets) do
        if not save('part:' .. encode(work.parts) .. ':' .. encode(place), {run = work.run, found = found}, encode(work.run)) then return failure('not_saved') end
    end
    if not page.has_more then work.stage, work.after = 'merge', 0 end
    return next_job(work)
end

local function merge(work)
    local step = encode(work.run)
    for place = work.after, math.min(work.after + MERGED, BUCKETS) - 1 do
        local all = {}
        for n = 1, work.parts do
            local key = 'part:' .. encode(n) .. ':' .. encode(place)
            local part = load(key)
            -- A round that was left half done may have parts of its own here.
            for company, d in pairs(object(part) and part.run == work.run and part.found or {}) do
                local sum = all[company]
                if sum then
                    for _, count in ipairs(counts) do sum[count] = sum[count] + d[count] end
                    for _, id in ipairs(d.games) do
                        if #sum.games < SAMPLE then sum.games[#sum.games + 1] = id end
                    end
                else
                    all[company] = d
                    work.companies = work.companies + 1
                end
            end
            save(key, null, 'done:' .. step)
        end
        if not save('companies:' .. encode(place), all, step) then return failure('not_saved') end
    end
    work.after = work.after + MERGED
    if work.after < BUCKETS then return next_job(work) end
    if not save('summary', {games = work.games, companies = work.companies, at = work.at}, step) then return failure('not_saved') end
    save('work', null, 'done:' .. step)
    return encode({ok = true, games = work.games, companies = work.companies})
end

local function start(p)
    return read_page({run = p.job_id or 0, at = p.generated_at or '', stage = 'read', after = 0, games = 0, parts = 0, companies = 0})
end

function library_sync(raw) return start(decode(raw)) end
function metadata_resolve() return 'null' end
function job_run(raw)
    local p = decode(raw)
    local asked, work = p.payload or {}, load('work')
    if p.kind ~= KIND or not object(work) or work.run ~= asked.run or work.stage ~= asked.stage or work.after ~= asked.after then
        return '{"ok":true,"superseded":true}'
    end
    if work.stage == 'read' then return read_page(work) end
    return merge(work)
end
function action_invoke(raw)
    local p = decode(raw)
    if p.action_id ~= 'company-companion.refresh' then return failure('unknown_action') end
    return start(p)
end

local function counted(n, one, many) return encode(n) .. ' ' .. (n == 1 and one or many) end

local function about(d)
    local out = {counted(d.owned, 'juego', 'juegos')}
    if d.installed > 0 then out[#out + 1] = counted(d.installed, 'instalado', 'instalados') end
    if d.completed > 0 then out[#out + 1] = counted(d.completed, 'terminado', 'terminados') end
    if d.seconds >= 3600 then out[#out + 1] = encode(math.floor(d.seconds / 3600)) .. ' h jugadas' end
    if d.rated > 0 then out[#out + 1] = 'nota media ' .. encode(math.floor(d.score / d.rated + 0.5)) end
    return table.concat(out, ', ')
end

-- The other games of the companies of this one, each once, under the first company they share.
local function details(id, game)
    local items, ids, seen, names = {}, setmetatable({}, array), {[id] = true}, {}
    for _, company in ipairs(companies(game)) do
        local stored = load('companies:' .. encode(bucket(company.key)))
        local d = object(stored) and stored[company.key]
        for _, other in ipairs(d and d.games or {}) do
            if not seen[other] then
                seen[other] = true
                ids[#ids + 1] = other
                items[#items + 1] = {game_id = other, subtitle = sanitize(d.name) .. ' · ' .. company.role, meta = about(d)}
            end
        end
    end
    if #ids == 0 then return nil end
    local reply = rpc('games.query', {game_ids = ids, fields = {'name'}, include_hidden = false})
    for _, other in ipairs(reply and reply.games or {}) do names[other.id] = other.name end
    local shown = {}
    for _, item in ipairs(items) do
        if names[item.game_id] then
            item.title = sanitize(names[item.game_id])
            shown[#shown + 1] = item
        end
    end
    if #shown > 0 then return {title = 'Más de este estudio o editora', items = shown} end
end

local function day(at)
    local year, month, date = tostring(at):match('^(%d+)%-(%d+)%-(%d+)')
    return year and date .. '/' .. month .. '/' .. year or 'Nunca'
end

function ui_resolve(raw)
    local p = decode(raw)
    if p.slot == 'game.context_actions' then
        return ui(p.slot, 'actions', {actions = {{id = 'company-companion.refresh', label = 'Volver a repasar los estudios y editoras'}}})
    elseif p.slot == 'settings.company-companion' then
        local summary = load('summary')
        local rows = {{label = 'Último repaso', value = day(object(summary) and summary.at)}}
        if object(summary) then
            rows[2] = {label = 'Juegos repasados', value = encode(summary.games)}
            rows[3] = {label = 'Estudios y editoras', value = encode(summary.companies)}
        end
        return ui(p.slot, 'metadata-rows', {rows = rows})
    elseif p.slot == 'details.game-relations' and valid_id(p.game_id) and object(p.game) then
        local payload = details(p.game_id, p.game)
        if payload then return ui(p.slot, 'list', payload) end
    end
    return 'null'
end
