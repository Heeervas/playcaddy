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

function initialize() return '{"protocol":1}' end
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

local facets = {'genres', 'developers', 'tags'}
local function seconds(game)
    if game.effective_playtime_s == nil then return 0 end
    return game.effective_playtime_s
end

-- Each term receives the playtime of its games, once per game. Normalize by
-- the strongest term in the same facet, so metadata-rich games cannot win
-- just by having more tags.
local function profile(games)
    local seen, weights, peaks = {}, {}, {}
    for _, field in ipairs(facets) do
        weights[field], peaks[field] = {}, 0
    end
    for _, g in ipairs(games) do
        if not object(g) or not valid_id(g.id) or seen[g.id] or not integer(seconds(g), 0, 9007199254740991) then return nil end
        seen[g.id] = true
        for _, field in ipairs(facets) do
            if g[field] ~= nil then
                if not list(g[field]) then return nil end
                local used = {}
                for _, label in ipairs(g[field]) do
                    if not text(label, 128) then return nil end
                    local term = label:lower()
                    if not used[term] then
                        local value = (weights[field][term] or 0) + seconds(g)
                        weights[field][term] = value
                        peaks[field] = math.max(value, peaks[field])
                        used[term] = true
                    end
                end
            end
        end
    end
    return weights, peaks
end

local function rating(value) return integer(value, 0, 100) and value or 0 end
local function score(g, weights, peaks, short)
    local points = (rating(g.critic_score) + rating(g.community_score)) / 5
    for _, field in ipairs(facets) do
        if peaks[field] > 0 and g[field] then
            local best = 0
            for _, label in ipairs(g[field]) do best = math.max(best, weights[field][label:lower()]) end
            points = points + 20 * best / peaks[field]
        end
    end
    if seconds(g) == 0 then points = points + 5 end
    local duration = g.hltb_main_s or (object(g.hltb) and g.hltb.main_story_s)
    if short and integer(duration, 1, 21600) then points = points + 15 end
    return math.floor(points * 10 + 0.5)
end

local function flag(v) return v == true or v == 1 end

local function refresh(p)
    local limit = p.top_n
    if limit == nil then limit = 10 end
    if not integer(limit, 1, 20) or (p.short_session ~= nil and type(p.short_session) ~= 'boolean') then
        return failure('invalid_preferences')
    end
    local games = snapshot(p, 'games', {include_hidden = false, hide_secondary_duplicates = true,
        fields = {'id', 'name', 'effective_playtime_s', 'genres', 'developers', 'tags', 'critic_score',
            'community_score', 'hltb_main_s', 'is_hidden', 'completed', 'completed_at'}})
    if not games then return failure('snapshot_unavailable') end
    local weights, peaks = profile(games)
    if not weights then return failure('invalid_games') end
    local picks = setmetatable({}, array)
    for _, g in ipairs(games) do
        if not flag(g.is_hidden) and not flag(g.completed) and not text(g.completed_at, 64)
            and seconds(g) < 7200 and text(g.name, 256) then
            rank(picks, {game_id = g.id, title = g.name, score = score(g, weights, peaks, p.short_session),
                subtitle = seconds(g) == 0 and 'Unplayed' or 'Continue'}, limit)
        end
    end
    return save('picks', {picks = picks, short_session = p.short_session == true, top_n = limit})
end

function job_run(raw) return refresh(decode(raw)) end
function action_invoke(raw)
    local p = decode(raw)
    if (p.action or p.action_id or p.id) ~= 'play-next.refresh' then return failure('unknown_action') end
    return refresh(p)
end

function ui_resolve(raw)
    local slot = decode(raw).slot
    if slot == 'game.context_actions' then
        return ui(slot, 'actions', {actions = {{id = 'play-next.refresh', label = 'Refresh Play Next picks'}}})
    end
    if slot ~= 'fullscreen.home' and slot ~= 'settings.play-next' then return 'null' end
    local reply = get('picks')
    local data = reply and reply.value
    if not object(data) or not list(data.picks) or #data.picks == 0 then return 'null' end
    local cards = {}
    local rows = {{label = 'Short games', value = data.short_session and 'Boost up to 6h' or 'No boost'}}
    for i, card in ipairs(data.picks) do
        if not object(card) or not valid_id(card.game_id) or not text(card.title, 256)
            or not text(card.subtitle, 32) or not integer(card.score, 0, 1200) then return 'null' end
        local badge = '#' .. encode(i)
        local title, subtitle = sanitize(card.title), sanitize(card.subtitle)
        cards[i] = {game_id = card.game_id, title = title, subtitle = subtitle, badge = badge, score = card.score}
        rows[i + 1] = {label = badge, value = title .. ' · ' .. subtitle}
    end
    if slot == 'fullscreen.home' then return ui(slot, 'cards', {cards = cards}) end
    return ui(slot, 'metadata-rows', {rows = rows})
end
