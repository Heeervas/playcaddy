-- Run after src/main.lua in the same chunk (no file access in the sandbox).
local passed = 0
local library, kv, files, jobs, keys, calls, denied, crash, has_more
local STAMP = '2026-12-27T16:00:00Z'

local function game(id, fields)
    local g = {id = id, legacy_guid = 'guid-' .. id, name = 'Game ' .. id, sorting_name = '', primary_source = 'Steam',
        is_installed = true, is_favorite = false, is_hidden = false, effective_playtime_s = id, last_activity = '',
        cover_path = 'C:\\covers\\' .. id .. '.jpg', hltb_main_s = 3600, hltb_extra_s = null, hltb_completionist_s = null}
    for k, v in pairs(fields or {}) do g[k] = v end
    return g
end

local function fill(n)
    library = {}
    for id = 1, n do library[id] = game(id) end
end

-- A broker with the semantics README.md asks of the host.
local broker = {}
broker['games.query'] = function(p)
    assert(p.include_hidden == false and p.hide_secondary_duplicates == true)
    local page, more = {}, false
    for _, g in ipairs(library) do
        if g.id > p.after_id and not g.is_hidden then
            if #page == p.limit then more = true break end
            page[#page + 1] = encode(g)
        end
    end
    return '{"games":[' .. table.concat(page, ',') .. ']' .. (has_more and ',"has_more":' .. tostring(more) or '') .. '}'
end
broker['kv.get'] = function(p) return '{"value":' .. (kv[p.key] or 'null') .. '}' end
broker['kv.set'] = function(p) kv[p.key] = encode(p.value) end
broker['jobs.enqueue'] = function(p)
    if not keys[p.idempotency_key] then jobs[#jobs + 1] = p end
    keys[p.idempotency_key] = true
end
broker['fs.write'] = function(p)
    assert(p.scope == 'flow' and p.atomic == true and p.path:find('^flow%.json'))
    assert((p.content == nil) ~= (p.parts == nil))
    local out = {}
    for i, part in ipairs(p.parts or {{text = p.content}}) do out[i] = part.text or assert(files[part.path]) end
    files[p.path] = table.concat(out)
end
broker['jobs.progress'] = function() end

function host_call(method, raw)
    assert(#raw <= 1048576 and not raw:find('[\r\n]'))
    local p = decode(raw)
    calls[#calls + 1] = method
    if method == denied then error('broker rejected request') end
    if method:find('%.set$') or method:find('write') or method:find('enqueue') then assert(p.idempotency_key:find('%S')) end
    if crash and crash == #calls then crash = nil error({crash = true}) end
    return assert(broker[method])(p) or '{"ok":true}'
end

local function rebuild_index()
    return decode(action_invoke('{"action":"flow.rebuild_index","generated_at":"' .. STAMP .. '"}'))
end

local function run(job)
    return decode(job_run('{"job_id":9,"kind":"' .. job.kind .. '","payload":' .. encode(job.payload) .. '}'))
end

local function drain()
    local count = 0
    while #jobs > 0 do
        assert(run(table.remove(jobs, 1)).ok)
        count = count + 1
        assert(count < 1000)
    end
    return count
end

local function event(name, id)
    return decode(job_run('{"event":"' .. name .. '","game_id":' .. id .. ',"generated_at":"' .. STAMP .. '"}'))
end

-- The published file must list exactly the visible library, once each.
local function projection()
    local doc, expected = decode(files['flow.json']), 0
    assert(doc.version == 1)
    assert(is_array(doc.games))
    local seen = {}
    for _, g in ipairs(library) do
        if not g.is_hidden then
            expected = expected + 1
            local row = doc.games[expected]
            assert(row and not seen[row.id])
            seen[row.id] = true
            assert(row.is_hidden == nil)
            for k, v in pairs(g) do assert(k == 'is_hidden' or row[k] == v or (v == null and row[k] == nil), k) end
        end
    end
    assert(#doc.games == expected)
    return doc
end

local function test(name, fn)
    library, kv, files, jobs, keys, calls, denied, crash, has_more = {}, {}, {}, {}, {}, {}, nil, nil, true
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

test('handshake, inert providers and shutdown', function()
    assert(decode(initialize('{"protocol":1}')).protocol == 1 and decode(shutdown('{}')).ok)
    assert(library_sync('{}') == 'null' and metadata_resolve('{}') == 'null' and #calls == 0)
end)

test('an empty library publishes an empty list, not an object', function()
    assert(rebuild_index().published)
    assert(files['flow.json'] == '{"version":1,"generated_at":"' .. STAMP .. '","games":[]}')
end)

test('a row has the exact field names, order and null durations of Core', function()
    library = {game(7, {name = 'Portal', cover_path = 'a\\b.jpg'})}
    rebuild_index()
    assert(files['flow.json'] == '{"version":1,"generated_at":"' .. STAMP .. '","games":[{"id":7,"legacy_guid":"guid-7",'
        .. '"name":"Portal","sorting_name":"","primary_source":"Steam","is_installed":true,"is_favorite":false,'
        .. '"effective_playtime_s":7,"last_activity":"","cover_path":"a\\\\b.jpg","hltb_main_s":3600,'
        .. '"hltb_extra_s":null,"hltb_completionist_s":null}]}')
end)

test('quotes, backslashes, controls and non-ASCII text survive', function()
    library = {game(1, {name = 'L\195\169t\195\169 "special" \\', sorting_name = 'a\tb\\"', cover_path = '\\\\'}),
        game(2, {name = '\\"\\\\"', legacy_guid = '\1'})}
    rebuild_index()
    projection()
    assert(decode('"\\ud83c\\udfae \\u6771 \\/"') == '\240\159\142\174 \230\157\177 /')
end)

test('hidden games are left out and rows Core would reject are counted', function()
    library = {game(1), game(2, {is_hidden = true}), game(3, {name = ' \t'}), game(4, {effective_playtime_s = -1}),
        game(5, {hltb_main_s = -5}), game(6, {effective_playtime_s = 1.5})}
    local orig_query = broker['games.query']
    broker['games.query'] = function()
        local rows = {}
        for i, g in ipairs(library) do rows[i] = encode(g):gsub('"effective_playtime_s":2', '"effective_playtime_s":1.5') end
        return '{"has_more":false,"games":[' .. table.concat(rows, ',') .. ']}'
    end
    local result = rebuild_index()
    broker['games.query'] = orig_query
    assert(result.games == 1 and result.skipped == 4 and #decode(files['flow.json']).games == 1)
end)

test('a large library is staged by page and published once, at the end', function()
    for _, flag in ipairs({true, false}) do
        has_more = flag
        for _, n in ipairs({PAGE_SIZE - 1, PAGE_SIZE, PAGE_SIZE + 1, PAGE_SIZE * 3, PAGE_SIZE * 3 + 5}) do
            fill(n)
            files, jobs, kv, keys = {['flow.json'] = 'previous'}, {}, {}, {}
            local first = rebuild_index()
            assert(first.ok and first.published == (n <= PAGE_SIZE))
            if n > PAGE_SIZE then assert(files['flow.json'] == 'previous') end
            assert(drain() == math.ceil(n / PAGE_SIZE) - 1)
            assert(projection().generated_at == STAMP)
        end
    end
end)

test('one changed game writes a new generation-specific partition without overwriting committed ones', function()
    fill(PAGE_SIZE * 3)
    rebuild_index()
    drain()
    local old_part2 = files['flow.json.part-g1-2.json']
    assert(type(old_part2) == 'string' and #old_part2 > 0)
    local id = PAGE_SIZE + 3
    library[id].is_favorite, calls = true, {}
    assert(event('game.favorite_changed', id).published)
    assert(table.concat(calls, ' ') == 'kv.get games.query kv.set fs.write fs.write kv.set')
    -- Committed partition from gen 1 must stay untouched; gen 2 wrote its own path.
    assert(files['flow.json.part-g1-2.json'] == old_part2)
    assert(files['flow.json.part-g2-2.json'] ~= nil and files['flow.json.part-g2-2.json'] ~= old_part2)
    assert(projection().games[id].is_favorite)
    library[id].is_hidden = true
    assert(event('game.metadata_changed', id).games == PAGE_SIZE * 3 - 1)
    projection()
    for i = PAGE_SIZE + 1, PAGE_SIZE * 2 do library[i].is_hidden = true end
    event('game.metadata_changed', id)
    projection()
    library[#library + 1] = game(#library + 1)
    event('game.imported', #library)
    drain()
    projection()
end)

test('changes during an export coalesce and never publish the stale snapshot', function()
    fill(81)
    files['flow.json'] = 'previous'
    rebuild_index()
    library[1].is_hidden = true
    for _ = 1, 5 do assert(event('game.metadata_changed', 1).coalesced) end
    assert(#jobs == 1)
    local writes_to_target = {}
    local orig_write = broker['fs.write']
    broker['fs.write'] = function(p)
        orig_write(p)
        if p.path == 'flow.json' then writes_to_target[#writes_to_target + 1] = files['flow.json'] end
    end
    assert(drain() >= 1)
    broker['fs.write'] = orig_write
    -- Only the fresh clean generation may ever write flow.json (never the stale one with hidden game 1).
    assert(#writes_to_target == 1)
    local doc = projection()
    assert(#doc.games == 80 and doc.games[1].id == 2 and #jobs == 0)
end)

test('dirty rebuild discarded without replacing last good projection even if corrective pass fails', function()
    fill(81)
    rebuild_index()
    drain()
    local last_good = files['flow.json']
    -- Start a new rebuild, then hide game 1 after page 1.
    rebuild_index()
    library[1].is_hidden = true
    assert(event('game.metadata_changed', 1).coalesced)
    -- Fail fs.write during the restarted corrective pass: last_good must remain untouched.
    denied = 'fs.write'
    local res = run(table.remove(jobs, 1))
    denied = nil
    assert(not res.ok and files['flow.json'] == last_good)
end)

test('failed rebuild cannot corrupt next published projection or reuse idempotency keys', function()
    fill(81)
    rebuild_index()
    drain()
    local g1_part1 = files['flow.json.part-g1-1.json']
    assert(g1_part1 ~= nil)

    -- Hide game 1 and rebuild; allow begin kv.set and first partition write, then fail next kv.set.
    library[1].is_hidden = true
    local orig_kv_set = broker['kv.set']
    local kv_writes = 0
    broker['kv.set'] = function(p)
        kv_writes = kv_writes + 1
        if kv_writes == 2 then error('simulated kv.set failure after staging page 1') end
        return orig_kv_set(p)
    end
    local failed = rebuild_index()
    broker['kv.set'] = orig_kv_set
    assert(not failed.ok and failed.error == 'state_failed')
    -- Gen 1 partition must never have been overwritten.
    assert(files['flow.json.part-g1-1.json'] == g1_part1)

    -- Now update game 81 (Astra Finding 1 repro): must publish 80 unique visible games, never duplicate IDs.
    library[81].is_favorite = true
    local res = event('game.favorite_changed', 81)
    assert(res.ok)
    drain()
    local doc = projection()
    assert(#doc.games == 80 and doc.games[1].id == 2 and doc.games[80].id == 81 and doc.games[80].is_favorite)
end)

test('retrying after failed state save never reuses fs.write idempotency keys with different content', function()
    fill(81)
    rebuild_index()
    drain()

    local orig_write, orig_kv_set = broker['fs.write'], broker['kv.set']
    local seen_write_keys = {}
    broker['fs.write'] = function(p)
        if seen_write_keys[p.idempotency_key] then
            -- Deduplicating broker ignores duplicate key writes and keeps first content.
            return '{"ok":true}'
        end
        seen_write_keys[p.idempotency_key] = true
        return orig_write(p)
    end
    local kv_writes = 0
    broker['kv.set'] = function(p)
        kv_writes = kv_writes + 1
        if kv_writes >= 2 then error('kv.set down after page 1 stage') end
        return orig_kv_set(p)
    end
    local first_fail = rebuild_index()
    broker['kv.set'] = orig_kv_set
    assert(not first_fail.ok and first_fail.error == 'state_failed')

    -- Hide game 1 and retry rebuild: must use a new generation and new keys so game 1 is absent.
    library[1].is_hidden = true
    jobs = {}
    assert(rebuild_index().ok)
    drain()
    broker['fs.write'] = orig_write
    local doc = projection()
    assert(#doc.games == 80 and doc.games[1].id == 2)
end)

test('oversized projection exceeding 33554432 bytes is rejected without replacing flow.json', function()
    files['flow.json'] = 'previous'
    local big_name = string.rep('X', 60000)
    local orig_query = broker['games.query']
    broker['games.query'] = function(p)
        local page, more = {}, false
        local total = 600 -- 600 * ~60,200 bytes > 36,000,000 bytes > 33,554,432
        for id = p.after_id + 1, total do
            if #page == p.limit then more = true break end
            page[#page + 1] = encode(game(id, {name = big_name}))
        end
        return '{"games":[' .. table.concat(page, ',') .. '],"has_more":' .. tostring(more) .. '}'
    end
    local res = rebuild_index()
    while res.ok and #jobs > 0 do
        res = run(table.remove(jobs, 1))
    end
    broker['games.query'] = orig_query
    assert(not res.ok and res.error == 'projection_too_large')
    assert(files['flow.json'] == 'previous')
end)

test('large-title rows are bounded per page by byte budget and adapt query limit', function()
    local big = string.rep('T', 6000)
    library = {}
    for id = 1, 40 do
        library[id] = game(id, {name = (id % 3 == 0 and '   ' or '') .. big .. id})
    end
    local observed_limits = {}
    local orig_query = broker['games.query']
    broker['games.query'] = function(p)
        observed_limits[#observed_limits + 1] = p.limit
        return orig_query(p)
    end
    assert(rebuild_index().ok)
    drain()
    broker['games.query'] = orig_query
    -- After page 1 hits MAX_PAGE_BYTES, subsequent queries must use a smaller limit.
    assert(#observed_limits > 2 and observed_limits[2] < PAGE_SIZE)
    for path, content in pairs(files) do
        if path ~= 'flow.json' then assert(#content <= MAX_PAGE_BYTES) end
    end
    projection()
end)

test('malformed broker pages fail cleanly and preserve the last good index', function()
    fill(5)
    rebuild_index()
    local good = files['flow.json']
    assert(#decode(good).games == 5)

    local bad_payloads = {
        '{"games":{"unexpected":1}}',
        '{"games":{}}',
        '{"games":[],"has_more":true}',
        '{"games":[],"has_more":"yes"}',
        '{"games":[null],"has_more":false}',
        '{"games":[' .. encode(game(2)) .. ',' .. encode(game(1)) .. '],"has_more":false}',
        '{"games":[' .. encode(game(1)) .. ',' .. encode(game(1)) .. '],"has_more":false}',
    }
    local orig_query = broker['games.query']
    for _, payload in ipairs(bad_payloads) do
        broker['games.query'] = function() return payload end
        local res = rebuild_index()
        assert(not res.ok, 'expected failure for ' .. payload)
        assert(files['flow.json'] == good, 'last good projection must stay intact for ' .. payload)
    end
    broker['games.query'] = orig_query
end)

test('events restart an export whose job failed for good', function()
    fill(PAGE_SIZE * 2)
    rebuild_index()
    jobs = {}
    for _ = 1, MAX_WAITING do assert(event('game.played', 1).coalesced and #jobs == 0) end
    assert(event('game.played', 1).ok and #jobs == 1)
    drain()
    projection()
end)

test('a manual rebuild supersedes a running one', function()
    fill(PAGE_SIZE * 2)
    rebuild_index()
    rebuild_index()
    assert(#jobs == 2)
    drain()
    projection()
end)

test('a crash at any host call recovers by running the job again', function()
    fill(PAGE_SIZE * 2 + 1)
    rebuild_index()
    drain()
    local real, total = pcall, #calls
    for at = 1, total do
        files, jobs, kv, keys, calls = {['flow.json'] = 'previous'}, {}, {}, {}, {}
        -- Instruction and memory limits cannot be caught in the host, so pcall must not catch this either.
        pcall = function(fn, ...)
            local r = {real(fn, ...)}
            if not r[1] and type(r[2]) == 'table' and r[2].crash then error(r[2]) end
            return r[1], r[2]
        end
        crash = at
        local function attempt(fn, ...)
            local ok, result = real(fn, ...)
            if not ok then
                assert(result.crash, result)
                result = fn(...)
            end
            assert(result.ok)
        end
        attempt(event, 'game.imported', 1)
        while #jobs > 0 do attempt(run, table.remove(jobs, 1)) end
        pcall = real
        assert(crash == nil)
        projection()
    end
end)

test('broker failures report, keep the last projection and allow a fresh start', function()
    fill(PAGE_SIZE + 1)
    for method, reason in pairs({['games.query'] = 'query_failed', ['fs.write'] = 'write_failed',
        ['jobs.enqueue'] = 'enqueue_failed', ['kv.get'] = 'state_unavailable', ['kv.set'] = 'state_failed'}) do
        files, jobs, kv, keys = {['flow.json'] = 'previous'}, {}, {}, {}
        denied = method
        local result = rebuild_index()
        assert(not result.ok and result.error == reason and files['flow.json'] == 'previous')
        denied = nil
        jobs = {}
        assert(rebuild_index().ok)
        drain()
        projection()
    end
end)

test('a broker that ignores the cursor cannot publish duplicates', function()
    fill(PAGE_SIZE + 1)
    local orig_query = broker['games.query']
    broker['games.query'] = function(p) p.after_id = 0 return orig_query(p) end
    rebuild_index()
    local result = run(table.remove(jobs, 1))
    broker['games.query'] = orig_query
    assert(result.error == 'unordered_page' and not files['flow.json'])
end)

test('actions, parameters and timestamps are validated', function()
    assert(decode(action_invoke('{"action":"other"}')).error == 'unknown_action')
    assert(decode(action_invoke('[')).error == 'invalid_params' and decode(job_run('7')).error == 'invalid_params')
    assert(decode(action_invoke('[]')).error == 'invalid_params')
    decode(action_invoke('{"action":"flow.rebuild_index","generated_at":"now\\""}'))
    assert(decode(files['flow.json']).generated_at == '')
end)

test('null fields count as absent', function()
    fill(2)
    local result = decode(job_run('{"event":"game.imported","payload":null,"generation":null,"after":null,'
        .. '"game_id":null,"job_id":null,"generated_at":null}'))
    assert(result.published and not table.concat(calls, ' '):find('progress'))
    projection()
end)

test('settings are declarative rows', function()
    fill(3)
    rebuild_index()
    local ui = decode(ui_resolve('{"slot":"settings.flow-exporter"}'))
    assert(ui.slot == 'settings.flow-exporter' and ui.component == 'metadata-rows')
    assert(ui.payload.rows[2].value == 'ready' and ui.payload.rows[3].value == '3')
    assert(ui_resolve('{"slot":"settings.other"}') == 'null')
end)

print(passed .. ' tests passed')
