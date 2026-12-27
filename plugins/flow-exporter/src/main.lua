-- Publishes the Flow Launcher search projection (flow.json, version 1).
-- Protocol v1 passes JSON strings, and the sandbox has no modules, clock or files.
-- A library rarely fits one 1 MiB message or one instruction budget, so a rebuild
-- exports one page per job and publishes only after the last page is staged.
local PAGE_SIZE = 40  -- under half of what 500,000 VM steps allow for typical rows
local MAX_REQUEST = 1000000      -- host lines stop at 1 MiB, envelope included
local MAX_ID = 9007199254740991
local MAX_WAITING = 25           -- events without a page of progress before starting over
local SCOPE, TARGET, STATE_KEY = 'flow', 'flow.json', 'projection'

local null = {}
local escapes = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

local function utf8(n)
    local function tail(x) return 128 + math.floor(x) % 64 end
    if n < 128 then return string.char(n) end
    if n < 2048 then return string.char(192 + math.floor(n / 64), tail(n)) end
    if n < 65536 then return string.char(224 + math.floor(n / 4096), tail(n / 64), tail(n)) end
    return string.char(240 + math.floor(n / 262144), tail(n / 4096), tail(n / 64), tail(n))
end

local function unescape(chunk)
    local parts, pos = {}, 1
    while true do
        local slash = chunk:find('\\', pos, true)
        if not slash then
            parts[#parts + 1] = chunk:sub(pos)
            return table.concat(parts)
        end
        parts[#parts + 1] = chunk:sub(pos, slash - 1)
        local esc = chunk:sub(slash + 1, slash + 1)
        pos = slash + 2
        if esc == 'u' then
            local n = tonumber(assert(chunk:match('^%x%x%x%x', pos)), 16)
            pos = pos + 4
            if n >= 55296 and n <= 56319 then
                local low = tonumber(assert(chunk:match('^\\u(%x%x%x%x)', pos)), 16)
                assert(low >= 56320 and low <= 57343)
                pos = pos + 6
                n = 65536 + (n - 55296) * 1024 + low - 56320
            end
            assert(n < 55296 or n > 57343)
            parts[#parts + 1] = utf8(n)
        else
            parts[#parts + 1] = assert(escapes[esc])
        end
    end
end

-- The VM charges every byte a search visits, so this decoder looks at each byte
-- about once and trusts the host, which already parsed the line, for plain text.
-- With `raw`, string values keep their JSON escapes: exported text is copied,
-- never decoded and encoded again. A null field is the same as an absent one.
local function decode(s, raw)
    assert(type(s) == 'string')
    local pos = 1
    local function peek()
        local b = s:byte(pos)
        while b == 32 or b == 10 or b == 13 or b == 9 do
            pos = pos + 1
            b = s:byte(pos)
        end
        return b
    end
    local function quoted()
        local first = pos + 1
        local stop = assert(s:find('"', first, true))
        while s:byte(stop - 1) == 92 do
            local run = stop - 1
            while s:byte(run - 1) == 92 do run = run - 1 end
            if (stop - run) % 2 == 0 then break end
            stop = assert(s:find('"', stop + 1, true))
        end
        pos = stop + 1
        return s:sub(first, stop - 1)
    end
    local function value(depth)
        assert(depth <= 16)
        local c = peek()
        if c == 34 then return raw and quoted() or unescape(quoted()) end
        if c == 123 or c == 91 then
            local result, close = {}, c + 2
            pos = pos + 1
            if peek() ~= close then
                while true do
                    local key, after
                    if c == 91 then
                        key = #result + 1
                    else
                        key, after = s:match('^%s*"([%w_]+)"%s*:%s*()', pos)
                        if key then
                            pos = after
                        else
                            assert(peek() == 34)
                            key = unescape(quoted())
                            assert(peek() == 58)
                            pos = pos + 1
                        end
                        assert(result[key] == nil)
                    end
                    local item = value(depth + 1)
                    if item ~= null or c == 91 then result[key] = item end
                    local separator = peek()
                    if separator == close then break end
                    assert(separator == 44)
                    pos = pos + 1
                end
            end
            pos = pos + 1
            return result
        end
        if c == 116 then pos = pos + 4 return true end
        if c == 102 then pos = pos + 5 return false end
        if c == 110 then pos = pos + 4 return null end
        local token = assert(s:match('^[%d%.%+%-eE]+', pos))
        pos = pos + #token
        return assert(tonumber(token))
    end
    local result = value(0)
    assert(peek() == nil)
    return result
end

local function quote(s)
    if s:find('["\\%c]') then
        s = s:gsub('["\\%c]', function(c)
            if c == '"' or c == '\\' then return '\\' .. c end
            return string.format('\\u%04x', c:byte())
        end)
    end
    return '"' .. s .. '"'
end

-- Encodes objects, nonempty lists, strings, booleans and integers.
local function encode(v)
    if v == nil or v == null then return 'null' end
    if type(v) == 'number' then return string.format('%.0f', v) end
    if type(v) == 'boolean' then return tostring(v) end
    if type(v) == 'string' then return quote(v) end
    local out = {}
    if v[1] ~= nil then
        for i, item in ipairs(v) do out[i] = encode(item) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    for k, item in pairs(v) do out[#out + 1] = quote(k) .. ':' .. encode(item) end
    return '{' .. table.concat(out, ',') .. '}'
end

-- `body` is already JSON. Anything but a plain success becomes nil.
local function call(method, body, raw)
    if #body > MAX_REQUEST then return nil end
    local ok, reply = pcall(host_call, method, body)
    if not ok then return nil end
    local parsed, result = pcall(decode, reply, raw)
    if not parsed or result == false then return nil end
    if type(result) == 'table' and (result.error or result.ok == false) then return nil end
    return result
end

local function rpc(method, params) return call(method, encode(params)) end

local function integer(n, minimum)
    return type(n) == 'number' and n >= minimum and n <= MAX_ID and n % 1 == 0
end

local function text(v) return type(v) == 'string' and v or '' end

local function duration(n)
    if n == nil then return 'null' end
    return integer(n, 0) and string.format('%.0f', n)
end

local function blank(name)
    if name:find('^[^%s\\]') then return false end
    local code = name:match('^\\u(%x%x%x%x)')
    if code and tonumber(code, 16) > 32 then return false end
    return not unescape(name):find('%S')
end

-- `g` was decoded with `raw`: its strings are JSON text without the quotes. Core
-- rejects the whole file for one bad row, so such a row is skipped and counted.
local function encode_row(g)
    if blank(text(g.name)) or not integer(g.effective_playtime_s, 0) then return nil end
    local main, extra = duration(g.hltb_main_s), duration(g.hltb_extra_s)
    local complete = duration(g.hltb_completionist_s)
    if not (main and extra and complete) then return nil end
    return table.concat({
        '{"id":', string.format('%.0f', g.id),
        ',"legacy_guid":"', text(g.legacy_guid),
        '","name":"', g.name,
        '","sorting_name":"', text(g.sorting_name),
        '","primary_source":"', text(g.primary_source),
        '","is_installed":', tostring(g.is_installed == true),
        ',"is_favorite":', tostring(g.is_favorite == true),
        ',"effective_playtime_s":', string.format('%.0f', g.effective_playtime_s),
        ',"last_activity":"', text(g.last_activity),
        '","cover_path":"', text(g.cover_path),
        '","hltb_main_s":', main,
        ',"hltb_extra_s":', extra,
        ',"hltb_completionist_s":', complete, '}'})
end

local function query(after, limit)
    local reply = call('games.query', encode({after_id = after, limit = limit,
        include_hidden = false, hide_secondary_duplicates = true}), true)
    if type(reply) ~= 'table' or type(reply.games) ~= 'table' then return nil end
    return reply
end

-- Visible games with after < id <= upto. Strictly ascending ids prove that no
-- game can appear twice, however the library changes between two jobs.
local function read_page(after, upto)
    local reply = query(after, PAGE_SIZE)
    if not reply then return nil, 'query_failed' end
    local rows, skipped, last, complete = {}, 0, after, false
    for _, game in ipairs(reply.games) do
        if type(game) ~= 'table' or not integer(game.id, last + 1) then return nil, 'unordered_page' end
        last = game.id
        if last > upto then
            complete = true
            break
        end
        if game.is_hidden ~= true then
            local row = encode_row(game)
            if row then rows[#rows + 1] = row else skipped = skipped + 1 end
        end
    end
    local more = false
    if not complete and #reply.games > 0 then
        more = reply.has_more
        if type(more) ~= 'boolean' then
            local probe = query(last, 1)
            if not probe then return nil, 'query_failed' end
            more = #probe.games > 0
        end
    end
    return {content = table.concat(rows, ','), games = #rows, skipped = skipped, last = last,
        more = more and last < upto}
end

local function header(stamp)
    return '{"version":1,"generated_at":"' .. stamp .. '","games":['
end

local function part_path(index) return string.format('%s.part-%.0f', TARGET, index) end

local function operation(kind, state, detail)
    return string.format('%s:%s:%.0f:%s', kind, state.stamp, state.generation, detail)
end

-- `content` is JSON text, which has no raw control characters: %q then escapes
-- exactly the quotes and backslashes, for a fraction of what gsub costs.
local function write_file(path, content, key)
    local options = encode({scope = SCOPE, path = path, atomic = true, idempotency_key = key})
    return call('fs.write', options:sub(1, -2) .. ',"content":' .. string.format('%q', content) .. '}')
end

local function stage(state, index, page)
    return write_file(part_path(index), page.content, operation('part', state, string.format('%.0f', index)))
end

-- `shards` is one "after:games:skipped " entry per staged page. Text costs the
-- VM little to load, extend and save on every page of a long export.
local function entry(after, page) return string.format('%.0f:%.0f:%.0f ', after, page.games, page.skipped) end

local function shard_list(state)
    local list = {}
    for after, games, skipped in state.shards:gmatch('(%d+):(%d+):(%d+)') do
        list[#list + 1] = {after = tonumber(after), games = tonumber(games), skipped = tonumber(skipped)}
    end
    return list
end

-- A broker that does not know `parts` finds no `content` and must refuse, so a
-- fragment can never replace the last complete projection.
local function publish(state, shards)
    local parts = {}
    for i, shard in ipairs(shards) do
        if shard.games > 0 then parts[#parts + 1] = '{"path":"' .. part_path(i) .. '"}' end
    end
    local options = encode({scope = SCOPE, path = TARGET, atomic = true,
        idempotency_key = operation('publish', state, 'parts')})
    return call('fs.write', table.concat({options:sub(1, -2), ',"parts":[', encode({text = header(state.stamp)}), ',',
        table.concat(parts, ',{"text":","},'), #parts > 0 and ',' or '', '{"text":"]}"}]}'}))
end

local function load_state()
    local reply = rpc('kv.get', {key = STATE_KEY})
    if type(reply) ~= 'table' then return nil end
    local state = reply.value
    if type(state) ~= 'table' or not integer(state.generation, 1) or type(state.shards) ~= 'string' then
        return {generation = 0, status = 'new'}
    end
    return state
end

local function save(state)
    return rpc('kv.set', {key = STATE_KEY, value = state, idempotency_key = operation('state', state,
        string.format('%.0f:%s:%s:%.0f', state.after, state.status, tostring(state.dirty), state.waiting))})
end

local function failure(reason) return encode({ok = false, error = reason}) end

-- Give up this generation so the next event or manual action starts afresh.
local function abandon(state, reason)
    state.status, state.dirty = 'failed', false
    save(state)
    return failure(reason)
end

local function progress(p, games, status)
    if p.job_id ~= nil then
        rpc('jobs.progress', {job_id = p.job_id, current = games, status = status})
    end
end

-- The sandbox has no clock: the host stamps the request that starts an export.
local function timestamp(p)
    return text(p.generated_at):match('^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d[%d%.]*Z$') or ''
end

local function begin(state, stamp)
    state.generation = state.generation + 1
    state.status, state.dirty, state.after, state.waiting = 'running', false, 0, 0
    state.stamp, state.shards, state.count, state.games, state.skipped = stamp, '', 0, 0, 0
end

local function enqueue(state)
    return rpc('jobs.enqueue', {kind = 'flow.export_page',
        payload = {generation = state.generation, after = state.after},
        idempotency_key = operation('flow-exporter', state, string.format('%.0f', state.after))})
end

local function published(state, p)
    local games, skipped = state.games, state.skipped
    state.status = 'ready'
    state.last = {games = games, skipped = skipped, generated_at = state.stamp}
    progress(p, games, 'published')
    -- Changes arrived during the export: any number of them costs one more pass.
    local again = state.dirty
    if again then begin(state, state.stamp) end
    if not save(state) then return failure('state_failed') end
    if again and not enqueue(state) then return abandon(state, 'enqueue_failed') end
    return encode({ok = true, published = true, games = games, skipped = skipped})
end

local function export_page(state, p)
    local page, reason = read_page(state.after, MAX_ID)
    if not page then return abandon(state, reason) end
    state.count, state.shards = state.count + 1, state.shards .. entry(state.after, page)
    state.games, state.skipped = state.games + page.games, state.skipped + page.skipped
    if state.count == 1 and not page.more then
        if not write_file(TARGET, header(state.stamp) .. page.content .. ']}', operation('publish', state, 'whole')) then
            return abandon(state, 'write_failed')
        end
        return published(state, p)
    end
    if not stage(state, state.count, page) then return abandon(state, 'write_failed') end
    if not page.more then
        if not publish(state, shard_list(state)) then return abandon(state, 'write_failed') end
        return published(state, p)
    end
    state.after, state.waiting = page.last, 0
    if not save(state) then return failure('state_failed') end
    if not enqueue(state) then return abandon(state, 'enqueue_failed') end
    progress(p, state.games, 'exporting')
    return encode({ok = true, published = false, games = state.games})
end

local function rebuild(state, p)
    begin(state, timestamp(p))
    return export_page(state, p)
end

-- One changed game rewrites only the page that covers its id. The last page is
-- open-ended, so new games land there until it is full.
local function refresh_game(state, p)
    local shards, index = shard_list(state), state.count
    while shards[index].after >= p.game_id do index = index - 1 end
    local shard, following = shards[index], shards[index + 1]
    local page = read_page(shard.after, following and following.after or MAX_ID)
    if not page or page.more then return rebuild(state, p) end
    state.generation, state.stamp = state.generation + 1, timestamp(p)
    state.games, state.skipped = state.games + page.games - shard.games, state.skipped + page.skipped - shard.skipped
    shard.games, shard.skipped = page.games, page.skipped
    local entries = {}
    for i, item in ipairs(shards) do entries[i] = entry(item.after, item) end
    state.shards = table.concat(entries)
    if not stage(state, index, page) or not publish(state, shards) then return abandon(state, 'write_failed') end
    return published(state, p)
end

-- A worker can die after saving its cursor and before queueing the next page.
-- Queueing the current page again is harmless: its idempotency key is the same.
local function keep_running(state)
    if not enqueue(state) then return failure('enqueue_failed') end
    return encode({ok = true, published = false, coalesced = true})
end

local function changed(p)
    local state = load_state()
    if not state then return failure('state_unavailable') end
    if state.status == 'running' then
        -- A continuation that failed for good keeps its key, so queueing it again does nothing.
        state.dirty, state.waiting = true, state.waiting + 1
        if state.waiting > MAX_WAITING then return rebuild(state, p) end
        if not save(state) then return failure('state_failed') end
        return keep_running(state)
    end
    if state.status == 'ready' and state.count > 1 and integer(p.game_id, 1) then
        return refresh_game(state, p)
    end
    return rebuild(state, p)
end

local function resume(p)
    local state = load_state()
    if not state then return failure('state_unavailable') end
    if state.status ~= 'running' then return encode({ok = true, published = false, superseded = true}) end
    if p.generation ~= state.generation or p.after ~= state.after then return keep_running(state) end
    return export_page(state, p)
end

local function parameters(raw)
    local ok, p = pcall(decode, raw)
    if not ok or type(p) ~= 'table' or p == null then return nil end
    return p
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end

-- Neither a store nor a metadata provider.
function library_sync() return 'null' end
function metadata_resolve() return 'null' end

function action_invoke(raw)
    local p = parameters(raw)
    if not p then return failure('invalid_params') end
    if (p.action or p.action_id or p.id) ~= 'flow.rebuild_index' then return failure('unknown_action') end
    local state = load_state()
    if not state then return failure('state_unavailable') end
    return rebuild(state, p)
end

-- Activation events and this plugin's own continuation jobs both arrive here.
function job_run(raw)
    local p = parameters(raw)
    if not p then return failure('invalid_params') end
    local payload = p.payload
    if type(payload) == 'table' then
        payload.job_id = p.job_id
        payload.generated_at = payload.generated_at or p.generated_at
        p = payload
    end
    if p.generation ~= nil then return resume(p) end
    return changed(p)
end

function ui_resolve(raw)
    local p = parameters(raw)
    if not p or p.slot ~= 'settings.flow-exporter' then return 'null' end
    local state = load_state() or {status = 'unavailable'}
    local rows = {{label = 'Projection', value = TARGET}, {label = 'Status', value = state.status}}
    if state.last then
        rows[3] = {label = 'Games', value = encode(state.last.games)}
        rows[4] = {label = 'Skipped rows', value = encode(state.last.skipped)}
        rows[5] = {label = 'Generated at', value = state.last.generated_at}
    end
    return encode({slot = p.slot, component = 'metadata-rows', payload = {rows = rows}})
end
