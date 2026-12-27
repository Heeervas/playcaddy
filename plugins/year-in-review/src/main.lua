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
    assert(type(s) == 'string' and #s <= 65536)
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

local function rpc(method, args)
    local ok, raw = pcall(host_call, method, args)
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if parsed and object(result) and not result.error and result.ok ~= false then return result end
end

local function failure(reason) return encode({ok = false, error = reason}) end
local function integer(n, low, high)
    return type(n) == 'number' and n >= low and n <= high and n % 1 == 0
end
local function valid_id(id) return integer(id, 1, 9007199254740991) end
local function text(s, limit) return type(s) == 'string' and #s <= limit and s:find('%S') ~= nil end

-- Two rolling checksums, with all products exact in a binary64 Lua number.
local function digest(raw)
    local a, b = 17, 31
    for i = 1, #raw do
        local part = byte(raw, i)
        a = (a * 257 + part) % 2147483647
        b = (b * 263 + part) % 2147483629
    end
    return string.format('%08x%08x', a, b)
end

local function get(key) return rpc('kv.get', encode({key = key})) end
local function save(key, value)
    local raw = encode(value)
    if #raw > 6000 then return failure('record_too_large') end
    local token = digest(key .. ':' .. raw)
    local args = '{"key":' .. encode(key) .. ',"value":' .. raw .. ',"idempotency_key":"' .. token .. '"}'
    local ack = rpc('kv.set', args)
    if not ack or ack.ok ~= true then return failure('write_failed') end
    return '{"ok":true}'
end

-- Sanitize display copies only, never KV identities. Remove controls before
-- matching schemes so a split prefix cannot reappear after filtering.
local function sanitize(s, multiline)
    s = s:gsub(multiline and '[%z\1-\9\11-\31\127]' or '[%z\1-\31\127]', '')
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

function shutdown() return '{"ok":true}' end
function library_sync() return 'null' end
function metadata_resolve() return 'null' end

-- Do not replace a valid cache with a partial page or failed query.
local function snapshot(p, field, args)
    if p.has_more or p.truncated then return nil end
    local source = p
    if source[field] == nil then source = rpc(field .. '.query', encode(args)) end
    if source and not source.has_more and not source.truncated and list(source[field]) then return source[field] end
end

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

local current_year
function initialize(raw)
    current_year = decode(raw or '{}').year
    return '{"protocol":1}'
end

local function year_for(p)
    local year = p.year or current_year
    if integer(year, 1000, 9999) then return year end
end

local function month_in(stamp, year)
    if type(stamp) ~= 'string' then return nil end
    local y, m = stamp:match('^(%d%d%d%d)%-(%d%d)')
    if tonumber(y) == year and integer(tonumber(m), 1, 12) then return tonumber(m) end
end

local function hours(seconds) return string.format('%.1f h', seconds / 3600) end

local function summarize(year, games, sessions)
    local report = {year = year, total_s = 0, played = 0, completions = 0, favorites_added = 0,
        top = setmetatable({}, array), genres = setmetatable({}, array), monthly_s = {}}
    for m = 1, 12 do report.monthly_s[m] = 0 end
    local played, seen = {}, {}
    for _, s in ipairs(sessions) do
        if not object(s) or not valid_id(s.game_id) or not integer(s.duration_s, 0, 31622400) then return nil end
        local y, m = s.year, s.month
        if s.started_at ~= nil then
            if type(s.started_at) ~= 'string' then return nil end
            y, m = s.started_at:match('^(%d%d%d%d)%-(%d%d)')
            y, m = tonumber(y), tonumber(m)
        end
        if not integer(y, 1000, 9999) or not integer(m, 1, 12) then return nil end
        if y == year and s.duration_s > 0 then
            played[s.game_id] = (played[s.game_id] or 0) + s.duration_s
            report.monthly_s[m] = report.monthly_s[m] + s.duration_s
            report.total_s = report.total_s + s.duration_s
        end
    end
    local by_genre, by_store, best = {}, {}, 0
    for _, g in ipairs(games) do
        if not object(g) or not valid_id(g.id) or seen[g.id] then return nil end
        seen[g.id] = true
        if g.completed_at and month_in(g.completed_at, year) then report.completions = report.completions + 1 end
        if g.favorite_added_at and month_in(g.favorite_added_at, year) then report.favorites_added = report.favorites_added + 1 end
        local time = played[g.id]
        if time then
            if not text(g.name, 256) then return nil end
            report.played = report.played + 1
            rank(report.top, {game_id = g.id, title = g.name, score = time}, 5)
            local store = g.primary_source or g.store
            if text(store, 128) then
                by_store[store] = (by_store[store] or 0) + time
                if by_store[store] > best or (by_store[store] == best and store < report.store) then
                    report.store, best = store, by_store[store]
                end
            end
            local used = {}
            if g.genres ~= nil and not list(g.genres) then return nil end
            for _, genre in ipairs(g.genres or {}) do
                if not text(genre, 128) then return nil end
                local key = genre:lower()
                if not used[key] then
                    local row = by_genre[key]
                    if not row then
                        row = {name = genre, seconds = 0}
                        by_genre[key] = row
                        report.genres[#report.genres + 1] = row
                    end
                    row.seconds = row.seconds + time
                    used[key] = true
                end
            end
        end
    end
    for id in pairs(played) do
        if not seen[id] then return nil end
    end
    table.sort(report.genres, function(a, b)
        if a.seconds == b.seconds then return a.name < b.name end
        return a.seconds > b.seconds
    end)
    for i = #report.genres, 17, -1 do report.genres[i] = nil end
    return report
end

local function generate(p)
    local year = year_for(p)
    if not year then return failure('invalid_year') end
    local games = snapshot(p, 'games', {include_hidden = true, hide_secondary_duplicates = false,
        fields = {'id', 'name', 'genres', 'primary_source', 'completed_at', 'favorite_added_at'}})
    if not games then return failure('games_unavailable') end
    local sessions = snapshot(p, 'sessions', {year = year, group_by = 'game_month'})
    if not sessions then return failure('sessions_unavailable') end
    local report = summarize(year, games, sessions)
    if not report then return failure('invalid_summary') end
    local result = save('review:' .. encode(year), report)
    if decode(result).ok then current_year = year end
    return result
end

function job_run(raw) return generate(decode(raw)) end
function action_invoke(raw)
    local p = decode(raw)
    if (p.action or p.action_id or p.id) ~= 'year-in-review.generate' then return failure('unknown_action') end
    return generate(p)
end

local function rows_for(r)
    local rows = {{label = encode(r.year) .. ' · Games played', value = encode(r.played)},
        {label = 'Playtime', value = hours(r.total_s)}, {label = 'Completions', value = encode(r.completions)},
        {label = 'Favorites added', value = encode(r.favorites_added)}}
    if r.store then rows[#rows + 1] = {label = 'Most-played store', value = sanitize(r.store)} end
    for i, game in ipairs(r.top) do
        rows[#rows + 1] = {label = '#' .. encode(i) .. ' ' .. sanitize(game.title), value = hours(game.score)}
    end
    for _, genre in ipairs(r.genres) do
        rows[#rows + 1] = {label = sanitize(genre.name), value = hours(genre.seconds)}
    end
    local months = {'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'}
    for i, seconds in ipairs(r.monthly_s) do
        rows[#rows + 1] = {label = months[i], value = hours(seconds)}
    end
    return rows
end

function ui_resolve(raw)
    local p = decode(raw)
    if p.slot == 'game.context_actions' then
        return ui(p.slot, 'actions', {actions = {{id = 'year-in-review.generate', label = 'Generate Year in Review'}}})
    end
    if p.slot ~= 'settings.year-in-review' and p.slot ~= 'fullscreen.home' then return 'null' end
    local year = year_for(p)
    if not year then return 'null' end
    local reply = get('review:' .. encode(year))
    local r = reply and reply.value
    if not object(r) or r.year ~= year or not list(r.top) or not list(r.genres) or not list(r.monthly_s)
        or not integer(r.played, 0, 9007199254740991) or not integer(r.total_s, 0, 9007199254740991)
        or not integer(r.completions, 0, 9007199254740991) or not integer(r.favorites_added, 0, 9007199254740991)
        or (r.played == 0 and r.completions == 0 and r.favorites_added == 0) then return 'null' end
    local leader = r.top[1]
    if r.played > 0 then
        if not object(leader) or not text(leader.title, 256) then return 'null' end
    elseif #r.top > 0 then
        return 'null'
    end
    if p.slot == 'fullscreen.home' then
        local badge
        if leader then
            badge = sanitize(leader.title)
        elseif r.completions > 0 then
            badge = encode(r.completions) .. ' completed'
        else
            badge = encode(r.favorites_added) .. (r.favorites_added == 1 and ' favorite added' or ' favorites added')
        end
        local card = {title = encode(year) .. ' Year in Review', badge = badge,
            subtitle = encode(r.played) .. ' games · ' .. hours(r.total_s)}
        return ui(p.slot, 'cards', {cards = {card}})
    end
    local ok, rows = pcall(rows_for, r)
    if not ok then return 'null' end
    return ui(p.slot, 'metadata-rows', {rows = rows})
end
