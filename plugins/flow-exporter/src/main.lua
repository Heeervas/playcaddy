-- Publishes the Flow Launcher search projection (flow.json, version 1).
-- Protocol v1 passes JSON strings, and the sandbox has no modules, clock or files.
-- A library rarely fits one 1 MiB message or one instruction budget, so a rebuild
-- exports one bounded page per job into content-addressed, generation-specific
-- immutable partitions and publishes only after the last clean page is staged.
-- Sized for the 10 million steps of a call: his 2,567 visible games take seven jobs.
local PAGE_SIZE = 400                 -- caps initial row count per page
local MAX_PARTITION_BYTES = 262144    -- hard ceiling per staged partition and single row
local MAX_PAGE_BYTES = 262144         -- multi-row packing target
local MAX_PAGE_INPUT_BYTES = 400000   -- raw query reply cap checked BEFORE decode
local MAX_REQUEST = 1000000           -- host lines stop at 1 MiB, envelope included
local MAX_PROJECTION_BYTES = 33554432 -- 32 MiB; matches MAX_BYTES in core/ipc/projection.blood
local MAX_ID = 9007199254740991
local MAX_WAITING = 25                -- events without a page of progress before starting over
local SCOPE, TARGET, STATE_KEY, DIRTY_KEY = 'flow', 'flow.json', 'projection', 'dirty_gen'

-- Monotonic high-water mark of generations invalidated in this worker, backing
-- up the redundant durable KV markers (DIRTY_KEY and STATE_KEY).
local INVALIDATED_GEN = 0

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
    if not chunk:find('\\', 1, true) then return chunk end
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

-- Strictly byte-order-sensitive 64-bit hex digest in pure Lua 5.1 (no bitwise ops).
-- Rolls two independent prime-modulus hashes sequentially over every 4-byte
-- big-endian word (non-commutative, exact inside IEEE-754 double's 53-bit mantissa).
local function digest16(s)
    local len, byte = #s, string.byte
    local h1 = (2166136261 + len) % 4294967291
    local h2 = (2654435761 + len) % 4294967279
    local rem = len % 16
    local stop = len - rem
    for i = 1, stop, 16 do
        local a1, a2, a3, a4, b1, b2, b3, b4, c1, c2, c3, c4, d1, d2, d3, d4 = byte(s, i, i + 15)
        local w1 = a1 * 16777216 + a2 * 65536 + a3 * 256 + a4
        h1 = (h1 * 65521 + w1 + 1) % 4294967291
        h2 = (h2 * 131071 + w1 + i) % 4294967279
        local w2 = b1 * 16777216 + b2 * 65536 + b3 * 256 + b4
        h1 = (h1 * 65521 + w2 + 1) % 4294967291
        h2 = (h2 * 131071 + w2 + i + 4) % 4294967279
        local w3 = c1 * 16777216 + c2 * 65536 + c3 * 256 + c4
        h1 = (h1 * 65521 + w3 + 1) % 4294967291
        h2 = (h2 * 131071 + w3 + i + 8) % 4294967279
        local w4 = d1 * 16777216 + d2 * 65536 + d3 * 256 + d4
        h1 = (h1 * 65521 + w4 + 1) % 4294967291
        h2 = (h2 * 131071 + w4 + i + 12) % 4294967279
    end
    for i = stop + 1, len do
        local b = byte(s, i)
        h1 = (h1 * 131 + b + 1) % 4294967291
        h2 = (h2 * 65599 + b * 17 + i) % 4294967279
    end
    return string.format('%04x%04x%04x%04x',
        math.floor(h1 / 65536), h1 % 65536,
        math.floor(h2 / 65536), h2 % 65536)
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

local function call_raw(method, body)
    if #body > MAX_REQUEST then return nil end
    local ok, reply = pcall(host_call, method, body)
    if not ok or type(reply) ~= 'string' then return nil end
    return reply
end

-- `body` is already JSON. Anything but a plain success becomes nil.
local function call(method, body, raw)
    local reply = call_raw(method, body)
    if not reply then return nil end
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

-- The names that Flow Launcher shows beside a game. The app gives the id of the library plugin.
local STORES = {['steam-library'] = 'Steam', ['epic-library'] = 'Epic', ['gog-library'] = 'GOG', ['ea-library'] = 'EA',
    ['ubisoft-library'] = 'Ubisoft', ['battlenet-library'] = 'Battle.net', ['xbox-library'] = 'Xbox',
    ['xbox-cloud'] = 'Xbox Cloud', ['playstation-library'] = 'PlayStation', amazon = 'Amazon', oculus = 'Oculus'}

-- `g` was decoded with `raw`: its strings are JSON text without the quotes. Core
-- rejects the whole file for one bad row, so such a row is skipped and counted.
local function encode_row(g)
    -- The app leaves out what it does not know.
    local seconds = g.effective_playtime_s or 0
    if blank(text(g.name)) or not integer(seconds, 0) then return nil end
    local main, extra = duration(g.hltb_main_s), duration(g.hltb_extra_s)
    local complete = duration(g.hltb_completionist_s)
    if not (main and extra and complete) then return nil end
    return table.concat({
        '{"id":', string.format('%.0f', g.id),
        ',"legacy_guid":"', text(g.legacy_guid),
        '","name":"', g.name,
        '","sorting_name":"', text(g.sorting_name),
        '","primary_source":"', STORES[g.primary_source] or text(g.primary_source),
        '","is_installed":', tostring(g.is_installed == true),
        ',"is_favorite":', tostring(g.is_favorite == true),
        ',"effective_playtime_s":', string.format('%.0f', seconds),
        ',"last_activity":"', text(g.last_activity),
        '","cover_path":"', text(g.cover_path),
        '","hltb_main_s":', main,
        ',"hltb_extra_s":', extra,
        ',"hltb_completionist_s":', complete, '}'})
end

local FIELDS = {'name', 'legacy_guid', 'sorting_name', 'primary_source', 'is_installed', 'is_favorite', 'effective_playtime_s',
    'last_activity', 'cover_path', 'hltb_main_s', 'hltb_extra_s', 'hltb_completionist_s'}

-- Check raw reply byte size BEFORE calling decode() so huge rows (e.g. CJK/emoji
-- or 60k-char titles) shrink the query batch instead of exhausting the steps of the call.
local function query(after, limit)
    local batch = integer(limit, 1) and math.min(limit, PAGE_SIZE) or PAGE_SIZE
    while batch >= 1 do
        local raw_reply = call_raw('games.query', encode({after_id = after, limit = batch, fields = FIELDS,
            include_hidden = false, hide_secondary_duplicates = true}))
        if not raw_reply then return nil, 'query_failed' end
        if #raw_reply > MAX_PAGE_INPUT_BYTES then
            if batch > 1 then
                batch = math.max(1, math.floor(batch / 2))
            else
                return nil, 'row_too_large'
            end
        else
            local parsed, reply = pcall(decode, raw_reply, true)
            if not parsed or reply == false or not is_object(reply) or reply.error or reply.ok == false then
                return nil, 'query_failed'
            end
            if not is_array(reply.games) then return nil, 'malformed_page' end
            if reply.has_more ~= nil and type(reply.has_more) ~= 'boolean' then return nil, 'malformed_page' end
            return reply, nil, batch
        end
    end
    return nil, 'row_too_large'
end

-- Visible games with after < id <= upto, bounded by row count, raw input size,
-- and MAX_PARTITION_BYTES (enforced on every row including the first).
local function read_page(after, upto, limit)
    local reply, err, batch = query(after, limit)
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
                if #row > MAX_PARTITION_BYTES then return nil, 'row_too_large' end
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

local function part_path(gen, index, part_seq, hash)
    return string.format('%s.part-g%.0f-p%.0f-s%.0f-%s.json', TARGET, gen, index, part_seq, hash)
end

local function op_key(kind, gen, detail)
    return string.format('%s:%.0f:%s', kind, gen, detail)
end

-- `content` is JSON text, which has no raw control characters: %q then escapes
-- quotes and backslashes for a fraction of what gsub costs.
local function write_file(path, content, key)
    local options = encode({scope = SCOPE, path = path, atomic = true, idempotency_key = key})
    return call('fs.write', options:sub(1, -2) .. ',"content":' .. string.format('%q', content) .. '}')
end

-- Monotonic + content-addressed staging: persisted part_seq + digest16 make
-- partition path or idempotency_key collisions impossible even under retries.
local function stage(gen, index, part_seq, page)
    local hash = digest16(page.content)
    if not write_file(part_path(gen, index, part_seq, hash), page.content,
        op_key('part', gen, string.format('%.0f:%.0f:%s', index, part_seq, hash))) then
        return nil
    end
    return hash
end

-- Each shard is strictly 8 fields: "after:part_gen:part_idx:part_seq:hash16:games:skipped:bytes ".
local function shard_entry(after, part_gen, part_idx, part_seq, hash, games, skipped, bytes)
    return string.format('%.0f:%.0f:%.0f:%.0f:%s:%.0f:%.0f:%.0f ',
        after, part_gen, part_idx, part_seq, hash, games, skipped, bytes)
end

-- Fail closed on ANY incompatible, malformed, or legacy shard entry or missing/mismatched
-- manifest.count so a partial or corrupted manifest cleanly triggers a full rebuild.
local function shard_list(manifest)
    if type(manifest) ~= 'table' or is_array(manifest) or type(manifest.shards) ~= 'string' then return nil end
    if not integer(manifest.count, 0) then return nil end
    local list = {}
    for token in manifest.shards:gmatch('%S+') do
        local after, gen, idx, seq, hash, games, skipped, bytes =
            token:match('^(%d+):(%d+):(%d+):(%d+):(%x+):(%d+):(%d+):(%d+)$')
        if not after or #hash ~= 16 then return nil end
        local a, g, i, s, gm, sk, by = tonumber(after), tonumber(gen), tonumber(idx),
            tonumber(seq), tonumber(games), tonumber(skipped), tonumber(bytes)
        if not (integer(a, 0) and integer(g, 1) and integer(i, 1) and integer(s, 0)
            and integer(gm, 0) and integer(sk, 0) and integer(by, 0)) then
            return nil
        end
        list[#list + 1] = {after = a, gen = g, idx = i, seq = s, hash = hash, games = gm, skipped = sk, bytes = by}
    end
    if #list ~= manifest.count then return nil end
    return list
end

-- A broker that does not know `parts` finds no `content` and must refuse, so a
-- fragment can never replace the last complete projection. Publish keys include
-- BOTH the persisted monotonic pub_seq AND the content-addressed manifest digest.
local function publish(gen, pub_seq, stamp, shards, total_games)
    local parts, sig = {}, {stamp, string.format('%.0f', total_games)}
    for _, shard in ipairs(shards) do
        if shard.games > 0 then
            local path = part_path(shard.gen, shard.idx, shard.seq, shard.hash)
            parts[#parts + 1] = '{"path":"' .. path .. '"}'
            sig[#sig + 1] = string.format('%s:%.0f:%.0f', path, shard.games, shard.bytes)
        end
    end
    local mhash = digest16(table.concat(sig, '|'))
    local options = encode({scope = SCOPE, path = TARGET, atomic = true,
        idempotency_key = op_key('pub', gen, string.format('%.0f:%s', pub_seq, mhash))})
    local ok = call('fs.write', table.concat({options:sub(1, -2), ',"parts":[', encode({text = header(stamp)}), ',',
        table.concat(parts, ',{"text":","},'), #parts > 0 and ',' or '', '{"text":"]}"}]}'}))
    if not ok then return nil end
    return mhash
end

local function load_state()
    local reply = rpc('kv.get', {key = STATE_KEY})
    if not is_object(reply) then return nil end
    local state = reply.value
    if not is_object(state) or not integer(state.seq, 0) then
        return {seq = 0, pub_seq = 0, part_seq = 0, status = 'new'}
    end
    if not integer(state.pub_seq, 0) then state.pub_seq = 0 end
    if not integer(state.part_seq, 0) then state.part_seq = 0 end
    return state
end

-- Dedicated durable dirty marker: survives even if kv.set(STATE_KEY) fails on a
-- mutation event and the worker restarts before the continuation runs.
local function load_dirty_marker()
    local reply = rpc('kv.get', {key = DIRTY_KEY})
    if not is_object(reply) then return nil end
    local v = reply.value
    if v == nil or v == null then return 0, '' end
    if is_object(v) and integer(v.gen, 0) then
        if v.gen > INVALIDATED_GEN then INVALIDATED_GEN = v.gen end
        return v.gen, text(v.stamp)
    end
    return nil
end

local function save_state(state, gen, step)
    return rpc('kv.set', {key = STATE_KEY, value = state, idempotency_key = op_key('state', gen, step)})
end

-- Persist a strictly monotonic part_seq BEFORE every partition write so even
-- repeated continuation retries can never collide on a partition path or key.
local function reserve_part_seq(state, gen)
    local next_part = (integer(state.part_seq, 0) and state.part_seq or 0) + 1
    state.part_seq = next_part
    if not save_state(state, gen, string.format('partseq:%.0f', next_part)) then return nil end
    return next_part
end

-- Persist a strictly monotonic pub_seq BEFORE every publication attempt so even
-- repeated A -> B -> A failed final commits never reuse a publish idempotency key.
local function reserve_pub_seq(state, gen)
    local next_pub = (integer(state.pub_seq, 0) and state.pub_seq or 0) + 1
    state.pub_seq = next_pub
    if not save_state(state, gen, string.format('pubseq:%.0f', next_pub)) then return nil end
    return next_pub
end

-- What he reads when something fails. `code` is for the tests and whoever looks at the job.
local NOT_READ, NOT_KEPT = 'No se pudo leer tu biblioteca', 'No se pudo guardar por dónde iba el índice de Flow Launcher'
local said = {
    query_failed = NOT_READ,
    malformed_page = NOT_READ,
    unordered_page = NOT_READ,
    row_too_large = 'Hay un juego con textos demasiado largos para el índice de Flow Launcher',
    projection_too_large = 'Tu biblioteca es demasiado grande para el índice de Flow Launcher',
    write_failed = 'No se pudo escribir el índice de Flow Launcher',
    state_unavailable = NOT_KEPT,
    state_failed = NOT_KEPT,
    dirty_persist_failed = NOT_KEPT,
    enqueue_failed = 'El índice de Flow Launcher se quedó a medias, vuelve a intentarlo',
    invalid_params = 'Flow Launcher Exporter no entendió lo que se le pidió',
    unknown_action = 'Flow Launcher Exporter no conoce esa acción',
}
local function failure(code) return encode({ok = false, code = code, error = said[code]}) end

local function check_invalidated(active)
    local dgen, dstamp = load_dirty_marker()
    if dgen == nil then return nil, 'state_unavailable' end
    if active.dirty == true or active.gen <= dgen or active.gen <= INVALIDATED_GEN then
        local ts = (dstamp ~= '' and dstamp)
            or (text(active.dirty_stamp) ~= '' and active.dirty_stamp)
            or text(active.stamp)
        return true, ts
    end
    return false, ''
end

-- Give up the active generation while keeping seq, pub_seq, and last committed manifest intact.
local function abandon(state, reason)
    local active = state.active
    local gen = type(active) == 'table' and integer(active.gen, 1) and active.gen or state.seq
    local step = type(active) == 'table' and string.format('abandon:%.0f', active.count or 0) or 'abandon'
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

-- Reserve and persist a monotonic generation strictly above any invalidated generation
-- BEFORE any staging or enqueue.
local function start_generation(state, stamp)
    local dgen = load_dirty_marker()
    if dgen == nil then return false, 'state_unavailable' end
    local base = state.seq
    if INVALIDATED_GEN > base then base = INVALIDATED_GEN end
    if dgen > base then base = dgen end
    state.seq = base + 1
    local gen = state.seq
    state.status = 'running'
    state.active = {
        gen = gen, stamp = stamp, dirty = false, dirty_stamp = '',
        after = 0, waiting = 0, limit = PAGE_SIZE,
        shards = '', count = 0, games = 0, skipped = 0, bytes = 0, nonempty = 0,
    }
    if not save_state(state, gen, 'begin') then return false, 'state_failed' end
    return true
end

local function enqueue(active)
    return rpc('jobs.enqueue', {kind = 'flow.export_page',
        payload = {generation = active.gen, after = active.after},
        idempotency_key = op_key('flow-exporter', active.gen, string.format('%.0f', active.after))})
end

local function restart_dirty(state, p, stamp)
    local ok, err = start_generation(state, stamp)
    if not ok then return failure(err) end
    if not enqueue(state.active) then return abandon(state, 'enqueue_failed') end
    progress(p, 0, 'Preparando el índice de Flow Launcher')
    return encode({ok = true, published = false, restarted = true})
end

local function commit_active(state, p, pub_seq, pub_hash)
    local active = state.active
    local games, skipped, stamp, gen = active.games, active.skipped, active.stamp, active.gen
    state.status = 'ready'
    state.committed = {
        gen = gen, stamp = stamp, shards = active.shards, count = active.count,
        games = games, skipped = skipped, bytes = active.bytes, nonempty = active.nonempty,
    }
    state.active = nil
    state.last = {games = games, skipped = skipped, generated_at = stamp}
    progress(p, games, 'El índice de Flow Launcher está al día')
    if not save_state(state, gen, string.format('commit:%.0f:%s', pub_seq, pub_hash)) then
        return failure('state_failed')
    end
    return encode({ok = true, published = true, games = games, skipped = skipped})
end

local rebuild -- forward declaration for fail-closed legacy shard recovery

local function export_page(state, p)
    local active = state.active
    local invalidated, dirty_ts = check_invalidated(active)
    if invalidated == nil then return failure(dirty_ts) end
    if invalidated then return restart_dirty(state, p, dirty_ts) end
    if not shard_list(active) then
        return rebuild(state, {generated_at = text(active.stamp), job_id = p.job_id})
    end
    local page, reason = read_page(active.after, MAX_ID, active.limit)
    if not page then return abandon(state, reason) end
    local idx = active.count + 1
    local new_bytes = active.bytes + (page.games > 0 and page.bytes or 0)
    local new_nonempty = active.nonempty + (page.games > 0 and 1 or 0)
    if projected_bytes(active.stamp, new_bytes, new_nonempty) > MAX_PROJECTION_BYTES then
        return abandon(state, 'projection_too_large')
    end
    local part_seq, part_hash = 0, '0000000000000000'
    if idx == 1 and not page.more then
        local inv2, ts2 = check_invalidated(active)
        if inv2 == nil then return failure(ts2) end
        if inv2 then return restart_dirty(state, p, ts2) end
        local pub_seq = reserve_pub_seq(state, active.gen)
        if not pub_seq then return failure('state_failed') end
        local payload = header(active.stamp) .. page.content .. ']}'
        local phash = digest16(payload)
        if not write_file(TARGET, payload, op_key('pub', active.gen, string.format('%.0f:whole:%s', pub_seq, phash))) then
            return abandon(state, 'write_failed')
        end
        active.count = idx
        active.shards = active.shards .. shard_entry(active.after, active.gen, idx, 0, phash, page.games, page.skipped, page.bytes)
        active.games = active.games + page.games
        active.skipped = active.skipped + page.skipped
        active.bytes = new_bytes
        active.nonempty = new_nonempty
        active.limit = page.next_limit
        return commit_active(state, p, pub_seq, phash)
    end
    if page.games > 0 then
        part_seq = reserve_part_seq(state, active.gen)
        if not part_seq then return failure('state_failed') end
        part_hash = stage(active.gen, idx, part_seq, page)
        if not part_hash then return abandon(state, 'write_failed') end
    end
    if not page.more then
        local inv2, ts2 = check_invalidated(active)
        if inv2 == nil then return failure(ts2) end
        if inv2 then return restart_dirty(state, p, ts2) end
        -- Persist monotonic pub_seq BEFORE mutating active or publishing so a failed
        -- commit keeps active at the previous cursor while advancing pub_seq on retry.
        local pub_seq = reserve_pub_seq(state, active.gen)
        if not pub_seq then return failure('state_failed') end
        active.count = idx
        active.shards = active.shards .. shard_entry(active.after, active.gen, idx, part_seq, part_hash, page.games, page.skipped, page.bytes)
        active.games = active.games + page.games
        active.skipped = active.skipped + page.skipped
        active.bytes = new_bytes
        active.nonempty = new_nonempty
        active.limit = page.next_limit
        local shards = shard_list(active)
        if not shards then
            return rebuild(state, {generated_at = text(active.stamp), job_id = p.job_id})
        end
        local mhash = publish(active.gen, pub_seq, active.stamp, shards, active.games)
        if not mhash then return abandon(state, 'write_failed') end
        return commit_active(state, p, pub_seq, mhash)
    end
    active.count = idx
    active.shards = active.shards .. shard_entry(active.after, active.gen, idx, part_seq, part_hash, page.games, page.skipped, page.bytes)
    active.games = active.games + page.games
    active.skipped = active.skipped + page.skipped
    active.bytes = new_bytes
    active.nonempty = new_nonempty
    active.limit = page.next_limit
    active.after, active.waiting = page.last, 0
    if not save_state(state, active.gen, string.format('page:%.0f:%.0f:%s', idx, part_seq, part_hash)) then
        return abandon(state, 'state_failed')
    end
    if not enqueue(active) then return abandon(state, 'enqueue_failed') end
    progress(p, active.games, 'Preparando el índice de Flow Launcher')
    return encode({ok = true, published = false, games = active.games})
end

rebuild = function(state, p)
    local ok, err = start_generation(state, timestamp(p))
    if not ok then return failure(err) end
    return export_page(state, p)
end

-- One changed game writes a content-addressed, generation-specific partition for its shard,
-- leaving every committed partition untouched until flow.json is published.
local function refresh_game(state, p)
    local committed = state.committed
    local shards = shard_list(committed)
    if not shards or #shards == 0 then return rebuild(state, p) end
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
    -- Persist monotonic generation, part_seq, and pub_seq BEFORE staging any new partition.
    local base = state.seq > INVALIDATED_GEN and state.seq or INVALIDATED_GEN
    state.seq = base + 1
    state.part_seq = (integer(state.part_seq, 0) and state.part_seq or 0) + 1
    state.pub_seq = (integer(state.pub_seq, 0) and state.pub_seq or 0) + 1
    local gen, part_seq, pub_seq = state.seq, state.part_seq, state.pub_seq
    state.status = 'refreshing'
    if not save_state(state, gen, 'reserve') then return failure('state_failed') end
    local part_hash = '0000000000000000'
    if page.games > 0 then
        part_hash = stage(gen, index, part_seq, page)
        if not part_hash then return abandon(state, 'write_failed') end
    end
    local updated = {}
    for i, item in ipairs(shards) do
        if i == index then
            updated[i] = {after = shard.after, gen = gen, idx = index, seq = part_seq, hash = part_hash,
                games = page.games, skipped = page.skipped, bytes = page.bytes}
        else
            updated[i] = item
        end
    end
    local new_games = committed.games + page.games - shard.games
    local new_skipped = committed.skipped + page.skipped - shard.skipped
    local mhash = publish(gen, pub_seq, stamp, updated, new_games)
    if not mhash then return abandon(state, 'write_failed') end
    local entries = {}
    for i, item in ipairs(updated) do
        entries[i] = shard_entry(item.after, item.gen, item.idx, item.seq, item.hash, item.games, item.skipped, item.bytes)
    end
    state.status = 'ready'
    state.committed = {
        gen = gen, stamp = stamp, shards = table.concat(entries), count = #updated,
        games = new_games, skipped = new_skipped, bytes = new_bytes, nonempty = new_nonempty,
    }
    state.last = {games = new_games, skipped = new_skipped, generated_at = stamp}
    progress(p, new_games, 'El índice de Flow Launcher está al día')
    if not save_state(state, gen, string.format('commit:%.0f:%s', pub_seq, mhash)) then
        return failure('state_failed')
    end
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
        -- Record in-memory invalidation AND redundantly persist to both DIRTY_KEY and STATE_KEY
        -- so a single kv.set failure still survives across worker restarts.
        if integer(active.gen, 1) and active.gen > INVALIDATED_GEN then INVALIDATED_GEN = active.gen end
        active.dirty = true
        active.waiting = (active.waiting or 0) + 1
        local ts = timestamp(p)
        if ts ~= '' then active.dirty_stamp = ts end
        if active.waiting > MAX_WAITING then return rebuild(state, p) end
        local dirty_ok = rpc('kv.set', {
            key = DIRTY_KEY,
            value = {gen = active.gen, stamp = active.dirty_stamp},
            idempotency_key = op_key('dirty', active.gen, string.format('%.0f', active.waiting)),
        })
        local state_ok = save_state(state, active.gen, string.format('wait:%.0f', active.waiting))
        if not dirty_ok and not state_ok then
            -- Both KV writes failed: schedule a clean rebuild job as fallback and report failure.
            rpc('jobs.enqueue', {
                kind = 'flow.rebuild_index',
                payload = {rebuild = true, generated_at = active.dirty_stamp ~= '' and active.dirty_stamp or text(active.stamp)},
                idempotency_key = op_key('dirty-rebuild', active.gen, string.format('%.0f', active.waiting)),
            })
            return failure('dirty_persist_failed')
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
    local invalidated, dirty_ts = check_invalidated(active)
    if invalidated == nil then return failure(dirty_ts) end
    if invalidated then
        return rebuild(state, {generated_at = dirty_ts, job_id = p.job_id})
    end
    if not shard_list(active) then
        return rebuild(state, {generated_at = text(active.stamp), job_id = p.job_id})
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
function library_sync() return '{"ok":true}' end
function metadata_resolve() return 'null' end

function action_invoke(raw)
    local p = parameters(raw)
    if not p then return failure('invalid_params') end
    if p.action_id ~= 'flow.rebuild_index' then return failure('unknown_action') end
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
    if p.rebuild == true then
        local state = load_state()
        if not state then return failure('state_unavailable') end
        return rebuild(state, p)
    end
    if p.generation ~= nil then return resume(p) end
    return changed(p)
end

local SHOWN = {running = 'Se está escribiendo', refreshing = 'Se está escribiendo', ready = 'Al día',
    failed = 'La última vez no se pudo escribir'}
local function day(at)
    local year, month, date = at:match('^(%d+)%-(%d+)%-(%d+)')
    return year and date .. '/' .. month .. '/' .. year or 'Nunca'
end

function ui_resolve(raw)
    local p = parameters(raw)
    if not p or p.slot ~= 'settings.flow-exporter' then return 'null' end
    local state = load_state() or {}
    local last = is_object(state.last) and state.last or {}
    local rows = {{label = 'Índice de Flow Launcher', value = SHOWN[state.status] or 'Sin escribir'},
        {label = 'Última vez que se escribió', value = day(text(last.generated_at))}}
    if last.games then rows[3] = {label = 'Juegos en el índice', value = encode(last.games)} end
    if (last.skipped or 0) > 0 then rows[4] = {label = 'Juegos que se quedaron fuera por datos raros', value = encode(last.skipped)} end
    return encode({slot = p.slot, component = 'metadata-rows', payload = {rows = rows}})
end
