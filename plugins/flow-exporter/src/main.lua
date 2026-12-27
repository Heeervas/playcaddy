-- Publishes the Flow Launcher search projection (flow.json, version 1).
-- Protocol v1 passes JSON strings, and the sandbox has no modules, clock or files.
-- A library rarely fits one 1 MiB message or one instruction budget, so a rebuild
-- exports one bounded page per job into generation-specific immutable partitions
-- and publishes only after the last clean page is staged.
local PAGE_SIZE = 20               -- caps input bytes so large rows stay within 500k VM steps
local MAX_PAGE_BYTES = 49152       -- 48 KiB per staged partition keeps encode + %q well under 500k steps
local MAX_REQUEST = 1000000        -- host lines stop at 1 MiB, envelope included
local MAX_PROJECTION_BYTES = 33554432  -- 32 MiB; matches MAX_BYTES in core/ipc/projection.blood
local MAX_ID = 9007199254740991
local MAX_WAITING = 25             -- events without a page of progress before starting over
local SCOPE, TARGET, STATE_KEY = 'flow', 'flow.json', 'projection'

local null = {}
local ARRAY_MT, OBJECT_MT = {}, {}
local escapes = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

local function is_array(v) return type(v) == 'table' and getmetatable(v) == ARRAY_MT end
local function is_object(v) return type(v) == 'table' and getmetatable(v) == OBJECT_MT end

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
-- never decoded and encoded again. Arrays and objects keep distinct metatables.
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
            setmetatable(result, c == 91 and ARRAY_MT or OBJECT_MT)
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

-- Encodes objects, lists, strings, booleans and integers.
local function encode(v)
    if v == nil or v == null then return 'null' end
    if type(v) == 'number' then return string.format('%.0f', v) end
    if type(v) == 'boolean' then return tostring(v) end
    if type(v) == 'string' then return quote(v) end
    local out = {}
    local mt = getmetatable(v)
    if mt == ARRAY_MT or (mt ~= OBJECT_MT and v[1] ~= nil) then
        for i = 1, #v do out[i] = encode(v[i]) end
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

-- Checks whether a raw JSON string value (without quotes) contains only ASCII
-- whitespace without decoding a huge tail.
local function blank(name)
    local pos, len = 1, #name
    while pos <= len do
        local _, ws_end = name:find('^[ \t\r\n]+', pos)
        if ws_end then pos = ws_end + 1 end
        if pos > len then return true end
        if name:byte(pos) ~= 92 then return false end
        local esc = name:sub(pos + 1, pos + 1)
        if esc == 't' or esc == 'n' or esc == 'r' or esc == 'f' then
            pos = pos + 2
        elseif esc == 'u' then
            local hex = name:match('^%x%x%x%x', pos + 2)
            if not hex then return false end
            local code = tonumber(hex, 16)
            if code ~= 32 and code ~= 9 and code ~= 10 and code ~= 11 and code ~= 12 and code ~= 13 then
                return false
            end
            pos = pos + 6
        else
            return false
        end
    end
    return true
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
    if not is_object(reply) then return nil, 'query_failed' end
    if not is_array(reply.games) then return nil, 'malformed_page' end
    if reply.has_more ~= nil and type(reply.has_more) ~= 'boolean' then return nil, 'malformed_page' end
    return reply
end

-- Visible games with after < id <= upto, bounded by both row count and bytes.
-- Strictly ascending ids prove no game can appear twice across jobs.
local function read_page(after, upto, limit)
    local batch = integer(limit, 1) and math.min(limit, PAGE_SIZE) or PAGE_SIZE
    local reply, err = query(after, batch)
    if not reply then return nil, err end
    if #reply.games == 0 and reply.has_more == true then return nil, 'malformed_page' end
    local rows, page_bytes, skipped, last = {}, 0, 0, after
    local complete, truncated = false, false
    for i = 1, #reply.games do
        local game = reply.games[i]
        if not is_object(game) or not integer(game.id, last + 1) then return nil, 'unordered_page' end
        if game.id > upto then
            complete = true
            break
        end
        if game.is_hidden ~= true then
            local row = encode_row(game)
            if row then
                local added = #row + (#rows > 0 and 1 or 0)
                if #rows > 0 and page_bytes + added > MAX_PAGE_BYTES then
                    truncated = true
                    break
                end
                rows[#rows + 1] = row
                page_bytes = page_bytes + added
            else
                skipped = skipped + 1
            end
        end
        last = game.id
    end
    local more, next_limit = false, batch
    if truncated then
        more = true
        next_limit = math.max(1, math.min(batch, #rows))
    elseif not complete and #reply.games > 0 then
        more = reply.has_more
        if type(more) ~= 'boolean' then
            local probe, perr = query(last, 1)
            if not probe then return nil, perr end
            if #probe.games == 0 and probe.has_more == true then return nil, 'malformed_page' end
            if #probe.games > 0 then
                if not is_object(probe.games[1]) or not integer(probe.games[1].id, last + 1) then
                    return nil, 'unordered_page'
                end
                more = probe.games[1].id <= upto
            else
                more = false
            end
        else
            more = more and last < upto
        end
        if page_bytes <= math.floor(MAX_PAGE_BYTES / 2) and batch < PAGE_SIZE then
            next_limit = math.min(PAGE_SIZE, batch * 2)
        end
    end
    return {content = table.concat(rows, ','), bytes = page_bytes, games = #rows,
        skipped = skipped, last = last, more = more, next_limit = next_limit}
end

local function header(stamp)
    return '{"version":1,"generated_at":"' .. stamp .. '","games":['
end

local function projected_bytes(stamp, content_bytes, nonempty_shards)
    local commas = nonempty_shards > 1 and (nonempty_shards - 1) or 0
    return #header(stamp) + content_bytes + commas + 2
end

local function part_path(gen, index)
    return string.format('%s.part-g%.0f-%.0f.json', TARGET, gen, index)
end

local function op_key(kind, gen, detail)
    return string.format('%s:%.0f:%s', kind, gen, detail)
end

-- `content` is JSON text, which has no raw control characters: %q then escapes
-- exactly the quotes and backslashes, for a fraction of what gsub costs.
local function write_file(path, content, key)
    local options = encode({scope = SCOPE, path = path, atomic = true, idempotency_key = key})
    return call('fs.write', options:sub(1, -2) .. ',"content":' .. string.format('%q', content) .. '}')
end

local function stage(gen, index, page)
    return write_file(part_path(gen, index), page.content, op_key('part', gen, string.format('%.0f', index)))
end

-- Each shard is "after:part_gen:part_idx:games:skipped:bytes ".
-- Recording part_gen and part_idx per shard keeps every committed partition immutable.
local function shard_entry(after, part_gen, part_idx, games, skipped, bytes)
    return string.format('%.0f:%.0f:%.0f:%.0f:%.0f:%.0f ', after, part_gen, part_idx, games, skipped, bytes)
end

local function shard_list(manifest)
    local list = {}
    for after, gen, idx, games, skipped, bytes in manifest.shards:gmatch('(%d+):(%d+):(%d+):(%d+):(%d+):(%d+)') do
        list[#list + 1] = {
            after = tonumber(after), gen = tonumber(gen), idx = tonumber(idx),
            games = tonumber(games), skipped = tonumber(skipped), bytes = tonumber(bytes),
        }
    end
    return list
end

-- A broker that does not know `parts` finds no `content` and must refuse, so a
-- fragment can never replace the last complete projection.
local function publish(gen, stamp, shards)
    local parts = {}
    for _, shard in ipairs(shards) do
        if shard.games > 0 then
            parts[#parts + 1] = '{"path":"' .. part_path(shard.gen, shard.idx) .. '"}'
        end
    end
    local options = encode({scope = SCOPE, path = TARGET, atomic = true,
        idempotency_key = op_key('publish', gen, 'parts')})
    return call('fs.write', table.concat({options:sub(1, -2), ',"parts":[', encode({text = header(stamp)}), ',',
        table.concat(parts, ',{"text":","},'), #parts > 0 and ',' or '', '{"text":"]}"}]}'}))
end

local function load_state()
    local reply = rpc('kv.get', {key = STATE_KEY})
    if not is_object(reply) then return nil end
    local state = reply.value
    if not is_object(state) or not integer(state.seq, 0) then
        return {seq = 0, status = 'new'}
    end
    return state
end

local function save_state(state, gen, step)
    return rpc('kv.set', {key = STATE_KEY, value = state, idempotency_key = op_key('state', gen, step)})
end

local function failure(reason) return encode({ok = false, error = reason}) end

-- Give up the active generation while keeping seq and last committed manifest intact.
local function abandon(state, reason)
    local active = state.active
    local gen = is_object(active) and integer(active.gen, 1) and active.gen or state.seq
    local step = is_object(active) and string.format('abandon:%.0f', active.count or 0) or 'abandon'
    state.status = 'failed'
    state.active = nil
    save_state(state, gen, step)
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

-- Reserve and persist a monotonic generation BEFORE any staging or enqueue.
local function start_generation(state, stamp)
    state.seq = state.seq + 1
    local gen = state.seq
    state.status = 'running'
    state.active = {
        gen = gen, stamp = stamp, dirty = false, dirty_stamp = '',
        after = 0, waiting = 0, limit = PAGE_SIZE,
        shards = '', count = 0, games = 0, skipped = 0, bytes = 0, nonempty = 0,
    }
    return save_state(state, gen, 'begin')
end

local function enqueue(active)
    return rpc('jobs.enqueue', {kind = 'flow.export_page',
        payload = {generation = active.gen, after = active.after},
        idempotency_key = op_key('flow-exporter', active.gen, string.format('%.0f', active.after))})
end

local function restart_dirty(state, p)
    local active = state.active
    local stamp = (text(active.dirty_stamp) ~= '' and active.dirty_stamp) or text(active.stamp)
    if not start_generation(state, stamp) then return failure('state_failed') end
    if not enqueue(state.active) then return abandon(state, 'enqueue_failed') end
    progress(p, 0, 'exporting')
    return encode({ok = true, published = false, restarted = true})
end

local function commit_active(state, p)
    local active = state.active
    local games, skipped, stamp, gen = active.games, active.skipped, active.stamp, active.gen
    state.status = 'ready'
    state.committed = {
        gen = gen, stamp = stamp, shards = active.shards, count = active.count,
        games = games, skipped = skipped, bytes = active.bytes, nonempty = active.nonempty,
    }
    state.active = nil
    state.last = {games = games, skipped = skipped, generated_at = stamp}
    progress(p, games, 'published')
    if not save_state(state, gen, 'commit') then return failure('state_failed') end
    return encode({ok = true, published = true, games = games, skipped = skipped})
end

local function export_page(state, p)
    local active = state.active
    if active.dirty then return restart_dirty(state, p) end
    local page, reason = read_page(active.after, MAX_ID, active.limit)
    if not page then return abandon(state, reason) end
    local idx = active.count + 1
    local new_bytes = active.bytes + (page.games > 0 and page.bytes or 0)
    local new_nonempty = active.nonempty + (page.games > 0 and 1 or 0)
    if projected_bytes(active.stamp, new_bytes, new_nonempty) > MAX_PROJECTION_BYTES then
        return abandon(state, 'projection_too_large')
    end
    active.count = idx
    active.shards = active.shards .. shard_entry(active.after, active.gen, idx, page.games, page.skipped, page.bytes)
    active.games = active.games + page.games
    active.skipped = active.skipped + page.skipped
    active.bytes = new_bytes
    active.nonempty = new_nonempty
    active.limit = page.next_limit
    if idx == 1 and not page.more then
        if active.dirty then return restart_dirty(state, p) end
        if not write_file(TARGET, header(active.stamp) .. page.content .. ']}', op_key('publish', active.gen, 'whole')) then
            return abandon(state, 'write_failed')
        end
        return commit_active(state, p)
    end
    if page.games > 0 then
        if not stage(active.gen, idx, page) then return abandon(state, 'write_failed') end
    end
    if not page.more then
        if active.dirty then return restart_dirty(state, p) end
        if not publish(active.gen, active.stamp, shard_list(active)) then
            return abandon(state, 'write_failed')
        end
        return commit_active(state, p)
    end
    active.after, active.waiting = page.last, 0
    if not save_state(state, active.gen, string.format('page:%.0f', idx)) then
        return abandon(state, 'state_failed')
    end
    if not enqueue(active) then return abandon(state, 'enqueue_failed') end
    progress(p, active.games, 'exporting')
    return encode({ok = true, published = false, games = active.games})
end

local function rebuild(state, p)
    if not start_generation(state, timestamp(p)) then return failure('state_failed') end
    return export_page(state, p)
end

-- One changed game writes a fresh generation-specific partition for its shard,
-- leaving every committed partition untouched until flow.json is published.
local function refresh_game(state, p)
    local committed = state.committed
    local shards = shard_list(committed)
    local index = #shards
    while index >= 1 and shards[index].after >= p.game_id do index = index - 1 end
    if index < 1 then return rebuild(state, p) end
    local shard, following = shards[index], shards[index + 1]
    local page, reason = read_page(shard.after, following and following.after or MAX_ID, PAGE_SIZE)
    if not page then return failure(reason) end
    if page.more then return rebuild(state, p) end
    local stamp = timestamp(p)
    local new_bytes = committed.bytes - (shard.games > 0 and shard.bytes or 0) + (page.games > 0 and page.bytes or 0)
    local new_nonempty = committed.nonempty - (shard.games > 0 and 1 or 0) + (page.games > 0 and 1 or 0)
    if projected_bytes(stamp, new_bytes, new_nonempty) > MAX_PROJECTION_BYTES then
        return failure('projection_too_large')
    end
    -- Persist monotonic generation BEFORE staging any new partition.
    -- Marking status='refreshing' ensures a failed commit cannot silently revert
    -- this shard on a subsequent incremental refresh.
    state.seq = state.seq + 1
    local gen = state.seq
    state.status = 'refreshing'
    if not save_state(state, gen, 'reserve') then return failure('state_failed') end
    if page.games > 0 then
        if not stage(gen, index, page) then return abandon(state, 'write_failed') end
    end
    local updated = {}
    for i, item in ipairs(shards) do
        if i == index then
            updated[i] = {after = shard.after, gen = gen, idx = index,
                games = page.games, skipped = page.skipped, bytes = page.bytes}
        else
            updated[i] = item
        end
    end
    if not publish(gen, stamp, updated) then return abandon(state, 'write_failed') end
    local new_games = committed.games + page.games - shard.games
    local new_skipped = committed.skipped + page.skipped - shard.skipped
    local entries = {}
    for i, item in ipairs(updated) do
        entries[i] = shard_entry(item.after, item.gen, item.idx, item.games, item.skipped, item.bytes)
    end
    state.status = 'ready'
    state.committed = {
        gen = gen, stamp = stamp, shards = table.concat(entries), count = #updated,
        games = new_games, skipped = new_skipped, bytes = new_bytes, nonempty = new_nonempty,
    }
    state.last = {games = new_games, skipped = new_skipped, generated_at = stamp}
    progress(p, new_games, 'published')
    if not save_state(state, gen, 'commit') then return failure('state_failed') end
    return encode({ok = true, published = true, games = new_games, skipped = new_skipped})
end

-- A worker can die after saving its cursor and before queueing the next page.
-- Queueing the current page again is harmless: its idempotency key is the same.
local function keep_running(active)
    if not enqueue(active) then return failure('enqueue_failed') end
    return encode({ok = true, published = false, coalesced = true})
end

local function changed(p)
    local state = load_state()
    if not state then return failure('state_unavailable') end
    if state.status == 'running' and is_object(state.active) then
        local active = state.active
        -- A continuation that failed for good keeps its key, so queueing it again does nothing.
        active.dirty = true
        active.waiting = (active.waiting or 0) + 1
        local ts = timestamp(p)
        if ts ~= '' then active.dirty_stamp = ts end
        if active.waiting > MAX_WAITING then return rebuild(state, p) end
        if not save_state(state, active.gen, string.format('wait:%.0f', active.waiting)) then
            return failure('state_failed')
        end
        return keep_running(active)
    end
    if state.status == 'ready' and is_object(state.committed)
        and type(state.committed.shards) == 'string' and (state.committed.count or 0) > 1
        and integer(p.game_id, 1) then
        return refresh_game(state, p)
    end
    return rebuild(state, p)
end

local function resume(p)
    local state = load_state()
    if not state then return failure('state_unavailable') end
    if state.status ~= 'running' or not is_object(state.active) then
        return encode({ok = true, published = false, superseded = true})
    end
    local active = state.active
    if active.dirty then
        local ts = (text(active.dirty_stamp) ~= '' and active.dirty_stamp) or text(active.stamp)
        return rebuild(state, {generated_at = ts, job_id = p.job_id})
    end
    if p.generation ~= active.gen or p.after ~= active.after then return keep_running(active) end
    return export_page(state, p)
end

local function parameters(raw)
    local ok, p = pcall(decode, raw)
    if not ok or not is_object(p) then return nil end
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
    if is_object(payload) then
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
    if is_object(state.last) then
        rows[3] = {label = 'Games', value = encode(state.last.games)}
        rows[4] = {label = 'Skipped rows', value = encode(state.last.skipped)}
        rows[5] = {label = 'Generated at', value = state.last.generated_at}
    end
    return encode({slot = p.slot, component = 'metadata-rows', payload = {rows = rows}})
end
